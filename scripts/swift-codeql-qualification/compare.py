"""Compare a manual ARM scan with the already-completed, protected Intel CI scan."""
import collections
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path
from urllib.parse import unquote

INIT = "Initialize Swift security analysis"
BUILD = "Compile Release Swift sources for CodeQL"
ANALYZE = "Analyze Swift security findings"
SWIFT = "Apple Swift version 6.2.4 (swiftlang-6.2.4.1.4 clang-1700.6.4.2)"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def save(path, data):
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def instant(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))


def api(endpoint, pages=False):
    args = ["gh", "api", endpoint]
    if pages:
        args += ["--paginate", "--slurp"]
    return json.loads(subprocess.check_output(args))


def one(values, name):
    rows = [row for row in values if row["name"] == name]
    require(len(rows) == 1, f"Expected one {name}")
    return rows[0]


def baseline_job(run, jobs, repo, branch, sha):
    require(run["repository"]["full_name"] == repo and run["head_repository"]["full_name"] == repo
            and run["path"] == ".github/workflows/ci.yml" and run["event"] == "push"
            and run["head_branch"] == branch and run["head_sha"] == sha
            and run["status"] == "completed" and run["conclusion"] == "success",
            "Intel baseline must be a successful same-commit default-branch CI push")
    job = one(jobs, "ios-swift-codeql")
    require(job["run_id"] == run["id"] and job["head_sha"] == sha and job["conclusion"] == "success"
            and job["labels"] == ["macos-15-intel"],
            "Expected the successful protected Intel job")
    steps = [one(job["steps"], name) for name in (INIT, BUILD, ANALYZE)]
    require(all(s["conclusion"] == "success" for s in steps), "Incomplete Intel security scan")
    times = {}
    for key, step in zip(("init", "build", "analyze"), steps):
        times[key] = int((instant(step["completed_at"]) - instant(step["started_at"])).total_seconds())
    times["scan"] = int((instant(steps[-1]["completed_at"]) - instant(steps[0]["started_at"])).total_seconds())
    return job, times


def intel_execution(run, repo, branch, sha):
    endpoint = f"repos/{repo}/actions/runs/{run['id']}"
    attempt = run["run_attempt"]

    def read_job(attempt_number):
        pages = api(f"{endpoint}/attempts/{attempt_number}/jobs?per_page=100", pages=True)
        job, times = baseline_job(run, [row for page in pages for row in page["jobs"]], repo, branch, sha)
        require(job["run_attempt"] == attempt_number, "Unexpected Intel job attempt")
        return job, times

    job, times = read_job(attempt)
    started = instant(job["started_at"])
    execution = run
    # Selective retries copy successful jobs with new job IDs and attempt numbers,
    # but preserve the timestamps of the original execution and its artifacts.
    while started < instant(execution["run_started_at"]):
        attempt -= 1
        require(attempt >= 1, "Intel job started before the first workflow attempt")
        execution = api(f"{endpoint}/attempts/{attempt}")
        require((execution["id"], execution["head_sha"], execution["run_attempt"]) == (run["id"], sha, attempt),
                "Unexpected Intel workflow attempt")
    require(instant(job["completed_at"]) <= instant(execution["updated_at"]), "Intel job ended outside its attempt")
    if attempt != run["run_attempt"]:
        original, original_times = read_job(attempt)
        require((original["started_at"], original["completed_at"], original_times)
                == (job["started_at"], job["completed_at"], times), "Intel job execution changed between attempts")
        job = original
    return job, times


def during_job(artifact, job):
    return instant(job["started_at"]) <= instant(artifact["created_at"]) <= instant(job["completed_at"])


