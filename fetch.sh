#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build/debs
while read -r digest path; do
    dest=build/debs/${path##*/}
    if ! echo "$digest  $dest" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl -fLsS --retry 3 "https://snapshot.debian.org/archive/debian/20250901T000000Z/$path" -o "$dest.part"
        echo "$digest  $dest.part" | shasum -a 256 -c -
        mv "$dest.part" "$dest"
    fi
done < packages.lock
