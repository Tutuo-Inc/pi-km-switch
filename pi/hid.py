"""Report bodies are shared by USB and HIDP. Only USB boot keyboard omits ID."""
import struct

KEYS = bytes.fromhex("""
05 01 09 06 a1 01 05 07 19 e0 29 e7 15 00 25 01 75 01 95 08 81 02
95 01 75 08 81 01 95 05 75 01 05 08 19 01 29 05 91 02 95 01 75 03 91 01
95 06 75 08 15 00 26 ff 00 05 07 19 00 2a ff 00 81 00 c0""")
POINTER = bytes.fromhex("""
05 01 09 02 a1 01 85 02 09 01 a1 00 05 09 19 01 29 05 15 00 25 01
95 05 75 01 81 02 95 01 75 03 81 01 05 01 09 30 09 31 16 01 80 26 ff 7f
75 10 95 02 81 06 09 38 15 81 25 7f 75 08 95 01 81 06 05 0c 0a 38 02 81 06 c0 c0
05 0c 09 01 a1 01 85 03 15 00 26 ff 03 19 00 2a ff 03 75 10 95 01 81 00 c0""")
BLUETOOTH = KEYS[:6] + b'\x85\x01' + KEYS[6:] + POINTER
EMPTY = {1: bytes(8), 2: bytes(7), 3: bytes(2)}

# Linux input-event-codes.h -> Keyboard/Keypad usage page
USAGE = dict(enumerate([
    0,41,30,31,32,33,34,35,36,37,38,39,45,46,42,43,
    20,26,8,21,23,28,24,12,18,19,47,48,40,0,4,22,
    7,9,10,11,13,14,15,51,52,53,0,49,29,27,6,25,
    5,17,16,54,55,56,0,85,0,44,57,58,59,60,61,62,
    63,64,65,66,67,83,71,95,96,97,86,92,93,94,87,89,
    90,91,98,99,0,0,100,68,69,135,146,147,138,136,139,0,
    88,0,84,70,0,0,74,82,75,80,79,77,81,78,73,76]))
USAGE.update({117: 103, 119: 72, 124: 137, 127: 101, **dict(zip(range(183,195), range(104,116)))})
MEDIA = {113: 226, 114: 234, 115: 233, 163: 181, 164: 205, 165: 182,
         166: 183, 172: 547, 224: 112, 225: 111}


def reports(held, swap, motion):
    mods = [29,42,56,125,97,54,100,126] if not swap else [29,42,125,56,97,54,126,100]
    mask = sum(1 << i for i, c in enumerate(mods) if c in held)
    keys = sorted(USAGE[c] for c in held if USAGE.get(c))
    buttons = sum(1 << i for i in range(5) if 272+i in held)
    return {1: bytes([mask, 0] + (keys if len(keys) <= 6 else [1]*6)).ljust(8, b'\0'),
            2: struct.pack('<Bhhbb', buttons, *motion),
            3: struct.pack('<H', max((MEDIA.get(c, 0) for c in held), default=0))}


if __name__ == '__main__':
    import sys
    sys.stdout.buffer.write(KEYS if sys.argv[1] == 'kbd' else POINTER)
