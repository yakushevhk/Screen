#!/usr/bin/env python3
"""Example Open Studio executable share plugin.

Copies the exported file into OPENSTUDIO_PLUGIN_OUTPUT (or ~/OpenStudioPluginShares)
and prints a file URL on stdout. Real plugins can use the same contract to upload to
S3, a CDN, a CMS, or an internal automation service without embedding credentials in
project files.
"""
import os
import shutil
import sys
from pathlib import Path


def main():
    if len(sys.argv) != 2:
        print("usage: local_copy.py <exported-media>", file=sys.stderr)
        return 2
    source = Path(sys.argv[1])
    if not source.exists():
        print(f"missing input: {source}", file=sys.stderr)
        return 2
    root = Path(os.environ.get("OPENSTUDIO_PLUGIN_OUTPUT", Path.home() / "OpenStudioPluginShares")).expanduser()
    root.mkdir(parents=True, exist_ok=True)
    destination = root / source.name
    shutil.copy2(source, destination)
    print(destination.as_uri())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
