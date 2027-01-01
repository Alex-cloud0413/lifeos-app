#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
case "$1" in
  mac) name=Dayline-Mac; dest="platform=macOS,arch=arm64"; dir=mac ;;
  sim) name=Dayline-iOS; dest="generic/platform=iOS Simulator"; dir=ios ;;
  phone) name=Dayline-iOS; dest="generic/platform=iOS"; dir=phone ;;
  *) echo "Usage: $0 {mac|sim|phone} [Preview|Debug|Release]"; exit 1 ;;
esac
cfg=${2:-Preview}
opts=()
if [[ "$cfg" == "Preview" ]]; then opts=(CODE_SIGNING_ALLOWED=NO); fi
xcodebuild -quiet -jobs 4 -scheme "$name" -project Dayline.xcodeproj -configuration "$cfg" -destination "$dest" -derivedDataPath "build/$dir" ONLY_ACTIVE_ARCH=YES ARCHS=arm64 "${opts[@]}" build
