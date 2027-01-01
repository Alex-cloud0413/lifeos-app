#!/bin/zsh
# Offline checks. No app, account, simulator or Apple development certificate is required.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
scratch="$(mktemp -d "$PWD/build/calendar-widget.XXXXXXXX")"
trap 'rm -f "$scratch/check"; rmdir "$scratch"' EXIT

# Optional arguments are previously built Dayline.app bundles for unsigned or signed iOS builds.
python3 - "$@" <<'PY'
import json
import plistlib
import subprocess
import sys
from pathlib import Path

objects = json.loads(subprocess.check_output(
    ["plutil", "-convert", "json", "-o", "-", "Dayline.xcodeproj/project.pbxproj"]
))["objects"]
targets = {item["name"]: item for item in objects.values() if item["isa"] == "PBXNativeTarget"}
app = targets["Dayline-iOS"]
widget = targets["Dayline-Widget"]
phases = [objects[i] for i in app["buildPhases"] if objects[i]["isa"] == "PBXCopyFilesBuildPhase"]
assert any(objects[i]["fileRef"] == widget["productReference"] for phase in phases for i in phase["files"])
assert set(widget["fileSystemSynchronizedGroups"]).intersection(app["fileSystemSynchronizedGroups"])

def read(path):
    return plistlib.loads(Path(path).read_bytes())

def settings(target):
    rows = objects[target["buildConfigurationList"]]["buildConfigurations"]
    return {objects[i]["name"]: objects[i]["buildSettings"] for i in rows}

for mode in ["Preview", "Debug", "Release"]:
    main, ext = settings(app)[mode], settings(widget)[mode]
    assert ext["PRODUCT_BUNDLE_IDENTIFIER"] == main["PRODUCT_BUNDLE_IDENTIFIER"] + ".Widget"
    assert "LIFEOS_WIDGET" in ext["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].split()
    assert "LIFEOS_PHONE" in main["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].split()
    main_info, ext_info = read(main["INFOPLIST_FILE"]), read(ext["INFOPLIST_FILE"])
    assert ext_info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
    for key in ["LifeOSAppGroup", "LifeOSURLScheme", "LifeOSCloudEnvironment"]:
        assert ext_info[key] == main_info[key]
    for value in [main, ext]:
        assert ("DAYLINE_LOCAL" in value["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].split()) == (mode == "Preview")
        if mode == "Preview":
            assert value["CODE_SIGN_ENTITLEMENTS"] == ""
        else:
            group = read(value["CODE_SIGN_ENTITLEMENTS"])["com.apple.security.application-groups"]
            assert group == ["$(LIFEOS_APP_GROUP)"]
print("PASS  主程序与小组件的构建配置、App Group、URL、扩展嵌入与 Preview 隔离")

for path in sys.argv[1:]:
    bundle = Path(path)
    embedded = bundle / "PlugIns/DaylineWidget.appex"
    app_info = read(bundle / "Info.plist")
    widget_info = read(embedded / "Info.plist")
    for key in ["LifeOSAppGroup", "LifeOSURLScheme", "LifeOSCloudEnvironment"]:
        assert app_info[key] == widget_info[key]
    assert app_info["LifeOSURLScheme"] in app_info["CFBundleURLTypes"][0]["CFBundleURLSchemes"]
    for product in [bundle, embedded]:
        metadata = json.loads((product / "Metadata.appintents/extract.actionsdata").read_bytes())
        assert "CompletePersonalTask" in metadata["actions"]
        if product == embedded:
            assert "PersonalTasksConfiguration" in metadata["actions"]
    print("PASS  实际产物中小组件、跳转、勾选与自定义清单元数据", bundle)
PY

swiftc -swift-version 5 -D DAYLINE_LOCAL -module-name CalendarWidgetSmoke -parse-as-library \
    Sources/DaylineCore/*.swift App/PersonalCalendarModel.swift scripts/CalendarWidgetSmoke.swift \
    -o "$scratch/check"
"$scratch/check"
