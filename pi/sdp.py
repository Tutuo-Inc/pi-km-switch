"""Bluetooth HID Profile §5.3 and Core SDP universal attributes."""
from xml.etree.ElementTree import Element, SubElement, tostring

from hid import BLUETOOTH


def record():
    def protocol(psm):
        return [[('uuid', 0x100), psm], [('uuid', 0x11)]]

    # Preserve even the deprecated attributes for hosts caching the 1.1 record.
    service = ('uuid', 0x1124)
    attributes = [
        (0x0001, 'ServiceClassIDList', [service]),
        (0x0004, 'ProtocolDescriptorList', protocol(17)),
        (0x0005, 'BrowseGroupList', [('uuid', 0x1002)]),
        (0x0006, 'LanguageBaseAttributeIDList', [0x656e, 106, 256]),
        (0x0009, 'BluetoothProfileDescriptorList', [[service, 0x101]]),
        (0x000d, 'AdditionalProtocolDescriptorLists', [protocol(19)]),
        (0x0100, 'ServiceName', ('text', 'kmswitch')),
        (0x0200, 'HIDDeviceReleaseNumber', 0x100),
        (0x0201, 'HIDParserVersion', 0x111),
        (0x0202, 'HIDDeviceSubclass', ('uint8', 0xc0)),
        (0x0203, 'HIDCountryCode', ('uint8', 0)),
        (0x0204, 'HIDVirtualCable', True),
        (0x0205, 'HIDReconnectInitiate', True),
        (0x0206, 'HIDDescriptorList', [[('uint8', 0x22), BLUETOOTH]]),
        (0x0207, 'HIDLANGIDBaseList', [[0x409, 256]]),
        (0x0208, 'HIDSDPDisable', False),
        (0x0209, 'HIDBatteryPower', False),
        (0x020a, 'HIDRemoteWake', True),
        (0x020b, 'HIDProfileVersion', 0x101),
        (0x020c, 'HIDSupervisionTimeout', 8000),
        (0x020d, 'HIDNormallyConnectable', True),
        (0x020e, 'HIDBootDevice', False),
    ]

    def encode(parent, value):
        if isinstance(value, list):
            seq = SubElement(parent, 'sequence')
            for item in value:
                encode(seq, item)
        elif isinstance(value, bytes):
            SubElement(parent, 'text', encoding='hex', value=value.hex())
        elif isinstance(value, bool):
            SubElement(parent, 'boolean', value=str(value).lower())
        else:
            tag, data = value if isinstance(value, tuple) else ('uint16', value)
            SubElement(parent, tag, value=f'0x{data:04x}' if tag == 'uuid' else str(data))

    root = Element('record')
    for number, _, value in attributes:
        encode(SubElement(root, 'attribute', id=f'0x{number:04x}'), value)
    return tostring(root, encoding='unicode')
