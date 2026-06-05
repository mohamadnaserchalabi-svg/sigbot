"""
Telegram Signal Bot → MetaTrader 5 (Mac)
يفحص الـ channel كل 5 ثواني ويكتب السيغنال لملف يقرأه MT5 EA
"""

import json
import logging
import os
import re
import time
import asyncio
from pathlib import Path
from pyrogram import Client
from pyrogram.errors import FloodWait
import anthropic
from dotenv import load_dotenv

load_dotenv()

TELEGRAM_API_ID   = int(os.getenv("TELEGRAM_API_ID"))
TELEGRAM_API_HASH = os.getenv("TELEGRAM_API_HASH")
TELEGRAM_CHANNEL  = os.getenv("TELEGRAM_CHANNEL")
ANTHROPIC_API_KEY = os.getenv("ANTHROPIC_API_KEY")

MT5_FILES_PATH  = Path(os.getenv("MT5_FILES_PATH"))
SIGNAL_FILE     = MT5_FILES_PATH / "tg_signal.txt"
DEFAULT_LOT     = float(os.getenv("DEFAULT_LOT", "0.16"))
ALLOWED_SYMBOLS = [s.strip() for s in os.getenv("ALLOWED_SYMBOLS", "").split(",") if s.strip()]
POLL_INTERVAL   = 5  # ثواني

# channel ID
if TELEGRAM_CHANNEL.lstrip("-").isdigit():
    CHANNEL_ID = int(TELEGRAM_CHANNEL)
else:
    CHANNEL_ID = TELEGRAM_CHANNEL.lstrip("@")

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
    handlers=[
        logging.StreamHandler(),
        logging.FileHandler("bot.log", encoding="utf-8"),
    ],
)
log = logging.getLogger(__name__)

claude_client = anthropic.Anthropic(api_key=ANTHROPIC_API_KEY)

SYSTEM_PROMPT = """You are a professional trading signal parser.
Return ONLY valid JSON — no explanation, no markdown.
If NOT a trading signal: {"is_signal": false}
If IS a signal:
{
  "is_signal": true,
  "action": "BUY"|"SELL"|"CLOSE"|"CLOSE_ALL",
  "symbol": "XAUUSD",
  "entry": <number>|"market",
  "sl": <number>|null,
  "tp1": <number>|null,
  "tp2": <number>|null,
  "tp3": <number>|null,
  "tp4": <number>|null,
  "lot": <number>|null
}
Rules:
- Gold/GOLD→XAUUSD
- Range "4463-4466" for SELL → use higher (4466), for BUY → use lower (4463)
- "buy now"/"sell now" → entry="market"
- "TP: open" → null
"""

def parse_signal(text: str) -> dict:
    try:
        resp = claude_client.messages.create(
            model="claude-haiku-4-5-20251001",
            max_tokens=400,
            system=SYSTEM_PROMPT,
            messages=[{"role": "user", "content": text}],
        )
        raw = re.sub(r"```json|```", "", resp.content[0].text).strip()
        return json.loads(raw)
    except Exception as e:
        log.error(f"Parse error: {e}")
        return {"is_signal": False}

LAST_SIGNAL_FILE = Path("last_signal_id.txt")
LAST_MSG_FILE    = Path("last_msg_id.txt")

def save_last_signal_id(sid): LAST_SIGNAL_FILE.write_text(sid)
def load_last_signal_id(): return LAST_SIGNAL_FILE.read_text().strip() if LAST_SIGNAL_FILE.exists() else ""
def save_last_msg_id(mid): LAST_MSG_FILE.write_text(str(mid))
def load_last_msg_id(): return int(LAST_MSG_FILE.read_text().strip()) if LAST_MSG_FILE.exists() else 0

