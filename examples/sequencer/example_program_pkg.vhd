--=============================================================================
-- Module Name : example_program_pkg
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description:
--  Example static configuration and monitoring program for fictional devices.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

package example_program_pkg is
  constant C_CLK_FREQ_HZ : positive := 50_000_000;
  constant C_FRAME_BITS  : positive := 32;
  constant C_DEVICES     : t_spi_device_array(0 to 1) := (
    0 => f_device_config(spi_freq_hz => 5_000_000, cs_setup_ns => 40, cs_hold_ns => 40, cs_inactive_ns => 100),
    1 => f_device_config(spi_freq_hz => 2_000_000, cpol => '1', cpha => '1', msb_first => false,
                         cs_setup_ns => 80, cs_hold_ns => 80, cs_inactive_ns => 200)
  );

  -- Fictional ADC: R/W (read = 1), seven address bits, then 16 write bits
  -- or eight dummy bits followed by 16 read bits.
  -- Fictional PLL: three-bit command 101, three address bits, a dummy bit, then
  -- six status bits. The first status bit is the logical lock bit.
  constant C_EXAMPLE_PROGRAM : t_spi_program := (
    f_instruction(opcode => op_delay, delay_ms => 100),
    f_instruction(opcode => op_write, reg_addr => x"00000005",
                  tx_frame => f_frame(x"051234"), frame_bits => 24),
    f_instruction(opcode => op_verify, reg_addr => x"00000005",
                  tx_frame => f_frame(x"85000000"), frame_bits => 32, rx_offset => 16, rx_bits => 16,
                  value => x"00001234", mask => x"0000FFFF"),
    f_instruction(opcode => op_write, reg_addr => x"00000006",
                  tx_frame => f_frame(x"063456"), frame_bits => 24),
    f_instruction(opcode => op_verify, reg_addr => x"00000006",
                  tx_frame => f_frame(x"86000000"), frame_bits => 32, rx_offset => 16, rx_bits => 16,
                  value => x"00003456", mask => x"0000FFFF"),
    f_instruction(opcode => op_wait_until, device => 1, reg_addr => x"00000003",
                  tx_frame => f_frame("1010110000000"), frame_bits => 13, rx_offset => 7, rx_bits => 6,
                  rx_order => rx_field_lsb_first, value => x"00000001", mask => x"00000001",
                  poll_ms => 10, timeout_ms => 500),
    f_instruction(opcode => op_config_done),
    f_instruction(opcode => op_loop_begin),
    f_instruction(opcode => op_read, reg_addr => x"00000003",
                  tx_frame => f_frame(x"83000000"), frame_bits => 32, rx_offset => 16, rx_bits => 16, result_id => 0),
    f_instruction(opcode => op_read, reg_addr => x"00000004",
                  tx_frame => f_frame(x"84000000"), frame_bits => 32, rx_offset => 16, rx_bits => 16, result_id => 1),
    f_instruction(opcode => op_read, reg_addr => x"00000005",
                  tx_frame => f_frame(x"85000000"), frame_bits => 32, rx_offset => 16, rx_bits => 16, result_id => 2),
    f_instruction(opcode => op_loop_end, loop_ms => 1000)
  );
end package example_program_pkg;
