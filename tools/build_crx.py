#!/usr/bin/env python3
"""Build the extension manifest, ZIP and signed CRX3, plus the native host manifest."""

import base64
import hashlib
import json
import os
import struct
import subprocess
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
EXT = os.path.join(ROOT, "extension")
GEN = os.path.join(ROOT, "generated")
KEY = os.path.join(GEN, "key.pem")
MANIFEST_TEMPLATE = os.path.join(EXT, "manifest.template.json")
MANIFEST = os.path.join(EXT, "manifest.json")
ZIP_PATH = os.path.join(GEN, "BookmarkSyncExtension.zip")
CRX_PATH = os.path.join(GEN, "BookmarkSyncExtension.crx")
HOST_PATH = os.path.join(GEN, "com.pavansagar.bookmarksync.json")
ID_PATH = os.path.join(GEN, "extension-id.txt")

HOST_NAME = "com.pavansagar.bookmarksync"
SIGNATURE_CONTEXT = b"CRX3 SignedData\x00"


def varint(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def field(number, data):
    return varint((number << 3) | 2) + varint(len(data)) + data


def run(args, stdin=None):
    return subprocess.run(args, input=stdin, capture_output=True, check=True).stdout


def main():
    os.makedirs(GEN, exist_ok=True)

    if not os.path.exists(KEY):
        run(["openssl", "genrsa", "-out", KEY, "2048"])
        os.chmod(KEY, 0o600)

    public_key = run(["openssl", "rsa", "-in", KEY, "-pubout", "-outform", "DER"])
    crx_id = hashlib.sha256(public_key).digest()[:16]
    extension_id = "".join(chr(ord("a") + int(c, 16)) for c in crx_id.hex())

    with open(MANIFEST_TEMPLATE) as handle:
        manifest_text = handle.read()
    manifest_text = manifest_text.replace(
        "__BOOKMARKSYNC_KEY__", base64.b64encode(public_key).decode("ascii")
    )
    with open(MANIFEST, "w") as handle:
        handle.write(manifest_text)
    json.loads(manifest_text)  # fail early on malformed JSON

    with zipfile.ZipFile(ZIP_PATH, "w", zipfile.ZIP_DEFLATED) as archive:
        for base, _dirs, files in os.walk(EXT):
            for name in files:
                if name in ("manifest.template.json", ".DS_Store"):
                    continue
                full = os.path.join(base, name)
                archive.write(full, os.path.relpath(full, EXT))

    with open(ZIP_PATH, "rb") as handle:
        archive_bytes = handle.read()

    signed_header_data = field(1, crx_id)
    signed_payload = (
        SIGNATURE_CONTEXT
        + struct.pack("<I", len(signed_header_data))
        + signed_header_data
        + archive_bytes
    )
    signature = run(["openssl", "dgst", "-sha256", "-sign", KEY], stdin=signed_payload)

    proof = field(1, public_key) + field(2, signature)
    header = field(2, proof) + field(10000, signed_header_data)

    crx = (
        b"Cr24"
        + struct.pack("<I", 3)
        + struct.pack("<I", len(header))
        + header
        + archive_bytes
    )
    with open(CRX_PATH, "wb") as handle:
        handle.write(crx)

    host_manifest = {
        "name": HOST_NAME,
        "description": "BookmarkSync native host",
        "path": os.path.expanduser(
            "~/Applications/BookmarkSync.app/Contents/MacOS/BookmarkSync"
        ),
        "type": "stdio",
        "allowed_origins": [f"chrome-extension://{extension_id}/"],
    }
    with open(HOST_PATH, "w") as handle:
        json.dump(host_manifest, handle, indent=2)
        handle.write("\n")

    with open(ID_PATH, "w") as handle:
        handle.write(extension_id + "\n")

    print(f"extension id : {extension_id}")
    print(f"manifest     : {MANIFEST}")
    print(f"zip          : {ZIP_PATH}")
    print(f"crx          : {CRX_PATH}")
    print(f"host manifest: {HOST_PATH}")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.stderr.write(error.stderr.decode("utf-8", "replace"))
        sys.exit(1)
