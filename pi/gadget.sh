#!/bin/sh
set -eu
modprobe dwc2
modprobe libcomposite
cd /sys/kernel/config/usb_gadget
mkdir -p km
cd km
if [ -n "$(cat UDC)" ]; then exit 0; fi
echo 0x1d6b > idVendor
echo 0x0104 > idProduct
mkdir -p strings/0x409 configs/c.1/strings/0x409
echo kmswitch > strings/0x409/manufacturer
echo km-switch > strings/0x409/product
cat /sys/firmware/devicetree/base/serial-number | tr -d '\000' > strings/0x409/serialnumber
echo 'Keyboard Mouse ECM' > configs/c.1/strings/0x409/configuration
echo 500 > configs/c.1/MaxPower
hid() {
    dir=functions/hid.$1
    mkdir -p "$dir"
    echo "$2" > "$dir/subclass"
    echo "$2" > "$dir/protocol"
    echo 8 > "$dir/report_length"
    python3 /opt/km/hid.py "$1" > "$dir/report_desc"
    [ -L "configs/c.1/hid.$1" ] || ln -s "$dir" configs/c.1/
}
hid kbd 1
hid mouse 0
mkdir -p functions/ecm.usb0
echo 02:4b:4d:00:00:01 > functions/ecm.usb0/dev_addr
echo 02:4b:4d:00:00:02 > functions/ecm.usb0/host_addr
[ -L configs/c.1/ecm.usb0 ] || ln -s functions/ecm.usb0 configs/c.1/
set -- /sys/class/udc/*
test -e "$1"
basename "$1" > UDC
