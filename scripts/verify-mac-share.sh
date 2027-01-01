#!/bin/zsh
# Pass a signed Mac app path to verify both embedded profiles as well as the loader.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
scratch="$(mktemp -d "$PWD/build/mac-share.XXXXXXXX")"
trap 'rm -f "$scratch/check"; rmdir "$scratch"' EXIT
python3 - "${1:-}" <<'PY'
import json, plistlib, subprocess, sys
from pathlib import Path
objects = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", "Dayline.xcodeproj/project.pbxproj"]))["objects"]
targets = {v["name"]: v for v in objects.values() if v["isa"] == "PBXNativeTarget"}
app, ext = targets["Dayline-Mac"], targets["Dayline-MacShare"]
copies = [objects[x] for x in app["buildPhases"] if objects[x]["isa"] == "PBXCopyFilesBuildPhase"]
assert any(objects[entry]["fileRef"] == ext["productReference"] for phase in copies for entry in phase["files"])
def settings(target):
    return {objects[row]["name"]: objects[row]["buildSettings"] for row in objects[target["buildConfigurationList"]]["buildConfigurations"]}
def read(file):
    return plistlib.loads(Path(file).read_bytes())
for mode in ("Debug", "Preview", "Release"):
    parent, child = settings(app)[mode], settings(ext)[mode]
    assert child["SDKROOT"] == "macosx"
    assert child["PRODUCT_BUNDLE_IDENTIFIER"] == parent["PRODUCT_BUNDLE_IDENTIFIER"] + ".MacShare"
    host, plugin = read(parent["INFOPLIST_FILE"]), read(child["INFOPLIST_FILE"])
    assert plugin["LifeOSAppGroup"] == host["LifeOSAppGroup"]
    assert plugin["LifeOSCloudEnvironment"] == host["LifeOSCloudEnvironment"]
    extension = plugin["NSExtension"]
    assert extension["NSExtensionPointIdentifier"] == "com.apple.share-services"
    assert extension["NSExtensionPrincipalClass"].endswith(".MacShareViewController")
    rules = extension["NSExtensionAttributes"]["NSExtensionActivationRule"]
    assert set(rules) == {"NSExtensionActivationSupportsImageWithMaxCount", "NSExtensionActivationUsesStrictMatching"}
    for target in [parent, child]:
        if mode == "Preview":
            assert not target["CODE_SIGN_ENTITLEMENTS"] and "DAYLINE_LOCAL" in target["SWIFT_ACTIVE_COMPILATION_CONDITIONS"]
        else:
            rights = read(target["CODE_SIGN_ENTITLEMENTS"])
            assert rights["com.apple.security.app-sandbox"]
            assert rights["com.apple.security.application-groups"] == ["$(LIFEOS_APP_GROUP)"]
print("PASS  Mac 共享扩展嵌入、激活类型、App Group 和 Preview 隔离")
assert "REGISTER_APP_GROUPS[sdk=macosx*] = YES" in Path("Config/Shared.xcconfig").read_text()
if sys.argv[1]:
    product = Path(sys.argv[1]).resolve(strict=True)
    subprocess.run(["codesign","--verify","--strict","--deep",str(product)],check=True)
    group = read(product/"Contents/Info.plist")["LifeOSAppGroup"]
    key = "com.apple.security.application-groups"
    for bundle in (product, product/"Contents/PlugIns/DaylineMacShare.appex"):
        assert read(bundle/"Contents/Info.plist")["LifeOSAppGroup"] == group
        signed = plistlib.loads(subprocess.check_output(
            ["codesign","-d","--entitlements",":-",str(bundle)],stderr=subprocess.DEVNULL))
        profile = plistlib.loads(subprocess.check_output(
            ["security","cms","-D","-i",str(bundle/"Contents/embedded.provisionprofile")]))
        assert group in signed.get(key, []), f"{bundle.name} 没有声明共享组"
        assert group in profile["Entitlements"].get(key, []), f"{bundle.name} 签名描述文件未授权共享组"
    print("PASS  主程序与图片分享扩展的签名、描述文件均授权同一共享组")
PY
swiftc -parse-as-library -swift-version 5 -module-name MacShareSmoke \
    Sources/DaylineCore/*.swift MacShare/MacShareViewController.swift scripts/MacShareSmoke.swift \
    -o "$scratch/check"
"$scratch/check"
