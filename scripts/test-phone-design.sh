#!/bin/bash
# Synthetic data only. Uses the already-built Preview app on a simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Simulator UUID}"
label="${2:?Before or after label}"
appearance="${3:?dark or light}"
size="${4:-large}"
app="${5:-$PWD/build/ios/Build/Products/Preview-iphonesimulator/Dayline.app}"
bundle="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
[[ "$bundle" == com.example.LifeOS.V3Preview && "$(plutil -extract DTPlatformName raw "$app/Info.plist")" == iphonesimulator ]] || exit 1
[[ "$label" =~ ^[A-Za-z0-9_-]+$ && "$appearance" =~ ^(light|dark)$ && "$size" =~ ^[a-z-]+$ ]] || exit 1
xcrun simctl bootstatus "$device" -b
originalMode="$(xcrun simctl ui "$device" appearance)"
originalSize="$(xcrun simctl ui "$device" content_size)"
trap 'xcrun simctl ui "$device" appearance "$originalMode"; xcrun simctl ui "$device" content_size "$originalSize"' EXIT
xcrun simctl ui "$device" appearance "$appearance"
xcrun simctl ui "$device" content_size "$size"
xcrun simctl install "$device" "$app"
data="$(xcrun simctl get_app_container "$device" "$bundle" data)"
out="$PWD/../QA/AppleDesign/$label-$appearance-$size"
folder="$PWD/build/phone-design"
mkdir -p "$folder"/{Host,Test} "$out"
cp Tests/PhoneAcceptance/DesignAcceptance.swift "$folder/Test/"
python3 - "$folder" "$bundle" "$data" "$size" <<'PY'
import json,sys,pathlib
out=pathlib.Path(sys.argv[1])
(out/'Host/Host.swift').write_text('import SwiftUI\n@main struct TestHost: App { var body: some Scene { WindowGroup { EmptyView() } } }\n')
(out/'Test/Configuration.swift').write_text('enum DesignConfig { static let bundleID = '+json.dumps(sys.argv[2])+'\nstatic let dataPath = '+json.dumps(sys.argv[3],ensure_ascii=False)+'\nstatic let interact = '+json.dumps(sys.argv[4]=='large')+' }\n')
settings={'GENERATE_INFOPLIST_FILE':'YES','SWIFT_VERSION':'5.0','ONLY_ACTIVE_ARCH':'YES','CODE_SIGNING_ALLOWED':'NO','TARGETED_DEVICE_FAMILY':'1'}
targets={
 'DesignHost':{'type':'application','platform':'iOS','sources':['Host'],'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'com.example.LifeOS.DesignHost','INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES','INFOPLIST_KEY_UILaunchScreen_Generation':'YES'}}},
 'DesignTests':{'type':'bundle.ui-testing','platform':'iOS','sources':['Test'],'dependencies':[{'target':'DesignHost'}],'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'com.example.LifeOS.DesignTests','TEST_TARGET_NAME':'DesignHost'}}}}
spec={'name':'Design','options':{'deploymentTarget':{'iOS':'17.0'}},'settings':{'base':settings},'targets':targets,
      'schemes':{'Design':{'build':{'targets':{'DesignHost':'all','DesignTests':['test']}},'test':{'targets':['DesignTests'],'gatherCoverageData':False}}}}
(out/'project.json').write_text(json.dumps(spec,indent=2))
PY
xcodegen generate --spec "$folder/project.json" --project "$folder"
result="$folder/Test-$(date +%s).xcresult"
echo "Result: $result"
code=0
xcodebuild -project "$folder/Design.xcodeproj" -scheme Design -destination "id=$device" \
    -derivedDataPath "$folder/DerivedData" -jobs 2 -parallel-testing-enabled NO \
    -resultBundlePath "$result" test >"$folder/latest.log" 2>&1 || code=$?
xcrun xcresulttool get test-results summary --path "$result" >"$out/summary.json"
xcrun xcresulttool export attachments --path "$result" --output-path "$result.attachments" >/dev/null
python3 - "$result.attachments" "$out" <<'PY'
import json,sys,pathlib,shutil
root,out=map(pathlib.Path,sys.argv[1:])
for test in json.loads((root/'manifest.json').read_text()):
 for item in test['attachments']:
  name=item['suggestedHumanReadableName']
  if name.startswith('Design-'):
   dest=name[7:].split('_')[0].split('.')[0]
   if dest and '/' not in dest:
    shutil.copy(root/item['exportedFileName'],out/(dest+'.png'))
PY
grep 'DESIGN_AX page=' "$folder/latest.log" >"$out/accessibility.log" || true
grep -E 'Executed [[:digit:]]|error: |\*\* TEST' "$folder/latest.log" | tail -8
exit "$code"
