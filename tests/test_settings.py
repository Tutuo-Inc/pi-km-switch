"""What the settings window relies on, with a fake BlueZ, fake sockets and made-up computers."""
import asyncio
import errno
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

pytest.importorskip('dbus_fast')
import daemon
import feed
import hid
import radio
from dbus_fast import Message, MessageType, Variant
from test_input import CAPS, NAMES, SETTINGS, TAB

KEY, THREE = (7, 4), (7, 32)

A, B, C, NEW = ('02:00:00:00:00:0'+n for n in 'ABCD')
OLD = {'2': [A, 'Studio'], '3': [B, 'Laptop'], '4': [C, 'Büro-PC']}


class BlueZ:
    """Answers the D-Bus calls of Radio and remembers them."""
    def __init__(self, *bonded):
        self.devices = {addr: dict(Bonded=True, Connected=False) for addr in bonded}
        self.calls, self.props = [], {}
        self.sent = Mock()
        self.clock, self.slow, self.until, self.waiting = None, None, 0, False

    def stall(self, what, seconds):
        """`what`, a property or a method, gets no answer for so many seconds."""
        self.slow, self.until, self.waiting = what, self.clock.now+seconds, False

    async def call(self, path, interface, member, signature='', body=None):
        self.calls.append((member, *(body or [])))
        if self.slow == (body[1] if member == 'Set' else member):
            if self.clock.now < self.until:
                if self.waiting and member == 'Set':
                    raise RuntimeError(member)  # org.bluez.Error.Busy: the first call is still under way
                self.waiting = True
                self.clock.now += 5  # as long as Radio.call waits
                raise TimeoutError
            if member == 'UnregisterAgent' and self.waiting:
                raise RuntimeError(member)  # DoesNotExist: that first call got through
        if member == 'GetManagedObjects':
            objs = {radio.ADAPTER+'/dev_'+a.replace(':', '_'):
                    {'org.bluez.Device1': {k: Variant('b', v) for k, v in d.items()}}
                    for a, d in self.devices.items()}
            return [{radio.ADAPTER: {'org.bluez.Adapter1': {'Address': Variant('s', '02:00:00:00:00:01')}}, **objs}]
        if member == 'RemoveDevice':
            del self.devices[radio.address(body[0])]
        if member == 'Set':
            self.props[body[1]] = body[2].value
        return []

    def ask(self, bt, addr, member='RequestPasskey'):
        path = radio.ADAPTER+'/dev_'+addr.replace(':', '_')
        self.devices.setdefault(addr, dict(Bonded=False, Connected=True))['Connected'] = True
        return bt.agent(Message(path='/km', interface='org.bluez.Agent1', sender=':1.2',
                                member=member, serial=1, signature='o', body=[path]))


@pytest.fixture
def setup(tmp_path, monkeypatch):
    monkeypatch.setattr(radio, 'STATE', tmp_path/'slots.json')
    clock = SimpleNamespace(now=1000.0)
    monkeypatch.setattr(radio, 'time', SimpleNamespace(monotonic=lambda: clock.now))  # asyncio keeps its own
    ran = []

    async def exec(*args):
        ran.append(args[2])
        return SimpleNamespace(wait=AsyncMock(return_value=0))
    monkeypatch.setattr(radio.asyncio, 'create_subprocess_exec', exec)

    def make(state=OLD, bonded=(A, B, C)):
        if state is not None:
            radio.STATE.write_text(json.dumps(state))
        bt, bus = radio.Radio(SETTINGS[0]), BlueZ(*bonded)
        bus.clock = clock
        frames = []
        bt.r = daemon.Router((bt.swap, SETTINGS[1]), lambda n, i, b: frames.append((n, i, b)) or True, None)
        bt.r.flush()
        bt.ready, bt.bluez_bus, bt.call, bt.bus = True, ':1.2', bus.call, SimpleNamespace(send=bus.sent)
        bt.dial = AsyncMock()
        return SimpleNamespace(bt=bt, bus=bus, frames=frames, clock=clock, ran=ran)
    return make


def powered(bus):
    return [c[3].value for c in bus.calls if c[0] == 'Set' and c[2] == 'Powered']


async def until(check):
    async with asyncio.timeout(5):
        while not check():
            await asyncio.sleep(.01)


def link(bt, n):
    bt.links[n] = {radio.CTRL: Mock(), radio.INTR: Mock()}
    bt.loop = Mock()


