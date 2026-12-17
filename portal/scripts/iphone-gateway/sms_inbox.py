#!/var/jb/usr/bin/python3
"""Print recent incoming texts from the iPhone Messages database as JSON.

Run over SSH as the mobile user. The sms_api LaunchDaemon cannot see the
Messages database from its sandbox, so the portal calls this instead.
Usage: sms_inbox.py [limit]
"""
import json
import sqlite3
import sys
import time

SMS_DB = "/var/mobile/Library/SMS/sms.db"
APPLE_EPOCH_OFFSET = 978307200
TEXT_CHARS = 480
MAX_LIMIT = 50


def main():
    try:
        limit = int(sys.argv[1]) if len(sys.argv) > 1 else 25
    except ValueError:
        limit = 25
    limit = max(1, min(limit, MAX_LIMIT))
    messages = []
    try:
        db = sqlite3.connect("file:%s?mode=ro" % SMS_DB, uri=True, timeout=5)
    except sqlite3.Error:
        print(json.dumps({"messages": [], "error": "Messages database not readable"}))
        return 0
    try:
        rows = db.execute(
            "SELECT m.ROWID, m.text, m.date, h.id FROM message m "
            "LEFT JOIN handle h ON m.handle_id = h.ROWID "
            "WHERE m.is_from_me = 0 AND m.text IS NOT NULL AND m.text != '' "
            "ORDER BY m.date DESC LIMIT ?",
            (limit,),
        ).fetchall()
    except sqlite3.Error as exc:
        print(json.dumps({"messages": [], "error": str(exc)[:200]}))
        return 0
    finally:
        db.close()
    for rowid, text, date, sender in rows:
        seconds = (date / 1e9 if date and date > 1e12 else (date or 0)) + APPLE_EPOCH_OFFSET
        messages.append({
            "id": rowid,
            "from": sender or "",
            "text": (text or "")[:TEXT_CHARS],
            "epoch": int(seconds),
            "time": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(seconds)),
        })
    print(json.dumps({"messages": messages}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
