--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master_slave_late
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: lm_spi_master profile that lets the slave accept a word at any time.
--
-- cs_setup_ns and cs_inactive_ns follow the README rule for a 40 MHz slave
-- clock. MISO is slow, so the CPHA 0 condition is the stricter one. The load
-- time of one word moves across selection. The word must arrive whole in the
-- first frame, or in the second frame after one all-zero underflow frame.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master_slave_late is
  generic (g_mode : natural range 0 to 3 := 0);
end entity tb_lm_spi_master_slave_late;

architecture a_tb of tb_lm_spi_master_slave_late is

  function f_level(condition : boolean) return std_logic is
  begin
    if condition then
      return '1';
    end if;
    return '0';
  end function;

  constant C_CPOL : std_logic := f_level(g_mode >= 2);
  constant C_CPHA : std_logic := f_level(g_mode mod 2 = 1);

  -- Worked example of the README: 25 ns slave clock, 4 ns from the master
  -- select register to the slave pin, 30 ns from the slave request and data
  -- registers to the master input register, including its setup.
  constant C_SLAVE_CLK_NS : positive := 25;
  constant C_SSEL_NS      : positive := 4;
  constant C_MISO_NS      : positive := 30;
  constant C_SETUP_NS     : positive := C_SSEL_NS + maximum(4 * C_SLAVE_CLK_NS, 3 * C_SLAVE_CLK_NS + C_MISO_NS);
  constant C_INACTIVE_NS  : positive := 2 * C_SLAVE_CLK_NS;
  constant C_WORD         : std_logic_vector(7 downto 0) := x"D2";

  constant C_DEVICES : t_spi_device_array(0 to 0) := (
    0 => f_device_config(
      spi_freq_hz => 2_000_000, cpol => C_CPOL, cpha => C_CPHA,
      cs_setup_ns => C_SETUP_NS, cs_inactive_ns => C_INACTIVE_NS
    )
  );

  signal clk_master   : std_logic := '0';
  signal clk_slave    : std_logic := '0';
  signal rst_n_master : std_logic := '0';
  signal rst_n_slave  : std_logic := '1';
  signal s_cmd_valid  : std_logic := '0';
  signal s_cmd_ready  : std_logic;
  signal s_rsp_valid  : std_logic;
  signal s_rsp_data   : std_logic_vector(7 downto 0);
  signal s_sck        : std_logic;
  signal s_ssel       : std_logic_vector(0 downto 0);
  signal s_slave_sck  : std_logic;
  signal s_slave_ssel : std_logic;
  signal s_slave_miso : std_logic;
  signal s_miso       : std_logic;
  signal s_tx_valid   : std_logic := '0';
  signal s_tx_ready   : std_logic;
  signal s_underflow  : std_logic;
  signal s_underflow_count : natural := 0;
  signal s_load       : boolean := false;
  signal s_load_delay : time    := 0 ns;

begin

  clk_master <= not clk_master after 5 ns;
  clk_slave  <= not clk_slave after C_SLAVE_CLK_NS * 500 ps;

  s_slave_ssel <= transport s_ssel(0) after C_SSEL_NS * 1 ns;
  s_slave_sck  <= transport s_sck after C_SSEL_NS * 1 ns;
  s_miso       <= transport s_slave_miso after (C_MISO_NS - 1) * 1 ns;

  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => 100_000_000, g_max_frame_bits => 8, g_devices => C_DEVICES)
    port map (
      clk_i => clk_master, rst_n_i => rst_n_master,
      cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => 0,
      cmd_nbits_i => 8, cmd_data_i => x"00",
      rsp_valid_o => s_rsp_valid, rsp_ready_i => '1', rsp_data_o => s_rsp_data,
      rsp_cmd_error_o => open, busy_o => open,
      spi_sck_o => s_sck, spi_mosi_o => open, spi_miso_i => s_miso, spi_ssel_o => s_ssel
    );

  inst_slave : entity work.lm_spi_slave
    generic map (g_data_width => 8, g_cpol => C_CPOL, g_cpha => C_CPHA)
    port map (
      clk_i => clk_slave, rst_n_i => rst_n_slave,
      spi_ssel_i => s_slave_ssel, spi_sck_i => s_slave_sck, spi_mosi_i => '0', spi_miso_o => s_slave_miso,
      tx_data_i => C_WORD, tx_valid_i => s_tx_valid, tx_ready_o => s_tx_ready,
      tx_underflow_o => s_underflow, rx_data_o => open, rx_valid_o => open
    );

  proc_count_underflow : process(clk_slave)
  begin
    if rising_edge(clk_slave) and rst_n_slave = '1' and s_underflow = '1' then
      s_underflow_count <= s_underflow_count + 1;
    end if;
  end process proc_count_underflow;

  proc_load : process
  begin
    wait until s_load;
    wait for s_load_delay;
    wait until falling_edge(clk_slave);
    s_tx_valid <= '1';
    wait until rising_edge(clk_slave);
    assert s_tx_ready = '1' report "MASTER_SLAVE_LATE_NOT_READY" severity failure;
    wait until falling_edge(clk_slave);
    s_tx_valid <= '0';
  end process proc_load;

  proc_stimulus : process
    variable v_first        : std_logic_vector(7 downto 0);
    variable v_second       : std_logic_vector(7 downto 0);
    variable v_underflows   : natural;
    variable v_first_cases  : natural := 0;
    variable v_second_cases : natural := 0;
  begin
    wait until falling_edge(clk_master);
    wait for 50 ns;
    rst_n_slave <= '0';
    wait for 200 ns;
    rst_n_slave <= '1';
    wait for 100 ns;
    wait until falling_edge(clk_master);
    rst_n_master <= '1';

    -- 7 ns steps also move the slave clock phase against selection.
    for step in 0 to 60 loop
      wait for 300 ns + step * 1 ns;
      v_underflows := s_underflow_count;
      s_load_delay <= step * 7 ns;
      s_load       <= true;
      wait for 200 ns;
      wait until falling_edge(clk_master);
      s_cmd_valid <= '1';
      wait until rising_edge(clk_master) and s_rsp_valid = '1';
      v_first := s_rsp_data;
      wait until rising_edge(clk_master) and s_cmd_ready = '1';
      wait until falling_edge(clk_master);
      s_cmd_valid <= '0';
      wait until rising_edge(clk_master) and s_rsp_valid = '1';
      v_second := s_rsp_data;
      s_load <= false;
      wait for 200 ns;
      assert s_underflow_count = v_underflows + 1
        report "MASTER_SLAVE_LATE_UNDERFLOW_COUNT step" & integer'image(step) severity failure;
      if v_first = C_WORD and v_second = x"00" then
        v_first_cases := v_first_cases + 1;
      elsif v_first = x"00" and v_second = C_WORD then
        v_second_cases := v_second_cases + 1;
      else
        report "MASTER_SLAVE_LATE_WORD step" & integer'image(step) severity failure;
      end if;
    end loop;
    assert v_first_cases > 10 and v_second_cases > 10
      report "MASTER_SLAVE_LATE_COVERAGE" severity failure;

    report "PASS: SPI master and late slave word, mode=" & integer'image(g_mode);
    std.env.finish;
  end process proc_stimulus;

end architecture a_tb;
