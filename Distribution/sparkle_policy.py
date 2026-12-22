#!/usr/bin/env python3
"""Fail-closed policy for the optional Direct updater; no private keys or uploads."""
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import sys

SPARKLE_VERSION = "2.11.0"
SPARKLE_URL = "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip"
SPARKLE_SHA256 = "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
DIRECT_BUNDLE = "dev.fnsh.notchako.direct"
ALLOWED_FEEDS = frozenset([
    "https://raw.githubusercontent.com/fnzh-i/Notchako-Unbothered-Notch/direct-updates/appcast.xml",
    "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest/download/appcast.xml",
    "https://fnzh-i.github.io/Notchako-Unbothered-Notch/appcast.xml",
])
SETTINGS = {
    "SUVerifyUpdateBeforeExtraction": True,
    "SURequireSignedFeed": True,
    "SURequireFeedBundleIdentifier": True,
    "SUAllowsPackageUpdates": False,
    "SUAllowsKeyRotationBeforeExtraction": False,
    "SUSignedFeedFailureExpirationInterval": 0,
    "SUEnableAutomaticChecks": False,
    "SUAutomaticallyUpdate": False,
    "SUAllowsAutomaticUpdates": False,
    "SUEnableSystemProfiling": False,
    "SUEnableInstallerLauncherService": False,
    "SUEnableDownloaderService": False,
    "SUShowReleaseNotes": True,
}
# Only these three Mach-O payload locations are needed by the unsandboxed Direct
# app. The exact remaining resource/link layout is pinned in the inventory.
CODE_PATHS = frozenset([
    "Versions/B/Sparkle",
    "Versions/B/Autoupdate",
    "Versions/B/Updater.app/Contents/MacOS/Updater",
])
INVENTORY = Path(__file__).with_name("sparkle-2.11.0-inventory.json")

def valid_key(key):
    try:
        decoded = base64.b64decode(key, validate=True)
    except (ValueError, TypeError):
        return False
    return len(decoded) == 32 and any(decoded) and base64.b64encode(decoded).decode() == key

def configured_info(base, feed, key):
    if any(k.startswith("SU") for k in base):
        raise ValueError("the source plist must not contain update configuration")
    if base.get("CFBundleIdentifier") != DIRECT_BUNDLE:
        raise ValueError("updater configuration is Direct-only")
    if feed not in ALLOWED_FEEDS or not valid_key(key):
        raise ValueError("the update feed or public key is invalid")
    return dict(base, **SETTINGS, SUFeedURL=feed, SUPublicEDKey=key)

def inspect_info(info, edition):
    sparkle = {k: v for k, v in info.items() if k.startswith("SU")}
    if not sparkle:
        return False
    if edition != "direct" or info.get("CFBundleIdentifier") != DIRECT_BUNDLE:
        raise ValueError("unexpected updater configuration outside Direct")
    if set(sparkle) != (set(SETTINGS) | {"SUFeedURL", "SUPublicEDKey"}):
        raise ValueError("unexpected or missing updater policy setting")
    for key, value in SETTINGS.items():
        if type(sparkle[key]) is not type(value) or sparkle[key] != value:
            raise ValueError("unsafe updater setting: " + key)
    if sparkle["SUFeedURL"] not in ALLOWED_FEEDS or not valid_key(sparkle["SUPublicEDKey"]):
        raise ValueError("invalid feed or public key")
    return True

def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()

def inventory(framework):
    if not framework.is_dir() or framework.is_symlink():
        raise ValueError("missing or linked Sparkle framework")
    root = framework.resolve()
    result = {}
    for directory, directories, files in os.walk(framework, followlinks=False):
        for name in directories + files:
            path = Path(directory, name)
            relative = path.relative_to(framework).as_posix()
            if path.is_symlink():
                if not path.resolve(strict=True).is_relative_to(root):
                    raise ValueError("Sparkle link escaped framework: " + relative)
                result[relative] = ["link", os.readlink(path)]
            elif path.is_dir():
                result[relative] = ["directory"]
            elif path.is_file():
                if relative in CODE_PATHS:
                    result[relative] = ["code"]
                elif relative.endswith("/_CodeSignature/CodeResources"):
                    # Codesign regenerates these after the official XPC trimming.
                    result[relative] = ["signature"]
                else:
                    result[relative] = ["resource", digest(path)]
            else:
                raise ValueError("unsupported framework entry: " + relative)
    return result

def verify_tree(framework):
    expected = json.loads(INVENTORY.read_text())
    actual = inventory(framework)
    if actual != expected:
        differences = sorted(k for k in set(actual) | set(expected) if actual.get(k) != expected.get(k))
        raise ValueError("Sparkle framework inventory mismatch: " + ", ".join(differences[:5]))

def main():
    action = sys.argv[1]
    if action == "prepare":
        base, destination = map(Path, sys.argv[2:])
        info = configured_info(plistlib.loads(base.read_bytes()), os.environ.get("NOTCHAKO_UPDATE_FEED_URL", ""),
                               os.environ.get("NOTCHAKO_UPDATE_PUBLIC_KEY", ""))
        destination.write_bytes(plistlib.dumps(info))
    elif action == "state":
        source, edition = sys.argv[2:]
        print("enabled" if inspect_info(plistlib.loads(Path(source).read_bytes()), edition) else "disabled")
    elif action == "verify-tree":
        verify_tree(Path(sys.argv[2]))
    elif action == "url":
        print(SPARKLE_URL)
    elif action == "checksum":
        print(SPARKLE_SHA256)
    else:
        raise ValueError("unknown updater policy action")

if __name__ == "__main__":
    try:
        main()
    except (ValueError, TypeError, OSError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit("Updater policy refused: " + str(error))
