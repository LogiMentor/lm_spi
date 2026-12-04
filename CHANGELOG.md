# Changelog

All notable changes to this project will be documented in this file.

The project follows [Semantic Versioning](https://semver.org/) and keeps
unreleased changes under the heading below.

## Unreleased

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
