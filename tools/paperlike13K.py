#!/usr/bin/env python3
"""
Paperlike 13K e-ink monitor control utility (macOS / Linux)

Command-line tool for the same display as the menu bar app. The app does not
call this script; only one of them should use the serial port at a time.
The commands and ranges match the app.

The protocol is based on https://github.com/codefastdieyoung/paperlike-rs, with
the ranges tested on the 13KF.

Protocol:
  - CH340 USB-serial at 115200 8N1, no flow control, DTR=low, RTS=low
  - Packet: 24 ASCII hex chars, UPPERCASE (MCU is case-sensitive)
    5FF5 CC OO PPPPPPPPPPPP A0FA
         |  |  |            └ trailer (fixed)
         |  |  └ payload (6 bytes, usually zeros)
         |  └ option byte
         └ command byte

Requirements: pip install pyserial

Usage:
  python3 tools/paperlike13K.py                                # find the device
  python3 tools/paperlike13K.py -i                             # device info
  python3 tools/paperlike13K.py -r                             # refresh screen
  python3 tools/paperlike13K.py -m 2                           # mode (1=Web 2=Text 3=Image 4=Active)
  python3 tools/paperlike13K.py -c 4                           # contrast (1-9)
  python3 tools/paperlike13K.py -t 50                          # color temperature (0-100, 0=warm 100=cold)
  python3 tools/paperlike13K.py -f 30                          # brightness (0-100)
  python3 tools/paperlike13K.py -l 1                           # front light (0=off 1=cold 2=warm 3=mix)
  python3 tools/paperlike13K.py /dev/cu.usbserial-XXXX -i      # or give the port explicitly
"""

import sys
import time
import glob
import argparse

import serial
import serial.tools.list_ports

# ─── Protocol constants ──────────────────────────────────────────────────────

COM_PREFIX = 0x5FF5
COM_TAIL   = 0xA0FA

COM_CMD_CONTRAST       = 0x01
COM_CMD_MODE           = 0x02
COM_CMD_REFRESH        = 0x03
COM_CMD_FRONTLIGHT     = 0x07
COM_CMD_FL_TEMPERATURE = 0x08
COM_CMD_FL_LEVEL       = 0x09
COM_CMD_GET_PARAMETERS = 0x0A
COM_GET_VERSION        = 0x10
COM_GET_MODEL          = 0x13

PROTOCOL_VERSION = 0x31  # 13K series identifier

MODE_NAMES = {1: "Web", 2: "Text", 3: "Image", 4: "Active"}

# The mode number the device reports differs from the one that is set (1-4).
# Observed on a 13KF: Web = 6, Text = 2, Image = 3, Active = 7.
# Only ever SEND 1-4: other values garble the screen.
def mode_from_device(raw):
    if raw == 6:
        return 1
    if raw == 7:
        return 4
    if 1 <= raw <= 4:
        return raw
    return None

# 1 = cold (white), 2 = warm (yellow), 3 = mix
LIGHT_NAMES = {0: "Off", 1: "Cold", 2: "Warm", 3: "Mix"}

# Model family from query 0x13: 0x01 color, 0x02 monochrome.
PANEL_NAMES = {0x01: "13K color", 0x02: "13K monochrome"}


# ─── Serial communication ────────────────────────────────────────────────────

def make_packet(cmd, opt=0):
    """Build a 24-char UPPERCASE ASCII hex packet."""
    return f"{COM_PREFIX:04X}{cmd:02X}{opt & 0xFF:02X}{0:012X}{COM_TAIL:04X}".encode("ascii")


def open_port(port_path):
    """Open serial port with Paperlike settings.

    The port is opened exclusively, so it fails with "Resource busy" while the
    app (which also opens it exclusively) or another program holds it.
    """
    ser = serial.Serial(
        port=port_path,
        baudrate=115200,
        bytesize=serial.EIGHTBITS,
        parity=serial.PARITY_NONE,
        stopbits=serial.STOPBITS_ONE,
        timeout=2,
        rtscts=False,
        dsrdtr=False,
        exclusive=True,
    )
    ser.dtr = False
    ser.rts = False
    return ser


def send_command(ser, cmd, opt=0):
    """Send a command packet. No response expected."""
    ser.write(make_packet(cmd, opt))
    ser.flush()
    # The MCU needs time to process each command; other clients wait 100-250 ms.
    time.sleep(0.2)


def query_packet(ser, param):
    """Send a query and return the reply from its 5FF5 header on (uppercase text), or None."""
    ser.reset_input_buffer()
    ser.write(make_packet(COM_CMD_GET_PARAMETERS, param))
    ser.flush()

    resp = ser.read(24)
    if len(resp) < 12:
        return None

    text = resp.decode("ascii", errors="replace").upper()

    # find packet start
    idx = text.find("5FF5")
    if idx == -1 or idx + 12 > len(text):
        return None
    return text[idx:]


