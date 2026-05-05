#!/usr/bin/env python3
import calendar
import json
import re
import sys
from datetime import datetime, UTC
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import urlopen


KERNEL_REPO = "chromiumos/third_party/kernel"
GERRIT_URL = "https://chromium-review.googlesource.com"
GITILES_URL = "https://chromium.googlesource.com"


def fetch_json(url):
    with urlopen(url, timeout=30) as response:
        data = response.read().decode("utf-8")

    if data.startswith(")]}'"):
        data = data.split("\n", 1)[1]

    return json.loads(data)


def parse_output(path):
    entries = []
    current_name = None

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()

        if not line:
            current_name = None
            continue

        if line.endswith(":") and current_name is None:
            current_name = line[:-1]
            continue

        if current_name is not None:
            entries.append((current_name, line))
            current_name = None

    return entries


def parse_kernel_version(kernel_string):
    match = re.search(r"Linux version\s+(\S+)", kernel_string)
    if not match:
        return None

    return match.group(1)


def parse_commit_prefix(kernel_version):
    if not kernel_version:
        return None

    match = re.search(r"-g([0-9a-f]{7,40})(?:\b|-)", kernel_version)
    if not match:
        return None

    return match.group(1)


def parse_kernel_series(kernel_version):
    if not kernel_version:
        return None

    match = re.match(r"(\d+\.\d+)", kernel_version)
    if not match:
        return None

    return match.group(1)


def shim_key(shim_name):
    return re.sub(r"-legacy\.zip$", "", shim_name)


def manifest_branch(branch):
    if not branch:
        return None

    if ".B" in branch:
        return re.sub(r"(\.B)-chromeos-.+$", r"\1", branch)

    return ""


def get_gerrit_branch(commit_prefix, cache):
    if not commit_prefix:
        return None

    if commit_prefix in cache:
        return cache[commit_prefix]

    query = quote(f"commit:{commit_prefix}")
    url = f"{GERRIT_URL}/changes/?q={query}&o=CURRENT_REVISION"

    try:
        changes = fetch_json(url)
    except (HTTPError, URLError, TimeoutError, json.JSONDecodeError):
        cache[commit_prefix] = None
        return None

    for change in changes:
        revision = change.get("current_revision", "")
        if revision.startswith(commit_prefix):
            cache[commit_prefix] = change.get("branch")
            return cache[commit_prefix]

    cache[commit_prefix] = changes[0].get("branch") if changes else None
    return cache[commit_prefix]


def get_gitiles_commit(commit_prefix, cache):
    if not commit_prefix:
        return None
    if commit_prefix in cache:
        return cache[commit_prefix]

    repo = quote(KERNEL_REPO, safe="/")
    url = f"{GITILES_URL}/{repo}/+/{quote(commit_prefix)}?format=JSON"

    try:
        commit = fetch_json(url)
    except (HTTPError, URLError, TimeoutError, json.JSONDecodeError):
        cache[commit_prefix] = None
        return None

    cache[commit_prefix] = commit
    return commit


def to_git_time_utc(time_string):
    if not time_string:
        return None

    parsed = datetime.strptime(time_string, "%a %b %d %H:%M:%S %Y")
    return datetime.fromtimestamp(calendar.timegm(parsed.timetuple()), UTC).strftime("%Y-%m-%d %H:%M:%S +0000")


def main():
    input_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("output.txt")
    output_path = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("shim_kernels.json")

    branch_cache = {}
    commit_cache = {}
    result = {}
    skipped = []
    blank_manifest_branches = []

    for shim_name, kernel_string in parse_output(input_path):
        kernel_version = parse_kernel_version(kernel_string)
        commit_prefix = parse_commit_prefix(kernel_version)

        if not commit_prefix:
            skipped.append((shim_name, kernel_version or kernel_string))
            continue

        commit_data = get_gitiles_commit(commit_prefix, commit_cache)
        full_commit = commit_data.get("commit") if commit_data else commit_prefix
        commit_time = None

        if commit_data:
            committer = commit_data.get("committer", {})
            commit_time = to_git_time_utc(committer.get("time"))

        branch = get_gerrit_branch(commit_prefix, branch_cache)
        derived_manifest_branch = manifest_branch(branch)

        if branch and derived_manifest_branch == "":
            blank_manifest_branches.append((shim_name, branch))

        result[shim_key(shim_name)] = {
            "branch": branch,
            "commit": full_commit,
            "date": commit_time,
            "kernel_version": parse_kernel_series(kernel_version),
            "manifest_branch": derived_manifest_branch,
            "verstring": kernel_version,
        }

    output_path.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    if skipped:
        print("Skipped kernels without embedded git commits:", file=sys.stderr)
        for shim_name, kernel_version in skipped:
            print(f"  {shim_name}: {kernel_version}", file=sys.stderr)

    if blank_manifest_branches:
        print("Warning: branches without .B got blank manifest_branch:", file=sys.stderr)
        for shim_name, branch in blank_manifest_branches:
            print(f"  {shim_name}: {branch}", file=sys.stderr)



if __name__ == "__main__":
    main()
