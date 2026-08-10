# Changelog

All notable changes to this project will be documented in this file.

The project follows [Semantic Versioning](https://semver.org/) and keeps
unreleased changes under the heading below.

## Unreleased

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