def query_payload(ser, param):
    """Return the six payload bytes of a query reply as 'PP VV XX XX XX XX', or None.

    The first byte is the parameter id and the second its value; what the rest
    mean is not known.
    """
    pkt = query_packet(ser, param)
    if pkt is None or len(pkt) < 20:
        return None
    payload = pkt[8:20]
    return " ".join(payload[i:i + 2] for i in range(0, 12, 2))


def query_parameter(ser, param):
    """Send a query and parse the response. Returns (param_id, value) or None."""
    pkt = query_packet(ser, param)
    if pkt is None:
        return None
    try:
        param_id = int(pkt[8:10], 16)
        value = int(pkt[10:12], 16)
        return (param_id, value)
    except ValueError:
        return None


def query_value(ser, param):
    """Return the value byte of a query, or None."""
    result = query_parameter(ser, param)
    if result is None:
        return None
    return result[1]


# ─── Device detection ─────────────────────────────────────────────────────────

def find_serial_ports():
    """Find candidate serial ports (CH340 or cu.usbserial-*)."""
    ports = []

    # pyserial port listing (works on both macOS and Linux)
    for p in serial.tools.list_ports.comports():
        if p.vid == 0x1A86 and p.pid == 0x7523:
            ports.append(p.device)

    # fallback: glob macOS and Linux patterns
    if not ports:
        ports.extend(glob.glob("/dev/cu.usbserial-*"))
        ports.extend(glob.glob("/dev/ttyUSB*"))

    return sorted(set(ports))


def detect_device():
    """Scan serial ports for a compatible Paperlike device."""
    candidates = find_serial_ports()
    if not candidates:
        return None

    for port_path in candidates:
        print(f"  checking {port_path} ...")
        try:
            ser = open_port(port_path)
            result = query_parameter(ser, COM_GET_VERSION)
            ser.close()
            if result and result[1] == PROTOCOL_VERSION:
                return port_path
            elif result and result[1] != 0:
                print(f"  unknown device (version: 0x{result[1]:02x})")
        except (serial.SerialException, OSError) as e:
            print(f"  cannot open: {e}")

    return None


# ─── Actions ──────────────────────────────────────────────────────────────────

def front_light_state(mcu_version):
    """True if the MCU version says the display has a front light, False if it says it has none,
    None if the version is unknown.

    0x30/0x31 have a front light, 0x10/0x11 do not (the no-light models are not verified on
    hardware).
    """
    if mcu_version in (0x30, 0x31):
        return True
    if mcu_version in (0x10, 0x11):
        return False
    return None


def action_info(ser, version, has_light):
    """Query and display the settings the app shows.

    With the front light off the device reports brightness 0 and color
    temperature 70, which are not the user's settings, so those two are skipped.
    Displays without a front light are not asked about the front light at all.
    """
    if version is None:
        print("  protocol version  :  (no response)")
    else:
        light_text = {True: "front light", False: "no front light", None: "front light unknown"}[has_light]
        print(f"  protocol version  :  0x{version:02x} ({light_text})")

    model = query_value(ser, COM_GET_MODEL)
    if model is None:
        print("  panel             :  (no response)")
    else:
        print(f"  panel             :  {PANEL_NAMES.get(model, 'unknown')} (model 0x{model:02x})")

    # The raw replies of the two version queries. Bytes after the first two
    # (parameter id, value) may carry more version information; their meaning is not known.
    for label, param in (("version reply", COM_GET_VERSION), ("model reply", COM_GET_MODEL)):
        payload = query_payload(ser, param)
        print(f"  {label:<17} :  {payload or '(no response)'}")

    contrast = query_value(ser, COM_CMD_CONTRAST)
    if contrast is None:
        print("  contrast          :  (no response)")
    else:
        print(f"  contrast          :  {contrast} (1-9)")

    raw_mode = query_value(ser, COM_CMD_MODE)
    if raw_mode is None:
        print("  mode              :  (no response)")
    else:
        mode = mode_from_device(raw_mode)
        if mode is None:
            print(f"  mode              :  raw {raw_mode}")
        else:
            name = MODE_NAMES.get(mode, "?")
            extra = "" if mode == raw_mode else f"  [raw {raw_mode}]"
            print(f"  mode              :  {mode} ({name}){extra}")

    if has_light is False:
        print("  front light       :  not available (this display has no front light)")
        return

    light = query_value(ser, COM_CMD_FRONTLIGHT)
    if light is None:
        print("  front light       :  (no response)")
        return
    print(f"  front light       :  {light} ({LIGHT_NAMES.get(light, '?')})")
    if light == 0:
        return

    brightness = query_value(ser, COM_CMD_FL_LEVEL)
    if brightness is None:
        print("  brightness        :  (no response)")
    else:
        print(f"  brightness        :  {brightness} (0-100)")

    temperature = query_value(ser, COM_CMD_FL_TEMPERATURE)
    if temperature is None:
        print("  color temperature :  (no response)")
    else:
        print(f"  color temperature :  {temperature} (0-100)")


