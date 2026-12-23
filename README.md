# pi-km-switch

[简体中文](README.zh-CN.md)

Use the keyboard and mouse on your Mac to work on your other computers. Press a hotkey and a Raspberry Pi passes them on over Bluetooth. The other computers see an ordinary Bluetooth keyboard and mouse, so nothing is installed on them.

```text
keyboard + mouse → Mac ── one USB-C cable ── Raspberry Pi 4B ── Bluetooth → up to four more computers
```

## Before you start

You need a Mac, a Raspberry Pi 4B, a microSD card (16 GB or more), a card reader and a USB-C cable that carries data. The Mac powers the Pi through that cable.

| | |
|---|---|
| **Tested, on one desk** | Pi 4B rev 1.4 (4 GB). Main Mac on macOS 26.7 with a Bluetooth keyboard and a Logitech Bluetooth mouse. Three computers connected at once: macOS 15.8, macOS 27.2 and Windows 11. All three came back by themselves after a dropped link and after a restart of the Pi, macOS 15.8 also after its own restart. |
| **Not tested** | Writing a physical card with Imager and running `./prepare.py` on it: so far a copy of the system image was prepared with the same code, and a real Pi 4B started from it twice. Pi 5 and Zero. A fourth Bluetooth computer (the [radio](docs/DESIGN.md) allows four). iPad. Coming back after sleep. A MacBook's own keyboard, Apple trackpads and Magic Mouse as the source. |
| **Does not work** | The main computer has to be a Mac, awake and unlocked. Trackpad gestures are not passed on. |

> [!WARNING]
> Whoever controls your Mac account or holds the Pi's card can type on every connected computer. If the card is lost, quit KM Switch, forget kmswitch on every computer and prepare a new card. [What is protected and what is not](SECURITY.md)

For two computers and a cable, look at [DeskHop](https://github.com/hrvach/deskhop). If you can install software on every computer, look at [Deskflow](https://github.com/deskflow/deskflow) or [Synergy](https://support.symless.com/hc/en-us/articles/33747192706833-Installing-Synergy-on-Windows).

## Set up

1. **Get the files.** Run `xcode-select --install` in Terminal. It installs Apple's command line tools: Git, Python and the Swift compiler. When it has finished, run `git clone https://github.com/Tutuo-Inc/pi-km-switch.git && cd pi-km-switch`.
2. **Write the card.** In [Raspberry Pi Imager](https://www.raspberrypi.com/software/) choose Raspberry Pi 4, then Raspberry Pi OS (other) → Raspberry Pi OS Lite (64-bit), based on Debian 13 (trixie). Skip customisation. **Imager erases the card, so check that you picked the right one.** When it has finished, take the card out and put it back in. A volume named `bootfs` appears.
3. **Prepare the card.** Run `./prepare.py` while the Mac is online. It accepts only a freshly written card, adds the switch software and a login key made for this Pi, checks what it wrote and ejects.
4. **Connect the Pi.** Put the card in the Pi and connect its USB-C port to the Mac. If macOS asks whether the accessory may connect, allow it. Leave the Pi's other ports empty and Internet Sharing off. If Keyboard Setup Assistant opens, close it. The first start takes a few minutes. Do not unplug the Pi during the first five. It is ready when `./km kmctl status` shows `"bluez": true`.
5. **Pair the other computers, one at a time.** Run `./pair.sh 2 Laptop`. The number becomes the hotkey and the name appears in the menu. Take 2 and 3 for Macs, 4 and 5 for PCs: there the key next to the space bar acts as Alt, as on a PC keyboard. On the other computer choose kmswitch:
   - macOS: System Settings → Bluetooth, point at kmswitch, Connect
   - Windows 11: Settings → Bluetooth & devices → Add device → Bluetooth
   - iPadOS: Settings → Bluetooth

   It shows six digits. Type them in Terminal and press Return within 30 seconds.
6. **Install the Mac app.** Run `./mac/install.sh`, then turn on KM Switch in System Settings → Privacy & Security → Accessibility. If macOS also asks for local network access or Input Monitoring, allow it, and choose Quit & Reopen if it offers that. The app shows “KM Switch ready” and starts at login.

## Use

| Keys | |
|---|---|
| Control + Option + 2 … 5 | Hand keyboard and mouse to that computer |
| Control + Option + 1 | Back to the Mac |
| Control + Option + Tab | Back and forth between the Mac and the last computer |

The menu bar always names the computer you are typing on. Check it before you type a password.

If the connection drops while you type, the app warns you, ignores the keyboard for 0.8 seconds and then gives it back to the Mac, so stop typing when you see the warning. Locking the Mac, sleep and password fields on the Mac return at once.

A wireless keyboard or mouse may fall asleep meanwhile. When it wakes it carries on with the same computer.

Quit in the menu stops the app until the next login. To start it before that, open KM Switch from Spotlight.

## If something goes wrong

- **The keyboard seems stuck, or its battery died while you were on another computer.** Unplug the Pi. The Mac has keyboard and mouse back in about two seconds.
- **The Pi does not answer.** Some USB-C cables only charge, so try another. Allow KM Switch under Privacy & Security → Local Network. After a first start that fails, put the card in the Mac, read `km-first-boot.txt` on `bootfs` and start again at step 2.
- **Pairing fails.** Wait until the two minutes are over, forget kmswitch on the other computer and run `./pair.sh` again. If `./km kmctl status` lists an address under `unassigned`, run `./km kmctl forget ADDRESS` first.
- **You want to replace a computer.** Forget kmswitch on it, run `./km kmctl forget 2`, then pair the new one.
- **SSH reports a changed host key.** Do not bypass it. `./km` checks the key that `./prepare.py` made for this card.
- More detail: `./km journalctl -b -u km-gadget -u km-switch -u bluetooth`. Never share the contents of the card.

## Change and update

- [pi/km.toml](pi/km.toml) holds the Alt/Command order for each slot. Run `./deploy.sh` after changing anything in `pi/`. If you changed the Bluetooth or USB setup, unplug the Pi for a few seconds afterwards.
- Run `./mac/install.sh` again after changing the app, or with `--uninstall` to remove it. It signs with your Developer ID or Apple Development certificate if you have one. Without one, macOS asks for Accessibility again after every rebuild. `SIGN_IDENTITY` overrides the choice.
- The Pi joins no network, so it gets no automatic security updates. From time to time write a card with a current image, then pair again.
- A keyboard and mouse plugged into the Pi should work without the app: hold Caps Lock and press 1 to 5. Tested with simulated devices only.

[Design](docs/DESIGN.md) · [Security](SECURITY.md) · [Credits](CREDITS.md) · [MIT license](LICENSE)

Written by the agents in [Octuo](https://www.tutuo.ai/en/?utm_source=github&utm_medium=repo&utm_campaign=pi-km-switch), directed and tested by a person.
