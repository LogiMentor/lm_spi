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

## Contents

- [Repository layout](#repository-layout)
- [SPI master](#spi-master)
- [Autonomous SPI sequencer](#autonomous-spi-sequencer)
- [Slave quick start](#quick-start)
- [Generics](#generics)
- [Public interface](#public-interface)
- [SPI protocol behavior](#spi-protocol-behavior)
- [TX valid and ready contract](#tx-valid-and-ready-contract)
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
| `sim/tb_lm_spi_sequencer.vhd` | Independent master-interface and application scoreboard |
| `sim/spi_seq_register_model.vhd`, `sim/tb_lm_spi_seq_bus.vhd` | Physical bus integration with independent behavioral peripherals |
| `sim/tb_lm_spi_seq_slave.vhd` | Sequencer-to-master-to-released-slave integration |
| `sim/tb_lm_spi_seq_timer.vhd`, `sim/tb_lm_spi_seq_invalid.vhd` | Timer and static validation regressions |
| `sim/lm_spi_sequencer_synth.vhd` | Finite and boundary synthesis fixtures |
| `src/lm_spi_slave.vhd` | Synthesizable public SPI slave RTL |
| `sim/tb_lm_spi_slave.vhd` | Self-checking functional regression |
| `sim/tb_lm_spi_slave_invalid.vhd` | Expected-failure generic checks |
| `sim/run_ghdl.sh` | Native Bash analysis, synthesis, and regression runner |
| `sim/run_ghdl.ps1` | Native PowerShell analysis, synthesis, and regression runner |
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

When attaching `lm_spi_slave`, match its fixed word width and mode, preload
its TX mailbox before select, and satisfy its application-clock, CDC, and
reset contract below. The master can change CPOL between transactions with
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

A future deterministic SPI generator will follow the schema and CLI
conventions of the [pinned I2C generator](https://github.com/LogiMentor/lm_i2c/tree/62beaf881771fc4ec4c9ac3e859c87ff2e8e54d7).
Its input will use `schema_version = 1` and require top-level `protocol = "spi"`,
`name`, `devices`, and `configuration`. Optional fields are `startup_delay_ms`
and `monitoring`, with periodic operations in `monitoring.operations`. The
byte-order fields are `register_address_byte_order` and
`register_data_byte_order`, without aliases.

The generator will resolve device aliases to indices deterministically and
use shared device-profile and frame-capacity constants. One immutable
normalized instruction representation will feed both deterministic VHDL-93
emission and `inspect`, including PC and SOURCE provenance. SOURCE stays in
software. Output will use explicit `device` and `frame_bits`, chronological
TX frames with VHDL-93-compatible literals for arbitrary bit lengths, and
defined logical bit and byte ordering. Automatic WRITE verification will
derive its physical read frame and RX descriptor independently of the write
frame.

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

## Quick start

1. Add `src/lm_spi_slave.vhd` directly to the VHDL project. The core requires
   no external RTL, support package, generated wrapper, verification library,
   or vendor primitive.
2. Set `g_data_width`, `g_msb_first`, `g_cpol`, `g_cpha`, and
   `g_ssel_active_level` for the attached SPI controller.
3. Connect the SPI pins and provide `clk_i` faster than `spi_sck_i`. Apply the
   CDC and I/O constraints described in
   [`constraints/README.md`](constraints/README.md).
4. Handshake the first TX word into the `clk_i`-domain mailbox before asserting
   slave select. Capture every `rx_data_o` word when `rx_valid_o` pulses.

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
word. A TX word whose serialization has started is considered consumed and is
not replayed after deselection. A queued following TX word that has not started
survives deselection and is used by the next selected transaction.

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

The first TX word must be accepted before `spi_ssel_i` is asserted. For a
gap-free continuous transfer, each later word must be accepted early enough
for its request toggle to traverse the synchronized SPI change-edge path before
the next word boundary. This timing depends on `clk_i`, `spi_sck_i`, phase, and
implementation delays; `tx_ready_o` reassertion alone is not a promise that a
newly accepted word can meet an imminent boundary.

The mailbox data remains stable until the SPI domain captures the complete
word. A late refill therefore cannot tear or mix word data. If it misses the
boundary, the slave sends the underflow word and preserves the accepted refill
for the following word.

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
such word. After event-toggle synchronization, `tx_underflow_o` pulses for
exactly one `clk_i` cycle.

Underflow does not alter RX operation. A word accepted too late for the current
boundary is preserved for the next boundary rather than being inserted into
the word already in progress.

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

The first TX word is an intentional exception: because no SPI clock edge is
available before selection, it relies on a preselected setup relationship, not
on the ordinary synchronized request path. Its handshake must complete early
enough for the internal mailbox word and request state to be stable with
sufficient margin before slave select and the first relevant SCK edge.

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
post-activity reset, all-zero underflow data and one-cycle underflow pulses,
completed-word delivery after immediate deselection, and high-impedance MISO
release.

Run either native entry point:

```bash
bash sim/run_ghdl.sh
```

```powershell
./sim/run_ghdl.ps1
```

The regression is simulation and GHDL synthesis evidence. It is not formal
verification, timing closure, FPGA or ASIC implementation, hardware testing,
or interoperability certification.

## Limitations and integration assumptions

The slave has the following limitations.

- RX backpressure or an RX FIFO;
- a TX FIFO beyond the one-entry source-domain mailbox;
- run-time changes to width, bit order, mode, or select polarity;
- multi-I/O SPI, Dual/Quad/Octal SPI, protocol framing, register maps, CRC, or
  command interpretation;
- slave-select filtering, clock control, or clock stretching;
- reset-while-selected behavior.

The integration must keep `clk_i` faster than `spi_sck_i`, meet the completed
word event-rate assumption, preload the first TX word, operate slave select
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
