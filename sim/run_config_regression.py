#!/usr/bin/env python3
# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

"""Run the generator unit tests, VHDL-93 synthesis, and resolved-bus tests."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "sim"
VHDL_NON_CODE = re.compile(
    r"--[^\r\n]*"
    r'|"(?:[^"\r\n]|"")*"|%(?:[^%\r\n]|%%)*%'
    r"|\\(?:[^\\\r\n]|\\\\)*\\(?:\s*'(?=\s*\())?"
    # Consume the tick of a qualified expression before looking for a character literal.
    r"|\b[A-Za-z]\w*\s*'(?=\s*\()|'[^\r\n]'"
)


# GHDL 6 emits a constant stride when selecting a packed 32-bit RX word.
RX_WORD_SELECT = re.compile(
    r"\b\w+\s*<=\s*(?P<vector>\w+)\s*\(\s*"
    r"(?P<index>to_integer\s*\(\s*(?:unsigned\s*\(\s*\w+\s*\)|\(\s*\d+\s*=>\s*\w+\s*\))\s*\))"
    r"\s*\*\s*32\s*\+\s*31\s+downto\s*(?P=index)\s*\*\s*32\s*\)\s*;",
    re.IGNORECASE,
)


def run(arguments, directory, *, stdout_only=False):
    result = subprocess.run(
        arguments, cwd=directory, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE if stdout_only else subprocess.STDOUT,
        encoding="utf-8", errors="replace", timeout=120, check=False,
    )
    if result.returncode:
        print(result.stdout + (result.stderr or ""), end="", file=sys.stderr)
        raise RuntimeError(f"{Path(arguments[0]).name} exited with status {result.returncode}")
    return result.stdout


def verify_synthesis(netlist: str) -> None:
    source = VHDL_NON_CODE.sub(" ", netlist)
    def packed_rx_selection(match: re.Match[str]) -> str:
        # GHDL may pad the original RX words with one unused word before indexing.
        vector = match["vector"].lower()
        padded = rf"\b{re.escape(vector)}\s*<=\s*\(\s*31\s+downto\s+0\s*=>\s*\)\s*&\s*s_rx_words\s*;"
        return " " if vector == "s_rx_words" or re.search(padded, source, re.IGNORECASE) else match[0]

    arithmetic = RX_WORD_SELECT.sub(packed_rx_selection, source)
    # Exponentiation and inequality are distinct tokens.
    if re.search(r"(?<!\*)\*(?!\*)|/(?![=])", arithmetic):
        raise RuntimeError("unexpected runtime multiplication or division in the synthesized top")
    clocks = set(re.findall(r"rising_edge\s*\(\s*(\w+)", source, re.IGNORECASE))
    if clocks != {"clk_i"}:
        raise RuntimeError(f"expected only clk_i clocked logic, found {sorted(clocks)}")


def simulate(ghdl: str, directory: Path, bench: str, marker: str, *generics: str) -> None:
    run([ghdl, "-a", "--std=93", str(SIM / f"{bench}.vhd")], directory)
    run([ghdl, "-e", "--std=93", bench], directory)
    output = run([ghdl, "-r", "--std=93", bench, *generics,
                  "--assert-level=error", "--stop-time=40ms"], directory)
    print(output, end="")
    verify_marker(output, marker)


def verify_marker(output: str, marker: str) -> None:
    pattern = rf"(?:[^\n]*\(report note\): )?{re.escape(marker)}"
    matches = re.findall(rf"^{pattern}$", output, re.MULTILINE)
    if output.count(marker) != 1 or len(matches) != 1:
        raise RuntimeError(f"expected exactly one literal success marker: {marker}")


def analyze(ghdl: str, scratch: Path, label: str, source: Path) -> Path:
    directory = scratch / label
    directory.mkdir()
    generator = ROOT / "tools/gen_spi_config.py"
    package = directory / "board_config_pkg.vhd"
    print(run([sys.executable, "-B", str(generator), "generate", str(source),
               "--output", str(package)], directory), end="")
    rtl = [str(ROOT / "src" / name) for name in (
        "lm_spi_master_pkg.vhd", "lm_spi_seq_pkg.vhd", "lm_spi_master.vhd", "lm_spi_sequencer.vhd",
    )]
    top = str(SIM / "generated_config_top.vhd")
    run([ghdl, "-a", "--std=93", *rtl, str(package), top], directory)
    return directory


def synthesize(ghdl: str, directory: Path) -> None:
    # Keep filesystem paths in GHDL diagnostics out of the VHDL lexer.
    netlist = run([ghdl, "--synth", "--std=93", "generated_config_top"], directory, stdout_only=True)
    verify_synthesis(netlist)
    print(f"VHDL-93 synthesis passed ({directory.name}). Only clk_i clocks the netlist, "
          "and no runtime timing multiplication or division was found.")


def boundary_fixture(scratch: Path, wide: bool) -> Path:
    register = 0x9B if wide else 0x96
    count = 256 if wide else 1
    tx = [{"field": "address"}]
    if wide:
        tx = [{"constant": "0x9601234589ABCDEF12345678", "bits": 96}, *tx, {"constant": 0, "bits": 24}]
    device = {
        "spi_freq_hz": 50000, "msb_first": not wide, "register_address_bits": 8,
        "register_data_bits": 32 if wide else 8,
        "access": {"read": {"tx": tx, "rx": {"offset_bits": 5 if wide else 0}}},
    }
    if wide:
        device["register_data_byte_order"] = "msb_first"
    read = {"op": "read", "device": f"d{count - 1}", "register": register, "id": 255 if wide else 254}
    operations = [read]
    if not wide:
        first_read = {**read, "register": 0x43, "id": 253}
        operations = [{"op": "delay", "delay_ms": 0}] * 252 + [first_read, read]
    root = {
        "schema_version": 1, "protocol": "spi", "name": "board_config", "clk_freq_hz": 100000,
        "devices": {f"d{index}": {**device, "chip_select": index} for index in reversed(range(count))},
        "configuration": operations,
    }
    source = scratch / ("wide.json" if wide else "high_pc.json")
    source.write_bytes((json.dumps(root) + "\n").encode("utf-8"))
    return source


def verify_error_sources(source: Path, directory: Path) -> None:
    listing = run([sys.executable, "-B", str(ROOT / "tools/gen_spi_config.py"), "inspect", str(source)], directory)
    for pc, source_path, opcode in ((2, "configuration[0].verify", "VERIFY"), (5, "configuration[2]", "WAIT_UNTIL")):
        if not re.search(rf"^\s*{pc}  {re.escape(source_path)}  +{opcode}\b", listing, re.MULTILINE):
            raise RuntimeError(f"incorrect inspected SOURCE for terminal PC {pc}")
        print(f"Verified terminal PC {pc} SOURCE {source_path}")


def regression(ghdl: str, scratch: Path) -> None:
    for folder, pattern in (("tools", "test_gen_spi_config.py"), ("sim", "test_run_config_regression.py")):
        print(run([sys.executable, "-B", "-m", "unittest", "discover", "-s", folder, "-p", pattern], ROOT), end="")

    canonical = analyze(ghdl, scratch, "canonical board", ROOT / "examples/config/board_config.json")
    example = ROOT / "examples/sequencer/example_program_pkg.vhd"
    run([ghdl, "-a", "--std=93", str(example)], canonical)
    simulate(ghdl, canonical, "tb_lm_spi_generated_equivalence", "JSON-generated SPI board equivalence passed")
    synthesize(ghdl, canonical)

    board_json = SIM / "generated_board.json"
    board = analyze(ghdl, scratch, "physical board", board_json)
    run([ghdl, "-a", "--std=93", str(SIM / "spi_seq_register_model.vhd")], board)
    verify_error_sources(board_json, board)
    for case_number, description in enumerate(("periodic success", "automatic VERIFY failure", "poll timeout")):
        print(f"Running JSON-generated SPI board case {case_number} ({description})", flush=True)
        simulate(ghdl, board, "tb_lm_spi_generated", "JSON-generated SPI board self-check passed", f"-gg_case={case_number}")

    for case_number, (label, source) in enumerate((
        ("split fields and register groups", SIM / "generated_groups.json"),
        ("256 instructions", boundary_fixture(scratch, wide=False)),
        ("256 devices and 128-bit frame", boundary_fixture(scratch, wide=True)),
    )):
        print(f"Running JSON-generated SPI frame case {case_number} ({label})", flush=True)
        directory = analyze(ghdl, scratch, label, source)
        simulate(ghdl, directory, "tb_lm_spi_generated_frames", "JSON-generated SPI frame self-check passed",
                 f"-gg_case={case_number}")
        synthesize(ghdl, directory)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ghdl", default=os.environ.get("GHDL", "ghdl"), help="path to the GHDL executable")
    args = parser.parse_args()
    ghdl = shutil.which(args.ghdl)
    if ghdl is None:
        parser.exit(1, "GHDL is required for the generator regression. Put it on PATH or specify --ghdl.\n")
    try:
        with tempfile.TemporaryDirectory(prefix="lm spi config ") as directory:
            regression(str(Path(ghdl).resolve()), Path(directory))
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Generator regression failed: {error}", file=sys.stderr)
        return 1
    print("Generator regression passed. Temporary VHDL and GHDL artifacts removed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