def test_old_state_is_read_and_rewritten(setup):
    async def run():
        x = setup()
        await x.bt.sync()
        status = json.loads(json.dumps(x.bt.status()))
        assert status['hosts'] == OLD  # an older app takes the last of two strings as the name
        assert status['types'] == {'2': 'mac', '3': 'mac', '4': 'pc'} and status['repair'] == []
        assert status['pairing'] is None and status['seconds'] is None and status['unassigned'] == []
        assert not [c for c in x.bus.calls if c[0] == 'RemoveDevice']
        assert json.loads(radio.STATE.read_text()) == OLD
        await daemon.edit(x.bt, 'rename', 4, 'Office', 'PC')
        assert json.loads(radio.STATE.read_text()) == {
            '2': [A, 'Studio', None], '3': [B, 'Laptop', None], '4': [C, 'Office PC', None]}
        assert radio.Radio(SETTINGS[0]).hosts == x.bt.hosts
    asyncio.run(run())


def test_type_reaches_the_reports(setup):
    async def run():
        x = setup()
        option = (7, 226)

        def press(n):
            x.bt.r.switch(n)
            x.frames.clear()
            x.bt.r.key('k', option, 1, 0)
            x.bt.r.key('k', option, 0, 0)
            assert {slot for slot, _, _ in x.frames} == {n}
            return x.frames[0][2][0]
        assert (press(2), press(4)) == (8, 4)
        await daemon.edit(x.bt, 'type', 2, 'pc')
        await daemon.edit(x.bt, 'type', 4, 'mac')
        assert (press(2), press(3), press(4)) == (4, 8, 8)
        assert radio.Radio(SETTINGS[0]).swap == x.bt.swap
    asyncio.run(run())


def test_move_swaps_and_never_leaves_input_behind(setup):
    async def run():
        x = setup()
        await daemon.edit(x.bt, 'move', 4, '5')  # a free number, and the PC stays a PC
        assert x.bt.hosts == {2: [A, 'Studio', None], 3: [B, 'Laptop', None], 5: [C, 'Büro-PC', 'pc']}
        link(x.bt, 2)
        x.bt.r.switch(2)
        x.bt.r.key('k', (7, 4), 1, 0)
        generation = x.bt.r.generation
        await daemon.edit(x.bt, 'move', 5, '2')
        assert x.bt.hosts == {2: [C, 'Büro-PC', 'pc'], 3: [B, 'Laptop', None], 5: [A, 'Studio', 'mac']}
        assert x.bt.status()['types'] == {2: 'pc', 3: 'mac', 5: 'mac'}
        assert x.bt.r.slot == 0 and x.bt.r.previous == 5 and x.bt.r.generation > generation
        # A request on its way meant the old owner, also when neither computer is in use.
        for command in (('move', 2, '3'), ('forget', 2), ('pair', 3)):
            generation = x.bt.r.generation
            await daemon.edit(x.bt, *command)
            assert x.bt.r.slot == 0 and x.bt.r.generation > generation
        assert not x.bt.r.held and not x.bt.links
    asyncio.run(run())


@pytest.mark.parametrize('command', [
    'rename 2', 'rename 5 Free', 'rename 1 Mac', 'rename 2 '+33*'x', 'rename 2 a\x07b', 'rename 2 a\x7f',
    'type 2', 'type 2 linux', 'type 2 mac pc', 'type 5 mac', 'type 1 pc',
    'move 2', 'move 2 2', 'move 2 1', 'move 2 6', 'move 2 3 4', 'move 5 2', 'move 1 2', 'move 2 ３',
    'pair 5', 'pair 5 mac', 'pair 5 Laptop', 'pair 5 tv Laptop', 'pair 2 mac Laptop', 'pair 1 mac x', 'pair 6 mac x',
    'forget 5', 'forget 1', 'forget 2 3', 'cancel 2', 'switch 6', 'switch', 'passkey 12345', 'passkey 1234567',
    'passkey １２３４５６', 'passkey 123456', 'unknown 2', '', 'rename 2 '+300*'x'])
def test_bad_input_changes_nothing(setup, command, control):
    async def run():
        x = setup()
        async with control(x.bt) as send:
            assert (await send(command)).startswith('error')
        assert not x.bt.window and json.loads(radio.STATE.read_text()) == OLD
        assert x.bt.status()['hosts'] == {int(n): h for n, h in OLD.items()}
    asyncio.run(run())


