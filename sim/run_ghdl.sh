#!/usr/bin/env bash
# Copyright 2024-2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

ghdl_bin=${GHDL:-ghdl}
timeout_seconds=120
stop_time=1ms
work_root=
temp_root=

usage() {
  printf '%s\n' \
    "Usage: run_ghdl.sh [--timeout-seconds <seconds>]" \
    "                   [--stop-time <GHDL time>]" >&2
}

while (($# > 0)); do
  case "$1" in
    --timeout-seconds)
      if (($# < 2)); then
        usage
        exit 2
      fi
      timeout_seconds=$2
      shift 2
      ;;
    --stop-time)
      if (($# < 2)); then
        usage
        exit 2
      fi
      stop_time=$2
      shift 2
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

if [[ ! "$timeout_seconds" =~ ^[1-9][0-9]*$ ]]; then
  printf '%s\n' "--timeout-seconds must be a positive integer." >&2
  exit 2
fi
if [[ -z "$stop_time" ]]; then
  printf '%s\n' "--stop-time must not be empty." >&2
  exit 2
fi

for required_command in cat dirname grep mkdir mktemp rm timeout; do
  if ! command -v "$required_command" >/dev/null 2>&1; then
    printf "Required command '%s' was not found.\n" "$required_command" >&2
    exit 3
  fi
done
if ! command -v "$ghdl_bin" >/dev/null 2>&1; then
  printf "GHDL command '%s' was not found.\n" "$ghdl_bin" >&2
  exit 3
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)
if ! temp_root=$(CDPATH= cd -- "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P); then
  printf '%s\n' "Unable to resolve the selected temporary directory." >&2
  exit 3
fi

expected_work_prefix=$temp_root
if [[ "$expected_work_prefix" != / ]]; then
  expected_work_prefix+=/
fi
expected_work_prefix+=lm_spi-ghdl.

if ! work_root=$(mktemp -d "${expected_work_prefix}XXXXXX"); then
  printf '%s\n' "Unable to create the GHDL regression directory." >&2
  exit 3
fi

rtl_93_work="$work_root/rtl-93"
sim_08_work="$work_root/sim-08"
rtl_path="$repo_root/src/lm_spi_slave.vhd"
testbench_path="$script_dir/tb_lm_spi_slave.vhd"
invalid_testbench_path="$script_dir/tb_lm_spi_slave_invalid.vhd"
master_pkg_path="$repo_root/src/lm_spi_master_pkg.vhd"
master_rtl_path="$repo_root/src/lm_spi_master.vhd"
master_synth_path="$script_dir/lm_spi_master_synth.vhd"
master_testbenches=(
  tb_lm_spi_master tb_lm_spi_master_invalid tb_lm_spi_master_slave
  tb_lm_spi_master_inactive tb_lm_spi_master_frequency
)

sequencer_rtl_paths=(
  "$repo_root/src/lm_spi_seq_pkg.vhd"
  "$repo_root/src/lm_spi_sequencer.vhd"
  "$repo_root/examples/sequencer/example_program_pkg.vhd"
  "$repo_root/examples/sequencer/example_sequencer.vhd"
  "$repo_root/sim/lm_spi_sequencer_synth.vhd"
)
sequencer_testbenches=(
  tb_lm_spi_sequencer tb_lm_spi_seq_bus tb_lm_spi_seq_timer
  tb_lm_spi_seq_invalid tb_lm_spi_seq_slave
)
sequencer_sim_paths=("$script_dir/spi_seq_register_model.vhd")
for testbench in "${sequencer_testbenches[@]}"; do
  sequencer_sim_paths+=("$script_dir/$testbench.vhd")
done

cleanup_path_is_safe() {
  local work_suffix

  if [[ -z "$work_root" ]] || [[ "$work_root" != /* ]]; then
    return 1
  fi
  if [[ "$work_root" == / ]] ||
     [[ "$work_root" == "$temp_root" ]] ||
     [[ "$work_root" == "$repo_root" ]]; then
    return 1
  fi
  case "$work_root" in
    "$expected_work_prefix"*)
      ;;
    *)
      return 1
      ;;
  esac
  work_suffix=${work_root#"$expected_work_prefix"}
  [[ -n "$work_suffix" && "$work_suffix" != */* ]]
}

cleanup() {
  local regression_status=$?
  local cleanup_status=0

  if ! cleanup_path_is_safe; then
    printf "Refusing to remove unexpected regression path: '%s'.\n" \
      "${work_root:-<empty>}" >&2
    cleanup_status=1
  elif ! rm -rf -- "$work_root"; then
    printf "Unable to remove regression directory: '%s'.\n" \
      "$work_root" >&2
    cleanup_status=1
  fi

  trap - EXIT
  if ((regression_status != 0)); then
    exit "$regression_status"
  fi
  exit "$cleanup_status"
}
trap cleanup EXIT

mkdir -p -- "$rtl_93_work" "$sim_08_work"
cd -- "$work_root"

run_ghdl_capture() {
  local description=$1
  local output_file=$2
  local echo_on_success=$3
  local command_status
  shift 3

  if timeout --kill-after=5s "${timeout_seconds}s" \
    "$ghdl_bin" "$@" >"$output_file" 2>&1; then
    command_status=0
  else
    command_status=$?
  fi

  if [[ "$echo_on_success" == true ]] || ((command_status != 0)); then
    cat -- "$output_file"
  fi

  if ((command_status == 124 || command_status == 137)); then
    printf "%s exceeded the %s-second wall-clock timeout.\n" \
      "$description" "$timeout_seconds" >&2
  elif ((command_status != 0)); then
    printf "%s failed with exit code %s.\n" \
      "$description" "$command_status" >&2
  fi
  return "$command_status"
}

run_with_marker() {
  local marker=$1
  local output_file=$2
  local description=$3
  local marker_count=0
  local output_line
  local remainder
  shift 3

  run_ghdl_capture "$description" "$output_file" true "$@" || return "$?"
  if grep -Eq '\(assert(ion)? (error|failure)\):|simulation stopped (@[^[:space:]]+ )?by --stop-(time|delta)' "$output_file"; then
    printf '%s ended with an assertion or simulation watchdog.\n' "$description" >&2
    return 1
  fi
  while IFS= read -r output_line || [[ -n "$output_line" ]]; do
    remainder=$output_line
    while [[ "$remainder" == *"$marker"* ]]; do
      marker_count=$((marker_count + 1))
      remainder=${remainder#*"$marker"}
    done
  done <"$output_file"
  if [[ "$marker_count" != 1 ]]; then
    printf 'Expected exactly one success marker: %s\n' "$marker" >&2
    return 1
  fi
}

run_expected_failure() {
  local expected=$1
  local output_file=$2
  local description=$3
  local command_status
  shift 3

  if timeout --kill-after=5s "${timeout_seconds}s" \
    "$ghdl_bin" "$@" >"$output_file" 2>&1; then
    command_status=0
  else
    command_status=$?
  fi
  cat -- "$output_file"

  if ((command_status == 124 || command_status == 137)); then
    printf "%s exceeded the %s-second wall-clock timeout.\n" \
      "$description" "$timeout_seconds" >&2
    return 1
  fi
  if ((command_status == 0)); then
    printf '%s\n' "Invalid generic configuration was unexpectedly accepted." >&2
    return 1
  fi
  if ! grep -E '\(assert(ion)? failure\):' "$output_file" | grep -F -- "$expected" >/dev/null ||
     grep -E '\(assert(ion)? (error|failure)\):' "$output_file" | grep -Fv -- "$expected" >/dev/null ||
     grep -Eq 'simulation stopped (@[^[:space:]]+ )?by --stop-(time|delta)' "$output_file"; then
    printf '%s\n' "Invalid generic check failed for an unexpected reason." >&2
    return 1
  fi

  printf 'Expected failure confirmed: %s\n' "$expected"
}

run_ghdl_capture \
  "GHDL version query" "$work_root/ghdl-version.txt" true --version

run_ghdl_capture \
  "VHDL-93 RTL analysis" "$work_root/rtl-93-analysis.txt" true \
  -a --std=93 -Wall --warn-error "--workdir=$rtl_93_work" \
  "$rtl_path" "$master_pkg_path" "$master_rtl_path" "$master_synth_path" "${sequencer_rtl_paths[@]}"

run_ghdl_capture \
  "VHDL-93 synthesis" "$work_root/rtl-93-synthesis.txt" false \
  --synth --std=93 "--workdir=$rtl_93_work" \
  lm_spi_slave

for config in "1 24" "2 32" "8 128" "256 128"; do
  read -r devices bits <<<"$config"
  run_ghdl_capture \
    "VHDL-93 master synthesis ($devices devices, $bits bits)" "$work_root/master-synthesis-$devices.vhd" false \
    --synth --std=93 "--workdir=$rtl_93_work" \
    "-gg_device_count=$devices" "-gg_max_frame_bits=$bits" lm_spi_master_synth
done

run_ghdl_capture \
  "VHDL-93 heterogeneous sequencer synthesis" "$work_root/sequencer-example.vhd" false \
  --synth --std=93 "--workdir=$rtl_93_work" example_sequencer

for fixture in 0 1 2; do
  run_ghdl_capture \
    "VHDL-93 sequencer synthesis (fixture $fixture)" "$work_root/sequencer-synthesis-$fixture.vhd" false \
    --synth --std=93 "--workdir=$rtl_93_work" "-gg_case=$fixture" lm_spi_sequencer_synth
done

master_sim_paths=()
for testbench in "${master_testbenches[@]}"; do
  master_sim_paths+=("$script_dir/$testbench.vhd")
done

run_ghdl_capture \
  "VHDL-2008 simulation analysis" \
  "$work_root/sim-08-analysis.txt" true \
  -a --std=08 "--workdir=$sim_08_work" \
  "$rtl_path" "$master_pkg_path" "$master_rtl_path" \
  "${sequencer_rtl_paths[@]}" "$testbench_path" "$invalid_testbench_path" \
  "${master_sim_paths[@]}" "${sequencer_sim_paths[@]}"
run_ghdl_capture \
  "VHDL-2008 testbench elaboration" \
  "$work_root/sim-08-elaboration.txt" true \
  -e --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave
run_ghdl_capture \
  "VHDL-2008 invalid-generic testbench elaboration" \
  "$work_root/sim-08-invalid-elaboration.txt" true \
  -e --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave_invalid

for testbench in "${master_testbenches[@]}" "${sequencer_testbenches[@]}"; do
  run_ghdl_capture \
    "VHDL-2008 $testbench elaboration" "$work_root/$testbench-elaboration.txt" true \
    -e --std=08 "--workdir=$sim_08_work" "$testbench"
done

test_cases=(
  "0 true 8 '0'"
  "1 true 8 '0'"
  "2 true 16 '0'"
  "3 true 32 '0'"
  "0 false 8 '0'"
  "1 false 9 '0'"
  "2 false 12 '1'"
  "3 false 16 '1'"
)

config_index=0
for test_case in "${test_cases[@]}"; do
  read -r mode msb_first data_width ssel_active_level <<<"$test_case"
  printf 'Running mode=%s, msb_first=%s, width=%s, ssel_active_level=%s\n' \
    "$mode" "$msb_first" "$data_width" "$ssel_active_level"
  marker="PASS: mode=$mode, msb_first=$msb_first, width=$data_width, ssel_active_level=$ssel_active_level"
  run_with_marker \
    "$marker" \
    "$work_root/simulation-$config_index.txt" \
    "SPI simulation configuration $config_index" \
    -r --std=08 "--workdir=$sim_08_work" \
    tb_lm_spi_slave \
    "-gg_mode=$mode" \
    "-gg_msb_first=$msb_first" \
    "-gg_data_width=$data_width" \
    "-gg_ssel_active_level=$ssel_active_level" \
    --assert-level=error \
    "--stop-time=$stop_time"
  config_index=$((config_index + 1))
done

run_expected_failure \
  "SPI transfer width needs to be 8 bits minimum" \
  "$work_root/invalid-data-width.txt" \
  "invalid g_data_width simulation" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave_invalid \
  -gg_test_case=0 --assert-level=error "--stop-time=$stop_time"

run_expected_failure \
  "g_cpol must be '0' or '1'" \
  "$work_root/invalid-cpol.txt" \
  "invalid g_cpol simulation" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave_invalid \
  -gg_test_case=1 --assert-level=error "--stop-time=$stop_time"

run_expected_failure \
  "g_cpha must be '0' or '1'" \
  "$work_root/invalid-cpha.txt" \
  "invalid g_cpha simulation" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave_invalid \
  -gg_test_case=2 --assert-level=error "--stop-time=$stop_time"

run_expected_failure \
  "g_ssel_active_level must be '0' or '1'" \
  "$work_root/invalid-ssel-active-level.txt" \
  "invalid g_ssel_active_level simulation" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_slave_invalid \
  -gg_test_case=3 --assert-level=error "--stop-time=$stop_time"

for capacity in 1 24 128; do
  run_with_marker \
    "PASS: SPI master pin-level contract" "$work_root/master-$capacity.txt" "SPI master simulation ($capacity bits)" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master \
    "-gg_capacity=$capacity" --assert-level=error "--stop-time=$stop_time"
done

run_with_marker \
  "PASS: SPI master 256-device pin-level contract" "$work_root/master-256-devices.txt" "SPI master simulation (256 devices)" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master \
  -gg_capacity=128 -gg_max_devices=true --assert-level=error "--stop-time=$stop_time"

for cpol in 0 1; do
  run_with_marker \
    "PASS: SPI master and released slaves CPOL=$cpol" "$work_root/master-slave-$cpol.txt" \
    "SPI master/slave integration (CPOL=$cpol)" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master_slave \
    "-gg_cpol=$cpol" --assert-level=error "--stop-time=$stop_time"
done

for inactive in 0 1 2 3 4 5 13 500; do
  run_with_marker \
    "PASS: SPI master inactive timing" "$work_root/master-inactive-$inactive.txt" "SPI master inactive timing ($inactive cycles)" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master_inactive \
    "-gg_inactive=$inactive" --assert-level=error "--stop-time=$stop_time"
done

run_with_marker \
  "PASS: SPI master frequency and timing boundaries" "$work_root/master-frequency.txt" "SPI master frequency and timing boundaries" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master_frequency --assert-level=error "--stop-time=$stop_time"

master_invalid_cases=(EMPTY START DIRECTION COUNT CPOL CPHA SSEL FREQ TIMING FRAME FRAME FREQ FREQ)
for test_case in "${!master_invalid_cases[@]}"; do
  run_expected_failure \
    "SPI_MASTER_CONFIG_${master_invalid_cases[test_case]}:" \
    "$work_root/master-invalid-$test_case.txt" "Invalid SPI master configuration $test_case" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_master_invalid \
    "-gg_test_case=$test_case" --assert-level=error "--stop-time=$stop_time"
done

for test_case in {0..12}; do
  run_with_marker \
    "PASS: SPI sequencer command contract" "$work_root/seq-cmd-$test_case.txt" "SPI sequencer command $test_case" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_sequencer \
    "-gg_case=$test_case" --assert-level=error "--stop-time=$stop_time"
done

for test_case in 0 1 2; do
  run_with_marker \
    "PASS: SPI sequencer physical bus contract" "$work_root/seq-bus-$test_case.txt" "SPI sequencer bus $test_case" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_seq_bus \
    "-gg_case=$test_case" --assert-level=error "--stop-time=$stop_time"
done

run_with_marker \
  "PASS: SPI sequencer with released slave" "$work_root/seq-slave.txt" "SPI sequencer with released slave" \
  -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_seq_slave --assert-level=error "--stop-time=$stop_time"

for config in "1501 3" "3300 7" "4000 0" "337 65535" "50000000 1"; do
  read -r hz ms <<<"$config"
  run_with_marker \
    "PASS: SPI sequencer timer contract" "$work_root/seq-timer-$hz-$ms.txt" "SPI sequencer timer ($hz Hz, $ms ms)" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_seq_timer \
    "-gg_clock_hz=$hz" "-gg_delay_ms=$ms" --assert-level=error "--stop-time=$stop_time"
done

sequencer_invalid_cases=(
  PROGRAM_LENGTH PROGRAM_LENGTH PROGRAM_INDEX PROGRAM_INDEX PROGRAM_LENGTH
  OPERAND_DEVICE OPERAND_FRAME OPERAND_FRAME OPERAND_TX OPERAND_PADDING
  OPERAND_RX_WIDTH OPERAND_RX_WIDTH OPERAND_RX_RANGE OPERAND_RX_RANGE OPERAND_RX_ORDER
  OPERAND_REG OPERAND_VALUE OPERAND_VALUE OPERAND_MASK OPERAND_MASK
  OPERAND_MASK OPERAND_POLL OPERAND_POLL OPERAND_LOOP PROGRAM_LOOP_BEFORE_CFG
  PROGRAM_LOOP_NESTED PROGRAM_LOOP_END PROGRAM_LOOP_EMPTY PROGRAM_LOOP_BODY PROGRAM_LOOP_TERMINAL
  PROGRAM_CFG_REPEAT PROGRAM_TRAILING CONFIG_CAPACITY CONFIG_CAPACITY CONFIG_DEVICES
  CONFIG_DEVICES CONFIG_DEVICES CONFIG_DEVICES PROGRAM_TRAILING PROGRAM_CFG_MISSING
  PROGRAM_NO_TERMINAL FRAME_LITERAL_LENGTH FRAME_LITERAL_LENGTH FRAME_LITERAL_BINARY OPERAND_RX_ORDER
  OPERAND_PADDING
)
for test_case in "${!sequencer_invalid_cases[@]}"; do
  run_expected_failure \
    "SPI_SEQ_${sequencer_invalid_cases[test_case]}:" \
    "$work_root/seq-invalid-$test_case.txt" "Invalid SPI sequencer case $test_case" \
    -r --std=08 "--workdir=$sim_08_work" tb_lm_spi_seq_invalid \
    "-gg_case=$test_case" --assert-level=error "--stop-time=$stop_time"
done

printf '%s\n' \
  "VHDL-93 RTL analysis and synthesis passed (slave, four master, and four sequencer configurations)." \
  "VHDL-2008 passed: eight slave, 13 master, two integration, and 17 existing expected-failure simulations." \
  "Sequencer passed: 22 functional and 46 expected-failure simulations."
