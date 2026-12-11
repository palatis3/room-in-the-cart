#!/usr/bin/env python3
"""Build the current checkout and verify a focused selection of native iPhone tests."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from uuid import UUID


ROOT = Path(__file__).resolve().parents[1]
SELECTOR = re.compile(r"RoomInTheCart(?:UI)?Tests/\w+/test\w+")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", type=UUID, help="UUID of your test iPhone simulator")
    parser.add_argument("--list", action="store_true", help="list the existing shopper journeys")
    parser.add_argument("--journey", action="append", default=[], metavar="NAME",
                        help="include a journey by full name or its displayed number")
    parser.add_argument("--derived-data", type=Path, default=ROOT / ".build/local-journeys/DerivedData",
                        help="reusable ordinary Debug build directory for this checkout")
    parser.add_argument("selectors", nargs="*", metavar="TARGET/CLASS/METHOD")
    args = parser.parse_args()
    journeys = json.loads((ROOT / "scripts/ios_shopper_regressions.json").read_text())
    if args.list:
        for name, cases in journeys.items():
            print(f"{name} ({len(cases)} {'test' if len(cases) == 1 else 'tests'})")
        return 0
    if not args.device or not (args.selectors or args.journey):
        parser.error("choose --device and a --journey or full test selector")
    selected = list(args.selectors)
    for journey in args.journey:
        matches = [cases for name, cases in journeys.items()
                   if name == journey or (journey.isdecimal() and name.startswith(journey + " · "))]
        if len(matches) != 1:
            parser.error(f"unrecognized journey {journey!r}; see --list")
        selected.extend(matches[0])
    selected = list(dict.fromkeys(selected))
    if any(not SELECTOR.fullmatch(s) for s in selected):
        parser.error("use full ordinary XCTest target, class and method names")

    output = ROOT / ".build/local-journeys/results"
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="visit-", dir=output))
    bundle = run / "Tests.xcresult"
    selection = run / "selectors.txt"
    selection.write_text("".join(s + "\n" for s in selected))
    print(f"Local test log and result bundle: {run}", flush=True)
    command = ["xcodebuild", "test", "-project", "ios/RoomInTheCart.xcodeproj",
               "-scheme", "RoomInTheCart", "-configuration", "Debug",
               "-destination", f"platform=iOS Simulator,id={str(args.device).upper()}",
               "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(bundle),
               "-parallel-testing-enabled", "NO", "-jobs", "1", "-collect-test-diagnostics", "never",
               "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "720",
               "-maximum-test-execution-time-allowance", "900",
               "ONLY_ACTIVE_ARCH=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
               *["-only-testing:" + s for s in selected]]
    log = run / "Tests.log"
    with log.open("wb") as stream:
        status = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT).returncode
    if status:
        print(f"Xcode failed. See {log}", file=sys.stderr)
        return status

    # Xcode can return success when a renamed selector matches no tests. Use the
    # same selected-versus-executed and runtime-warning checks as the hosted job.
    for kind in ("summary", "tests"):
        with (run / f"{kind}.json").open("wb") as stream:
            subprocess.run([sys.executable, "scripts/export_ios_test_results.py", kind, "--path", bundle],
                           cwd=ROOT, stdout=stream, check=True)
    return subprocess.run([sys.executable, "scripts/check_ios_test_results.py", "--selectors", selection,
                           "--expected-count", str(len(selected)), "--summary", run / "summary.json",
                           "--tests", run / "tests.json", "--result-bundle", bundle, "--test-log", log],
                          cwd=ROOT).returncode


if __name__ == "__main__":
    raise SystemExit(main())