@pytest.fixture
def control(tmp_path, monkeypatch):
    """The real daemon behind its real socket. Only the hardware is missing."""
    config = daemon.config
    monkeypatch.setattr(daemon, 'config', lambda names, path=Path('pi/km.toml').resolve(): config(names, path))
    monkeypatch.setitem(sys.modules, 'evdev', SimpleNamespace(ecodes=SimpleNamespace(ecodes=NAMES),
                                                              list_devices=lambda: []))
    monkeypatch.setattr(daemon, 'USB', lambda: SimpleNamespace(kbd=-1, send=lambda *_: True))
    monkeypatch.setattr(daemon, 'CONTROL', 'control')
    monkeypatch.chdir(tmp_path)  # a socket path has to be short

    class Control:
        def __init__(self, bt):
            async def loop(router):
                bt.r = router
                while True:
                    await bt.sync()
                    await asyncio.sleep(.01)
            bt.run = loop
            monkeypatch.setattr(radio, 'Radio', lambda swap: bt)

        async def send(self, command):
            reader, writer = await asyncio.open_unix_connection('control')
            writer.write(command.encode()+b'\n')
            reply = (await asyncio.wait_for(reader.readline(), 5)).decode().strip()
            writer.close()
            return reply

        async def __aenter__(self):
            self.task = asyncio.create_task(daemon.main())
            await until(Path('control').exists)
            return self.send

        async def __aexit__(self, *_):
            self.task.cancel()
            await asyncio.gather(self.task, return_exceptions=True)
    return Control


def test_pairing_through_the_socket(setup, control, capfd):
    async def run():
        x = setup()

        async def status_until(check):
            for _ in range(300):
                if check(status := json.loads(await send('status'))):
                    return status
                await asyncio.sleep(.01)
            raise AssertionError(status)
        async with control(x.bt) as send:
            assert await send('pair 5 pc Test  PC') == '"ok"'
            status = await status_until(lambda s: s['seconds'])
            assert status['pairing'] == 5 and status['seconds'] == 120 and x.bus.props['Discoverable']
            assert (await send('pair 2')).startswith('error')  # one at a time
            assert (await send('move 2 3')).startswith('error')
            assert (await send('forget 2')).startswith('error')
            # The digits are wrong. The computer hangs up, then asks again. Nobody else may.
            assert x.bus.ask(x.bt, NEW) is True
            assert (await status_until(lambda s: s['passkey_requested']))['failed'] is False
            assert await send('passkey 000000') == '"ok"'
            assert x.bus.sent.call_args.args[0].body == [0]
            await asyncio.sleep(.05)
            assert not x.bt.failed
            x.bus.devices[NEW]['Connected'] = False
            assert (await status_until(lambda s: s['failed']))['pairing'] == 5
            assert x.bus.ask(x.bt, '02:00:00:00:00:0E').message_type == MessageType.ERROR
            assert x.bus.ask(x.bt, NEW) is True
            # Now the computer cancels, and may still try again.
            assert not json.loads(await send('status'))['failed']
            x.bus.ask(x.bt, NEW, 'Cancel')
            status = json.loads(await send('status'))
            assert status['failed'] and status['pairing'] == 5 and not status['passkey_requested']
            assert x.bus.ask(x.bt, NEW) is True
            assert await send('passkey 123456') == '"ok"'
            x.bus.devices[NEW]['Bonded'] = True
            status = await status_until(lambda s: s['pairing'] is None)
            assert status['hosts']['5'] == [NEW, 'Test PC'] and status['types']['5'] == 'pc'
            assert status['paired'] == 5 and status['repair'] == [] and x.bt.r.swap[5] is False
            assert await send('type 5 mac') == '"ok"' and x.bt.r.swap[5] is True
            await status_until(lambda s: x.bus.props['Discoverable'] is False)
            assert '123456' not in radio.STATE.read_text() + str(status)
    asyncio.run(run())
    assert capfd.readouterr() == ('', '')


def test_cancel_closes_at_once(setup, control):
    async def run():
        x = setup()
        async with control(x.bt) as send:
            assert await send('cancel') == '"ok"'  # nothing to end
            # While the radio restarts, the answer waits and nothing else starts.
            x.bt.stuck, x.bt.cycle = True, lambda: asyncio.sleep(.3)
            await send('pair 5 mac Test')
            await until(lambda: x.bt.opening)
            cancel = asyncio.create_task(send('cancel'))
            await asyncio.sleep(.05)
            assert not cancel.done() and (await send('forget 2')).startswith('error')
            assert await cancel == '"ok"' and not x.bt.busy and not x.bus.props.get('Discoverable')
            x.bt.stuck = False
            await send('pair 5 mac Test')
            await until(lambda: x.bt.registered and not x.bt.opening)
            x.bus.ask(x.bt, NEW)
            assert await send('cancel') == '"ok"'
            assert not x.bus.props['Discoverable'] and not x.bus.props['Pairable']
            assert x.bus.calls[-1][0] == 'GetManagedObjects' or ('UnregisterAgent', '/km') in x.bus.calls
            assert not x.bt.prompt and 5 not in x.bt.hosts and not x.bt.registered
            assert x.bus.ask(x.bt, NEW).message_type == MessageType.ERROR
    asyncio.run(run())


