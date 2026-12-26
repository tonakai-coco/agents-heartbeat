#!/usr/bin/env python3
"""Send one serial line to the AtomS3 Lite. Python 3 stdlib only."""

from __future__ import annotations

import ctypes
import errno
import fcntl
import glob
import os
import select
import struct
import sys
import termios
import time

ESPRESSIF_VID = 0x303A
BAUD = termios.B115200
DEADLINE_S = 1.0
LOCK_NAME = "atoms3-led.lock"


def _now() -> float:
    return time.monotonic()


def _lock_path() -> str:
    tmp = os.environ.get("TMPDIR") or "/tmp"
    return os.path.join(tmp, LOCK_NAME)


def _pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def acquire_lock(deadline: float) -> int:
    path = _lock_path()
    while True:
        try:
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
            os.write(fd, str(os.getpid()).encode())
            return fd
        except FileExistsError:
            stale = False
            try:
                with open(path, "r", encoding="ascii") as fh:
                    raw = fh.read().strip()
                pid = int(raw) if raw else 0
                stale = not _pid_alive(pid)
            except (OSError, ValueError):
                stale = True
            if stale:
                try:
                    os.unlink(path)
                except FileNotFoundError:
                    pass
                continue
            if _now() >= deadline:
                raise TimeoutError("lock busy")
            time.sleep(0.02)


def release_lock(fd: int) -> None:
    path = _lock_path()
    try:
        os.close(fd)
    except OSError:
        pass
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def _cf_libs():
    iokit = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/IOKit.framework/IOKit")
    cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    cf.CFStringCreateWithCString.restype = ctypes.c_void_p
    cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFStringGetCString.restype = ctypes.c_bool
    cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
    cf.CFNumberGetValue.restype = ctypes.c_bool
    cf.CFNumberGetValue.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
    cf.CFRelease.argtypes = [ctypes.c_void_p]
    cf.CFGetTypeID.restype = ctypes.c_ulong
    cf.CFGetTypeID.argtypes = [ctypes.c_void_p]
    cf.CFStringGetTypeID.restype = ctypes.c_ulong
    cf.CFNumberGetTypeID.restype = ctypes.c_ulong
    iokit.IOServiceMatching.restype = ctypes.c_void_p
    iokit.IOServiceMatching.argtypes = [ctypes.c_char_p]
    iokit.IOServiceGetMatchingServices.argtypes = [
        ctypes.c_uint,
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_uint),
    ]
    iokit.IOIteratorNext.restype = ctypes.c_uint
    iokit.IOIteratorNext.argtypes = [ctypes.c_uint]
    iokit.IORegistryEntryCreateCFProperty.restype = ctypes.c_void_p
    iokit.IORegistryEntryCreateCFProperty.argtypes = [
        ctypes.c_uint,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_uint,
    ]
    iokit.IOObjectRelease.argtypes = [ctypes.c_uint]
    iokit.IORegistryEntryGetParentEntry.restype = ctypes.c_int
    iokit.IORegistryEntryGetParentEntry.argtypes = [
        ctypes.c_uint,
        ctypes.c_char_p,
        ctypes.POINTER(ctypes.c_uint),
    ]
    return iokit, cf


