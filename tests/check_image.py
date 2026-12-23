"""Check a prepared build/card.img with mtools and the image’s own schemas."""
import io
import json
from pathlib import Path
import struct
import subprocess
import tarfile

from dissect.extfs import ExtFS
from dissect.util.stream import RangeStream
import jsonschema
import yaml

image = Path("build/card.img")
with image.open('rb') as f:
    f.seek(454)
    offset = int.from_bytes(f.read(4), 'little') * 512

    def boot(name):
        return subprocess.check_output(['mcopy', '-i', f'{image}@@{offset}', '::'+name, '-'])

    f.seek(470)
    start, length = struct.unpack('<II', f.read(8))
    root = ExtFS(RangeStream(f, start*512, length*512))

    def read(path):
        return root.get(path).open().read().decode()

    for schema, name in [('cloud-config-v1','user-data'), ('network-config-v2','network-config')]:
        base = '/usr/lib/python3/dist-packages/cloudinit/config/schemas/schema-'
        doc = json.loads(read(base+schema+'.json'))
        jsonschema.validators.validator_for(doc)(doc).validate(yaml.safe_load(boot(name)))
        print(name, 'OK')

    status = read('/var/lib/dpkg/status')
    for pkg in ('bluez', 'python3', 'libc6', 'avahi-daemon', 'openssh-server', 'cloud-init'):
        stanza = next(x for x in status.split('\n\n') if x.startswith('Package: '+pkg+'\n'))
        assert 'Status: install ok installed' in stanza
        print(pkg, stanza.split('Version: ')[1].splitlines()[0])

    for path in ['/usr/bin/hciconfig','/usr/libexec/bluetooth/bluetoothd','/usr/bin/python3']:
        root.get(path)
    version, = [v for v in root.get('/usr/lib/modules').listdir() if v.endswith('-rpi-v8')]
    kernel = f'/usr/lib/modules/{version}/'
    assert 'dwc2.ko' in read(kernel+'modules.builtin')
    for mod in ('usb_f_hid','usb_f_ecm','libcomposite'):
        assert mod + '.ko' in read(kernel+'modules.dep')

with tarfile.open(fileobj=io.BytesIO(boot('km.tar'))) as tar:
    for p in Path('pi').iterdir():
        if p.is_file() and not p.name.startswith('.'):
            assert tar.extractfile(p.name).read() == p.read_bytes()
    for line in Path('packages.lock').read_text().splitlines():
        p = Path('build/debs', Path(line.split()[1]).name)
        assert tar.extractfile(p.name).read() == p.read_bytes()
print('Kernel and offline bundle OK')
