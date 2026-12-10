#!/usr/bin/env python3
"""Compare explicitly paired GitHub Actions runs from one repository, event and workflow."""
import argparse
import json
import math
import subprocess

from ci_feedback import GitHub
from report_ci_efficiency import collect, minutes, summarize, time


def run_metrics(snapshot, expected_id, event):
    attempts = sorted(snapshot["attempts"], key=lambda item: item["run"]["run_attempt"])
    runs = [attempt["run"] for attempt in attempts]
    if not runs or any(run["id"] != expected_id or run["event"] != event for run in runs):
        raise ValueError(f"Run {expected_id} does not match the selected event {event}")
    first, latest = runs[0], runs[-1]
    report = summarize(snapshot)  # Reuses selective-rerun deduplication and runner occupancy.
    origin = time(first["created_at"])
    green = next((run for run in runs if run["status"] == "completed" and run["conclusion"] == "success"), None)
    families = report["runner_families"].values()
    measured = [family["runner_minutes"] for family in families if family["runner_minutes"] is not None]
    return {
        "id": expected_id, "workflow_id": first["workflow_id"], "name": first["name"],
        "head_sha": first["head_sha"], "url": first["html_url"],
        "status": latest["status"], "conclusion": latest.get("conclusion"), "retries": len(runs) - 1,
        "attempts": [{"number": run["run_attempt"], "status": run["status"], "conclusion": run.get("conclusion")}
                     for run in runs],
        "first_attempt_minutes": report["attempts"][0]["attempt_minutes"],
        "time_to_green_minutes": minutes(origin, time(green["updated_at"])) if green else None,
        "runner_minutes": round(sum(measured), 2) if measured else None,
        "runner_minutes_incomplete": (not measured or latest["status"] != "completed"
                                      or any(family["lower_bound"] for family in families)),
    }


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    lo = math.floor(position)
    return round(ordered[lo] + (position - lo) * (ordered[math.ceil(position)] - ordered[lo]), 2)


def comparison(pairs, metric):
    values = []
    for pair in pairs:
        before, after = pair["before"], pair["after"]
        if metric == "runner_minutes" and (before["runner_minutes_incomplete"] or after["runner_minutes_incomplete"]):
            continue
        if before[metric] is not None and after[metric] is not None:
            values.append((before[metric], after[metric]))
    result = {"matched_pairs": len(values), "total_pairs": len(pairs)}
    for name, fraction in (("p50", 0.50), ("p90", 0.90)):
        before = percentile([old for old, _ in values], fraction)
        after = percentile([new for _, new in values], fraction)
        change = round(100 * (after - before) / before, 2) if before else None
        result[name] = {"before": before, "after": after, "change_percent": change}
    return result


def compare(github, repo, event, before, after):
    ids = before + after
    if not before or len(before) != len(after) or len(set(ids)) != len(ids) or any(run <= 0 for run in ids):
        raise ValueError("Supply equally many before and after IDs, all positive and distinct")
    records = {}
    for run_id in ids:
        snapshot = collect(github, repo, None, [run_id], event)
        records[run_id] = run_metrics(snapshot, run_id, event)
    if len({record["workflow_id"] for record in records.values()}) != 1:
        raise ValueError("All paired runs must belong to the same workflow")
    pairs = [{"before": records[old], "after": records[new]} for old, new in zip(before, after)]
    metrics = ("first_attempt_minutes", "time_to_green_minutes", "runner_minutes")
    return {"repo": repo, "event": event, "pairs": pairs,
            "summary": {metric: comparison(pairs, metric) for metric in metrics}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="OWNER/REPO")
    parser.add_argument("--event", required=True, help="For example, pull_request or push")
    parser.add_argument("--before", nargs="+", type=int, required=True, metavar="RUN_ID")
    parser.add_argument("--after", nargs="+", type=int, required=True, metavar="RUN_ID",
                        help="Match the order of --before")
    parser.add_argument("--gh", default="gh", help="Path to the authenticated gh executable")
    args = parser.parse_args()
    try:
        result = compare(GitHub(args.gh, args.repo, None), args.repo, args.event, args.before, args.after)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
