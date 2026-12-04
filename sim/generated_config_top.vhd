--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : generated_config_top
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Autonomous SPI configuration and monitoring using generated constants.
--   Both cores share the application clock and synchronous reset.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;
use work.board_config_pkg.all;

entity generated_config_top is
  port (
    clk_i            : in  std_logic;
    rst_n_i          : in  std_logic;
    spi_miso_i       : in  std_logic;
    result_ready_i   : in  std_logic;

    spi_sck_o        : out std_logic;
    spi_mosi_o       : out std_logic;
    spi_ssel_o       : out std_logic_vector(C_DEVICES'length - 1 downto 0);
    busy_o           : out std_logic;
    delay_wait_o     : out std_logic;
    cfg_done_o       : out std_logic;
    done_o           : out std_logic;
    error_o          : out std_logic;
    error_code_o     : out t_spi_seq_error;
    error_pc_o       : out t_spi_pc;
    error_expected_o : out t_spi_word;
    error_observed_o : out t_spi_word;
    result_valid_o   : out std_logic;
    result_id_o      : out t_spi_result_id;
    result_dev_o     : out t_spi_device_index;
    result_reg_o     : out t_spi_word;
    result_data_o    : out t_spi_word
  );
end entity generated_config_top;

architecture a_rtl of generated_config_top is
  signal s_cmd_valid  : std_logic;
  signal s_cmd_ready  : std_logic;
  signal s_cmd_device : t_spi_device_index;
  signal s_cmd_nbits  : t_spi_frame_length;
  signal s_cmd_data   : std_logic_vector(C_FRAME_BITS - 1 downto 0);
  signal s_rsp_valid  : std_logic;
  signal s_rsp_ready  : std_logic;
  signal s_rsp_data   : std_logic_vector(C_FRAME_BITS - 1 downto 0);
  signal s_rsp_error  : std_logic;
begin
  inst_sequencer : entity work.lm_spi_sequencer
    generic map (
      g_clk_freq_hz => C_CLK_FREQ_HZ, g_max_frame_bits => C_FRAME_BITS,
      g_devices => C_DEVICES, g_program => C_PROGRAM
    )
    port map (
      clk_i => clk_i, rst_n_i => rst_n_i,
      cmd_valid_o => s_cmd_valid, cmd_ready_i => s_cmd_ready, cmd_device_o => s_cmd_device,
      cmd_nbits_o => s_cmd_nbits, cmd_data_o => s_cmd_data, rsp_valid_i => s_rsp_valid,
      rsp_ready_o => s_rsp_ready, rsp_data_i => s_rsp_data, rsp_cmd_error_i => s_rsp_error,
      busy_o => busy_o, delay_wait_o => delay_wait_o, cfg_done_o => cfg_done_o,
      done_o => done_o, error_o => error_o, error_code_o => error_code_o,
      error_pc_o => error_pc_o, error_expected_o => error_expected_o, error_observed_o => error_observed_o,
      result_valid_o => result_valid_o, result_ready_i => result_ready_i, result_id_o => result_id_o,
      result_dev_o => result_dev_o, result_reg_o => result_reg_o, result_data_o => result_data_o
    );

  inst_master : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => C_CLK_FREQ_HZ, g_max_frame_bits => C_FRAME_BITS, g_devices => C_DEVICES
    )
    port map (
      clk_i => clk_i, rst_n_i => rst_n_i,
      cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => s_cmd_device,
      cmd_nbits_i => s_cmd_nbits, cmd_data_i => s_cmd_data, rsp_valid_o => s_rsp_valid,
      rsp_ready_i => s_rsp_ready, rsp_data_o => s_rsp_data, rsp_cmd_error_o => s_rsp_error,
      busy_o => open, spi_miso_i => spi_miso_i, spi_sck_o => spi_sck_o,
      spi_mosi_o => spi_mosi_o, spi_ssel_o => spi_ssel_o
    );
end architecture a_rtl;
