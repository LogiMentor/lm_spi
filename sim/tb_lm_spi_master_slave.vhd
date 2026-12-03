--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master_slave
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Full-duplex fixed-width transfers to released SPI slaves.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master_slave is
  generic (g_cpol : natural range 0 to 1 := 0);
end entity tb_lm_spi_master_slave;

architecture a_tb of tb_lm_spi_master_slave is
  constant C_PROFILES : t_spi_device_array(0 to 7) := (
    f_device_config(spi_freq_hz => 10_000_000),
    f_device_config(spi_freq_hz => 10_000_000, cpha => '1', ssel_active_level => '1'),
    f_device_config(spi_freq_hz => 10_000_000, msb_first => false, ssel_active_level => '1'),
    f_device_config(spi_freq_hz => 10_000_000, cpha => '1', msb_first => false),
    f_device_config(spi_freq_hz => 8_000_000, cpol => '1', cpha => '1', msb_first => false),
    f_device_config(spi_freq_hz => 8_000_000, cpol => '1', msb_first => false, ssel_active_level => '1'),
    f_device_config(spi_freq_hz => 8_000_000, cpol => '1', cpha => '1', ssel_active_level => '1'),
    f_device_config(spi_freq_hz => 8_000_000, cpol => '1')
  );
  type t_widths is array (natural range <>) of positive;
  constant C_PROFILE_WIDTHS : t_widths(0 to 7) := (8, 16, 32, 16, 9, 24, 12, 8);
  constant C_FIRST : natural := 4 * g_cpol;
  constant C_DEVICES : t_spi_device_array(0 to 3) := C_PROFILES(C_FIRST to C_FIRST + 3);
  constant C_WIDTHS : t_widths(C_DEVICES'range) := C_PROFILE_WIDTHS(C_FIRST to C_FIRST + 3);
  constant C_MASTER_TX : std_logic_vector(31 downto 0) := x"DA413B96";
  constant C_SLAVE_TX  : std_logic_vector(31 downto 0) := x"8F5276E9";

  subtype t_word is std_logic_vector(31 downto 0);
  type t_words is array (C_DEVICES'range) of t_word;
  type t_counts is array (C_DEVICES'range) of natural range 0 to 2;

  signal clk_master   : std_logic := '0';
  signal clk_slave    : std_logic := '0';
  signal rst_n_master : std_logic := '0';
  signal rst_n_slave  : std_logic := '1';
  signal s_bus_started : boolean := false;
  signal s_cmd_valid  : std_logic := '0';
  signal s_cmd_ready  : std_logic;
  signal s_cmd_device : t_spi_device_index := 0;
  signal s_cmd_nbits  : t_spi_frame_length := 0;
  signal s_cmd_data   : t_word := (others => '0');
  signal s_rsp_valid  : std_logic;
  signal s_rsp_ready  : std_logic := '0';
  signal s_rsp_data   : t_word;
  signal s_rsp_error  : std_logic;
  signal s_sck        : std_logic;
  signal s_mosi       : std_logic;
  signal s_miso       : std_logic;
  signal s_ssel       : std_logic_vector(C_DEVICES'high downto 0);
  signal s_slave_tx_valid : std_logic_vector(C_DEVICES'high downto 0) := (others => '0');
  signal s_slave_tx_ready : std_logic_vector(C_DEVICES'high downto 0);
  signal s_slave_tx_data  : t_word := (others => '0');
  signal s_slave_rx_data  : t_words;
  signal s_rx_counts      : t_counts;

begin
  clk_master <= not clk_master after 5 ns;
  clk_slave <= not clk_slave after 2 ns;

  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => 100_000_000, g_max_frame_bits => 32, g_devices => C_DEVICES)
    port map (
      clk_i => clk_master, rst_n_i => rst_n_master,
      cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => s_cmd_device,
      cmd_nbits_i => s_cmd_nbits, cmd_data_i => s_cmd_data,
      rsp_valid_o => s_rsp_valid, rsp_ready_i => s_rsp_ready, rsp_data_o => s_rsp_data,
      rsp_cmd_error_o => s_rsp_error, busy_o => open,
      spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_miso_i => s_miso, spi_ssel_o => s_ssel
    );

  gen_slaves : for i in C_DEVICES'range generate
    constant C_WIDTH : positive := C_WIDTHS(i);
    signal s_slave_miso : std_logic;
    signal s_rx_valid   : std_logic;
    signal s_underflow  : std_logic;
    signal s_rx_word    : std_logic_vector(C_WIDTH - 1 downto 0);
  begin
    s_miso <= s_slave_miso;

    proc_reset_pins : process (rst_n_slave, s_sck, s_ssel)
    begin
      if rst_n_slave = '0' or rst_n_slave'event then
        assert s_sck = C_DEVICES(i).cpol and s_ssel(i) = not C_DEVICES(i).ssel_active_level
          report "MASTER_SLAVE_RESET_BUS_LEVELS device" & integer'image(i) severity failure;
      end if;
    end process proc_reset_pins;

    inst_slave : entity work.lm_spi_slave
      generic map (
        g_data_width => C_WIDTH, g_msb_first => C_DEVICES(i).msb_first,
        g_cpol => C_DEVICES(i).cpol, g_cpha => C_DEVICES(i).cpha,
        g_ssel_active_level => C_DEVICES(i).ssel_active_level
      )
      port map (
        clk_i => clk_slave, rst_n_i => rst_n_slave,
        spi_ssel_i => s_ssel(i), spi_sck_i => s_sck, spi_mosi_i => s_mosi, spi_miso_o => s_slave_miso,
        tx_data_i => s_slave_tx_data(C_WIDTH - 1 downto 0), tx_valid_i => s_slave_tx_valid(i),
        tx_ready_o => s_slave_tx_ready(i), tx_underflow_o => s_underflow,
        rx_data_o => s_rx_word, rx_valid_o => s_rx_valid
      );

    proc_rx_scoreboard : process (clk_slave)
    begin
      if rising_edge(clk_slave) then
        if rst_n_slave = '0' then
          s_rx_counts(i) <= 0;
          s_slave_rx_data(i) <= (others => '0');
        elsif s_bus_started then
          assert s_underflow = '0' report "MASTER_SLAVE_UNDERFLOW" severity failure;
          if s_ssel(i) /= C_DEVICES(i).ssel_active_level then
            assert s_slave_miso = 'Z' report "MASTER_SLAVE_MISO_NOT_RELEASED" severity failure;
          end if;
          if s_rx_valid = '1' then
            assert s_rx_counts(i) < 2 report "MASTER_SLAVE_DUPLICATE_RX" severity failure;
            s_rx_counts(i) <= s_rx_counts(i) + 1;
            s_slave_rx_data(i)(C_WIDTH - 1 downto 0) <= s_rx_word;
          end if;
        end if;
      end if;
    end process proc_rx_scoreboard;
  end generate gen_slaves;

  proc_watchdog : process
  begin
    wait for 900 us;
    assert false report "MASTER_SLAVE_WATCHDOG" severity failure;
  end process proc_watchdog;

  proc_stimulus : process
    variable v_counts : t_counts := (others => 0);
    variable v_device : t_spi_device_index;
    variable v_width  : positive;
    variable v_master_tx : t_word;
    variable v_slave_tx  : t_word;
    variable v_master_rx : t_word;
    variable v_slave_rx  : t_word;
  begin
    -- Let the master drive the actual shared bus idle before asserting slave reset.
    wait until falling_edge(clk_master);
    rst_n_slave <= '0';
    wait for 100 ns;
    assert s_miso = 'Z' report "MASTER_SLAVE_SHARED_MISO_DURING_RESET" severity failure;
    rst_n_slave <= '1';
    rst_n_master <= '1';
    s_bus_started <= true;
    wait for 100 ns;

    for pass in 0 to 1 loop
      v_master_tx := C_MASTER_TX;
      v_slave_tx := C_SLAVE_TX;
      if pass = 1 then
        v_master_tx := not C_MASTER_TX;
        v_slave_tx := not C_SLAVE_TX;
      end if;
      for i in C_DEVICES'range loop
        v_device := i;
        if pass = 1 then
          v_device := C_DEVICES'high - i;
        end if;
        v_width := C_WIDTHS(v_device);
        v_master_rx := (others => '0');
        v_slave_rx := (others => '0');
        v_master_rx(v_width - 1 downto 0) := v_slave_tx(v_width - 1 downto 0);
        v_slave_rx(v_width - 1 downto 0) := v_master_tx(v_width - 1 downto 0);

        wait until falling_edge(clk_slave);
        s_slave_tx_data <= v_slave_tx;
        s_slave_tx_valid(v_device) <= '1';
        wait until rising_edge(clk_slave);
        assert s_slave_tx_ready(v_device) = '1' report "MASTER_SLAVE_TX_NOT_READY" severity failure;
        wait until falling_edge(clk_slave);
        s_slave_tx_valid(v_device) <= '0';
        s_slave_tx_data <= (others => '0');
        wait for 40 ns;

        wait until falling_edge(clk_master);
        s_cmd_data <= v_master_tx;
        s_cmd_device <= v_device;
        s_cmd_nbits <= v_width;
        s_cmd_valid <= '1';
        wait until rising_edge(clk_master);
        assert s_cmd_ready = '1' report "MASTER_SLAVE_COMMAND_NOT_READY" severity failure;
        wait until falling_edge(clk_master);
        s_cmd_valid <= '0';

        wait until s_rsp_valid = '1' for 20 us;
        assert s_rsp_valid = '1' report "MASTER_SLAVE_RESPONSE_MISSING" severity failure;
        assert s_rsp_error = '0' and s_rsp_data = v_master_rx
          report "MASTER_SLAVE_MASTER_RX device" & integer'image(v_device) severity failure;
        wait for 40 ns;
        assert s_miso = 'Z' report "MASTER_SLAVE_SHARED_MISO_NOT_RELEASED" severity failure;
        v_counts(v_device) := v_counts(v_device) + 1;
        assert s_rx_counts = v_counts report "MASTER_SLAVE_RX_ROUTE_OR_COUNT" severity failure;
        assert s_slave_rx_data(v_device) = v_slave_rx
          report "MASTER_SLAVE_SLAVE_RX device" & integer'image(v_device) severity failure;

        wait until falling_edge(clk_master);
        s_rsp_ready <= '1';
        wait until falling_edge(clk_master);
        s_rsp_ready <= '0';
        assert s_rsp_valid = '0' report "MASTER_SLAVE_RESPONSE_NOT_CONSUMED" severity failure;
      end loop;
    end loop;

    report "PASS: SPI master and released slaves CPOL=" & integer'image(g_cpol);
    std.env.finish;
  end process proc_stimulus;
end architecture a_tb;
