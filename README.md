# lm_spi

`lm_spi` provides three reusable, dependency-free VHDL cores. Use
`lm_spi_master` to exchange full-duplex frames with SPI peripherals,
`lm_spi_sequencer` to execute autonomous device programs, and
`lm_spi_slave` to expose an application to an external SPI controller.

This README defines the public interfaces and integration contracts. The RTL
uses IEEE libraries and VHDL-93. The self-checking testbenches use VHDL-2008.

## Scope and status

The master drives one complete, variable-length frame per command. Each
peripheral has a static profile for its SPI mode, bit order, select polarity,
frequency, and select timing. The application supplies the frame payload.

The released slave supports SPI modes 0-3, MSB-first and LSB-first transfers,
active-low or active-high slave select, and parallel word widths of at least
8 bits. Words may be transferred continuously while the slave remains
selected.

## Slave highlights

- dependency-free, synthesizable VHDL-93 RTL using IEEE libraries only;
- all four CPOL/CPHA modes;
- configurable MSB-first or LSB-first serialization;
- configurable active-low or active-high slave select;
- arbitrary parallel word widths of 8 bits or more;
- one-entry ready/valid TX mailbox with continuous-word refill;
- one-cycle RX-valid delivery for each completed word;
- deterministic all-zero TX underflow behavior and underflow reporting;
- immediate high-impedance MISO release while deselected;
- explicit CDC and implementation guidance for the independent clock domains;
- native Bash and PowerShell GHDL regression and synthesis flows.

## Known limitation: late first TX word

> **The slave protects a TX word accepted at any time only if the controller
> leaves enough time between slave select and the first SCK edge.** The
> interval must be at least four `clk_i` periods. With CPHA 0 it must also
> cover three `clk_i` periods plus the complete MISO delay. This applies to all
> four SPI modes.
>
> With a shorter interval, a word accepted near selection can still be sent
> mixed, lost, or duplicated, even without a `tx_underflow_o` pulse. The slave
> cannot detect or prevent this, because the first SCK edges arrive before it
> can observe selection.

