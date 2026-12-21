#!/usr/bin/env python3
"""Verify PicaComic profile/release APK artifacts in a dist directory.

Usage: python3 scripts/verify_apks.py dist-android

Checks:
  - Exactly three APKs: PicaComic-VERSION-arm64-v8a.apk,
    PicaComic-VERSION-x86_64.apk, PicaComic-VERSION.apk (same VERSION).
  - ZIP integrity (CRC) for each APK.
  - Actual ABI directories under lib/ match the APK kind exactly:
    arm64-v8a APK -> arm64-v8a only;
    x86_64 APK -> x86_64 only;
    universal APK -> arm64-v8a and x86_64 only.
  - Each ABI contains libapp.so, libflutter.so, libpica_animated_decoder.so,
    each a non-empty ELF64 little-endian shared object with a full 64-byte
    header, EI_VERSION/e_version 1, e_type ET_DYN and e_machine 183
    (AArch64) for arm64-v8a or 62 (x86-64) for x86_64.

Intended for profile/release builds only (debug APKs lack libapp.so).
Standard library only.
"""

import os
import struct
import sys
import zipfile
from pathlib import Path

REQUIRED_LIBS = ("libapp.so", "libflutter.so", "libpica_animated_decoder.so")
ABI_KINDS = ("arm64-v8a", "x86_64")
MACHINE_BY_ABI = {"arm64-v8a": 183, "x86_64": 62}
ELF_MAGIC = b"\x7fELF"
ELFCLASS64 = 2
ELFDATA2LSB = 1
ELF_VERSION = 1
ELF_TYPE_DYN = 3
ELF_HEADER_READ = 64  # e_ident[16] + 48-byte ELF64 file header


def _parse_apk_name(name):
    """Return (version, kind) or None if the name is not a valid APK name."""
    prefix = "PicaComic-"
    suffix = ".apk"
    if not name.startswith(prefix) or not name.endswith(suffix):
        return None
    stem = name[len(prefix):-len(suffix)]
    for abi in ABI_KINDS:
        abi_suffix = "-" + abi
        if stem.endswith(abi_suffix):
            version = stem[:-len(abi_suffix)]
            if version:
                return version, abi
            return None
    if not stem:
        return None
    return stem, "universal"


def _expected_abis(kind):
    if kind == "universal":
        return set(ABI_KINDS)
    return {kind}


def _check_elf_header(header, abi, entry_name):
    """Return a list of error strings for the ELF header (empty if valid)."""
    errors = []
    if len(header) < ELF_HEADER_READ:
        return ["%s: file too small for ELF64 header" % entry_name]
    if header[:4] != ELF_MAGIC:
        errors.append("%s: bad ELF magic" % entry_name)
    if header[4] != ELFCLASS64:
        errors.append("%s: not ELF64 (EI_CLASS=%d)" % (entry_name, header[4]))
    if header[5] != ELFDATA2LSB:
        errors.append("%s: not little-endian (EI_DATA=%d)" % (entry_name, header[5]))
    if header[6] != ELF_VERSION:
        errors.append(
            "%s: bad EI_VERSION=%d (expected %d)"
            % (entry_name, header[6], ELF_VERSION)
        )
    e_type = struct.unpack("<H", header[16:18])[0]
    if e_type != ELF_TYPE_DYN:
        errors.append(
            "%s: not a shared object (e_type=%d, expected %d)"
            % (entry_name, e_type, ELF_TYPE_DYN)
        )
    machine = struct.unpack("<H", header[18:20])[0]
    expected = MACHINE_BY_ABI[abi]
    if machine != expected:
        errors.append(
            "%s: wrong e_machine=%d (expected %d for %s)"
            % (entry_name, machine, expected, abi)
        )
    e_version = struct.unpack("<I", header[20:24])[0]
    if e_version != ELF_VERSION:
        errors.append(
            "%s: bad e_version=%d (expected %d)"
            % (entry_name, e_version, ELF_VERSION)
        )
    return errors


