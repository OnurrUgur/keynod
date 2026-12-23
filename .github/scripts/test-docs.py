#!/usr/bin/env python3
"""Checks what the Markdown pages claim: links to files and headings in this repository exist,
the version they name is the current one, and no placeholder or outdated line is left."""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
pages = [ROOT / name for name in subprocess.check_output(["git", "-C", str(ROOT), "ls-files", "*.md"], text=True).split()]
pages = [page for page in pages if page.exists()]
problems = []


def anchors(text):
    """The ids GitHub gives a page's headings."""
    found, seen = set(), {}
    text = re.sub(r"^```.*?^```", "", text, flags=re.M | re.S)
    for heading in re.findall(r"^#{1,6}\s+(.+?)\s*#*$", text, flags=re.M):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        found.add(f"{slug}-{count}" if count else slug)
    return found


for page in pages:
    text = page.read_text(encoding="utf-8")
    name = page.relative_to(ROOT)
    prose = re.sub(r"^\s*```.*?^\s*```", "", text, flags=re.M | re.S)
    prose = re.sub(r"`[^`\n]*`", "", prose)
    links = re.findall(r"\]\(([^)\s]+)\)", prose) + re.findall(r'(?:src|href)="([^"]+)"', prose)
    for link in links:
        if re.match(r"[a-z][a-z0-9+.-]*:", link) or link.startswith("//"):
            continue
        path, _, anchor = link.partition("#")
        target = (page.parent / path).resolve() if path else page
        if not target.exists():
            problems.append(f"{name}: {link} doesn't exist")
        elif anchor and target.suffix == ".md" and anchor not in anchors(target.read_text(encoding="utf-8")):
            problems.append(f"{name}: {link}: no such heading")
    for stale in (r"keynod\.example", r"\bno (?:App Store, |Homebrew |or )*DMG\b"):
        if re.search(stale, text, flags=re.I):
            problems.append(f"{name}: still matches {stale!r}")

versions = set(re.findall(r'CFBundleShortVersionString: "([^"]+)"', (ROOT / "project.yml").read_text()))
released = re.search(r"^## \[(\d+\.\d+\.\d+)\]", (ROOT / "CHANGELOG.md").read_text(encoding="utf-8"), flags=re.M).group(1)
if versions != {released}:
    problems.append(f"project.yml says {sorted(versions)}, but the newest version in CHANGELOG.md is {released}")
for name in ("README.md", "docs/install.md"):
    for version in re.findall(r"Keynod-(\d+\.\d+\.\d+)", (ROOT / name).read_text(encoding="utf-8")):
        if version != released:
            problems.append(f"{name}: names Keynod-{version}, but the newest version is {released}")

for problem in problems:
    print("FAIL", problem)
print(f"checked {len(pages)} pages against version {released}")
sys.exit(1 if problems else 0)
