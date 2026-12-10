"""Materialize version-matched settings assets from a local, unmodified Feishu app."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import struct


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def apply_edits(original, edits):
    result = bytearray()
    cursor = 0
    for start, end, encoded in edits:
        if not cursor <= start <= end <= len(original):
            raise ValueError("Invalid patch range")
        result.extend(original[cursor:start])
        result.extend(base64.b64decode(encoded, validate=True))
        cursor = end
    result.extend(original[cursor:])
    return bytes(result)


def prepare(archive, destination):
    recipes = json.loads(Path(__file__).with_name("recipes.json").read_text())
    data = archive.read_bytes()
    marker, header_size, _, json_size = struct.unpack_from("<4I", data)
    if marker != 4 or not 16 + json_size <= 8 + header_size <= len(data):
        raise ValueError("Invalid ASAR format")
    root = json.loads(data[16:16 + json_size])
    assets = {}
    for name, recipe in recipes.items():
        entry = root
        for part in recipe["path"].split("/"):
            try:
                entry = entry["files"][part]
            except KeyError as error:
                raise ValueError(f"Unsupported Feishu build: {name} is missing") from error
        start = 8 + header_size + int(entry["offset"])
        original = data[start:start + entry["size"]]
        if sha256(original) != recipe["sha256"]:
            raise ValueError(f"Unsupported or modified Feishu build: {name} differs from the supported original")
        assets[f"original-{name}.asset"] = original
        for preset, variant in recipe["variants"].items():
            patched = apply_edits(original, variant["edits"])
            if sha256(patched) != variant["sha256"]:
                raise ValueError(f"Patch verification failed: {name}/{preset}")
            assets[f"{preset}-{name}.asset"] = patched
    destination.mkdir(parents=True, exist_ok=True)
    for name, content in assets.items():
        (destination / name).write_bytes(content)
    manifest = {name: value["path"] for name, value in recipes.items()}
    (destination / "assets.json").write_text(json.dumps(manifest))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    try:
        prepare(args.archive, args.destination)
    except (OSError, ValueError, struct.error) as error:
        parser.exit(1, f"{error}\n")
