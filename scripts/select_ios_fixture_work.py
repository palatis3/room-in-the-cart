#!/usr/bin/env python3
"""Select an explicit manual fixture group without narrowing PR/release coverage."""
import argparse
import json
import os
from pathlib import Path

from plan_ios_fixture_tests import matrix

# Neither shard contains private Records artifacts or journeys that require
# separate runners. The two layouts always use the same contributor binary.
PAIR = ("SharedFallbackUITests", "SharedDeliveryUITests-stock-and-purchase")


def select_work(event, requested_shard, full_matrix, layout="standard"):
    rows = full_matrix["include"]
    if not isinstance(requested_shard, str):
        raise ValueError("Fixture shard must be a string")
    if layout not in ("standard", "pair-control", "pair-shared"):
        raise ValueError("Unknown fixture layout")
    if layout != "standard":
        if event != "workflow_dispatch" or requested_shard:
            raise ValueError("A pair comparison requires manual dispatch with a blank shard selection")
        pair = [row for row in rows if row["shard"] in PAIR]
        if len(pair) != 2 or {row["shard"] for row in pair} != set(PAIR) or any(
                row["profile"] != "contributor" for row in pair):
            raise ValueError("Both reviewed contributor groups must be present exactly once")
        by_name = {row["shard"]: row for row in pair}
        first = by_name[PAIR[0]]
        # Hold the admission lane and simulator policy constant across both arms.
        lane = {key: first[key] for key in ("provider", "pool_slot", "macos_slot") if key in first}
        selected = [{**by_name[name], **lane, "fresh_simulator": True} for name in PAIR]
        if layout == "pair-shared":
            selected = [{**selected[0], "paired_shard": PAIR[1]}]
    elif requested_shard:
        if event != "workflow_dispatch":
            raise ValueError("Only an explicit manual dispatch may select a fixture group")
        names = [name.strip(" ") for name in requested_shard.split(",")]
        requested = set(names)
        if "" in requested or len(requested) != len(names):
            raise ValueError("Specify each requested fixture group exactly once")
        selected = [row for row in rows if row["shard"] in requested]
        if len(selected) != len(requested) or {row["shard"] for row in selected} != requested:
            raise ValueError("Unknown or ambiguous fixture group; use exact planner shard names")
    else:
        selected = rows
    if not selected:
        raise ValueError("Fixture selection must not be empty")
    profiles = {row["profile"] for row in selected}
    if not profiles <= {"contributor", "dinner"}:
        raise ValueError("Unknown fixture build profile")
    return {
        "matrix": {"include": selected},
        # Partition existing rows: preserve their original identities and slots.
        "contributor_matrix": {"include": [row for row in selected if row["profile"] == "contributor"]},
        "dinner_matrix": {"include": [row for row in selected if row["profile"] == "dinner"]},
        "build_contributor": "contributor" in profiles,
        "build_dinner": "dinner" in profiles,
        "scope": layout if layout != "standard" else ("targeted diagnostic" if requested_shard else "full fixture suite"),
    }


def check_job_results(jobs, expected_work):
    """An independent profile failure or unexpected skip must fail the suite."""
    plan = jobs["fixture-plan"]
    if plan["result"] != "success":
        raise ValueError("Fixture planning did not succeed")
    for profile in ("contributor", "dinner"):
        selected = str(expected_work[f"build_{profile}"]).lower()
        if plan["outputs"].get(f"build_{profile}") != selected:
            raise ValueError(f"The selected {profile} profile differs from this workflow request")
        key = f"{profile}_matrix"
        if json.loads(plan["outputs"].get(key, "null")) != expected_work[key]:
            raise ValueError(f"The published {profile} matrix differs from this workflow request")
        expected = "success" if selected == "true" else "skipped"
        for name in (f"build-{profile}", f"{profile}-tests"):
            if jobs[name]["result"] != expected:
                raise ValueError(f"{name} must be {expected}, got {jobs[name]['result']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--github-output", type=Path)
    parser.add_argument("--check-results", action="store_true")
    args = parser.parse_args()
    try:
        # matrix() validates the entire source inventory before any filtering.
        full_matrix = matrix(
            github_mac_only=os.environ.get("RITC_GITHUB_MAC_ONLY") == "true",
            a3_enabled=os.environ.get("RITC_BITRISE_A3_ENABLED") == "true")
        work = select_work(os.environ.get("GITHUB_EVENT_NAME", ""),
                           os.environ.get("REQUESTED_FIXTURE_SHARD", ""), full_matrix,
                           os.environ.get("FIXTURE_LAYOUT", "standard"))
        if args.check_results:
            check_job_results(json.loads(os.environ["JOB_RESULTS"]), work)
            print(f"Every selected fixture build and test job passed ({work['scope']}).")
            return
    except (ValueError, OSError, KeyError, TypeError) as error:
        parser.exit(1, f"Cannot select fixture work: {error}\n")
    if args.github_output:
        with args.github_output.open("a", encoding="utf-8") as output:
            for key in ("matrix", "contributor_matrix", "dinner_matrix"):
                output.write(key + "=" + json.dumps(work[key], separators=(",", ":")) + "\n")
            for key in ("build_contributor", "build_dinner"):
                output.write(f"{key}={str(work[key]).lower()}\n")
    print(json.dumps(work, indent=2))


if __name__ == "__main__":
    main()