def test_cancel_while_the_window_opens(setup):
    # The reply may only come once nobody can find the Pi, wherever the opening is.
    async def run(member):
        x = setup()
        real = x.bt.call

        async def call(path, interface, name, *args):
            result = await real(path, interface, name, *args)
            if name == member and x.bt.window:
                x.bt.end()
            return result
        await x.bt.sync()
        x.bt.call = call
        x.bt.pair(5, 'Test', 'mac')
        await x.bt.sync()
        assert not [c for c in x.bus.calls if c[0] == 'Set' and c[2] == 'Discoverable' and c[3].value]
        assert not x.bus.props.get('Pairable') and not x.bt.registered and not x.bt.window
    for member in ('GetManagedObjects', 'RegisterAgent', 'RequestDefaultAgent', 'Set'):
        asyncio.run(run(member))


def test_pair_again_keeps_number_name_and_type(setup):
    async def run():
        x = setup()
        bt = x.bt
        await bt.sync()
        await daemon.edit(bt, 'type', 3, 'pc')
        before = bt.status()
        link(bt, 3)
        bt.r.switch(3)
        await daemon.edit(bt, 'pair', 3)
        assert bt.r.slot == 0 and 3 not in bt.links
        await bt.sync()
        assert [c[1] for c in x.bus.calls if c[0] == 'RemoveDevice'] == [radio.ADAPTER+'/dev_'+B.replace(':', '_')]
        # Nobody comes. The computer stays listed and says what it needs.
        x.clock.now += 121
        await bt.sync()
        assert bt.window is None and not bt.registered and bt.status()['paired'] is None
        assert bt.status()['hosts'] == before['hosts'] and bt.status()['repair'] == [3]
        assert bt.status()['types'] == before['types']
        bt.stuck = False
        await daemon.edit(bt, 'pair', 3)
        await bt.sync()
        assert x.bus.ask(bt, B) is True
        bt.answer(123456)
        x.bus.devices[B]['Bonded'] = True
        await bt.sync()
        status = bt.status()
        assert {k: status[k] for k in ('hosts', 'types', 'repair', 'pairing')} == {
            k: before[k] for k in ('hosts', 'types', 'repair', 'pairing')}
        assert radio.Radio(SETTINGS[0]).hosts == bt.hosts == {
            2: [A, 'Studio', None], 3: [B, 'Laptop', 'pc'], 4: [C, 'Büro-PC', None]}
    asyncio.run(run())


def test_one_computer_never_holds_two_numbers(setup):
    async def run():
        x = setup(bonded=(A, C, NEW))  # 3 lost its key, and a key without a number blocks its owner
        await x.bt.sync()
        assert x.bt.status()['repair'] == [3] and x.bt.status()['unassigned'] == [NEW]
        await daemon.edit(x.bt, 'pair', 5, 'mac', 'Laptop')
        await x.bt.sync()
        assert NEW not in x.bt.bonded and set(x.bus.devices) == {A, C}
        assert x.bus.ask(x.bt, B) is True
        x.bt.answer(1)
        x.bus.devices[B]['Bonded'] = True
        await x.bt.sync()
        assert x.bt.hosts == {2: [A, 'Studio', None], 4: [C, 'Büro-PC', None], 5: [B, 'Laptop', 'mac']}
    asyncio.run(run())


