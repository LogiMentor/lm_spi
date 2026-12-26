# CDC and timing constraints

`lm_spi_slave` contains two unrelated clock domains: the application clock
`clk_i` and the externally supplied SPI clock `spi_sck_i`. Integration must
declare both clocks and constrain their asynchronous relationship using the
methodology required by the target FPGA or ASIC flow.

This document separates three concerns:

- **Protocol assumptions** define how the environment must operate the core.
- **CDC structures** describe how the RTL transfers events and bundled data.
- **STA responsibilities** define what target-specific constraints and reviews
  must accomplish.

The bundled-data crossings are not ordinary synchronous multicycle paths. Do
not apply a naive synchronous multicycle exception merely because the protocol
holds data stable for multiple clock edges.

## Protocol assumptions

- `clk_i` must be faster than `spi_sck_i`. Consecutive completed-word and
  underflow event toggles must be separated sufficiently for their destination
  synchronizers to observe every change without aliasing.
- The first TX word must complete its `tx_valid_i`/`tx_ready_o` handshake early
  enough for the internal mailbox word and request state to be stable with
  sufficient setup margin before `spi_ssel_i` is asserted and before the first
  relevant SCK edge. The producer does not need to hold `tx_data_i` after the
  handshake.
- Later TX words must be accepted early enough for the synchronized request to
  reach the SPI change-edge domain before the intended word boundary.
- Assert and release `rst_n_i` only while slave select is inactive. Hold
  `spi_sck_i` at its configured idle CPOL level and allow reset to be observed
  sufficiently by all domains before normal activity.
- External SPI timing, electrical loading, and shared-bus behavior must satisfy
  the controller, board, and target-device requirements.

These operating rules establish data stability for the bundled crossings, but
they do not by themselves constitute timing exceptions or prove physical CDC
implementation quality.

## CDC structures

### RX completed-word crossing

When a complete word is captured, the SPI capture domain stores it in a
dedicated register and toggles a completed-word event bit. The event toggle
crosses through synchronization stages into `clk_i`. The destination detects
the synchronized change and only then captures the bundled RX register into
`rx_data_o` and pulses `rx_valid_o`.

The SPI-domain RX register remains stable until the next complete word. Slave
deselection clears an incomplete shift operation but does not clear an already
completed word or its event, so a word completed immediately before deselection
can still cross after synchronization latency.

### TX request crossing

A rising-`clk_i` ready/valid handshake captures `tx_data_i` into a one-entry
source-domain mailbox and toggles a request bit. The request toggle is
synchronized into the SPI change-edge domain selected by the configured
CPOL/CPHA mode. Mailbox data remains stable while the request is outstanding.

