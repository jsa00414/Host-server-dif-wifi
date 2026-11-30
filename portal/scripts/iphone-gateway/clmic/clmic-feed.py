#!/var/jb/usr/bin/python3
"""Feed 16 kHz mono signed 16-bit PCM from stdin into the CLMic voice injection FIFO at real-time speed.

The tweak only reads the FIFO while the enable file exists, and the mic stream only runs during a call.
"""
import errno
import os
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


def main():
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
        chunk_bytes = CHUNK_FRAMES * 2
        start = time.monotonic()
        sent = 0
        while True:
            data = sys.stdin.buffer.read(chunk_bytes)
            if not data:
                break
            due = start + sent / RATE
            now = time.monotonic()
            if due > now:
                time.sleep(due - now)
            try:
                os.write(fd, data)
            except BlockingIOError:
                pass
            except BrokenPipeError:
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
