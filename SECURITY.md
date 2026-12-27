# Security

Use this switch only between computers you trust equally. Treat it as one keyboard shared by all of them.

## Who can type

- Anyone controlling the Mac account can use the app and its login key. Keep `~/.km-switch` private.
- The card is unencrypted. It holds the Pi’s SSH host key and the Bluetooth keys for every paired computer. If it goes missing, follow the [lost-card warning](README.md).
- Someone with physical access can plug in a keyboard and even open a [pairing window](docs/DESIGN.md#input-directly-on-the-pi). Connect only devices you trust, including HDMI displays.
- The Mac sees the Pi as a USB keyboard even at login. A malicious image or update could type there.

## Connections

During pairing, enter only the six digits shown by your intended computer. The first request occupies the prompt. Once a device got digits, only that one may ask again until the window ends. If an unexpected device gets there first, cancel and retry. The two-minute window can extend to finish pairing after a late answer. Closing the pairing sheet ends it at once, and nothing can pair outside it. The Pi then stops being discoverable. A slow or busy Bluetooth service can delay that by about 20 seconds, after which the radio restarts. Both Bluetooth channels require authenticated encryption with a 16-byte key.

Wi-Fi is disabled. Leave Ethernet disconnected and Internet Sharing off. The Pi uses the USB link. The app checks USB vendor and product IDs before starting SSH, but other gadgets can share those IDs. Name lookups can reach other local networks. A conflicting reply can prevent connection. SSH checks the card’s host key even on the first connection.

Card preparation reuses the Mac account’s dedicated SSH login key and installs only its public half on the Pi. The Pi account has a shell, access to system logs and permission to send control commands. Its update command runs supplied code as root.

## Failure modes

The input service runs as root inside a systemd sandbox without IP access. A bug in BlueZ or radio firmware could still give a nearby attacker control. See [updates](README.md#update).

On connection loss, input returns to the frontmost Mac window after the [warning pause](README.md#switch). A crash skips the pause and can leave Caps Lock or the input source changed. Stop typing whenever the destination is uncertain. When the computer in use is removed, renumbered or paired again, a keyboard on the Pi types nowhere until a shortcut chooses one.

The app and service handle keystrokes in memory, omit them from logs and error messages, and disable core dumps. System diagnostics, swap and receiving applications are outside their control.

Card checks catch mistakes. You must trust the Mac, source, Imager and OS image. First boot deletes the host key from the boot partition, but flash storage can retain old copies.

## Diagnostics

Inspect `./km kmctl status` and `./km journalctl -b -u km-gadget -u km-switch -u bluetooth` locally. Remove device addresses and labels before sharing details. Never send card images, keys, passkeys, recorded input or unchecked logs.

Report vulnerabilities privately through **Security → Report a vulnerability** on GitHub. Include versions and steps using made-up data.
