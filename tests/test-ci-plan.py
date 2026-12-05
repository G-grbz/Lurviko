#!/usr/bin/env python3
"""Protect CI selection against unsafe skips and missing comparisons."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest


script = Path(__file__).resolve().parents[1] / ".github/scripts/ci-plan.py"
spec = importlib.util.spec_from_file_location("ci_plan", script)
plan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plan)


class CiPlanTests(unittest.TestCase):
    def test_documentation_only(self):
        self.assertEqual(plan.select(["README.md", "docs/notes.md"]), ())

    def test_suites_follow_changes_and_share_the_qml_harness(self):
        self.assertEqual(plan.select(["src/fileoperations.cpp"]), ("core", "qml"))
        self.assertEqual(plan.select(["qml/components/SidebarShell.qml"]), ("appearance", "qml"))
        self.assertEqual(plan.select(["src/bitmapsubtitle.cpp", "src/musicmetadatamanager.h"]),
                         ("media", "qml"))
        self.assertEqual(plan.select(["src/sambasharemanager.cpp"]), ("desktop", "qml"))
        self.assertEqual(plan.select(["src/sambasharemanager.cpp", "src/fileoperations.cpp"]),
                         ("core", "desktop", "qml"))

    def test_unknown_and_shared_files_run_all_suites(self):
        for path in ("src/main.cpp", "qml/Main.qml", "CMakeLists.txt", ".github/workflows/ci.yml",
                     "tests/session_cleanup.py", "packaging/native/CPack.cmake", "unclassified"):
            self.assertEqual(plan.select([path]), plan.GROUPS)

    def test_missing_comparison_runs_all_suites(self):
        output = subprocess.check_output([sys.executable, str(script), "--mode", "integration",
                                          "--base", "0" * 40], text=True)
        self.assertIn("groups=" + ",".join(plan.GROUPS) + "\n", output)
        self.assertIn("debian:trixie", output)


if __name__ == "__main__":
    unittest.main()
