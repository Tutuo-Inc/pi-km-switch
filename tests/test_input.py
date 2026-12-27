import logging
import struct
import xml.etree.ElementTree as ET
import sdp as service

import pytest

import daemon
import hid

NAMES = dict(KEY_CAPSLOCK=58, KEY_TAB=15, KEY_P=25, KEY_1=2, KEY_2=3,
             KEY_3=4, KEY_4=5, KEY_5=6)
SETTINGS = daemon.config(NAMES, 'pi/km.toml')
# (HID page, usage) of the keys the tests use.
CAPS, TAB, P, ONE, TWO = (7, 57), (7, 43), (7, 19), (7, 30), (7, 31)
A, B, C, LSHIFT = (7, 4), (7, 5), (7, 6), (7, 225)
LEFT, RIGHT, MUTE = (9, 1), (9, 2), (12, 226)


def setup_router():
    frames, blocked, pairs = [], set(), []

    def send(n, rid, data):
        if n in blocked:
            return False
        frames.append((n, rid, data))
        return True

    r = daemon.Router(SETTINGS, send, lambda: pairs.append(True))
    r.flush()
    frames.clear()
    return r, frames, blocked, pairs


def test_caps_and_pair():
    r, frames, _, pairs = setup_router()
    r.key('a', CAPS, 1, 0)
    r.key('a', CAPS, 0, 0)
    r.tick(.1)
    assert [b[2][2] for b in frames] == [57]
    r.tick(.3)
    assert [b[2][2] for b in frames] == [57, 0]
    frames.clear()
    r.key('a', CAPS, 1, 0)
    r.key('a', P, 1, 0)
    r.tick(1.99)
    assert not pairs
    r.key('a', P, 0, 2)
    r.tick(3)
    assert not pairs
    r.key('a', P, 1, 4)
    r.tick(6)
    r.tick(9)
    r.key('a', CAPS, 0, 10)
    assert pairs == [True] and not frames


def test_switch_order_buttons_and_back():
    r, frames, _, _ = setup_router()
    for key in (LSHIFT, A, LEFT, MUTE):
        r.key('a', key, 1, 0)
    r.key('b', CAPS, 1, 0)
    r.key('b', TWO, 1, 0)
    r.key('b', CAPS, 0, 0)
    r.key('b', TWO, 0, 0)
    r.key('a', A, 0, 0)
    assert r.slot == 2
    assert len(frames) == 7
    assert set(frames[-3:]) == {(1, i, b) for i,b in hid.EMPTY.items()}
    r.key('b', CAPS, 1, 0)
    r.key('b', TAB, 1, 0)
    assert r.slot == 1


def test_busy_release_and_merge(monkeypatch):
    r, frames, blocked, _ = setup_router()
    monkeypatch.setattr(daemon.time, 'monotonic', lambda: 1)
    blocked.add(1)
    r.switch(4)
    r.key('a', A, 1, 0)
    assert frames[0][0] == 4
    blocked.add(4)
    r.relative((1, 48), 1200)
    r.tick(1)
    r.relative((1, 48), 25)
    r.relative((12, 568), -1)
    blocked.clear()
    r.tick(1.01)
    assert frames[-1] == (4,2,struct.pack('<Bhhbb',0,1225,0,0,-1))
    assert (1,1,bytes(8)) in frames
    r.relative((1, 48), 100)
    r.tick(2)
    assert not any(r.motion)
    r.remove('a')
    assert not r.held


def test_no_keystroke_logging_or_files(tmp_path, monkeypatch, caplog, capfd):
    monkeypatch.chdir(tmp_path)
    caplog.set_level(logging.DEBUG)
    r, frames, blocked, _ = setup_router()
    keys = [A, (7, 23), (7, 28), (7, 27), (7, 8), (7, 72), LEFT, LSHIFT, (7, 226), (7, 230),
            (7, 255), (12, 0x3ff), (12, 0x70)]
    for key in keys:
        for value in (1, 2, 0):
            r.key('dev', key, value, 0)
    assert frames and {n for n, _, _ in frames} == {1}
    assert not r.held and not r.dirty
    assert capfd.readouterr() == ('', '') and not caplog.records
    assert not list(tmp_path.iterdir())


def test_config_swap_rollover():
    assert SETTINGS[0][1:] == [True, True, True, False, False]
    assert hid.reports({(7, 226)}, True, [0]*4)[1][0] == 8
    assert hid.reports({(7, 226)}, False, [0]*4)[1][0] == 4
    assert hid.reports({(7, u) for u in range(30, 37)}, True, [0]*4)[1][2:] == bytes([1])*6
    with pytest.raises(ValueError):
        daemon.config(dict(NAMES, KEY_2=2), 'pi/km.toml')


