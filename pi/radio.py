import asyncio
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


def channel():
    s = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_SEQPACKET, socket.BTPROTO_L2CAP)
    s.setblocking(False)
    s.setsockopt(SOL_BT, SECURITY, b'\x03\x00')  # HIGH: authenticated encryption
    s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 2048)
    return s


def address(path):
    return path.split('/dev_')[-1].replace('_', ':')


class Radio:
    def __init__(self):
        self.hosts = {int(n): v for n, v in json.loads(STATE.read_text()).items()} if STATE.exists() else {}
        self.links, self.retry, self.bonded = {}, {}, set()
        self.window = self.prompt = self.candidate = self.address = None
        self.ready = self.registered = False
        self.loop = asyncio.get_running_loop()

    def status(self):
        unassigned = self.bonded - {addr for addr, _ in self.hosts.values()}
        return dict(bluez=self.ready, address=self.address, hosts=self.hosts, pairing=self.window,
                    unassigned=[] if self.window else sorted(unassigned),
                    passkey_requested=bool(self.prompt),
                    connected=[n for n, link in self.links.items() if INTR in link and CTRL in link])

    def save(self):
        tmp = STATE.with_suffix('.new')
        tmp.write_text(json.dumps(self.hosts))
        tmp.replace(STATE)

    def pair_free(self):
        if self.ready and not self.window and not self.registered:
            for n in range(2, 6):
                if n not in self.hosts:
                    self.pair(n, '')
                    break

    def pair(self, n, name):
        if not self.ready or self.window or self.registered or n in self.hosts:
            raise ValueError
        self.window, self.label, self.deadline = n, name, time.monotonic()+120
        self.candidate = None

    async def forget(self, n):
        addr = self.hosts[n][0]
        if self.r.slot == n:
            self.r.switch(1)
        self.drop(n)
        del self.hosts[n]
        self.save()
        await self.unbond(addr)

    async def unbond(self, addr):
        await self.call(ADAPTER, 'org.bluez.Adapter1', 'RemoveDevice', 'o',
                        [ADAPTER+'/dev_'+addr.replace(':', '_')])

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
            self.prompt = self.candidate = None
            self.number = self.count = 0
            return Message.new_method_return(msg)
        if self.window and time.monotonic() < self.deadline and msg.body:
            addr = address(msg.body[0])
            if (msg.member == 'RequestPasskey' and not self.candidate
                    and addr not in self.bonded):
                self.r.reset()
                self.candidate, self.prompt = addr, msg
                self.number = self.count = 0
                return True  # delayed D-Bus reply, only to bluetoothd
            if (msg.member == 'AuthorizeService' and addr == self.candidate
                    and msg.body[1] == HID):
                return Message.new_method_return(msg)
        return Message.new_error(msg, 'org.bluez.Error.Rejected', 'closed')

    def digit(self, code):
        if time.monotonic() >= self.deadline:
            return
        if 2 <= code <= 11 and self.count < 6:
            self.number = 10*self.number + (code-1) % 10
            self.count += 1
        elif code == 14:
            self.number = self.count = 0
        elif code == 28 and self.count == 6:
            self.answer(self.number)

    def answer(self, number):
        """Typed on the keyboard, or entered in the pairing terminal."""
        if not self.prompt or time.monotonic() >= self.deadline:
            raise ValueError
        self.bus.send(Message.new_method_return(self.prompt, 'u', [number]))
        self.prompt, self.number, self.count = None, 0, 0
        self.deadline = max(self.deadline, time.monotonic()+15)  # let this one finish

    async def sync(self):
        objs, = await self.call('/', 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')
        if own := objs.get(ADAPTER, {}).get('org.bluez.Adapter1', {}).get('Address'):
            self.address = own.value
        self.bonded = {address(p) for p, obj in objs.items() if p.startswith(ADAPTER+'/dev_')
                       and (b := obj.get('org.bluez.Device1', {}).get('Bonded')) and b.value}
        if self.window and self.candidate in self.bonded and not self.prompt:
            if self.r.slot == self.window:
                self.r.reset()
            self.hosts[self.window] = [self.candidate, self.label]
            self.save()
            self.retry[self.window] = time.monotonic()+2
            self.window = None
        if self.window and time.monotonic() >= self.deadline:
            self.window = None
        if self.window and not self.registered:
            await self.call('/org/bluez', AGENT, 'RegisterAgent', 'os', ['/km','KeyboardOnly'])
            self.registered = True
            await self.call('/org/bluez', AGENT, 'RequestDefaultAgent', 'o', ['/km'])
            await self.prop('Pairable', True)
            await self.prop('Discoverable', True)
        if not self.window and self.registered:
            self.prompt = self.candidate = None
            self.number = self.count = 0
            await self.prop('Discoverable', False)
            await self.prop('Pairable', False)
            await self.call('/org/bluez', AGENT, 'UnregisterAgent', 'o', ['/km'])
            self.registered = False
        for n, (addr, _) in self.hosts.items():
            if addr not in self.bonded:
                self.drop(n)
            elif n not in self.links and time.monotonic() >= self.retry.get(n, 0):
                self.links[n] = {}
                asyncio.create_task(self.dial(n, addr, self.links[n]))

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
            proc = await asyncio.create_subprocess_exec('/usr/bin/hciconfig','hci0','class','0x0005c0')
            if await proc.wait():
                raise RuntimeError('class')
            policy = await asyncio.create_subprocess_exec('/usr/bin/hciconfig', 'hci0', 'lp',
                                                          'RSWITCH,SNIFF')
            if await policy.wait():
                print('Controller rejected sniff policy')
            for psm in (CTRL, INTR):
                s = channel()
                servers.append(s)
                s.bind(('00:00:00:00:00:00', psm))
                s.listen(5)
                self.loop.add_reader(s, self.accept, s, psm)
            self.ready = True
            print('Bluetooth ready')
            while True:
                await self.sync()
                await asyncio.sleep(.1 if self.window else .5)
        except RuntimeError as exc:
            # Only our fixed D-Bus operation names, never arguments or replies.
            if str(exc) in ('RegisterProfile','RegisterAgent','RequestDefaultAgent','class',
                            'Set','GetManagedObjects','UnregisterAgent'):
                print('BlueZ failed:', str(exc))
            raise
        finally:
            self.ready = self.registered = False
            self.window = self.candidate = self.prompt = None
            self.number = self.count = 0
            for s in servers:
                self.loop.remove_reader(s)
                s.close()
            for n in list(self.links):
                self.drop(n)
            try:
                await self.prop('Discoverable', False)
                await self.prop('Pairable', False)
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
            except OSError:
                s.close()
                if self.links.get(n) is link and psm not in link:
                    self.drop(n)
                return
            if self.links.get(n) is not link or psm in link:
                s.close()
                return
            if not self.attach(n, psm, s):
                return

    def accept(self, server, psm):
        s, (addr, _) = server.accept()
        s.setblocking(False)
        self.admit(addr, psm, s, 10)

    def admit(self, addr, psm, s, attempts):
        # The authenticated channel may arrive before BlueZ publishes Bonded.
        if self.window and self.candidate == addr and attempts:
            self.loop.call_later(.1, self.admit, addr, psm, s, attempts-1)
            return
        for n, (peer, _) in self.hosts.items():
            if self.ready and addr == peer and addr in self.bonded:
                if psm not in self.links.setdefault(n, {}):
                    self.attach(n, psm, s)
                    return
        s.close()

    def attach(self, n, psm, s):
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
