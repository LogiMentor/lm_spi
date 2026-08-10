# lm_spi

Reusable VHDL SPI components from LogiMentor.

Current status:

- SPI slave supporting modes 0-3, MSB-first and LSB-first transfers, active-high
  or active-low slave select, and configurable word width
- dependency-free, self-checking slave testbench
- SPI master planned but not yet implemented

# Sources

The `src` folder contains `lm_spi_slave.vhd`.

# Simulation

The self-checking regression requires GHDL with VHDL-2008 support and no
third-party verification library.

On Linux, macOS, or WSL:

```bash
./sim/run_ghdl.sh
```

On Ubuntu or Debian, GHDL may be installed with:

```bash
sudo apt-get update
sudo apt-get install ghdl
```

On Windows PowerShell:

```powershell
./sim/run_ghdl.ps1
```

The regression covers all four SPI modes, both bit orders, both slave-select
polarities, multiple word widths, reset behavior, immediate slave deselection,
continuous words with distinct TX data, TX refill while a word is shifting,
late-refill behavior without torn words, TX underflow, the
`tx_ready_o`/`tx_valid_i` handshake, and MISO bus release.

# Development

Install the repository-managed Git hooks once per clone:

```bash
./tools/install_git_hooks.sh
```

or, from Windows PowerShell:

```powershell
./tools/install_git_hooks.ps1
```

The hooks check staged files, commit metadata, commit messages, and whitespace.
They use Bash when available and fall back to PowerShell. GitHub Actions runs
the native Bash tools on Ubuntu and the PowerShell tools on Windows, including
the complete GHDL regression and synthesis check.

# Interface contract

- `clk_i` must be faster than `spi_sck_i`. Completed RX words cross into the
  system domain through a toggle synchronizer, so received data and
  `rx_valid_o` do not depend on how soon slave select is released.
- The TX input is a valid/ready-style one-entry mailbox. A word is accepted on
  a rising `clk_i` edge when `tx_valid_i` and `tx_ready_o` are both high. The
  producer may hold `tx_valid_i` and `tx_data_i` stable until that handshake
  occurs. Writes presented while `tx_ready_o` is low are ignored.
- The first TX word must be accepted before slave select is asserted. While
  that word is shifting, `tx_ready_o` reasserts and an external FIFO may queue
  the next word. The mailbox data remains stable until the SPI clock domain has
  captured it, so continuous transfers do not cross an unsynchronized changing
  multi-bit bus.
- For a gap-free continuous transfer, queue each following word early enough
  for its request to pass two MISO-change edges before the next word begins.
  If no word is available, the slave transmits an all-zero word and pulses
  `tx_underflow_o` for one `clk_i` cycle.
- Assert reset while slave select is inactive. Reset is synchronous in the
  `clk_i` domain and asynchronous in the SPI clock domain.
- `spi_miso_o` is released to `'Z'` while the slave is not selected.

Integration-specific CDC and timing guidance is in
[`constraints/README.md`](constraints/README.md).

# License

Copyright 2024-2026 LogiMentor Srl. Licensed under the
[Apache License 2.0](LICENSE).