# ─── Main ─────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description="Paperlike 13K control (macOS / Linux)",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""\
examples:
  %(prog)s                                     find the device
  %(prog)s -i                                  device info
  %(prog)s -r                                  refresh screen
  %(prog)s -m 2                                mode: 1=Web 2=Text 3=Image 4=Active
  %(prog)s -c 4                                contrast (1-9)
  %(prog)s -t 50                               color temperature (0=warm, 100=cold)
  %(prog)s -f 30                               brightness (0-100)
  %(prog)s -l 1                                front light (0=off 1=cold 2=warm 3=mix)
  %(prog)s /dev/cu.usbserial-XXXX -i           give the port explicitly
""",
    )
    parser.add_argument("port", nargs="?", help="serial port path (auto-detect if omitted)")
    parser.add_argument("-i", action="store_true", help="show device info")
    parser.add_argument("-r", action="store_true", help="refresh screen")
    parser.add_argument("-m", type=int, metavar="1-4", help="display mode (1=Web 2=Text 3=Image 4=Active)")
    parser.add_argument("-c", type=int, metavar="1-9", help="contrast (1-9)")
    parser.add_argument("-t", type=int, metavar="0-100", help="color temperature (0=warm, 100=cold)")
    parser.add_argument("-f", type=int, metavar="0-100", help="brightness (0-100)")
    parser.add_argument("-l", type=int, metavar="0-3", help="front light (0=off 1=cold 2=warm 3=mix)")
    args = parser.parse_args()

    has_action = args.i or args.r or args.m is not None or args.c is not None \
        or args.t is not None or args.f is not None or args.l is not None

    # no port and no action → auto-detect only
    if not args.port and not has_action:
        print("Detecting Paperlike devices ...")
        port = detect_device()
        if port:
            print(f"\n✓ Found Paperlike at: {port}")
            print(f"\nUsage:  python3 {sys.argv[0]} {port} -i")
        else:
            print("\n✗ No Paperlike device found")
            if sys.platform == "darwin":
                print("  Check: ls /dev/cu.usbserial-*")
            else:
                print("  Check: ls /dev/ttyUSB*")
        return

    # resolve port
    port = args.port
    if not port:
        ports = find_serial_ports()
        if not ports:
            print("Error: no serial port found. Specify port path as first argument.")
            sys.exit(1)
        port = ports[0]
        print(f"Auto-detected port: {port}")

    # validate arguments
    if args.m is not None and not 1 <= args.m <= 4:
        print("Error: mode must be 1-4 (1=Web 2=Text 3=Image 4=Active)")
        sys.exit(1)
    if args.c is not None and not 1 <= args.c <= 9:
        print("Error: contrast must be 1-9")
        sys.exit(1)
    if args.t is not None and not 0 <= args.t <= 100:
        print("Error: color temperature must be 0-100")
        sys.exit(1)
    if args.f is not None and not 0 <= args.f <= 100:
        print("Error: brightness must be 0-100")
        sys.exit(1)
    if args.l is not None and not 0 <= args.l <= 3:
        print("Error: front light must be 0-3 (0=off 1=cold 2=warm 3=mix)")
        sys.exit(1)

    # open port and execute
    try:
        ser = open_port(port)
    except (serial.SerialException, OSError) as e:
        print(f"Error: cannot open {port}: {e}")
        sys.exit(1)

    # The MCU version tells whether the display has a front light. Commands for the front light are
    # refused on displays without one, before anything is sent.
    front_light_wanted = args.l is not None or args.t is not None or args.f is not None
    version = query_value(ser, COM_GET_VERSION) if (args.i or front_light_wanted) else None
    has_light = front_light_state(version)
    # Only refuse when the display is known to have no front light: an unknown version (None) is
    # allowed, so `not has_light` would be wrong here.
    if front_light_wanted and has_light is False:
        print(f"Error: this display has no front light (MCU version 0x{version:02x}). "
              "-l, -t and -f are not available.")
        ser.close()
        sys.exit(1)

    if args.i:
        print(f"Paperlike device info ({port}):")
        action_info(ser, version, has_light)

    if args.m is not None:
        name = MODE_NAMES.get(args.m, "?")
        print(f"  Setting mode → {args.m} ({name})")
        send_command(ser, COM_CMD_MODE, args.m)

    if args.c is not None:
        print(f"  Setting contrast → {args.c}")
        send_command(ser, COM_CMD_CONTRAST, args.c)

    if args.l is not None:
        name = LIGHT_NAMES.get(args.l, "?")
        print(f"  Setting front light → {args.l} ({name})")
        send_command(ser, COM_CMD_FRONTLIGHT, args.l)

    if args.t is not None:
        print(f"  Setting color temperature → {args.t}")
        send_command(ser, COM_CMD_FL_TEMPERATURE, args.t)

    if args.f is not None:
        print(f"  Setting brightness → {args.f}")
        send_command(ser, COM_CMD_FL_LEVEL, args.f)

    if args.r:
        print("  Refreshing screen ...")
        send_command(ser, COM_CMD_REFRESH, 1)

    ser.close()


if __name__ == "__main__":
    main()
