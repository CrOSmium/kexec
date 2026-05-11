#!/usr/bin/env python3
"""Generate a date-pinned repo manifest.

The output keeps the original branch/ref information in the manifest and pins
each project by setting revision=<commit sha>.  When the original revision was a
branch/ref, it is also copied to upstream=... if upstream was not already set;
repo uses that hint for revision-locked manifests.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
import xml.etree.ElementTree as ET
from pathlib import Path


DEFAULT_MANIFEST_URL = "https://chromium.googlesource.com/chromiumos/manifest"
_repo_locks_guard = threading.Lock()
_repo_locks: dict[Path, threading.Lock] = {}


def run(cmd: list[str], cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        check=check,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def is_sha(value: str) -> bool:
    return bool(re.fullmatch(r"[0-9a-fA-F]{40}", value or ""))


def sanitize(value: str) -> str:
    digest = hashlib.sha1(value.encode("utf-8")).hexdigest()[:12]
    clean = re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("_")
    return f"{clean[:80]}-{digest}"


def repo_lock(path: Path) -> threading.Lock:
    with _repo_locks_guard:
        lock = _repo_locks.get(path)
        if lock is None:
            lock = threading.Lock()
            _repo_locks[path] = lock
        return lock


def clone_or_update_manifest(manifest_url: str, branch: str, cache_dir: Path, manifest_file: str) -> Path:
    checkout = cache_dir / "manifest-checkouts" / sanitize(f"{manifest_url}:{branch}")
    if checkout.exists():
        run(["git", "fetch", "--depth=1", "origin", branch], cwd=checkout)
        run(["git", "checkout", "-q", "FETCH_HEAD"], cwd=checkout)
    else:
        checkout.parent.mkdir(parents=True, exist_ok=True)
        cmd = [
            "git",
            "clone",
            "--depth=1",
            "--single-branch",
            "--branch",
            branch,
            manifest_url,
            str(checkout),
        ]
        run(cmd)

    path = checkout / manifest_file
    if not path.exists():
        raise SystemExit(f"manifest file not found: {path}")
    return checkout


def clone_elem(elem: ET.Element) -> ET.Element:
    new = ET.Element(elem.tag, dict(elem.attrib))
    new.text = elem.text
    new.tail = elem.tail
    for child in list(elem):
        new.append(clone_elem(child))
    return new


class Manifest:
    def __init__(self, root_dir: Path, manifest_file: str):
        self.root_dir = root_dir
        self.manifest_file = manifest_file
        self.remotes: dict[str, ET.Element] = {}
        self.default: ET.Element | None = None
        self.projects: list[ET.Element] = []
        self.other_top_level: list[ET.Element] = []
        self._seen_files: set[Path] = set()

    def parse(self) -> None:
        self._parse_file(self.root_dir / self.manifest_file)

    def _parse_file(self, path: Path) -> None:
        path = path.resolve()
        if path in self._seen_files:
            return
        self._seen_files.add(path)

        tree = ET.parse(path)
        root = tree.getroot()
        base = path.parent

        for elem in list(root):
            if elem.tag == "include":
                name = elem.attrib.get("name")
                if not name:
                    continue
                self._parse_file((base / name).resolve())
            elif elem.tag == "remote":
                name = elem.attrib.get("name")
                if name:
                    self.remotes[name] = clone_elem(elem)
            elif elem.tag == "default":
                self.default = clone_elem(elem)
            elif elem.tag == "project":
                self.projects.append(clone_elem(elem))
            elif elem.tag == "remove-project":
                self._remove_project(elem)
            elif elem.tag == "extend-project":
                self._extend_project(elem)
            else:
                self.other_top_level.append(clone_elem(elem))

    def _remove_project(self, elem: ET.Element) -> None:
        name = elem.attrib.get("name")
        if not name:
            return
        self.projects = [p for p in self.projects if p.attrib.get("name") != name]

    def _extend_project(self, elem: ET.Element) -> None:
        name = elem.attrib.get("name")
        path = elem.attrib.get("path")
        if not name:
            return
        updates = {k: v for k, v in elem.attrib.items() if k not in {"name", "path"}}
        for project in self.projects:
            if project.attrib.get("name") != name:
                continue
            if path and project.attrib.get("path", project.attrib.get("name")) != path:
                continue
            project.attrib.update(updates)

    def remote_for(self, project: ET.Element) -> ET.Element:
        remote_name = project.attrib.get("remote")
        if not remote_name and self.default is not None:
            remote_name = self.default.attrib.get("remote")
        if not remote_name or remote_name not in self.remotes:
            raise RuntimeError(f"project {project.attrib.get('name')} has unknown remote {remote_name!r}")
        return self.remotes[remote_name]

    def revision_for(self, project: ET.Element) -> str:
        if project.attrib.get("revision"):
            return project.attrib["revision"]
        remote = self.remote_for(project)
        if remote.attrib.get("revision"):
            return remote.attrib["revision"]
        if self.default is not None and self.default.attrib.get("revision"):
            return self.default.attrib["revision"]
        raise RuntimeError(f"project {project.attrib.get('name')} has no revision")


def project_url(manifest_url: str, remote: ET.Element, project: ET.Element) -> str:
    fetch = remote.attrib.get("fetch", "")
    name = project.attrib["name"]

    if fetch.startswith("http://") or fetch.startswith("https://") or fetch.startswith("ssh://"):
        base = fetch.rstrip("/")
    elif fetch.startswith("."):
        base = urllib.parse.urljoin(manifest_url.rstrip("/") + "/", fetch).rstrip("/")
    else:
        base = fetch.rstrip("/")

    url = f"{base}/{name}"
    if url.startswith("http") and not url.endswith(".git"):
        url += ".git"
    return url


def ensure_bare_repo(cache_dir: Path, url: str) -> Path:
    repo = cache_dir / "project-history" / sanitize(url)
    if not repo.exists():
        repo.parent.mkdir(parents=True, exist_ok=True)
        run(["git", "init", "--bare", str(repo)])
        run(["git", "remote", "add", "origin", url], cwd=repo)
    else:
        valid = run(["git", "rev-parse", "--git-dir"], cwd=repo, check=False)
        if valid.returncode != 0:
            shutil.rmtree(repo)
            repo.parent.mkdir(parents=True, exist_ok=True)
            run(["git", "init", "--bare", str(repo)])
            run(["git", "remote", "add", "origin", url], cwd=repo)
    return repo


def resolve_commit(cache_dir: Path, url: str, revision: str, date: str) -> str:
    if is_sha(revision):
        return revision.lower()

    repo_path = cache_dir / "project-history" / sanitize(url)
    with repo_lock(repo_path):
        repo = ensure_bare_repo(cache_dir, url)
        fetch_cmd = ["git", "fetch", "--filter=blob:none", "--no-tags", "origin", revision]
        result = run(fetch_cmd, cwd=repo, check=False)
        if result.returncode != 0:
            fallback = revision
            if not revision.startswith("refs/"):
                fallback = f"refs/heads/{revision}"
            result = run(["git", "fetch", "--filter=blob:none", "--no-tags", "origin", fallback], cwd=repo, check=False)
            if result.returncode != 0:
                raise RuntimeError(f"failed to fetch {url} {revision}: {result.stderr.strip()}")

        rev = run(["git", "rev-list", "-n", "1", f"--before={date}", "FETCH_HEAD"], cwd=repo)
        sha = rev.stdout.strip()
    if not sha:
        raise RuntimeError(f"no commit in {url} {revision} before {date}")
    return sha


def pin_project(args: tuple[int, ET.Element, str, str, str, Path]) -> tuple[int, str, str | None]:
    idx, project, url, revision, date, cache_dir = args
    try:
        sha = resolve_commit(cache_dir, url, revision, date)
        return idx, sha, None
    except Exception as e:  # noqa: BLE001 - report all resolver errors with project context.
        return idx, "", str(e)


def build_output(manifest: Manifest) -> ET.ElementTree:
    root = ET.Element("manifest")
    for remote in manifest.remotes.values():
        root.append(clone_elem(remote))
    if manifest.default is not None:
        root.append(clone_elem(manifest.default))
    for elem in manifest.other_top_level:
        root.append(clone_elem(elem))
    for project in manifest.projects:
        root.append(clone_elem(project))
    return ET.ElementTree(root)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest-url", default=DEFAULT_MANIFEST_URL)
    parser.add_argument("--branch", required=True, help="Manifest branch to read")
    parser.add_argument("--date", required=True, help="Date passed to git rev-list --before")
    parser.add_argument("--manifest-file", default="default.xml")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--cache-dir", type=Path, default=Path.home() / ".cache" / "kexec-manifest-pin")
    parser.add_argument("--jobs", type=int, default=min(os.cpu_count() or 1, 16))
    parser.add_argument("--project", action="append", default=[], help="Optional project name or path filter; may repeat")
    args = parser.parse_args(argv)

    manifest_checkout = clone_or_update_manifest(args.manifest_url, args.branch, args.cache_dir, args.manifest_file)
    manifest = Manifest(manifest_checkout, args.manifest_file)
    manifest.parse()

    filters = set(args.project)
    tasks = []
    for idx, project in enumerate(manifest.projects):
        name = project.attrib.get("name", "")
        path = project.attrib.get("path", name)
        if filters and name not in filters and path not in filters:
            continue
        revision = manifest.revision_for(project)
        remote = manifest.remote_for(project)
        url = project_url(args.manifest_url, remote, project)
        tasks.append((idx, project, url, revision, args.date, args.cache_dir))

    errors: list[str] = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as executor:
        for idx, sha, error in executor.map(pin_project, tasks):
            project = manifest.projects[idx]
            name = project.attrib.get("name", "")
            old_revision = manifest.revision_for(project)
            if error:
                errors.append(f"{name}: {error}")
                continue
            if not is_sha(old_revision) and "upstream" not in project.attrib:
                project.set("upstream", old_revision)
            project.set("revision", sha)
            print(f"{name}: {old_revision} -> {sha}", file=sys.stderr)

    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    tree = build_output(manifest)
    ET.indent(tree, space="  ")
    with tempfile.NamedTemporaryFile("wb", delete=False, dir=str(args.output.parent)) as tmp:
        tree.write(tmp, encoding="utf-8", xml_declaration=True)
        tmp_name = tmp.name
    shutil.move(tmp_name, args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
