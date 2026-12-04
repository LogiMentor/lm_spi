--=============================================================================
-- Module Name : tb_lm_spi_generated
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Generated ADC/PLL program with independent pin-level peripherals.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;
use work.board_config_pkg.all;

entity tb_lm_spi_generated is
  generic (g_case : natural range 0 to 2 := 0);
end entity tb_lm_spi_generated;

architecture a_tb of tb_lm_spi_generated is
  constant C_PERIOD : time := 1 sec / C_CLK_FREQ_HZ;
  signal clk_sys : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal s_stop : boolean := false;
  signal s_sck, s_mosi, s_miso : std_logic;
  signal s_select : std_logic_vector(1 downto 0);
  signal s_pll_select : std_logic;
  signal s_lock, s_corrupt : std_logic := '0';
  signal s_adc_frames, s_pll_frames : natural;
  signal s_busy, s_delay, s_cfg, s_done, s_error, s_result : std_logic;
  signal s_ready : std_logic := '0';
  signal s_code : t_spi_seq_error;
  signal s_pc : t_spi_pc;
  signal s_expected, s_observed, s_reg, s_data : t_spi_word;
  signal s_dev : t_spi_device_index;
  signal s_id : t_spi_result_id;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2 when not s_stop else '0';
  s_pll_select <= not s_select(1); -- Adapt the active-high model port to the board's active-low pin.

  inst_top : entity work.generated_config_top
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      spi_miso_i => s_miso, result_ready_i => s_ready,
      spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_ssel_o => s_select,
      busy_o => s_busy, delay_wait_o => s_delay, cfg_done_o => s_cfg,
      done_o => s_done, error_o => s_error, error_code_o => s_code, error_pc_o => s_pc,
      error_expected_o => s_expected, error_observed_o => s_observed,
      result_valid_o => s_result, result_id_o => s_id, result_dev_o => s_dev,
      result_reg_o => s_reg, result_data_o => s_data
    );

  inst_adc : entity work.spi_seq_register_model
    generic map (g_pll => false)
    port map (
      rst_n_i => rst_n, spi_sck_i => s_sck, spi_ssel_i => s_select(0), spi_mosi_i => s_mosi,
      lock_i => '0', corrupt_i => s_corrupt, spi_miso_o => s_miso, frames_o => s_adc_frames
    );

  inst_pll : entity work.spi_seq_register_model
    generic map (g_pll => true)
    port map (
      rst_n_i => rst_n, spi_sck_i => s_sck, spi_ssel_i => s_pll_select, spi_mosi_i => s_mosi,
      lock_i => s_lock, corrupt_i => '0', spi_miso_o => s_miso, frames_o => s_pll_frames
    );

  proc_test : process
    variable v_startup : time;
    variable v_pass_start : time := 0 ns;

    procedure p_tick is
    begin
      wait until rising_edge(clk_sys);
      wait for C_PERIOD / 10;
      assert s_select /= "00" report "physical selects overlap" severity failure;
      if s_select = "11" then
        assert s_miso = 'Z' report "MISO driven while deselected" severity failure;
      end if;
    end procedure p_tick;

    procedure p_result (id : t_spi_result_id; reg_addr, data : t_spi_word; stall : natural) is
    begin
      while s_result /= '1' loop
        p_tick;
        assert s_error = '0' and s_done = '0' report "terminal during monitoring" severity failure;
      end loop;
      for i in 0 to stall loop
        assert s_result = '1' and s_id = id and s_dev = 0 and s_reg = reg_addr and s_data = data and
               s_cfg = '1' and s_busy = '1' and s_select = "11" and s_miso = 'Z'
          report "wrong or unstable result during backpressure" severity failure;
        p_tick;
      end loop;
      s_ready <= '1';
      p_tick;
      s_ready <= '0';
      assert s_result = '0' report "duplicate result after readiness" severity failure;
    end procedure p_result;

    procedure p_terminal (code : t_spi_seq_error; pc : t_spi_pc; expected, observed : t_spi_word;
                          adc_count, pll_count : natural) is
    begin
      for i in 0 to 3 * C_CLK_FREQ_HZ / 1000 loop
        assert s_error = '1' and s_code = code and s_pc = pc and s_expected = expected and s_observed = observed and
               s_adc_frames = adc_count and s_pll_frames = pll_count and s_cfg = '0' and s_select = "11" and
               s_miso = 'Z' and s_busy = '0' and s_done = '0' and s_result = '0'
          report "wrong terminal SPI state or diagnostics" severity failure;
        p_tick;
      end loop;
    end procedure p_terminal;
  begin
    p_tick;
    p_tick;
    if g_case = 1 then
      s_corrupt <= '1';
    end if;
    rst_n <= '1';
    v_startup := now;
    while s_select = "11" loop
      p_tick;
    end loop;
    assert now - v_startup >= 1 ms and now - v_startup < 1 ms + 6 * C_PERIOD and s_select = "10"
      report "wrong startup delay or first physical device" severity failure;
    assert s_cfg = '0' and s_error = '0' severity failure;

    case g_case is
      when 0 =>
        while s_pll_frames < 1 loop
          p_tick;
          assert s_error = '0' and s_cfg = '0' and s_result = '0'
            report "unexpected state before first PLL response" severity failure;
        end loop;
        s_lock <= '1';
        for pass in 1 to 2 loop
          while s_select /= "10" loop
            p_tick;
            assert s_error = '0' report "configuration failed on SPI bus" severity failure;
          end loop;
          if pass = 1 then
            v_pass_start := now;
          else
            assert now - v_pass_start = 5 ms report "wrong monitoring start-to-start interval" severity failure;
          end if;
          p_result(0, x"00000003", x"0000A135", 15);
          p_result(1, x"00000004", x"00006F82", 4);
          p_result(2, x"00000005", x"00001234", 3);
          assert s_adc_frames = 4 + 3 * pass and s_pll_frames = 2
            report "missing configuration, polling, or monitoring frame" severity failure;
        end loop;
      when 1 =>
        while s_error /= '1' loop
          p_tick;
        end loop;
        p_terminal(err_verify, 2, x"00001234", x"00001235", 2, 0);
      when 2 =>
        while s_error /= '1' loop
          p_tick;
        end loop;
        assert s_pll_frames > 1 report "polling did not retry before timeout" severity failure;
        p_terminal(err_poll_timeout, 5, x"00000001", x"00000028", 4, s_pll_frames);
    end case;
    report "JSON-generated SPI board self-check passed";
    s_stop <= true;
    wait;
  end process proc_test;
end architecture a_tb;
