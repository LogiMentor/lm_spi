--=============================================================================
-- Module Name : tb_lm_spi_generated_timeout
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Check the shortest WAIT_UNTIL timeout that one attempt can meet.
--  MISO always returns the expected value, so only the deadline decides.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_seq_pkg.all;
use work.board_config_pkg.all;

entity tb_lm_spi_generated_timeout is
  generic (
    g_expect_timeout : boolean := false
  );
end entity tb_lm_spi_generated_timeout;

architecture a_tb of tb_lm_spi_generated_timeout is
  constant C_PERIOD : time := 1 sec / C_CLK_FREQ_HZ;
  signal clk_sys : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal s_stop : boolean := false;
  signal s_select : std_logic_vector(C_DEVICES'length - 1 downto 0);
  signal s_done, s_error : std_logic;
  signal s_code : t_spi_seq_error;
  signal s_pc : t_spi_pc;
  signal s_observed : t_spi_word;
  signal s_frames : natural := 0;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2 when not s_stop else '0';

  inst_top : entity work.generated_config_top
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      spi_miso_i => '1', result_ready_i => '0',
      spi_sck_o => open, spi_mosi_o => open, spi_ssel_o => s_select,
      busy_o => open, delay_wait_o => open, cfg_done_o => open,
      done_o => s_done, error_o => s_error, error_code_o => s_code, error_pc_o => s_pc,
      error_expected_o => open, error_observed_o => s_observed,
      result_valid_o => open, result_id_o => open, result_dev_o => open,
      result_reg_o => open, result_data_o => open
    );

  proc_frames : process (s_select)
  begin
    if falling_edge(s_select(0)) then
      s_frames <= s_frames + 1;
    end if;
  end process proc_frames;

  proc_test : process
  begin
    assert C_PROGRAM(0).opcode = op_wait_until and C_PROGRAM(0).timeout_ms = 1
      report "unexpected timeout fixture" severity failure;
    wait until rising_edge(clk_sys);
    wait until rising_edge(clk_sys);
    wait for C_PERIOD / 10;
    rst_n <= '1';
    wait until s_done = '1' or s_error = '1' for 200 * C_PERIOD;
    if g_expect_timeout then
      assert s_error = '1' and s_done = '0' and s_code = err_poll_timeout and s_pc = 0
        report "timeout one cycle below the minimum was met" severity failure;
      assert s_observed = x"000000FF"
        report "late attempt did not complete with matching data" severity failure;
    else
      assert s_done = '1' and s_error = '0'
        report "minimum timeout did not allow one attempt" severity failure;
    end if;
    assert s_frames = 1 report "expected exactly one attempt" severity failure;
    report "JSON-generated SPI timeout boundary self-check passed";
    s_stop <= true;
    wait;
  end process proc_test;
end architecture a_tb;
