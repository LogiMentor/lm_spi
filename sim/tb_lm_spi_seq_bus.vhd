--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_seq_bus
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Actual master, sequencer and independent resolved-MISO models.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use std.env.all;
use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;
use work.example_program_pkg.C_EXAMPLE_PROGRAM;

entity tb_lm_spi_seq_bus is
  generic (g_case : natural range 0 to 2 := 0);
end entity tb_lm_spi_seq_bus;

architecture a_tb of tb_lm_spi_seq_bus is
  constant C_PERIOD   : time := 10 ns;
  constant C_CLOCK_HZ : positive := 1000;
  constant C_CAPACITY : positive := 32;
  constant C_PROFILES : t_spi_device_array(0 to 1) := (
    f_device_config(500),
    f_device_config(250, cpol => '1', cpha => '1', msb_first => false, ssel_active_level => '1',
                    cs_inactive_ns => 20_000_000)
  );

  function f_program (test_case : natural) return t_spi_program is
    variable v_poll : t_spi_instruction := C_EXAMPLE_PROGRAM(5);
  begin
    if test_case = 2 then
      v_poll.poll_ms := 1;
      v_poll.timeout_ms := 90;
      return (f_instruction(op_config_done), v_poll, f_instruction(op_end_program));
    end if;
    return C_EXAMPLE_PROGRAM;
  end function f_program;

  signal clk_sys      : std_logic := '0';
  signal rst_n        : std_logic := '0';
  signal s_sck, s_mosi, s_miso : std_logic;
  signal s_select : std_logic_vector(1 downto 0);
  signal s_lock, s_corrupt : std_logic := '0';
  signal s_adc_frames, s_pll_frames : natural;
  signal s_cmd_valid, s_cmd_ready : std_logic;
  signal s_cmd_device : t_spi_device_index;
  signal s_cmd_nbits  : t_spi_frame_length;
  signal s_cmd_data   : std_logic_vector(C_CAPACITY - 1 downto 0);
  signal s_rsp_valid, s_rsp_ready, s_rsp_error : std_logic;
  signal s_rsp_data   : std_logic_vector(C_CAPACITY - 1 downto 0);
  signal s_busy, s_delay, s_cfg, s_done, s_error, s_result : std_logic;
  signal s_ready : std_logic := '0';
  signal s_code : t_spi_seq_error;
  signal s_pc : t_spi_pc;
  signal s_expected, s_observed : t_spi_word;
  signal s_dev : t_spi_device_index;
  signal s_id : t_spi_result_id;
  signal s_reg, s_data : t_spi_word;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2;

  inst_sequencer : entity work.lm_spi_sequencer
    generic map (
      g_clk_freq_hz => C_CLOCK_HZ, g_max_frame_bits => C_CAPACITY,
      g_devices => C_PROFILES, g_program => f_program(g_case)
    )
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      cmd_valid_o => s_cmd_valid, cmd_ready_i => s_cmd_ready, cmd_device_o => s_cmd_device,
      cmd_nbits_o => s_cmd_nbits, cmd_data_o => s_cmd_data, rsp_valid_i => s_rsp_valid,
      rsp_ready_o => s_rsp_ready, rsp_data_i => s_rsp_data, rsp_cmd_error_i => s_rsp_error,
      busy_o => s_busy, delay_wait_o => s_delay, cfg_done_o => s_cfg, done_o => s_done,
      error_o => s_error, error_code_o => s_code, error_pc_o => s_pc,
      error_expected_o => s_expected, error_observed_o => s_observed,
      result_valid_o => s_result, result_ready_i => s_ready, result_id_o => s_id,
      result_dev_o => s_dev, result_reg_o => s_reg, result_data_o => s_data
    );

  inst_master : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => C_CLOCK_HZ, g_max_frame_bits => C_CAPACITY, g_devices => C_PROFILES
    )
    port map (
      clk_i => clk_sys, rst_n_i => rst_n, cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready,
      cmd_device_i => s_cmd_device, cmd_nbits_i => s_cmd_nbits, cmd_data_i => s_cmd_data, rsp_valid_o => s_rsp_valid,
      rsp_ready_i => s_rsp_ready, rsp_data_o => s_rsp_data, rsp_cmd_error_o => s_rsp_error, busy_o => open,
      spi_miso_i => s_miso, spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_ssel_o => s_select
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
      rst_n_i => rst_n, spi_sck_i => s_sck, spi_ssel_i => s_select(1), spi_mosi_i => s_mosi,
      lock_i => s_lock, corrupt_i => '0', spi_miso_o => s_miso, frames_o => s_pll_frames
    );

  proc_test : process
    variable v_cycle       : natural := 0;
    variable v_reset       : natural;
    variable v_presented   : natural;
    variable v_accepted    : natural;
    variable v_consumed    : natural;
    variable v_first       : natural;
    variable v_pass        : natural;
    variable v_cmd_was_hi  : boolean := false;

    procedure p_tick is
      variable v_command  : boolean;
      variable v_response : boolean;
    begin
      wait until rising_edge(clk_sys);
      v_command := s_cmd_valid = '1' and s_cmd_ready = '1';
      v_response := s_rsp_valid = '1' and s_rsp_ready = '1';
      v_cycle := v_cycle + 1;
      if v_command then
        v_accepted := v_cycle;
      end if;
      if v_response then
        v_consumed := v_cycle;
        assert s_rsp_error = '0' and s_select = "01" and s_miso = 'Z'
          report "master response before physical release or command error" severity failure;
      end if;
      wait for 1 ns;
      assert s_select /= "10" report "physical selects overlap" severity failure;
      if s_select = "01" then
        assert s_miso = 'Z' report "deselected peripherals drive MISO" severity failure;
      end if;
      if s_cmd_valid = '1' and not v_cmd_was_hi then
        v_presented := v_cycle;
      end if;
      v_cmd_was_hi := s_cmd_valid = '1';
    end procedure p_tick;

    procedure p_reset is
    begin
      rst_n <= '0';
      p_tick;
      assert s_select = "01" and s_miso = 'Z' and s_sck = '0' and s_cmd_valid = '0' and s_rsp_ready = '0' and
             s_result = '0' and s_cfg = '0' and s_busy = '0' and s_done = '0' and s_error = '0' and s_code = err_none
        report "reset did not cancel both cores and release the physical bus" severity failure;
      s_ready <= '0';
      rst_n <= '1';
      v_reset := v_cycle;
    end procedure p_reset;

    procedure p_startup is
    begin
      for i in 1 to 103 loop
        assert s_select = "01" and s_result = '0' and s_error = '0' and s_cmd_valid = '0'
          report "started before startup delay completed" severity failure;
        p_tick;
        if i >= 2 and i <= 101 then
          assert s_delay = '1' report "startup delay too short" severity failure;
        end if;
      end loop;
      assert s_cmd_valid = '1' and v_presented = v_reset + 103 and s_cmd_device = 0 and s_cmd_nbits = 24
        report "startup did not issue first ADC write on schedule" severity failure;
    end procedure p_startup;

    procedure p_result (id : natural; reg_addr, data : t_spi_word; stall : natural) is
    begin
      while s_result /= '1' loop
        p_tick;
        assert s_error = '0' and s_done = '0' report "terminal during physical monitoring" severity failure;
      end loop;
      for i in 0 to stall loop
        assert s_result = '1' and s_id = id and s_dev = 0 and s_reg = reg_addr and s_data = data and
               s_select = "01" and s_miso = 'Z' and s_busy = '1' and s_cfg = '1' and s_cmd_valid = '0'
          report "wrong or unstable result with physical bus deselected" severity failure;
        if i < stall then
          p_tick;
        end if;
      end loop;
      s_ready <= '1';
      p_tick;
      s_ready <= '0';
      assert s_result = '0' report "duplicate physical result" severity failure;
    end procedure p_result;

    procedure p_terminal (code : t_spi_seq_error; pc : t_spi_pc; expected, observed : t_spi_word;
                          adc_count, pll_count : natural; cfg : std_logic) is
    begin
      for i in 0 to 24 loop
        assert s_error = '1' and s_code = code and s_pc = pc and s_expected = expected and s_observed = observed and
               s_adc_frames = adc_count and s_pll_frames = pll_count and s_cfg = cfg and s_select = "01" and
               s_miso = 'Z' and s_busy = '0' and s_done = '0' and s_cmd_valid = '0' and s_result = '0'
          report "wrong terminal SPI bus state or diagnostics" severity failure;
        p_tick;
      end loop;
    end procedure p_terminal;

  begin
    p_reset;
    case g_case is
      when 0 =>
        p_startup;
        wait until rising_edge(s_sck) and s_select = "00";
        p_reset;
        p_startup;
        while s_pll_frames < 1 loop
          p_tick;
          assert s_error = '0' report "configuration failed on SPI bus" severity failure;
        end loop;
        s_lock <= '1';
        for pass in 1 to 2 loop
          p_result(0, x"00000003", x"0000A135", stall => 15);
          if pass = 1 then
            v_pass := v_presented;
          else
            assert v_presented - v_pass = 1000 report "wrong physical start-to-start monitoring period" severity failure;
            report "MEASURE physical monitoring start-to-start=" & natural'image(v_presented - v_pass);
          end if;
          p_result(1, x"00000004", x"00006F82", stall => 4);
          p_result(2, x"00000005", x"00001234", stall => 3);
          assert s_adc_frames = 4 + 3 * pass and s_pll_frames = 2
            report "missing configuration, polling, or monitoring frame" severity failure;
        end loop;

      when 1 =>
        s_corrupt <= '1';
        p_startup;
        while s_error /= '1' loop
          p_tick;
        end loop;
        p_terminal(err_verify, 2, x"00001234", x"00001235", 2, 0, '0');

      when others =>
        while s_cmd_valid /= '1' loop
          p_tick;
        end loop;
        v_first := v_presented;
        while v_consumed < v_first loop
          p_tick;
        end loop;
        assert v_accepted - v_first = 1 and v_consumed - v_first = 56
          report "unexpected first physical poll handshake cycles" severity failure;
        report "MEASURE physical poll first present=0 accept=1 response=56";
        s_lock <= '1';
        p_tick;
        assert s_cmd_valid = '1' and s_cmd_ready = '0' and v_presented - v_first = 57
          report "one-clock physical retry missing or inactive holdoff absent" severity failure;
        while s_cmd_valid = '1' loop
          assert s_cmd_device = 1 and s_cmd_nbits = 13 and s_cmd_data = x"00000035" and s_error = '0'
            report "physical retry fields changed during inactive holdoff" severity failure;
          p_tick;
        end loop;
        assert v_accepted - v_first = 75 report "incorrect inactive-stalled retry acceptance" severity failure;
        while v_cycle - v_first < 90 loop
          p_tick;
        end loop;
        assert s_select = "11" and s_error = '0' and s_busy = '1' and s_rsp_ready = '1'
          report "deadline interrupted in-flight physical frame" severity failure;
        while v_consumed < v_accepted loop
          assert s_error = '0' report "poll timeout before draining the physical frame" severity failure;
          p_tick;
        end loop;
        assert v_consumed - v_first = 130 and v_cycle = v_consumed
          report "wrong late physical response or error cycle" severity failure;
        report "MEASURE physical poll retry present=57 accept=75 response=130 terminal=130 deadline=90";
        p_terminal(err_poll_timeout, 1, x"00000001", x"00000029", 0, 2, '1');
    end case;
    report "PASS: SPI sequencer physical bus contract";
    stop;
    wait;
  end process proc_test;
end architecture a_tb;
