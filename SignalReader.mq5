//+------------------------------------------------------------------+
//| SignalReader.mq5                                                 |
//| يقرأ سيغنالات Telegram وينفذ 4 أوردرات مع Breakeven تلقائي      |
//+------------------------------------------------------------------+
#property copyright "Signal Bot"
#property version   "2.00"

input string SignalFileName = "tg_signal.txt"; // ملف السيغنال
input double DefaultLot     = 0.02;            // لوت إجمالي (يُقسم على 4)
input double MaxLot         = 0.5;             // حد أقصى
input int    MagicNumber    = 88888;           // رقم سحري
input int    Slippage       = 20;              // Slippage
input string SymbolSuffix   = ".1";            // لاحقة الرمز عند الوسيط
input bool   EnableAlerts   = true;            // إشعار عند تنفيذ أوردر

//+------------------------------------------------------------------+
int OnInit()
{
    EventSetTimer(2);
    Print("SignalReader EA v2.0 started.");
    return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { EventKillTimer(); }
void OnTick() {}

//+------------------------------------------------------------------+
void OnTimer()
{
    CheckBreakeven();

    if (!FileIsExist(SignalFileName)) return;

    int fh = FileOpen(SignalFileName, FILE_READ | FILE_TXT | FILE_ANSI);
    if (fh == INVALID_HANDLE) return;

    string lines[];
    int count = 0;
    while (!FileIsEnding(fh))
    {
        string line = FileReadString(fh);
        StringTrimRight(line);
        StringTrimLeft(line);
        if (StringLen(line) > 0) { ArrayResize(lines, count + 1); lines[count++] = line; }
    }
    FileClose(fh);
    FileDelete(SignalFileName);

    // حلل البيانات
    string action = "", symbol = "", sig_id = "";
    double sl = 0, tp1 = 0, tp2 = 0, tp3 = 0, tp4 = 0, lot = DefaultLot;
    string entry_str = "market";

    for (int i = 0; i < count; i++)
    {
        string parts[];
        if (StringSplit(lines[i], '=', parts) != 2) continue;
        string key = parts[0]; StringTrimRight(key); StringTrimLeft(key);
        string val = parts[1]; StringTrimRight(val); StringTrimLeft(val);

        if      (key == "ACTION") action    = val;
        else if (key == "SYMBOL") symbol    = val;
        else if (key == "ENTRY")  entry_str = val;
        else if (key == "SL")     sl        = StringToDouble(val);
        else if (key == "TP1")    tp1       = StringToDouble(val);
        else if (key == "TP2")    tp2       = StringToDouble(val);
        else if (key == "TP3")    tp3       = StringToDouble(val);
        else if (key == "TP4")    tp4       = StringToDouble(val);
        else if (key == "LOT")  { double v  = StringToDouble(val); if (v > 0) lot = MathMin(v, MaxLot); }
        else if (key == "ID")     sig_id    = val;
    }

    if (action == "" || symbol == "") { Print("Invalid signal"); return; }

    // أضف لاحقة الوسيط
    string full_symbol = symbol + SymbolSuffix;
    if (!SymbolSelect(full_symbol, true))
    {
        // جرب بدون لاحقة
        full_symbol = symbol;
        if (!SymbolSelect(full_symbol, true)) { Print("Symbol not found: ", symbol); return; }
    }

    Print("Signal: ", action, " ", full_symbol, " SL:", sl, " TP1:", tp1, " TP2:", tp2, " TP3:", tp3, " TP4:", tp4, " Lot:", lot, " ID:", sig_id);

    if (action == "BUY" || action == "SELL")
        OpenFourOrders(action, full_symbol, sig_id, lot, sl, tp1, tp2, tp3, tp4);
    else if (action == "UPDATE_SLTP")
        UpdateSLTP(sig_id, sl, tp1, tp2, tp3, tp4);
    else if (action == "CLOSE")
        ClosePositions(full_symbol);
    else if (action == "CLOSE_ALL")
        ClosePositions("");
}

//+------------------------------------------------------------------+
// يحدّث SL/TP للمراكز المفتوحة حسب ID السيغنال
//+------------------------------------------------------------------+
void UpdateSLTP(string sig_id, double sl, double tp1, double tp2, double tp3, double tp4)
{
    string comment = "TG_" + sig_id;
    double tps[4];
    tps[0] = tp1; tps[1] = tp2; tps[2] = tp3; tps[3] = tp4;

    // نرتب المراكز حسب وقت الفتح (الأقدم أولاً)
    ulong tickets[];
    int   total = 0;

    for (int i = 0; i < PositionsTotal(); i++)
    {
        ulong t = PositionGetTicket(i);
        if (!PositionSelectByTicket(t)) continue;
        if (PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
        if (PositionGetString(POSITION_COMMENT) != comment) continue;
        ArrayResize(tickets, total + 1);
        tickets[total++] = t;
    }

    if (total == 0)
    {
        // لو ما لقينا بالـ comment، حدّث كل مراكزنا المفتوحة بدون SL/TP
        Print("Comment not matched, updating all open positions without SL/TP");
        for (int i = 0; i < PositionsTotal(); i++)
        {
            ulong t = PositionGetTicket(i);
            if (!PositionSelectByTicket(t)) continue;
            if (PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
            if (PositionGetDouble(POSITION_SL) != 0 || PositionGetDouble(POSITION_TP) != 0) continue;
            ArrayResize(tickets, total + 1);
            tickets[total++] = t;
        }
    }

    Print("Updating ", total, " positions: SL=", sl, " TP1=", tp1, " TP2=", tp2, " TP3=", tp3, " TP4=", tp4);

    for (int i = 0; i < total && i < 4; i++)
    {
        MqlTradeRequest req = {};
        MqlTradeResult  res = {};
        if (!PositionSelectByTicket(tickets[i])) continue;

        req.action   = TRADE_ACTION_SLTP;
        req.position = tickets[i];
        req.symbol   = PositionGetString(POSITION_SYMBOL);
        req.sl       = sl;
        req.tp       = tps[i];

        if (!OrderSend(req, res))
            Print("Update failed #", tickets[i], ": ", res.retcode);
        else
            Print("✅ Updated #", tickets[i], " SL:", sl, " TP:", tps[i]);
    }

    if (EnableAlerts && total > 0)
        Alert("Signal Bot: SL/TP updated for ", total, " positions");
}

//+------------------------------------------------------------------+
// يفتح 4 أوردرات بنفس السيغنال
//+------------------------------------------------------------------+
void OpenFourOrders(string action, string symbol, string sig_id,
                    double total_lot, double sl,
                    double tp1, double tp2, double tp3, double tp4)
{
    double tps[4];
    tps[0] = tp1; tps[1] = tp2; tps[2] = tp3; tps[3] = tp4;

    double lot_each = NormalizeLot(symbol, total_lot / 4.0);
    string comment  = "TG_" + sig_id;

    int opened = 0;
    for (int i = 0; i < 4; i++)
        if (ExecuteTrade(action, symbol, lot_each, sl, tps[i], comment)) opened++;

    Print("Opened ", opened, "/4 orders for signal ", sig_id);
    if (EnableAlerts && opened > 0)
        Alert("Signal Bot: ", action, " ", symbol, " — ", opened, " orders opened");
}

//+------------------------------------------------------------------+
bool ExecuteTrade(string action, string symbol, double lot,
                  double sl, double tp, string comment)
{
    MqlTradeRequest req = {};
    MqlTradeResult  res = {};

    req.action    = TRADE_ACTION_DEAL;
    req.symbol    = symbol;
    req.volume    = lot;
    req.sl        = sl;
    req.tp        = tp;   // 0 = بدون TP
    req.deviation = Slippage;
    req.magic     = MagicNumber;
    req.comment   = comment;
    req.type_time    = ORDER_TIME_GTC;
    req.type_filling = ORDER_FILLING_IOC;

    if (action == "BUY")
    { req.type = ORDER_TYPE_BUY;  req.price = SymbolInfoDouble(symbol, SYMBOL_ASK); }
    else
    { req.type = ORDER_TYPE_SELL; req.price = SymbolInfoDouble(symbol, SYMBOL_BID); }

    if (!OrderSend(req, res))
    { Print("Order failed: ", res.retcode, " | ", res.comment); return false; }

    Print("✅ ", action, " ", lot, " ", symbol, " @ ", res.price,
          " SL:", sl, " TP:", tp, " #", res.order);
    return true;
}

//+------------------------------------------------------------------+
// Breakeven: لو اتغلق أي أوردر بالربح، ننقل SL الباقين لسعر الدخول
//+------------------------------------------------------------------+
void CheckBreakeven()
{
    // نحتاج تاريخ الـ 30 يوم
    HistorySelect(TimeCurrent() - 30 * 86400, TimeCurrent());

    for (int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if (!PositionSelectByTicket(ticket)) continue;
        if (PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;

        string pos_comment = PositionGetString(POSITION_COMMENT);
        double entry       = PositionGetDouble(POSITION_PRICE_OPEN);
        double current_sl  = PositionGetDouble(POSITION_SL);
        string sym         = PositionGetString(POSITION_SYMBOL);
        long   pos_type    = PositionGetInteger(POSITION_TYPE);
        double point       = SymbolInfoDouble(sym, SYMBOL_POINT);

        // تحقق لو SL خلص وصل للـ Breakeven
        bool already_be = false;
        if (pos_type == POSITION_TYPE_BUY  && current_sl >= entry - point * 5) already_be = true;
        if (pos_type == POSITION_TYPE_SELL && current_sl <= entry + point * 5) already_be = true;
        if (already_be) continue;

        // هل أي أوردر بنفس المجموعة اتغلق على TP؟
        if (WasTPHitInGroup(pos_comment))
        {
            MoveToBreakeven(ticket, entry, sym);
        }
    }
}

bool WasTPHitInGroup(string comment)
{
    for (int i = HistoryDealsTotal() - 1; i >= 0; i--)
    {
        ulong  dticket = HistoryDealGetTicket(i);
        string dcomm   = HistoryDealGetString(dticket, DEAL_COMMENT);
        long   dentry  = HistoryDealGetInteger(dticket, DEAL_ENTRY);
        long   dreason = HistoryDealGetInteger(dticket, DEAL_REASON);

        if (dcomm != comment) continue;
        if (dentry != DEAL_ENTRY_OUT) continue;
        if (dreason == DEAL_REASON_TP) return true;
    }
    return false;
}

void MoveToBreakeven(ulong ticket, double entry, string symbol)
{
    MqlTradeRequest req = {};
    MqlTradeResult  res = {};

    req.action   = TRADE_ACTION_SLTP;
    req.position = ticket;
    req.symbol   = symbol;
    req.sl       = entry;
    req.tp       = PositionGetDouble(POSITION_TP);

    if (!OrderSend(req, res))
        Print("BE failed ticket#", ticket, ": ", res.retcode);
    else
    {
        Print("🔒 Breakeven applied → ticket#", ticket, " SL moved to ", entry);
        if (EnableAlerts) Alert("Breakeven: SL moved to entry @ ", entry);
    }
}

//+------------------------------------------------------------------+
void ClosePositions(string filterSymbol)
{
    for (int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if (!PositionSelectByTicket(ticket)) continue;
        if (PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;

        string sym = PositionGetString(POSITION_SYMBOL);
        if (filterSymbol != "" && sym != filterSymbol) continue;

        MqlTradeRequest req = {};
        MqlTradeResult  res = {};
        req.action    = TRADE_ACTION_DEAL;
        req.symbol    = sym;
        req.volume    = PositionGetDouble(POSITION_VOLUME);
        req.position  = ticket;
        req.deviation = Slippage;
        req.magic     = MagicNumber;
        req.comment   = "TG Bot Close";
        req.type_time    = ORDER_TIME_GTC;
        req.type_filling = ORDER_FILLING_IOC;

        long ptype = PositionGetInteger(POSITION_TYPE);
        if (ptype == POSITION_TYPE_BUY)
        { req.type = ORDER_TYPE_SELL; req.price = SymbolInfoDouble(sym, SYMBOL_BID); }
        else
        { req.type = ORDER_TYPE_BUY;  req.price = SymbolInfoDouble(sym, SYMBOL_ASK); }

        if (!OrderSend(req, res)) Print("Close failed: ", res.retcode);
        else Print("🔴 Closed #", ticket, " ", sym);
    }
}

//+------------------------------------------------------------------+
double NormalizeLot(string symbol, double lot)
{
    double min_lot  = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
    double lot_step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
    lot = MathMax(lot, min_lot);
    lot = MathFloor(lot / lot_step) * lot_step;
    return NormalizeDouble(lot, 2);
}