def intel_artifacts(rows, run, job):
    names = ("debug-artifacts", f"iphone-swift-codeql-build-logs-{job['run_attempt']}")
    candidates = [row for row in rows if row["name"] in names and during_job(row, job)]
    selected = [one(candidates, name) for name in names]
    for artifact in selected:
        source = artifact["workflow_run"]
        require(not artifact["expired"] and source["id"] == run["id"] and source["head_sha"] == run["head_sha"]
                and source["head_branch"] == run["head_branch"] and source["repository_id"] == run["repository"]["id"]
                and source["head_repository_id"] == run["head_repository"]["id"],
                "Intel artifact expired or belongs to another workflow run")
    return selected


def extractor_modules(lines):
    modules = set()
    for line in lines:
        if b"[extractor/main] calling extractor with arguments " not in line:
            continue
        if not re.search(rb'\s-target arm64-apple-ios[\d.]+(?:\s|")', line):
            continue
        match = re.search(rb'\s-module-name (\w+)(?:\s|")', line)
        if match:
            modules.add(match[1].decode("ascii"))
    return modules


def get_artifact(prefix, artifact, job, directory, files):
    require(not artifact["expired"] and during_job(artifact, job),
            "Intel artifact expired or belongs to another job attempt")
    expected = artifact.get("digest", "")
    require(re.fullmatch(r"sha256:[a-f0-9]{64}", expected), "Missing immutable Intel artifact digest")
    archive = directory / "download.zip"
    with archive.open("wb") as out:
        subprocess.run(["gh", "api", f"{prefix}/actions/artifacts/{artifact['id']}/zip"], stdout=out, check=True)
    hasher = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(chunk)
    require(expected == "sha256:" + hasher.hexdigest(), "Downloaded Intel artifact digest does not match GitHub")
    with zipfile.ZipFile(archive) as zipped:
        for filename in files:
            entries = [p for p in zipped.infolist() if p.filename == filename]
            require(len(entries) == 1, f"Intel artifact has no unique {filename}")
            with zipped.open(entries[0]) as src, (directory / filename).open("wb") as target:
                shutil.copyfileobj(src, target)
        if artifact["name"] == "debug-artifacts":
            traced = set()
            for entry in zipped.infolist():
                if re.fullmatch(r"swift/log/swift/extractor/[\w.-]+\.log", entry.filename):
                    with zipped.open(entry) as log:
                        traced.update(extractor_modules(log))
            save(directory / "traced-modules.json", sorted(traced))
    archive.unlink()
    return {"id": artifact["id"], "digest": expected}


def database_metadata(text, sha):
    def field(key):
        matches = re.findall(rf"^\s*{key}:\s*(\S+)\s*$", text, re.M)
        require(len(matches) == 1, f"Missing or ambiguous Swift database field {key}")
        return matches[0]
    require(field("primaryLanguage") == "swift" and field("buildMode") == "manual" and field("finalised") == "true"
            and field("sha") == sha, "Database is not a finalized traced Swift database for this commit")
    version = field("cliVersion")
    require(re.fullmatch(r"2\.\d+\.\d+", version), "Unsupported CodeQL bundle version")
    return version


def baseline(tmp, evidence):
    env = os.environ
    run_id = env["INTEL_RUN"]
    require(re.fullmatch(r"[1-9][0-9]{0,19}", run_id), "Invalid Actions run ID")
    repo, sha = env["GITHUB_REPOSITORY"], env["GITHUB_SHA"]
    prefix = f"repos/{repo}"
    run = api(f"{prefix}/actions/runs/{run_id}")
    require(run["id"] == int(run_id), "Unexpected Intel workflow run")
    job, times = intel_execution(run, repo, env["DEFAULT_BRANCH"], sha)
    pages = api(f"{prefix}/actions/runs/{run_id}/artifacts?per_page=100", pages=True)
    rows = [a for page in pages for a in page["artifacts"]]
    directory = tmp / "swift-intel"
    artifacts = {}
    debug, logs = intel_artifacts(rows, run, job)
    artifacts[debug["name"]] = get_artifact(prefix, debug, job, directory, ["swift.sarif", "db-swift.zip"])
    artifacts[logs["name"]] = get_artifact(prefix, logs, job, directory,
                                          ["SwiftCodeQLBuild.log", "SwiftCodeQLSettings.log", "SwiftCodeQLToolchain.log"])
    with zipfile.ZipFile(directory / "db-swift.zip") as archive:
        version = database_metadata(archive.read("db-swift/codeql-database.yml").decode(), sha)
    toolchain = (directory / "SwiftCodeQLToolchain.log").read_text().splitlines()
    require(toolchain[:4] == ["x86_64", "Xcode 26.3", "Build version 17C529", SWIFT], "Wrong Intel toolchain")
    save(evidence / "baseline.json", {"commit": sha, "run": run["html_url"], "attempt": run["run_attempt"],
         "producerAttempt": job["run_attempt"], "job": job["html_url"],
         "timesSeconds": times, "artifacts": artifacts, "cliVersion": version, "toolchain": toolchain})
    with Path(env["GITHUB_OUTPUT"]).open("a") as out:
        print(f"bundle=https://github.com/github/codeql-action/releases/download/codeql-bundle-v{version}/codeql-bundle-osx64.tar.gz", file=out)


