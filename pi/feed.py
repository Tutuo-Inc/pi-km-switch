"""One private SSH stream. Check routing in the same event loop as Router.switch."""
import asyncio
import os
import select
import socket
import struct
import time

from hid import MEDIA, USAGE

# HID page/usage -> evdev. Undo the Mac keyboard layout before Router's PC mapping.
KEYS = {7: {v: k for k, v in USAGE.items() if v},
        9: {i+1: 272+i for i in range(5)}, 12: {v: k for k, v in MEDIA.items()}}
KEYS[7].update(enumerate([29,42,125,56,97,54,126,100], 224))
REL = {(1,48): 0, (1,49): 1, (1,56): 8, (12,568): 6}
HEADER = struct.Struct('>IBB')  # routing generation, switch (0 = poll), record count
EVENT = struct.Struct('>BHh')
STATUS = struct.Struct('>IBBB')  # generation, active, connected mask, refused slot


def translate(packet, write):
    for page, usage, value in EVENT.iter_unpack(packet):
        if (page, usage) in REL:
            write(2, REL[page, usage], value)
        elif (code := KEYS.get(page, {}).get(usage)) and value in (0, 1):
            write(1, code, value)


async def serve(reader, writer, router, radio):
    device = object()
    moved = False

    def write(kind, code, value):
        if router.generation != generation or router.slot == 1 or router.slot not in radio.links:
            return
        if radio.prompt:
            if kind == value == 1:
                radio.digit(code)
        elif kind == 2:
            router.relative(code, value)
        else:
            # The Mac has its own hotkeys. Caps Lock from there is just Caps Lock.
            router.key(device, code, value, time.monotonic(), hotkeys=False)

    if router.feeding:
        return
    router.feeding = True
    try:
        while True:
            async with asyncio.timeout(2):
                generation, target, count = HEADER.unpack(await reader.readexactly(HEADER.size))
                packet = await reader.readexactly(count * EVENT.size)
                connected = radio.status()['connected']
                refused = 0
                if target and generation == router.generation:
                    if target in connected:
                        moved |= router.slot == 1
                        router.switch(target)
                    else:
                        refused = target
                elif router.slot in connected:
                    translate(packet, write)
                writer.write(STATUS.pack(router.generation, router.slot,
                                         sum(1 << n for n in connected), refused))
                await writer.drain()
    finally:
        router.feeding = False
        if moved:
            router.switch(1)
        router.remove(device)


def disable_dumps():
    import resource
    import sys
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if sys.platform == 'linux':
        # A piped core_pattern can ignore RLIMIT_CORE.
        import ctypes
        if ctypes.CDLL(None).prctl(4, 0, 0, 0, 0):  # PR_SET_DUMPABLE
            raise SystemExit(1)


def relay(path='/run/km-switch/control'):
    disable_dumps()
    first = os.read(0, 512)  # the Mac keeps an idle link ready; the daemon hears of it only once it is used
    if not first:
        return
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(path)
        s.sendall(b'feed\n' + first)
        while True:
            for src in select.select([0, s], [], [])[0]:
                data = os.read(0, 512) if src == 0 else s.recv(512)
                if not data:
                    return
                if src == 0:
                    s.sendall(data)
                elif os.write(1, data) != len(data):
                    return


if __name__ == '__main__':
    try:
        relay()
    except BaseException:
        raise SystemExit(1) from None
