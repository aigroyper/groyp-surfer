#!/usr/bin/env python3
"""The memory benchmark's own parts: reading footprints, sorting processes, the WebKit script, the table."""

import os
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

import memory_bench as mb


class FootprintTests(unittest.TestCase):
    def test_reads_this_process(self):
        fp = mb.footprint(os.getpid())
        self.assertIsNotNone(fp)
        self.assertGreater(fp, 1_000_000)

    def test_tree_includes_the_app_itself(self):
        self.assertIn(os.getpid(), mb.process_tree(os.getpid()))

    def test_sample_totals_the_tree(self):
        s = mb.sample(os.getpid(), samples=1)
        self.assertGreater(s["total"], 0)
        self.assertGreaterEqual(s["total_all"], s["total"])
        self.assertIn("App", s["by_kind"])
        self.assertGreaterEqual(s["processes"], 1)


class KindTests(unittest.TestCase):
    def test_webkit_helpers(self):
        base = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
        self.assertEqual(mb.kind_of(base + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", 1, 2), "WebContent")
        self.assertEqual(mb.kind_of(base + "com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU", 1, 2), "GPU")
        self.assertEqual(mb.kind_of(base + "com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking", 1, 2), "Networking")

    def test_chromium_helpers_and_system_services(self):
        helpers = "/Applications/X.app/Contents/Frameworks/X Framework.framework/Helpers/"
        self.assertEqual(mb.kind_of(helpers + "X Helper (Renderer).app/Contents/MacOS/X Helper (Renderer)", 1, 2), "Renderer")
        self.assertEqual(mb.kind_of(helpers + "X Helper.app/Contents/MacOS/X Helper", 1, 2), "Helper")
        self.assertEqual(mb.kind_of("/System/Library/Frameworks/Metal.framework/XPCServices/MTLCompilerService.xpc/Contents/MacOS/MTLCompilerService", 1, 2), "System")
        self.assertEqual(mb.kind_of("/Applications/X.app/Contents/MacOS/X", 7, 7), "App")


class ScriptTests(unittest.TestCase):
    def test_webkit_script_marks_every_step_and_holds_after_each(self):
        script = mb.webkit_script(["https://a.test/", "https://b.test/"], settle=20, per_site=8, idle=120,
                                  memory_saver=False).split("|")
        marks = [c.split(":", 1)[1] for c in script if c.startswith("mark:")]
        self.assertEqual(marks, mb.STEPS)
        for i, c in enumerate(script):
            if c.startswith("mark:"):
                self.assertEqual(script[i + 1], f"wait:{mb.HOLD}", "the app waits while memory is sampled")
        self.assertEqual(script.count("newtab"), 1, "the first site uses the start tab")
        self.assertNotIn("sleepall", script)
        self.assertEqual(script[-1], "quit")

    def test_memory_saver_sleeps_tabs_after_the_loaded_reading(self):
        script = mb.webkit_script(["https://a.test/"], 1, 1, 1, memory_saver=True).split("|")
        self.assertLess(script.index("mark:loaded"), script.index("sleepall"))
        self.assertLess(script.index("sleepall"), script.index("mark:idle"))


class TableTests(unittest.TestCase):
    def test_median_per_browser_and_step(self):
        def run(browser, totals):
            return {"browser": browser, "steps": {s: {"total": t * 1_048_576, "processes": 4}
                                                  for s, t in zip(mb.STEPS, totals)}}
        text = mb.table([run("webkit", [100, 300, 280, 120]), run("webkit", [110, 310, 290, 130]),
                         run("webkit", [90, 900, 270, 110]), run("chromium", [200, 600, 550, 300])])
        lines = {l.split()[0]: l for l in text.splitlines()[2:]}
        self.assertIn("100 MB / 4 procs", lines["cold"])
        self.assertIn("310 MB / 4 procs", lines["loaded"], "the median, not the mean")
        self.assertIn("600 MB", lines["loaded"])
        self.assertIn("(n=3)", text)


if __name__ == "__main__":
    unittest.main()
