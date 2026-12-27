import asyncio
import logging
from pathlib import Path
import select
import shutil
import socket
import subprocess
import sys
from types import SimpleNamespace

import pytest

import feed
import hid
from test_input import setup_router


class FakeUInput:
    def __init__(self):
        self.events = []

    def write(self, kind, code, value):
        self.events.append((kind, code, value))


def test_translate_and_privacy(tmp_path, monkeypatch, capfd, caplog):
    monkeypatch.chdir(tmp_path)
    caplog.set_level(logging.DEBUG)
    ui = FakeUInput()
    for page, usage, value in [(7,227,1), (7,4,1), (7,4,0), (7,227,0), (9,5,1),
                               (12,205,1), (1,56,-3), (12,568,5), (7,65535,1), (7,4,2),
                               (7,230,1), (7,231,0), (12,0x3ff,1), (9,9,1), (7,3,1), (7,50,1)]:
        feed.translate(feed.EVENT.pack(page, usage, value), ui.write)
    assert ui.events == [(1,(7,226),1), (1,(7,4),1), (1,(7,4),0), (1,(7,226),0), (1,(9,5),1),
                         (1,(12,205),1), (2,(1,56),-3), (2,(12,568),5),
                         (1,(7,231),1), (1,(7,230),0), (1,(12,0x3ff),1), (1,(7,50),1)]
    assert capfd.readouterr() == ('', '') and not caplog.records and not list(tmp_path.iterdir())


def batch(generation, target=0, *keys):
    return feed.HEADER.pack(generation, target, len(keys)) + b''.join(
        feed.EVENT.pack(7, k, 1) for k in keys)


def run(data, *, initial=1, timeout=False):
    router, frames, _, _ = setup_router()
    router.switch(initial)
    frames.clear()
    replies = []
    radio = SimpleNamespace(links={3,4}, prompt=None, status=lambda: {'connected': [3,4]})

    async def drain():
        router.tick(feed.time.monotonic() + len(replies) * .009)
        replies.append((feed.STATUS.unpack(writer.data), frames.copy()))
        frames.clear()

    writer = SimpleNamespace(write=lambda data: setattr(writer, 'data', data), drain=drain)

    async def session():
        reader = asyncio.StreamReader()
        reader.feed_data(data)
        if not timeout:
            reader.feed_eof()
        with pytest.raises(TimeoutError if timeout else asyncio.IncompleteReadError):
            await feed.serve(reader, writer, router, radio)

    asyncio.run(session())
    assert not router.feeding and not router.held and router.slot == initial
    return replies, frames


def test_slot_fence_and_disconnect():
    data = batch(0, 0, 4) + batch(0, 2) + batch(0, 3) + batch(0, 0, 5)
    data += batch(1, 4) + batch(1, 3) + batch(1, 0, 6) + batch(2, 2)
    replies, frames = run(data)
    assert [s[1] for s, _ in replies] == [1,1,3,3,4,4,4,4]
    assert [s[3] for s, _ in replies] == [0,2,0,0,0,0,0,2]
    assert all(body == hid.EMPTY[rid] for _, sent in replies for n, rid, body in sent)
    assert set(frames) == {(4,i,b) for i,b in hid.EMPTY.items()}


def test_caps_lock_from_the_mac_is_only_a_key():
    replies, _ = run(batch(0, 3) + batch(1, 0, 57, 33, 19))  # Caps Lock, 4, P
    status, sent = replies[1]
    assert status == (1, 3, 24, 0)
    assert set([body for _, rid, body in sent if rid == 1][-1][2:]) == {57, 33, 19, 0}


