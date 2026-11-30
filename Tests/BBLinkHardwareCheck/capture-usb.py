"""Bounded adapter USB log capture; optional temporary verbosity, no radio writes."""
import argparse
import fcntl
import os
from pathlib import Path
import select
import termios
import time
import tty

parser = argparse.ArgumentParser()
parser.add_argument("port")
parser.add_argument("output", type=Path)
parser.add_argument("--seconds", type=int, default=75)
parser.add_argument("--trace", action="store_true", help="Raise fresh-boot INFO verbosity to TRACE and restore it afterward")
args = parser.parse_args()
if not args.port.startswith("/dev/cu.") or not 1 <= args.seconds <= 120:
    parser.error("Use an observed /dev/cu. adapter port and 1–120 seconds.")
descriptor = os.open(args.port, (os.O_RDWR if args.trace else os.O_RDONLY) | os.O_NOCTTY | os.O_NONBLOCK | os.O_NOFOLLOW)
original = termios.tcgetattr(descriptor)
count = 0
trace_enabled = False
try:
    fcntl.ioctl(descriptor, termios.TIOCEXCL)
    tty.setraw(descriptor, termios.TCSANOW)
    settings = termios.tcgetattr(descriptor)
    settings[4] = settings[5] = termios.B115200
    settings[2] |= termios.CLOCAL | termios.CREAD
    termios.tcsetattr(descriptor, termios.TCSANOW, settings)
    if args.trace:
        # Documented console command affects only this boot's log level.
        os.write(descriptor, b"V")
        trace_enabled = True
    print("Adapter USB capture started at 115200 baud; radio writes disabled.", flush=True)
    deadline = time.monotonic() + args.seconds
    with args.output.open("wb") as output:
        while time.monotonic() < deadline:
            if select.select([descriptor], [], [], 0.25)[0]:
                block = os.read(descriptor, 4096)
                if not block:
                    break
                count += len(block)
                if count > 2_000_000:
                    raise RuntimeError("Adapter log reached the diagnostic size limit")
                output.write(block)
                output.flush()
finally:
    if trace_enabled:
        os.write(descriptor, b"v")
        response = b""
        until = time.monotonic() + 1
        while time.monotonic() < until:
            if select.select([descriptor], [], [], 0.1)[0]:
                response += os.read(descriptor, 4096)
        print("Adapter log verbosity restored to INFO:", b"Log level: INFO" in response, flush=True)
    termios.tcsetattr(descriptor, termios.TCSANOW, original)
    fcntl.ioctl(descriptor, termios.TIOCNXCL)
    os.close(descriptor)
print("Adapter USB capture finished; bytes:", count)