def _verify_apk(apk_path, kind):
    """Verify one APK; return a list of error strings."""
    apk_name = apk_path.name
    expected_abis = _expected_abis(kind)
    errors = []
    try:
        with zipfile.ZipFile(apk_path, "r") as zf:
            bad_entry = zf.testzip()
            if bad_entry is not None:
                errors.append("%s: ZIP CRC check failed at %s" % (apk_name, bad_entry))
            infos = zf.infolist()

            seen = set()
            duplicate_errors = []
            abis = set()
            info_by_name = {}
            for info in infos:
                entry = info.filename
                if entry in seen:
                    duplicate_errors.append("%s: duplicate ZIP entry %s" % (apk_name, entry))
                seen.add(entry)
                info_by_name[entry] = info
                if entry.startswith("lib/"):
                    rest = entry[4:]
                    if "/" in rest:
                        abi = rest.split("/", 1)[0]
                        if abi:
                            abis.add(abi)
            errors.extend(duplicate_errors)

            if abis != expected_abis:
                errors.append(
                    "%s: lib/ ABI dirs are %s, expected %s"
                    % (apk_name, sorted(abis), sorted(expected_abis))
                )

            for abi in sorted(expected_abis):
                for lib_name in REQUIRED_LIBS:
                    entry = "lib/%s/%s" % (abi, lib_name)
                    info = info_by_name.get(entry)
                    if info is None:
                        errors.append("%s: missing %s" % (apk_name, entry))
                        continue
                    if info.is_dir():
                        errors.append("%s: %s is a directory" % (apk_name, entry))
                        continue
                    if info.file_size == 0:
                        errors.append("%s: %s is empty" % (apk_name, entry))
                        continue
                    try:
                        with zf.open(info, "r") as stream:
                            header = stream.read(ELF_HEADER_READ)
                    except Exception as exc:  # encrypted/unsupported compression/etc.
                        errors.append("%s: cannot read %s: %s" % (apk_name, entry, exc))
                        continue
                    errors.extend(_check_elf_header(header, abi, "%s:%s" % (apk_name, entry)))
    except Exception as exc:
        errors.append("%s: invalid ZIP/APK: %s" % (apk_name, exc))
    return errors


def verify_directory(directory):
    """Verify the dist directory; return a list of error strings."""
    root = Path(directory)
    if not root.exists():
        return ["directory does not exist: %s" % root]
    if not root.is_dir():
        return ["not a directory: %s" % root]

    try:
        entries = sorted(os.scandir(root), key=lambda e: e.name)
    except OSError as exc:
        return ["cannot list directory %s: %s" % (root, exc)]

    apk_entries = [entry for entry in entries if entry.name.endswith(".apk")]
    errors = []
    for entry in apk_entries:
        if not entry.is_file():
            errors.append("%s: .apk entry is not a regular file" % entry.name)

    if len(apk_entries) != 3:
        errors.append(
            "expected exactly 3 APK files, found %d: %s"
            % (len(apk_entries), [entry.name for entry in apk_entries])
        )
    if errors:
        return errors

    parsed = {}
    for entry in apk_entries:
        result = _parse_apk_name(entry.name)
        if result is None:
            errors.append("invalid APK file name: %s" % entry.name)
            continue
        version, kind = result
        if kind in parsed:
            errors.append("duplicate APK kind %s: %s" % (kind, entry.name))
            continue
        parsed[kind] = (version, entry)

    if errors:
        return errors

    versions = {version for version, _entry in parsed.values()}
    if len(versions) != 1:
        errors.append("APK versions differ: %s" % sorted(versions))
        return errors
    version = next(iter(versions))

    expected_names = {
        "arm64-v8a": "PicaComic-%s-arm64-v8a.apk" % version,
        "x86_64": "PicaComic-%s-x86_64.apk" % version,
        "universal": "PicaComic-%s.apk" % version,
    }
    for kind, expected_name in expected_names.items():
        if kind not in parsed:
            errors.append("missing required APK: %s" % expected_name)
        elif parsed[kind][1].name != expected_name:
            errors.append(
                "unexpected APK name %s (expected %s)"
                % (parsed[kind][1].name, expected_name)
            )
    if errors:
        return errors

    for kind in ("arm64-v8a", "x86_64", "universal"):
        _version, entry = parsed[kind]
        errors.extend(_verify_apk(Path(entry.path), kind))
    return errors


def main(argv):
    if len(argv) != 2:
        sys.stderr.write("usage: python3 scripts/verify_apks.py <dist-android>\n")
        return 2
    errors = verify_directory(argv[1])
    if errors:
        for error in errors:
            sys.stderr.write("ERROR: %s\n" % error)
        sys.stderr.write("APK verification FAILED (%d error(s))\n" % len(errors))
        return 1
    sys.stdout.write(
        "APK verification OK: 3 APKs (arm64-v8a, x86_64, universal), "
        "ABIs/libs/ELF headers valid\n"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
