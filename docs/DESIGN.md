# Design and limits

## Where input goes

Leave the keyboard and mouse on the Mac so login and local input work with the Pi unplugged. At rest the app registers shortcuts and opens no input devices. If side buttons switch computers, an event tap for middle and side clicks stays open. It sees nothing else. SSH setup can take a second, so the app keeps a connection ready when it detects the USB gadget. The relay waits for the first byte before contacting the daemon.

While forwarding, the app reads physical HID devices without taking exclusive control. It skips virtual devices and the Pi gadget. An event tap blocks local delivery and pins the pointer by warping it back. A disappearing device releases its keys and rejoins on return. On a normal return the app restores Caps Lock and the input source.

Raw keys precede macOS modifier remapping. The tap also catches the two shortcuts back to the Mac if raw input fails or modifiers predate capture. With remapped keys, the local shortcut can differ from the physical one used while forwarding. The app stops on lock or sleep. A network failure gives the user a short pause to stop typing. See [failure modes](../SECURITY.md).

While any program on the Mac uses secure input, usually for a password field, macOS shows keyboards only to the front program and lets keystrokes pass by the tap. A test browser in the background is enough. So KM Switch is the front program while input is elsewhere and hands the front back on return. Secure input that begins meanwhile then changes nothing. If it began earlier, or while another program had come to the front, macOS hides the keyboards until it ends, along with any mouse that also claims to be a keyboard. The app notices with a read and takes all input from events instead: the pointer from the tap, and keystrokes as the front program. Those come after modifier remapping and leave out media keys. Each change of source releases whatever is held down on the other computer.

macOS acts on its own shortcuts before the front program sees them, so the app turns them off while it is in front. When another program takes the front during secure input, keystrokes go there until the app has it back, which took 10 to 40 ms in our tests. Once such visits add up to 0.3 seconds, without three quiet seconds in between, the app returns to the Mac and names the program. The process ID that macOS lists for secure input is the front program’s, not that of the one that asked for it.

macOS does not let others in front of a program that takes a password, unless the user asked for it or they use secure input themselves. It cannot tell that someone asked for input to be on another computer. So if any program has secure input on when the app comes to the front, the app turns it on too, for that one request. The keystrokes then stay out of the password field.

The login item is marked as interactive. As an ordinary background job it ran behind every other program. On a Mac with a load of 33 on 24 cores a round trip to the Pi then took 19 ms in the middle and 35 ms at the 99th percentile, against 4 and 6 ms.

## Touch surfaces

While an `AppleMultitouchDevice` is present, macOS interprets touch data. The tap supplies movement and buttons for every pointer. Ignoring those raw HID fields avoids duplicates. Cursor deltas include our warps, so [Pointer.swift](../mac/Pointer.swift) reads unaccelerated fields 170 and 171. It ignores software events with a nonzero source process ID. After a warp macOS can freeze the pointer for 0.25 seconds, so the tap ends that every time. On macOS 27.2 touch events kept arriving with or without this.

Ordinary wheels still use raw HID. For continuous scrolling, undo natural scrolling, accumulate ten points per wheel step and keep the remainder. Reverse the horizontal sign because [Apple’s driver](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDFamily/IOHIDEventDriver.cpp) negates AC Pan, where positive means right.

To check a surface manually, run these commands from the repository root with an unused output path.

```sh
mkdir -p build
swiftc -j 1 tests/TouchCheck.swift mac/Pointer.swift mac/Routing.swift -o build/TouchCheck
build/TouchCheck build/result.json
```

[TouchCheck](../tests/TouchCheck.swift) uses the same decoder. Its window stays out of focus and needs no input permissions. Move, click, right-click and scroll all four ways inside it. Compare the live HID values with the checklist. The first two seconds of movement pin the pointer as the app does. Completion writes one JSON object with event counts, delta sums, subtypes, source process IDs, scroll points and steps by direction. `pinnedEvents` counts what arrived while pinned. Around eight would mean that macOS still held events back. It omits positions and keys. CI compiles the window and runs synthetic checks without posting events.

## Transport and reports

One SSH stream carries batches to a Unix socket. The daemon handles batches and USB input in one event loop. Each switch releases the previous target and advances a generation checked on every event. When the number in use is about to mean another computer, or none, the router has no target until a shortcut picks one. The Mac reads that as its own turn. The Mac stops if another target takes over. Mac input cannot trigger Pi shortcuts or loop back through the gadget. EOF or two seconds without a batch ends the feed, and the router goes back to this Mac unless someone chose otherwise meanwhile. Nonblocking links merge motion and discard stale movement.

