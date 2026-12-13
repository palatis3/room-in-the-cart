#!/usr/bin/env python3
"""Measure one revision's selected Actions runs using read-only API metadata."""
import argparse
from collections import defaultdict
from datetime import datetime
import json
from pathlib import Path
import re
import subprocess

from ci_feedback import GitHub

UI = re.compile(r"ios-tests \(ui-\d+, \d+\)")
STOREKIT = {"StoreKit en": ["en"], "StoreKit es": ["es"], "StoreKit en-es": ["en", "es"]}
CORE = {"ios-build", "ios-release", "ios-swift-codeql", "swift-packages", "service-postgres", "source-checks",
        "typescript (service)", "typescript (web)"}
FAILURES = {"failure", "timed_out", "startup_failure", "action_required"}


def time(value):
    if not value or value.startswith("0001-"):  # Actions' placeholder for unstarted work
        return None
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.utcoffset() is None:
        raise ValueError(f"Timestamp needs a time zone: {value}")
    return parsed


def minutes(start, end):
    if start is None or end is None or end < start:
        return None
    return round((end - start).total_seconds() / 60, 2)


def runner_family(job):
    labels = [label.lower() for label in job.get("labels", [])]
    for pattern in ("bitrise-runner-", "macos-", "xcode-", "ubuntu-", "windows-"):
        for label in labels:
            if label.startswith(pattern):
                return label
    return "unclassified"


def leaf(job):
    return job["name"].rsplit(" / ", 1)[-1]


def core_work(job):
    name = leaf(job)
    return name in CORE or name.startswith("typescript (") or UI.fullmatch(name)


def occupied_interval(job):
    """Assigned runner plus a started, non-skipped step distinguishes work from queue timestamps."""
    steps = [step for step in job.get("steps", []) if step.get("conclusion") != "skipped"
             and time(step.get("started_at"))]
    if not (job.get("runner_id") and steps):
        return None
    start = time(job.get("started_at")) or min(time(step["started_at"]) for step in steps)
    end = time(job.get("completed_at"))
    if end is None:
        end = max(time(step.get("completed_at")) or time(step["started_at"]) for step in steps)
    return (start, end) if start <= end else None


def occupancy(rows):
    families = {}
    for run, job in rows:
        if job.get("conclusion") == "skipped":
            continue
        bucket = families.setdefault(runner_family(job), {
            "runner_minutes": None, "cancelled_runner_minutes": 0, "jobs_without_measured_start": 0,
            "cancelled_jobs_without_measured_start": 0, "open_intervals": 0})
        cancelled = run.get("conclusion") == "cancelled" or job.get("conclusion") == "cancelled"
        interval = occupied_interval(job)
        if not interval:
            bucket["jobs_without_measured_start"] += 1
            bucket["cancelled_jobs_without_measured_start"] += int(cancelled)
            continue
        duration = (interval[1] - interval[0]).total_seconds() / 60
        bucket["runner_minutes"] = (bucket["runner_minutes"] or 0) + duration
        if cancelled:
            bucket["cancelled_runner_minutes"] += duration
        bucket["open_intervals"] += int(not time(job.get("completed_at")))
    for bucket in families.values():
        bucket["lower_bound"] = bool(bucket["jobs_without_measured_start"] or bucket["open_intervals"])
        for key in ("runner_minutes", "cancelled_runner_minutes"):
            if bucket[key] is not None:
                bucket[key] = round(bucket[key], 2)
        if bucket["cancelled_jobs_without_measured_start"] and not bucket["cancelled_runner_minutes"]:
            bucket["cancelled_runner_minutes"] = None
    return families


def bitrise_ui_queue(jobs):
    """Observe this run's pool activity during measured core UI waits, in wall minutes."""
    pools = defaultdict(list)
    for job in jobs:
        family = runner_family(job)
        if family.startswith("bitrise-runner-") and job.get("conclusion") != "skipped":
            pools[family].append(job)

    results = {}
    for pool, members in pools.items():
        waits = []
        active = []
        pending = 0
        complete_activity = True
        for job in members:
            interval = occupied_interval(job)
            if interval:
                active.append(interval)
            if job.get("status") == "in_progress" or (job.get("runner_id") and not interval):
                complete_activity = False
            if UI.fullmatch(leaf(job)):
                created = time(job.get("created_at"))
                if created and interval and created <= interval[0]:
                    waits.append((created, interval[0]))
                elif job.get("status") == "queued":
                    pending += 1
        if not waits and not pending:
            continue
        endpoints = sorted({point for interval in waits + active for point in interval})
        busy_wait = idle_wait = 0
        for start, end in zip(endpoints, endpoints[1:]):
            if any(a <= start < b for a, b in waits):
                if any(a <= start < b for a, b in active):
                    busy_wait += (end - start).total_seconds()
                else:
                    idle_wait += (end - start).total_seconds()
        results[pool] = {
            "measured_ui_assignments": len(waits),
            "currently_queued_ui_jobs": pending,
            "longest_assignment_wait_minutes": max((minutes(a, b) for a, b in waits), default=None),
            "wall_minutes_waiting_for_assignment": round((busy_wait + idle_wait) / 60, 2),
            "wall_minutes_waiting_without_observed_pool_work": round(idle_wait / 60, 2) if complete_activity else None,
        }
    return results