A word accepted after the slave observes selection is never the first word of
that transaction, even if SCK starts much later. See
[First-word timing](#first-word-timing) for the complete contract and
[`constraints/README.md`](constraints/README.md) for the required timing
constraints. Later words in a continuous transfer use the synchronized request
path and do not depend on this interval.

## Contents

- [Known limitation: late first TX word](#known-limitation-late-first-tx-word)
- [Repository layout](#repository-layout)
- [SPI master](#spi-master)
- [Autonomous SPI sequencer](#autonomous-spi-sequencer)
- [JSON configuration generator](#json-configuration-generator)
- [Slave quick start](#quick-start)
- [Generics](#generics)
- [Public interface](#public-interface)
- [SPI protocol behavior](#spi-protocol-behavior)
- [TX valid and ready contract](#tx-valid-and-ready-contract)
  - [First-word timing](#first-word-timing)
- [RX delivery contract](#rx-delivery-contract)
- [Underflow behavior](#underflow-behavior)
- [Reset behavior](#reset-behavior)
- [CDC and integration](#cdc-and-integration)
- [Verification](#verification)
- [Limitations and integration assumptions](#limitations-and-integration-assumptions)
- [Development and contributing](#development-and-contributing)
- [License](#license)

## Repository layout

| Path | Purpose |
| --- | --- |
| `src/lm_spi_master_pkg.vhd` | Master public types and device constructor |
| `src/lm_spi_master.vhd` | Synthesizable standalone multi-device master |
| `sim/tb_lm_spi_master.vhd` | Independent master pin monitor and behavioral peripheral |
| `sim/tb_lm_spi_master_invalid.vhd` | Master expected-failure configuration checks |
| `sim/tb_lm_spi_master_slave.vhd` | Master integration with the released slave |
| `sim/lm_spi_master_synth.vhd` | Concrete master profiles for GHDL synthesis |
| `src/lm_spi_seq_pkg.vhd` | Sequencer instruction, frame, and diagnostic types |
| `src/lm_spi_sequencer.vhd` | Autonomous instruction, polling, and monitoring controller |
| `examples/sequencer/` | Complete static program and master integration |
| `examples/config/board_config.json` | Schema-v1 source for the same fictional board program |
| `tools/gen_spi_config.py` | Standalone JSON-to-VHDL compiler |
| `sim/run_config_regression.py` | Generator and generated-program RTL regression |
| `sim/tb_lm_spi_sequencer.vhd` | Independent master-interface and application scoreboard |
| `sim/spi_seq_register_model.vhd`, `sim/tb_lm_spi_seq_bus.vhd` | Physical bus integration with independent behavioral peripherals |
| `sim/tb_lm_spi_seq_slave.vhd` | Sequencer-to-master-to-released-slave integration |
| `sim/tb_lm_spi_seq_timer.vhd`, `sim/tb_lm_spi_seq_invalid.vhd` | Timer and static validation regressions |
| `sim/lm_spi_sequencer_synth.vhd` | Finite and boundary synthesis fixtures |
| `src/lm_spi_slave.vhd` | Synthesizable public SPI slave RTL |
| `sim/tb_lm_spi_slave.vhd` | Self-checking functional regression |
| `sim/tb_lm_spi_slave_invalid.vhd` | Expected-failure generic checks |
| `sim/tb_lm_spi_generated_timeout.vhd` | Generated WAIT_UNTIL timeout boundary check |
| `sim/run_ghdl.sh` | Native Bash analysis, synthesis, and regression runner |
| `sim/run_ghdl.ps1` | Native PowerShell analysis, synthesis, and regression runner |
| `sim/run_first_word_regression.py` | Slave first-word regression with injected crossing skew |
| `sim/tb_lm_spi_slave_first_word.vhd`, `sim/tb_lm_spi_slave_tx_stress.vhd` | Acceptance-time sweep and random TX traffic for that regression |
| `sim/tb_lm_spi_master_slave_late.vhd` | Master profile that lets the slave accept a word at any time |
| `sim/test_run_first_word_regression.py` | Defect detection tests for the first-word regression |
| `sim/test_run_ghdl.sh`, `sim/test_run_ghdl.ps1` | Watchdog detection tests for the native runners |
| `constraints/README.md` | CDC structure and target-constraint guidance |
| `tools/` | Repository hygiene and Git-hook setup tools |
| `CONTRIBUTING.md` | Contribution and release-candidate checks |

## SPI master

Analyze `src/lm_spi_master_pkg.vhd` before `src/lm_spi_master.vhd`. The two
files are sufficient to instantiate the master. An application FSM, processor
interface, or register bridge can submit commands and consume responses on
the master clock.

### Master generics

| Generic | Type | Default | Contract |
| --- | --- | --- | --- |
| `g_clk_freq_hz` | `positive` | required | Integer `clk_i` frequency in Hz, up to 2,147,483,647. See the rounding rule below. |
| `g_max_frame_bits` | `natural` | `C_SPI_MAX_FRAME_BITS` (128) | Instantiated TX/RX width and maximum valid command length, 1 to 128 bits |
| `g_devices` | `t_spi_device_array` | required | Ascending array of one to 256 device profiles, indexed contiguously from zero |

The package defines `t_spi_device_index` as `natural range 0 to 255` and
`t_spi_frame_length` as `natural range 0 to 128`. The array type is
`array (natural range <>) of t_spi_device_config`. Each array entry
configures the physical output `spi_ssel_o` at the same numerical index.
`t_spi_device_config` and the named-argument function `f_device_config`
use these fields.

| Field | Type | Constructor default | Meaning |
| --- | --- | --- | --- |
| `cpol` | `std_logic` | `'0'` | SCK idle level |
| `cpha` | `std_logic` | `'0'` | Capture on the leading edge for zero, trailing edge for one |
| `msb_first` | `boolean` | `true` | Serialize the entire frame most significant bit first |
| `ssel_active_level` | `std_logic` | `'0'` | Active level for this device's select |
| `spi_freq_hz` | `positive` | required | Requested upper bound on nominal SCK frequency |
| `cs_setup_ns` | `natural` | `0` | Minimum select assertion to first SCK edge |
| `cs_hold_ns` | `natural` | `0` | Minimum final SCK edge to select release |
| `cs_inactive_ns` | `natural` | `0` | Requested minimum select release to the next assertion |

Zero timing defaults still provide the sequencing described below. Set
frequency, polarity, and timing against the peripheral and board requirements.
Elaboration rejects malformed arrays, capacities outside 1–128, CPOL, CPHA,
or select polarity values other than `'0'` and `'1'`, requested frequencies
outside the range below, and timing values beyond the supported range.

### Master ports

| Port(s) | Direction | Type and contract |
| --- | --- | --- |
| `clk_i`, `rst_n_i` | in | `std_logic`. Rising-edge application clock and active-low synchronous reset. |
| `cmd_valid_i` | in | `std_logic`. Command fields are valid. |
| `cmd_ready_o` | out | `std_logic`. The master can accept a command. |
| `cmd_device_i` | in | `t_spi_device_index`. Zero-based physical device selection. |
| `cmd_nbits_i` | in | `t_spi_frame_length`. Number of bits in the frame. |
| `cmd_data_i` | in | `std_logic_vector(g_max_frame_bits - 1 downto 0)`. Right-aligned TX frame. |
| `rsp_valid_o` | out | `std_logic`. One response is available. |
| `rsp_ready_i` | in | `std_logic`. The application can consume a response. |
| `rsp_data_o` | out | `std_logic_vector(g_max_frame_bits - 1 downto 0)`. Right-aligned RX frame, zero-filled above the transferred bits. |
| `rsp_cmd_error_o` | out | `std_logic`. High for a command validation failure. |
| `busy_o` | out | `std_logic`. High from command acceptance through execution, response handling, and any remaining inactive time. |
| `spi_sck_o`, `spi_mosi_o` | out | `std_logic`. Registered SPI clock and master-to-slave data. |
| `spi_miso_i` | in | `std_logic`. Peripheral-to-master data, stable around the system clock edge launching the selected capture edge. |
| `spi_ssel_o` | out | `std_logic_vector(g_devices'length - 1 downto 0)`. One registered physical select per device, with individually configured polarity. |

### Master handshake and frame format

With reset released, a command is accepted on a rising `clk_i` edge with
both `cmd_valid_i` and `cmd_ready_o` high. Hold VALID and every command field
stable until that edge. The master captures the command at acceptance and
allows one outstanding command. On a rising edge with both `rsp_valid_o`
and `rsp_ready_i` high, the application consumes the response. The master
holds VALID, data, and error stable until consumption. `rsp_data_o` and
`rsp_cmd_error_o` are meaningful only while `rsp_valid_o` is high. Their values
outside VALID are unspecified for application purposes. The master keeps
command READY low and the SPI bus deselected while the response is pending.

Valid commands assert a single select for exactly one full-duplex frame.
There are exactly `N` SCK periods and `2*N` SCK edges under select, including
the final return to idle. The transfer includes every bit from 0 to `N-1` in
both directions. MSB-first sends and receives in order `N-1` through 0.
LSB-first sends and receives in order 0 through `N-1`. Higher TX bits are
ignored and higher RX bits are zero. For eight bits with TX value `0x96`,
MSB-first sends `1 0 0 1 0 1 1 0` and LSB-first sends `0 1 1 0 1 0 0 1`.
Frames can have any valid bit length. Bit order applies across the entire
frame. The application places bytes, opcodes, addresses, padding, and dummy
bits into the payload in its required wire order.

| Mode | CPOL | CPHA | Capture | Change |
| --- | --- | --- | --- | --- |
| 0 | 0 | 0 | Leading rising | Trailing falling |
| 1 | 0 | 1 | Trailing falling | Leading rising |
| 2 | 1 | 0 | Leading falling | Trailing rising |
| 3 | 1 | 1 | Trailing rising | Leading falling |

For CPHA=0, MOSI presents the first bit when select asserts. For CPHA=1,
the first leading edge launches it. MOSI retains its last driven value
between frames. SCK retains the last selected idle polarity until a valid
command establishes the next idle level or reset restores device zero's CPOL.
Only the addressed select becomes active, including on buses mixing select
polarities. Feed a shared MISO pin only from peripherals that release it when
deselected, or use external routing to select the correct return path.

A command with a device index outside the array, zero bits, or a length
greater than the instantiated capacity produces one response with error high
and zero data. It leaves all SPI pins unchanged. A valid command sets the
error low. A successful response means the bus frame completed. Peripheral
acceptance, device presence, and any protocol status are interpreted by the
application.

### Master timing and reset

All timing conversions run at elaboration. The requested frequency and
timing minima are quantized as follows.

```text
half_period_cycles = ceil(g_clk_freq_hz / (2 * spi_freq_hz))
timing_cycles      = ceil(g_clk_freq_hz * timing_ns / 1_000_000_000)
nominal_sck_hz     = g_clk_freq_hz / (2 * half_period_cycles)
```

All consecutive transfer edges are spaced by `half_period_cycles`, giving
50% nominal duty cycle. `spi_freq_hz` is an integer upper-bound request.
Elaboration accepts requests from 1 through `floor(g_clk_freq_hz / 2)` Hz and
rejects larger requests with `SPI_MASTER_CONFIG_FREQ`. The achievable nominal
SCK frequency is quantized by the integer half-period.

With an even system clock, a request equal to half the system clock yields a
one-cycle half-period. With an odd system clock, the physical half-clock rate
lies between two integer requests. The upper integer is rejected, and the
largest accepted request gives a two-cycle half-period. At 33,333,333 Hz,
16,666,667 Hz is rejected. A request of 16,666,666 Hz is accepted and yields
8,333,333.25 Hz nominal SCK.

The master supports nanosecond parameters and rounded intervals up to
2,147,483,647 in their respective units. If the actual system clock frequency
is fractional in Hz, use a conservatively rounded-up value for
`g_clk_freq_hz` to protect maximum-frequency and minimum-duration calculations.
Account for board clock tolerance when selecting that value and account for
clock uncertainty in timing analysis.

Measured in `clk_i` cycles, a valid command has the following sequence.

1. The acceptance edge sets the selected mode's SCK idle level with all
   selects inactive. Select asserts one cycle later, even when CPOL is
   unchanged.
2. The first transfer edge occurs `max(1, setup_cycles)` cycles after
   assertion. The final edge returns SCK to idle.
3. Select releases `max(1, hold_cycles)` cycles after the final edge.
4. The response is published one cycle after release and can be consumed on
   the next rising edge. Invalid commands publish their response on the
   acceptance edge and use the same response handshake.

For a valid command, response VALID asserts
`S + (2N - 1) × H + Hd + 2` cycles after command acceptance, where
`S = max(1, setup_cycles)`, `H = half_period_cycles`,
`Hd = max(1, hold_cycles)`, and `N = frame_bits`. Response backpressure can
delay consumption and the next command. Initial assertion of response VALID
has fixed latency for that frame and profile.

The master enforces a global inactive interval equal to the largest
rounded `cs_inactive_ns` among its profiles. This interval can limit
throughput for every device and delay acceptance of an already presented
application or sequencer command. Time the interval from physical select
release. With `B` additional response stall cycles, publication is at
release + 1 and consumption is at release + `2 + B`. Command READY
reasserts and busy goes low on release + `max(inactive_cycles, 2 + B)`.
An already waiting valid command is accepted on the next rising edge and
asserts select one cycle later. With immediate consumption, the
release-to-next-assertion gap is `max(4, inactive_cycles + 2)` system clocks.

Startup reset requires a running application clock. Hold `rst_n_i` low
across at least one rising `clk_i` edge. The synchronous registers require
that sampled edge even if reset has been held low throughout configuration.
The master makes no guarantee about physical SPI output levels before the
first rising `clk_i` edge sampling `rst_n_i = '0'`. While reset is low,
the RTL intentionally masks command READY, response VALID, and busy low
without waiting for a clock edge.

The sampled reset edge cancels any in-flight command, response, and inactive
countdown. The registered outputs settle after that edge. MOSI is low,
every select is inactive, and SCK matches device zero's configured CPOL.
The edge also clears the RX word and error. In RTL, the selects and SCK
update together on the reset edge, so a change of SCK polarity occurs with
all selects inactive. External output and trace skew can change the order a
peripheral sees at its pins. An interrupted frame may already have caused
peripheral side effects. Reset releases the bus immediately, so if a
peripheral needs recovery time before the next selection, allow that time in
the application.

### Master examples

This wrapper connects an application to a fictional peripheral with up to
24-bit frames. To send an eight-bit frame, set `cmd_device_i` to 0,
`cmd_nbits_i` to 8, and `cmd_data_i` to `x"000096"`. Assert `cmd_valid_i`
and hold the command fields until the handshake. The low eight response bits
are the peripheral's reply.

```vhdl
library ieee;
use ieee.std_logic_1164.all;
use work.lm_spi_master_pkg.all;

entity example_master is
  port (
    clk_i, rst_n_i, cmd_valid_i, rsp_ready_i, spi_miso_i : in std_logic;
    cmd_device_i : in t_spi_device_index;
    cmd_nbits_i : in t_spi_frame_length;
    cmd_data_i : in std_logic_vector(23 downto 0);
    cmd_ready_o, rsp_valid_o, rsp_cmd_error_o, busy_o, spi_sck_o, spi_mosi_o : out std_logic;
    rsp_data_o : out std_logic_vector(23 downto 0);
    spi_ssel_o : out std_logic_vector(0 downto 0)
  );
end entity example_master;

architecture a_rtl of example_master is
  constant C_DEVICES : t_spi_device_array(0 to 0) := (
    0 => f_device_config(spi_freq_hz => 5_000_000)
  );
begin
  inst_master : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => 100_000_000,
      g_max_frame_bits => 24,
      g_devices => C_DEVICES
    )
    port map (
      clk_i => clk_i, rst_n_i => rst_n_i,
      cmd_valid_i => cmd_valid_i, cmd_ready_o => cmd_ready_o,
      cmd_device_i => cmd_device_i, cmd_nbits_i => cmd_nbits_i, cmd_data_i => cmd_data_i,
      rsp_valid_o => rsp_valid_o, rsp_ready_i => rsp_ready_i, rsp_data_o => rsp_data_o,
      rsp_cmd_error_o => rsp_cmd_error_o, busy_o => busy_o,
      spi_sck_o => spi_sck_o, spi_mosi_o => spi_mosi_o, spi_miso_i => spi_miso_i, spi_ssel_o => spi_ssel_o
    );
end architecture a_rtl;
```

For two fictional devices, replace the array and widen `spi_ssel_o` to
`std_logic_vector(1 downto 0)`. Use command device 0 or 1 to select the
corresponding pin and profile.

```vhdl
constant C_DEVICES : t_spi_device_array(0 to 1) := (
  0 => f_device_config(spi_freq_hz => 5_000_000, cs_setup_ns => 40),
  1 => f_device_config(
    spi_freq_hz => 12_000_000, cpol => '1', cpha => '1',
    msb_first => false, ssel_active_level => '1',
    cs_setup_ns => 25, cs_hold_ns => 15, cs_inactive_ns => 120
  )
);
```

### Master verification

Run the complete master and slave suite with `bash sim/run_ghdl.sh` or
`./sim/run_ghdl.ps1`. Each runner analyzes VHDL-93 RTL and synthesizes the
slave and master configurations of 1 device × 24 bits, 2 × 32, 8 × 128,
and 256 × 128. The VHDL-2008 suite checks 1-, 24-, and 128-bit capacities
with independent pin-level stimulus and a scoreboard. It covers mixed-CPOL
device changes, both frequency boundaries, invalid commands after nonzero
RX, and reset in each transfer stage. It checks release, publication,
consumption, READY, acceptance, and the next select edge for inactive
intervals of 0, 1, 2, 3, 4, 5, 13, and 500 cycles under response stalls.
The 256-device simulation exercises indices 0, 254, and 255 and checks all
256 select outputs. Two shared-bus configurations, one per CPOL, exchange
16 full-duplex frames in total with eight released, fixed-width slaves.
Each of the 13 invalid master configurations must fail with its expected
diagnostic.

### Master limitations and board integration

The master supports four-wire SPI with separate MOSI and MISO. Three-wire,
Dual, Quad, and Octal SPI are outside its scope. The frame capacity bounds
the continuous selected transfer. A longer stream requires a different
interface or a peripheral protocol that permits independent frames. Register
protocols and autonomous configuration programs belong in higher layers.

Before the first sampled master reset edge, FPGA configuration behavior,
I/O technology, and board design can result in asserted active-low or
active-high selects. Multiple unintentionally selected peripherals can
contend on shared MISO or act on unintended SPI activity. The integrator
must prevent unsafe selection during FPGA configuration and startup.
External pull resistors can help while pins are high-impedance. An actively
driven incorrect select level requires other protection, such as board-level
output gating, peripheral reset control, or another target-specific measure.

The RTL samples MISO on the rising `clk_i` edge that launches the external
SCK capture transition. Use `Tclk` for the system-clock period and `H` for
the SCK half-period in system-clock cycles. An ordinary MISO bit has
approximately the following setup budget from the preceding SCK launch edge.

```text
H × Tclk >= tCO_SCK + tPCB_SCK + tVALID_slave + tPCB_MISO + tSETUP_FPGA + margin
```

- `tCO_SCK` is the FPGA clock-to-output delay to the SCK pin on the launch edge.
- `tPCB_SCK` is SCK propagation from the FPGA pin to the peripheral.
- `tVALID_slave` is the peripheral's launch-edge-to-MISO-valid delay.
- `tPCB_MISO` is MISO propagation back to the FPGA pin.
- `tSETUP_FPGA` is the FPGA's input setup requirement relative to the sampling clock.
- `margin` covers clock uncertainty, skew, and other allowances in the target timing model.

For CPHA=0, the first MISO bit must be ready from select assertion, before
the first SCK edge. Its separate setup budget is based on the select path.

```text
max(1, setup_cycles) × Tclk >= tCO_SSEL + tPCB_SSEL + tSEL_to_MISO_valid + tPCB_MISO + tSETUP_FPGA + margin
```

`tCO_SSEL` is the FPGA clock-to-output delay to the select pin,
`tPCB_SSEL` is select propagation to the peripheral, and
`tSEL_to_MISO_valid` is the peripheral's select-to-MISO-valid delay. The
return path, setup requirement, and margin have the same meanings as above.
For CPHA=1, the first bit uses the SCK launch path from the leading to the
trailing edge.

Check hold separately with minimum delays. Verify that the earliest MISO
transition or bus release after a sample reaches the FPGA only after its
input hold requirement, including uncertainty and skew. Account for the next
CPHA-specific launch edge, peripheral minimum output or disable delay,
deselection, and the next device's earliest drive on a shared MISO bus.
Budget bus release against the next selection to prevent electrical contention.

Apply target-specific I/O constraints for the fastest applicable profile and
the ranges of FPGA clock-to-output delays, PCB propagation on SCK, MOSI,
MISO, and selects, peripheral output and input timing, FPGA input setup and
hold, and clock uncertainty and skew. Verify the CPHA-specific edges for both
directions. Any multicycle-path exception requires justification for the
actual launch and capture relationship and its hold analysis. An accepted
one-cycle half-period establishes a nominal divider setting. At 100 MHz it
provides only 10 ns before the applicable propagation, device, and setup
delays are deducted, so hardware feasibility depends on timing closure.

When attaching `lm_spi_slave`, match its fixed word width and mode, set the
select timing as described in
[Select timing for lm_spi_slave](#select-timing-for-lm_spi_slave), and satisfy
its application-clock, CDC, and reset contract below. The master can change CPOL between transactions with
all selects inactive. Peripherals that require SCK at their own idle
polarity throughout reset assertion and release cannot share one physical
SCK with differing CPOL values under a simple common reset. Use same-CPOL
groups, or provide board-specific clock routing or reset sequencing that
satisfies each peripheral. Assert peripheral reset only once its select and
clock pins are at the required levels.

RTL simulation checks logical behavior and cycle timing. Generic GHDL
synthesis checks elaboration and the synthesized structure. Vendor
synthesis, technology mapping, static timing analysis, and hardware
validation have not been performed.

#### Select timing for lm_spi_slave

The master defaults, `cs_setup_ns => 0` and `cs_inactive_ns => 0`, give one
master clock from select to the first SCK edge. That is usually shorter than
the slave needs to accept a word at any time. Compute both values from the
`clk_i` period of the **slave**, `Tslave`, not from the master clock.

```text
CPHA 1: cs_setup_ns >= tSSEL + 4 * Tslave
CPHA 0: cs_setup_ns >= tSSEL + max(4 * Tslave, 3 * Tslave + tMISO)
cs_inactive_ns      >= 2 * Tslave + tSSEL_skew
```

- `tSSEL` is the longest delay from the master select register to the slave pin.
- `tMISO` is the complete delay from the slave request and data registers to
  the master input register: slave logic and pad, board, and master input
  setup. The master samples on the clock edge that launches SCK, so the SCK
  output delay gives no extra time.
- `tSSEL_skew` is the difference between the select assertion and release
  delays.

Use the longest `Tslave`, including clock tolerance, and round every value up.
The slave rules are defined in [First-word timing](#first-word-timing). The
master repeats the largest `cs_inactive_ns` for all devices.

If `cs_setup_ns` cannot be that long, accept every word before selection and use
the rules for a [shorter interval](#first-word-timing). `cs_inactive_ns` must
then be at least `5 * Tslave + tSSEL_skew` or, with CPHA 0,
`4 * Tslave + tMISO + tSSEL_skew` if that is longer.

With a 40 MHz slave clock, `tSSEL` of 4 ns, and `tMISO` of 30 ns, the CPHA 0
setup is 4 + max(100, 75 + 30) = 109 ns.

```vhdl
constant C_DEVICES : t_spi_device_array(0 to 0) := (
  0 => f_device_config(spi_freq_hz => 2_000_000, cs_setup_ns => 109, cs_inactive_ns => 50)
);
```

`sim/tb_lm_spi_master_slave_late.vhd` simulates this profile in all four modes.
The older integration tests keep the default select timing, 2.5 slave clock
periods, and preload every word.

## Autonomous SPI sequencer

Use `lm_spi_sequencer` to configure peripherals, verify register values,
poll status fields, and publish periodic reads from a static program. The
sequencer executes instructions and owns the application timers. The
independent `lm_spi_master` owns chip select, SCK, MOSI, MISO, and physical
timing. Every register instruction uses one complete physical frame per
attempt, with one chip-select assertion and one command/response pair.
Give the sequencer exclusive use of the master while `busy_o` is high,
including between frames.

Analyze `src/lm_spi_master_pkg.vhd` first. Analyze
`src/lm_spi_seq_pkg.vhd` before `src/lm_spi_sequencer.vhd` and your
program package. For the complete example, analyze `src/lm_spi_master.vhd`
and `examples/sequencer/example_program_pkg.vhd` before
`examples/sequencer/example_sequencer.vhd`. The two synthesizable cores
share the application clock and reset.

### Sequencer generics and ports

| Generic | Type and contract |
| --- | --- |
| `g_clk_freq_hz` | Positive system-clock frequency in Hz, up to 2,147,483,647. |
| `g_max_frame_bits` | Frame capacity from 1 to 128, default 128. Sets the command and response bus widths. |
| `g_devices` | `t_spi_device_array`. Static profiles indexed from 0, with 1 to 256 entries. The sequencer uses each selected profile's serialization order. The master validates physical settings and implements timing. |
| `g_program` | `t_spi_program`. Constant instruction array indexed from 0, with 2 to 256 entries. |

Both instances require the same clock-frequency, frame-capacity, and
device-profile constants. The instances have independent generics and
cannot verify this match. The example uses common constants for both
generic maps.

| Port(s) | Direction | Type and contract |
| --- | --- | --- |
| `clk_i`, `rst_n_i` | in | `std_logic`. Rising-edge system clock and active-low synchronous reset shared with the master. |
| `cmd_valid_o`, `cmd_ready_i` | out, in | `std_logic`. Connect directly to the master's `cmd_valid_i` and `cmd_ready_o`. |
| `cmd_device_o`, `cmd_nbits_o` | out | `t_spi_device_index`, `t_spi_frame_length`. Connect to the corresponding master inputs. |
| `cmd_data_o` | out | `std_logic_vector(g_max_frame_bits - 1 downto 0)`. Right-aligned numerical master TX data. |
| `rsp_valid_i`, `rsp_cmd_error_i` | in | `std_logic`. Connect to the corresponding master outputs. |
| `rsp_data_i` | in | Same width as `cmd_data_o`. Right-aligned numerical master RX data. |
| `rsp_ready_o` | out | `std_logic`. Connect directly to the master's `rsp_ready_i`. |
| `busy_o` | out | High during execution, handshakes, waits, and result backpressure. Low in reset and in either terminal state. |
| `delay_wait_o` | out | High in explicit DELAY, polling-interval, and monitoring-interval wait states. Comparison/dispatch has its own cycle, so a one-clock polling interval can leave this output low. |
| `cfg_done_o` | out | High from CONFIG_DONE until reset, including after a later terminal failure. |
| `done_o`, `error_o` | out | Mutually exclusive sticky finite success and terminal failure flags. |
| `error_code_o`, `error_pc_o` | out | `t_spi_seq_error`, `t_spi_pc`. Code and zero-based instruction index, valid when `error_o` is high. |
| `error_expected_o`, `error_observed_o` | out | `t_spi_word`. Full normalized comparison words, zero for master command errors. |
| `result_valid_o`, `result_ready_i` | out, in | `std_logic`. A rising edge with both high consumes one result. |
| `result_id_o`, `result_dev_o` | out | `t_spi_result_id`, `t_spi_device_index`. Application-defined ID and configured device index. |
| `result_reg_o`, `result_data_o` | out | `t_spi_word`. Logical register address and normalized received data. |

The sequencer holds command VALID, device, length, and TX data through
acceptance. It consumes exactly one response on a rising edge with
response VALID and READY high. The master can continue its inactive
interval after response consumption, leaving the following command
pending. The sequencer reads the response payload only on its valid
handshake.

READ publishes the tuple `(result_id_o, result_dev_o, result_reg_o,
result_data_o)` after consuming the response. The master's successful
response follows physical select release. While the application holds
READY low, the tuple and VALID remain stable, the program counter remains
on the READ, and the sequencer presents no command. The chip selects
remain inactive. Different READs can share an ID, including consecutive
reads of different devices or logical registers. VERIFY and WAIT_UNTIL
consume values internally.

### Static program format

Use an ascending, zero-based array of `t_spi_instruction` records. The
named-argument `f_instruction` constructor produces the same record as
a handwritten aggregate.

| Field | Type or range | Default |
| --- | --- | --- |
| `opcode` | `t_spi_opcode` | Required |
| `device` | `t_spi_device_index`, 0..255 | 0 |
| `reg_addr`, `value`, `mask` | `t_spi_word`, 32 bits | `x"00000000"` |
| `tx_frame` | `t_spi_frame`, 128 bits | All zeros |
| `frame_bits` | `t_spi_frame_length`, 0..128 | 0 |
| `rx_offset` | `t_spi_frame_offset`, 0..128 | 0 |
| `rx_bits` | `t_spi_data_length`, descriptor range 0..128. RX operations require 1..32. | 0 |
| `rx_order` | `t_spi_rx_order` | `rx_field_msb_first` |
| `delay_ms`, `poll_ms`, `timeout_ms`, `loop_ms` | `t_spi_ms`, 0..65,535 ms | 0 |
| `result_id` | `t_spi_result_id`, 0..255 | 0 |

The common register operands are `device`, `reg_addr`, `tx_frame`, and
`frame_bits`. The RX descriptor is `rx_offset`, `rx_bits`, and `rx_order`.

| Opcode | Used operands | Behavior |
| --- | --- | --- |
| `op_write` | Common register operands | Submit one frame and discard received payload. |
| `op_read` | Common operands, RX descriptor, `result_id` | Normalize RX and publish one result. |
| `op_verify` | Common operands, RX descriptor, `value`, `mask` | Normalize RX once and require a masked match. |
| `op_delay` | `delay_ms` | Wait for the duration. Zero advances at dispatch. |
| `op_wait_until` | Common operands, RX descriptor, `value`, `mask`, `poll_ms`, `timeout_ms` | Present a frame immediately and repeat it for an in-time masked match. |
| `op_config_done` | None | Latch configuration completion. |
| `op_loop_begin` | None | Begin the first monitoring pass immediately. |
| `op_loop_end` | `loop_ms` | End the pass and schedule the next one. Terminates the instruction array for a periodic program. |
| `op_end_program` | None | Latch finite success and stop. Terminates a finite program. |

Unused operands are ignored. `reg_addr` is logical application metadata.
The physical WRITE payload comes exclusively from `tx_frame`. The
sequencer does not encode the address or `value` into any frame.
VERIFY and WAIT_UNTIL use the VHDL `std_logic` masked comparison
`(received and mask) = (value and mask)` on the normalized value. SPI frame
completion alone establishes neither peripheral presence nor acceptance.

Static assertions require a valid device index, a frame length from 1 to
the configured capacity, binary active TX bits, zero upper TX padding,
and binary register metadata for each register instruction. Reads and
comparisons require a 1..32 bit field entirely within the active frame.
Mixed byte/bit orders require a multiple of eight bits. Comparison
values and masks must be binary, fit the logical width, and use a
nonzero mask. Poll intervals, timeouts, and monitoring intervals must
be positive. Operand assertions identify the instruction PC. A generator
must emit binary logical `reg_addr` metadata for every register operation,
including when physical TX frame construction uses separate operands.

Supply exactly one CONFIG_DONE. A periodic program has one LOOP_BEGIN
after CONFIG_DONE, followed by a nonempty body of WRITE, READ, VERIFY,
or WAIT_UNTIL instructions, followed by LOOP_END. A finite program ends
with END_PROGRAM. The terminal instruction is the last array entry.

The [JSON configuration generator](#json-configuration-generator) produces
these arrays from a schema-v1 description. It follows the schema and CLI
conventions of the [pinned I2C generator](https://github.com/LogiMentor/lm_i2c/tree/62beaf881771fc4ec4c9ac3e859c87ff2e8e54d7)
and derives the physical read frame and RX descriptor of an automatic VERIFY
independently of the write frame.

### Chronological TX frames and numerical RX fields

A sequencer TX frame holds the chronological wire sequence right-aligned.
For a frame of `N` bits, bit `N-1` travels first, bit 0 travels last, and
the upper padding is zero. `f_frame` packs a vector left-to-right
regardless of its index direction and zero-extends it to 128 bits.
It accepts 1 to 128 binary bits. Set `frame_bits` explicitly, including
any leading zeros required on the wire.

The master serializes numerical right-aligned data, starting at bit
`N-1` for MSB-first or bit 0 for LSB-first. The sequencer precomputes the
conversion at elaboration. The canonical eight-bit frame `0x96` maps to
master payload `0x96` for MSB-first and `0x69` for LSB-first. Both
produce `1 0 0 1 0 1 1 0` on MOSI. LSB-first conversion reverses exactly
the active bits, including for non-byte-aligned frames.

The master uses the same numerical conventions for RX. For wire bit
`j` in a frame of `N` bits, the master's bit index is `N-1-j` for
MSB-first and `j` for LSB-first. The sequencer interprets the field in
chronological order beginning at `rx_offset` (zero denotes the first
received bit) and taking `rx_bits` consecutive bits. The field can be
anywhere inside the frame. The normalized result is right-aligned and
zero-extended to 32 bits. The runtime logic selects among fixed RX bit
connections computed at elaboration.

For a field of width `W`, number its chronological bits from `i = 0`,
where `b = floor(i/8)` and `k = i mod 8` for byte-aligned fields.

| `rx_order` | Destination bit | Example for chronological bits `00010010 00110100` |
| --- | --- | --- |
| `rx_field_msb_first` | `W - 1 - i` | `0x00001234` |
| `rx_field_lsb_first` | `i` | `0x00002C48` |
| `rx_little_endian_bytes_msb_first` | `8*b + 7 - k` | `0x00003412` |
| `rx_big_endian_bytes_lsb_first` | `W - 8 - 8*b + k` | `0x0000482C` |

For example, a 24-bit response whose chronological bits form `DA 12 34`
arrives as `0xDA1234` from an MSB-first master profile and `0x2C485B` from
an LSB-first profile. With offset 8 and width 16, either yields the field
shown in the table. The descriptor's logical bit and byte order is
independent of the master's serialization order.

### Timing, completion, and reset

The sequencer precomputes all used durations as
`ceil(g_clk_freq_hz * milliseconds / 1000)` with wide unsigned arithmetic.
Saturating countdowns run on the system clock. A nonzero DELAY loads the
countdown on its dispatch edge and advances the PC exactly the programmed
number of clocks later. A zero DELAY advances on its dispatch edge.
Dispatch of the following instruction takes one further clock. At reset
release, the first active edge enables execution and the second dispatches
instruction zero.

WAIT_UNTIL starts its deadline when it first presents the command.
Command READY stalls, physical transfer time, master inactive stalls, and
polling intervals all count. The first attempt has no programmed poll
delay. The retry interval starts at consumption of the previous
unsuccessful response. The next command is presented on the due clock if
it is strictly before the deadline. The deadline wins a tie with a retry.
A matching response consumed one clock before the deadline succeeds,
including when comparison dispatch occurs at the deadline. A successful
master response consumed on or after the deadline yields polling timeout,
even when its data matches. The sequencer drains any presented command
through acceptance and response before reporting a terminal error.
A master command error takes precedence over timeout.

A stopped command/response interface can prevent terminal timeout because
an outstanding command must finish. Shared reset cancels the command and
restarts execution.

The first monitoring pass starts at LOOP_BEGIN. Subsequent passes are
scheduled start-to-start from the preceding pass's beginning. The first
instruction dispatches one clock after each pass start. Master stalls,
transfers, polling, and application backpressure consume part of each
period. An overrun starts the next pass as soon as LOOP_END dispatches
and establishes a fresh reference, with no overlapping or queued passes.

Assert the shared synchronous `rst_n_i` low across a rising system-clock
edge. Reset clears pending work, results, configuration completion,
diagnostics, and timers. Execution resumes at instruction zero. The
master clears its inactive countdown. Put an ordinary DELAY at index
zero when the peripherals require startup or recovery time. Physical
output levels before the first sampled reset edge depend on the target
and board. A running clock and appropriate external startup protection
are required. See [Master limitations and board integration](#master-limitations-and-board-integration).

### Sequencer errors

| Code | Cause and diagnostics |
| --- | --- |
| `err_none` | Initial state or successful execution. |
| `err_master_command` | The master's response reported a command error. Expected and observed values are zero. |
| `err_verify` | VERIFY completed with a masked mismatch. Diagnostics contain the full expected and normalized observed words. |
| `err_poll_timeout` | WAIT_UNTIL reached its deadline without an in-time match. Diagnostics contain the full expected word and the last completed normalized read, including a late completed response. |

On failure, the sequencer latches the failing PC and diagnostics, stops
issuing commands, and holds terminal status until reset. SPI transfer
success describes physical completion. A missing peripheral or ignored
write can still produce a successful master response. Verification
provides a device-specific check where readback is available.

### Complete example program

The [program package](examples/sequencer/example_program_pkg.vhd) and
[example top](examples/sequencer/example_sequencer.vhd) use two fictional
peripherals. The mode-0, MSB-first ADC accepts a 24-bit write containing
a write bit, seven address bits, and sixteen data bits. Its 32-bit read
has a read bit, seven address bits, eight dummy bits, and a 16-bit field
at offset 16. The mode-3, LSB-first PLL uses a 13-bit frame with a
three-bit command, three-bit address, one dummy bit, and six status
bits at offset 7. The first status bit is the logical lock bit.

| PC | Instruction |
| --- | --- |
| 0 | Wait 100 ms after reset. |
| 1–4 | Write and verify ADC register 5 with `0x1234`, then register 6 with `0x3456`. |
| 5 | Poll PLL register 3 for lock every 10 ms, with a 500 ms deadline. |
| 6–7 | Latch CONFIG_DONE and start monitoring. |
| 8–10 | Read ADC registers 3, 4, and 5 with result IDs 0, 1, and 2. |
| 11 | Schedule the next pass at a 1000 ms start-to-start interval. |

The example top directly instantiates the synthesizable sequencer and
master with the same profile, clock-frequency, and frame-width constants.
It exposes the physical SPI pins and the application result and status
interface.

### Sequencer verification and limitations

Both `sim/run_ghdl.sh` and `sim/run_ghdl.ps1` run the independent master
interface scoreboard, cycle-exact timer and polling cases, real-master
bus tests with independently decoded frames and resolved MISO, a
fixed-width released-slave integration, and static expected failures.
They synthesize a minimum finite program, the full two-device example,
a 256-instruction program, and a 128-bit frame with a 32-bit RX field
using VHDL-93. The polling cases cover deadline ties, deadlines that fall
inside the wait interval, intervals longer than the timeout, and response
timing around the deadline with and without a sampled command stall. The
command scoreboard also executes through PC 255 with 256 device profiles,
exercises repeated and adjacent-bit RX routes, and resets with a high-PC
result pending.

The sequencer shares routing for identical RX layouts, so RX selection
complexity depends on the number of distinct layouts. The instruction ROM
is asynchronous. Inference of synchronous block RAM would require a
different read architecture. The generic GHDL synthesis fixtures check
synthesizability. Technology-mapped resource use and timing closure require
device-specific implementation.

The instruction contract is atomic at one physical frame per register
operation. Protocols requiring multiple independent chip-select
assertions per logical operation, pipelined reads, dependent transaction
chains, or dynamic read-modify-write require a different application
controller. Profiles, instructions, frame contents, and RX layouts are
static. There is no runtime program loading or branching. Board-level
timing and peripheral compatibility depend on the selected master
profiles and each peripheral's interface requirements.

## JSON configuration generator

The offline compiler turns a schema-v1 JSON description into a static VHDL-93
program for the existing SPI sequencer and master. Use Python 3.10 or later.
The script uses the standard library and runs directly from this repository
without an installation step. Its CLI, application operations, program
expansion, and SOURCE labels follow the LogiMentor I2C generator conventions.

```text
python tools/gen_spi_config.py validate examples/config/board_config.json
python tools/gen_spi_config.py inspect examples/config/board_config.json
python tools/gen_spi_config.py generate examples/config/board_config.json --output board_config_pkg.vhd
python tools/gen_spi_config.py generate examples/config/board_config.json --output board_config_pkg.vhd --force
```

`validate` reports the schema version, protocol, package name, device count,
expanded instruction count, finite or periodic mode, and frame capacity.
`inspect` adds physical timing and a PC/SOURCE instruction listing.
`generate` performs the same validation before publishing deterministic UTF-8
VHDL with LF line endings and a final newline.

### Schema-v1 program

| Field | Required | Values |
| --- | --- | --- |
| `schema_version` | Yes | JSON integer `1`. |
| `protocol` | Yes | String `"spi"`. |
| `name` | Yes | Lowercase VHDL-93 basic identifier stem. It starts with an ASCII letter, uses lowercase letters, digits and single internal underscores, and produces `<name>_pkg`. The emitted identifier must avoid reserved words and existing design-unit names. |
| `clk_freq_hz` | Yes | System clock in Hz, integer 1–2,147,483,647. Each profile must also satisfy the SCK limit below. |
| `devices` | Yes | Object of one to 256 named physical profiles. |
| `configuration` | Yes | Ordered array of operations. It may be empty. |
| `startup_delay_ms` | No | Integer 0–65,535. Omitted or zero means no initial delay instruction. |
| `monitoring` | No | Object containing `interval_ms` and `operations`. Its presence selects periodic mode. |

The input must resolve to a readable regular file encoded as UTF-8
without a BOM and at most 1 MiB. Symbolic links to regular files are
accepted. Duplicate keys, unknown fields, nonstandard numeric tokens,
and excessively deep JSON are errors. JSON integer fields reject
booleans, strings, and floats.
Logical addresses, data, masks, and group endpoints accept nonnegative
JSON integers or `0x`-prefixed hexadecimal strings. TX constants additionally
accept `0b`-prefixed binary strings. Both prefixes are case-insensitive.
Diagnostic paths escape aliases and keys containing unusual characters.

### Physical device profiles and timing

Use each nonempty, case-sensitive device alias as a key under `devices` and
as the `device` argument of an operation. Declare one physical profile per
chip select. The unique indices must form `0..device_count-1`. Each index
selects the corresponding `spi_ssel_o` bit and `C_DEVICES` entry. Object
order has no effect on the generated array. Every declared device remains in
the array, including devices unused by the program.

| Physical field | Required | Values and defaults |
| --- | --- | --- |
| `chip_select` | Yes | Integer 0–255. |
| `spi_freq_hz` | Yes | Positive integer up to `floor(clk_freq_hz / 2)`. |
| `spi_mode` | No | Integer 0–3, default 0. Modes 0, 1, 2, and 3 set CPOL/CPHA to 00, 01, 10, and 11. |
| `msb_first` | No | JSON boolean, default `true`. Controls master serialization. |
| `ssel_active_level` | No | Integer 0 or 1, default 0. |
| `cs_setup_ns` | No | Integer 0–2,147,483,647 ns, default 0. |
| `cs_hold_ns` | No | Integer 0–2,147,483,647 ns, default 0. |
| `cs_inactive_ns` | No | Integer 0–2,147,483,647 ns, default 0. |

The master applies `H = ceil(clk_freq_hz / (2 * spi_freq_hz))` cycles per
SCK half-period. The requested frequency limit is rounded **down** for an
odd system clock. Each requested select interval converts independently to
`ceil(clk_freq_hz * timing_ns / 1_000_000_000)` cycles and must fit
0–2,147,483,647 cycles. Effective setup and hold each have a one-cycle
minimum. The global inactive interval is the largest rounded inactive
requirement among all profiles.

The compiler uses integer arithmetic for these checks and emits the
requested physical parameters for the master to apply. Inspect shows the
clock, requested frequencies and times, half-periods, effective select
cycles, per-device inactive cycles, global inactive cycles, and frame
capacity. Nominal SCK is the exact ratio `clk_freq_hz / (2 * H)`, written
as an integer or reduced fraction in Hz. This describes nominal RTL
behavior. FPGA I/O timing, board propagation, peripheral timing, and clock
uncertainty require implementation and board validation.

### Logical formats, register groups, and access direction

| Format field | Location | Values and defaults |
| --- | --- | --- |
| `register_address_bits` | Device, required | Integer 1–32. |
| `register_address_bit_order` | Device | `"msb_first"` (default) or `"lsb_first"`. |
| `register_address_byte_order` | Device | `"msb_first"` or `"lsb_first"`, according to the width rules below. |
| `register_data_bits` | Default or group, required for each | Integer 1–32. |
| `register_data_bit_order` | Default or group | `"msb_first"` (default) or `"lsb_first"`. |
| `register_data_byte_order` | Default or group | `"msb_first"` or `"lsb_first"`, according to the width rules below. |
| `access` | Default or group, required for each | Object with `read`, `write`, or both. |
| `register_groups` | Device, optional | Array of nonoverlapping inclusive address intervals. Each includes the group fields below. |

The default data format and access fields are siblings of the physical
fields in a device object. The group data format and access fields sit
inside the group object. A groups-only device omits the default fields
and supplies at least one group. Every declared format and template is
validated, including unused definitions.

| Additional group field | Required | Values |
| --- | --- | --- |
| `first_register` | Yes | Inclusive lower endpoint within the device address width. |
| `last_register` | Yes | Inclusive upper endpoint within the device address width, at least `first_register`. |

For a register operation, the compiler resolves the device and checks
the logical address width before selecting the matching group. Adjacent
intervals are permitted. Declaration order is immaterial. Values outside
every group use the default or fail validation when it is absent. A group
defines its full data format and directions independently. It uses the
device's address format and physical profile. A read-only group within a
read/write device supports only READ, VERIFY, and WAIT_UNTIL. A write-only
group supports WRITE with verification omitted or false.

Bit order applies to the whole field at widths other than 16, 24, and
32. Byte order is forbidden for non-byte-aligned widths, optional and
inert for eight bits, and required for 16, 24, and 32 bits. At those
multibyte widths, byte order selects the byte sequence and bit order
selects the bit sequence within each byte. Use the full
`register_address_byte_order` and `register_data_byte_order` names.

### TX templates and RX fields

| Object | Required fields | Meaning |
| --- | --- | --- |
| `access.write` | `tx` | The exact frame for WRITE. |
| `access.read` | `tx`, `rx` | The exact frame and RX description for READ, VERIFY, WAIT_UNTIL, and automatic VERIFY. |
| `rx` | `offset_bits` | Zero-based chronological index of the first received bit in a contiguous field of the resolved data width. |
| TX constant segment | `constant`, `bits` | Unsigned constant fitting a width of 1–128. It is padded with leading zeros and emitted MSB-first on the wire. |
| TX complete field segment | `field` | `"address"` or, for writes, `"value"`. |
| TX partial field segment | `field`, `offset_bits`, `bits` | A positive-length slice wholly inside the complete logical field. The offset is measured after logical bit and byte ordering, from the first chronological bit. |

The compiler concatenates `tx` segments left to right. Their declared
widths give the exact frame length, which must be 1–128 bits. The address
bits must appear exactly once and write value bits must appear exactly
once. Slices can be separated by constants and placed in any order.
A singleton group may omit the entire address field when an opcode
already identifies its register. Any address bits that do appear still
require complete coverage. In either case the logical address remains
in the instruction and result metadata.

For N bits the compiler packs the first chronological bit at N−1 and
the last at zero, with upper padding zero. Logical bit and byte order
determines each field's chronological sequence. Constants specify wire
bits directly. The sequencer adapts the canonical frame to master
serialization at elaboration. The same canonical `0x96` frame produces
the same physical bits with either `msb_first` setting.

The RX field can start anywhere its complete contiguous width fits
inside the frame, including a non-byte-aligned offset. The sequencer
normalizes the field to a right-aligned 32-bit logical word. Up to eight
bits or any non-byte-aligned width uses the whole-field order designated
by the logical bit order. Whole-byte multibyte fields use the following
mapping.

| Byte order | Bit order | VHDL RX order | Chronological bits for `0x1234` |
| --- | --- | --- | --- |
| MSB | MSB | `rx_field_msb_first` | `0x1234` |
| LSB | LSB | `rx_field_lsb_first` | `0x2C48` |
| LSB | MSB | `rx_little_endian_bytes_msb_first` | `0x3412` |
| MSB | LSB | `rx_big_endian_bytes_lsb_first` | `0x482C` |

### Operations and program expansion

| `op` | Required fields besides `op` | Optional fields and rules |
| --- | --- | --- |
| `write` | `device`, `register`, `value` | `verify` omitted or `false` emits only WRITE. `true` adds VERIFY with a full-width mask. `{"mask": "0x00FF"}` adds VERIFY with the specified mask. |
| `read` | `device`, `register`, `id` | Result ID is an integer 0–255. IDs may repeat. |
| `verify` | `device`, `register`, `expected`, `mask` | Expected and mask fit the data width. The mask is nonzero. |
| `delay` | `delay_ms` | Integer 0–65,535. Configuration only. |
| `wait_until` | `device`, `register`, `expected`, `mask`, `poll_interval_ms`, `timeout_ms` | Comparison uses the same rules as VERIFY. Poll interval and timeout are integers 1–65,535 ms, including intervals longer than the timeout. |

The `wait_until` timeout must allow at least one complete attempt. With the
terms of the [master response latency](#master-timing-and-reset), the
compiler rejects a timeout unless

```text
ceil(clk_freq_hz * timeout_ms / 1000) >= S + (2N - 1) × H + Hd + 5
```

The diagnostic reports the JSON path, the requested timeout, and the minimum
in milliseconds. A shorter timeout always ends in `err_poll_timeout`, even
when the received data matches. The minimum assumes that the master can accept
the command immediately. Allow more time for a preceding inactive interval
and for every retry the application needs. Handwritten programs do not
receive this check.

All logical values must fit the resolved format. Automatic VERIFY
compiles the applicable read template and RX descriptor independently,
using the original logical write value and its mask. Both access
directions must be available. Poll deadlines and monitoring cadence
follow the [sequencer timing contract](#timing-completion-and-reset).

| Monitoring field | Required when present | Values |
| --- | --- | --- |
| `interval_ms` | Yes | Start-to-start period, integer 1–65,535. |
| `operations` | Yes | Nonempty ordered array of register operations. DELAY is excluded. |

Expansion emits an initial DELAY for positive `startup_delay_ms`, the
configuration operations, and exactly one CONFIG_DONE. Finite programs
end with END_PROGRAM. Periodic programs end with LOOP_BEGIN, the
expanded monitoring body, and LOOP_END. These structural instructions
are implicit. The expanded program must contain 2–256 instructions,
including automatic verifies and structure. Frame capacity is the
greatest frame length used by any expanded instruction, or one if there
are no transactions. Unused valid templates have no effect on capacity.

Each instruction's PC is its zero-based position. Use `inspect` to map
`error_pc_o` to a JSON operation such as `configuration[0].verify` or
`monitoring.operations[2]`. Configuration completion and program end
appear as `(end of configuration)` and `(end of program)`. Startup and
monitoring structure use `startup_delay_ms`, `monitoring`, and
`monitoring.interval_ms`. SOURCE exists only in inspection. The listing
shows the exact wire length, uses binary for non-nibble-aligned frames,
and reports the RX, comparison, result ID, or timer operands used by
each instruction.

### Worked examples

The canonical [board configuration](examples/config/board_config.json)
reproduces the 12-instruction handwritten example at 50 MHz, with a
32-bit frame capacity. Both profiles are fictional.

| Example | Template and observed frame |
| --- | --- |
| ADC write | The write bit `0`, seven address bits, and 16-bit MSB-first value compile register 5 and value `0x1234` to `0x051234` in 24 clocks. |
| ADC read and automatic VERIFY | The read bit `1`, seven address bits, eight dummy bits, and sixteen zero TX bits compile register 5 to `0x85000000`. The 16-bit RX field begins at offset 16. |
| PLL poll | The opcode `101`, three address bits, and seven zero TX bits compile register 3 to `1010110000000` in 13 clocks. Read six bits from offset seven in logical LSB-first order. |
| Group-specific access | In [the group fixture](sim/generated_groups.json), one physical select handles a 16-bit write-only register, four 16-bit read-only formats, a 3-bit read-only range, and a 1-bit read-only fixed register. Register `0x203` selects the 3-bit RX field at offset 10 of the 13-bit frame. |
| Fixed-register opcode | The same fixture defines a singleton interval `0..0` with TX `1` and a 1-bit RX field at offset zero. The opcode selects the register and the result still carries register zero. |

To split a 12-bit MSB-first address around reserved wire bits, use this
write template with a 16-bit MSB-first value.

```json
{"tx": [
  {"constant": "0b10", "bits": 2},
  {"field": "address", "offset_bits": 0, "bits": 4},
  {"constant": 0, "bits": 2},
  {"field": "address", "offset_bits": 4, "bits": 8},
  {"field": "value"}
]}
```

Address `0xABC` and value `0x1234` yield
`10 | 1010 | 00 | 10111100 | 0001001000110100`, or `0xA8BC1234` in
32 clocks. For the split-value write in the group fixture, select
LSB-first **byte** order and MSB-first **bit** order. The complete
logical value `0x1234` starts as `0011010000010010`. Replacing the whole
value with slices `(offset_bits, bits)` of `(5, 7)`, `(12, 4)`, and
`(0, 5)` produces `1000001 | 0010 | 00110`, giving `0xA8BC8246`
with the same split address and constants.

### Generated package and integration

The package exposes these four constants.

| Constant | Type | Use |
| --- | --- | --- |
| `C_CLK_FREQ_HZ` | `positive` | `g_clk_freq_hz` on both instances. |
| `C_FRAME_BITS` | `positive` | `g_max_frame_bits` on both instances. |
| `C_DEVICES` | `t_spi_device_array` | `g_devices` on both instances, indexed from zero. |
| `C_PROGRAM` | `t_spi_program` | `g_program` on the sequencer, indexed from PC zero. |

Analyze the two public packages, the two cores, the generated package,
and [the integration top](sim/generated_config_top.vhd) in that order.
The top connects command/response ports directly, uses the same
generated physical constants for both cores, and exposes the SPI,
result, configuration, and error interfaces.
The example imports `board_config_pkg`. If you change the JSON `name`,
change the top's `use work.board_config_pkg.all;` to import the
corresponding `<name>_pkg`.

```text
ghdl -a --std=93 src/lm_spi_master_pkg.vhd src/lm_spi_seq_pkg.vhd src/lm_spi_master.vhd src/lm_spi_sequencer.vhd board_config_pkg.vhd sim/generated_config_top.vhd
ghdl --synth --std=93 generated_config_top
```

Each register instruction spells out the device, logical address,
canonical frame, and frame length. Nibble-aligned frames use exact
hexadecimal literals, and other frame lengths use exact binary
strings. Unused upper bits are zero-filled by `f_frame`. The package
uses the library constructors and static constants throughout.
Instantiate the design with the specified system clock and follow the
[master board guidance](#master-limitations-and-board-integration).

The compiler validates structure and representability. Confirm actual
peripheral commands, timing, select behavior, and field layouts against
the peripheral documentation. Schema v1 covers one static frame per
attempt and one contiguous RX field. Pipelined or dependent transactions,
disjoint RX fields, runtime arithmetic, and scripted or expressive
configuration fall outside that contract.

### Output publication and diagnostics

The generator rejects destination symlinks, nonregular files, and
aliases of the input, including hard links. It compares an existing
regular destination to the complete output. Identical bytes are
reported as `Unchanged`, preserving the existing entry and metadata.
Different contents require `--force`.

The complete new file is staged in the destination directory. The
default mode publishes it with an atomic hard link that fails if
another file has appeared at the same path. A concurrent identical
file is kept and reported as `Unchanged`. A different concurrent file
is kept and reported as an error. When hard linking fails, the
diagnostic distinguishes unsupported filesystems from ambiguous
permission errors. Use a destination with hard-link support for this
mode. FAT, exFAT, network drives, and macOS lack verification here.

With `--force`, the final directory entry is inspected again before
atomic replacement, which can replace a regular file created by another
process during generation. For a trusted destination directory, this preserves
the input and leaves hard links to the old output inode intact. The
entry can change after the final check. Avoid concurrent path renames
when using force. On POSIX, new files use mode `0666` masked by the
process umask. Forced replacement of an existing file carries over
its read/write permission bits and clears execute and special bits.
Replacement creates a new file, so ownership, extended attributes and
Windows ACLs follow filesystem behavior.

Use a trusted destination directory. Atomic publication makes the
complete file visible at once. The generator provides no crash
durability guarantee and uses no `fsync` protocol. It normally cleans up
staging files after publication or failure, but abrupt termination such
as `SIGKILL` can leave a staging file behind. Cleanup errors are
reported separately and the primary result is preserved.
Exit status is 0 for success, 1 for input, validation, or output
failure, and 2 for CLI usage errors. Errors go to stderr with categories
and contextual paths such as `devices.adc.access.read.rx.offset_bits`.

### Generator verification

These commands work in Bash and PowerShell. The first two need only
Python. The complete generator regression also requires GHDL on PATH
or via `--ghdl`. Standalone RTL regression commands remain independent
of Python.

```text
python -B -m unittest discover -s tools -p "test_gen_spi_config.py"
python -B -m unittest discover -s sim -p "test_run_config_regression.py"
python -B sim/run_config_regression.py
```

The regression runs strict schema, independent chronological bit-oracle,
golden byte, subprocess CLI, permission, and atomic publication tests.
The oracle runs 350 base configurations under both physical master
serialization settings, for 700 program instances.
It generates VHDL in a temporary directory, checks canonical board
equivalence, and simulates physical transactions with the existing
sequencer and master. It uses a separate 100 kHz board JSON with matching
simulation clock and scaled device and application timing. It checks
verify and timeout failures, periodic backpressure, split fields, all
four logical RX orders, SPI modes 0 through 3, 1-, 13-, and 128-bit
frames, device 255, and finite completion at END_PROGRAM at PC 255.
It also simulates the shortest accepted WAIT_UNTIL timeout and shows that the
sequencer times out when the same timeout is one clock too short.
The runner limits each direct subprocess to 120 seconds and requires
each simulation to exit successfully with exactly one success marker
and no GHDL error, failure, or simulation watchdog diagnostic.
Six generated programs also receive VHDL-93 synthesis checks. The
checker requires `rising_edge(clk_i)` and flags unexpected clock
expressions, falling-edge and event-based constructs, and multiplication
or division outside the recognized packed RX word selection. GHDL 6
can express that selection as indexing by a constant stride of 32.
The checks cover the text forms expected in the generated netlists.
FPGA resource mapping and hardware timing verification are target-specific.

## Quick start

1. Add `src/lm_spi_slave.vhd` directly to the VHDL project. The core requires
   no external RTL, support package, generated wrapper, verification library,
   or vendor primitive.
2. Set `g_data_width`, `g_msb_first`, `g_cpol`, `g_cpha`, and
   `g_ssel_active_level` for the attached SPI controller.
3. Connect the SPI pins and provide `clk_i` faster than `spi_sck_i`. Apply the
   CDC and I/O constraints described in
   [`constraints/README.md`](constraints/README.md).
4. Configure the controller for the select timing in
   [First-word timing](#first-word-timing). Handshake the first TX word into the
   `clk_i`-domain mailbox before slave select asserts. A word accepted later can
   miss the first position. Capture every `rx_data_o` word when `rx_valid_o` pulses.

Run the complete regression from Bash on Linux or WSL:

```bash
bash sim/run_ghdl.sh
```

Run the same release regression from Windows PowerShell:

```powershell
./sim/run_ghdl.ps1
```

## Generics

| Generic | Type | Default | Contract |
| --- | --- | --- | --- |
| `g_data_width` | `positive` | `32` | Parallel TX/RX word width; must be at least 8 |
| `g_msb_first` | `boolean` | `true` | `true` transfers the most-significant bit first; `false` transfers the least-significant bit first |
| `g_cpol` | `std_logic` | `'0'` | SCK idle polarity; must be `'0'` or `'1'` |
| `g_cpha` | `std_logic` | `'0'` | SPI clock phase; must be `'0'` or `'1'` |
| `g_ssel_active_level` | `std_logic` | `'0'` | Active level of `spi_ssel_i`; must be `'0'` or `'1'` |

Configuration is fixed at elaboration. Invalid width, CPOL, CPHA, and
slave-select-level values fail assertions.

## Public interface

| Port | Direction | Meaning |
| --- | --- | --- |
| `clk_i` | input | Rising-edge application clock and CDC destination clock |
| `rst_n_i` | input | Active-low reset; synchronous to `clk_i` state and asynchronous to SPI/SCK-domain state |
| `spi_ssel_i` | input | Asynchronous slave select, active at `g_ssel_active_level` |
| `spi_sck_i` | input | External SPI serial clock |
| `spi_mosi_i` | input | Controller-to-slave serial data |
| `spi_miso_o` | output | Slave-to-controller serial data; `'Z'` while deselected |
| `tx_data_i` | input | `g_data_width`-wide word offered for transmission |
| `tx_valid_i` | input | Offered TX word is valid |
| `tx_ready_o` | output | Source-domain TX mailbox can accept a word |
| `tx_underflow_o` | output | One-`clk_i`-cycle pulse for each word transmitted without queued data |
| `rx_data_o` | output | Most recently delivered `g_data_width`-wide received word |
| `rx_valid_o` | output | One-`clk_i`-cycle pulse when `rx_data_o` is delivered |

## SPI protocol behavior

The mode generics map to standard SPI edges as follows. The leading edge is the
first SCK transition away from the idle `g_cpol` level.

| Mode | `g_cpol` | `g_cpha` | SCK idle | MOSI capture / MISO sample edge | MISO change edge |
| ---: | ---: | ---: | --- | --- | --- |
| 0 | `'0'` | `'0'` | LOW | leading rising | trailing falling |
| 1 | `'0'` | `'1'` | LOW | trailing falling | leading rising |
| 2 | `'1'` | `'0'` | HIGH | leading falling | trailing rising |
| 3 | `'1'` | `'1'` | HIGH | trailing rising | leading falling |

With `g_msb_first = true`, bit `g_data_width - 1` is transferred first. With
`g_msb_first = false`, bit 0 is transferred first. For CPHA 0, the first MISO
bit is presented after selection and before the first capture edge. For CPHA 1,
the first MISO bit is launched on the first change edge.

The slave accepts either active polarity through `g_ssel_active_level` and can
transfer consecutive words without deasserting `spi_ssel_i`. `spi_miso_o` is
released to `'Z'` immediately whenever the slave is deselected, allowing a
shared MISO bus when the board-level electrical design supports it.

Deselection before all `g_data_width` capture edges discards the partial RX
word. A TX word is consumed at one specific SCK edge with the slave selected.
The rule is the same for the first word and for each following word of a
continuous transfer.

| CPHA | Consumption edge of a TX word |
| ---: | --- |
| 0 | First MISO change edge after the capture edge of that word's first bit. The change edge that closes the previous word does not consume the new one. |
| 1 | MISO change edge that launches that word's first bit. |

A word deselected at or after its consumption edge is not replayed. A word
deselected before that edge stays queued and is sent whole in the next selected
transaction. With CPHA 0, the controller may therefore already have captured
the first bit of a word that is sent again.

## TX valid and ready contract

A TX word is accepted only on a rising `clk_i` edge outside reset where
`tx_valid_i = '1'` and `tx_ready_o = '1'`. The producer may assert
`tx_valid_i` while not ready, but it must then hold both `tx_valid_i` and
`tx_data_i` stable until a handshake. Data presented only while
`tx_ready_o = '0'` and removed before a handshake is not accepted.
After a successful handshake, the producer may change its inputs; the core's
source-domain mailbox retains the accepted word.

`tx_ready_o` reports capacity in the one-entry source-domain TX mailbox. It
does not mean that the SPI serializer is idle. When the SPI domain acknowledges
capture of the current mailbox word, `tx_ready_o` reasserts after return-path
CDC latency, so the next word can be queued while the current SPI word is still
running.

A word accepted before `spi_ssel_i` asserts is sent as the first word of the
transaction. A word accepted after the slave observes selection waits for a
following word. Both rules depend on the select timing in
[First-word timing](#first-word-timing).

For a gap-free continuous transfer, each later word must be accepted early
enough for its request toggle to traverse the synchronized SPI change-edge path
before the next word boundary. This timing depends on `clk_i`, `spi_sck_i`,
phase, and implementation delays; `tx_ready_o` reassertion alone is not a
promise that a newly accepted word can meet an imminent boundary.

The mailbox data remains stable until the SPI domain captures the complete
word. A late refill for a later word of a continuous transfer therefore cannot
tear or mix word data. If it misses the boundary, the slave sends the underflow
word and preserves the accepted refill for the following word.

### First-word timing

The application may complete a TX handshake at any time if the integration
meets all these conditions, measured at the slave pins:

1. `clk_i` runs without interruption, during transactions and between them.
2. The interval from slave-select assertion to the first SCK edge is at least
   **four `clk_i` periods**.
3. With CPHA 0, the same interval is also at least **three `clk_i` periods plus
   the complete first-bit delay**. This is the delay from the request and data
   registers through the MISO logic and pad, the board, and the setup time of
   the controller. If the controller samples before the slave receives the
   first SCK edge, add that difference.
4. The timing constraints in [`constraints/README.md`](constraints/README.md)
   are applied.

Every accepted word is then sent whole, exactly once, and in order. Its position
depends on when it is accepted:

| Handshake, for a mailbox that is empty at selection | Position |
| --- | --- |
| Before slave select asserts | First word of the transaction, if slave select was inactive for at least two `clk_i` periods |
| Up to two `clk_i` periods plus the select input delay after assertion | First word, or held as below |
| Later, before the first-word decision | Held. Never the first word, even if SCK starts much later |
| After the first-word decision | A following word, as in any continuous transfer |

When a word is held, the first word of the transaction is all zeros. It gives
exactly one underflow event if the transaction reaches the
[consumption edge](#spi-protocol-behavior) of that word, which is the first-word
decision. The held word goes out at the first later word boundary that its
synchronized request can reach. If the transaction ends earlier, it stays queued
for the next one. For example, an application that loads its data when it sees
slave select assert normally sends that data one word later. It must not rely on
that position, because a fast response can fall in the second row of the table.

If slave select is inactive for less than two `clk_i` periods, the slave may not
observe the release. A queued word can then miss the first word of the next
transaction, and be sent one word or one transaction later. This repeats, with
no upper limit, while the inactive times stay that short and every transaction
ends before the slave observes its first-word decision. The word is not lost or
duplicated. In every case the inactive pulse must meet the minimum width and
recovery time of the asynchronous register controls in the target device.

**Where the numbers come from.** The slave observes selection through two
synchronizer stages. A word accepted meanwhile can still be published to the SPI
domain up to two `clk_i` periods after the select change reaches the first
stage. The third period covers the select input delay and an uncertain first
sample. The published request and data must then reach their destination. Inside
the slave they have the fourth period. With CPHA 0 the first bit has no SCK
register: the controller samples it on the first SCK edge, so the complete
delay to the controller replaces the fourth period.

**Example where condition 3 is stricter.** With `clk_i` at 40 MHz, the period is
25 ns and condition 2 gives 100 ns. If the slave needs 12 ns from its registers
to the MISO pad, the board 3 ns, and the controller 15 ns of setup, the
first-bit delay is 30 ns. Condition 3 gives 3 × 25 + 30 = 105 ns. The interval
must be at least 105 ns.

**Shorter select-to-SCK interval.** If condition 2 or 3 is not met, only a word
that meets all of these rules is guaranteed to be sent whole as the first word:

- it is accepted early enough before selection for the request and data to be
  stable at their destinations, at least one `clk_i` period, or the complete
  first-bit delay with CPHA 0 if that is longer;
- slave select was inactive for at least five `clk_i` periods or, with CPHA 0,
  four periods plus the complete first-bit delay if that is longer;
- it was not accepted near the previous selection either, if that transaction
  also had a short interval. The risk starts at the margin of the first rule
  before that selection and ends at that transaction's first-word decision.

The second rule matters for a word queued during a transaction that ended before
the slave observed its first-word decision. That word becomes visible to the SPI
domain only after the slave observes the release. Any other word can be sent
mixed, lost, or duplicated.

## RX delivery contract

Each complete SPI word is held in the SPI capture domain and delivered later
into the `clk_i` domain. On delivery, `rx_data_o` updates with the complete word
and `rx_valid_o` pulses for exactly one `clk_i` cycle.

There is no RX ready or backpressure input. The consumer must capture every
word on its `rx_valid_o` pulse or add application-level buffering. An incomplete
word is discarded when the slave is deselected and produces no valid pulse. A
word completed immediately before deselection remains latched and is still
delivered after the CDC latency.

Delivery uses a completed-word event toggle. `clk_i` must be faster than
`spi_sck_i`, and consecutive completed-word events must be slow enough for the
destination synchronizer to observe each toggle; otherwise events can alias.

## Underflow behavior

If no TX word is available when a new SPI word begins, the slave emits an
all-zero word of `g_data_width` bits. One underflow event is generated for each
such word, at the edge where a queued word would have been
[consumed](#spi-protocol-behavior). An empty word deselected before that edge
reports no underflow. After event-toggle synchronization, `tx_underflow_o`
pulses for exactly one `clk_i` cycle.

Underflow does not alter RX operation. Within a continuous transfer, a later
word accepted too late for the current boundary is preserved for the next
boundary rather than being inserted into the word already in progress. A first
word accepted too late gives one underflow event if the
[first-word timing](#first-word-timing) is met.

## Reset behavior

`rst_n_i` is active low. Reset is synchronous for state clocked by `clk_i` and
asynchronous for the SPI/SCK-domain state. After reset has been observed
sufficiently by all relevant domains, the TX mailbox is empty, `rx_data_o` is
zero, `rx_valid_o = '0'`, and `tx_underflow_o = '0'`.

Assert and release reset only while `spi_ssel_i` is inactive. Keep
`spi_sck_i` at its idle `g_cpol` level throughout reset assertion and release,
and allow reset to be observed sufficiently by all domains before starting
normal activity. Reset while selected is outside the supported integration
contract.

MISO release during reset is guaranteed by keeping the slave deselected:
`spi_miso_o` is then `'Z'` regardless of the selected-transfer state. No
special MISO behavior is guaranteed for reset asserted during an active
selected transfer.

## CDC and integration

`clk_i` and `spi_sck_i` are unrelated clock domains. Completed RX words, TX
requests and acknowledgements, and underflow events cross between them using
toggle-based protocols. Multi-bit RX and TX values are bundled with those
events and held stable across the crossing.

The first TX word is an intentional exception. No SPI clock edge is available
before selection, so its request cannot pass through a synchronizer in the SPI
domain. The slave observes selection in `clk_i` instead, and stops changing the
request before the first SCK edge. This needs the select-to-SCK interval in
[First-word timing](#first-word-timing).

These protocol rules do not replace static-timing or CDC constraints. See
[`constraints/README.md`](constraints/README.md) for the crossing structures,
protocol assumptions, and target implementation responsibilities.

## Verification

Both native runners verify the master and sequencer as described in
[Master verification](#master-verification) and
[Sequencer verification and limitations](#sequencer-verification-and-limitations).
They also perform the following slave checks.

- VHDL-93 RTL analysis with warnings promoted to errors;
- VHDL-93 GHDL synthesis;
- VHDL-2008 testbench analysis, elaboration, and simulation;
- eight functional configurations covering modes 0-3, both bit orders, both
  slave-select polarities, and widths 8, 9, 12, 16, and 32;
- four expected-failure tests for width below 8 and invalid CPOL, CPHA, and
  slave-select-level values.

The functional regression checks normal transfers, held-valid ready/valid
behavior, writes presented without a handshake, continuous refill, late refill
without torn words, partial transaction deselection, queued-word preservation,
deselection on both sides of the consumption and underflow edge for the first
and a following word,
post-activity reset, all-zero underflow data and one-cycle underflow pulses,
completed-word delivery after immediate deselection, and high-impedance MISO
release.

A separate runner checks the first TX word. It needs Python 3.10 or later and no
additional packages.

```bash
python3 sim/run_first_word_regression.py
python3 sim/test_run_first_word_regression.py
```

It adds separate delays to the groups of registers that read the TX request,
data, slave select, and first-word state, in a temporary copy of the RTL. It then varies the
acceptance time, the previous transaction, the inactive time, the select-to-SCK
interval, and the clock phase together. It covers the four modes, both bit
orders, both select polarities, widths 8, 9, 13, and 32, aborted and continuous
transfers, and reset. The delays use nearly all of the budget in
[`constraints/README.md`](constraints/README.md). The checks include the
position of the word as well as its integrity, and the rules for a shorter
select-to-SCK interval. The second command inserts
defects in temporary copies and checks that the regression detects them. The
injected delays model skew. They do not model metastability.

Run either native entry point:

```bash
bash sim/run_ghdl.sh
```

```powershell
./sim/run_ghdl.ps1
```

Continuous integration uses GHDL 6.0.0 with the mcode backend on Ubuntu 24.04
and Windows Server 2025. The Bash runner and the generator regression have also
been run with GHDL 4.1.0. GHDL 1.0.0, as packaged by Ubuntu 22.04, is not
sufficient: it does not support the analysis options of the native runners, and
its synthesis of the generated top exceeds the 120-second limit.

Test that the runners reject simulations stopped by a GHDL watchdog:

```bash
bash sim/test_run_ghdl.sh
```

```powershell
./sim/test_run_ghdl.ps1
```

The regression is simulation and GHDL synthesis evidence. It is not formal
verification, timing closure, FPGA or ASIC implementation, hardware testing,
or interoperability certification.

## Limitations and integration assumptions

The slave does not provide:

- RX backpressure or an RX FIFO;
- a TX FIFO beyond the one-entry source-domain mailbox;
- run-time changes to width, bit order, mode, or select polarity;
- multi-I/O SPI, Dual/Quad/Octal SPI, protocol framing, register maps, CRC, or
  command interpretation;
- slave-select filtering, clock control, or clock stretching;
- defined behavior for reset while selected;
- protection of a TX word accepted near selection when the
  [first-word timing](#first-word-timing) is not met.

The integration must keep `clk_i` faster than `spi_sck_i`, meet the completed
word event-rate assumption, meet the first-word timing, operate slave select
consistently with the selected SPI mode, and constrain all CDC, external I/O,
select, reset, and tri-state timing for the target device and board. The core
specifies no universal maximum SCK frequency.

## Development and contributing

Install the repository-managed Git hooks once per clone:

```bash
bash tools/install_git_hooks.sh
```

```powershell
./tools/install_git_hooks.ps1
```

Run repository hygiene before proposing a change:

```bash
bash tools/check_repo_hygiene.sh --full
```

```powershell
./tools/check_repo_hygiene.ps1 -Mode Full
```

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the complete contribution and
release-candidate workflow.

## License

Copyright 2024-2026 LogiMentor Srl. Licensed under the
[Apache License 2.0](LICENSE).
