# CDC and timing constraints

`lm_spi_slave` contains two unrelated clocks: `clk_i` and `spi_sck_i`.
Integrators must declare both clocks and describe their asynchronous
relationship in the constraints for the target FPGA or ASIC flow.

The RTL marks the first two stages of each single-bit synchronizer with the
portable `ASYNC_REG` attribute. Check the synthesis and implementation reports
to confirm that the target tool recognizes the attribute and places the stages
appropriately.

The multi-bit RX result and TX mailbox use a multi-cycle-path protocol:

- the source data register remains unchanged while a toggle crosses the clock
  boundary;
- the destination observes the synchronized toggle only after two destination
  clock edges;
- the acknowledgement prevents the source from overwriting TX data before the
  destination has captured it.

Do not apply a blanket false path to every register in this block. Constrain or
waive only the identified CDC paths according to the target tool's recommended
flow, and run its structural CDC analysis.

The first TX word is intentionally preloaded before `spi_ssel_i` becomes
active because no SPI clock edge exists beforehand on which to synchronize a
request. Board-level and system timing must therefore ensure that the accepted
mailbox word is stable before slave select and the first MISO sampling edge.
Following words use the request/acknowledgement protocol and must be queued at
least two MISO-change edges before their word boundary.

Cell and pin names are synthesis-tool dependent, so this repository does not
ship an SDC/XDC file that could silently match the wrong objects. Add concrete
constraints at the integration level and review all unmatched-constraint and
unconstrained-path reports.
