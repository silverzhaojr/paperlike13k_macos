# Paperlike 13K Control

English | [简体中文](docs/README.zh-CN.md)

Menu bar app for the Dasung Paperlike 13K e-ink monitors (tested on the 13KF: monochrome, front light), based on
[plateaukao/paperlike13k_macos](https://github.com/plateaukao/paperlike13k_macos).
It talks to the display controller over the CH340 USB serial port.

<p align="center">
  <img src="docs/screenshot01.png" alt="Paperlike Control menu" width="280">
  <img src="docs/screenshot02.png" alt="Paperlike Control settings" width="280">
</p>

## Download

Get the zip for your Mac from the
[Releases](https://github.com/silverzhaojr/paperlike13k_macos/releases) page and
unzip it. It needs macOS 13 or later.

- `Paperlike13KControl-<version>-arm64.zip`: Apple Silicon (M1 and later)
- `Paperlike13KControl-<version>-x86_64.zip`: Intel

To see which one you have, run `uname -m` in Terminal.

The app is not signed, so macOS blocks it the first time. Right-click it and choose
Open, or remove the quarantine flag:

```bash
xattr -dr com.apple.quarantine Paperlike13KControl.app
```

## Build

Needs the Swift command line tools, on macOS 13 or later. Check with
`swiftc --version`. If the command is not found, run `xcode-select --install` and
follow the dialog, or install Xcode from the App Store.

```bash
bash build.sh
open Paperlike13KControl.app
```

This builds for the architecture of your Mac. To build for the other one, set
`ARCH`, for example `ARCH=x86_64 bash build.sh`.

The bundle is `Paperlike13KControl.app` in this directory. It is a menu bar app,
so it has no Dock icon.

## What it controls

| Control | Sent as |
|---------|---------|
| Mode: Web, Text, Image, Active | `0x02`, values 1–4 |
| Contrast | `0x01`, 1–9. The device keeps a separate value per mode. |
| Front light: Off, Cold, Warm, Mix | `0x07`, values 0–3 |
| Brightness | `0x09`, 0–100. With the light off the device reports 0, so the slider keeps the last value set here. |
| Color temperature | `0x08`, 0 (warm) to 100 (cold). Setting it switches the light to Mix. With the light off the device reports 70, so the slider keeps the last value set here. |
| Refresh | `0x03`, option 1. |

Under the title the menu shows the panel and whether it has a front light. On a
display without a front light, the front light, brightness and color temperature
controls are hidden.

The app finds the display by the USB id of its CH340 adapter (`1A86:7523`), and
uses the first port whose controller answers. If no CH340 is found by USB id, it
falls back to ports named `cu.usbserial*` or `cu.wchusbserial*`.

Every time the menu is opened, the app syncs with the display's latest state,
because its own buttons can change the mode and the front light. It has no
polling in the background.

The dot is green when the controller answered, and red when it did not, with the
reason: the display was not found, the controller did not answer, the port
could not be opened, or the USB connection was lost.

If the menu stays open and the cable is unplugged, the dot stays green. The next
time you change a setting, the menu says the connection was lost and greys out
the settings.

## Other behavior

- Global shortcuts for Refresh and the four modes, through Carbon. They need no
  Accessibility permission. A shortcut must include ⌘, ⌥, or ⌃.
- Launch at login uses the system login item (`SMAppService`).
- The interface is in English and Simplified Chinese. It follows the system
  language by default. To choose another one, open Settings → General → Language.
  The change applies at once.
- At launch the app sets `enableDither` to false on the framebuffers, so macOS
  does not dither the image for the e-ink panel. macOS resets this on reboot (see
  [Stillcolor](https://github.com/aiaf/Stillcolor/)), so the app sets it again each launch. Nothing else is changed.

## Troubleshooting

- **Display not found. Check the USB connection.**: use a USB cable that carries data.
  Check `ls /dev/cu.usbserial-*`.
- **Failed to open port: Resource busy**: another program holds the serial port
  (the command-line tool, or another Paperlike app). Quit it, then open the menu
  again. The app opens the port exclusively, so it also keeps other programs out
  while it runs.
- **Display not responding. Unplug and reconnect the USB cable.**: the CH340 is there, but the display's
  controller did not answer. Check the cable, and unplug and plug it again.
- **The display's buttons changed something the menu does not show**: open the
  menu again. It syncs each time it opens.

## Command-line tool

`tools/paperlike13K.py` controls the same display from the command line, with the
same commands and ranges. It runs on macOS and Linux (on Linux the port is
`/dev/ttyUSB0` or similar). The protocol is based on
[codefastdieyoung/paperlike-rs](https://github.com/codefastdieyoung/paperlike-rs).

The app and the script do not call each other. Both open the serial port
exclusively, so only one of them can use it at a time; the other one fails with
"Resource busy". If the port argument is left out, the script uses the first CH340
it finds.

```bash
pip install pyserial
python3 tools/paperlike13K.py -i     # read the settings
python3 tools/paperlike13K.py -m 3   # mode
python3 tools/paperlike13K.py -c 4   # contrast, 1–9
python3 tools/paperlike13K.py -l 1   # front light
python3 tools/paperlike13K.py -t 50  # color temperature, 0–100
python3 tools/paperlike13K.py -f 30  # brightness, 0–100
python3 tools/paperlike13K.py -r     # refresh
```

## Serial protocol

CH340, 115200 8N1, no flow control, DTR and RTS low. Packets are 24 uppercase
hex characters; the MCU is case-sensitive, so lowercase must not be used.

```
5FF5 CC OO 000000000000 A0FA
```

`CC` is the command byte. `OO` is the option byte: the value when setting a
parameter (`5FF5 02 03 …` sets mode 3), or the parameter id when querying
(`5FF5 0A 07 …` asks for the front light). The six payload bytes are zero in a
request, and the tail is always `A0FA`.

A reply uses the same frame: `5FF5 F0 0A PP VV …` has command `F0`, option `0A`,
then the first payload byte is the parameter id and the second is its value. A
set is acknowledged with `5FF5 F0 <cmd> 00 …`. When a setting changes, the
device also pushes `5FF5 <param> <value> …` (contrast, mode, color temperature,
brightness).

| CMD | OPT | Meaning |
|-----|-----|---------|
| 0x01 | 1–9 | Contrast |
| 0x02 | 1–4 | Mode. Read back as Web=6, Text=2, Image=3, Active=7. |
| 0x03 | 1 | Refresh |
| 0x07 | 0–3 | Front light: 0 off, 1 cold, 2 warm, 3 mix |
| 0x08 | 0–100 | Color temperature. Setting it switches the light to mix. Reported as 70 while the light is off. |
| 0x09 | 0–100 | Brightness. Reported as 0 while the light is off. |
| 0x0A | param | Query. The reply is `F0 0A <param> <value>`. |
| 0x10 | | MCU version. Used to check that the controller answers. |
| 0x13 | | Display model. The app shows it under the title, and `-i` prints the raw reply. 1 for the 13K color and 2 for 13K monochrome. |

The replies to `0x10` and `0x13` carry four more payload bytes after the parameter
and the value:

| Display | `0x10` payload | `0x13` payload |
|---------|----------------|----------------|
| 13KF | `10 31 11 10 00 00` | `13 02 00 00 00 00` |
| 13K color ([PaperLike-Native](https://github.com/jyushinn/PaperLike-Native)) | `10 30 11 10 00 01` | `13 01 00 00 00 00` |