def _darwin_espressif_ports() -> list[str]:
    iokit, cf = _cf_libs()
    utf8 = 0x08000100

    def cfstr(text: str):
        return cf.CFStringCreateWithCString(None, text.encode(), utf8)

    def prop(entry: int, key: str):
        k = cfstr(key)
        value = iokit.IORegistryEntryCreateCFProperty(entry, k, None, 0)
        cf.CFRelease(k)
        return value

    def as_int(value) -> int | None:
        if not value:
            return None
        number = ctypes.c_int()
        if cf.CFGetTypeID(value) == cf.CFNumberGetTypeID():
            cf.CFNumberGetValue(value, 3, ctypes.byref(number))
            cf.CFRelease(value)
            return number.value
        cf.CFRelease(value)
        return None

    def as_str(value) -> str | None:
        if not value:
            return None
        if cf.CFGetTypeID(value) != cf.CFStringGetTypeID():
            cf.CFRelease(value)
            return None
        buf = ctypes.create_string_buffer(512)
        ok = cf.CFStringGetCString(value, buf, 512, utf8)
        cf.CFRelease(value)
        if not ok:
            return None
        return buf.value.decode()

    def parent_vid(entry: int) -> int | None:
        current = entry
        owned = False
        try:
            for _ in range(16):
                parent = ctypes.c_uint()
                kr = iokit.IORegistryEntryGetParentEntry(current, b"IOService", ctypes.byref(parent))
                if owned:
                    iokit.IOObjectRelease(current)
                    owned = False
                if kr != 0:
                    return None
                current = parent.value
                owned = True
                vid = as_int(prop(current, "idVendor"))
                if vid is not None:
                    return vid
            return None
        finally:
            if owned:
                iokit.IOObjectRelease(current)

    matching = iokit.IOServiceMatching(b"IOSerialBSDClient")
    iterator = ctypes.c_uint()
    iokit.IOServiceGetMatchingServices(0, matching, ctypes.byref(iterator))
    found: list[str] = []
    try:
        while True:
            dev = iokit.IOIteratorNext(iterator.value)
            if not dev:
                break
            try:
                callout = as_str(prop(dev, "IOCalloutDevice"))
                if not callout or not callout.startswith("/dev/cu.usbmodem"):
                    continue
                if parent_vid(dev) == ESPRESSIF_VID:
                    found.append(callout)
            finally:
                iokit.IOObjectRelease(dev)
    finally:
        iokit.IOObjectRelease(iterator.value)
    return found


def _linux_espressif_ports() -> list[str]:
    found: list[str] = []
    for path in sorted(glob.glob("/dev/ttyACM*") + glob.glob("/dev/ttyUSB*")):
        name = os.path.basename(path)
        sys_dev = os.path.realpath(os.path.join("/sys/class/tty", name, "device"))
        cursor = sys_dev
        vid = None
        for _ in range(8):
            vendor_file = os.path.join(cursor, "idVendor")
            if os.path.isfile(vendor_file):
                try:
                    vid = int(open(vendor_file, encoding="ascii").read().strip(), 16)
                except (OSError, ValueError):
                    vid = None
                break
            parent = os.path.dirname(cursor)
            if parent == cursor:
                break
            cursor = parent
        if vid == ESPRESSIF_VID:
            found.append(path)
    return found


def find_port() -> str:
    override = os.environ.get("ATOM_PORT")
    if override:
        return override
    if sys.platform == "darwin":
        ports = _darwin_espressif_ports()
    else:
        ports = _linux_espressif_ports()
    if not ports:
        raise FileNotFoundError("AtomS3 serial port not found")
    return ports[0]


def _set_dtr_rts_false(fd: int) -> None:
    if hasattr(termios, "TIOCMBIC") and hasattr(termios, "TIOCM_DTR") and hasattr(termios, "TIOCM_RTS"):
        bits = struct.pack("I", termios.TIOCM_DTR | termios.TIOCM_RTS)
        try:
            fcntl.ioctl(fd, termios.TIOCMBIC, bits)
        except OSError:
            pass


