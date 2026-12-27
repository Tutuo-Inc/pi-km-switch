import asyncio
import errno
import json
import socket
import time
from pathlib import Path

from dbus_fast import BusType, Message, MessageType, Variant
from dbus_fast.aio import MessageBus
from hid import EMPTY
import sdp

ADAPTER = '/org/bluez/hci0'
AGENT = 'org.bluez.AgentManager1'
HID = '00001124-0000-1000-8000-00805f9b34fb'
STATE = Path('/var/lib/km-switch/slots.json')
SOL_BT, SECURITY, POWER = 274, 4, 9
CTRL, INTR = 17, 19
# The computer answered and turned us down. Anything else says nothing about its key.
REFUSED = {'EACCES', 'EBADE', 'ELOOP', 'ECONNREFUSED', 'ECONNABORTED', 'ECONNRESET'}
STREAK = 7  # refusals in a row, about half a minute, longer than a computer takes to start Bluetooth


def channel():
    s = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_SEQPACKET, socket.BTPROTO_L2CAP)
    s.setblocking(False)
    s.setsockopt(SOL_BT, SECURITY, b'\x03\x00')  # HIGH: authenticated encryption
    s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 2048)
    return s


def address(path):
    return path.split('/dev_')[-1].replace('_', ':')


class Radio:
    def __init__(self, swap):
        # Slot: address, name and type, which is None until someone chooses one.
        state = json.loads(STATE.read_text()) if STATE.exists() else {}
        self.hosts = {int(n): [*v, None][:3] for n, v in state.items()}
        self.default, self.swap = tuple(swap), list(swap)  # the router reads self.swap
        self.types()
        self.refusals, self.stuck = {}, False
        self.links, self.retry, self.bonded = {}, {}, set()
        self.window = self.prompt = self.candidate = self.owner = self.address = None
        self.ready = self.registered = self.opening = self.answered = self.failed = False
        self.done = None
        self.loop = asyncio.get_running_loop()

    def status(self):
        unassigned = self.bonded - {host[0] for host in self.hosts.values()}
        # Without the adapter's address we have not read its bonds yet.
        repair = [n for n, (addr, *_) in self.hosts.items() if self.refusing(addr)
                  or self.ready and self.address and addr not in self.bonded]
        return dict(bluez=self.ready, address=self.address, pairing=self.window,
                    hosts={n: host[:2] for n, host in self.hosts.items()},  # older apps read the last one as the name
                    types={n: self.kind(n) for n in self.hosts}, repair=repair,
                    seconds=max(0, round(self.deadline-time.monotonic())) if self.window and self.registered else None,
                    failed=self.failed, paired=self.done,
                    unassigned=[] if self.window else sorted(unassigned),
                    passkey_requested=bool(self.prompt),
                    connected=[n for n, link in self.links.items() if INTR in link and CTRL in link])

    def refusing(self, addr):
        return self.refusals.get(addr, 0) >= STREAK

    def kind(self, n):
        return 'mac' if self.swap[n] else 'pc'

    def types(self):
        self.swap[:] = self.default
        for n, (_, _, kind) in self.hosts.items():
            if kind:
                self.swap[n] = kind == 'mac'

    def save(self, hosts):
        """The running table changes only once the new one is on the card."""
        tmp = STATE.with_suffix('.new')
        tmp.write_text(json.dumps(hosts))
        tmp.replace(STATE)
        self.hosts = hosts
        self.types()

    @property
    def busy(self):
        return bool(self.window or self.opening or self.registered)

    def pair_free(self):
        if self.ready and not self.busy:
            for n in range(2, 6):
                if n not in self.hosts:
                    self.pair(n, '')
                    break

    def pair(self, n, name, kind=None):
        """A paired slot keeps its entry, so that it can be paired again later if this fails."""
        if not self.ready or self.busy:
            raise ValueError
        if n in self.hosts:
            self.release(n)
        self.window, self.label, self.type = n, name, kind
        self.deadline = time.monotonic()+120
        self.candidate = self.owner = self.done = None
        self.answered = self.failed = False

    def end(self):
        """No computer came. The controller may be in its lockout, see cycle()."""
        self.stuck |= bool(self.window and self.registered)
        if self.prompt:
            # Unanswered, BlueZ waits on. A pairing that the Pi began then holds up its other commands.
            self.bus.send(Message.new_error(self.prompt, 'org.bluez.Error.Canceled', 'closed'))
        self.window = self.prompt = self.candidate = None
        self.number = self.count = 0

    async def cancel(self):
        self.end()
        while self.opening or self.registered:
            await asyncio.sleep(.05)

    def release(self, n):
        """n is about to mean another computer, or none. Input waits for a shortcut, not for this Mac."""
        if self.r.slot == n:
            self.r.switch(0)
        self.r.fence()
        self.drop(n)

    def unlist(self, n):
        """The computer of n is gone from there. Tab must not lead to whatever comes next."""
        self.release(n)
        if self.r.previous == n:
            self.r.previous = 0

    async def forget(self, n):
        addr = self.hosts[n][0]
        if self.busy:
            raise ValueError
        self.save({slot: host for slot, host in self.hosts.items() if slot != n})
        self.unlist(n)
        self.refusals.pop(addr, None)
        if addr in self.bonded:
            await self.unbond(addr)

    def rename(self, n, name):
        addr, _, kind = self.hosts[n]
        self.save({**self.hosts, n: [addr, name, kind]})

    def retype(self, n, kind):
        self.save({**self.hosts, n: [*self.hosts[n][:2], kind]})

    def move(self, n, to):
        """Drop both links. Whatever was on its way to a number must not reach its next owner."""
        if n not in self.hosts or n == to or self.busy:
            raise ValueError
        new = {to if slot == n else n if slot == to else slot:
               [*host[:2], self.kind(slot)] if slot in (n, to) else host  # the default belongs to the number
               for slot, host in self.hosts.items()}
        self.save(new)
        self.release(n)
        self.release(to)
        self.r.led[n], self.r.led[to] = self.r.led[to], self.r.led[n]
        self.r.previous = {n: to, to: n}.get(self.r.previous, self.r.previous)

    async def unbond(self, addr):
        await self.call(ADAPTER, 'org.bluez.Adapter1', 'RemoveDevice', 'o',
                        [ADAPTER+'/dev_'+addr.replace(':', '_')])
        self.bonded.discard(addr)

    async def call(self, path, interface, member, signature='', body=None):
        msg = Message(destination='org.bluez', path=path, interface=interface,
                      member=member, signature=signature, body=body or [])
        reply = await asyncio.wait_for(self.bus.call(msg), 5)
        if reply.message_type == MessageType.ERROR or reply.sender != self.bluez_bus:
            raise RuntimeError(member)
        return reply.body

    async def prop(self, k, value):
        v = Variant('s' if isinstance(value, str) else 'b', value)
        await self.call(ADAPTER, 'org.freedesktop.DBus.Properties', 'Set', 'ssv',
                        ['org.bluez.Adapter1', k, v])

    def agent(self, msg):
        if (msg.message_type != MessageType.METHOD_CALL or msg.path != '/km'
                or msg.sender != self.bluez_bus or msg.interface != 'org.bluez.Agent1'):
            return False
        if msg.member in ('Cancel', 'Release'):
            self.failed |= bool(self.prompt)
            self.prompt, self.candidate = None, self.owner  # free again, unless digits went out
            self.number = self.count = 0
            return Message.new_method_return(msg)
        if self.window and time.monotonic() < self.deadline and msg.body:
            addr = address(msg.body[0])
            # One computer at a time. Once it got digits, nobody else for the rest of the window.
            if (msg.member == 'RequestPasskey' and self.candidate in (None, addr) and not self.prompt
                    and addr not in self.bonded):
                self.r.reset()
                self.candidate, self.prompt = addr, msg
                self.answered = self.failed = False
                self.number = self.count = 0
                return True  # delayed D-Bus reply, only to bluetoothd
            if (msg.member == 'AuthorizeService' and addr == self.candidate
                    and msg.body[1] == HID):
                return Message.new_method_return(msg)
        return Message.new_error(msg, 'org.bluez.Error.Rejected', 'closed')

    def digit(self, code):
        if not self.window or time.monotonic() >= self.deadline:
            return
        if 2 <= code <= 11 and self.count < 6:
            self.number = 10*self.number + (code-1) % 10
            self.count += 1
        elif code == 14:
            self.number = self.count = 0
        elif code == 28 and self.count == 6:
            self.answer(self.number)

    def answer(self, number):
        """Typed on the keyboard, or entered in the settings window."""
        if not self.window or not self.prompt or time.monotonic() >= self.deadline:
            raise ValueError
        self.bus.send(Message.new_method_return(self.prompt, 'u', [number]))
        self.owner = self.candidate
        self.prompt, self.number, self.count = None, 0, 0
        self.answered = True
        self.deadline = max(self.deadline, time.monotonic()+15)  # let this one finish

    async def insist(self, name):
        """Turn it on. BlueZ says Busy while its own change of the same setting waits in its queue. For
        Pairable it makes one with the default agent, behind the hang-up of a computer that pairs again."""
        end = time.monotonic()+10
        while self.window:
            try:
                return await self.prop(name, True)
            except (TimeoutError, RuntimeError):
                if time.monotonic() >= end:
                    raise
                await asyncio.sleep(.2)

    async def policy(self):
        """BlueZ sets its own class and link policy whenever the radio powers up."""
        proc = await asyncio.create_subprocess_exec('/usr/bin/hciconfig','hci0','class','0x0005c0')
        if await proc.wait():
            raise RuntimeError('class')
        policy = await asyncio.create_subprocess_exec('/usr/bin/hciconfig', 'hci0', 'lp',
                                                      'RSWITCH,SNIFF')
        if await policy.wait():
            print('Controller rejected sniff policy')

    async def cycle(self):
        """After repeated failures the controller refuses even new pairings until it loses power."""
        for n in list(self.links):
            self.drop(n)
        await self.prop('Powered', False)
        await asyncio.sleep(3)
        await self.prop('Powered', True)
        await self.policy()
        self.stuck = False
        print('Bluetooth restarted for pairing')

    async def open(self):
        if self.stuck:
            await self.cycle()
            if not self.window:
                return
        # BlueZ lets a computer pair only once its old key is gone. Keys without a slot go too.
        while old := self.bonded - {host[0] for n, host in self.hosts.items() if n != self.window}:
            await self.unbond(old.pop())
        if not self.window:
            return
        self.registered = True
        await self.call('/org/bluez', AGENT, 'RegisterAgent', 'os', ['/km','KeyboardOnly'])
        await self.call('/org/bluez', AGENT, 'RequestDefaultAgent', 'o', ['/km'])
        for name in ('Pairable', 'Discoverable'):
            await self.insist(name)
        self.deadline = time.monotonic()+120

    def paired(self):
        # It may come from another slot that had lost its key.
        gone = [n for n, host in self.hosts.items() if host[0] == self.candidate and n != self.window]
        old = self.hosts.get(self.window, [None, self.label, self.type])
        self.save({**{n: host for n, host in self.hosts.items() if n not in gone},
                   self.window: [self.candidate, *old[1:]]})
        for n in gone:
            self.unlist(n)
        if old[0] != self.candidate and self.window in (self.r.slot, self.r.previous):
            self.unlist(self.window)  # nobody chose this computer yet
        elif self.r.slot == self.window:
            self.r.reset()
        self.refusals.pop(old[0], None)
        self.refusals.pop(self.candidate, None)
        self.retry[self.window] = time.monotonic()+2
        self.done, self.window = self.window, None

    async def sync(self):
        objs, = await self.call('/', 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')
        own = objs.get(ADAPTER, {}).get('org.bluez.Adapter1', {}).get('Address')
        self.address = own.value if own else None
        devices = {address(p): obj.get('org.bluez.Device1', {}) for p, obj in objs.items()
                   if p.startswith(ADAPTER+'/dev_')}
        self.bonded = {addr for addr, dev in devices.items() if (b := dev.get('Bonded')) and b.value}
        if self.window and self.candidate in self.bonded and not self.prompt:
            self.paired()
        if self.window and self.answered:
            link = devices.get(self.candidate, {}).get('Connected')
            if not link or not link.value:  # it hung up without a key: wrong digits, or cancelled there
                self.answered, self.failed = False, True
        if self.window and time.monotonic() >= self.deadline:
            self.end()
        if self.window and not self.registered:
            self.opening = True
            try:
                await self.open()
            except (TimeoutError, RuntimeError):
                # Cancelled meanwhile, nothing left to open. But the radio may be off: then start over.
                if self.window or self.stuck:
                    raise
            finally:
                self.opening = False
        for n, (addr, *_) in self.hosts.items():
            if addr not in self.bonded:
                self.drop(n)
            elif (n not in self.links and time.monotonic() >= self.retry.get(n, 0)
                  # More refusals could bring the lockout back while a computer pairs.
                  and not (self.window and self.refusing(addr))):
                self.links[n] = {}
                asyncio.create_task(self.dial(n, addr, self.links[n]))
        # Last, so that a slow BlueZ holds up nothing above.
        if not self.window and self.registered:
            await self.prop('Discoverable', False)
            await self.prop('Pairable', False)
            try:
                await self.call('/org/bluez', AGENT, 'UnregisterAgent', 'o', ['/km'])
            except RuntimeError:
                pass  # an attempt that timed out got through after all
            self.registered = False

    async def run(self, router):
        self.r = router
        self.bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
        servers = []
        try:
            self.bluez_bus, = (await self.bus.call(Message(destination='org.freedesktop.DBus',
                path='/org/freedesktop/DBus', interface='org.freedesktop.DBus',
                member='GetNameOwner', signature='s', body=['org.bluez']))).body
            self.bus.add_message_handler(self.agent)
            await self.prop('Powered', True)
            await self.prop('Discoverable', False)
            await self.prop('Pairable', False)
            await self.prop('Alias', 'kmswitch')
            record = sdp.record()
            await self.call('/org/bluez', 'org.bluez.ProfileManager1', 'RegisterProfile', 'osa{sv}',
                            ['/hid', HID, {'ServiceRecord': Variant('s', record),
                                          'Role': Variant('s', 'server')}])
            await self.policy()
            for psm in (CTRL, INTR):
                s = channel()
                servers.append(s)
                s.bind(('00:00:00:00:00:00', psm))
                s.listen(5)
                self.loop.add_reader(s, self.accept, s, psm)
            self.ready = True
            print('Bluetooth ready')
            failing = None
            while True:
                try:
                    await self.sync()
                    failing = None
                except (TimeoutError, RuntimeError):
                    # BlueZ can be slow or busy while a window closes. Giving up at once would drop every
                    # computer. Nothing can pair meanwhile: the agent refuses without a window.
                    if self.window and time.monotonic() >= self.deadline:
                        self.end()
                    failing = failing or time.monotonic()
                    if self.window or not self.registered or time.monotonic() >= failing+20:
                        raise
                await asyncio.sleep(.1 if self.window or self.registered else .5)
        except RuntimeError as exc:
            # Only our fixed D-Bus operation names, never arguments or replies.
            if str(exc) in ('RegisterProfile','RegisterAgent','RequestDefaultAgent','class',
                            'Set','GetManagedObjects','RemoveDevice','UnregisterAgent'):
                print('BlueZ failed:', str(exc))
            raise
        finally:
            self.end()
            self.ready = self.registered = False
            for s in servers:
                self.loop.remove_reader(s)
                s.close()
            for n in list(self.links):
                self.drop(n)
            try:
                for name in ('Discoverable', 'Pairable'):
                    try:
                        await self.prop(name, False)
                    except Exception:
                        print('BlueZ failed: Set')
            finally:
                self.bus.disconnect()

    def drop(self, n):
        for s in self.links.pop(n, {}).values():
            self.loop.remove_reader(s)
            s.close()
        self.retry[n] = time.monotonic()+4
        self.r.pending[n].update(EMPTY)
        if self.r.slot == n:
            self.r.motion = [0]*4

    async def dial(self, n, addr, link):
        for psm in (CTRL, INTR):
            s = channel()
            try:
                await asyncio.wait_for(self.loop.sock_connect(s, (addr, psm)), 6)
            except OSError as exc:
                s.close()
                self.stuck |= exc.errno == errno.ELOOP
                if self.links.get(n) is link and psm not in link:
                    self.drop(n)
                    self.refused(n, addr, exc.errno)
                return
            if self.links.get(n) is not link or psm in link:
                s.close()
                return
            if not self.attach(n, psm, s):
                return

    def refused(self, n, addr, code):
        name = errno.errorcode.get(code)
        if name in REFUSED:
            self.refusals[addr] = count = self.refusals.get(addr, 0)+1
            if count == STREAK:
                print(f'Computer {n} keeps refusing the connection ({name}), pair it again')
            self.retry[n] = time.monotonic() + min(60, 4 * 2**max(0, count-STREAK+1))
        elif not self.refusing(addr):
            self.refusals.pop(addr, None)  # asleep, away or anything else: not in a row any more

    def accept(self, server, psm):
        s, (addr, _) = server.accept()
        s.setblocking(False)
        self.admit(addr, psm, s, 10)

    def admit(self, addr, psm, s, attempts):
        # The authenticated channel may arrive before BlueZ publishes Bonded.
        if self.window and self.candidate == addr and attempts:
            self.loop.call_later(.1, self.admit, addr, psm, s, attempts-1)
            return
        for n, (peer, *_) in self.hosts.items():
            if self.ready and addr == peer and addr in self.bonded:
                if psm not in self.links.setdefault(n, {}):
                    self.attach(n, psm, s)
                    return
        s.close()

    def attach(self, n, psm, s):
        if n in self.hosts:
            self.refused(n, self.hosts[n][0], None)  # it let us in: earlier refusals were not in a row
        try:
            level, size = s.getsockopt(SOL_BT, SECURITY, 2)
            secure = level >= 3 and size == 16
        except (OSError, ValueError):
            secure = False
        if not secure:
            s.close()
            self.drop(n)
            return False
        self.links[n][psm] = s
        self.loop.add_reader(s, self.receive, n, psm, s)
        if len(self.links[n]) == 1:
            self.loop.call_later(10, self.expire, n, self.links[n])
        elif n in self.hosts:
            self.refusals.pop(self.hosts[n][0], None)
        return True

    def expire(self, n, link):
        if self.links.get(n) is link and len(link) < 2:
            self.drop(n)

    def receive(self, n, psm, s):
        try:
            pkt = s.recv(128)
            if not pkt or pkt[0] == 0x15:
                self.drop(n)
                return
            if pkt[:2] in (b'\xa2\x01', b'\x52\x01') and len(pkt) >= 3:
                self.r.led[n] = pkt[2]
            if psm == CTRL and pkt[0] >> 4 != 1:
                response = {0x52: b'\0', 0x60: b'\xa0\x01', 0x71: b'\0'}.get(pkt[0], b'\x03')
                if pkt[0] & 0xf3 == 0x41 and len(pkt)>1 and pkt[1] in EMPTY:
                    response = bytes([0xa1, pkt[1]]) + EMPTY[pkt[1]]
                s.send(response)
        except BlockingIOError:
            pass
        except OSError:
            self.drop(n)

    def send(self, n, rid, body):
        link = self.links.get(n)
        if not link or len(link) != 2:
            return False
        s = link[INTR]
        try:
            # Linux allows idle ACLs to sniff, force active on selected traffic.
            s.setsockopt(SOL_BT, POWER, bytes([n == self.r.slot]))
            return s.send(bytes([0xa1, rid])+body) == 2+len(body)
        except BlockingIOError:
            return False
        except OSError:
            self.drop(n)
            return False
