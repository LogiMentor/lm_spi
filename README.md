# lm_spi

`lm_spi` provides a reusable, dependency-free SPI slave core in synthesizable
VHDL. The public entity, `lm_spi_slave`, has configurable word width, bit
order, clock mode, and slave-select polarity.

This README is the normative public interface and integration contract for the
core. The RTL uses IEEE libraries only and analyzes and synthesizes as
VHDL-93; the self-checking verification environment uses VHDL-2008.

## Scope and status

The first-release scope is one SPI slave. It supports SPI modes 0-3,
MSB-first and LSB-first transfers, active-low or active-high slave select, and
parallel word widths of at least 8 bits. Words may be transferred continuously
while the slave remains selected.

An SPI master is not implemented. This repository provides open-source RTL and
automated regression coverage; it does not claim formal protocol
certification, vendor-tool qualification, or hardware validation.

## Highlights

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
- [Quick start](#quick-start)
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
| `src/lm_spi_slave.vhd` | Synthesizable public SPI slave RTL |
| `sim/tb_lm_spi_slave.vhd` | Self-checking functional regression |
| `sim/tb_lm_spi_slave_invalid.vhd` | Expected-failure generic checks |
| `sim/run_ghdl.sh` | Native Bash analysis, synthesis, and regression runner |
| `sim/run_ghdl.ps1` | Native PowerShell analysis, synthesis, and regression runner |
| `constraints/README.md` | CDC structure and target-constraint guidance |
| `tools/` | Repository hygiene and Git-hook setup tools |
| `CONTRIBUTING.md` | Contribution and release-candidate checks |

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

Both native runners perform:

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

The current core does not implement:

- an SPI master;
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