@pytest.mark.parametrize('first', [0, 1])
def test_nowhere_reads_as_this_mac_and_stays(first):
    # 0: no computer chosen when the Mac comes. 1: the computer it uses goes away meanwhile.
    router, frames, _, _ = setup_router()
    router.switch(first)
    generation = router.generation
    seen = []
    radio = SimpleNamespace(links={3}, prompt=None, status=lambda: {'connected': [3]})

    async def drain():
        seen.append((writer.data[4], router.slot))
        if first and len(seen) == 2:
            router.switch(0)  # as Radio.release does

    writer = SimpleNamespace(write=lambda data: setattr(writer, 'data', data), drain=drain)

    async def session():
        reader = asyncio.StreamReader()
        reader.feed_data(batch(generation, 0, 4) + batch(generation, 3) + batch(generation+1, 0, 5))
        reader.feed_eof()
        frames.clear()
        with pytest.raises(asyncio.IncompleteReadError):
            await feed.serve(reader, writer, router, radio)

    asyncio.run(session())
    assert router.slot == 0
    # The wire knows 1 to 5 only, so that an app from before this reads it as well.
    assert seen == ([(1, 0), (3, 3), (3, 3)] if not first else [(1, 1), (3, 3), (1, 0)])


@pytest.mark.parametrize('first,parked,pick', [
    (1, True, 4),   # parked, then someone at the Pi picks a computer: it stays theirs
    (1, True, 3),   # ... the very number the Mac was on
    (0, False, 1),  # the Mac came to a parked Pi, then someone there picks the Mac
])
def test_a_choice_at_the_pi_outlasts_the_session(first, parked, pick):
    router, _, _, _ = setup_router()
    router.switch(first)
    generation = router.generation
    radio = SimpleNamespace(links={3, 4}, prompt=None, status=lambda: {'connected': [3, 4]})

    async def drain():
        if parked:
            router.switch(0)
        router.switch(pick)

    writer = SimpleNamespace(write=lambda data: None, drain=drain)

    async def session():
        reader = asyncio.StreamReader()
        reader.feed_data(batch(generation, 3))
        reader.feed_eof()
        with pytest.raises(asyncio.IncompleteReadError):
            await feed.serve(reader, writer, router, radio)

    asyncio.run(session())
    assert router.slot == pick


@pytest.mark.parametrize('timeout', [False, True])
def test_broken_stream_releases(timeout, tmp_path, monkeypatch, capfd, caplog):
    monkeypatch.chdir(tmp_path)
    caplog.set_level(logging.DEBUG)
    caplog.set_level(logging.INFO, logger='asyncio')
    _, frames = run(batch(0, 3) + batch(1, 0, 4, 5, 6) + b'abc', timeout=timeout)
    assert set(frames) == {(3,i,b) for i,b in hid.EMPTY.items()}
    run(batch(1, 0, 4), initial=3)
    assert capfd.readouterr() == ('', '') and not caplog.records and not list(tmp_path.iterdir())


@pytest.mark.skipif(not shutil.which('swiftc'), reason='Swift toolchain required')
def test_swift_through_router(tmp_path):
    exe = tmp_path / 'encoder'
    subprocess.run(['swiftc','-j','1','mac/Routing.swift','tests/Encoder.swift','-o',exe], check=True)
    before = set(tmp_path.iterdir())
    result = subprocess.run([exe], cwd=tmp_path, capture_output=True)
    assert result.returncode == 0 and not result.stderr and set(tmp_path.iterdir()) == before
    replies, releases = run(result.stdout)
    for slot, (status, sent), masks in [(3,replies[1],[8,4,128,64]), (4,replies[4],[4,8,64,128])]:
        assert status == (slot-2,slot,24,0)
        assert {n for n,_,_ in sent} == {slot}
        keys = [body for _,rid,body in sent if rid == 1]
        assert keys[::2] == [bytes([mask])+bytes(7) for mask in masks] + [b'\0\0\4'+bytes(5)]
        assert keys[1::2] == [bytes(8)]*5
        assert (slot,2,b'\1\x40\x01'+bytes(4)) in sent
        assert (slot,3,b'\xe9\0') in sent
    assert set(releases) == {(4,i,b) for i,b in hid.EMPTY.items()}


