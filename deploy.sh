#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/pi"
COPYFILE_DISABLE=1 tar --format ustar --no-xattrs --uid 0 --gid 0 --uname root --gname root -cf - ./*.py km.toml kmctl ./*.sh ./*.service ./*.conf |
    ../km 'sudo -n /opt/km/install.sh --update && systemctl is-active km-switch'
