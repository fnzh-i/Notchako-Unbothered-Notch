#!/usr/bin/env python3
"""Copy and verify exact, edition-specific binary distribution notices."""
import argparse
import hashlib
from typing import Optional
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = {
    "Notchako-MIT.txt": ("LICENSE", None),
    "MediaRemoteAdapter-BSD-3-Clause.txt": (
        "Vendor/mediaremote-adapter/LICENSE", "a489c16a6be195584fa0b35e28fca54abc8492eb0cc05d851dd24f522f4900a2"),
    "NotchakoExtensionKit-MIT.txt": (
        "Distribution/Notices/NotchakoExtensionKit-LICENSE.txt", "42c07d8075649ed7d3de944ee7667bc1195471b434549aba40a28181b672867d"),
    "Sparkle-2.11.0.txt": (
        "Distribution/Notices/Sparkle-2.11.0-LICENSE.txt", "389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe"),
}
EDITIONS = {
    "legacy": ("MediaRemoteAdapter-BSD-3-Clause.txt",),
    "appstore": (),
    "appstore-companions": ("NotchakoExtensionKit-MIT.txt",),
    "direct": ("NotchakoExtensionKit-MIT.txt",),
}


def expected(edition: str, updater: bool) -> dict[str, bytes]:
    if edition not in EDITIONS or (updater and edition != "direct"):
        raise ValueError("Invalid notice edition/updater selection")
    names = ("Notchako-MIT.txt",) + EDITIONS[edition]
    if updater:
        names += ("Sparkle-2.11.0.txt",)
    result = {}
    for name in names:
        relative, pinned_sha = SOURCES[name]
        source = ROOT / relative
        if source.is_symlink() or not source.is_file():
            raise ValueError("Missing or linked source notice: " + name)
        content = source.read_bytes()
        if not content or (pinned_sha and hashlib.sha256(content).hexdigest() != pinned_sha):
            raise ValueError("Notice provenance mismatch: " + name)
        result[name] = content
    return result


def verify_sdk_source(sdk_source: Path) -> None:
    """Check actual resolved or explicitly selected local package's license.

    The official repository also exposes its SDK as Packages/NotchakoExtensionKit;
    that layout inherits the repository-level LICENSE when it has no local one.
    A development override with different terms needs an explicit notice review.
    """
    if sdk_source.is_symlink() or not sdk_source.is_dir():
        raise ValueError("Missing or linked SDK source directory")
    license_path = sdk_source / "LICENSE"
    if not license_path.exists() and not license_path.is_symlink() and sdk_source.name == "NotchakoExtensionKit" and sdk_source.parent.name == "Packages":
        license_path = sdk_source.parent.parent / "LICENSE"
    if license_path.is_symlink() or not license_path.is_file():
        raise ValueError("Resolved SDK source has no regular LICENSE")
    content = license_path.read_bytes()
    if hashlib.sha256(content).hexdigest() != SOURCES["NotchakoExtensionKit-MIT.txt"][1]:
        raise ValueError("Resolved SDK license differs from reviewed notice")


def apply(action: str, edition: str, updater: bool, resources: Path, sdk_source: Optional[Path] = None) -> None:
    notices = expected(edition, updater)
    if sdk_source is not None:
        if action != "copy" or edition not in ("direct", "appstore-companions"):
            raise ValueError("SDK source requires an extension-host copy")
        verify_sdk_source(sdk_source)
    if resources.is_symlink() or not resources.is_dir():
        raise ValueError("Missing or linked Resources directory")
    folder = resources / "Notices"
    if action == "copy":
        # Packaging prepares a fresh staging application; refuse an existing
        # directory rather than silently overwriting unexpected materials.
        folder.mkdir()
        for name, content in notices.items():
            with (folder / name).open("xb") as destination:
                destination.write(content)
    if folder.is_symlink() or not folder.is_dir():
        raise ValueError("Missing or linked notice directory")
    if set(p.name for p in folder.iterdir()) != notices.keys():
        raise ValueError("Notice inventory differs from edition policy")
    for name, content in notices.items():
        destination = folder / name
        if destination.is_symlink() or not destination.is_file() or destination.read_bytes() != content:
            raise ValueError("Missing or modified notice: " + name)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("copy", "verify"))
    parser.add_argument("edition", choices=EDITIONS)
    parser.add_argument("updater", choices=("enabled", "disabled"))
    parser.add_argument("resources", type=Path)
    parser.add_argument("--sdk-source", type=Path)
    args = parser.parse_args()
    try:
        apply(args.action, args.edition, args.updater == "enabled", args.resources, args.sdk_source)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Distribution notices: {error}\n")


if __name__ == "__main__":
    main()
