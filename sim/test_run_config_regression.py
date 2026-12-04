# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

import contextlib
import io
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

from run_config_regression import run, verify_marker, verify_synthesis


class SynthesisTests(unittest.TestCase):
    def test_rejects_multiplication_and_division(self):
        for expression in (
            "a * b", "a*b", "a* b", "a *b",
            "a / b", "a/b", "a/ b", "a /b",
            "(a+b)*data(0)", "items(i)/(a+b)",
            "integer'(a)*b", "\\left/right\\*a",
        ):
            with self.subTest(expression=expression):
                netlist = f"if rising_edge(clk_i) then result <= {expression}; end if;"
                with self.assertRaisesRegex(RuntimeError, "runtime multiplication or division"):
                    verify_synthesis(netlist)

    def test_accepts_non_arithmetic_contexts_and_other_operators(self):
        netlist = r"""
        -- a * b, a/b and rising_edge(other_clock)
        if rising_edge(clk_i) then
            result <= a/=b and b /= c;
            power <= 2**3;
            letter <= character '('*');
            punctuation <= \letter/type\'('/');
            quote <= '"';
            report "value -- ""a*b"" and a / b and rising_edge(other_clock)";
            report %alternate %% a/b * b%;
            \signal*/name\\with/slash\ <= true;
        end if;
        """
        verify_synthesis(netlist)

    def test_accepts_ghdl_packed_rx_word_selection(self):
        for select in (
            "rx <= s_rx_words (to_integer ( (1 => n101)) * 32 + 31 downto to_integer ( (1 => n101)) * 32);",
            "padded <= (31 downto 0 => 'X') & s_rx_words;\n"
            "rx <= padded (to_integer (unsigned (sel)) * 32 + 31 downto to_integer (unsigned (sel)) * 32);",
        ):
            verify_synthesis(f"if rising_edge(clk_i) then {select} end if;")

    def test_packed_rx_exception_still_rejects_other_arithmetic(self):
        selection = "rx <= s_rx_words (to_integer(unsigned(sel)) * 32 + 31 downto to_integer(unsigned(sel)) * 32);"
        for wrong in (
            selection.replace("s_rx_words", "delay_table"),
            selection.replace("* 32", "* 16"),
            selection.replace("+ 31", "+ 30"),
            selection.replace("downto to_integer(unsigned(sel))", "downto to_integer(unsigned(other_sel))"),
            selection + " period <= clock_hz / spi_hz;",
        ):
            with self.subTest(wrong=wrong), self.assertRaisesRegex(RuntimeError, "runtime multiplication or division"):
                verify_synthesis(f"if rising_edge(clk_i) then {wrong} end if;")

    def test_still_rejects_unexpected_clocks(self):
        with self.assertRaisesRegex(RuntimeError, "expected only clk_i clocked logic"):
            verify_synthesis("if rising_edge(other_clock) then result <= a /= b; end if;")


class RunnerTests(unittest.TestCase):
    def test_exactly_one_complete_success_marker(self):
        marker = "JSON-generated SPI frame self-check passed"
        verify_marker(f"path:1:2:@3ms:(report note): {marker}\n", marker)
        for bad in ("", "prefix " + marker, marker + " extra", f"{marker}\n{marker}\n"):
            with self.subTest(bad=bad), self.assertRaisesRegex(RuntimeError, "exactly one literal success marker"):
                verify_marker(bad, marker)

    def test_nonzero_process_status_remains_failure_after_marker(self):
        result = subprocess.CompletedProcess(["ghdl"], 7, "success marker\n", "error detail\n")
        stderr = io.StringIO()
        with patch("run_config_regression.subprocess.run", return_value=result), contextlib.redirect_stderr(stderr):
            with self.assertRaisesRegex(RuntimeError, "ghdl exited with status 7"):
                run(["ghdl"], Path.cwd(), stdout_only=True)
        self.assertEqual(stderr.getvalue(), "success marker\nerror detail\n")

    def test_successful_synthesis_uses_only_stdout(self):
        result = subprocess.CompletedProcess(["ghdl"], 0, "netlist", "synthesis diagnostics")
        with patch("run_config_regression.subprocess.run", return_value=result) as process:
            self.assertEqual(run(["ghdl"], Path.cwd(), stdout_only=True), "netlist")
        self.assertEqual(process.call_args.kwargs["timeout"], 120)
        self.assertEqual(process.call_args.kwargs["stderr"], subprocess.PIPE)