def production_files(paths):
    groups = collections.defaultdict(set)
    for path in paths:
        if not path.endswith(".swift"):
            continue
        parts = path.split("/")
        if parts[:2] in (["ios", "App"], ["ios", "Features"]):
            module = "RoomInTheCart"
        elif parts[:2] == ["ios", "Extensions"]:
            module = {"Share": "RoomInTheCartShare", "Widget": "RoomInTheCartWidget"}[parts[2]]
        elif parts[:2] == ["ios", "Packages"] and len(parts) >= 6 and parts[3] == "Sources":
            module = parts[4]
        else:
            continue
        groups[module].add(path)
    required = {"RoomInTheCart", "RoomInTheCartShare", "RoomInTheCartWidget", "CoreDomain", "DeviceSurfaces",
                "HouseholdClient", "LocalStore", "RecordArchive"}
    require(required <= groups.keys(), "Incomplete tracked production source inventory")
    return groups


def location(loc):
    physical = loc["physicalLocation"]
    artifact = physical["artifactLocation"]
    return [unquote(artifact["uri"]), physical.get("region", {})]


def summarize(sarif, build, groups, traced):
    require(sarif["version"] == "2.1.0" and len(sarif["runs"]) == 1, "Invalid Swift SARIF")
    run = sarif["runs"][0]
    require(run["tool"]["driver"]["name"] == "CodeQL" and len(run["invocations"]) == 1
            and run["invocations"][0]["executionSuccessful"] is True, "CodeQL analysis did not complete")
    config = run["properties"]["codeqlConfigSummary"]
    require(config.get("disableDefaultQueries") is False, "Default query suite unavailable")
    packs = {pack["name"]: {"version": pack["semanticVersion"], "rules": sorted(rule["id"] for rule in pack["rules"])}
             for pack in run["tool"]["extensions"]}
    require(bool(packs.get("codeql/swift-queries", {}).get("rules")), "Missing executed Swift query pack")
    compiled = set(re.findall(r"/swiftc\s+-module-name ([\w]+)\s", build))
    require("** BUILD SUCCEEDED **" in build and set(groups) <= compiled, "Production module compilation incomplete")
    require(set(groups) <= set(traced), "Missing Swift extractor invocation for production modules: "
            + ", ".join(sorted(set(groups) - set(traced))))
    extracted = set()
    errors = []
    for note in run["invocations"][0].get("toolExecutionNotifications", []):
        kind = note.get("descriptor", {}).get("id")
        if kind == "swift/diagnostics/successfully-extracted-files":
            extracted.update(location(loc)[0] for loc in note.get("locations", []))
        elif kind == "swift/diagnostics/extraction-errors":
            message = re.sub(r"/[^\s]+?/ios/", "ios/", note["message"]["text"])
            errors.append(digest([note.get("level"), [location(loc) for loc in note.get("locations", [])], message]))
    coverage = {}
    for module, paths in sorted(groups.items()):
        missing = sorted(paths - extracted)
        require(not missing, f"{module}: {len(missing)} tracked production Swift files lack successful extraction: {missing[:4]}")
        coverage[module] = {"extractorInvocation": True, "files": len(paths), "sha256": digest(sorted(paths))}
    findings = []
    for result in run["results"]:
        finding = [result["ruleId"], result.get("level"), result.get("kind"), result["message"]["text"],
                   [location(loc) for loc in result["locations"]], result.get("suppressions", [])]
        findings.append(digest(finding))
    return {"cliVersion": run["tool"]["driver"]["semanticVersion"], "packs": packs, "configuration": config,
            "production": coverage, "findingFingerprints": sorted(findings), "extractionDiagnosticFingerprints": sorted(errors)}