def bits(desc):
    fields = {}
    pos = rid = 0
    while pos < len(desc):
        tag = desc[pos]
        pos += 1
        size = (0,1,2,4)[tag & 3]
        val = int.from_bytes(desc[pos:pos+size], 'little')
        pos += size
        if tag == 0x85:
            rid = val
        elif tag == 0x75:
            width = val
        elif tag == 0x95:
            count = val
        elif tag in (0x81,0x91):
            fields[tag,rid] = fields.get((tag,rid),0) + width*count
    return fields


def test_wire_contract():
    assert bits(hid.KEYS) == {(129,0):64, (145,0):8}
    assert bits(hid.POINTER) == {(129,2):56, (129,3):16}
    reports = hid.reports({LEFT,(9,5),MUTE}, False, [-32767,32767,-127,127])
    assert reports[2] == struct.pack('<Bhhbb',17,-32767,32767,-127,127)
    assert reports[3] == b'\xe2\0'
    sdp = ET.fromstring(service.record())
    desc = bytes.fromhex(sdp.find(".//text[@encoding='hex']").get('value'))
    assert bits(desc) == {(145,1):8, **{(129,i):len(body)*8 for i, body in reports.items()}}


def test_tap_retries_without_crossing_slots():
    r, frames, blocked, _ = setup_router()
    blocked.add(1)
    r.key('d',CAPS,1,0)
    r.key('d',CAPS,0,0)
    blocked.clear()
    r.tick(.01)
    r.tick(.3)
    assert [b[2][2] for b in frames] == [57,0]
    blocked.add(1)
    r.key('d',CAPS,1,1)
    r.key('d',CAPS,0,1)
    r.switch(2)
    r.tick(1.01)
    assert all(n == 1 for n, _, _ in frames)


def test_keyboards_and_mice_interleave():
    # Two keyboards and two mice at once. A key both keyboards hold stays down until
    # both let go. A device that leaves releases only what it held.
    r, frames, _, _ = setup_router()
    r.switch(2)
    frames.clear()

    def last(rid):
        return [body for _, sent, body in frames if sent == rid][-1]

    def keys():
        return sorted(b for b in last(1)[2:] if b)

    def buttons():
        return last(2)[0]

    r.key('k1', A, 1, 0)
    r.key('k2', A, 1, 0)
    r.key('k2', B, 1, 0)
    r.key('k1', C, 1, 0)
    r.key('m1', LEFT, 1, 0)
    r.key('m2', RIGHT, 1, 0)
    assert keys() == [4, 5, 6] and buttons() == 3
    r.key('k1', A, 0, 0)
    assert keys() == [4, 5, 6]  # k2 still holds A
    r.remove('k2')
    assert keys() == [6]  # A and B went with k2, C is still k1's
    r.key('m1', LEFT, 0, 0)
    assert buttons() == 2
    r.remove('m2')
    assert buttons() == 0
    r.key('k1', C, 0, 0)
    assert keys() == [] and not r.held


def test_slot_zero_sends_nowhere():
    r, frames, _, pairs = setup_router()
    r.switch(2)
    r.key('a', A, 1, 0)
    frames.clear()
    r.switch(0)
    assert set(frames) == {(2, i, b) for i, b in hid.EMPTY.items()}
    frames.clear()
    r.key('a', B, 1, 0)
    r.key('a', LEFT, 1, 0)
    r.relative((1, 48), 5)
    r.tick(1)
    r.reset()
    r.fence()
    r.remove('a')
    assert not frames
    # Tab goes back to the computer used before, and nowhere if that one is gone.
    for key in (CAPS, TAB):
        r.key('a', key, 1, 0)
    assert r.slot == 2
    r.switch(3)
    r.previous = 0
    r.key('a', TAB, 1, 0)
    assert r.slot == 3


def test_linux_mapping():
    assert [hid.LINUX[c] for c in [95,122,123,161,279,582]] == [
        (7,140), (7,144), (7,145), (12,184), (9,8), (12,207)]
    assert all(1 <= u <= {7:255, 9:8, 12:1023}[p] for p,u in hid.LINUX.values())


def test_held_prefix_across_switches():
    r, frames, _, _ = setup_router()
    r.key('kbd', CAPS, 1, 0)
    for slot in [2,3,1]:
        for value in (1,0):
            r.key('kbd', (7,29+slot), value, 0)
        assert r.slot == slot
    r.key('kbd', CAPS, 0, 0)
    assert all(body == hid.EMPTY[rid] for _,rid,body in frames)
