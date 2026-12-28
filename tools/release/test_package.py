"""Regression tests for the metadata checked before running a packaged executable."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import package_info
import verify_package


class PackageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_missing_and_stale_source_fingerprint(self):
        with self.assertRaisesRegex(ValueError, "Rebuild"):
            verify_package.check_source(self.root)
        marker = self.root / "SOURCE.sha256"
        marker.write_text("0" * 64)
        with self.assertRaisesRegex(ValueError, "Rebuild"):
            verify_package.check_source(self.root)
        marker.write_text(package_info.source_digest() + "\n")
        verify_package.check_source(self.root)

    def test_basic_package_requires_explicit_renderer(self):
        marker = self.root / "SOURCE.sha256"
        marker.write_text(package_info.source_digest(renderer="basic") + "\n")
        with self.assertRaisesRegex(ValueError, "mermaid"):
            verify_package.check_source(self.root)
        verify_package.check_source(self.root, "basic")
        marker.write_text(package_info.source_digest(renderer="mermaid") + "\n")
        with self.assertRaisesRegex(ValueError, "basic"):
            verify_package.check_source(self.root, "basic")

    def test_executable_must_match_requested_renderer(self):
        for expected, actual in [("mermaid", "basic"), ("basic", "mermaid"), ("mermaid", "")]:
            with self.subTest(expected=expected, actual=actual):
                with self.assertRaisesRegex(ValueError, "executable reported"):
                    verify_package.check_renderer(self.root, expected, actual)

    def test_renderer_notices_must_match_the_build(self):
        notice = self.root / "licenses/Mermaid.txt"
        notice.parent.mkdir()
        verify_package.check_renderer(self.root, "basic", "basic")
        with self.assertRaisesRegex(ValueError, "Missing licenses/Mermaid.txt"):
            verify_package.check_renderer(self.root, "mermaid", "mermaid")
        notice.write_text("outdated")
        with self.assertRaisesRegex(ValueError, "differs"):
            verify_package.check_renderer(self.root, "mermaid", "mermaid")
        notice.write_bytes((package_info.ROOT / "tools/mermaid/NOTICES.txt").read_bytes())
        verify_package.check_renderer(self.root, "mermaid", "mermaid")
        with self.assertRaisesRegex(ValueError, "Unexpected Mermaid.txt"):
            verify_package.check_renderer(self.root, "basic", "basic")

    def test_windows_zip_has_no_enclosing_directory(self):
        archive = self.root / "Odviser-windows-x64.zip"
        with zipfile.ZipFile(archive, "w") as package:
            package.writestr("SOURCE.sha256", package_info.source_digest() + "\r\n")
            package.writestr("licenses/SDL3.txt", "SDL")
        folder = verify_package.unpack(archive, self.root / "unpacked")
        verify_package.check_source(folder)
        self.assertEqual((folder / "licenses/SDL3.txt").read_text(), "SDL")

    def test_linux_minimums_use_required_versions_across_all_libraries(self):
        (self.root / "lib").mkdir()
        (self.root / "lib/libSDL3.so.0").touch()
        executable = """Version needs section
  File: libc.so.6  Cnt: 1
  Name: GLIBC_2.9  Flags: none
"""
        library = """Version definition section
  Name: GLIBC_9.0  Flags: none
Version needs section
  File: libc.so.6  Cnt: 1
  Name: GLIBC_2.39  Flags: none
  File: libxkbcommon.so.0  Cnt: 2
  Name: V_1.10.0  Flags: none
  Name: V_1.9.0  Flags: none
  File: libother.so.1  Cnt: 1
  Name: V_8.0.0  Flags: none
"""
        with patch("package_info.subprocess.check_output", side_effect=[executable, library]):
            self.assertEqual(package_info.linux_requirements(self.root),
                             "This build requires glibc 2.39 and libxkbcommon 1.10.0 or newer.")

    def test_missing_glibc_requirement_fails_packaging(self):
        with patch("package_info.subprocess.check_output", return_value=""):
            with self.assertRaisesRegex(ValueError, "glibc"):
                package_info.linux_requirements(self.root)
