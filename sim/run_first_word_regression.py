#!/usr/bin/env python3
# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

"""Check the first TX word of the slave with skew injected on its clock-domain crossings.

The delays exist only in a temporary copy of the RTL. They model routing skew and
uncertain synchronizer samples. They do not model metastability.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "sim"
SLAVE = ROOT / "src/lm_spi_slave.vhd"
RTL = ("lm_spi_master_pkg.vhd", "lm_spi_master.vhd")
FAILURE = re.compile(r"\((?:assert(?:ion)?|report) (?:error|failure)\):|simulation stopped (?:@\S+ )?by --stop-|"
                     r":(?:error|failure):|\bghdl\S*:\s*error:", re.IGNORECASE)

# Every signal that crosses between spi_sck_i, spi_ssel_i, and clk_i for a TX word,
# with one delayed copy for each group of registers that reads it.
DELAYED = {
    "x_req_cdc": "s_tx_req_toggle", "x_req_data": "s_tx_req_toggle", "x_req_miso": "s_tx_req_toggle",
    "x_data": "s_di_reg", "x_data_miso": "s_di_reg", "x_ssel": "spi_ssel_i", "x_first": "s_tx_first_word",
}


# A longer delay on release than on assertion shortens the inactive pulse, as an
# uncertain first sample does.
RELEASE = "g_x_release"


def replace(source: str, pattern: str, replacement: str, count: int) -> str:
    result, found = re.subn(pattern, replacement, source)
    if found != count:
        raise RuntimeError(f"expected {count} matches in the slave RTL, found {found}: {pattern}")
    return result


def add_delays(source: str) -> str:
    """Return a simulation-only slave whose crossing signals reach each reader separately."""
    generics = "".join(f"    g_{name} : time := 0 ns;\n" for name in (*DELAYED, RELEASE[2:]))
    source = replace(source, r"(entity lm_spi_slave is\n  generic \(\n)", rf"\g<1>{generics}", 1)
    signals = "".join(f"  signal {name} : std_logic;\n" for name in DELAYED if DELAYED[name] != "s_di_reg")
    signals += "  signal x_data, x_data_miso : std_logic_vector(g_data_width - 1 downto 0);\n"
    source = replace(source, r"(\n  procedure p_tx_state_edge\()", rf"\n{signals}\g<1>", 1)
    drivers = "".join(f"  {name} <= transport {signal} after g_{name};\n"
                      for name, signal in DELAYED.items() if name != "x_ssel")
    drivers += (f"  x_ssel <= transport spi_ssel_i after g_x_ssel when spi_ssel_i = g_ssel_active_level\n"
                f"    else spi_ssel_i after g_x_ssel + {RELEASE};\n")
    source = replace(source, r"\nbegin\n  --=+\n", rf"\g<0>{drivers}", 1)

    clk_side, change_side = source.split("  gen_tx_change_rising :")
    sck_side, miso_side = change_side.split("  proc_tx_gen : process(")
    clk_side = replace(clk_side, r"(\bs_ssel_d +<= )spi_ssel_i;", r"\g<1>x_ssel;", 1)
    clk_side = replace(clk_side, r"(\bs_tx_first_d +<= )s_tx_first_word;", r"\g<1>x_first;", 1)
    sck_side = replace(sck_side, r"(s_tx_underflow_toggle, )s_tx_req_toggle\b", r"\g<1>x_req_cdc", 2)
    sck_side = replace(sck_side, r"\bs_di_reg, s_tx_req_toggle\b", "x_data, x_req_data", 2)
    if re.search(r"\b(?:s_tx_req_toggle|s_di_reg)\b", sck_side):
        raise RuntimeError("the slave has an SCK-domain reader without an injected delay")
    miso_side = replace(miso_side, r"\bs_tx_req_toggle\b", "x_req_miso", 2)
    miso_side = replace(miso_side, r"\bs_di_reg\b", "x_data_miso", 2)
    return clk_side + "  gen_tx_change_rising :" + sck_side + "  proc_tx_gen : process(" + miso_side


# Delays in picoseconds for a 10 ns clk_i. The late sets use nearly the whole
# one-period budget of constraints/README.md on both sides of the crossing.
SKEWS = {
    "none": {},
    "late acknowledge request": {"req_cdc": 3000, "req_miso": 500, "data": 1000, "data_miso": 1000},
    "late data request": {"req_data": 3000, "req_miso": 3000},
    "late select": {"ssel": 9900, "req_cdc": 9000, "req_data": 8000, "req_miso": 8000,
                    "data": 9000, "data_miso": 9000},
    "late first-word state": {"first": 9900, "req_cdc": 8000, "req_data": 9000, "req_miso": 9000,
                              "data": 9000, "data_miso": 9000},
    "late synchronizers": {"ssel": 9900, "first": 9900, "req_cdc": 9000, "req_data": 9000, "req_miso": 9000},
    "uncertain release": {"release": 9900, "req_cdc": 9000, "req_data": 9000, "req_miso": 9000,
                          "data": 9000, "data_miso": 9000},
    # The CPHA 0 condition is the stricter one.
    "slow MISO": {"ssel": 9900, "req_cdc": 9000, "req_data": 5000, "req_miso": 23000,
                  "data": 9000, "data_miso": 22000},
}
# Bit order, width, select level, and SCK half-period in picoseconds.
SHAPES = (("true", 8, 0, 30000), ("false", 9, 1, 12007), ("true", 32, 1, 8011), ("false", 13, 0, 5203))


def first_word_jobs(cases: int, short_setup: bool = False):
    for number, skew in enumerate(SKEWS):
        for mode in range(4):
            msb_first, width, level, half = SHAPES[(number + mode) % len(SHAPES)]
            flag = str(short_setup).lower()
            yield ("tb_lm_spi_slave_first_word",
                   f"{skew}, mode {mode}, {width} bits{', short setup' if short_setup else ''}",
                   f"PASS: SPI slave first TX word, mode={mode} short_setup={flag}",
                   {"mode": mode, "msb_first": msb_first, "data_width": width, "ssel_active_level": f"'{level}'",
                    "sck_half_ps": half, "short_setup": flag, "cases": cases, "seed": 100 * number + mode + 1,
                    **{f"{name}_ps": value for name, value in SKEWS[skew].items()}})


def stress_jobs(transfers: int):
    for number, skew in enumerate(SKEWS):
        for mode in range(4):
            msb_first, width, level, half = SHAPES[(number + mode + 1) % len(SHAPES)]
            yield ("tb_lm_spi_slave_tx_stress", f"{skew}, mode {mode}, {width} bits",
                   f"PASS: SPI slave TX stress, mode={mode}",
                   {"mode": mode, "msb_first": msb_first, "data_width": width, "ssel_active_level": f"'{level}'",
                    "sck_half_ps": half, "transfers": transfers, "seed": 100 * number + mode + 1,
                    **{f"{name}_ps": value for name, value in SKEWS[skew].items()}})


def integration_jobs():
    for mode in range(4):
        yield ("tb_lm_spi_master_slave_late", f"mode {mode}",
               f"PASS: SPI master and late slave word, mode={mode}", {"mode": mode})


BENCHES = ("tb_lm_spi_slave_first_word", "tb_lm_spi_slave_tx_stress", "tb_lm_spi_master_slave_late")


def run(arguments, directory: Path) -> subprocess.CompletedProcess:
    return subprocess.run(arguments, cwd=directory, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          encoding="utf-8", errors="replace", timeout=120, check=False)


def analyze(ghdl: str, directory: Path, source: str) -> None:
    """Analyze the delayed slave and every bench in an empty directory."""
    slave = directory / "lm_spi_slave_delayed.vhd"
    slave.write_text(add_delays(source), encoding="utf-8", newline="\n")
    files = [str(slave), *(str(ROOT / "src" / name) for name in RTL), *(str(SIM / f"{name}.vhd") for name in BENCHES)]
    commands = [["-a", "--std=08", *files], *(["-e", "--std=08", bench] for bench in BENCHES)]
    for command in commands:
        result = run([ghdl, *command], directory)
        if result.returncode:
            raise RuntimeError(f"GHDL {command[0]} failed:\n{result.stdout}")


def simulate(ghdl: str, directory: Path, job) -> str:
    """Run one job and return an empty string or the reason of the failure."""
    bench, _, marker, generics = job
    result = run([ghdl, "-r", "--std=08", bench, *(f"-gg_{name}={value}" for name, value in generics.items()),
                  "--ieee-asserts=disable", "--assert-level=error", "--stop-time=50ms"], directory)
    if result.returncode or FAILURE.search(result.stdout) or result.stdout.count(marker) != 1:
        return result.stdout.strip() or f"exit status {result.returncode} without output"
    return ""


def run_jobs(ghdl: str, source: str, jobs) -> list:
    """Return (job, failure) for every job, on one temporary copy of the slave."""
    with tempfile.TemporaryDirectory(prefix="lm_spi-first-word-") as name:
        directory = Path(name)
        analyze(ghdl, directory, source)
        with ThreadPoolExecutor(min(os.cpu_count() or 1, 8)) as executor:
            return list(zip(jobs, executor.map(lambda job: simulate(ghdl, directory, job), jobs)))


def all_jobs(cases: int, transfers: int) -> list:
    return [*first_word_jobs(cases), *first_word_jobs(cases, True), *stress_jobs(transfers), *integration_jobs()]


def find_ghdl(name: str) -> str:
    ghdl = shutil.which(name)
    if not ghdl:
        raise RuntimeError(f"GHDL command '{name}' was not found")
    return str(Path(ghdl).resolve())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ghdl", default=os.environ.get("GHDL", "ghdl"))
    parser.add_argument("--cases", type=int, default=1500, help="cases per first-word simulation")
    parser.add_argument("--transfers", type=int, default=1500, help="transfers per stress simulation")
    options = parser.parse_args()
    try:
        results = run_jobs(find_ghdl(options.ghdl), SLAVE.read_text(encoding="utf-8"),
                           all_jobs(options.cases, options.transfers))
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        return 1
    failures = 0
    for (bench, label, _, _), failure in results:
        print(f"{'FAIL' if failure else 'PASS'}: {bench} ({label})")
        if failure:
            failures += 1
            print(failure)
    print(f"First-word regression: {len(results) - failures} passed, {failures} failed.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
