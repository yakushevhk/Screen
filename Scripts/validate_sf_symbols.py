#!/usr/bin/env python3
"""Validate every SF Symbol referenced by the app on the macOS runner.

SwiftUI silently renders an empty image for an unknown symbol, so compile-time
validation is impossible. This script extracts symbol literals from the Swift
sources, compiles a tiny AppKit probe and fails the build if any image cannot
be created on the target runtime.
"""
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = sorted((ROOT / "Sources").glob("*.swift"))
SYMBOL_SHAPE = re.compile(r"^[a-z][a-z0-9]*(?:\.[a-z0-9]+)*$")


def shaped_literals(text):
    return {
        value for value in re.findall(r'"([^"\n]+)"', text)
        if SYMBOL_SHAPE.fullmatch(value) and " " not in value
    }


def extract_symbols():
    symbols = set()
    for path in SOURCES:
        text = path.read_text()
        for line in text.splitlines():
            if "systemName:" in line or "systemImage:" in line:
                symbols.update(shaped_literals(line))
            if ("RailButton(" in line or "ControlButton(" in line or "InspectorItemHeader(" in line) and "icon:" in line:
                # Most buttons pass a literal directly, while transport controls
                # use a playing/paused ternary on the same line. Every lowercase
                # dotted literal on these call sites is part of the icon API.
                symbols.update(shaped_literals(line))
        for line in text.splitlines():
            if "isPlaying ?" in line:
                symbols.update(shaped_literals(line))
        for match in re.finditer(r"var icon: String \{(?P<body>.*?)\n    \}\n\n    var label", text, re.S):
            symbols.update(shaped_literals(match.group("body")))
        for match in re.finditer(r"func annotationIcon\([^)]*\) -> String \{(?P<body>.*?)\n    \}\n", text, re.S):
            symbols.update(shaped_literals(match.group("body")))
    return sorted(symbols)


def main():
    symbols = extract_symbols()
    if not symbols:
        raise SystemExit("no SF Symbol literals found; extractor is broken")
    literal = ",\n        ".join(chr(34) + symbol + chr(34) for symbol in symbols)
    swift = """import AppKit
import Foundation

let symbols: [String] = [
        __SYMBOLS__
]
var missing: [String] = []
for symbol in symbols where NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil {
    missing.append(symbol)
}
if !missing.isEmpty {
    print("missing SF Symbols: \(missing.joined(separator: ", "))")
    exit(1)
}
print("sf-symbols ok (\(symbols.count) symbols)")
""".replace("__SYMBOLS__", literal)
    with tempfile.TemporaryDirectory(prefix="openstudio-sf-symbols-") as tmp:
        source = Path(tmp) / "probe.swift"
        binary = Path(tmp) / "probe"
        source.write_text(swift)
        subprocess.run(["swiftc", "-O", str(source), "-o", str(binary), "-framework", "AppKit"], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    main()
