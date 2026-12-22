#!/usr/bin/env python3
"""Validate shape and scope of the generated appcast before owner publication.
Cryptographic verification is separate: use the pinned Sparkle sign_update tool.
"""
import base64
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"

def validate(feed, archive, version, build):
    if not re.fullmatch(r"(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})", version):
        raise ValueError("nonstable release version")
    if not re.fullmatch(r"[1-9][0-9]{0,17}", build):
        raise ValueError("invalid build")
    if archive.name != f"Notchako-Direct-{version}.zip":
        raise ValueError("wrong release archive name")
    expected = f"https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v{version}/{archive.name}"
    root = ET.parse(feed).getroot()
    channels = root.findall("channel")
    if len(channels) != 1 or [node.text for node in channels[0].findall(NS+"bundleIdentifier")] != ["dev.fnsh.notchako.direct"]:
        raise ValueError("exact Direct feed bundle identifier required")
    entries = root.findall("./channel/item")
    if root.tag != "rss" or len(entries) != 1:
        raise ValueError("exactly one stable update is required")
    item = entries[0]
    enclosed = item.findall("enclosure")
    if len(enclosed) != 1 or item.find(NS+"deltas") is not None or item.find(NS+"channel") is not None:
        raise ValueError("multiple enclosures, delta or nonstable channel")
    enclosure = enclosed[0]
    if enclosure.attrib.get("url") != expected or enclosure.attrib.get(NS+"installationType", "application") != "application":
        raise ValueError("wrong update URL or installation type")
    if item.findtext(NS+"version") != build or item.findtext(NS+"shortVersionString") != version:
        raise ValueError("build or display version mismatch")
    if item.findtext(NS+"minimumSystemVersion") not in ("15.0", "15.0.0"):
        raise ValueError("wrong minimum macOS release")
    size = archive.stat().st_size
    if size <= 0 or size > 250*1024*1024 or enclosure.attrib.get("length") != str(size):
        raise ValueError("archive length mismatch")
    signature = enclosure.attrib.get(NS+"edSignature")
    try:
        decoded = base64.b64decode(signature or "", validate=True)
    except (ValueError, TypeError):
        raise ValueError("invalid archive signature encoding")
    if len(decoded) != 64 or base64.b64encode(decoded).decode() != signature or not any(decoded):
        raise ValueError("invalid archive EdDSA signature shape")
    return signature

if __name__ == "__main__":
    try:
        feed, archive, version, build = sys.argv[1:]
        print(validate(Path(feed), Path(archive), version, build))
    except (ValueError, OSError, ET.ParseError) as error:
        sys.exit("Appcast refused: " + str(error))