def compare(tmp, evidence):
    sha = os.environ["GITHUB_SHA"]
    base = json.loads((evidence / "baseline.json").read_text())
    arm_version = database_metadata((tmp / "swift-arm-db/swift/codeql-database.yml").read_text(), sha)
    require(arm_version == base["cliVersion"], "Different CodeQL database versions")
    paths = subprocess.check_output(["git", "ls-files", "-z"], text=True).split("\0")
    groups = production_files(paths)
    intel = tmp / "swift-intel"
    require(json.loads((intel / "SwiftCodeQLSettings.log").read_text()) == json.loads(Path(".build/SwiftCodeQLSettings.log").read_text()),
            "Build settings differ from Intel")
    results = {}
    arm_modules = set()
    for entry in (tmp / "swift-arm-db/swift/log/swift/extractor").glob("*.log"):
        with entry.open("rb") as log:
            arm_modules.update(extractor_modules(log))
    for name, sarif, log, traced in [
        ("intel", intel / "swift.sarif", intel / "SwiftCodeQLBuild.log", json.loads((intel / "traced-modules.json").read_text())),
        ("arm", tmp / "swift-arm-sarif/swift.sarif", Path(".build/SwiftCodeQLBuild.log"), arm_modules),
    ]:
        results[name] = summarize(json.loads(sarif.read_text()), log.read_text(), groups, traced)
        require(results[name]["cliVersion"] == arm_version, "SARIF and database CLI versions differ")
    marks = [int((tmp / f"swift-{p}").read_text()) for p in ("scan-start", "compile-start", "analyze-start", "scan-end")]
    require(marks == sorted(marks), "Invalid scan timing")
    times = dict(zip(("init", "build", "analyze"), [b - a for a, b in zip(marks, marks[1:])]))
    times["scan"] = marks[-1] - marks[0]
    different = [k for k in results["intel"] if results["intel"][k] != results["arm"][k]]
    save(evidence / "comparison.json", {"commit": sha, "sameResult": not different, "differences": different,
         "intelSeconds": base["timesSeconds"], "armSeconds": times, "results": results})
    with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as out:
        print(f"Same-commit Release scan for `{sha}`\n\n|Stage|Intel seconds|Apple Silicon seconds|\n|---|---:|---:|", file=out)
        for k in ("init", "build", "analyze", "scan"):
            print(f"|{k}|{base['timesSeconds'][k]}|{times[k]}|", file=out)
        print(f"\n{sum(map(len, groups.values()))} production files across {len(groups)} modules. "
              f"Differing fields: {', '.join(different) or 'none'}.", file=out)
    require(not different, "Intel and Apple Silicon evidence differs: " + ", ".join(different))


if __name__ == "__main__":
    temp = Path(os.environ["RUNNER_TEMP"])
    evidence = temp / "swift-qualification-evidence"
    stage = sys.argv[1]
    try:
        {"baseline": baseline, "compare": compare}[stage](temp, evidence)
    except (ValueError, KeyError, OSError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        save(evidence / "failure.json", {"stage": stage, "error": str(error)})
        sys.exit(f"{stage} failed: {error}")
