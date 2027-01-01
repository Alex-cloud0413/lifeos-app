#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Use an iPhone simulator identifier}"
app="$PWD/build/ios/Build/Products/Preview-iphonesimulator/Dayline.app"
test -x "$app/Dayline"
bundle="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
[[ "$bundle" == com.example.* ]] || { echo 'Use an isolated preview bundle.'; exit 1; }
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
data="$(xcrun simctl get_app_container "$device" "$bundle" data)"
mkdir -p build/phone-acceptance/{Host,Test}
folder="$PWD/build/phone-acceptance"
cp Tests/PhoneAcceptance/PhoneAcceptance.swift "$folder/Test/"
python3 - "$folder" "$bundle" "$data" <<'PY'
import json,sys,pathlib
out=pathlib.Path(sys.argv[1])
(out/'Host/Host.swift').write_text('import SwiftUI\n@main struct A01Host: App { var body: some Scene { WindowGroup { EmptyView() } } }\n')
(out/'Test/Configuration.swift').write_text('enum A01Configuration { static let bundleID = '+json.dumps(sys.argv[2])+'\nstatic let dataPath = '+json.dumps(sys.argv[3],ensure_ascii=False)+' }\n')
settings={'GENERATE_INFOPLIST_FILE':'YES','SWIFT_VERSION':'5.0','ONLY_ACTIVE_ARCH':'YES','CODE_SIGNING_ALLOWED':'NO','TARGETED_DEVICE_FAMILY':'1'}
targets={
 'A01Host':{'type':'application','platform':'iOS','sources':['Host'],'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'com.example.LifeOS.A01Host','INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES','INFOPLIST_KEY_UILaunchScreen_Generation':'YES'}}},
 'A01Tests':{'type':'bundle.ui-testing','platform':'iOS','sources':['Test'],'dependencies':[{'target':'A01Host'}],'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'com.example.LifeOS.A01Tests','TEST_TARGET_NAME':'A01Host'}}}}
spec={'name':'A01','options':{'deploymentTarget':{'iOS':'17.0'}},'settings':{'base':settings},'targets':targets,
      'schemes':{'A01':{'build':{'targets':{'A01Host':'all','A01Tests':['test']}},'test':{'targets':['A01Tests'],'gatherCoverageData':False}}}}
(out/'project.json').write_text(json.dumps(spec,indent=2))
PY
xcodegen generate --spec "$folder/project.json" --project "$folder"
result="$folder/Test-$(date +%s).xcresult"
echo "Result: $result"
xcodebuild -project "$folder/A01.xcodeproj" -scheme A01 -destination "id=$device" \
    -derivedDataPath "$folder/DerivedData" -jobs 2 -parallel-testing-enabled NO \
    -resultBundlePath "$result" test