def write_signal_file(signal: dict):
    MT5_FILES_PATH.mkdir(parents=True, exist_ok=True)
    signal_id = str(int(time.time()))
    lines = [
        f"ACTION={signal.get('action', '')}",
        f"SYMBOL={signal.get('symbol', '')}",
        f"ENTRY={signal.get('entry', 'market')}",
        f"SL={signal.get('sl') or 0.0}",
        f"TP1={signal.get('tp1') or 0.0}",
        f"TP2={signal.get('tp2') or 0.0}",
        f"TP3={signal.get('tp3') or 0.0}",
        f"TP4={signal.get('tp4') or 0.0}",
        f"LOT={signal.get('lot') or DEFAULT_LOT}",
        f"ID={signal_id}",
    ]
    SIGNAL_FILE.write_text("\n".join(lines), encoding="utf-8")
    save_last_signal_id(signal_id)
    log.info(f"📝 Signal written (ID:{signal_id})")

def write_update_file(signal: dict, signal_id: str):
    MT5_FILES_PATH.mkdir(parents=True, exist_ok=True)
    lines = [
        "ACTION=UPDATE_SLTP",
        f"SL={signal.get('sl') or 0.0}",
        f"TP1={signal.get('tp1') or 0.0}",
        f"TP2={signal.get('tp2') or 0.0}",
        f"TP3={signal.get('tp3') or 0.0}",
        f"TP4={signal.get('tp4') or 0.0}",
        f"ID={signal_id}",
    ]
    SIGNAL_FILE.write_text("\n".join(lines), encoding="utf-8")
    log.info(f"✏️  UPDATE written (ID:{signal_id})")

async def process(text: str, msg_id: int, is_edit: bool):
    if not text or len(text.strip()) < 5:
        return
    log.info(f"{'✏️' if is_edit else '📩'} [{msg_id}]: {text[:120]}")

    signal = parse_signal(text)
    if not signal.get("is_signal"):
        log.info("⏭️  Not a signal")
        return

    sym = signal.get("symbol", "")
    if ALLOWED_SYMBOLS and sym not in ALLOWED_SYMBOLS:
        log.info(f"⏭️  {sym} not in allowed list")
        return

    has_levels = signal.get("sl") or signal.get("tp1")

    if is_edit and has_levels:
        last_id = load_last_signal_id()
        if last_id:
            write_update_file(signal, last_id)
    elif not is_edit:
        write_signal_file(signal)

async def poll_loop(app: Client):
    last_msg_id   = load_last_msg_id()
    last_edit_map = {}  # msg_id → last edit_date

    log.info(f"🔄 Polling every {POLL_INTERVAL}s | channel={CHANNEL_ID} | last_msg_id={last_msg_id}")

    while True:
        try:
            messages = [m async for m in app.get_chat_history(CHANNEL_ID, limit=10)]
            messages = sorted(messages, key=lambda m: m.id)

            for msg in messages:
                text = msg.text or msg.caption or ""

                # رسالة جديدة
                if msg.id > last_msg_id:
                    last_msg_id = msg.id
                    save_last_msg_id(last_msg_id)
                    last_edit_map[msg.id] = getattr(msg, "edit_date", None)
                    await process(text, msg.id, is_edit=False)

                # رسالة معدّلة
                elif msg.id in last_edit_map:
                    current_edit = getattr(msg, "edit_date", None)
                    if current_edit and current_edit != last_edit_map[msg.id]:
                        last_edit_map[msg.id] = current_edit
                        await process(text, msg.id, is_edit=True)

        except FloodWait as e:
            log.warning(f"FloodWait: sleeping {e.value}s")
            await asyncio.sleep(e.value)
        except Exception as e:
            log.error(f"Poll error: {e}")

        await asyncio.sleep(POLL_INTERVAL)

async def main():
    log.info("🤖 Signal Bot starting...")
    log.info(f"📁 {SIGNAL_FILE}")
    log.info(f"👁  Channel: {CHANNEL_ID}")
    MT5_FILES_PATH.mkdir(parents=True, exist_ok=True)

    app = Client("tg_session", api_id=TELEGRAM_API_ID, api_hash=TELEGRAM_API_HASH)
    await app.start()
    log.info("✅ Telegram connected")

    try:
        await poll_loop(app)
    finally:
        await app.stop()

if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        log.info("Bot stopped.")
