"""Validate the compiled selector list, optionally staging the second fixture booking."""
import argparse
import json
import os
from pathlib import Path
import shutil

from plan_ios_tests import selector
from select_ios_fixture_work import PAIR


def expected_count(workspace, profile, shard, *, paired=False):
    build = workspace / ".build"
    plan = build / "test-plan"
    manifest = json.loads((plan / "manifest.json").read_text())
    if manifest["profile"] != profile:
        raise ValueError("The fixture product profile differs from the selected profile")
    row = manifest["shards"][shard]
    if row["selector_file"] != f"{shard}.txt":
        raise ValueError("Unexpected fixture selector filename")
    identifiers = [selector(value) for value in row["test_identifiers"]]
    lines = (plan / row["selector_file"]).read_text().splitlines()
    if not identifiers or len(set(identifiers)) != len(identifiers) or identifiers != lines:
        raise ValueError("The compiled fixture manifest and selector file do not match")
    if paired:
        if profile != "contributor" or shard != PAIR[1]:
            raise ValueError("Only the reviewed second contributor group can share the runner")
        # Each invocation of the standard shard runner writes to its own .build.
        # Share only the compiled products and keep independent result bundles and selectors.
        member = build / "fixture-pair"
        member.mkdir()
        (member / "scripts").symlink_to(workspace / "scripts", target_is_directory=True)
        product_dir = Path("DerivedData/Build/Products")
        products = member / ".build" / product_dir
        products.parent.mkdir(parents=True)
        products.symlink_to((build / product_dir).resolve(strict=True), target_is_directory=True)
        member_plan = member / ".build/test-plan"
        member_plan.mkdir()
        for filename in ("manifest.json", row["selector_file"]):
            shutil.copyfile(plan / filename, member_plan / filename)
    return len(identifiers)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--paired", action="store_true")
    args = parser.parse_args()
    count = expected_count(Path.cwd(), os.environ["FIXTURE_PROFILE"], os.environ["TEST_SHARD"], paired=args.paired)
    print(f"EXPECTED_TEST_COUNT={count}")
