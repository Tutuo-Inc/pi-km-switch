#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# != 2 || ! $1 =~ ^[2-5]$ || -z ${2// /} || $2 =~ [[:cntrl:]] || ${#2} -gt 32 ]]; then
    echo 'Usage: ./pair.sh SLOT NAME (2–5, up to 32 characters)' >&2
    exit 2
fi
printf 'pair %s %s\n' "$1" "$2" | ./km kmctl - >/dev/null || {
    echo 'Cannot start pairing. Check the connection and choose a free slot.' >&2
    exit 1
}
echo 'Select kmswitch within two minutes.
macOS: System Settings → Bluetooth → Connect
Windows 11: Settings → Bluetooth & devices → Add device → Bluetooth
iPadOS: Settings → Bluetooth → Other Devices'
end=$((SECONDS+120))
while ((SECONDS < end)); do
    state=$(./km kmctl status | python3 -c '
import json, sys
s, n = json.load(sys.stdin), int(sys.argv[1])
print("connected" if n in s["connected"] else
      "prompt" if s["pairing"] == n and s["passkey_requested"] else "wait")
' "$1")
    if [[ $state == connected ]]; then echo "Connected on slot $1."; exit 0; fi
    if [[ $state == prompt ]]; then
        IFS= read -r -t "$((end-SECONDS))" -p 'Six digits shown on that device (you have 30 seconds): ' digits || break
        if [[ $digits =~ ^[0-9]{6}$ ]] && printf 'passkey %s\n' "$digits" | ./km kmctl - >/dev/null; then
            echo 'Sent. Confirm on that device if it asks.'
            end=$((end > SECONDS+20 ? end : SECONDS+20))
        else
            echo 'Not accepted. If the digits are gone, choose kmswitch on that device again.'
        fi
    fi
    sleep 1
done
echo 'Pairing timed out. Check ./km kmctl status.' >&2
exit 1
