# Security

Treat the switch as one keyboard for all your computers. Use it only between computers you trust equally.

## Who can type on your computers

- **Whoever controls your Mac account.** The app and its login key (`~/.km-switch`) live there. Keep that folder private.
- **Whoever holds the Pi's card.** It is not encrypted. It holds the Bluetooth keys of every paired computer and the Pi's SSH host key. If you lose it, quit KM Switch, forget kmswitch on every computer and prepare a new card.
- **Whoever can plug a keyboard into the Pi.** That keyboard can also open a pairing window. Connect only devices you trust, HDMI displays included.
- **Whoever changes the software on the card.** To the Mac the Pi is a USB keyboard, even at the login window. A manipulated image or update could type there as well.

## What is protected

- **Bluetooth.** A computer can pair only during a two-minute window that you open, and only with the six digits it shows. Outside that window the Pi is not discoverable. Every connection must be authenticated and encrypted with a 16-byte key, or it is refused.
- **Network.** Wi-Fi is off and the Ethernet port is not used. The Pi talks to the Mac over the USB cable alone. SSH accepts only the key made for this Pi, and the Mac checks the Pi's host key from the first connection on. The app looks for the Pi only while it is plugged in. Leave Internet Sharing off.
- **On the Pi.** The service that handles your input runs in a systemd sandbox without network access. The everyday account can send it commands and install updates, nothing more. Installing an update is as powerful as root, because the update is the code that runs.
- **Keystrokes.** They are handled in memory. Nothing logs or stores them, not even in error messages, and core dumps are off.

## What is not protected

- **Keys can land in the wrong place.** If the connection drops while you type, the app ignores the keyboard for 0.8 seconds, shows a warning and then returns it to the window in front on the Mac. If the app itself crashes there is no such pause. Stop typing when you are not sure where the keys go.
- **Bugs in the Bluetooth stack.** The service runs as root inside its sandbox and talks to BlueZ. A flaw in BlueZ or in the radio's firmware could still give someone nearby control of the Pi. It gets no automatic updates, so renew the card from time to time.
- **The starting point.** Card preparation catches mistakes, not attacks. You have to trust the Mac, this source, Raspberry Pi Imager and the image it writes. The Pi deletes its host key from the boot partition on the first start, but flash memory may keep an old copy.
- **Everything around it.** System diagnostics, swap and the software on the computer you type on are outside its reach.

## Report a problem

Use **Security → Report a vulnerability** on GitHub, which stays private. Include versions and steps that work with made-up data. Never send card images, keys, passkeys, recorded input or logs you have not checked.