def open_serial(path: str, deadline: float) -> int:
    last_err: Exception | None = None
    while _now() < deadline:
        try:
            fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        except OSError as exc:
            last_err = exc
            if exc.errno in (errno.ENOENT, errno.ENXIO, errno.ENODEV):
                raise
            time.sleep(0.02)
            continue
        try:
            _set_dtr_rts_false(fd)
            attrs = termios.tcgetattr(fd)
            attrs[0] = 0
            attrs[1] = 0
            attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
            attrs[3] = 0
            attrs[4] = BAUD
            attrs[5] = BAUD
            attrs[6][termios.VMIN] = 0
            attrs[6][termios.VTIME] = 0
            termios.tcsetattr(fd, termios.TCSANOW, attrs)
            _set_dtr_rts_false(fd)
            if hasattr(termios, "TIOCEXCL"):
                try:
                    fcntl.ioctl(fd, termios.TIOCEXCL)
                except OSError:
                    pass
            flags = fcntl.fcntl(fd, fcntl.F_GETFL)
            fcntl.fcntl(fd, fcntl.F_SETFL, flags & ~os.O_NONBLOCK)
            return fd
        except Exception:
            os.close(fd)
            raise
    if last_err:
        raise last_err
    raise TimeoutError("port busy")


def write_line(fd: int, line: str, deadline: float) -> None:
    data = (line.rstrip("\n") + "\n").encode("ascii")
    view = memoryview(data)
    while view:
        remaining = deadline - _now()
        if remaining <= 0:
            raise TimeoutError("write timeout")
        _, writable, _ = select.select([], [fd], [], remaining)
        if not writable:
            raise TimeoutError("write timeout")
        n = os.write(fd, view)
        view = view[n:]


def drain(fd: int, wait_s: float) -> None:
    end = _now() + wait_s
    while _now() < end:
        remaining = end - _now()
        readable, _, _ = select.select([fd], [], [], remaining)
        if not readable:
            return
        try:
            chunk = os.read(fd, 256)
        except OSError:
            return
        if not chunk:
            return


def read_status(fd: int, deadline: float) -> str:
    buf = bytearray()
    last_data = _now()
    while _now() < deadline:
        remaining = min(0.05, deadline - _now())
        readable, _, _ = select.select([fd], [], [], remaining)
        if readable:
            chunk = os.read(fd, 512)
            if chunk:
                buf.extend(chunk)
                last_data = _now()
                text = buf.decode("utf-8", "replace")
                if "uptime=" in text and text.endswith("\n") and (_now() - last_data) >= 0:
                    # Keep reading a brief moment for per-session lines.
                    pass
        elif buf and (_now() - last_data) >= 0.05:
            break
    return buf.decode("utf-8", "replace")


def build_line(argv: list[str]) -> tuple[str, bool]:
    if not argv:
        raise ValueError("usage: led_send.py led STATE [SID] [TS] | rgb R G B | status")
    cmd = argv[0]
    if cmd == "status":
        return "status", True
    if cmd == "rgb":
        if len(argv) != 4:
            raise ValueError("usage: led_send.py rgb R G B")
        return f"rgb {int(argv[1])} {int(argv[2])} {int(argv[3])}", False
    if cmd == "led":
        if len(argv) < 2:
            raise ValueError("usage: led_send.py led STATE [SID] [TS]")
        state = argv[1]
        sid = argv[2] if len(argv) > 2 and argv[2] else "default"
        ts = argv[3] if len(argv) > 3 and argv[3] else "0"
        sid = sid.replace(" ", "")[:47]
        return f"led {state} {sid} {ts}", False
    raise ValueError("unknown command")


def main(argv: list[str]) -> int:
    try:
        line, want_status = build_line(argv)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2

    deadline = _now() + DEADLINE_S
    lock_fd = None
    ser_fd = None
    try:
        lock_fd = acquire_lock(deadline)
        port = find_port()
        ser_fd = open_serial(port, deadline)
        write_line(ser_fd, line, deadline)
        if want_status:
            text = read_status(ser_fd, deadline)
            sys.stdout.write(text)
            if text and not text.endswith("\n"):
                sys.stdout.write("\n")
            return 0 if text else 1
        drain(ser_fd, 0.03)
        return 0
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        return 1
    finally:
        if ser_fd is not None:
            try:
                os.close(ser_fd)
            except OSError:
                pass
        if lock_fd is not None:
            release_lock(lock_fd)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