def test_refusals(setup, monkeypatch, capfd):
    async def run():
        x = setup()
        bt = x.bt
        await bt.sync()
        bt.links.clear()
        monkeypatch.setattr(radio, 'channel', Mock)

        async def dial(code, n=3, after=0):
            """One failed attempt. Returns the pause before the next one."""
            done = after

            async def connect(s, peer):
                nonlocal done
                if done:
                    done -= 1
                    return
                raise code if isinstance(code, Exception) else OSError(code, 'x')
            bt.loop = Mock(sock_connect=connect)
            bt.attach = lambda n, psm, s: bt.links[n].update({psm: s}) or True
            bt.links[n] = {}
            await radio.Radio.dial(bt, n, bt.hosts[n][0], bt.links[n])
            assert n not in bt.links
            return bt.retry[n] - x.clock.now
        # Asleep or away never counts, and breaks a row that has not been reported.
        for _ in range(20):
            for code in (TimeoutError(), errno.EHOSTDOWN, errno.ETIMEDOUT):
                assert await dial(code) == 4
        for _ in range(3):
            for code in (errno.EACCES, errno.ECONNREFUSED, errno.ECONNABORTED, errno.ECONNRESET, errno.EACCES):
                assert await dial(code) == 4
            await dial(errno.EHOSTDOWN)
        assert bt.status()['repair'] == [] and not bt.stuck and capfd.readouterr().out == ''
        # Any other result ends the row too.
        for code in (errno.EHOSTUNREACH, errno.ENETDOWN, errno.EBUSY, errno.ENOMEM):
            for _ in range(6):
                await dial(errno.EACCES)
            assert await dial(code) == 4 and B not in bt.refusals
        assert bt.status()['repair'] == [] and capfd.readouterr().out == ''
        # So does a connection that came up and then would not do.
        for _ in range(6):
            await dial(errno.EACCES)
        insecure = Mock(**{'getsockopt.side_effect': OSError(errno.EIO, 'x')})
        bt.links[3], bt.loop = {}, Mock()
        assert not radio.Radio.attach(bt, 3, radio.CTRL, insecure)
        await dial(errno.EACCES)
        assert bt.status()['repair'] == [] and bt.refusals[B] == 1
        await dial(errno.EHOSTDOWN)
        capfd.readouterr()
        monkeypatch.setitem(errno.errorcode, 52, 'EBADE')  # as on Linux
        assert [await dial(52) for _ in range(6)] == [4]*6
        assert bt.status()['repair'] == []
        assert [await dial(errno.ELOOP) for _ in range(6)] == [8, 16, 32, 60, 60, 60]
        assert bt.status()['repair'] == [3] and bt.stuck
        assert capfd.readouterr().out == 'Computer 3 keeps refusing the connection (ELOOP), pair it again\n'
        assert await dial(errno.EHOSTDOWN) == 4  # now asleep, but its key is still the old one
        assert bt.status()['repair'] == [3]
        # The streak belongs to the computer, not to the number.
        bt.stuck = False
        await daemon.edit(bt, 'move', 3, '2')
        assert bt.status()['repair'] == [2]
        # Dialled or accepted, two secure channels end it.
        del bt.attach
        sock = Mock()
        sock.getsockopt.return_value = b'\x03\x10'
        bt.loop = Mock()
        bt.admit(B, radio.CTRL, sock, 0)
        assert bt.status()['repair'] == [2]
        bt.admit(B, radio.INTR, sock, 0)
        assert bt.status()['repair'] == [] and bt.status()['connected'] == [2]
        bt.drop(2)
        assert await dial(errno.EACCES, 2) == 4 and not bt.refusing(B)
        assert await dial(errno.EACCES, 2, after=1) == 4 and bt.refusals[B] == 2
    asyncio.run(run())
    out = capfd.readouterr().out
    assert out == ''


@pytest.mark.parametrize('reason', ['none', 'lockout', 'empty', 'cancelled', 'paired'])
def test_power_cycle_only_when_needed(setup, monkeypatch, capfd, reason):
    naps = []
    sleep = asyncio.sleep

    async def nap(t):
        if t >= 1:
            naps.append((t, dict(x.bus.props), dict(x.bt.links)))
        await sleep(0)
    monkeypatch.setattr(radio.asyncio, 'sleep', nap)

    async def run():
        nonlocal x
        x = setup()
        bt = x.bt
        await bt.sync()
        if reason == 'lockout':
            monkeypatch.setattr(radio, 'channel', Mock)
            bt.loop = Mock(sock_connect=AsyncMock(side_effect=OSError(errno.ELOOP, 'x')))
            bt.links[2] = {}
            await radio.Radio.dial(bt, 2, A, bt.links[2])
        elif reason != 'none':
            bt.pair(5, 'First', 'mac')
            await bt.sync()
            if reason == 'cancelled':
                bt.end()
            elif reason == 'empty':
                x.clock.now += 121
            else:
                x.bus.ask(bt, NEW)
                bt.answer(1)
                x.bus.devices[NEW]['Bonded'] = True
            await bt.sync()
            assert not bt.window and not bt.registered
        assert not powered(x.bus) and not x.ran
        await daemon.edit(bt, 'forget', 5) if 5 in bt.hosts else None
        link(bt, 4)
        bt.pair(5, 'Test', 'mac')
        assert bt.status()['seconds'] is None
        x.clock.now += 4
        await bt.sync()
        assert x.bus.props['Discoverable'] and bt.status()['seconds'] == 120
        if reason in ('none', 'paired'):
            assert not powered(x.bus) and not x.ran and not naps and 4 in bt.links
            return
        assert powered(x.bus) == [False, True] and x.ran == ['class', 'lp']
        (pause, props, links), = naps
        assert pause == 3 and props['Powered'] is False and not links and not props.get('Discoverable')
        # Once is enough.
        x.bus.ask(bt, NEW)
        bt.answer(1)
        x.bus.devices[NEW]['Bonded'] = True
        await bt.sync()
        await daemon.edit(bt, 'pair', 5)
        await bt.sync()
        assert powered(x.bus) == [False, True]
    x = None
    asyncio.run(run())
    assert capfd.readouterr().out == ('' if reason in ('none', 'paired') else 'Bluetooth restarted for pairing\n')


def press(router, *keys):
    """A keyboard on the Pi: the keys together, then all up again."""
    for value, order in ((1, keys), (0, keys[::-1])):
        for key in order:
            router.key('pi', key, value, 0)


