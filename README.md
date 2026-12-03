# lm_spi

`lm_spi` provides two reusable, dependency-free VHDL cores. Use
`lm_spi_master` to exchange full-duplex frames with SPI peripherals and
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
| `g_clk_freq_hz` | `positive` | required | Actual `clk_i` frequency in Hz, up to 2,147,483,647 |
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
above half of `g_clk_freq_hz`, and timing values beyond the supported range.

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
holds VALID, data, and error stable until consumption. It keeps command READY
low and the SPI bus deselected while the response is pending.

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
50% nominal duty cycle and a frequency at or below the request. The master
supports nanosecond parameters and rounded intervals up to 2,147,483,647 in
their respective units. Requests for SCK above `g_clk_freq_hz / 2` fail
elaboration.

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

The master enforces a global inactive interval equal to the largest
rounded `cs_inactive_ns` among its profiles. The countdown starts at select
release and runs during response backpressure. Once the interval has ended
and the response has been consumed, `cmd_ready_o` is high and `busy_o` is
low. An already waiting command can be accepted on the next edge and
asserts select one cycle later. With immediate response consumption, the
minimum release-to-next-assertion gap is `max(4, inactive_cycles + 2)`
system clocks.

Hold `rst_n_i` low across at least one rising `clk_i` edge before first use.
READY, response VALID, and busy are masked low while reset is low. The edge
sampling reset cancels any in-flight command, response, and inactive
countdown. It clears the RX word and error, drives MOSI low, deselects every
device, and restores SCK to device zero's CPOL. In RTL, the selects and SCK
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
slave and master configurations of 1 device × 24 bits, 2 × 32, and 8 × 128.
The VHDL-2008 suite checks the master at 1-, 24-, and 128-bit capacities
with independent pin-level stimulus and a scoreboard. It includes
mixed-mode device changes, divider and timing rounding, invalid commands,
backpressure, and reset in each transfer stage. The integration test
exchanges 16 full-duplex frames with eight released, fixed-width slaves
sharing a resolved MISO bus. Each of the 11 invalid master configurations
must fail with its expected diagnostic.

### Master limitations and board integration

The master supports four-wire SPI with separate MOSI and MISO. Three-wire,
Dual, Quad, and Octal SPI are outside its scope. The frame capacity bounds
the continuous selected transfer. A longer stream requires a different
interface or a peripheral protocol that permits independent frames. Register
protocols and autonomous configuration programs belong in higher layers.

The RTL samples MISO on the rising system clock edge that launches the
capture edge on SCK, with no internal generated clock. Set I/O delay and
timing constraints for SCK, MOSI, MISO, and every select. Budget peripheral
clock-to-out time, board delays, pin skew, and MISO setup and hold for each
device profile. When attaching `lm_spi_slave`, match its fixed word width
and mode, preload its TX mailbox before select, and satisfy its application
clock, CDC, and reset contract below. RTL simulation and generic GHDL
synthesis establish logical behavior. Board validation and hardware timing
closure depend on the target implementation.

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

Both native runners verify the master as described in
[Master verification](#master-verification). They also perform the following
slave checks.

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
