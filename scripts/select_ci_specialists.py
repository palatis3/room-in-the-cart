"""Select the specialist checks required for the exact GitHub pull request merge tree."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess


RULES = Path(__file__).with_name("ci_specialist_paths.json")
FAMILIES = ("deep", "fixtures")
# These files drive the ordinary test matrix or local replays. The specialist
# fixture build and its consumers do not read them. All other scripts still qualify.
CORE_ONLY_SCRIPTS = {
    "scripts/run_local_ios_journeys.py", "scripts/test_run_local_ios_journeys.py",
    "scripts/select_ios_core_work.py", "scripts/test_select_ios_core_work.py",
    "scripts/test_ci_joint_schedule.py",
}


def load_rules(path=RULES):
    rules = json.loads(Path(path).read_text())
    if not isinstance(rules, dict) or set(rules) != set(FAMILIES):
        raise ValueError("Expected the deep and fixtures path lists")
    for family, patterns in rules.items():
        if not isinstance(patterns, list) or not patterns:
            raise ValueError(f"Missing paths for {family}")
        for pattern in patterns:
            if not isinstance(pattern, str):
                raise ValueError(f"Invalid path rule in {family}")
            literal = pattern.removesuffix("/**")
            if (not literal or any(part in ("", ".", "..") for part in literal.split("/"))
                    or any(c in literal for c in "*?![]+\\")):
                raise ValueError(f"Expected a literal path or directory prefix in {family}: {pattern!r}")
    return rules


def selected_workflows(paths, rules):
    """Match the repository's literal rules and trailing directory prefixes."""
    paths = tuple(paths)
    return {
        family: any(path.startswith(pattern[:-2]) if pattern.endswith("/**") else path == pattern
                    for pattern in patterns for path in paths
                    if family != "fixtures" or path not in CORE_ONLY_SCRIPTS)
        for family, patterns in rules.items()
    }


def merge_paths(repo, base, head, merge):
    if not all(re.fullmatch(r"[0-9a-f]{40}", oid) for oid in (base, head, merge)):
        raise ValueError("Expected full GitHub merge, base, and head commit IDs")

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo)

    if (git("rev-parse", "HEAD").decode().strip() != merge
            or git("show", "-s", "--format=%P", merge).decode().split() != [base, head]):
        raise ValueError("Checked-out merge tree does not match this PR base and head")
    # Include both paths of a rename. NUL separation preserves spaces, newlines and
    # unusual names, and local Git sees every path even in unusually large changes.
    raw = git("diff", "--name-only", "--no-renames", "-z", base, merge, "--")
    return [os.fsdecode(name) for name in raw.split(b"\0") if name]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("base", "head", "merge"):
        parser.add_argument("--" + arg, required=True)
    args = parser.parse_args()
    try:
        selected = selected_workflows(merge_paths(".", args.base, args.head, args.merge), load_rules())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot certify PR specialist selection: {error}\n")
    for name, required in selected.items():
        print(f"{name}={str(required).lower()}")


if __name__ == "__main__":
    main()
