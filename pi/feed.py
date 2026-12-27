"""One private SSH stream. Check routing in the same event loop as Router.switch."""
import asyncio
import os
import select
import socket
import struct
import time

from hid import ALT_GUI, AXES, KEYBOARD

# The pairing prompt still consumes Linux codes for digits, backspace and return.
DIGITS = {KEYBOARD[c]: c for c in (*range(2, 12), 14, 28)}
HEADER = struct.Struct('>IBB')  # routing generation, switch (0 = poll), record count
EVENT = struct.Struct('>BHh')
STATUS = struct.Struct('>IBBB')  # generation, active, connected mask, refused slot


def translate(packet, write):
    for page, usage, value in EVENT.iter_unpack(packet):
        if (page, usage) in AXES:
            write(2, (page, usage), value)
        elif value not in (0, 1):
            continue
        elif page == 7 and 4 <= usage <= 255:
            # Normalize Mac modifier positions before the per-slot swap.
            write(1, (7, ALT_GUI.get(usage, usage)), value)
        elif page == 12 and 1 <= usage <= 0x3FF or page == 9 and 1 <= usage <= 8:
            write(1, (page, usage), value)


async def serve(reader, writer, router, radio):
    device = object()

    def write(kind, key, value):
        if router.generation != generation or router.slot == 1 or router.slot not in radio.links:
            return
        if radio.prompt:
            if key[0] == 7 and value == 1 and key[1] in DIGITS:
                radio.digit(DIGITS[key[1]])
        elif kind == 2:
            router.relative(key, value)
        else:
            # The Mac has its own hotkeys. Caps Lock from there is just Caps Lock.
            router.key(device, key, value, time.monotonic(), hotkeys=False)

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
                        # Back to this Mac, or nowhere, once the Mac is done with it.
                        home = router.slot if router.slot < 2 else router.lent
                        router.switch(target)
                        router.lent = home
                    else:
                        refused = target
                elif router.slot in connected:
                    translate(packet, write)
                # Nowhere reads as this Mac on the wire: the app then takes its own keyboard back.
                writer.write(STATUS.pack(router.generation, router.slot or 1,
                                         sum(1 << n for n in connected), refused))
                await writer.drain()
    finally:
        router.feeding = False
        if router.lent is not None:  # nobody chose otherwise, at the Pi or by parking it
            router.switch(router.lent)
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