def first_failure(rows, origin):
    candidates = []
    for run, job in rows:
        is_gate = leaf(job).lower().endswith("gate")
        failed_steps = [s for s in job.get("steps", []) if s.get("conclusion") in FAILURES
                        and time(s.get("completed_at"))]
        if failed_steps:
            for step in failed_steps:
                candidates.append((is_gate, time(step["completed_at"]), job["id"], step["name"], run, job))
        elif job.get("conclusion") in FAILURES and time(job.get("completed_at")):
            candidates.append((is_gate, time(job["completed_at"]), job["id"], "", run, job))
    if not candidates:
        return None
    # Preserve a failed gate as the only signal when no underlying failure was recorded.
    is_gate, stamp, job_id, step, run, job = min(candidates, key=lambda item: item[:4])
    return {"minutes": minutes(origin, stamp), "run": run["id"], "attempt": run["run_attempt"],
            "job": job["name"], "job_id": job_id, "failed_step": step or None, "gate_only": is_gate}


def consumer_waits(run, jobs, producers):
    waits = []
    for job in jobs:
        name = leaf(job)
        if not UI.fullmatch(name) and name not in STOREKIT:
            continue
        producer = "ios-build" if UI.fullmatch(name) else "Build shared LocalStoreKit test products"
        prefix = job["name"][:-len(name)]
        source = producers.get((run["id"], prefix + producer))
        ready = time(source.get("completed_at")) if source and source.get("conclusion") == "success" else None
        if ready and source["run_attempt"] != run["run_attempt"]:
            retry = time(run.get("run_started_at"))
            ready = max(ready, retry) if retry else None
        interval = occupied_interval(job)
        start = interval[0] if interval else None
        entry = {"job": job["name"], "job_id": job["id"], "runner_pool": runner_family(job),
                 "job_created_at": job.get("created_at"), "runner_started_at": job.get("started_at") if interval else None,
                 "producer_job_id": source["id"] if source else None,
                 "ready_to_start_minutes": minutes(ready, start), "conclusion": job.get("conclusion")}
        if name in STOREKIT:
            locales = {}
            for locale in STOREKIT[name]:
                step_name = "Run Spanish StoreKit scenarios" if name == "StoreKit en-es" and locale == "es" else "Run StoreKit scenarios"
                step = next((s for s in job.get("steps", []) if s["name"] == step_name and s.get("conclusion") != "skipped"), {})
                locales[locale] = {"start_after_runner_minutes": minutes(start, time(step.get("started_at"))),
                                   "conclusion": step.get("conclusion")}
            entry["locales"] = locales
        waits.append(entry)
    return waits


