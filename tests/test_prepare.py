from pathlib import Path
import pytest
import prepare


def test_media(monkeypatch, tmp_path):
    part = dict(DeviceIdentifier='disk1s1', VolumeName='bootfs', MountPoint=str(tmp_path),
                FilesystemType='msdos', ParentWholeDisk='disk1', WritableVolume=True)
    drive = dict(DeviceIdentifier='disk1', WholeDisk=True, VirtualOrPhysical='Physical',
                 RemovableMedia=True, WritableMedia=True, TotalSize=1, BusProtocol='USB', Internal=False)
    parts = []
    def query(op, flag, *args):
        if op == 'list':
            return {'AllDisksAndPartitions': [{'Partitions': parts}]}
        return drive if args == ('disk1',) else part
    monkeypatch.setattr(prepare, 'disk', query)
    for parts in ([], [part, part]):
        with pytest.raises(SystemExit):
            prepare.find()
    parts = [part]
    assert prepare.find()[0] == tmp_path
    drive['Internal'] = True
    with pytest.raises(SystemExit):
        prepare.find()
    drive['BusProtocol'] = 'Secure Digital'
    assert prepare.find()[0] == tmp_path
    for field, bad in [('RemovableMedia', False), ('VirtualOrPhysical', 'Virtual'),
                       ('BusProtocol', 'PCI'), ('WritableMedia', False)]:
        with monkeypatch.context() as patch:
            patch.setitem(drive, field, bad)
            with pytest.raises(SystemExit):
                prepare.find()


def test_provision(tmp_path, monkeypatch):
    monkeypatch.setattr(prepare, 'KEYS', tmp_path)
    monkeypatch.setattr(prepare, 'bundle', lambda: b'payload')
    card = tmp_path/'card'
    card.mkdir()
    for name in ['kernel8.img','bcm2711-rpi-4-b.dtb','start4.elf','network-config']:
        (card/name).touch()
    (card/'issue.txt').write_text('Raspberry Pi reference date\nstage2')
    (card/'meta-data').write_text('dsmode: local\ninstance_id: rpios-image')
    (card/'network-config').write_text('# cloud-init')
    (card/'cmdline.txt').write_text('console=serial0,115200 console=tty1 root=PARTUUID=00000000-02 '
                                    'rootfstype=ext4 fsck.repair=yes rootwait resize')
    (card/'config.txt').write_text('arm_64bit=1\n[all]')
    (card/'user-data').write_text('users: []')
    with pytest.raises(SystemExit):
        prepare.fresh(card)
    (card/'user-data').write_text('#cloud-config')
    data = prepare.files(prepare.fresh(card), tmp_path)
    assert (tmp_path/'id_ed25519').read_bytes() not in data['user-data']
    assert (tmp_path/'id_ed25519.pub').read_bytes().strip() in data['user-data']
    assert data['km-host'] == (tmp_path/'host').read_bytes()
    assert b'PRIVATE KEY' not in data['user-data']
    assert (tmp_path/'host.pub').read_bytes().strip() in (tmp_path/'known_hosts').read_bytes()
    monkeypatch.chdir(card)
    prepare.inject(data)
    with pytest.raises(SystemExit):
        prepare.fresh(Path('.'))
