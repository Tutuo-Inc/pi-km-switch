#!/bin/sh
set -eu
cd /opt/km
if [ "${1-}" = --update ]; then
    tar xmf -  # the board's clock may be behind
else
    nmcli general reload
    dpkg -i ./*.deb
    # The stock image blocks radios until a Wi-Fi country is set.
    rm -f /etc/modprobe.d/rfkill_default.conf
    for soft in /sys/class/rfkill/*/soft; do
        [ -e "$soft" ] && [ "$(cat "${soft%/*}/type")" = bluetooth ] && echo 0 > "$soft"
    done
fi
install -m 644 km-*.service /etc/systemd/system/
install -D -m 644 bluetooth.conf /etc/systemd/system/bluetooth.service.d/km.conf
install -m 644 main.conf /etc/bluetooth/
install -m 755 kmctl /usr/local/bin/
systemctl daemon-reload
systemctl enable --now km-gadget.service
if [ "${1-}" != --update ]; then systemctl restart bluetooth; fi
systemctl enable km-switch.service
systemctl restart km-switch.service
sync  # the next step may be to unplug the board
