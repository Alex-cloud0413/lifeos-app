#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
platform="${1:-}"
archive_usage() {
  print -u2 'Usage: zsh scripts/archive-app-store.sh [macos|ios] [--money-note] [--unsigned]'
  exit 2
}
[[ "$platform" == macos || "$platform" == ios ]] || archive_usage
shift
mode=""
variant=""
config=Config/AppStore.xcconfig
expected="${LIFEOS_EXPECTED_BUNDLE_ID:-}"
for option in "$@"; do
  case "$option" in
    --unsigned) mode=--unsigned ;;
    --money-note)
      [[ "$platform" == ios ]] || archive_usage
      variant=-MoneyNote
      config=Config/MoneyNoteStore.xcconfig
      expected=com.gaoyiming.MoneyNote
      ;;
    *) archive_usage ;;
  esac
done
if [[ ! -f "$config" ]]; then
  print -u2 "Missing archive configuration: $config"
  exit 2
fi
if [[ "$mode" != --unsigned && ! -f Config/Local.xcconfig && ( -z "$variant" || -z "${LIFEOS_TEAM_ID:-}" ) ]]; then
  print -u2 'Set your Apple team and identifiers in Config/Local.xcconfig first. See docs/app-store.md.'
  exit 2
fi
if [[ "$platform" == macos ]]; then
  scheme=Dayline-Mac
  destination='generic/platform=macOS'
else
  scheme=Dayline-iOS
  destination='generic/platform=iOS'
fi
archive="build/AppStore-$platform$variant${mode:+-unsigned}.xcarchive"
if [[ -e "$archive" ]]; then
  print -u2 "Archive already exists: $archive. Move it aside before building a new candidate."
  exit 2
fi
# The last assignments in -xcconfig override even explicit command-line settings.
# Keep the development push setting local to the archive. Export re-signs for production.
signing=(CODE_SIGNING_ALLOWED=NO)
verification=(--unsigned)
if [[ "$mode" != --unsigned ]]; then
  signing=(-allowProvisioningUpdates 'CODE_SIGN_IDENTITY=Apple Development')
  verification=(--development-signature)
  if [[ -n "${LIFEOS_TEAM_ID:-}" && ! "$LIFEOS_TEAM_ID" =~ '^[A-Z0-9]{10}$' ]]; then
    print -u2 'Invalid LIFEOS_TEAM_ID. Expected an Apple Developer Team ID.'
    exit 2
  fi
  mkdir -p build
  temporary_config="$(mktemp -d "$PWD/build/ArchiveSettings.XXXXXXXX")"
  trap 'if [[ -f "$temporary_config/Archive.xcconfig" ]]; then unlink "$temporary_config/Archive.xcconfig"; fi; rmdir "$temporary_config"' EXIT
  {
    printf '#include "../../%s"\n' "$config"
    print -r 'LIFEOS_PUSH_ENVIRONMENT = development'
    if [[ -n "${LIFEOS_TEAM_ID:-}" ]]; then
      printf 'LIFEOS_TEAM_ID = %s\n' "$LIFEOS_TEAM_ID"
      print -r 'DEVELOPMENT_TEAM = $(LIFEOS_TEAM_ID)'
    fi
  } > "$temporary_config/Archive.xcconfig"
  config="$temporary_config/Archive.xcconfig"
fi
if [[ -n "$expected" ]]; then verification+=(--expected-bundle-id "$expected"); fi
xcodebuild -project Dayline.xcodeproj -scheme "$scheme" -configuration Release \
  -xcconfig "$config" -destination "$destination" \
  -derivedDataPath "build/AppStoreDerived-$platform$variant" -archivePath "$archive" \
  "${signing[@]}" archive
python3 scripts/verify-app-store-archive.py "$archive" "$platform" "${verification[@]}"
print "Archive: $PWD/$archive"
print 'No upload or App Review submission has been performed.'
