#!/bin/bash
# Build LiteInstaller unsigned IPA. Requires macOS + Xcode + Rust
# (aarch64-apple-ios target). Reuses iPadn's NativeInstall Rust crate
# unchanged via scripts/build_native_install.sh.
set -euo pipefail
# Surface failures as GitHub annotations so they are visible via the public API.
__log="$(mktemp)"
exec > >(tee "$__log") 2>&1
trap 'rc=$?; sleep 1; if [ $rc -ne 0 ]; then msg=$(tail -40 "$__log" | sed "s/%/%25/g" | awk "{printf \"%s%%0A\", \$0}"); echo "::error title=LiteInstaller build failed::$msg"; fi' EXIT
root="$(cd "$(dirname "$0")/.." && pwd)"
lite="$root/LiteInstaller"
build="$lite/build"
rm -rf "$build"
mkdir -p "$build/Payload/LiteInstaller.app"

bash "$root/iPadn-iOS/scripts/build_native_install.sh"
native_flags=""
for flag in $(cat "$root/iPadn-iOS/build/native/link-flags.txt"); do
  case "$flag" in
    -Wl,*) for part in $(echo "${flag#-Wl,}" | tr ',' ' '); do native_flags="$native_flags -Xlinker $part"; done ;;
    *) native_flags="$native_flags $flag" ;;
  esac
done

unset SDKROOT
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
case "$sdk" in
  *iPhoneOS*) ;;
  *) sdk="$(ls -d "$(xcode-select -p)"/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk 2>/dev/null | sort -V | tail -1)" ;;
esac
echo "Using SDK: $sdk"
# shellcheck disable=SC2086
"$(xcrun --sdk iphoneos --find swiftc)" -O -whole-module-optimization \
  -sdk "$sdk" -target arm64-apple-ios17.4 -Xlinker -syslibroot -Xlinker "$sdk" \
  -o "$build/Payload/LiteInstaller.app/LiteInstaller" \
  "$lite/Sources/App.swift" \
  "$lite/Sources/Support.swift" \
  "$lite/Sources/NativeInstaller.swift" \
  "$lite/Sources/OnDevicePairing.swift" \
  -framework SwiftUI -framework UIKit -framework Network \
  -framework AVFoundation -framework UserNotifications -framework Compression \
  $native_flags

cp "$lite/Info.plist" "$build/Payload/LiteInstaller.app/Info.plist"
cp "$root/iPadn-iOS/build/native/idevice-MIT.txt" "$build/Payload/LiteInstaller.app/"
cp "$root/LICENSE" "$build/Payload/LiteInstaller.app/GPL-2.0.txt"
ditto -c -k --keepParent "$build/Payload" "$build/LiteInstaller-unsigned.ipa"
echo "Created $build/LiteInstaller-unsigned.ipa (sign with your own tool before installing)."
