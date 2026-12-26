#!/usr/bin/env bash
# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

# Check that run_ghdl.sh rejects simulations stopped by a GHDL watchdog.
# Each case runs the real runner on a temporary copy with one modified
# testbench. The unmodified suite is covered by running run_ghdl.sh itself.

set -euo pipefail

script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/lm_spi-runner-test.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
failures=0

replace_line() {
  local file=$1
  local original=$2
  local replacement=$3

  if [[ $(grep -Fxc -- "$original" "$file") != 1 ]]; then
    printf "Expected exactly one line '%s' in %s.\n" "$original" "$file" >&2
    exit 1
  fi
  awk -v original="$original" -v replacement="$replacement" \
    '$0 == original { print replacement; next } { print }' "$file" >"$file.new"
  mv -- "$file.new" "$file"
}

check_rejected() {
  local name=$1
  local testbench=$2
  local original=$3
  local replacement=$4
  local fixture="$scratch/$name"
  local output="$scratch/$name.txt"
  local expected
  local runner_status=0
  local accepted=true
  shift 4

  mkdir -- "$fixture"
  cp -R -- "$repo_root/src" "$repo_root/sim" "$repo_root/examples" "$fixture/"
  replace_line "$fixture/sim/$testbench.vhd" "$original" "$replacement"
  bash "$fixture/sim/run_ghdl.sh" >"$output" 2>&1 || runner_status=$?

  if ((runner_status == 0)); then
    printf '%s: the runner reported success.\n' "$name" >&2
    accepted=false
  fi
  for expected in "$@"; do
    if ! grep -Fq -- "$expected" "$output"; then
      printf "%s: missing runner output '%s'.\n" "$name" "$expected" >&2
      accepted=false
    fi
  done
  if [[ "$accepted" == true ]]; then
    printf 'Runner rejection confirmed: %s\n' "$name"
  else
    tail -n 5 -- "$output" >&2
    failures=$((failures + 1))
  fi
}

check_rejected delta-stop-after-pass tb_lm_spi_slave \
  "    finish;" \
  "    loop wait for 0 ns; end loop;" \
  "PASS: mode=0" "by --stop-delta" \
  "ended with an assertion or simulation watchdog."

check_rejected time-stop-after-pass tb_lm_spi_slave \
  "    finish;" \
  "    wait;" \
  "PASS: mode=0" "by --stop-time" \
  "ended with an assertion or simulation watchdog."

# GHDL exits successfully after a watchdog stop, so add the diagnostic text to
# an expected assertion failure to reach the second watchdog check.
check_rejected delta-stop-with-expected-failure tb_lm_spi_slave_invalid \
  "  signal s_clk : std_logic := '0';" \
  "  signal s_clk : std_logic := '0'; function f_note return boolean is begin report \"simulation stopped @20ns by --stop-delta=5000\"; return true; end function; constant C_NOTE : boolean := f_note;" \
  "SPI transfer width needs to be 8 bits minimum" "by --stop-delta" \
  "Invalid generic check failed for an unexpected reason."

if ((failures != 0)); then
  printf '%s runner watchdog test(s) failed.\n' "$failures" >&2
  exit 1
fi
printf '%s\n' "Runner watchdog tests passed."
