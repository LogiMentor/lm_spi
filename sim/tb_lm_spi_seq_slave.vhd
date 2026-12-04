--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_seq_slave
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Fixed-width integration with the released slave and mailbox.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use std.env.all;
use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity tb_lm_spi_seq_slave is
end entity tb_lm_spi_seq_slave;

architecture a_tb of tb_lm_spi_seq_slave is
  constant C_CLOCK    : positive := 10_000;
  constant C_CAPACITY : positive := 9;
  constant C_PROFILES : t_spi_device_array(0 to 0) := (0 => f_device_config(500, msb_first => false));
  constant C_PROGRAM  : t_spi_program := (
    f_instruction(op_delay, delay_ms => 1),
    f_instruction(op_read, tx_frame => f_frame("101010110"), frame_bits => 9, rx_bits => 9,
                  reg_addr => x"00000123", result_id => 167),
    f_instruction(op_config_done),
    f_instruction(op_end_program)
  );
  subtype t_bus_word is std_logic_vector(C_CAPACITY - 1 downto 0);

  signal clk_master  : std_logic := '0';
  signal clk_slave   : std_logic := '0';
  signal rst_n_cores : std_logic := '0';
  signal rst_n_slave : std_logic := '1';
  signal s_cmd_valid, s_cmd_ready, s_rsp_valid, s_rsp_ready, s_rsp_error : std_logic;
  signal s_cmd_device : t_spi_device_index;
  signal s_cmd_nbits  : t_spi_frame_length;
  signal s_cmd_data, s_rsp_data : t_bus_word;
  signal s_sck, s_mosi, s_miso : std_logic;
  signal s_select : std_logic_vector(0 downto 0);
  signal s_tx_valid : std_logic := '0';
  signal s_tx_ready, s_rx_valid, s_underflow : std_logic;
  signal s_rx_data : t_bus_word;
  signal s_rx_count : natural := 0;
  signal s_result, s_done, s_error : std_logic;
  signal s_ready : std_logic := '0';
  signal s_result_id : t_spi_result_id;
  signal s_result_dev : t_spi_device_index;
  signal s_result_reg, s_result_data : t_spi_word;
begin
  clk_master <= not clk_master after 5 ns;
  clk_slave  <= not clk_slave after 2 ns;

  inst_sequencer : entity work.lm_spi_sequencer
    generic map (g_clk_freq_hz => C_CLOCK, g_max_frame_bits => C_CAPACITY,
                 g_devices => C_PROFILES, g_program => C_PROGRAM)
    port map (
      clk_i => clk_master, rst_n_i => rst_n_cores, cmd_valid_o => s_cmd_valid, cmd_ready_i => s_cmd_ready,
      cmd_device_o => s_cmd_device, cmd_nbits_o => s_cmd_nbits, cmd_data_o => s_cmd_data,
      rsp_valid_i => s_rsp_valid, rsp_ready_o => s_rsp_ready, rsp_data_i => s_rsp_data, rsp_cmd_error_i => s_rsp_error,
      busy_o => open, delay_wait_o => open, cfg_done_o => open, done_o => s_done,
      error_o => s_error, error_code_o => open, error_pc_o => open, error_expected_o => open, error_observed_o => open,
      result_valid_o => s_result, result_ready_i => s_ready, result_id_o => s_result_id,
      result_dev_o => s_result_dev, result_reg_o => s_result_reg, result_data_o => s_result_data
    );

  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => C_CLOCK, g_max_frame_bits => C_CAPACITY, g_devices => C_PROFILES)
    port map (
      clk_i => clk_master, rst_n_i => rst_n_cores, cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready,
      cmd_device_i => s_cmd_device, cmd_nbits_i => s_cmd_nbits, cmd_data_i => s_cmd_data,
      rsp_valid_o => s_rsp_valid, rsp_ready_i => s_rsp_ready, rsp_data_o => s_rsp_data, rsp_cmd_error_o => s_rsp_error,
      busy_o => open, spi_miso_i => s_miso, spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_ssel_o => s_select
    );

  inst_slave : entity work.lm_spi_slave
    generic map (g_data_width => C_CAPACITY, g_msb_first => false)
    port map (
      clk_i => clk_slave, rst_n_i => rst_n_slave, spi_sck_i => s_sck, spi_ssel_i => s_select(0),
      spi_mosi_i => s_mosi, spi_miso_o => s_miso, tx_valid_i => s_tx_valid, tx_ready_o => s_tx_ready,
      tx_data_i => "110110110", tx_underflow_o => s_underflow, rx_valid_o => s_rx_valid, rx_data_o => s_rx_data
    );

  proc_slave_scoreboard : process (clk_slave)
  begin
    if rising_edge(clk_slave) then
      if rst_n_slave = '0' then
        s_rx_count <= 0;
      elsif rst_n_cores = '1' then
        assert s_underflow = '0' report "released slave mailbox underflow" severity failure;
        if s_rx_valid = '1' then
          assert s_rx_count = 0 and s_rx_data = "011010101"
            report "released slave received wrong or duplicate word" severity failure;
          s_rx_count <= s_rx_count + 1;
        end if;
      end if;
    end if;
  end process proc_slave_scoreboard;

  proc_test : process
  begin
    -- Establish physical mode-0 idle using the master's actual reset outputs.
    wait until falling_edge(clk_master);
    assert s_sck = '0' and s_select = "1" severity failure;
    rst_n_slave <= '0';
    wait for 40 ns;
    assert s_miso = 'Z' severity failure;
    rst_n_slave <= '1';

    -- Preload the slave mailbox in its own system-clock domain.
    wait until falling_edge(clk_slave);
    s_tx_valid <= '1';
    wait until rising_edge(clk_slave);
    assert s_tx_ready = '1' report "released slave mailbox did not accept preload" severity failure;
    wait until falling_edge(clk_slave);
    s_tx_valid <= '0';
    rst_n_cores <= '1';

    wait until s_result = '1';
    for i in 1 to 5 loop
      wait until falling_edge(clk_master);
      assert s_result = '1' and s_result_id = 167 and s_result_dev = 0 and s_result_reg = x"00000123" and
             s_result_data = x"000000DB" and s_select = "1" and s_miso = 'Z' and s_rx_count = 1
        report "wrong or unstable result from released slave" severity failure;
    end loop;
    s_ready <= '1';
    wait until s_done = '1';
    assert s_result = '0' and s_error = '0' and s_rx_count = 1
      report "released slave integration did not finish cleanly" severity failure;
    report "PASS: SPI sequencer with released slave";
    stop;
    wait;
  end process proc_test;
end architecture a_tb;
