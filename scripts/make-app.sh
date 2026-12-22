#!/bin/bash
# Builds a SwiftPM executable and wraps it in build/<app name>.app with the Info.plist that macOS needs
# before it lets a program ask for the camera or screen recording.
set -euo pipefail

usage() {
    cat >&2 <<'TEXT'
usage: scripts/make-app.sh <product> --name <app name> --id <bundle id>
           [--camera <why>] [--screen <why>] [--scratch-path <dir>]

  --camera, --screen   the text macOS shows when asking for that permission
  SIGN_IDENTITY        environment variable: a signing identity to use instead of ad-hoc signing.
                       With ad-hoc signing macOS asks for permission again after every changed build.
TEXT
    exit 2
}

[[ $# -ge 1 && $1 != -* ]] || usage
product=$1; shift
name= id= camera= screen= scratch=()
while [[ $# -gt 0 ]]; do
    [[ $# -ge 2 ]] || usage
    case $1 in
        --name) name=$2 ;;
        --id) id=$2 ;;
        --camera) camera=$2 ;;
        --screen) screen=$2 ;;
        --scratch-path) scratch=(--scratch-path "$2") ;;
        *) usage ;;
    esac
    shift 2
done
[[ -n $name && -n $id && $name != */* && $name != .* ]] || usage

root=$(cd "$(dirname "$0")/.." && pwd)
build=(swift build --package-path "$root" -c release ${scratch[@]+"${scratch[@]}"} --product "$product")
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)

app="$root/build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/$product" "$app/Contents/MacOS/$product"
# Resource bundles, for targets that have any. They go where Bundle.main looks for resources.
for b in "$bin"/*.bundle; do
    if [[ -e $b ]]; then cp -R "$b" "$app/Contents/Resources/"; fi
done

plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
set_string() { plutil -insert "$1" -string "$2" "$plist"; }
set_string CFBundleExecutable "$product"
set_string CFBundleIdentifier "$id"
set_string CFBundleName "$name"
set_string CFBundleDisplayName "$name"
set_string CFBundlePackageType APPL
set_string CFBundleInfoDictionaryVersion 6.0
set_string CFBundleShortVersionString 1.0
set_string CFBundleVersion 1
set_string CFBundleDevelopmentRegion zh_CN
set_string LSMinimumSystemVersion 14.0
set_string NSPrincipalClass NSApplication
plutil -insert NSHighResolutionCapable -bool true "$plist"
if [[ -n $camera ]]; then set_string NSCameraUsageDescription "$camera"; fi
if [[ -n $screen ]]; then set_string NSScreenCaptureUsageDescription "$screen"; fi

codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "$app"
