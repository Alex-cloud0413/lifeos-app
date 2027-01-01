#!/usr/bin/env python3
"""Check the actual Life · OS app, Xcode archive, or exported iOS IPA."""
import argparse
import plistlib
import subprocess
import tempfile
import zipfile
from pathlib import Path


MONEY_NOTE = "com.gaoyiming.MoneyNote"
SHARE = "com.apple.share-services"
WIDGET = "com.apple.widgetkit-extension"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def check_manifest(root):
    privacy = read_plist(root / "PrivacyInfo.xcprivacy")
    require(privacy.get("NSPrivacyTracking") is False, f"{root}: unexpected tracking declaration")
    for key in ("NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"):
        require(isinstance(privacy.get(key), list), f"{root}: missing or invalid {key}")


def check_signature(bundle, bundle_id, group, args, cloud=None):
    mac = args.platform == "macos"
    subprocess.run(["codesign", "--verify", "--strict", "--deep", bundle], check=True)
    raw = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", bundle],
                                  stderr=subprocess.DEVNULL)
    grants = plistlib.loads(raw)
    team = grants.get("com.apple.developer.team-identifier")
    identity = grants.get("com.apple.application-identifier" if mac else "application-identifier", "")
    require(team and identity.endswith("." + bundle_id), f"{bundle_id}: wrong signed identifier")
    require(group in grants.get("com.apple.security.application-groups", []),
            f"{bundle_id}: missing signed App Group {group}")
    if not args.development_signature:
        require(not any(grants.get(key) for key in ("get-task-allow", "com.apple.security.get-task-allow")),
                f"{bundle_id}: debug entitlement present in distribution build")
        if not mac:
            profile = bundle / "embedded.mobileprovision"
            require(profile.is_file(), f"{bundle_id}: missing distribution profile")
            metadata = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", profile]))
            require(not metadata.get("ProvisionedDevices") and not metadata.get("ProvisionsAllDevices"),
                    f"{bundle_id}: expected an App Store distribution profile")
            require(metadata["Entitlements"].get("application-identifier") == identity,
                    f"{bundle_id}: provisioning profile does not match signed identifier")
    if mac:
        require(grants.get("com.apple.security.app-sandbox") is True, f"{bundle_id}: missing App Sandbox")
    if cloud is not None:
        if mac:
            require(grants.get("com.apple.security.network.client") is True, "Missing iCloud network access")
            require(not grants.get("com.apple.security.network.server"), "Unexpected incoming network entitlement")
        require(grants.get("com.apple.developer.icloud-container-environment") == "Production",
                "Wrong signed iCloud environment")
        require(cloud in grants.get("com.apple.developer.icloud-container-identifiers", [])
                and "CloudKit" in grants.get("com.apple.developer.icloud-services", []),
                f"Missing CloudKit entitlement for {cloud}")
        push = "com.apple.developer.aps-environment" if mac else "aps-environment"
        require(grants.get(push) == ("development" if args.development_signature else "production"),
                "Wrong push environment")
    return team


def verify(app, args):
    mac = args.platform == "macos"
    root = app / "Contents" if mac else app
    info = read_plist(root / "Info.plist")
    for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString",
                "LifeOSCloudContainer", "LifeOSAppGroup", "LifeOSURLScheme"):
        value = info.get(key)
        require(isinstance(value, str) and value.strip() and "$" not in value, f"Missing or unexpanded {key}")
    bundle_id = info["CFBundleIdentifier"]
    group, cloud = info["LifeOSAppGroup"], info["LifeOSCloudContainer"]
    if args.expected_bundle_id:
        require(bundle_id == args.expected_bundle_id, f"Unexpected application {bundle_id}")
    if bundle_id == MONEY_NOTE:
        require(not mac and group == "group." + MONEY_NOTE and cloud == "iCloud." + MONEY_NOTE,
                "MoneyNote requires its iOS App Group and original iCloud container")
    require(info.get("CFBundleDisplayName") == "Life · OS", "Wrong app display name")
    require(info.get("LifeOSCloudEnvironment") == "Production", "Wrong data environment")
    require(info.get("ITSAppUsesNonExemptEncryption") is False, "Check export compliance declaration")
    check_manifest(root / "Resources" if mac else root)

    if not args.unsigned:
        require(not bundle_id.startswith("com.example."), "Placeholder bundle ID")
        team = check_signature(app, bundle_id, group, args, cloud)
    expected = {"MacShare": SHARE} if mac else {"Share": SHARE, "Widget": WIDGET}
    for extension in (root / "PlugIns").glob("*.appex"):
        ext_root = extension / "Contents" if mac else extension
        ext = read_plist(ext_root / "Info.plist")
        ext_id = ext["CFBundleIdentifier"]
        suffix = ext_id.rsplit(".", 1)[-1]
        require(suffix in expected and ext_id == bundle_id + "." + suffix,
                f"Duplicate or unexpected extension {ext_id}")
        require(ext.get("NSExtension", {}).get("NSExtensionPointIdentifier") == expected.pop(suffix),
                f"{ext_id}: wrong extension point")
        keys = ["CFBundleVersion", "CFBundleShortVersionString", "LifeOSAppGroup", "LifeOSCloudEnvironment"]
        if not mac:
            keys.append("LifeOSURLScheme")
            check_manifest(ext_root)
        if suffix == "Share":
            keys.append("LifeOSCloudContainer")
        for key in keys:
            require(ext.get(key) == info[key], f"{ext_id}: mismatched {key}")
        if not args.unsigned:
            require(check_signature(extension, ext_id, group, args) == team, f"{ext_id}: signing team mismatch")
    require(not expected, "Missing extensions: " + ", ".join(expected))
    stage = ("unsigned" if args.unsigned else
             "development signature, export required" if args.development_signature else "distribution signature")
    print(f"Verified {bundle_id} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}), "
          f"Production, {stage}. Local check only.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("platform", choices=("ios", "macos"))
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--unsigned", action="store_true")
    mode.add_argument("--development-signature", action="store_true")
    parser.add_argument("--expected-bundle-id")
    args = parser.parse_args()
    archive = args.archive.resolve()
    if archive.suffix == ".app":
        return verify(archive, args)
    with tempfile.TemporaryDirectory(prefix="lifeos-archive-") as directory:
        if archive.suffix == ".ipa":
            require(args.platform == "ios", "IPA verification requires ios")
            with zipfile.ZipFile(archive) as ipa:
                require(all(not Path(name).is_absolute() and ".." not in Path(name).parts
                            for name in ipa.namelist()), "Invalid IPA path")
            # ditto retains executable bits and the signed bundle structure.
            subprocess.run(["ditto", "-x", "-k", archive, directory], check=True)
            applications = Path(directory) / "Payload"
        else:
            applications = archive / "Products/Applications"
        apps = list(applications.glob("*.app"))
        require(len(apps) == 1, "Expected exactly one archived application")
        verify(apps[0], args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException, zipfile.BadZipFile,
            subprocess.CalledProcessError) as error:
        raise SystemExit(f"Archive check failed: {error}")
