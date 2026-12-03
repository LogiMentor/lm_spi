--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_seq_timer
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Edge counting for zero, rounded, exact, and maximum delays.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use std.env.all;
use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity tb_lm_spi_seq_timer is
  generic (
    g_clock_hz : positive := 1501;
    g_delay_ms : t_spi_ms := 3
  );
end entity tb_lm_spi_seq_timer;

architecture a_tb of tb_lm_spi_seq_timer is
  -- Accelerated physical clock. The configured frequency is the timing input.
  constant C_PERIOD : time := 10 ns;
  constant C_DEVICES : t_spi_device_array(0 to 0) := (0 => f_device_config(1));
  constant C_PROGRAM : t_spi_program := (
    f_instruction(opcode => op_delay, delay_ms => g_delay_ms),
    f_instruction(opcode => op_config_done),
    f_instruction(opcode => op_end_program)
  );

  -- Independent integer calculation, factored to keep fixture products small.
  constant C_FLOOR_CYCLES : natural :=
    (g_clock_hz / 1000) * g_delay_ms + ((g_clock_hz mod 1000) * g_delay_ms) / 1000;
  constant C_REMAINDER : natural := ((g_clock_hz mod 1000) * g_delay_ms) mod 1000;
  constant C_EXPECTED : natural := C_FLOOR_CYCLES + boolean'pos(C_REMAINDER /= 0);
  constant C_ASCENDING : std_logic_vector(5 to 9) := "00101";
  constant C_FRAME : t_spi_frame := f_frame(C_ASCENDING);

  signal clk_sys  : std_logic := '0';
  signal rst_n    : std_logic := '0';
  signal s_cfg    : std_logic;
  signal s_done   : std_logic;
  signal s_busy   : std_logic;
  signal s_delay  : std_logic;
  signal s_error  : std_logic;
  signal s_cmd    : std_logic;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2;

  inst_dut : entity work.lm_spi_sequencer
    generic map (
      g_clk_freq_hz => g_clock_hz, g_max_frame_bits => 1,
      g_devices => C_DEVICES, g_program => C_PROGRAM
    )
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      cmd_valid_o => s_cmd, cmd_ready_i => '0', cmd_device_o => open,
      cmd_nbits_o => open, cmd_data_o => open,
      rsp_valid_i => '0', rsp_ready_o => open, rsp_data_i => "0", rsp_cmd_error_i => '0',
      busy_o => s_busy, delay_wait_o => s_delay, cfg_done_o => s_cfg, done_o => s_done,
      error_o => s_error, error_code_o => open, error_pc_o => open, error_expected_o => open, error_observed_o => open,
      result_valid_o => open, result_ready_i => '0', result_id_o => open,
      result_dev_o => open, result_reg_o => open, result_data_o => open
    );

  proc_test : process
    variable v_cycles : natural := 0;

    procedure p_tick is
    begin
      wait until rising_edge(clk_sys);
      wait for 1 ns;
      assert s_cmd = '0' and s_error = '0' report "timer fixture issued a command or error" severity failure;
    end procedure p_tick;

  begin
    assert C_FRAME = 128x"5" report "f_frame changed ascending literal order or padding" severity failure;
    p_tick;
    rst_n <= '1';
    p_tick;
    p_tick;
    while s_delay = '1' loop
      v_cycles := v_cycles + 1;
      assert s_cfg = '0' and s_busy = '1' report "advanced during DELAY" severity failure;
      p_tick;
    end loop;
    assert v_cycles = C_EXPECTED report "DELAY has wrong clock-cycle count" severity failure;
    assert s_cfg = '0' and s_done = '0' and s_busy = '1' report "wrong status on last delay edge" severity failure;
    p_tick;
    assert s_cfg = '1' and s_done = '0' report "wrong CONFIG_DONE dispatch after DELAY" severity failure;
    p_tick;
    assert s_cfg = '1' and s_done = '1' and s_busy = '0' and s_delay = '0'
      report "wrong finite completion after DELAY" severity failure;
    report "MEASURE DELAY clock_hz=" & natural'image(g_clock_hz) & " delay_ms=" & natural'image(g_delay_ms) &
           " cycles=" & natural'image(v_cycles);
    report "PASS: SPI sequencer timer contract";
    stop;
    wait;
  end process proc_test;
end architecture a_tb;
