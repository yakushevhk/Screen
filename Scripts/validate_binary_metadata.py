#!/usr/bin/env python3
"""Validate Mach-O architectures and minimum macOS deployment versions."""
import argparse
import struct
import sys
from pathlib import Path

FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
MH_MAGIC_64 = 0xFEEDFACF
LC_VERSION_MIN_MACOSX = 0x24
LC_BUILD_VERSION = 0x32

ARCHES = {
    0x01000007: "x86_64",
    0x0100000C: "arm64",
    0x0100000F: "arm64e",
}


def version_tuple(value):
    return ((value >> 16) & 0xFFFF, (value >> 8) & 0xFF, value & 0xFF)


def parse_version(text):
    parts = [int(part) for part in text.split(".")]
    if len(parts) not in (2, 3):
        raise argparse.ArgumentTypeError("expected MAJOR.MINOR or MAJOR.MINOR.PATCH")
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


def parse_macho(data):
    if len(data) < 32:
        raise ValueError("Mach-O slice is too small")
    magic = struct.unpack("<I", data[:4])[0]
    if magic != MH_MAGIC_64:
        raise ValueError(f"unsupported Mach-O magic {magic:#x}")
    cpu = struct.unpack("<I", data[4:8])[0]
    ncmds = struct.unpack("<I", data[16:20])[0]
    minimum = None
    offset = 32
    for _ in range(ncmds):
        if offset + 8 > len(data):
            raise ValueError("truncated Mach-O load commands")
        command, size = struct.unpack("<II", data[offset:offset + 8])
        if command == LC_VERSION_MIN_MACOSX and size >= 16:
            minimum = version_tuple(struct.unpack("<I", data[offset + 8:offset + 12])[0])
        elif command == LC_BUILD_VERSION and size >= 24:
            platform, minos, _sdk, _ntools = struct.unpack("<IIII", data[offset + 8:offset + 24])
            if platform == 1:
                minimum = version_tuple(minos)
        if size < 8:
            raise ValueError("invalid Mach-O load command size")
        offset += size
    return ARCHES.get(cpu, f"cpu-{cpu:#x}"), minimum


def tuple_text(value):
    major, minor, patch = value
    if patch:
        return f"{major}.{minor}.{patch}"
    return f"{major}.{minor}"


def inspect(path):
    binary = path.read_bytes()
    magic = struct.unpack(">I", binary[:4])[0] if len(binary) >= 4 else 0
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        count = struct.unpack(">I", binary[4:8])[0]
        entry_size = 32 if magic == FAT_MAGIC_64 else 20
        result = []
        for index in range(count):
            entry = 8 + index * entry_size
            if magic == FAT_MAGIC_64:
                cpu, _subtype, offset, size, _align, _reserved = struct.unpack(">IIQQII", binary[entry:entry + entry_size])
            else:
                cpu, _subtype, offset, size, _align = struct.unpack(">IIIII", binary[entry:entry + entry_size])
            _slice_arch, minimum = parse_macho(binary[offset:offset + size])
            result.append((ARCHES.get(cpu, f"cpu-{cpu:#x}"), minimum))
        return result
    arch, minimum = parse_macho(binary)
    return [(arch, minimum)]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--min-macos", type=parse_version, required=True)
    parser.add_argument("--require-arch", action="append", default=[])
    args = parser.parse_args()

    try:
        slices_info = inspect(args.binary)
    except (OSError, ValueError, struct.error) as error:
        raise SystemExit(f"binary metadata validation failed: {error}")

    errors = []
    architectures = [arch for arch, _minimum in slices_info]
    for required in args.require_arch:
        if required not in architectures:
            errors.append(f"missing architecture {required} (found {', '.join(architectures)})")
    for arch, minimum in slices_info:
        if minimum != args.min_macos:
            actual = tuple_text(minimum) if minimum else "unknown"
            errors.append(f"{arch} minimum macOS is {actual}, expected {tuple_text(args.min_macos)}")
    if errors:
        for error in errors:
            print(f"binary metadata error: {error}", file=sys.stderr)
        raise SystemExit(1)
    expected_text = ".".join(str(part) for part in args.min_macos[:2])
    print(f"binary metadata ok ({', '.join(architectures)}; minimum macOS {expected_text})")


if __name__ == "__main__":
    main()
