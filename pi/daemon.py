import asyncio
import json
import logging
import os
from pathlib import Path
import re
import signal
import time
import tomllib

import feed
from hid import AXES, EMPTY, REL, LINUX, REPORT, reports

CONTROL = '/run/km-switch/control'


def config(names, path='km.toml'):
    with open(path, 'rb') as f:
        cfg = tomllib.load(f)
    swap, h = cfg['swap_alt_gui'], cfg['hotkeys']
    codes = [LINUX.get(names[k]) for k in [h['prefix'], h['previous'], h['pair'], *h['slots']]]
    if (len(swap) != 5 or any(type(b) is not bool for b in swap)
            or len(codes) != 8 or None in codes or len(set(codes)) != 8):
        raise ValueError('invalid km.toml')
    return [False, *swap], codes


class Router:
    def __init__(self, settings, send, pair):
        self.swap, (self.prefix, self.back, self.pairkey, *self.slots) = settings
        self.send, self.pair = send, pair
        self.slot, self.previous = 1, 1
        self.generation, self.feeding = 0, False
        self.held = set()
        self.leader = self.timer = self.tap_until = None
        self.led = [0]*6
        self.pending = {n: set(EMPTY) for n in range(1, 6)}
        self.dirty = set()
        self.motion = [0]*4
        self.next_move = self.last_move = 0

    def reset(self):
        self.held.clear()
        self.motion = [0]*4
        self.dirty.clear()
        self.leader = self.timer = self.tap_until = None
        self.pending[self.slot].update(EMPTY)
        self.flush()

    def switch(self, n):
        if n != self.slot:
            self.reset()
            self.slot, self.previous = n, self.slot
            self.generation += 1

    def remove(self, dev):
        if dev == self.leader:
            self.leader = self.timer = None
        if self.timer and self.timer[0][0] == dev:
            self.timer = None
        for d, code in self.held.copy():
            if d == dev:
                self.held.remove((d, code))
                self.dirty.add(REPORT[code[0]])
        self.flush()

    def key(self, dev, key, down, now, hotkeys=True):
        if down == 2:
            return
        item = dev, key
        if hotkeys and key == self.prefix:
            if down and self.leader is None:
                self.leader, self.tap = dev, True
            elif not down and self.leader == dev:
                self.leader = self.timer = None
                if self.tap:
                    self.tap_until = now + .2  # macOS ignores a shorter Caps Lock press
                    self.flush_keys(self.prefix)
            return
        if hotkeys and down and self.leader is not None:
            self.tap = False
            if key in self.slots or key == self.back:
                # A held prefix still belongs to this keyboard across slot changes.
                leader = self.leader
                self.switch(self.previous if key == self.back else self.slots.index(key)+1)
                self.leader = leader
                return
            if key == self.pairkey:
                self.timer = (item, now + 2)
                return
        if down:
            self.held.add(item)
        else:
            if self.timer and item == self.timer[0]:
                self.timer = None
            if item not in self.held:
                return
            self.held.remove(item)
        self.flush_keys(key)

    def relative(self, key, value):
        if key in AXES:
            self.last_move = time.monotonic()
            i = AXES.index(key)
            limit = 32767 if i < 2 else 127
            self.motion[i] = max(-limit, min(limit, self.motion[i]+value))

    def flush_keys(self, key):
        self.dirty.add(REPORT[key[0]])
        self.flush()

    def flush(self):
        for n, pending in self.pending.items():
            for rid in tuple(pending):
                if self.send(n, rid, EMPTY[rid]):
                    pending.remove(rid)
        if self.dirty:
            held = {k for _, k in self.held}
            if self.tap_until:
                held.add(self.prefix)
            bodies = reports(held, self.swap[self.slot], self.motion)
            for rid in tuple(self.dirty - self.pending[self.slot]):
                if self.send(self.slot, rid, bodies[rid]):
                    self.dirty.remove(rid)
                    if rid == 2:
                        self.motion = [0]*4

    def tick(self, now):
        if self.timer and now >= self.timer[1]:
            self.timer = None
            self.pair()
        if self.tap_until and now >= self.tap_until:
            self.tap_until = None
            self.dirty.add(REPORT[self.prefix[0]])
        if any(self.motion) and now - self.last_move > .05:
            self.motion = [0]*4
        if any(self.motion) and now >= self.next_move:
            self.next_move = now + .008
            self.dirty.add(2)
        self.flush()


class USB:
    def __init__(self):
        self.kbd, self.mouse = [os.open('/dev/hidg'+i, os.O_RDWR | os.O_NONBLOCK)
                                for i in '01']

    def send(self, rid, data):
        try:
            if rid == 1:
                return os.write(self.kbd, data) == len(data)
            return os.write(self.mouse, bytes([rid])+data) == len(data)+1
        except OSError:
            return False