The router uses HID pages and usages. For Pi devices, [hid.py](../pi/hid.py) reverses the [Linux input mapping](https://github.com/torvalds/linux/blob/master/drivers/hid/hid-input.c). Some Linux codes combine several usages, so the original key can be ambiguous. The Pi normalises Mac Option and Command positions before mapping them for the type of the target.

A boot keyboard report holds modifiers and six ordinary keys. A seventh triggers ErrorRollOver. The consumer report holds one usage. Mouse reports carry eight buttons, 16-bit X and Y, a vertical wheel and horizontal AC Pan. Paired hosts cache descriptors, so report IDs, sizes and offsets must stay fixed. The last three buttons occupy former padding. Hosts caching the five-button descriptor need pairing again to see them.

## Input directly on the Pi

The daemon grabs devices with at least one mapped key or button. With Caps Lock held, Tab selects the previous slot, or nothing once its computer was removed or replaced, and holding P for two seconds opens pairing for the first free slot. A tap sends Caps Lock for 0.2 seconds because macOS ignores shorter presses.

## USB and Bluetooth

The Pi 4B USB-C port carries power, HID and link-local Ethernet without a DHCP server, gateway, DNS server or NAT. NetworkManager manages the interface by name because the gadget lacks a permanent MAC address. Wi-Fi would share the Bluetooth radio, so it stays off.

The [CYW43455 datasheet](https://www.infineon.com/assets/row/public/documents/30/49/infineon-cyw43455-datasheet-en.pdf) (002-15051 Rev. *O §4.1) allows four active piconets and seven simultaneous ACL links. Budget one piconet per computer acting as central. The wired Mac leaves all four available.

[HID Profile §5.3](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/hid_v1-1-2_1761240898/HID_v1.1.2/out/en/index-en.html) defines the attributes in [sdp.py](../pi/sdp.py). Preserve even obsolete values 0x0200, 0x0208 and 0x020b for cached pairings. BlueZ runs without its input and audio plugins. Restore the keyboard/mouse class after registering the profile. Pairing asks for the passkey on the Pi side. The controller gives up after 30 seconds without one.

A dial that times out means that the computer is asleep or away. One that ends in EACCES, EBADE, ELOOP, ECONNREFUSED, ECONNABORTED or ECONNRESET was answered and refused. Seven refusals in a row, about half a minute, mean that the computer needs pairing again. The journal then gets one line with the slot and the error, and redialling slows down to once a minute. Any successful connection clears this. So does pairing. Before the seventh, any other result starts the count again.

After repeated failures the controller locks itself out (HCI error 0x17, ELOOP) and refuses even new pairings, with nothing visible on either side. Only losing power clears it. So the Pi switches the radio off for three seconds before it opens a pairing window, but only if it saw ELOOP since the last time or if the previous window ended without a computer. The other computers reconnect by themselves.

BlueZ can be slow or busy just when a pairing window closes. The daemon keeps trying for 20 seconds while the other computers stay connected, and only then restarts the radio. Nothing can pair meanwhile, because the agent refuses without a window.

BlueZ sends the kernel one command at a time. While it hangs up on a computer that pairs again, its own switch to pairable waits in that queue and ours gets Busy, so opening a window retries for 10 seconds. A passkey request that is still open when the window ends gets an error. Unanswered, a pairing begun on the Pi would hold up everything else until it times out.

Bluetooth needs the initial network namespace. The [service](../pi/km-switch.service) needs Unix sockets for control and D-Bus, raw HCI and network administration for controller policy, and privileged L2CAP ports for HID. Beyond systemd’s basic devices, allow only input devices and two HID gadget nodes. Only the state and runtime directories need writes.

## Settings window

[Pi.swift](../mac/Pi.swift) runs `kmctl` over SSH in the background and [Settings.swift](../mac/Settings.swift) shows the answers. Commands go through standard input, one after the other, and each brings back a new status. Changing a number drops both computers for a few seconds, so that nothing meant for one reaches the other. After pairing, removing or renumbering, the app switches to no computer until it has a status from afterwards. Control + Option + Tab follows a computer to its new number and forgets a removed one. The type, Mac or PC, is stored with each computer and sets its Alt/Command order.

`tests/settings.sh DIRECTORY` draws every state of the window with made-up computers into PNG files, without a Pi and without opening a window.

## Changing the software

[pi/km.toml](../pi/km.toml) sets the direct-input shortcuts and the Alt/Command order of computers without a stored type. After editing `pi/`, run `./deploy.sh`. The update skips package installation and Bluetooth restart. After Bluetooth or USB changes, disconnect the Pi for a few seconds to reload the setup.

The Mac installer uses `SIGN_IDENTITY` if set, then looks for a Developer ID Application or Apple Development certificate. With neither, it signs ad hoc and macOS asks for Accessibility again after each rebuild. A login agent restarts the app after a watchdog exit. Launching from Spotlight can start an independent copy outside that supervision. Quit it before updating or removing the app.

## Related projects

[DeskHop](https://github.com/hrvach/deskhop) connects two computers by cable. [Deskflow](https://github.com/deskflow/deskflow) and [Synergy](https://support.symless.com/hc/en-us/articles/33747192706833-Installing-Synergy-on-Windows) use software on each computer.
