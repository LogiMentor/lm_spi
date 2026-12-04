# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

import contextlib
import io
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

from run_config_regression import run, simulate, verify_marker, verify_synthesis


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
        -- a * b, a/b, rising_edge(other_clock), falling_edge(other_clock), other_clock'event
        if rising_edge(clk_i) then
            result <= a/=b and b /= c;
            power <= 2**3;
            letter <= character '('*');
            punctuation <= \letter/type\'('/');
            quote <= '"';
            report "value -- ""a*b"" and a / b and rising_edge(other_clock) and other_clock'event";
            report %alternate %% a/b * b and FaLLiNg_EdGe(b)%;
            \signal*/name\\with/slash\ <= string'("wait until a'event");
            \falling_edge\ <= true;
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

    def test_accepts_multiple_processes_with_the_system_clock(self):
        verify_synthesis("""
            process (clk_i) begin if rising_edge(clk_i) then q <= d; end if; end process;
            process (CLK_I) begin if RISING_EDGE (CLK_I) then s <= t; end if; end process;
        """)

    def test_rejects_additional_rising_clock_or_unexpected_expression(self):
        for expression in ("rising_edge(other_clk)", "RiSiNg_EdGe(clk_i and enable)", "rising_edge(clk_i(0))"):
            with self.subTest(expression=expression):
                with self.assertRaisesRegex(RuntimeError, "expected only clk_i clocked logic"):
                    verify_synthesis(f"if rising_edge(clk_i) then null; end if; if {expression} then null; end if;")

    def test_rejects_additional_falling_or_event_clock(self):
        for construct in (
            "if falling_edge(other_clk) then null; end if;",
            "if other_clk'event and other_clk = '1' then null; end if;",
            "if FaLLiNg_EdGe(CLK_I) then null; end if;",
            "if OTHER_CLK 'EvEnT then null; end if;",
            "if not other_clk'StAbLe then null; end if;",
            "WaIt until other_clk = '1';",
        ):
            with self.subTest(construct=construct):
                with self.assertRaisesRegex(RuntimeError, "unexpected clock construct"):
                    verify_synthesis(f"if rising_edge(clk_i) then null; end if; {construct}")

    def test_requires_clocked_logic_outside_comments_and_literals(self):
        with self.assertRaisesRegex(RuntimeError, "expected only clk_i clocked logic"):
            verify_synthesis('-- if rising_edge(clk_i) then\nreport "rising_edge(clk_i)";')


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


class SimulationTests(unittest.TestCase):
    marker = "JSON-generated SPI frame self-check passed"
    success_note = f"tb.vhd:3:15:@200ns:(report note): {marker}\n"
    watchdog_diagnostics = (
        "ghdl:info: simulation stopped @3096us by --stop-delta=5000",
        "ghdl-mcode:info: simulation stopped @20ns by --stop-delta=5000",
        "simulation stopped @20ns by --stop-delta=5000",
        "ghdl:info: simulation stopped by --stop-time @40ms",
        r"C:\Program Files\GHDL\bin\ghdl-mcode.exe:info: simulation stopped @20ns by --stop-delta=5000",
        "D:/GHDL/bin/ghdl.exe:info: simulation stopped by --stop-time @40ms",
    )

    def simulate_with_result(self, output, status=0):
        empty = subprocess.CompletedProcess(["ghdl"], 0, "")
        result = subprocess.CompletedProcess(["ghdl"], status, output)
        with patch("run_config_regression.subprocess.run", side_effect=(empty, empty, result)) as process:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                simulate("ghdl", Path.cwd(), "tb", self.marker)
        return process.call_args

    def test_accepts_success_marker_and_ordinary_report_text(self):
        note = ('tb.vhd:1:2:@0ms:(report note): diagnostic examples (assertion error): '
                'tb.vhd:1:2:@0ms:(report failure): and simulation stopped by --stop-time\n')
        call = self.simulate_with_result(note + self.success_note)
        self.assertIn("--assert-level=error", call.args[0])
        self.assertIn("--stop-time=40ms", call.args[0])
        self.assertEqual(call.kwargs["timeout"], 120)

    def test_rejects_unexpected_assertion_after_success_marker(self):
        output = self.success_note + r"C:\test path\tb.vhd:7:1:@20ns:(assertion error): injected" + "\n"
        with self.assertRaisesRegex(RuntimeError, "reported a GHDL error, failure, or simulation watchdog"):
            self.simulate_with_result(output)

    def test_rejects_watchdog_diagnostics_after_success_with_zero_exit(self):
        for diagnostic in self.watchdog_diagnostics:
            with self.subTest(diagnostic=diagnostic):
                with self.assertRaisesRegex(RuntimeError, "reported a GHDL error, failure, or simulation watchdog"):
                    self.simulate_with_result(f"{self.success_note}{diagnostic}\n", status=0)

    def test_accepts_watchdog_text_in_report_notes(self):
        for diagnostic in self.watchdog_diagnostics:
            with self.subTest(diagnostic=diagnostic):
                self.simulate_with_result(f"{self.success_note}tb.vhd:4:15:@201ns:(report note): {diagnostic}\n")

    def test_rejects_other_failure_diagnostics_and_simulation_watchdogs(self):
        for diagnostic in (
            "tb.vhd:7:1:@20ns:(assertion failure): injected",
            "tb.vhd:7:1:@20ns:(assert error): injected",
            "tb.vhd:7:1:@20ns:(report error): injected",
            "tb.vhd:7:1:@20ns:(report failure): injected",
            "tb.vhd:7:1:error: injected",
            "ghdl:error: simulation failed",
            r"C:\tool path\ghdl-mcode.exe:error: assertion failed",
            "/tmp/tool path/ghdl-mcode:info: simulation stopped by --stop-time @40ms",
            "ghdl:info: simulation stopped by --stop-delta @20ns",
        ):
            with self.subTest(diagnostic=diagnostic):
                with self.assertRaisesRegex(RuntimeError, "reported a GHDL error, failure, or simulation watchdog"):
                    self.simulate_with_result(f"{diagnostic}\n{self.success_note}")

    def test_rejects_nonzero_exit_with_marker(self):
        with self.assertRaisesRegex(RuntimeError, "ghdl exited with status 7"):
            self.simulate_with_result(self.success_note, status=7)

    def test_rejects_missing_or_duplicate_markers(self):
        for output in ("", self.success_note * 2):
            with self.subTest(output=output), self.assertRaisesRegex(RuntimeError, "exactly one literal success marker"):
                self.simulate_with_result(output)

    def test_propagates_direct_process_timeout(self):
        empty = subprocess.CompletedProcess(["ghdl"], 0, "")
        timeout = subprocess.TimeoutExpired(["ghdl", "-r"], 120)
        with patch("run_config_regression.subprocess.run", side_effect=(empty, empty, timeout)) as process:
            with self.assertRaises(subprocess.TimeoutExpired):
                simulate("ghdl", Path.cwd(), "tb", self.marker)
        self.assertEqual(process.call_args.kwargs["timeout"], 120)