class Inputs:
    def __init__(self, ev, router, radio):
        self.ev, self.r, self.bt = ev, router, radio
        self.devices, self.last_led = {}, {}
        self.loop = asyncio.get_running_loop()

    def scan(self):
        for path in set(self.ev.list_devices()) - self.devices.keys():
            try:
                dev = self.ev.InputDevice(path)
                # Leave a lone power button (116, as on a Pi 5) to the system.
                if not (LINUX.keys() - {116}).intersection(dev.capabilities().get(1, [])):
                    dev.close()
                    continue
                dev.grab()
                self.devices[path] = dev
                self.last_led[path] = None
                self.loop.add_reader(dev.fd, self.read, dev)
            except OSError:
                continue

    def leds(self):
        value = self.r.led[self.r.slot]
        for dev in self.devices.values():
            if self.last_led[dev.path] != value:
                try:
                    for i, bit in enumerate((1, 2, 4)):
                        if i in dev.capabilities().get(17, []):
                            dev.set_led(i, int(bool(value & bit)))
                    self.last_led[dev.path] = value
                except OSError:
                    pass

    def read(self, dev):
        try:
            for e in dev.read():
                if e.type == 0 and e.code == 3:  # SYN_DROPPED
                    self.r.reset()
                elif self.bt.prompt:
                    if e.type == 1 and e.value == 1:
                        self.bt.digit(e.code)
                elif e.type == 1 and e.code in LINUX:
                    self.r.key(dev.path, LINUX[e.code], e.value, time.monotonic())
                elif e.type == 2 and e.code in REL:
                    self.r.relative(REL[e.code], e.value)
        except BlockingIOError:
            pass
        except OSError:
            self.loop.remove_reader(dev.fd)
            self.devices.pop(dev.path)
            self.last_led.pop(dev.path)
            self.r.remove(dev.path)
            dev.close()


async def main():
    import evdev
    from radio import Radio
    loop = asyncio.get_running_loop()
    loop.set_exception_handler(lambda *_: print('event failed'))
    usb, bt = USB(), Radio()
    r = Router(config(evdev.ecodes.ecodes),
               lambda n, i, b: usb.send(i, b) if n == 1 else bt.send(n, i, b),
               bt.pair_free)
    inputs = Inputs(evdev, r, bt)

    async def control(reader, writer):
        try:
            args = (await asyncio.wait_for(reader.readline(), 2)).decode().split()
            if args == ['feed']:
                await feed.serve(reader, writer, r, bt)
                return
            if args == ['status']:
                result = dict(active=r.slot, inputs=len(inputs.devices), **bt.status())
            elif len(args) == 2 and args[0] == 'forget' and args[1] in bt.status()['unassigned']:
                await bt.unbond(args[1])
                result = 'ok'
            elif len(args) == 2 and args[0] == 'passkey' and re.fullmatch('[0-9]{6}', args[1]):
                bt.answer(int(args[1]))
                result = 'ok'
            elif len(args) >= 2 and args[1] in ('1','2','3','4','5'):
                op, n, *label = args
                n = int(n)
                if op == 'switch':
                    r.switch(n)
                elif op == 'pair' and n > 1:
                    bt.pair(n, ' '.join(label))
                elif op == 'forget' and n > 1:
                    await bt.forget(n)
                else:
                    raise ValueError
                result = 'ok'
            else:
                raise ValueError
            writer.write((json.dumps(result, ensure_ascii=False)+'\n').encode())
        except (asyncio.IncompleteReadError, ConnectionError, TimeoutError):
            pass
        except Exception:
            writer.write(b'error: check command, slot and pairing state\n')
        finally:
            writer.close()

    Path(CONTROL).unlink(missing_ok=True)
    server = await asyncio.start_unix_server(control, CONTROL, limit=256)
    os.chmod(CONTROL, 0o660)
    task = asyncio.create_task(bt.run(r))
    loop.add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    scan = 0
    try:
        while True:
            now = time.monotonic()
            if now >= scan:
                scan = now + 1
                inputs.scan()
                if task.done():
                    print('Bluetooth unavailable, retrying')
                    task.exception()
                    task = asyncio.create_task(bt.run(r))
            try:
                if data := os.read(usb.kbd, 8):
                    r.led[1] = data[0]
            except OSError:
                pass
            r.tick(now)
            inputs.leds()
            await asyncio.sleep(.002)
    finally:
        server.close()
        r.reset()


if __name__ == '__main__':
    # asyncio's default exception formatter includes callback arguments.
    logging.disable(logging.CRITICAL)
    try:
        feed.disable_dumps()
        asyncio.run(main())
    except asyncio.CancelledError:
        pass
    except Exception:
        raise SystemExit('km-switch failed to start or run')
