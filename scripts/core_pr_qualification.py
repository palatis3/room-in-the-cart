#!/usr/bin/env python3
"""Choose core CI work and bind PR results to the current draft or ready merge."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess

from ci_full_qualification import GitHub, record_full, verify_metadata
from select_ci_specialists import merge_paths


SMOKE = {
    "stock": "RoomInTheCartUITests/PantryVoiceUITests/testReturningFromConfirmedFlourUseShowsTheSameReceiptOnce",
    "receipts": "RoomInTheCartUITests/FreeJourneyUITests/testFirstSavedReceiptInvalidatesEmptyHistoryBeforeClosing",
    "shop": "RoomInTheCartUITests/RoomInTheCartUITests/testMexicanSpanishPackVerdictSeparatesCheckoutAndUnitPriceAtLargestText",
    "dinners": "RoomInTheCartUITests/TonightUITests/testFreshPantryOpensDinnerIdeasAndStepsWithoutSavingARecipe",
}


def smoke_journeys(paths):
    counts = Counter()
    for path in paths:
        if not path.startswith("ios/"):
            continue
        filename = path.rsplit("/", 1)[-1].lower()
        if "receipt" in filename or path.startswith("ios/Features/Capture/"):
            counts["receipts"] += 1
        elif path.startswith(("ios/Features/Tonight/", "ios/Features/Dinners/", "ios/Features/Cooking/")) or any(
                word in filename for word in ("dinner", "tonight", "meal", "recipe")):
            counts["dinners"] += 1
        elif path.startswith(("ios/Features/Shop/", "ios/Features/Ledger/")) or any(
                word in filename for word in ("comparison", "pack", "quote")):
            counts["shop"] += 1
        elif path.startswith(("ios/Features/Pantry/", "ios/Features/History/")) or any(
                word in filename for word in ("pantry", "stock", "history")):
            counts["stock"] += 1
    # Prefer the two areas touching the most files. Fixed order breaks ties.
    areas = sorted((area for area in SMOKE if counts[area]), key=lambda area: -counts[area])
    return [SMOKE[area] for area in (areas[:2] or ["dinners", "shop"])]


def scope_for(event_name, event):
    if event_name in {"push", "workflow_dispatch", "workflow_call"}:
        return "full"
    if event_name != "pull_request":
        raise ValueError(f"Unexpected core CI event: {event_name}")
    action = event["action"]
    draft = event["pull_request"]["draft"]
    if not isinstance(draft, bool):
        raise ValueError("Missing PR draft status")
    if action == "labeled":
        return "draft-smoke" if draft and event["label"]["name"].casefold() == "ci:smoke" else "metadata"
    if action == "edited" and not event.get("changes", {}).get("base"):
        return "metadata"
    if action not in {"opened", "synchronize", "reopened", "ready_for_review", "converted_to_draft", "edited"}:
        raise ValueError(f"Unexpected PR action: {action}")
    if (action == "ready_for_review" and draft) or (action == "converted_to_draft" and not draft):
        raise ValueError("Inconsistent PR readiness event")
    if draft:
        return "draft-smoke" if action == "opened" else "draft-linux"
    return "full"


def verify_candidate(event, live, ref, sha, checkout, merge_parents, *, draft=False, metadata=False):
    number = event["number"]
    scope = "metadata" if metadata else "draft-smoke" if draft else "full"
    if scope_for("pull_request", event) != scope or live["state"] != "open" or live["draft"] is not draft:
        raise ValueError(f"This PR no longer matches the {scope} run")
    if live["number"] != number or ref != f"refs/pull/{number}/merge":
        raise ValueError("The checked ref does not identify this PR's merge")
    if not re.fullmatch("[0-9a-f]{40}", sha) or checkout != sha:
        raise ValueError("Gate checkout differs from the tested merge SHA")
    expected = []
    for side in ("base", "head"):
        original = event["pull_request"][side]
        current = live[side]
        if (current["ref"], current["sha"], current["repo"]["full_name"]) != (
                original["ref"], original["sha"], original["repo"]["full_name"]):
            raise ValueError(f"The pull request {side} changed. A new qualification is required.")
        if not original["ref"] or not original["repo"]["full_name"] or not re.fullmatch("[0-9a-f]{40}", original["sha"]):
            raise ValueError(f"Missing pull request {side} identity")
        expected.append(original["sha"])
    if merge_parents != expected:
        raise ValueError("The tested merge must have this exact base and head as its two parents")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["scope", "smoke-plan", "verify", "verify-draft",
                                        "record-full", "verify-metadata"])
    args = parser.parse_args()
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    if args.command == "scope":
        scope = scope_for(os.environ["GITHUB_EVENT_NAME"], event)
        with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
            print(f"scope={scope}", file=output)
        print(f"Core CI selection: {scope}")
        return

    number = event["number"]
    if type(number) is not int or number <= 0:
        raise ValueError("Invalid pull request number")
    repo = os.environ["GITHUB_REPOSITORY"]
    checkout = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    # A depth-one checkout retains both parent IDs in the raw Git commit header.
    header = subprocess.check_output(["git", "cat-file", "-p", "HEAD"], text=True).split("\n\n", 1)[0]
    parents = [line.removeprefix("parent ") for line in header.splitlines() if line.startswith("parent ")]
    metadata = args.command == "verify-metadata"
    draft = args.command in ("smoke-plan", "verify-draft")

    def check_live(live):
        verify_candidate(event, live, os.environ["GITHUB_REF"], os.environ["GITHUB_SHA"], checkout,
                         parents, draft=draft, metadata=metadata)

    if args.command in ("record-full", "verify-metadata"):
        if os.environ["GITHUB_EVENT_NAME"] != "pull_request":
            raise ValueError("Qualification receipts require a pull_request event")
        if event["pull_request"]["base"]["repo"]["full_name"] != repo:
            raise ValueError("PR base repository differs from the workflow repository")
        api = GitHub(repo)
        tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], text=True).strip()
        candidate = {"pr": number, "tree": tree}
        for side in ("base", "head"):
            ref = event["pull_request"][side]
            candidate[side] = {"repo": ref["repo"]["full_name"], "ref": ref["ref"], "sha": ref["sha"]}
        if metadata:
            verify_metadata(api, candidate, check_live)
        else:
            check_live(api.json(f"pulls/{number}"))
            record_full(api, candidate, checkout, event)
            check_live(api.json(f"pulls/{number}"))
        return

    live = json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/pulls/{number}"],
                                              text=True, timeout=30))
    check_live(live)
    print(f"Verified PR #{number} at {checkout}, base {parents[0]}, head {parents[1]}")
    if args.command == "smoke-plan":
        journeys = smoke_journeys(merge_paths(".", parents[0], parents[1], checkout))
        print("Selected draft journeys:", *journeys, sep="\n")
        with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
            print("selectors=" + json.dumps(journeys, separators=(",", ":")), file=output)
            print(f"count={len(journeys)}", file=output)


if __name__ == "__main__":
    main()
