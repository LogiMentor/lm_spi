--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master_frequency
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Integer frequency boundaries and extreme static configurations.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master_frequency is
end entity tb_lm_spi_master_frequency;

architecture a_tb of tb_lm_spi_master_frequency is
  type t_cases is array (0 to 1) of positive;
  constant C_CLOCK_HZ : t_cases := (33_333_333, 100_000_000);
  constant C_REQUEST  : t_cases := (16_666_666, 50_000_000);
  constant C_HALF     : t_cases := (2, 1);
  constant C_SETUP_NS : t_cases := (300_001, 10);
  -- At 33,333,333 Hz, rounding 300,001 ns requires 10,001 cycles.
  -- Truncating the clock to 33,333 kHz would incorrectly give 10,000.
  constant C_SETUP    : t_cases := (10_001, 1);
  signal s_done       : std_logic_vector(1 downto 0) := "00";
begin
  gen_frequency : for i in C_CLOCK_HZ'range generate
    constant C_HALF_CLK : time := 500 ms / C_CLOCK_HZ(i);
    constant C_PERIOD   : time := 2 * C_HALF_CLK;
    constant C_DEVICES  : t_spi_device_array(0 to 0) := (
      0 => f_device_config(spi_freq_hz => C_REQUEST(i), cs_setup_ns => C_SETUP_NS(i))
    );
    signal clk_main    : std_logic := '0';
    signal rst_n_main  : std_logic := '0';
    signal s_cmd_valid : std_logic := '0';
    signal s_cmd_ready : std_logic;
    signal s_rsp_valid : std_logic;
    signal s_rx        : std_logic_vector(0 downto 0);
    signal s_error     : std_logic;
    signal s_sck       : std_logic;
    signal s_ssel      : std_logic_vector(0 downto 0);
  begin
    clk_main <= not clk_main after C_HALF_CLK;

    inst_master : entity work.lm_spi_master
      generic map (g_clk_freq_hz => C_CLOCK_HZ(i), g_max_frame_bits => 1, g_devices => C_DEVICES)
      port map (
        clk_i => clk_main, rst_n_i => rst_n_main,
        cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => 0,
        cmd_nbits_i => 1, cmd_data_i => "1",
        rsp_valid_o => s_rsp_valid, rsp_ready_i => '1', rsp_data_o => s_rx, rsp_cmd_error_o => s_error,
        busy_o => open, spi_sck_o => s_sck, spi_mosi_o => open, spi_miso_i => '1', spi_ssel_o => s_ssel
      );

    proc_measure : process
      variable v_select_at : time;
      variable v_first_at  : time;
    begin
      wait until falling_edge(clk_main);
      rst_n_main <= '1';
      s_cmd_valid <= '1';
      wait until rising_edge(clk_main);
      assert s_cmd_ready = '1' report "MASTER_FREQ_COMMAND_NOT_READY" severity failure;
      s_cmd_valid <= '0';
      wait until s_ssel = "0";
      v_select_at := now;
      wait until s_sck = '1';
      v_first_at := now;
      assert now - v_select_at = C_SETUP(i) * C_PERIOD and s_ssel = "0"
        report "MASTER_FREQ_SETUP_ROUNDING" severity failure;
      wait until s_sck = '0';
      assert now - v_first_at = C_HALF(i) * C_PERIOD and s_ssel = "0"
        report "MASTER_FREQ_HALF_PERIOD" severity failure;
      report "MASTER_FREQUENCY clk_hz=" & integer'image(C_CLOCK_HZ(i)) &
        " requested_hz=" & integer'image(C_REQUEST(i)) &
        " half_cycles=" & integer'image((now - v_first_at) / C_PERIOD) &
        " setup_cycles=" & integer'image((v_first_at - v_select_at) / C_PERIOD);
      wait until s_rsp_valid = '1';
      assert s_rx = "1" and s_error = '0' and s_ssel = "1"
        report "MASTER_FREQ_RESPONSE" severity failure;
      s_done(i) <= '1';
      wait;
    end process proc_measure;
  end generate gen_frequency;

  -- Constant-only fixtures check accepted endpoint values at elaboration.
  inst_max_timing : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => 1_000_000_000,
      g_devices => (0 => f_device_config(spi_freq_hz => 1, cs_setup_ns => 2_147_483_647,
                                        cs_hold_ns => 2_147_483_647, cs_inactive_ns => 2_147_483_647))
    )
    port map (
      clk_i => '0', rst_n_i => '0', cmd_valid_i => '0', cmd_ready_o => open, cmd_device_i => 0,
      cmd_nbits_i => 0, cmd_data_i => (others => '0'),
      rsp_valid_o => open, rsp_ready_i => '0', rsp_data_o => open, rsp_cmd_error_o => open,
      busy_o => open, spi_sck_o => open, spi_mosi_o => open, spi_miso_i => '0', spi_ssel_o => open
    );

  inst_max_clk : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => 2_147_483_647,
      g_devices => (f_device_config(spi_freq_hz => 1), f_device_config(spi_freq_hz => 1_073_741_823))
    )
    port map (
      clk_i => '0', rst_n_i => '0', cmd_valid_i => '0', cmd_ready_o => open, cmd_device_i => 0,
      cmd_nbits_i => 0, cmd_data_i => (others => '0'),
      rsp_valid_o => open, rsp_ready_i => '0', rsp_data_o => open, rsp_cmd_error_o => open,
      busy_o => open, spi_sck_o => open, spi_mosi_o => open, spi_miso_i => '0', spi_ssel_o => open
    );

  proc_finish : process
  begin
    wait until s_done = "11" for 900 us;
    assert s_done = "11" report "MASTER_FREQUENCY_WATCHDOG" severity failure;
    report "PASS: SPI master frequency and timing boundaries";
    std.env.finish;
  end process proc_finish;
end architecture a_tb;
