#!/usr/bin/env python3
"""Fails on repo mistakes that have shipped before. Run by CI
(test-ghostties.yml); standard library only, no build.

Usage: scripts/check-repo.py [root]   (root defaults to the repo)

In a git checkout the tracked files are checked. Elsewhere (an extracted
archive) every file is, and the submodule check is skipped.
"""

import os
import re
import subprocess
import sys
from html.parser import HTMLParser
from urllib.parse import unquote

errors = []


def error(path, message):
    errors.append(f"{path}: {message}")


def read(root, path):
    try:
        with open(os.path.join(root, path), "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError:
        return None


def git(root, *args):
    return subprocess.run(
        ["git", "-C", root, *args], check=True, capture_output=True
    ).stdout.decode("utf-8", "replace")


# What the checks read. A check with nothing to read would pass in silence.
REQUIRED = [
    "README.md",
    "CHANGELOG.md",
    "build.zig.zon",
    "macos/Ghostties.xcodeproj/project.pbxproj",
]


def check_required(root, files):
    for path in REQUIRED:
        if not os.path.isfile(os.path.join(root, path)):
            error(path, "missing")
    if not any(re.fullmatch(r"web/[^/]+\.html", path) for path in files):
        error("web/", "missing, or holds no .html pages")


def without_code(markdown):
    """The text outside fenced blocks and inline code spans."""
    lines, fence = [], None
    for line in markdown.split("\n"):
        marker = re.match(r" {0,3}(`{3,}|~{3,})(.*)", line)
        if fence:
            if marker and marker.group(1).startswith(fence) and not marker.group(2).strip():
                fence = None
            lines.append("")
        elif marker:
            fence = marker.group(1)
            lines.append("")
        else:
            lines.append(line)
    # A span closes on a run of as many backticks, within its paragraph.
    return re.sub(r"(?<!`)(`+)(?!`)(?:(?!\n[ \t]*\n).)+?(?<!`)\1(?!`)", " ", "\n".join(lines), flags=re.S)


def list_files(root):
    """Returns (files, submodules)."""
    if os.path.exists(os.path.join(root, ".git")):
        files, submodules = [], []
        for entry in git(root, "ls-files", "-s", "-z").split("\0"):
            if entry:
                meta, path = entry.split("\t", 1)
                (submodules if meta.startswith("160000") else files).append(path)
        return files, submodules
    files = []
    for directory, _, names in os.walk(root):
        for name in names:
            files.append(os.path.relpath(os.path.join(directory, name), root))
    return files, []


def check_readme_links(root):
    text = read(root, "README.md")
    if text is None:
        return
    text = without_code(text)
    for match in re.finditer(r'\]\(\s*<?([^)\s>]+)|(?:src|href|srcset)="([^"]+)"', text):
        url = match.group(1) or match.group(2)
        if re.match(r"[a-zA-Z][a-zA-Z0-9+.-]*:|//|#", url):
            continue
        target = unquote(url.split("#")[0].split("?")[0]).lstrip("/")
        if target and not os.path.exists(os.path.join(root, target)):
            error("README.md", f"link to a missing file: {url}")


def check_test_plans(root, files):
    for path in files:
        if not path.endswith(".xctestplan"):
            continue
        for container in set(re.findall(r'"containerPath"\s*:\s*"container:([^"]*)"', read(root, path) or "")):
            container = container.replace("\\/", "/")
            if container and not os.path.exists(os.path.join(root, os.path.dirname(path), container)):
                error(path, f"containerPath does not exist: {container}")


def check_xcode_project(root, files):
    for path in files:
        if not path.endswith("project.pbxproj"):
            continue
        text = read(root, path) or ""
        targets = set()
        for block in re.findall(r"isa = PBXNativeTarget;(.*?)\n\t\t\};", text, re.S):
            targets.update(re.findall(r'\n\t\t\tname = "?([^";]+)"?;', block))
        for name in sorted(set(re.findall(r'TEST_TARGET_NAME = "?([^";]+)"?;', text))):
            if name not in targets:
                error(path, f"TEST_TARGET_NAME names no target: {name}")
        for name in sorted(set(re.findall(r'ASSETCATALOG_COMPILER_APPICON_NAME = "?([^";]+)"?;', text))):
            # An asset catalog set, or an Icon Composer bundle.
            wanted = {f"{name}.appiconset", f"{name}.icon"}
            if not any(wanted & set(f.split("/")[:-1]) for f in files):
                error(path, f"app icon has no asset: {name}")


def check_submodules(submodules):
    for path in submodules:
        error(path, "committed as a submodule (a nested repo or worktree was added)")


# Written in two halves so this file does not match itself.
LOCAL_PATHS = re.compile(("/private/tmp/" + r"claude-\d|" + "/Users/" + "seansmith/").encode())


def check_local_paths(root, files):
    for path in files:
        full = os.path.join(root, path)
        if os.path.islink(full):
            data = os.readlink(full).encode()
        else:
            try:
                with open(full, "rb") as f:
                    data = f.read()
            except OSError:
                continue
            if b"\0" in data[:8192]:
                continue
        match = LOCAL_PATHS.search(data)
        if match:
            line = data.count(b"\n", 0, match.start()) + 1
            error(f"{path}:{line}", "local path in a public repo")


def check_version(root):
    zon, changelog = read(root, "build.zig.zon"), read(root, "CHANGELOG.md")
    if zon is None or changelog is None:
        return
    version = re.search(r'\.version\s*=\s*"([^"]+)"', zon)
    heading = re.search(r"^##\s+\[?v?(\d+\.\d+\.\d+[^\]\s]*)", changelog, re.M)
    if not version:
        error("build.zig.zon", "missing a .version")
    if not heading:
        error("CHANGELOG.md", "missing a numbered ## heading")
    if not version or not heading:
        return

    def plain(v):
        return v.split("-")[0]  # -beta.2, -rc.1 and the like

    if plain(version.group(1)) != plain(heading.group(1)):
        error("build.zig.zon", f"version {version.group(1)} but CHANGELOG.md's newest is {heading.group(1)}")


class Page(HTMLParser):
    """Collects empty links, and em dashes in visible text, meta tags and the
    attributes that are read out or shown on hover."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.hidden = 0
        self.empty_links = []
        self.em_dashes = []

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style"):
            self.hidden += 1
        for name, value in attrs:
            if name == "href" and value == "":
                self.empty_links.append(self.getpos()[0])
            shown = name in ("alt", "aria-label", "title") or (tag == "meta" and name == "content")
            if shown and "\u2014" in (value or ""):
                self.em_dashes.append(self.getpos()[0])

    def handle_endtag(self, tag):
        if tag in ("script", "style"):
            self.hidden -= 1

    def handle_data(self, data):
        if not self.hidden and "\u2014" in data:
            line = self.getpos()[0] + data[: data.index("\u2014")].count("\n")
            self.em_dashes.append(line)


def check_web(root, files):
    for path in files:
        if not re.fullmatch(r"web/[^/]+\.html", path):
            continue
        page = Page()
        page.feed(read(root, path) or "")
        page.close()
        for line in page.empty_links:
            error(f"{path}:{line}", 'href=""')
        # changelog.html is generated from CHANGELOG.md.
        if path != "web/changelog.html":
            for line in page.em_dashes:
                error(f"{path}:{line}", "em dash in site copy")


def main():
    default = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else default)
    if not os.path.isdir(root):
        print(f"check-repo: not a directory: {root}", file=sys.stderr)
        return 2

    files, submodules = list_files(root)
    files.sort()
    check_required(root, files)
    check_readme_links(root)
    check_test_plans(root, files)
    check_xcode_project(root, files)
    check_submodules(submodules)
    check_local_paths(root, files)
    check_version(root)
    check_web(root, files)

    for message in errors:
        print(f"error: {message}")
    if errors:
        print(f"check-repo: FAILED ({len(errors)})")
        return 1
    print("check-repo: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
