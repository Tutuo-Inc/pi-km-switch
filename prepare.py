#!/usr/bin/env python3
"""Configure an already imaged, mounted card. Never open a device."""
import hashlib
import io
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile

DISKUTIL = '/usr/sbin/diskutil'
KEYS = Path.home()/'.km-switch'
OVERLAY = b'\n[all]\ndtoverlay=dwc2,dr_mode=peripheral\ndtoverlay=disable-wifi\n'


def disk(*args):
    return plistlib.loads(subprocess.check_output([DISKUTIL, *args], stderr=subprocess.DEVNULL))


def find():
    parts = [p for d in disk('list', '-plist')['AllDisksAndPartitions']
             for p in d.get('Partitions', []) if p.get('VolumeName') == 'bootfs' and p.get('MountPoint')]
    if len(parts) != 1:
        sys.exit('Mount exactly one bootfs volume from Raspberry Pi Imager.')
    mount = parts[0]['MountPoint']
    p = disk('info', '-plist', mount)
    drive = p['ParentWholeDisk']
    d = disk('info', '-plist', drive)
    bus = d['BusProtocol']
    # Internal describes the reader on a built-in SD slot.
    if not (re.fullmatch('disk[0-9]+', drive) and d['DeviceIdentifier'] == drive
            and d['WholeDisk'] is True and d['VirtualOrPhysical'] == 'Physical'
            and type(d['Internal']) is bool and type(d['TotalSize']) is int and d['TotalSize'] > 0
            and d['RemovableMedia'] is True and d['WritableMedia'] is True
            and (bus == 'Secure Digital' or bus == 'USB' and d['Internal'] is False)
            and p['DeviceIdentifier'] == parts[0]['DeviceIdentifier'] == drive+'s1'
            and Path(mount).is_absolute() and p['MountPoint'] == mount and p['FilesystemType'] == 'msdos'
            and p['VolumeName'] == 'bootfs' and p['WritableVolume'] is True):
        sys.exit('Use a writable removable SD card in an SD or external USB reader.')
    return Path(mount), drive, bus, d['TotalSize']


def fresh(root):
    def active(name):
        return [s.strip() for s in (root/name).read_text().splitlines()
                if s.strip() and not s.lstrip().startswith('#')]
    cfg = (root/'config.txt').read_bytes()
    issue = (root/'issue.txt').read_text()
    if not (issue.startswith('Raspberry Pi reference ') and issue.strip().endswith('stage2')
            and re.fullmatch(r'console=serial0,115200 console=tty1 root=PARTUUID=[0-9a-fA-F]{8}-02 '
                             r'rootfstype=ext4 fsck.repair=yes rootwait resize', (root/'cmdline.txt').read_text().strip())
            and 'arm_64bit=1' in active('config.txt') and cfg.rstrip().endswith(b'[all]')
            and not any(line.startswith(('include', 'kernel=', 'initramfs ', 'cmdline=', 'arm_64bit=0'))
                        for line in active('config.txt'))
            and active('meta-data') == ['dsmode: local', 'instance_id: rpios-image']
            and (root/'user-data').read_text().startswith('#cloud-config')
            and 'cloud-init' in (root/'network-config').read_text()
            and not active('user-data') and not active('network-config')
            and all((root/f).is_file() for f in ('kernel8.img','bcm2711-rpi-4-b.dtb','start4.elf'))
            and not any((root/f).exists() for f in ('km.tmp','km.tar','km-host','firstrun.sh','wpa_supplicant.conf','ssh','ssh.txt',
                                                    'userconf','userconf.txt','km-first-boot.txt'))):
        sys.exit('Expected fresh Raspberry Pi OS Lite 64-bit without customisation or prior preparation.')
    return cfg + OVERLAY


def bundle():
    if subprocess.run(['./fetch.sh'], capture_output=True).returncode:
        sys.exit('Package download or verification failed, check Internet access and retry.')
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w', format=tarfile.GNU_FORMAT) as tar:
        def add(path, digest=None):
            header = tarfile.TarInfo(path.name)
            header.mode = 0o755 if path.suffix == '.sh' else 0o644
            data = path.read_bytes()
            if digest and hashlib.sha256(data).hexdigest() != digest:
                sys.exit('Package verification failed.')
            header.size = len(data)
            tar.addfile(header, io.BytesIO(data))
        for p in sorted(Path('pi').iterdir()):
            if p.name == 'kmctl' or p.suffix in ('.py','.sh','.toml','.service','.conf'):
                add(p)
        for line in Path('packages.lock').read_text().splitlines():
            digest, url = line.split()
            path = Path('build/debs')/Path(url).name
            add(path, digest)
    return buf.getvalue()


def generate(path):
    subprocess.run(['/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-C','','-f',path],
                   stdin=subprocess.DEVNULL, capture_output=True, check=True)
    return Path(str(path)+'.pub').read_text().strip()


def files(config, tmp):
    payload = bundle()
    client = KEYS/'id_ed25519'
    if not client.exists():
        generate(client)
    public = subprocess.check_output(['/usr/bin/ssh-keygen','-y','-P','','-f',client],
                                     stderr=subprocess.DEVNULL, text=True).strip()
    if not public.startswith('ssh-ed25519 '):
        sys.exit('Expected a dedicated Ed25519 switch key.')
    public = ' '.join(public.split()[:2])
    host = generate(tmp/'host')
    (tmp/'known_hosts').write_text('kmswitch.local '+host+'\n')
    cfg = Path('cloud/user-data').read_text().replace('@KEY@', public)
    return {'km.tar': payload, 'config.txt': config, 'network-config': Path('cloud/network-config').read_bytes(),
            'km-host': (tmp/'host').read_bytes(), 'user-data': cfg.encode()}


def inject(data):
    for name, content in data.items():
        with open('km.tmp', 'xb') as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        os.replace('km.tmp', name)
    if any(Path(name).read_bytes() != content for name, content in data.items()):
        sys.exit('Card readback failed, do not boot this card.')


def main():
    if len(sys.argv) != 1:
        sys.exit('Run ./prepare.py without arguments.')
    os.chdir(Path(__file__).resolve().parent)
    card = find()
    mount, drive, bus, size = card
    config = fresh(mount)
    print(f'Found {mount} on {drive} ({bus}, {size/1e9:.1f} GB).', flush=True)
    KEYS.mkdir(mode=0o700, exist_ok=True)
    if KEYS.is_symlink() or KEYS.stat().st_uid != os.getuid():
        sys.exit('Expected a private switch directory belonging to this account.')
    KEYS.chmod(0o700)
    with tempfile.TemporaryDirectory(dir=KEYS) as folder:
        tmp = Path(folder)
        data = files(config, tmp)
        here = os.getcwd()
        os.chdir(mount)
        if find() != card or not mount.samefile('.') or fresh(Path('.')) != config:
            sys.exit('The mounted card changed during preparation.')
        inject(data)
        os.chdir(here)  # or the card stays busy and cannot be ejected
        (tmp/'known_hosts').replace(KEYS/'known_hosts')
    if find() != card or subprocess.run([DISKUTIL, 'eject', drive], capture_output=True).returncode:
        sys.exit('Verified but could not eject the card, eject it in Finder.')
    print('Verified and ejected.')


if __name__ == '__main__':
    try:
        main()
    except (KeyError, TypeError, ValueError, OSError, subprocess.SubprocessError, plistlib.InvalidFileException):
        sys.exit('Preparation failed, check the card, network and package checksums before retrying.')
