#!/usr/bin/env python3
# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

"""Check that the first-word regression detects defects inserted in temporary RTL copies."""

import os
import re
import unittest

from run_first_word_regression import SLAVE, add_delays, all_jobs, find_ghdl, run_jobs

# Only a self-check message counts as detection. A crash or a watchdog does not.
SELF_CHECK = re.compile(r"\b(?:FIRST_WORD|TX_STRESS|MASTER_SLAVE_LATE)_[A-Z_]+")

HOLD = r"if s_ssel_d2 /= g_ssel_active_level or s_tx_first_d2 = '0' then"

# Name, pattern, replacement, and number of matches in the slave RTL.
DEFECTS = (
    ("request never held", HOLD, "if true then", 1),
    ("select ignored", HOLD, "if s_tx_first_d2 = '0' then", 1),
    ("no release after the first-word decision", HOLD, "if s_ssel_d2 /= g_ssel_active_level then", 1),
    ("fixed select polarity", HOLD, "if s_ssel_d2 /= '0' or s_tx_first_d2 = '0' then", 1),
    ("inverted first-word state", HOLD, "if s_ssel_d2 /= g_ssel_active_level or s_tx_first_d2 = '1' then", 1),
    ("ready from the published request", r"(tx_ready_o <= '1' when )s_tx_load_toggle", r"\g<1>s_tx_req_toggle", 1),
    ("mailbox check from the published request", r"(tx_valid_i = '1' and )s_tx_load_toggle",
     r"\g<1>s_tx_req_toggle", 1),
    ("late select synchronizer", r"(\bs_ssel_d2 +<= )s_ssel_d;", r"\g<1>transport s_ssel_d after 20 ns;", 1),
    ("late first-word synchronizer", r"(\bs_tx_first_d2 +<= )s_tx_first_d;",
     r"\g<1>transport s_tx_first_d after 20 ns;", 1),
)


class FirstWordRegressionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ghdl = find_ghdl(os.environ.get("GHDL", "ghdl"))
        cls.source = SLAVE.read_text(encoding="utf-8")

    def test_accepts_repository_rtl(self):
        results = run_jobs(self.ghdl, self.source, all_jobs(300, 300))
        self.assertEqual([failure for _, failure in results if failure], [])

    def test_detects_defects(self):
        for name, pattern, replacement, count in DEFECTS:
            with self.subTest(defect=name):
                defective, found = re.subn(pattern, replacement, self.source)
                self.assertEqual(found, count)
                results = run_jobs(self.ghdl, defective, all_jobs(300, 300))
                benches = {}
                for (bench, _, _, _), failure in results:
                    self.assertTrue(not failure or SELF_CHECK.search(failure), failure)
                    benches.setdefault(bench, []).append(bool(failure))
                summary = ", ".join(f"{bench} {sum(failed)}/{len(failed)}" for bench, failed in benches.items())
                print(f"{name}: {summary} simulations failed")
                self.assertTrue(any(any(failed) for failed in benches.values()), summary)

    def test_rejects_unknown_rtl(self):
        with self.assertRaisesRegex(RuntimeError, "expected 1 matches"):
            add_delays(self.source.replace("s_tx_first_word;", "s_other;"))


if __name__ == "__main__":
    unittest.main()