@pytest.mark.parametrize('change', ['move', 'remove', 'pair', 'replaced'])
def test_input_waits_for_a_shortcut_when_its_computer_changes(setup, change):
    async def run():
        x = setup()
        bt, r = x.bt, x.bt.r
        await bt.sync()
        link(bt, 2)
        r.switch(2)
        r.key('pi', KEY, 1, 0)
        if change == 'move':
            await daemon.edit(bt, 'move', 2, '4')
        elif change == 'remove':
            await daemon.edit(bt, 'forget', 2)
        elif change == 'pair':
            await daemon.edit(bt, 'pair', 2)
        else:  # another computer turns up on the number that is in use
            r.switch(5)
            bt.pair(5, 'New', 'mac')
            await bt.sync()
            x.bus.ask(bt, NEW)
            bt.answer(1)
            x.bus.devices[NEW]['Bonded'] = True
            await bt.sync()
        assert r.slot == 0 and not r.held
        x.frames.clear()
        press(r, KEY)
        r.relative((1, 48), 5)
        r.tick(feed.time.monotonic())
        r.reset()  # as after lost events
        assert all(body == hid.EMPTY[rid] for _, rid, body in x.frames)  # releases only
        press(r, CAPS, TAB)
        assert r.slot == {'move': 4, 'remove': 0, 'pair': 2, 'replaced': 0}[change]
        press(r, CAPS, THREE)
        x.frames.clear()
        press(r, KEY)
        assert {n for n, _, _ in x.frames} == {3}
    asyncio.run(run())


def test_tab_never_leads_to_another_computer(setup):
    async def run():
        x = setup()
        bt, r = x.bt, x.bt.r
        await bt.sync()

        def tab():
            press(r, CAPS, TAB)
            return r.slot

        async def pair(n, addr):
            await daemon.edit(bt, 'pair', n, *() if n in bt.hosts else ('mac', 'New'))
            await bt.sync()
            x.bus.ask(bt, addr)
            bt.answer(1)
            x.bus.devices[addr]['Bonded'] = True
            await bt.sync()
            await bt.cancel() if not bt.registered else await bt.sync()
        r.switch(2)
        r.switch(3)
        await daemon.edit(bt, 'forget', 2)  # the one Tab would go back to
        assert tab() == 3
        r.switch(4)
        await daemon.edit(bt, 'forget', 4)  # the one in use
        assert tab() == 0
        press(r, CAPS, THREE)
        assert tab() == 3
        # An empty number gets a computer that nobody has used.
        r.switch(5)
        r.switch(3)
        await pair(5, NEW)
        assert tab() == 3
        # One that appears elsewhere does not interrupt the typing on 3.
        generation = r.generation
        await pair(4, '02:00:00:00:00:0E')
        assert r.slot == 3 and r.generation == generation
        # The same computer paired again is still the one used last.
        r.switch(5)
        r.switch(3)
        await pair(5, NEW)
        assert tab() == 5
        # It had lost its key and comes back on another number.
        r.switch(3)
        x.bus.devices.pop(NEW)
        await bt.sync()
        await pair(2, NEW)
        assert 5 not in bt.hosts and tab() == 3
    asyncio.run(run())


@pytest.mark.parametrize('command', [('rename', 2, 'New'), ('type', 2, 'pc'), ('move', 2, '3'), ('move', 2, '5'),
                                     ('forget', 2), ('paired',)])
def test_a_table_that_cannot_be_written_stays(setup, monkeypatch, command):
    async def run():
        x = setup()
        bt, r = x.bt, x.bt.r
        await bt.sync()
        if command == ('paired',):
            bt.pair(5, 'New', 'pc')
            await bt.sync()
            x.bus.ask(bt, B)  # it would leave number 3, too
            x.bus.devices[B]['Bonded'] = False
            bt.candidate, bt.prompt = None, None
            x.bus.devices.pop(B)
            await bt.sync()
            x.bus.ask(bt, B)
            bt.answer(1)
            x.bus.devices[B]['Bonded'] = True
        link(bt, 2)
        r.switch(2)

        def table():
            return json.dumps(bt.hosts), list(bt.swap), r.slot, r.previous, 2 in bt.links, list(r.led)
        before = table()
        monkeypatch.setattr(radio, 'STATE', radio.STATE.parent/'gone'/'slots.json')
        with pytest.raises(OSError):
            await (bt.sync() if command == ('paired',) else daemon.edit(bt, *command))
        assert table() == before
    asyncio.run(run())


