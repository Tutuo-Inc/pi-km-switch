# Design and limits

Keep peripherals on the Mac so login and local input work with the Pi absent.
At rest the app registers shortcuts and keeps SSH ready while the Pi is plugged in. It opens no input devices or event tap.
During forwarding it reads physical HID values without exclusive access, ignores virtual devices
and the Pi gadget, suppresses local delivery and pins the pointer. It restores Caps Lock and the input source on return.
A device that disconnects has its keys released and joins again when it comes back.

One SSH stream carries batches to a Unix socket. The daemon handles USB input and batches in one loop.
Each switch releases the previous target and advances a generation checked on every event.
Keys from the Mac never act as hotkeys on the Pi, and none can loop back through the gadget.
EOF or two seconds without a batch ends the feed. Nonblocking links merge motion and discard stale movement.
Keyboard reports fit six ordinary keys plus modifiers. Mouse reports have five buttons, 16-bit X/Y and two wheels.

The Pi 4B USB-C port carries power, HID and link-local Ethernet. No DHCP server, gateway, DNS server or NAT.
Wi-Fi would share the radio. Keep it off. The [CYW43455 datasheet](https://www.infineon.com/assets/row/public/documents/30/49/infineon-cyw43455-datasheet-en.pdf) (002-15051 Rev. *O §4.1) allows
four active piconets and seven simultaneous ACL links. Budget one piconet per computer acting as central.
The wired Mac leaves all four available.

[HID Profile §5.3](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/hid_v1-1-2_1761240898/HID_v1.1.2/out/en/index-en.html)
defines the attributes in [sdp.py](../pi/sdp.py). Preserve the existing values, including obsolete
0x0200, 0x0208 and 0x020b, for cached pairings. BlueZ runs without its input and audio plugins.
Restore the keyboard/mouse class after registering the profile.
Pairing asks for a passkey on the Pi's side. The Bluetooth controller gives up after 30 seconds without one.

Keep Bluetooth in the initial network namespace. The service needs Unix sockets for control and D-Bus,
raw HCI and network administration for controller policy, and privileged L2CAP ports for HID.
Allow only input devices and the two HID gadget nodes beyond systemd's basic devices.
Only state and runtime directories need persistent and temporary writes.
See [security limits](../SECURITY.md).
