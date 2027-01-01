#!/bin/bash
# Time the actual button closure in a temporary simulator-only Preview build.
# Set PHONE_SWITCH_COLD=1 to switch on the first active frame.
# PHONE_SWITCH_FIRST=calendar|ledger|review sets the first destination.
# Usage: scripts/test-phone-switches.sh <booted simulator UDID> <output log> [source tree]
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Booted simulator UDID}"
result="${2:?New output log path}"
source_dir="${3:-$PWD}"
[[ ! -e "$result" ]] || { echo "Refusing to overwrite $result"; exit 1; }
xcrun simctl list devices booted | grep -F "($device) (Booted)" >/dev/null
bundle=com.example.LifeOS.V3Preview
mkdir -p build
tmp="$(mktemp -d "$PWD/build/phone-switch.XXXXXX")"
installed=false
data=""
cleanup() {
    if "$installed"; then
        xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
        if [[ -n "$data" && -d "$data" && "$data" == */Library/"Application Support"/PhoneBench-* ]]; then
            rm -rf "$data"
        fi
        if [[ -d "$tmp/Previous.app" ]]; then xcrun simctl install "$device" "$tmp/Previous.app"; fi
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
for name in App Config Dayline.xcodeproj Design MacShare Share Sources Widget; do
    cp -R "$source_dir/$name" "$tmp/"
done
mkdir -p "$tmp/scripts"
cp scripts/build-v3.sh "$tmp/scripts/"
python3 - "$tmp" <<'PY'
import sys
from pathlib import Path
from shutil import copyfile
base=Path(sys.argv[1])
p=base / 'App/RootView.swift'
s=p.read_text()
i=s.index('    private func tab(_ name:')
key='.accessibilityAddTraits(active ? .isSelected : [])'
a=s.index(key,i)+len(key)
s=s[:a]+'''
            .background(PhoneBenchMarker(name: name, active: active, action: action)
                .allowsHitTesting(false).accessibilityHidden(true))'''+s[a:]
p.write_text(s)
copyfile('Tests/PhoneAcceptance/PhoneSwitchProbe.swift', base/'App/PhoneSwitchProbe.swift')
for name in ('FinanceRuntime', 'MacSwitchFixture'):
    p=base/f'App/Finance/{name}.swift'
    p.write_text(p.read_text().replace('#if os(macOS) && DAYLINE_LOCAL', '#if (os(macOS) || targetEnvironment(simulator)) && DAYLINE_LOCAL',1))
PY
"$tmp/scripts/build-v3.sh" sim Preview
app="$tmp/build/ios/Build/Products/Preview-iphonesimulator/Dayline.app"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" == "$bundle" && "$(plutil -extract DTPlatformName raw "$app/Info.plist")" == iphonesimulator ]]
if previous="$(xcrun simctl get_app_container "$device" "$bundle" app 2>/dev/null)"; then
    ditto "$previous" "$tmp/Previous.app"
fi
xcrun simctl install "$device" "$app"
installed=true
container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
data="$container/Library/Application Support/PhoneBench-$(uuidgen)"
mkdir -p "$data"
log="$tmp/console.log"
touch "$log"
probe=(--phone-switch-timing)
case "${PHONE_SWITCH_FIRST:-calendar}" in
    calendar) ;;
    ledger) probe+=(--ledger-first) ;;
    review) probe+=(--review-first) ;;
    *) echo "Expected calendar, ledger or review"; exit 1 ;;
esac
if [[ "${PHONE_SWITCH_COLD:-0}" == 1 ]]; then probe+=(--phone-switch-cold); fi
SIMCTL_CHILD_LIFEOS_PREVIEW_DATA_DIR="$data" xcrun simctl launch --terminate-running-process --stdout="$log" --stderr="$tmp/errors.log" "$device" "$bundle" "${probe[@]}" --review-fixture --mac-switch-fixture -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
for i in {1..180}; do
    if grep -qE 'PHONE_BENCH (PASS|FAIL)' "$log"; then break; fi
    sleep .5
done
grep -q 'PHONE_BENCH PASS n=52' "$log" || { tail -6 "$log"; exit 1; }
rows="$(sqlite3 -readonly "$data/Finance-Preview.store" 'select count(*) from ZTXRECORD')"
test "$rows" = 2400
{ echo "fixture rows=$rows"; grep -E '^PHONE_BENCH' "$log"; } >"$result"
tail -2 "$result"