At a word boundary, the SPI domain captures the complete bundled mailbox word
before acknowledging the request. The source mailbox cannot accept replacement
data until the acknowledgement has returned to `clk_i`. Within a continuous
transfer, a request for a later word that arrives too late for one boundary
therefore remains coherent and pending for the next word; it is not mixed into
a word already in progress. The first word after selection does not have this
protection. See [First TX word exception](#first-tx-word-exception).

### TX acknowledgement crossing

The acknowledgement is a single-bit toggle synchronized from the SPI
change-edge domain back into `clk_i`. `tx_ready_o` reasserts only after the
returned acknowledgement matches the source request toggle. It reports source
mailbox capacity, not serializer idleness or guaranteed timing to an imminent
SPI word boundary.

### Underflow event crossing

Each word boundary without an available TX word toggles an underflow event in
the SPI change-edge domain. That single-bit toggle is synchronized into
`clk_i`, where each observed change produces one `clk_i`-cycle
`tx_underflow_o` pulse. The same no-alias event-rate requirement applies to
successive underflow events.

### First TX word exception

The first TX word after selection is intentionally different from later
mailbox transfers. Before selection there is no active SPI edge on which the
ordinary request synchronizer can advance. The first word therefore uses a
preselected/setup relationship to the accepted source mailbox rather than
being treated as an ordinary synchronized request event.

The integration must complete the first-word handshake before asserting
`spi_ssel_i` and provide sufficient setup margin from the stable mailbox data
and request state to selection and the first applicable SCK change/sample
edges. Do not analyze the first word as though it had traversed the normal
two-stage request synchronizer before use.

The request toggle reaches the mailbox data capture, the acknowledgement, and
the underflow state directly for this word, without a synchronizer and through
separate registers. A handshake that completes near the first SCK edges can
make these registers decide differently. The word can then be mixed, lost, or
duplicated, with or without an underflow event, in all four SPI modes. No
timing constraint removes this risk when the preload requirement is violated.
With an asynchronous controller, the system must guarantee the interval
between the handshake and selection.

## Synchronizer attributes by vendor

The RTL marks both stages of each toggle synchronizer with `ASYNC_REG`:
`s_rx_toggle_d`/`_d2`, `s_tx_req_d`/`_d2`, `s_tx_ack_d`/`_d2`, and
`s_tx_underflow_d`/`_d2`. This is an AMD attribute. Other flows need their own
settings on the same registers.

| Flow | Guidance |
| --- | --- |
| AMD Vivado | [`ASYNC_REG`](https://docs.amd.com/r/en-US/ug901-vivado-synthesis/ASYNC_REG) preserves the registers and reaches later tools. Confirm the property on the implemented cells and review `report_cdc`. |
| Altera Quartus Prime | Set the [Synchronizer Identification](https://resources.altera.com/quartushelp/18.0/logicops/logicops/def_analyze_metastability.htm) option (`SYNCHRONIZER_IDENTIFICATION`) to `FORCED IF ASYNCHRONOUS` on the synchronizer registers. Review the metastability report. |
| Lattice Diamond | [`ASYNC_REG` is unsupported and ignored](https://www.latticesemi.com/support/answerdatabase/6/1/6/6160). Lattice suggests grouping the synchronizer registers with `HGROUP`. |
| Lattice Radiant, Microchip Libero SoC | Use the register preservation and placement attributes documented for the selected synthesis tool and version. Confirm that both stages remain separate registers. |
| GHDL with Yosys | Do not rely on `ASYNC_REG`. GHDL 4.1.0 omits it from its Verilog output. GHDL 6.0.0 writes it on wires, but after `synth_ecp5` in Yosys 0.72 no flip-flop cell carried it. Add tool-specific constraints and inspect the final netlist. |

These settings preserve or place registers. They do not synchronize the first
TX word and do not replace the constraints below. The repository checks only
the GHDL and Yosys observations above. Verify the other flows with the
documentation of the tool version in use.

## STA and implementation responsibilities

The repository does not ship a generic SDC or XDC file. Clock, register, and
pin names are synthesis-tool dependent, and an apparently portable constraint
could silently select the wrong objects or mask a real path. The target
integration must use its device and tool methodology to accomplish all of the
following:

- declare `clk_i` and `spi_sck_i` and constrain their asynchronous relationship
  appropriately;
- identify the single-bit synchronizer stages and preserve their CDC placement
  intent, using the RTL `ASYNC_REG` attributes or the
  [equivalent for the target tool](#synchronizer-attributes-by-vendor);
- inspect synthesis, implementation, and structural CDC reports to confirm
  that synchronizers were recognized and placed appropriately;
- protect TX and RX bundled-data coherence with target-specific maximum-delay,
  bus-skew, placement, or equivalent constraints where the implementation
  methodology requires them;
- constrain external MOSI, MISO, and SCK timing against the SPI controller and
  board requirements for every supported mode;
- account for slave-select assertion/deassertion timing and MISO output-enable
  or tri-state timing, including shared-bus contention margins;
- analyze recovery/removal and related asynchronous-control timing for reset
  and deselection in the SCK-domain state;
- review all unconstrained paths, unmatched constraints, exceptions, and CDC
  waivers rather than relying on broad false-path coverage.

Declaring the clocks asynchronous often changes how ordinary setup/hold paths
are analyzed, but it does not remove the need to protect the physical coherence
of bundled data or the first-word setup relationship. Likewise, protocol-held
data must not be justified with a naive synchronous multicycle exception.

Run the target flow's structural CDC analysis in addition to static timing
analysis. Waive only crossings that have been matched to the structures and
assumptions described above, with the target-specific rationale recorded at
the integration level.

See the normative public behavior and reset contract in the repository
[`README.md`](../README.md).
