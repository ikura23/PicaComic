"""Tests for scripts/verify_apks.py using only the Python standard library."""

import shutil
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "verify_apks.py"
VERSION = "1.2.3"
REQUIRED_LIBS = ("libapp.so", "libflutter.so", "libpica_animated_decoder.so")
MACHINE = {"arm64-v8a": 183, "x86_64": 62}


def elf_header(
    machine=183,
    ei_class=2,
    ei_data=1,
    magic=b"\x7fELF",
    ei_version=1,
    e_type=3,
    e_version=1,
):
    ident = magic + bytes([ei_class, ei_data, ei_version]) + b"\x00" * 9
    assert len(ident) == 16
    body = (
        e_type.to_bytes(2, "little")
        + machine.to_bytes(2, "little")
        + e_version.to_bytes(4, "little")
        + b"\x00" * 40
    )
    data = ident + body
    assert len(data) == 64
    return data


def make_apk(path, abis, extra_files=None, machine_override=None, header_override=None):
    """Create a minimal synthetic APK with the required libs for each ABI."""
    files = {}
    for abi in abis:
        machine = (machine_override or {}).get(abi, MACHINE[abi])
        header = (header_override or {}).get(abi, elf_header(machine))
        for lib in REQUIRED_LIBS:
            files["lib/%s/%s" % (abi, lib)] = header
    if extra_files:
        files.update(extra_files)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data in files.items():
            zf.writestr(name, data)


def apk_names(version=VERSION):
    return {
        "arm64-v8a": "PicaComic-%s-arm64-v8a.apk" % version,
        "x86_64": "PicaComic-%s-x86_64.apk" % version,
        "universal": "PicaComic-%s.apk" % version,
    }


def write_valid_dist(dist, version=VERSION):
    names = apk_names(version)
    make_apk(dist / names["arm64-v8a"], ["arm64-v8a"])
    make_apk(dist / names["x86_64"], ["x86_64"])
    make_apk(dist / names["universal"], ["arm64-v8a", "x86_64"])
    return names


def run_verify(dist):
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), str(dist)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    out = proc.stdout.decode("utf-8", errors="replace")
    err = proc.stderr.decode("utf-8", errors="replace")
    return proc.returncode, out, err


class VerifyApksTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.dist = self.root / "dist-android"
        self.dist.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def assertFails(self, needle=None):
        code, out, err = run_verify(self.dist)
        self.assertNotEqual(code, 0, "expected failure, got output: %s %s" % (out, err))
        if needle is not None:
            self.assertIn(needle, err.lower())
        return err

    def test_valid_dist_passes(self):
        write_valid_dist(self.dist)
        code, out, err = run_verify(self.dist)
        self.assertEqual(code, 0, err)
        self.assertIn("OK", out)

    def test_other_non_apk_files_are_ignored(self):
        write_valid_dist(self.dist)
        (self.dist / "output-metadata.json").write_text("{}", encoding="utf-8")
        (self.dist / "notes.txt").write_text("hello", encoding="utf-8")
        code, out, err = run_verify(self.dist)
        self.assertEqual(code, 0, err)

    def test_missing_apk_fails(self):
        names = write_valid_dist(self.dist)
        (self.dist / names["universal"]).unlink()
        self.assertFails("expected exactly 3")

    def test_extra_apk_fails(self):
        write_valid_dist(self.dist)
        make_apk(self.dist / ("PicaComic-%s-armeabi-v7a.apk" % VERSION), ["arm64-v8a"])
        self.assertFails("expected exactly 3")

    def test_invalid_name_fails(self):
        names = write_valid_dist(self.dist)
        (self.dist / names["universal"]).rename(self.dist / "PicaComic-.apk")
        self.assertFails("invalid apk file name")

    def test_version_mismatch_fails(self):
        names = write_valid_dist(self.dist)
        (self.dist / names["x86_64"]).rename(
            self.dist / ("PicaComic-%s-x86_64.apk" % "9.9.9")
        )
        self.assertFails("versions differ")

    def test_missing_required_lib_fails(self):
        names = write_valid_dist(self.dist)
        apk = self.dist / names["arm64-v8a"]
        # Rewrite without libapp.so.
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for lib in REQUIRED_LIBS:
                if lib == "libapp.so":
                    continue
                zf.writestr("lib/arm64-v8a/" + lib, elf_header(183))
        self.assertFails("missing lib/arm64-v8a/libapp.so")

    def test_empty_required_lib_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["x86_64"],
            ["x86_64"],
            extra_files={"lib/x86_64/libflutter.so": b""},
        )
        self.assertFails("is empty")

    def test_arm64_apk_with_extra_abi_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            extra_files={"lib/x86_64/libfoo.so": elf_header(62)},
        )
        self.assertFails("lib/ abi dirs")

    def test_x86_64_apk_with_wrong_abi_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(self.dist / names["x86_64"], ["arm64-v8a"])
        self.assertFails("lib/ abi dirs")

    def test_universal_with_missing_abi_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(self.dist / names["universal"], ["arm64-v8a"])
        self.assertFails("lib/ abi dirs")

    def test_universal_with_extra_abi_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["universal"],
            ["arm64-v8a", "x86_64"],
            extra_files={"lib/armeabi-v7a/libfoo.so": elf_header(40)},
        )
        self.assertFails("lib/ abi dirs")

    def test_universal_missing_x86_64_lib_fails(self):
        names = write_valid_dist(self.dist)
        apk = self.dist / names["universal"]
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for abi in ("arm64-v8a", "x86_64"):
                for lib in REQUIRED_LIBS:
                    if abi == "x86_64" and lib == "libpica_animated_decoder.so":
                        continue
                    zf.writestr("lib/%s/%s" % (abi, lib), elf_header(MACHINE[abi]))
        self.assertFails("missing lib/x86_64/libpica_animated_decoder.so")

    def test_wrong_machine_arm64_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            machine_override={"arm64-v8a": 62},
        )
        self.assertFails("e_machine=62")

    def test_wrong_machine_x86_64_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["x86_64"],
            ["x86_64"],
            machine_override={"x86_64": 183},
        )
        self.assertFails("e_machine=183")

    def test_bad_magic_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["universal"],
            ["arm64-v8a", "x86_64"],
            header_override={"arm64-v8a": elf_header(183, magic=b"NOTF")},
        )
        self.assertFails("bad elf magic")

    def test_elf32_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["x86_64"],
            ["x86_64"],
            header_override={"x86_64": elf_header(62, ei_class=1)},
        )
        self.assertFails("not elf64")

    def test_big_endian_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            header_override={"arm64-v8a": elf_header(183, ei_data=2)},
        )
        self.assertFails("not little-endian")

    def test_short_elf_header_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            header_override={"arm64-v8a": elf_header(183)[:12]},
        )
        self.assertFails("too small")

    def test_truncated_elf64_header_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            header_override={"arm64-v8a": elf_header(183)[:20]},
        )
        self.assertFails("too small")

    def test_elf_header_short_of_64_bytes_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["x86_64"],
            ["x86_64"],
            header_override={"x86_64": elf_header(62)[:63]},
        )
        self.assertFails("too small")

    def test_bad_elf_identification_version_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["arm64-v8a"],
            ["arm64-v8a"],
            header_override={"arm64-v8a": elf_header(183, ei_version=0)},
        )
        self.assertFails("ei_version")

    def test_bad_elf_e_version_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["x86_64"],
            ["x86_64"],
            header_override={"x86_64": elf_header(62, e_version=2)},
        )
        self.assertFails("e_version")

    def test_non_shared_elf_object_fails(self):
        names = write_valid_dist(self.dist)
        make_apk(
            self.dist / names["universal"],
            ["arm64-v8a", "x86_64"],
            header_override={"arm64-v8a": elf_header(183, e_type=1)},
        )
        self.assertFails("shared object")

    def test_duplicate_zip_entry_fails(self):
        names = write_valid_dist(self.dist)
        apk = self.dist / names["arm64-v8a"]
        header = elf_header(183)
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                for lib in REQUIRED_LIBS:
                    zf.writestr("lib/arm64-v8a/" + lib, header)
                zf.writestr("lib/arm64-v8a/" + REQUIRED_LIBS[0], header)
        self.assertFails("duplicate zip entry")

    def test_duplicate_apk_kind_fails(self):
        names = write_valid_dist(self.dist)
        (self.dist / names["universal"]).unlink()
        make_apk(self.dist / ("PicaComic-%s-arm64-v8a.apk" % "2.0.0"), ["arm64-v8a"])
        self.assertFails("duplicate apk kind")

    def test_apk_directory_entry_fails(self):
        names = write_valid_dist(self.dist)
        (self.dist / names["universal"]).unlink()
        (self.dist / names["universal"]).mkdir()
        self.assertFails("not a regular file")

    def test_truncated_zip_fails(self):
        names = write_valid_dist(self.dist)
        apk = self.dist / names["universal"]
        data = apk.read_bytes()
        apk.write_bytes(data[: len(data) // 2])
        self.assertFails("invalid zip/apk")

    def test_crc_corruption_fails(self):
        names = write_valid_dist(self.dist)
        apk = self.dist / names["x86_64"]
        marker = b"CRC_PAYLOAD_MARKER_1234567890"
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_STORED) as zf:
            for lib in REQUIRED_LIBS:
                payload = elf_header(62) + marker
                zf.writestr("lib/x86_64/" + lib, payload)
        data = apk.read_bytes()
        idx = data.find(marker)
        self.assertNotEqual(idx, -1)
        corrupted = bytearray(data)
        corrupted[idx] ^= 0xFF
        apk.write_bytes(bytes(corrupted))
        self.assertFails("crc")

    def test_missing_directory_fails(self):
        self.dist = self.root / "does-not-exist"
        self.assertFails("does not exist")

    def test_path_is_file_fails(self):
        file_path = self.root / "not-a-dir"
        file_path.write_text("x", encoding="utf-8")
        self.dist = file_path
        self.assertFails("not a directory")

    def test_empty_directory_fails(self):
        self.assertFails("expected exactly 3")

    def test_bad_arguments_fail(self):
        proc = subprocess.run(
            [sys.executable, str(SCRIPT)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn(b"usage", proc.stderr.lower())


if __name__ == "__main__":
    unittest.main()
