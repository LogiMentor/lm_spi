#!/usr/bin/env bash
# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

ghdl_bin=${GHDL:-ghdl}
script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
work_dir="$script_dir/work-ghdl-posix"

mkdir -p "$work_dir"
cd "$work_dir"

"$ghdl_bin" -a --std=08 "--workdir=$work_dir" \
  "$repo_root/src/lm_spi_slave.vhd" \
  "$script_dir/tb_lm_spi_slave_selfcheck.vhd"

"$ghdl_bin" -e --std=08 "--workdir=$work_dir" \
  tb_lm_spi_slave_selfcheck

test_cases=(
  "0 1 8 '0'"
  "1 1 8 '0'"
  "2 1 16 '0'"
  "3 1 32 '0'"
  "0 0 8 '0'"
  "1 0 9 '0'"
  "2 0 12 '1'"
  "3 0 16 '1'"
)

for test_case in "${test_cases[@]}"; do
  read -r mode direction width select_level <<< "$test_case"
  printf 'Running mode=%s, direction=%s, width=%s, select=%s\n' \
    "$mode" "$direction" "$width" "$select_level"

  "$ghdl_bin" -r --std=08 "--workdir=$work_dir" \
    tb_lm_spi_slave_selfcheck \
    "-gg_mode=$mode" \
    "-gg_shift_dir=$direction" \
    "-gg_n=$width" \
    "-gg_ssel_level=$select_level" \
    --assert-level=error
done

"$ghdl_bin" --synth --std=08 "--workdir=$work_dir" lm_spi_slave \
  > /dev/null

printf '%s\n' "All lm_spi_slave tests and the GHDL synthesis check passed."
