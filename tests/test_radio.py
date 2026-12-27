import asyncio
import logging
from unittest.mock import AsyncMock, Mock

import pytest

pytest.importorskip('dbus_fast')
import radio
from dbus_fast import Message, MessageType, Variant
from test_input import SETTINGS, setup_router

DEV = '/org/bluez/hci0/dev_11_22_33_44_55_66'
ADDR = '11:22:33:44:55:66'
SWAP = SETTINGS[0]


def agent(member, sender=':1.2'):
    return Message(path='/km', interface='org.bluez.Agent1', sender=sender,
                   member=member, serial=1, signature='o', body=[DEV])


def test_bond_window_and_no_passkey_leak(tmp_path, monkeypatch, capfd, caplog):
    monkeypatch.setattr(radio, 'STATE', tmp_path/'slots')
    caplog.set_level(logging.DEBUG)

    async def run():
        bt = radio.Radio(SWAP)
        bt.r, frames, _, _ = setup_router()
        bt.bluez_bus, bt.ready, bt.bus = ':1.2', True, Mock()
        bt.call = AsyncMock(return_value=[{}])
        bt.prop = AsyncMock()
        request = agent('RequestPasskey')
        assert bt.agent(request).message_type == MessageType.ERROR
        bt.pair(2, 'mac')
        await bt.sync()
        assert bt.agent(agent('RequestPasskey', ':1.3')) is False
        assert bt.agent(request) is True
        bt.digit(3)
        bt.agent(agent('Cancel'))
        assert bt.number == bt.count == 0
        assert bt.agent(request) is True
        for code in (2,3,4,5,6,7,28):
            bt.digit(code)
        assert bt.bus.send.call_args.args[0].body == [123456]
        assert bt.number == bt.count == 0
        with pytest.raises(ValueError):
            bt.answer(1)  # nobody is asking any more
        bt.agent(agent('Cancel'))
        assert bt.agent(request) is True
        bt.deadline = radio.time.monotonic() + 1
        bt.answer(42)  # the settings window hands over what the computer shows
        assert bt.deadline > radio.time.monotonic() + 10
        assert bt.bus.send.call_args.args[0].body == [42] and not bt.prompt
        assert '123456' not in str(bt.status())
        await bt.sync()
        assert not bt.hosts
        bt.r.switch(2)
        bt.r.key('dev', (7, 4), 1, 0)
        bt.call.return_value = [{DEV: {'org.bluez.Device1': {'Bonded': Variant('b', True)}}}]
        bt.deadline = 0  # it bonds just as the window closes
        await bt.sync()
        assert not bt.window and not bt.r.held and bt.hosts == {2:[ADDR,'mac',None]}
        assert '123456' not in radio.STATE.read_text()
        bt.r.key('dev', (7, 4), 1, 0)
        bt.call.side_effect = TimeoutError
        with pytest.raises(TimeoutError):
            await bt.forget(2)
        assert bt.status()['unassigned'] == [ADDR]
        bt.call.side_effect = None
        await bt.unbond(ADDR)
        bt.call.assert_awaited_with(radio.ADAPTER, 'org.bluez.Adapter1', 'RemoveDevice', 'o', [DEV])
        assert bt.r.slot == 0 and not bt.r.held  # not on to this Mac
        bt.pair_free()
        await bt.sync()
        bt.deadline = 0
        await bt.sync()
        assert bt.window is None
        bt.prop.assert_any_await('Discoverable', False)
        bt.prop.assert_any_await('Pairable', False)

    asyncio.run(run())
    assert capfd.readouterr() == ('', '')
    assert not [r for r in caplog.records if r.name != 'asyncio']


def test_encryption_and_host_isolation(monkeypatch):
    sock = Mock()
    monkeypatch.setattr(radio, 'socket', Mock(socket=Mock(return_value=sock)))
    radio.channel()
    sock.setblocking.assert_called_once_with(False)
    sock.setsockopt.assert_any_call(274,4,b'\x03\0')

    async def run():
        bt = radio.Radio(SWAP)
        bt.r, _, _, _ = setup_router()
        bt.hosts = {2: [ADDR,'']}
        bt.ready = True
        bt.admit(ADDR, 17, sock, 0)
        sock.close.assert_called_once()
        assert not bt.links
        bt.bonded.add(ADDR)
        bt.attach = Mock()
        bt.admit(ADDR, 17, sock, 0)
        bt.attach.assert_called_once_with(2,17,sock)
        bt.links = {i: {17:Mock(),19:Mock()} for i in range(2,6)}
        bt.links[2][19].send.side_effect = BlockingIOError
        assert not bt.send(2,1,bytes(8))
        bt.links[3][19].send.return_value = 10
        assert bt.send(3,1,bytes(8))
        bt.links[3][19].send.assert_called_once_with(b'\xa1\x01'+bytes(8))
        bt.links[4][19].send.assert_not_called()
        bt.links[5][19].send.assert_not_called()

    asyncio.run(run())


@pytest.mark.parametrize('security', [b'\x03\x0f', b'\x03', OSError(), b'\x03\x10'])
def test_key_size(security):
    async def run():
        bt = radio.Radio(SWAP)
        bt.r, _, _, _ = setup_router()
        bt.loop = Mock()
        bt.links[2] = {}
        sock = Mock()
        sock.getsockopt.side_effect = [security]
        assert bt.attach(2, radio.CTRL, sock) == (security == b'\x03\x10')
        sock.getsockopt.assert_called_once_with(274, 4, 2)
        if 2 not in bt.links:
            sock.close.assert_called_once()
            bt.loop.add_reader.assert_not_called()
    asyncio.run(run())
