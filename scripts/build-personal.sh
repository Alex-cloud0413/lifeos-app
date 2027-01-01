#!/bin/zsh
# Build both isolated clients without a team, provisioning updates, or cloud access.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
swift build --product lifeos
cp "$(swift build --show-bin-path)/lifeos" build/lifeos
build_personal_target() {
  local scheme="$1" dest="$2" folder="$3"
  xcodebuild -project Dayline.xcodeproj -scheme "$scheme" -configuration Preview \
    -destination "$dest" -derivedDataPath "build/$folder" \
    CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" build
}
build_personal_target Dayline-Mac "platform=macOS,arch=$(uname -m)" mac
build_personal_target Dayline-iOS "generic/platform=iOS Simulator" ios
echo "$PWD/build/mac/Build/Products/Preview/Dayline.app"
echo "$PWD/build/ios/Build/Products/Preview-iphonesimulator/Dayline.app"