def test_cancel_ends_the_passkey_prompt_at_once(setup):
    async def run():
        x = setup()
        bt = x.bt
        await bt.sync()
        for close in (bt.end, lambda: setattr(x.clock, 'now', bt.deadline)):
            bt.pair(5, 'Test', 'mac')
            await bt.sync()
            assert x.bus.ask(bt, NEW) is True
            bt.digit(2)
            close()
            # No sync in between.
            for code in (3, 4, 5, 6, 7, 28):
                bt.digit(code)
            with pytest.raises(ValueError):
                bt.answer(123456)
            assert x.bus.sent.called == (close == bt.end)
            assert x.bus.ask(bt, NEW).message_type == MessageType.ERROR
            if close == bt.end:
                assert not bt.status()['passkey_requested'] and not bt.number and not bt.count
            await bt.sync()
            # BlueZ must not be left waiting for digits.
            (reply,), _ = x.bus.sent.call_args
            assert x.bus.sent.call_count == 1 and reply.message_type == MessageType.ERROR and reply.reply_serial == 1
            x.bus.sent.reset_mock()
    asyncio.run(run())


def test_only_the_computer_that_got_digits_may_ask_again(setup):
    async def run():
        x = setup()
        bt = x.bt
        await bt.sync()
        other = '02:00:00:00:00:0E'
        bt.pair(5, 'Test', 'mac')
        await bt.sync()
        # No digits yet: a Cancel frees the prompt.
        assert x.bus.ask(bt, other) is True
        x.bus.ask(bt, other, 'Cancel')
        assert x.bus.ask(bt, NEW) is True
        bt.answer(0)
        for _ in range(2):
            x.bus.ask(bt, NEW, 'Cancel')
            assert x.bus.ask(bt, other).message_type == MessageType.ERROR
            assert x.bus.ask(bt, NEW) is True
        x.bus.ask(bt, NEW, 'Cancel')
        assert x.bus.ask(bt, other).message_type == MessageType.ERROR
        # The next window starts fresh.
        bt.end()
        await bt.sync()
        bt.pair(5, 'Test', 'mac')
        await bt.sync()
        assert x.bus.ask(bt, other) is True
    asyncio.run(run())


@pytest.fixture
def radio_runs(setup, monkeypatch):
    """The real Radio.run on the fake BlueZ. Time passes only while it sleeps."""
    sleep = asyncio.sleep
    monkeypatch.setattr(radio, 'channel', Mock)

    async def start():
        x = setup()

        async def nap(t):
            x.clock.now += t
            await sleep(0)
        monkeypatch.setattr(radio.asyncio, 'sleep', nap)
        bus = SimpleNamespace(call=AsyncMock(return_value=SimpleNamespace(body=[':1.2'])), send=x.bus.sent,
                              add_message_handler=Mock(), disconnect=Mock())
        monkeypatch.setattr(radio, 'MessageBus', lambda **_: SimpleNamespace(connect=AsyncMock(return_value=bus)))
        x.bt.loop = Mock()
        x.task = asyncio.create_task(x.bt.run(x.bt.r))
        await until(lambda: x.bt.ready)
        link(x.bt, 2)  # a computer that is in use
        x.other = x.bt.links[2]
        x.bt.r.switch(2)
        x.bt.pair(5, 'Test', 'mac')
        await until(lambda: x.bt.registered and not x.bt.opening)
        return x
    return start


async def close_slowly(x, reason, slow, seconds):
    bt = x.bt
    if reason == 'success':
        x.bus.ask(bt, NEW)
        bt.answer(1)
        x.bus.devices[NEW]['Bonded'] = True
    x.bus.stall(slow, seconds)
    if reason == 'deadline':
        x.clock.now = bt.deadline
    elif reason == 'cancel':
        bt.end()
    await until(lambda: not bt.window or x.task.done())


@pytest.mark.parametrize('reason,slow', [(r, s) for r in ('deadline', 'cancel', 'success')
                                         for s in ('Discoverable', 'Pairable', 'UnregisterAgent', 'GetManagedObjects')
                                         if (r, s) != ('success', 'GetManagedObjects')])
def test_slow_bluez_while_a_window_closes(radio_runs, capfd, reason, slow):
    async def run():
        x = await radio_runs()
        start = x.clock.now
        await close_slowly(x, reason, slow, 15)
        assert x.bus.ask(x.bt, '02:00:00:00:00:0E').message_type == MessageType.ERROR
        # A new pairing asked for now waits for the old one to be over.
        again = asyncio.create_task(daemon.edit(x.bt, 'pair', 3))
        await until(lambda: again.done() or x.task.done())
        again.result()
        assert x.clock.now-start >= 15 and x.bt.window == 3 and not x.task.done()
        assert x.bt.links[2] is x.other and not any(s.close.called for s in x.other.values())
        assert x.bt.r.slot == 2
        x.task.cancel()
        await asyncio.gather(x.task, return_exceptions=True)
    asyncio.run(run())
    assert 'BlueZ failed' not in capfd.readouterr().out


