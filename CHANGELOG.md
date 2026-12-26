# Changelog

All notable changes to this project will be documented in this file.

The project follows [Semantic Versioning](https://semver.org/) and keeps
unreleased changes under the heading below.

## Unreleased

## 0.3.0 - 2026-12-26

The slave can accept a first TX word at any time, if the controller meets the new
select timing. Ports and generics are unchanged.

### Behavior change

- **A TX word accepted after the slave observes selection is never the first word
  of that transaction, even if SCK starts much later.** The first word is then all
  zeros, with one underflow event if the transaction reaches the consumption edge
  of that word. The accepted word stays queued and is sent next. For example,
  an application that loads its data when slave select asserts, and relied on a
  long wait before SCK, sent that data first with 0.2.1. That data now normally
  goes out one word later. Load the word before selection to send it first.
- Slave select must be inactive for at least two `clk_i` periods for a queued word
  to be sent first in the next transaction. After a shorter release, which 0.2.1
  accepted, the word can be sent one word or one transaction later.
- An integration that preloads its words but uses a select-to-SCK interval shorter
  than the new minimum must now also keep slave select inactive for at least five
  `clk_i` periods. With CPHA 0 and a slow MISO path the limit is longer. See
  "First-word timing" in the README.

### Known limitations

- The protection needs at least four `clk_i` periods between slave select and the
  first SCK edge. With CPHA 0 it also needs three periods plus the complete delay
  to the controller sample. With a shorter interval, a word accepted near
  selection can still be sent mixed, lost, or duplicated.

### Added

- A slave first-word regression with skew injected in a temporary copy of the RTL,
  and tests that check that it detects defects. Both run in continuous
  integration.
- A master and slave integration test with select timing computed from the slave
  clock.

### Changed

- The slave observes slave select and the first-word decision in `clk_i`, and
  holds a late word until it can be sent safely. The consumption and underflow
  edges are unchanged.

### Clarified

- The unsynchronized paths into the SPI domain, the constraint that each one
  needs, and the conditions for a CDC waiver.
- The `cs_setup_ns` and `cs_inactive_ns` values for a master connected to
  `lm_spi_slave`.

## 0.2.1 - 2026-12-26

Maintenance release. The RTL, its interfaces, and its generics are unchanged.

### Known limitations

- The slave does not guarantee the first TX word of a transaction unless the
  word is preloaded before slave select asserts. In all four SPI modes, a late
  word can be sent mixed, lost, or duplicated, even without an underflow pulse.
  With an asynchronous controller, the system must guarantee the preload.

### Added

- Slave tests that deselect on both sides of the TX consumption and underflow
  edge, for the first and a following word, in all four SPI modes.
- Watchdog detection tests for the Bash and PowerShell runners.
- Generator and RTL checks on both sides of the minimum WAIT_UNTIL timeout.

### Changed

- The configuration generator now rejects a `wait_until` timeout that is
  shorter than one complete attempt. Configurations accepted by 0.2.0 can
  therefore be rejected. Such programs always ended in `err_poll_timeout`.
  The diagnostic gives the JSON path, the requested timeout, and the minimum.

### Fixed

- Reject GHDL delta-cycle watchdog stops with timestamped diagnostics in the
  Bash and PowerShell runners. A simulation interrupted after its success
  marker could previously be reported as passed.
- Prepare the continuous-integration runners for the GHDL setup action, which
  needs a current Ubuntu package index and `unzip` on Windows.

### Clarified

- The exact SCK edge at which the slave consumes a TX word or reports underflow
  for each clock phase, including deselection before that edge.
- The late-word guarantees, which cover only later words of a continuous
  transfer.
- Synchronizer attribute guidance by vendor, because `ASYNC_REG` applies to
  AMD tools.
- The JSON generator description in the sequencer chapter, the functions that
  the slave does not provide, and the tested GHDL versions.

## 0.2.0 - 2026-12-04

### Added

- Deterministic schema-v1 SPI configuration compiler with a standard-library
  Python CLI, physical timing inspection, split-field frames, register groups,
  and static VHDL-93 program and device constants.
- Fictional ADC and PLL JSON example, generated-package integration top,
  cross-platform CLI and atomic-publication tests, and generated-program
  pin-level simulation and synthesis checks.
- Standalone VHDL-93 SPI master with a single outstanding ready/valid command,
  variable-length full-duplex frames, and static per-device modes, bit orders,
  select polarities, clock rates, and timing.
- Independent master pin-level verification, integration with the released
  slave, invalid-configuration tests, and four concrete master synthesis
  checks through 256 devices × 128 bits in the Bash and PowerShell regressions.
- Cycle-exact inactive, reset recovery, and odd-clock boundary tests,
  full-duplex boundary-device coverage, and shared-bus integration fixtures
  grouped by CPOL.
- Autonomous VHDL-93 SPI sequencer for static configuration, verification,
  polling, and periodic monitoring, with chronological frames and configurable
  RX field extraction.
- Two-device integration example, command and physical-bus simulations,
  sequencer timer and invalid-program checks, and four sequencer synthesis
  fixtures in both native runners.
- Cycle-exact polling coverage for deadline ties, intervals that outlast the
  timeout, and response timing with a sampled command stall. The sequencer
  regression also executes through PC 255, addresses device 255, and
  verifies RX routing and reset with a high-PC result pending.

### Fixed

- Reject GHDL watchdog stops with timestamped diagnostics in the generated
  SPI regression, including when GHDL exits successfully after the success
  marker.

### Clarified

- Master startup and reset guarantees, integer frequency limits, response
  timing, and board-level setup, hold, and shared MISO requirements.
- Static sequencer elaboration constraints, RX routing and synthesis
  limitations, and the register metadata used by the configuration generator.

## 0.1.0 - 2026-08-10

### Added

- Dependency-free, synthesizable VHDL SPI slave supporting modes 0-3,
  MSB-first and LSB-first transfers, configurable slave-select polarity, and
  configurable word widths of at least 8 bits.
- A valid/ready-style transmit mailbox, receive-valid indication, transmit
  underflow reporting, and high-impedance MISO release while deselected.
- Documented clock-domain-crossing and integration timing constraints for the
  independent system and SPI clock domains.
- Deterministic, self-checking regression coverage for protocol modes, bit
  orders, select polarities, word widths, reset, continuous transfers,
  backpressure, underflow, and bus release.
- Native Bash and PowerShell GHDL regression and synthesis checks, continuous
  integration, managed Git hooks, and public-repository hygiene checks.
- Public release metadata, contribution and security guidance, the shared
  LogiMentor VHDL coding standard, and cross-platform text-file conventions.
