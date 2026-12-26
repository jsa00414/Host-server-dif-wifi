#!/var/jb/usr/bin/python3
"""Feed 16 kHz mono signed 16-bit PCM into the CLMic injection FIFO at real-time speed.

Usage:
  clmic-feed.py            read raw s16le from stdin
  clmic-feed.py --tone N   send a 800 Hz beep (1 s on, 1 s off) for N seconds

The tweak only reads the FIFO while the enable file exists.
"""
import errno
import math
import os
import struct
import sys
import time

FIFO = "/private/var/tmp/clmic.in"
ENABLE = "/private/var/tmp/clmic.enable"
LOG = "/private/var/tmp/clmic.log"
RATE = 16000
CHUNK_FRAMES = 192
LEAD_IN_SECONDS = 0.5
STREAM_WAIT_SECONDS = 120


def wait_for_stream():
    deadline = time.time() + STREAM_WAIT_SECONDS
    while time.time() < deadline:
        try:
            if time.time() - os.stat(LOG).st_mtime < 1.5:
                return True
        except FileNotFoundError:
            pass
        time.sleep(0.2)
    return False


def open_fifo_writer():
    deadline = time.time() + 10
    while True:
        try:
            return os.open(FIFO, os.O_WRONLY | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno != errno.ENXIO or time.time() > deadline:
                raise
            time.sleep(0.05)


def chunks_from_stdin():
    while True:
        data = sys.stdin.buffer.read(CHUNK_FRAMES * 2)
        if not data:
            return
        yield data


def chunks_from_tone(seconds):
    total = int(seconds * RATE)
    frame = 0
    while frame < total:
        block = []
        for _ in range(CHUNK_FRAMES):
            t = frame / RATE
            on = int(t) % 2 == 0
            value = int(0.4 * 32767 * math.sin(2 * math.pi * 800 * t)) if on else 0
            block.append(value)
            frame += 1
        yield struct.pack("<%dh" % len(block), *block)


def main():
    tone = None
    if len(sys.argv) == 3 and sys.argv[1] == "--tone":
        tone = float(sys.argv[2])
    if not os.path.exists(FIFO):
        os.mkfifo(FIFO, 0o666)
    os.chmod(FIFO, 0o666)
    open(ENABLE, "w").close()
    try:
        if not wait_for_stream():
            print("no active call stream", file=sys.stderr)
            return 2
        fd = open_fifo_writer()
        time.sleep(LEAD_IN_SECONDS)
        source = chunks_from_tone(tone) if tone is not None else chunks_from_stdin()
        start = time.monotonic()
        sent = 0
        for data in source:
            due = start + sent / RATE
            now = time.monotonic()
            if due > now:
                time.sleep(due - now)
            try:
                os.write(fd, data)
            except BlockingIOError:
                pass
            except BrokenPipeError:
                try:
                    os.close(fd)
                except OSError:
                    pass
                try:
                    fd = open_fifo_writer()
                except OSError:
                    break
            sent += len(data) // 2
        os.close(fd)
        print("fed %.2f seconds" % (sent / RATE), file=sys.stderr)
        return 0
    finally:
        try:
            os.remove(ENABLE)
        except FileNotFoundError:
            pass


if __name__ == "__main__":
    sys.exit(main())
