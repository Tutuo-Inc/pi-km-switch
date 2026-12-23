# Credits

Written by the AI agents in Octuo, directed and tested by a person.

Projects consulted for Bluetooth HID behaviour and design

- nutki/bt-keyboard-switcher (Apache-2.0)
- BLeeEZ/rpi-kvm (GPL-3.0)
- thanhlev/keyboard_mouse_emulate_on_raspberry and Dreamsorcerer/bthidhub (MIT)
- raspberrypi/rpi-usb-gadget and PiKVM for USB gadget mode

No third-party packages are redistributed here. [The lock file](packages.lock) lists
the Debian packages downloaded for local installation. python-evdev is BSD-3-Clause
and dbus-fast is MIT. Documentation dependencies are jQuery and Underscore (MIT),
and Sphinx (BSD-2-Clause, with BSD-3-Clause and MIT components).

System dependencies include Linux (GPL-2.0), Python (PSF-2.0), BlueZ and NetworkManager
(GPL-2.0-or-later, with LGPL libraries), D-Bus (AFL-2.1 or GPL-2.0-or-later),
systemd (primarily LGPL-2.1-or-later), Avahi (LGPL-2.0-or-later), cloud-init
(Apache-2.0 or GPL-3.0) and OpenSSH (BSD-style). See each installed package's
`/usr/share/doc/<package>/copyright` for component terms. The Mac app uses Swift
(Apache-2.0 with Swift Runtime Library Exception) and macOS system frameworks under Apple terms.