def summarize(snapshot):
    attempts = sorted(snapshot["attempts"], key=lambda item: (item["run"]["id"], item["run"]["run_attempt"]))
    if not attempts:
        raise ValueError("No selected runs")
    shas = {item["run"]["head_sha"] for item in attempts}
    if len(shas) != 1:
        raise ValueError("Selected runs must share one head SHA")
    if any(item["run"].get("repository", {}).get("full_name", snapshot["repo"]).lower()
           != snapshot["repo"].lower() for item in attempts):
        raise ValueError("Selected run belongs to a different repository")
    origin = min(time(item["run"]["created_at"]) for item in attempts)
    reports, rows, producers, latest, effective, seen = [], [], {}, {}, defaultdict(dict), set()
    for item in attempts:
        run = item["run"]
        run_id, attempt = run["id"], run["run_attempt"]
        if attempt != latest.get(run_id, {}).get("run_attempt", 0) + 1:
            raise ValueError(f"Missing or duplicate attempt for run {run_id}: {attempt}")
        latest[run_id] = run
        current = []
        inherited = 0
        for job in item["jobs"]:
            if job.get("run_id", run_id) != run_id or job.get("head_sha", run["head_sha"]) != run["head_sha"]:
                raise ValueError("Job does not belong to selected run and SHA")
            prior = effective[run_id].get(job["name"])
            # A selective rerun can reissue successful jobs with new IDs and the new attempt
            # number but exactly the original runner, outcome and execution timestamps.
            same_execution = (prior and prior["run_attempt"] < attempt and time(job.get("completed_at")) and
                              all(job.get(k) == prior.get(k) for k in
                                  ("started_at", "completed_at", "runner_id", "conclusion")))
            if job.get("run_attempt", attempt) != attempt or job["id"] in seen or same_execution:
                inherited += 1
                continue
            seen.add(job["id"])
            job = dict(job, run_attempt=attempt)
            current.append(job)
            effective[run_id][job["name"]] = job
            if leaf(job) in ("ios-build", "Build shared LocalStoreKit test products"):
                producers[run_id, job["name"]] = job
        rows.extend((run, j) for j in current)
        effective_jobs = list(effective[run_id].values())
        core = [j for j in effective_jobs if core_work(j) and j.get("conclusion") != "skipped"]
        core_end = None
        has_ui = any(UI.fullmatch(leaf(j)) for j in core)
        core_names = {leaf(j) for j in effective_jobs}
        missing_core = sorted(CORE - core_names)
        if has_ui and not missing_core and all(time(j.get("completed_at")) for j in core):
            core_end = max(time(j["completed_at"]) for j in core)
        gate = next((j for j in effective_jobs if leaf(j) == "CI gate"), {})
        waits = consumer_waits(run, current, producers)
        reports.append({"run": run_id, "attempt": attempt, "workflow": run.get("name"), "event": run.get("event"),
                        "base_shas": sorted({pr["base"]["sha"] for pr in run.get("pull_requests", [])
                                            if pr.get("base", {}).get("sha")}) or None,
                        "status": run["status"], "conclusion": run.get("conclusion"),
                        "observed_jobs": len(current), "inherited_jobs": inherited,
                        "attempt_minutes": minutes(time(run.get("run_started_at") if attempt > 1 else run["created_at"]),
                                                   time(run.get("updated_at")) if run["status"] == "completed" else None),
                        "core_minutes_from_run_creation": minutes(time(run["created_at"]), core_end),
                        "ci_gate_minutes_from_run_creation": minutes(time(run["created_at"]), time(gate.get("completed_at")))
                            if gate.get("conclusion") != "skipped" else None,
                        "missing_core_jobs": missing_core if core else None,
                        "consumer_waits": waits,
                        "bitrise_ui_queue": bitrise_ui_queue(current),
                        "ui_job_metadata_present": any(UI.fullmatch(leaf(j)) for j in current),
                        "storekit_locales_with_step_metadata": sorted({locale for entry in waits
                            for locale, info in entry.get("locales", {}).items() if info["conclusion"] is not None}),
                        "runner_families": occupancy((run, j) for j in current)})
    complete = all(r["status"] == "completed" and time(r.get("updated_at")) for r in latest.values())
    return {"repo": snapshot["repo"], "head_sha": shas.pop(), "selected_runs": len(latest),
            "executed_case_receipts": "not collected by this metadata report",
            "all_selected_minutes": minutes(origin, max(time(r["updated_at"]) for r in latest.values())) if complete else None,
            "all_selected_successful": all(r.get("conclusion") == "success" for r in latest.values()) if complete else None,
            "first_useful_failure": first_failure(rows, origin), "runner_families": occupancy(rows),
            "core_runner_families": occupancy((run, j) for run, j in rows if core_work(j)),
            "attempts": reports}


def collect(github, repo, sha, ids, event):
    runs = [github.api(f"actions/runs/{run}") for run in sorted(set(ids))] if ids else [
        r for r in github.runs(sha) if r.get("event") == event]
    attempts = []
    for run in runs:
        for number in range(1, run["run_attempt"] + 1):
            path = f"actions/runs/{run['id']}/attempts/{number}"
            record = run if number == run["run_attempt"] else github.api(path)
            pages = github.api(path + "/jobs?per_page=100", pages=True)
            attempts.append({"run": record, "jobs": [job for page in pages for job in page["jobs"]]})
    return {"repo": repo, "attempts": attempts}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument("--sha", help="Full commit SHA, selects matching runs of --event")
    sources.add_argument("--run", type=int, action="append", help="Exact run ID; repeat for sibling workflows on the same head")
    sources.add_argument("--input", type=Path, help="Offline JSON with repo and attempts, each containing the REST run and jobs array")
    parser.add_argument("--repo", help="GitHub owner/repository for live queries")
    parser.add_argument("--event", default="pull_request", help="Event selected by --sha (default: pull_request)")
    parser.add_argument("--gh", default="gh", help="GitHub CLI executable")
    args = parser.parse_args()
    if args.input and args.repo:
        parser.error("Offline input already contains the repository")
    if not args.input and (not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo or "") or ".." in args.repo):
        parser.error("Live queries require --repo OWNER/REPOSITORY")
    if args.sha and not re.fullmatch(r"[0-9a-fA-F]{40}", args.sha):
        parser.error("--sha must be a full commit SHA")
    if args.run and any(i <= 0 for i in args.run):
        parser.error("--run requires positive run IDs")
    try:
        snapshot = json.loads(args.input.read_text()) if args.input else collect(
            GitHub(args.gh, args.repo, None), args.repo, args.sha and args.sha.lower(), args.run, args.event)
        print(json.dumps(summarize(snapshot), indent=2))
    except (KeyError, TypeError, ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Could not measure the selected Actions data: {error}\n")


if __name__ == "__main__":
    main()
