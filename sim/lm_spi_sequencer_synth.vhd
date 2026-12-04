--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_sequencer_synth
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: VHDL-93 synthesis fixtures for minimum and maximum programs
--   and for maximum frame size with a 32-bit interior RX field.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity lm_spi_sequencer_synth is
  generic (g_case : natural range 0 to 2 := 0);
  port (
    clk_i          : in  std_logic;
    rst_n_i        : in  std_logic;
    cmd_ready_i    : in  std_logic;
    rsp_valid_i    : in  std_logic;
    rsp_data_i     : in  t_spi_frame;
    rsp_error_i    : in  std_logic;
    result_ready_i : in  std_logic;
    cmd_valid_o    : out std_logic;
    cmd_data_o     : out t_spi_frame;
    rsp_ready_o    : out std_logic;
    cfg_done_o     : out std_logic;
    done_o         : out std_logic;
    error_o        : out std_logic;
    result_valid_o : out std_logic;
    result_data_o  : out t_spi_word
  );
end entity lm_spi_sequencer_synth;

architecture a_rtl of lm_spi_sequencer_synth is
  constant C_CFG   : t_spi_instruction := f_instruction(op_config_done);
  constant C_END   : t_spi_instruction := f_instruction(op_end_program);
  constant C_CLOCK : positive := 2_147_483_647;

  function f_program (fixture : natural) return t_spi_program is
  begin
    case fixture is
      when 0 =>
        return (C_CFG, C_END);
      when 1 =>
        return (253 => f_instruction(op_delay, delay_ms => t_spi_ms'high),
                254 => C_CFG, 255 => C_END, 0 to 252 => f_instruction(op_delay));
      when others =>
        return (f_instruction(op_read, tx_frame => f_frame(x"96A6BA9C1718ABCDCAFEABBA98765432"),
                              frame_bits => 128, rx_offset => 79, rx_bits => 32,
                              rx_order => rx_big_endian_bytes_lsb_first),
                C_CFG, C_END);
    end case;
  end function f_program;

  constant C_DEVICES : t_spi_device_array(0 to 0) := (0 => f_device_config(10_000_000, msb_first => false));
begin
  inst_dut : entity work.lm_spi_sequencer
    generic map (g_clk_freq_hz => C_CLOCK, g_max_frame_bits => C_SPI_MAX_FRAME_BITS,
                 g_devices => C_DEVICES, g_program => f_program(g_case))
    port map (
      clk_i => clk_i, rst_n_i => rst_n_i, cmd_valid_o => cmd_valid_o, cmd_ready_i => cmd_ready_i,
      cmd_device_o => open, cmd_nbits_o => open, cmd_data_o => cmd_data_o,
      rsp_valid_i => rsp_valid_i, rsp_ready_o => rsp_ready_o, rsp_data_i => rsp_data_i, rsp_cmd_error_i => rsp_error_i,
      busy_o => open, delay_wait_o => open, cfg_done_o => cfg_done_o, done_o => done_o,
      error_o => error_o, error_code_o => open, error_pc_o => open, error_expected_o => open, error_observed_o => open,
      result_valid_o => result_valid_o, result_ready_i => result_ready_i, result_id_o => open,
      result_dev_o => open, result_reg_o => open, result_data_o => result_data_o
    );
end architecture a_rtl;
