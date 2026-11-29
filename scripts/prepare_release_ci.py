"""Check CI's public client settings against the reviewed, signed candidate."""
import argparse
import hashlib
import json
import os
from pathlib import Path

from app_configuration import PUBLIC_SETTINGS, compiled_metadata, require_release_metadata, resolve_configuration

ROOT = Path(__file__).resolve().parents[1]


def metadata_digest(metadata):
    payload = json.dumps(metadata, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(payload).hexdigest()


def prepare(root, supplied, install=False):
    if not supplied:
        raise ValueError("Missing RITC_RELEASE_CLIENT_CONFIG for release qualification")
    config = json.loads(supplied)
    allowed = {key for _, key, _ in PUBLIC_SETTINGS} | {"environment", "emailOTPEnabled", "regionalAgeCheckEnabled"}
    if not isinstance(config, dict) or config.keys() - allowed:
        raise ValueError("Release CI accepts only public iPhone configuration fields")
    metadata = compiled_metadata(resolve_configuration(root, "Release", config), "Release")
    require_release_metadata(metadata)
    expected = (root / "config/release-client.sha256").read_text().strip()
    if metadata_digest(metadata) != expected:
        raise ValueError("Release client settings differ from the reviewed candidate")
    if install:
        # Never replace an operator's local release file. CI installs into a fresh checkout.
        with (root / "config/release.json").open("x") as output:
            json.dump(config, output, sort_keys=True)
            output.write("\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install", action="store_true", help="Materialize the verified settings for Xcode generation")
    args = parser.parse_args()
    try:
        prepare(ROOT, os.environ.get("RITC_RELEASE_CLIENT_CONFIG"), args.install)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
