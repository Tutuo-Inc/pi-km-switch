# pi-km-switch

[简体中文](README.zh-CN.md)

A hotkey sends your Mac’s keyboard and mouse to one of four other computers. They see a Bluetooth keyboard and mouse and need no software.

```text
keyboard + mouse → Mac ── one USB-C cable ── Raspberry Pi 4B ── Bluetooth → up to four computers
```

You need an awake, unlocked Mac, a Raspberry Pi 4B, a microSD card (16 GB or larger), a reader and one USB-C data cable. The Mac powers the Pi over that cable.

## Will it work for me?

- **Tested on one desk.** Pi 4B rev 1.4 (4 GB), macOS 26.7, Bluetooth keyboard and Logitech Bluetooth mouse. Three targets together (macOS 15.8, macOS 27.2, Windows 11) reconnected after link loss and Pi restart. The 15.8 Mac also reconnected after its own restart.
- **Untested.** Imager and `./prepare.py` on a physical card (a copy of the image prepared with the same code booted twice on a real Pi 4B), Pi 5, Zero, a fourth target, iPad, wake from sleep and the built-in MacBook keyboard.
- **Partly tested.** The app’s decoder read movement, clicks and two-finger scrolling correctly from a MacBook trackpad on macOS 27.2. Forwarding them to another computer and Magic Mouse are untested. Scrolling moves in wheel steps. Other gestures are unavailable.

Use any number of wired, USB receiver or Bluetooth keyboards and mice together. All keys pass through, including international and media keys, plus up to eight mouse buttons. Hold up to six ordinary keys plus modifiers.

Apple’s top row sends F1–F12. Fn/Globe and macOS Modifier Keys changes don’t carry over. Quit programs that take exclusive control, such as Karabiner-Elements.

> [!WARNING]
> Whoever controls your Mac account or holds the card can type on every connected computer. Never share the card’s contents. If lost, quit KM Switch, forget kmswitch everywhere and prepare a new card. [Security](SECURITY.md)

## Set up

1. In Terminal run `xcode-select --install`. After it installs Git, Python and Swift, run `git clone https://github.com/Tutuo-Inc/pi-km-switch.git && cd pi-km-switch`.
2. **Imager erases the card. Check your selection.** In [Raspberry Pi Imager](https://www.raspberrypi.com/software/) select Raspberry Pi 4 → Raspberry Pi OS (other) → Raspberry Pi OS Lite (64-bit), Debian 13 (trixie). Skip customisation. Reinsert the card after writing.
3. When `bootfs` appears, run `./prepare.py` online. It checks the fresh card, adds the software and keys, verifies and ejects it. Preparing another card replaces the trusted host key on this Mac.
4. Insert the card in the Pi. Connect USB-C to the Mac. Allow the accessory, close Keyboard Setup Assistant, leave other ports empty and keep Internet Sharing off. **Stay connected for five minutes.** Wait for `./km kmctl status` to show `"bluez": true`.
5. Run `./pair.sh 2 Laptop` per computer, changing the slot and menu name. Use 2–3 for Macs, 4–5 for PCs (Alt beside space). Follow the printed Bluetooth instructions. Select kmswitch. Type the six digits shown on that computer in Terminal. Press Return within 30 seconds.
6. Run `./mac/install.sh`. Enable KM Switch in System Settings → Privacy & Security → Accessibility. Allow Local Network and Input Monitoring if asked. Choose Quit & Reopen if offered. Look for “KM Switch ready”. It starts at login.

## Switch

Hold **Control + Option** and press **2–5** for a target, **1** for this Mac or **Tab** to switch between this Mac and the last target. Wireless devices resume on the same target after sleeping.

To switch with a mouse, turn on **Side buttons switch computers** in the menu. Forward selects the next connected computer and Back the previous one, this Mac included. While the Pi is plugged in, they no longer go back and forward in any program.

A keyboard and mouse plugged directly into the Pi should work without the app. Hold Caps Lock and press 1–5. This has only been tested with simulated devices.

**Check the menu bar before typing a password. Stop typing at a connection warning.** KM Switch ignores input for 0.8 seconds, then returns control to the Mac. Lock, sleep and Mac secure input return control immediately.

## Get help

- **Stuck or flat battery?** Unplug the Pi. Allow about two seconds.
- **No reply?** Check Local Network permission and try another data cable. If first boot failed, read `km-first-boot.txt` on `bootfs` and repeat from step 2.
- **Pairing failed?** Wait for the two-minute window to close. Forget kmswitch on the target. For an `unassigned` address in status, run `./km kmctl forget ADDRESS` with that address. Repeat step 5.
- **Replacing a target?** Forget kmswitch there, run `./km kmctl forget 2` for slot 2 and repeat step 5.
- **SSH host key changed?** Never bypass the check. [Diagnostics and reporting](SECURITY.md#diagnostics)
- **Quit** stops the app until next login. To restart it sooner under system supervision, run `launchctl kickstart gui/$(id -u)/local.kmswitch.studio`.

## Update

Quit before reinstalling with `./mac/install.sh` or removing with `./mac/install.sh --uninstall`. The offline Pi gets no automatic security updates. Periodically prepare a current image and pair again.

[Design, updates and direct Pi input](docs/DESIGN.md) · [Credits](CREDITS.md) · [MIT](LICENSE)

Written by [Octuo](https://www.tutuo.ai/en/?utm_source=github&utm_medium=repo&utm_campaign=pi-km-switch) agents with human direction and testing.