@pytest.mark.skipif(not shutil.which('swiftc'), reason='Swift toolchain required')
def test_link_timeout_eof_and_silence(tmp_path):
    exe = tmp_path / 'link'
    subprocess.run(['swiftc','-j','1','mac/Routing.swift','mac/Link.swift',
                    'tests/LinkCheck.swift','-o',exe], check=True)
    before = set(tmp_path.iterdir())
    result = subprocess.run([exe], cwd=tmp_path, capture_output=True, timeout=5)
    assert result.returncode == 0
    assert result.stdout == result.stderr == b'' and set(tmp_path.iterdir()) == before


@pytest.mark.skipif(not shutil.which('swiftc'), reason='Swift toolchain required')
def test_pointer_on_synthetic_events(tmp_path):
    exe = tmp_path / 'pointer'
    subprocess.run(['swiftc','-j','1','mac/Pointer.swift','mac/Routing.swift',
                    'tests/PointerCheck.swift','-o',exe], check=True)
    before = set(tmp_path.iterdir())
    result = subprocess.run([exe], cwd=tmp_path, capture_output=True, timeout=30)
    assert result.returncode == 0 and result.stdout == result.stderr == b''
    assert set(tmp_path.iterdir()) == before


@pytest.mark.skipif(not shutil.which('swiftc'), reason='Swift toolchain required')
def test_touch_check_builds(tmp_path):
    # Built, never run here: it shows a window and waits for a person.
    subprocess.run(['swiftc','-j','1','tests/TouchCheck.swift','mac/Pointer.swift',
                    'mac/Routing.swift','-o',tmp_path / 'touchcheck'], check=True)
    assert (tmp_path / 'touchcheck').exists()


def test_stdio_relay_and_eof(tmp_path, monkeypatch):
    # Isolate the relay's core limit in a child. Substitute only the local
    # control socket, leaving the SSH-facing byte stream and EOF path intact.
    source = str(Path('pi').resolve())
    monkeypatch.chdir(tmp_path)
    with socket.socket(socket.AF_UNIX) as server:
        server.bind('control')
        server.listen()
        server.settimeout(3)
        script = """
import sys
sys.path.insert(0, sys.argv[1])
import feed
feed.relay('control')
"""
        with subprocess.Popen([sys.executable, '-B', '-c', script, source],
                              cwd=tmp_path, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as child:
            stream = batch(1, 0, 4, 5, 6)
            server.settimeout(.5)
            with pytest.raises(TimeoutError):
                server.accept()  # an idle link does not reach the daemon
            child.stdin.write(stream)
            child.stdin.flush()
            server.settimeout(3)
            with server.accept()[0] as peer:
                peer.settimeout(3)
                reply = feed.STATUS.pack(1, 3, 24, 0)
                assert peer.recv(5, socket.MSG_WAITALL) == b'feed\n'
                assert peer.recv(len(stream), socket.MSG_WAITALL) == stream
                peer.sendall(reply)
                assert select.select([child.stdout], [], [], 3)[0]
                output, err = child.communicate(timeout=3)
                assert child.returncode == 0 and not err and output == reply
                assert not peer.recv(1)
    assert {p.name for p in tmp_path.iterdir()} == {'control'}


@pytest.mark.parametrize('page,usages,rid', [
    (7, [u for u in range(4,256) if not 224 <= u <= 231], 1),
    (9, range(1,9), 2),
    (12, [u for u in range(1,1024) if u != 568], 3),  # AC Pan is relative
])
def test_usage_round_trip(page, usages, rid):
    data = batch(0, 3)
    for u in usages:
        data += feed.HEADER.pack(1,0,2) + feed.EVENT.pack(page,u,1) + feed.EVENT.pack(page,u,0)
    replies, _ = run(data)
    for u, (_, frames) in zip(usages, replies[1:], strict=True):
        if page == 7:
            body = bytes([0,0,u])+bytes(5)
        elif page == 9:
            body = bytes([1 << (u-1)])+bytes(6)
        else:
            body = u.to_bytes(2,'little')
        assert frames == [(3,rid,body), (3,rid,hid.EMPTY[rid])]
