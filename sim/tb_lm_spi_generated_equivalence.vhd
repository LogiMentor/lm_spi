--=============================================================================
-- Module Name : tb_lm_spi_generated_equivalence
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Compare static board constants with the handwritten program.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity tb_lm_spi_generated_equivalence is
end entity tb_lm_spi_generated_equivalence;

architecture a_tb of tb_lm_spi_generated_equivalence is
begin
  proc_test : process
  begin
    assert work.board_config_pkg.C_CLK_FREQ_HZ = work.example_program_pkg.C_CLK_FREQ_HZ and
           work.board_config_pkg.C_FRAME_BITS = work.example_program_pkg.C_FRAME_BITS and
           work.board_config_pkg.C_DEVICES = work.example_program_pkg.C_DEVICES and
           work.board_config_pkg.C_PROGRAM = work.example_program_pkg.C_EXAMPLE_PROGRAM
      report "generated board constants differ from the handwritten example" severity failure;
    report "JSON-generated SPI board equivalence passed";
    wait;
  end process proc_test;
end architecture a_tb;