@pytest.mark.parametrize('reason', ['deadline', 'cancel', 'success'])
def test_bluez_that_stays_busy_restarts_the_radio(radio_runs, capfd, reason):
    async def run():
        x = await radio_runs()
        start = x.clock.now
        await close_slowly(x, reason, 'Discoverable', 10000)
        await until(x.task.done)
        assert isinstance(x.task.exception(), (TimeoutError, RuntimeError))
        waited = x.clock.now-start-(120 if reason == 'deadline' else 0)
        assert 20 <= waited < 27
        # kmctl outlasts it, or a command that waits for the window would read as failed.
        assert waited+10 < int(re.search(r'settimeout\((\d+)\)', Path('pi/kmctl').read_text())[1])
        assert not x.bt.links and not x.bt.ready and not x.bt.registered
        assert [c for c in x.bus.calls if c[0] == 'Set' and c[2] == 'Discoverable'][-1][3].value is False
    asyncio.run(run())
    assert 'BlueZ failed: Set' in capfd.readouterr().out


@pytest.mark.parametrize('name', ['Pairable', 'Discoverable'])
@pytest.mark.parametrize('end', ['free', 'cancel', 'never'])
def test_a_setting_busy_while_the_window_opens(radio_runs, name, end):
    """Seen with a connected computer that pairs again: BlueZ was still hanging up."""
    async def run():
        x = await radio_runs()
        bt = x.bt
        bt.end()
        await until(lambda: not bt.registered)
        bt.stuck = False
        real, start = bt.call, x.clock.now

        async def call(path, interface, member, signature='', body=None):
            if member == 'Set' and body[1] == name and body[2].value and (end != 'free' or x.clock.now < start+4):
                x.clock.now += 1
                if end == 'cancel' and x.clock.now >= start+3:
                    bt.end()
                raise RuntimeError(member)
            return await real(path, interface, member, signature, body)
        bt.call = call
        link(bt, 2)
        other = bt.links[2]
        bt.pair(5, 'Test', 'mac')
        if end == 'never':
            await until(x.task.done)
            assert 10 <= x.clock.now-start < 13 and not bt.window
        else:
            await until(lambda: x.task.done() or (bt.registered and not bt.opening if end == 'free' else not bt.registered and not bt.window))
            assert not x.task.done() and bt.links[2] is other and bt.window == (5 if end == 'free' else None)
            assert x.bus.props[name] is (end == 'free')
            x.task.cancel()
        await asyncio.gather(x.task, return_exceptions=True)
    asyncio.run(run())


@pytest.mark.parametrize('slow', ['RemoveDevice', 'Powered'])
def test_cancel_while_bluez_is_busy_opening(radio_runs, capfd, slow):
    async def run():
        x = await radio_runs()
        bt = x.bt
        bt.end()
        await until(lambda: not bt.registered)
        x.bus.devices[NEW] = dict(Bonded=True, Connected=False)  # a key without a number, to be removed
        bt.stuck = slow == 'Powered'  # the radio restarts before this window
        real = bt.call

        async def call(path, interface, member, signature='', body=None):
            if member == slow == 'RemoveDevice' or slow == 'Powered' and body and body[1:2] == [slow] and body[2].value:
                bt.end()
                raise TimeoutError
            return await real(path, interface, member, signature, body)
        bt.call = call
        link(bt, 2)
        other = bt.links[2]
        bt.pair(5, 'Test', 'mac')
        start = x.clock.now
        await until(lambda: x.task.done() or x.clock.now > start+10)
        if slow == 'Powered':  # the radio may be off: only a restart brings it back
            assert x.task.done()
        else:
            assert not x.task.done() and bt.links[2] is other and not bt.registered
            x.task.cancel()
        await asyncio.gather(x.task, return_exceptions=True)
    asyncio.run(run())


@pytest.mark.skipif(not shutil.which('swiftc'), reason='Swift toolchain required')
def test_settings_window(tmp_path):
    # Draws off screen. To look at the pictures, see docs/DESIGN.md.
    subprocess.run(['tests/settings.sh', tmp_path/'pictures'], check=True, timeout=300)
    names = [p.name for p in (tmp_path/'pictures').glob('*.png')]
    assert len([n for n in names if n.endswith('-en-light.png')]) * 4 == len(names) - 1 > 80  # renaming once


def test_every_text_is_translated():
    table = set(re.findall(r'^    ("(?:[^"\\]|\\.)*"):', Path('mac/Text.swift').read_text(), re.M))
    used = set()
    for path in Path('mac').glob('*.swift'):
        if path.name != 'Text.swift':
            used |= set(re.findall(r'ui\(("(?:[^"\\]|\\.)*")', path.read_text()))
    assert len(used) > 60 and used <= table
