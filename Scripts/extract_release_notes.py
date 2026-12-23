#!/usr/bin/env python3
"""Extract one version's release notes from CHANGELOG.md."""
import re
import sys
from pathlib import Path

HEADER = re.compile(r"^##\s+(?:v)?(?P<version>\d+\.\d+\.\d+)(?:\s+[—-].*)?$")


def extract(changelog: Path, version: str) -> str:
    lines = changelog.read_text().splitlines()
    in_section = False
    body = []
    for line in lines:
        match = HEADER.match(line)
        if match:
            if in_section:
                break
            in_section = match.group("version") == version
            continue
        if in_section:
            body.append(line)
    if not in_section:
        raise SystemExit(f"CHANGELOG.md has no release section for {version}")
    notes = "\n".join(body).strip()
    if not notes:
        raise SystemExit(f"CHANGELOG.md release section for {version} is empty")
    return notes + "\n"


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: extract_release_notes.py CHANGELOG.md VERSION OUTPUT")
    notes = extract(Path(sys.argv[1]), sys.argv[2].removeprefix("v"))
    Path(sys.argv[3]).write_text(notes)


if __name__ == "__main__":
    main()
