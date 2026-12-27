#!/bin/bash
# Draw every state of the settings window into PNG files, off screen and without a Pi.
set -euo pipefail
[[ $# == 1 ]] || { echo 'Usage: tests/settings.sh DIRECTORY' >&2; exit 2; }
mkdir -p "$1"
out=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Check.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp tests/fake-km "$app/Resources/km"
swiftc -j 2 mac/{Text,Pi,Settings,Link,Routing}.swift tests/SettingsCheck.swift -o "$app/MacOS/SettingsCheck"
"$app/MacOS/SettingsCheck" "$out"
