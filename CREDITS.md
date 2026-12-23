# Credits

Projects consulted for Bluetooth HID behaviour and design

- nutki/bt-keyboard-switcher (Apache-2.0)
- BLeeEZ/rpi-kvm (GPL-3.0)
- thanhlev/keyboard_mouse_emulate_on_raspberry and Dreamsorcerer/bthidhub (MIT)
- raspberrypi/rpi-usb-gadget and PiKVM for USB gadget mode

No third-party packages are redistributed here. `prepare.py` downloads the Debian packages listed in [packages.lock](packages.lock) and checks each one against its SHA-256 hash before use.

- python3-evdev (BSD-3-Clause)
- python3-dbus-fast (MIT)
- libjs-jquery and libjs-underscore (MIT)
- libjs-sphinxdoc (BSD-2-Clause, with BSD-3-Clause and MIT components)

The Raspberry Pi OS image that Imager downloads, and the Apple command line tools that `xcode-select --install` downloads, contain other software under its own licence. On the Pi, each package's licence is in `/usr/share/doc/<package>/copyright`.
