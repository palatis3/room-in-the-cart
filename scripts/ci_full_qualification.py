"""Record and verify immutable full PR gate receipts for metadata-only CI runs."""
import hashlib
from http.client import HTTPException
from io import BytesIO
import json
import os
from pathlib import Path
import re
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
from zipfile import ZipFile

RECEIPT = Path(".build/ci-full-qualification.json")
ZIP_LIMIT = 16 * 1024


def full_title(number):
    return f"Build and test · full suite (PR #{number})"


class GitHub:
    def __init__(self, repo):
        self.base = f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}/repos/{repo}/"

    def read(self, path, limit):
        request = Request(self.base + path, headers={"Accept": "application/vnd.github+json"})
        # Actions redirects artifact downloads to a signed storage URL.
        request.add_unredirected_header("Authorization", "Bearer " + os.environ["GH_TOKEN"])
        for attempt in range(3):
            try:
                with urlopen(request, timeout=30) as response:
                    data = response.read(limit + 1)
                break
            except HTTPError as error:
                summary = f"HTTP {error.code}"
                transient = error.code == 429 or 500 <= error.code < 600
                error.close()
            except (OSError, URLError, HTTPException):
                summary, transient = "transport error", True
            if not transient or attempt == 2:
                # A redirect URL in the original error can contain signed credentials.
                raise RuntimeError(f"GitHub read failed ({summary})") from None
            time.sleep(2 ** attempt)
        if len(data) > limit:
            raise ValueError("GitHub response exceeds the size limit")
        return data

    def json(self, path):
        return json.loads(self.read(path, 8 * 1024 * 1024))


def pages(api, path, key=None, *, size=100):
    separator = "&" if "?" in path else "?"
    for page in range(1, 11):
        data = api.json(f"{path}{separator}per_page={size}&page={page}")
        rows = data[key] if key else data
        yield from rows
        if len(rows) < size or (key and page * size >= data["total_count"]):
            return
    raise ValueError("GitHub history exceeds the qualification lookup limit")


def lifecycle(api, number):
    # GitHub stores these PR transitions as issue events. Ordinary body edits and
    # labels leave the latest transition unchanged, including across workflow reruns.
    changes = {"convert_to_draft", "ready_for_review", "reopened", "closed", "base_ref_changed"}
    events = sorted((row for row in pages(api, f"issues/{number}/events") if row["event"] in changes),
                    key=lambda row: (row["created_at"], row["id"]))
    if not events:
        return None
    last = events[-1]
    if last["event"] in ("convert_to_draft", "closed"):
        raise ValueError("Latest PR transition is draft or closed")
    return {"id": last["id"], "event": last["event"], "time": last["created_at"],
            "same_second": len(events) > 1 and events[-2]["created_at"] == last["created_at"]}


def positive_id(value):
    if type(value) is not int or value <= 0:
        raise ValueError("Invalid workflow or artifact identifier")
    return value


def record_full(api, candidate, merge, event):
    run_id = positive_id(int(os.environ["GITHUB_RUN_ID"]))
    attempt = positive_id(int(os.environ["GITHUB_RUN_ATTEMPT"]))
    run = api.json(f"actions/runs/{run_id}")
    if (run["id"], run["run_attempt"], run["event"], run["path"], run["head_sha"], run["display_title"]) != (
            run_id, attempt, "pull_request", ".github/workflows/ci.yml", candidate["head"]["sha"],
            full_title(candidate["pr"])):
        raise ValueError("The current full workflow run differs from the PR event")
    cycle = lifecycle(api, candidate["pr"])
    if cycle:
        # A rerun retains its original webhook. A full run from before a new
        # readiness cycle cannot issue a receipt for the later cycle.
        origin = run["created_at"]
        trigger = {"ready_for_review": "ready_for_review", "reopened": "reopened",
                   "base_ref_changed": "edited"}[cycle["event"]]
        # A lifecycle webhook can reach Actions after a second draft/ready transition.
        # A synchronize webhook can retain an older PR updated_at even for a new push.
        observed = origin if event["action"] == "synchronize" else event["pull_request"]["updated_at"]
        event_start = min(origin, observed)
        if event_start < cycle["time"] or (event_start == cycle["time"] and
                (cycle["same_second"] or event["action"] != trigger)):
            raise ValueError("The full run's original PR event predates or ambiguously overlaps the current PR cycle")
    receipt = {"version": 1, "candidate": candidate, "cycle": cycle, "merge": merge,
               "run_id": run_id, "attempt": attempt}
    RECEIPT.parent.mkdir(parents=True, exist_ok=True)
    RECEIPT.write_text(json.dumps(receipt, sort_keys=True) + "\n")
    print(f"Recorded full qualification for PR #{candidate['pr']} at {merge}")


