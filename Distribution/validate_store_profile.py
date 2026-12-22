"""Validate a decoded Mac App Store provisioning profile; never accesses Apple."""
import argparse
import datetime
import plistlib
from pathlib import Path

def validate(profile, team, bundle, now=None, leaf=None):
    now = now or datetime.datetime.now(datetime.timezone.utc)
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime.datetime):
        raise ValueError("Missing profile expiration")
    if expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=datetime.timezone.utc)
    if expiry <= now:
        raise ValueError("Expired provisioning profile")
    if profile.get("TeamIdentifier") != [team]:
        raise ValueError("Provisioning profile belongs to another team")
    entitlements = profile.get("Entitlements", {})
    ids = [entitlements[k] for k in ("com.apple.application-identifier", "application-identifier") if k in entitlements]
    if not ids or any(value != team + "." + bundle for value in ids):
        raise ValueError("Provisioning profile has the wrong application identity")
    if entitlements.get("com.apple.developer.team-identifier", team) != team:
        raise ValueError("Provisioning profile has the wrong entitlement team")
    if entitlements.get("get-task-allow", False) is not False or entitlements.get("com.apple.security.get-task-allow", False) is not False:
        raise ValueError("Development provisioning profile is not a distribution profile")
    if profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices"):
        raise ValueError("Device-scoped or enterprise profile is not a Store distribution profile")
    certificates = profile.get("DeveloperCertificates")
    if not isinstance(certificates, list) or not certificates or any(not isinstance(item, bytes) for item in certificates):
        raise ValueError("No profile distribution certificates")
    if leaf is not None and leaf not in certificates:
        raise ValueError("App signature is not from a certificate authorized by the profile")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("profile", type=Path)
    parser.add_argument("team")
    parser.add_argument("bundle")
    parser.add_argument("--leaf", type=Path)
    args = parser.parse_args()
    try:
        validate(plistlib.loads(args.profile.read_bytes()), args.team, args.bundle,
                 leaf=args.leaf.read_bytes() if args.leaf else None)
    except (ValueError, OSError, plistlib.InvalidFileException) as exc:
        # Do not print profile fields, certificates or personal identifiers.
        parser.exit(1, f"Profile verification failed: {exc}\n")

if __name__ == "__main__":
    main()
