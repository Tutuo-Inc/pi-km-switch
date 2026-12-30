#!/bin/bash
set -euo pipefail
out=$PWD/${2-}
[[ ${2-} = /* ]] && out=$2
cd "$(dirname "$0")"
label=local.kmswitch.studio
domain="gui/$(id -u)"
agent="$HOME/Library/LaunchAgents/$label.plist"
app="$HOME/Applications/KM Switch.app"
if [[ -e "$app" && $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) != "$label" ]]; then
    echo 'Refusing to replace a different app.' >&2
    exit 1
fi
# bootout returns before the old copy is gone, and until then bootstrap fails with error 5.
unload() {
    for _ in {1..75}; do
        launchctl print "$domain/$label" >/dev/null 2>&1 || return 0
        launchctl bootout "$domain/$label" 2>/dev/null || true
        sleep .2
    done
    echo 'KM Switch does not quit. Restart this Mac and run this again.' >&2
    return 1
}
load() {
    for _ in {1..10}; do
        if error=$(launchctl bootstrap "$domain" "$agent" 2>&1); then return 0; fi
        sleep .5
    done
    echo "$error" >&2
    echo 'KM Switch is installed but not running. Run this again.' >&2
    return 1
}
case ${1-} in
    --uninstall)
        unload
        rm -f "$agent"
        rm -rf "$app"
        exit 0 ;;
    ''|--build) ;;
    *) echo 'Usage: mac/install.sh [--uninstall | --build DIRECTORY]' >&2; exit 2 ;;
esac

identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
    awk '/"Developer ID Application: / && !id {id=$2}
         /"Apple Development: / && !dev {dev=$2}
         END {print id ? id : (dev ? dev : "-")}')}
timestamp=--timestamp
if [[ $identity == - ]]; then
    echo 'Ad-hoc signature. Grant Accessibility again after each rebuild and Input Monitoring if asked.'
    timestamp=--timestamp=none
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/KM Switch.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp ../km "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
swiftc -j 2 -O ./*.swift -o "$bundle/Contents/MacOS/KMSwitch"
codesign --force --options runtime "$timestamp" --sign "$identity" "$bundle"
codesign --verify --strict "$bundle"

if [[ ${1-} == --build ]]; then
    [[ -n ${2-} && -d $out && ! -e "$out/KM Switch.app" ]]
    mv "$bundle" "$out/"
    exit 0
fi

plist="$tmp/$label.plist"
plutil -create xml1 "$plist"
plutil -insert Label -string "$label" "$plist"
plutil -insert ProgramArguments -array "$plist"
plutil -insert ProgramArguments.0 -string "$app/Contents/MacOS/KMSwitch" "$plist"
plutil -insert RunAtLoad -bool YES "$plist"
plutil -insert KeepAlive -dictionary "$plist"
plutil -insert KeepAlive.SuccessfulExit -bool NO "$plist"
plutil -insert LimitLoadToSessionType -string Aqua "$plist"
# Without this macOS runs it behind every other program. On a busy Mac the pointer then stutters.
plutil -insert ProcessType -string Interactive "$plist"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
unload
rm -rf "$app"
mv "$bundle" "$app"
mv "$plist" "$agent"
load