def latest_full(api, candidate):
    head = candidate["head"]
    path = f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head['sha']}"
    eligible = []
    for run in pages(api, path, "workflow_runs"):
        if (run["path"] != ".github/workflows/ci.yml" or run["display_title"] != full_title(candidate["pr"]) or
                run["event"] != "pull_request" or run["head_sha"] != head["sha"] or
                run["head_branch"] != head["ref"] or
                (run["head_repository"] or {}).get("full_name") != head["repo"] or
                run["repository"]["full_name"] != candidate["base"]["repo"]):
            continue
        # Fork runs can omit PR links. The canonical title still identifies the
        # full run when multiple PRs share a fork branch and head SHA.
        if run["pull_requests"] and not any(pr["number"] == candidate["pr"] for pr in run["pull_requests"]):
            continue
        eligible.append(run)
    return max(eligible, key=lambda run: positive_id(run["run_number"]), default=None)


def verify_receipt(api, run, candidate, cycle):
    run_id, attempt = positive_id(run["id"]), positive_id(run["run_attempt"])
    jobs = pages(api, f"actions/runs/{run_id}/attempts/{attempt}/jobs", "jobs", size=15)
    gates = [job for job in jobs if job["name"] == "CI gate"]
    if len(gates) != 1:
        raise ValueError("The full attempt has no unique CI gate")
    gate = gates[0]
    if (gate["run_id"], gate["run_attempt"], gate["status"], gate["conclusion"]) != (
            run_id, attempt, "completed", "success"):
        raise ValueError("The producing CI gate did not succeed in the current attempt")
    for name in ("Record full PR qualification", "Upload full PR qualification"):
        outcomes = [step["conclusion"] for step in gate["steps"] if step["name"] == name]
        if outcomes != ["success"]:
            raise ValueError(f"The full CI gate did not complete {name!r}")

    name = f"ci-full-qualification-{run_id}-{attempt}"
    artifacts = api.json(f"actions/runs/{run_id}/artifacts?name={name}&per_page=2")
    if artifacts["total_count"] != 1 or len(artifacts["artifacts"]) != 1:
        raise ValueError(f"Missing unique full qualification artifact {name}")
    artifact = artifacts["artifacts"][0]
    if artifact["name"] != name or artifact["expired"] is not False or not 0 < artifact["size_in_bytes"] <= ZIP_LIMIT:
        raise ValueError("Full qualification artifact is expired or invalid")
    archive = api.read(f"actions/artifacts/{positive_id(artifact['id'])}/zip", ZIP_LIMIT)
    if artifact["digest"] != "sha256:" + hashlib.sha256(archive).hexdigest():
        raise ValueError("Full qualification artifact digest does not match")
    with ZipFile(BytesIO(archive)) as zipped:
        entries = zipped.infolist()
        if len(entries) != 1 or entries[0].filename != RECEIPT.name or not 0 < entries[0].file_size <= ZIP_LIMIT:
            raise ValueError("Unexpected full qualification ZIP contents")
        receipt = json.loads(zipped.read(entries[0]))
    if (receipt["version"] != 1 or receipt["candidate"] != candidate or receipt["cycle"] != cycle or
            receipt["run_id"] != run_id or receipt["attempt"] != attempt or
            not re.fullmatch("[0-9a-f]{40}", receipt["merge"])):
        raise ValueError("Full qualification receipt differs from the current PR candidate, cycle or run attempt")


def verify_metadata(api, candidate, check_live, *, now=time.monotonic, sleep=time.sleep):
    start = now()
    while now() - start < 180 * 60:
        check_live(api.json(f"pulls/{candidate['pr']}"))
        run = latest_full(api, candidate)
        if run and run["status"] == "completed":
            try:
                if run["conclusion"] != "success":
                    raise ValueError(f"Latest full run {run['id']} concluded {run['conclusion']}")
                cycle = lifecycle(api, candidate["pr"])
                verify_receipt(api, run, candidate, cycle)
            except ValueError:
                # A new full run and a metadata event may arrive together.
                if now() - start >= 90:
                    raise
            else:
                latest = latest_full(api, candidate)
                if latest and all(latest[k] == run[k] for k in ("id", "run_attempt", "status", "conclusion")):
                    if cycle == lifecycle(api, candidate["pr"]):
                        check_live(api.json(f"pulls/{candidate['pr']}"))
                        print(f"Verified full run {run['id']} attempt {run['run_attempt']} for PR #{candidate['pr']}")
                        return
        elif not run and now() - start >= 90:
            raise ValueError("No full pull_request run found for this candidate")
        elif run and run["status"] not in ("queued", "waiting", "pending", "requested", "in_progress"):
            raise ValueError(f"Unexpected full workflow status: {run['status']}")
        print("Waiting for full qualification", run["id"] if run else "to appear", flush=True)
        sleep(30 if now() - start < 90 else 60)
    raise ValueError("Timed out waiting for the current full qualification")
