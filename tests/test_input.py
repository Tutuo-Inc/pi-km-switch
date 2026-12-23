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
    r.key('a', 58, 1, 0)
    r.key('a', 58, 0, 0)
    r.tick(.1)
    assert [b[2][2] for b in frames] == [57]
    r.tick(.3)
    assert [b[2][2] for b in frames] == [57, 0]
    frames.clear()
    r.key('a', 58, 1, 0)
    r.key('a', 25, 1, 0)
    r.tick(1.99)
    assert not pairs
    r.key('a', 25, 0, 2)
    r.tick(3)
    assert not pairs
    r.key('a', 25, 1, 4)
    r.tick(6)
    r.tick(9)
    r.key('a', 58, 0, 10)
    assert pairs == [True] and not frames


def test_switch_order_buttons_and_back():
    r, frames, _, _ = setup_router()
    for code in (42, 30, 272, 113):
        r.key('a', code, 1, 0)
    r.key('b', 58, 1, 0)
    r.key('b', 3, 1, 0)
    r.key('b', 58, 0, 0)
    r.key('b', 3, 0, 0)
    r.key('a', 30, 0, 0)
    assert r.slot == 2
    assert len(frames) == 7
    assert set(frames[-3:]) == {(1, i, b) for i,b in hid.EMPTY.items()}
    r.key('b', 58, 1, 0)
    r.key('b', 15, 1, 0)
    assert r.slot == 1


def test_busy_release_and_merge(monkeypatch):
    r, frames, blocked, _ = setup_router()
    monkeypatch.setattr(daemon.time, 'monotonic', lambda: 1)
    blocked.add(1)
    r.switch(4)
    r.key('a', 30, 1, 0)
    assert frames[0][0] == 4
    blocked.add(4)
    r.relative(0, 1200)
    r.tick(1)
    r.relative(0, 25)
    r.relative(6, -1)
    blocked.clear()
    r.tick(1.01)
    assert frames[-1] == (4,2,struct.pack('<Bhhbb',0,1225,0,0,-1))
    assert (1,1,bytes(8)) in frames
    r.relative(0, 100)
    r.tick(2)
    assert not any(r.motion)
    r.remove('a')
    assert not r.held


def test_no_keystroke_logging_or_files(tmp_path, monkeypatch, caplog, capfd):
    monkeypatch.chdir(tmp_path)
    caplog.set_level(logging.DEBUG)
    r, frames, blocked, _ = setup_router()
    for code in [30, 20, 21, 45, 18, 119, 272, 224, 56, 100, 0xffff]:
        for value in (1, 2, 0):
            r.key('dev', code, value, 0)
    assert frames and {n for n, _, _ in frames} == {1}
    assert not r.held and not r.dirty
    assert capfd.readouterr() == ('', '') and not caplog.records
    assert not list(tmp_path.iterdir())


def test_config_swap_rollover():
    assert SETTINGS[0][1:] == [True, True, True, False, False]
    assert hid.reports({56}, True, [0]*4)[1][0] == 8
    assert hid.reports({56}, False, [0]*4)[1][0] == 4
    assert hid.reports(set(range(2,9)), True, [0]*4)[1][2:] == bytes([1])*6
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
    reports = hid.reports({272,276,113}, False, [-32767,32767,-127,127])
    assert reports[2] == struct.pack('<Bhhbb',17,-32767,32767,-127,127)
    assert reports[3] == b'\xe2\0'
    sdp = ET.fromstring(service.record())
    desc = bytes.fromhex(sdp.find(".//text[@encoding='hex']").get('value'))
    assert bits(desc) == {(145,1):8, **{(129,i):len(body)*8 for i, body in reports.items()}}


def test_tap_retries_without_crossing_slots():
    r, frames, blocked, _ = setup_router()
    blocked.add(1)
    r.key('d',58,1,0)
    r.key('d',58,0,0)
    blocked.clear()
    r.tick(.01)
    r.tick(.3)
    assert [b[2][2] for b in frames] == [57,0]
    blocked.add(1)
    r.key('d',58,1,1)
    r.key('d',58,0,1)
    r.switch(2)
    r.tick(1.01)
    assert all(n == 1 for n, _, _ in frames)
