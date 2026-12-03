--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_sequencer
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Independent numerical master-interface and application oracle.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use std.env.all;
use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity tb_lm_spi_sequencer is
  generic (g_case : natural range 0 to 6 := 0);
end entity tb_lm_spi_sequencer;

architecture a_tb of tb_lm_spi_sequencer is
  -- Simulation time is accelerated. Expected durations are in clock edges.
  constant C_PERIOD : time := 10 ns;
  constant C_CFG    : t_spi_instruction := f_instruction(op_config_done);
  constant C_END    : t_spi_instruction := f_instruction(op_end_program);
  constant C_NOISE  : t_spi_word := (others => 'X');

  type t_fixture is record
    nbits      : t_spi_frame_length;
    device     : t_spi_device_index;
    offset     : t_spi_frame_offset;
    width      : t_spi_data_length;
    rx_order   : t_spi_rx_order;
    wire_tx    : t_spi_frame;
    master_tx  : t_spi_frame;
    master_rx  : t_spi_frame;
    result     : t_spi_word;
  end record t_fixture;
  type t_fixtures is array (natural range <>) of t_fixture;

  -- Literal vectors calculated independently from chronological bit strings.
  -- No DUT packing, reversal or RX helpers are used in expected values.
  constant C_FRAMES : t_fixtures := (
    (1, 0, 0, 1, rx_field_msb_first, 128x"1", 128x"1", 128x"1", x"00000001"),
    (7, 1, 1, 5, rx_field_lsb_first, 128x"56", 128x"35", 128x"57", x"0000000B"),
    (9, 0, 2, 7, rx_field_msb_first, 128x"12D", 128x"12D", 128x"1AC", x"0000002C"),
    (24, 1, 8, 16, rx_little_endian_bytes_msb_first,
     128x"851234", 128x"2C48A1", 128x"2C485B", x"00003412"),
    (32, 0, 8, 16, rx_big_endian_bytes_lsb_first,
     128x"361179AD", 128x"361179AD", 128x"C7482CD7", x"00001234"),
    (33, 1, 7, 23, rx_field_lsb_first,
     128x"19A18D782", 128x"83D630B3", 128x"14BB3D591", x"001767AB"),
    (64, 0, 13, 32, rx_field_msb_first,
     128x"12568555AA281AC2", 128x"12568555AA281AC2", 128x"CA1A6732ED8CB97B", x"4CE65DB1"),
    (65, 1, 33, 32, rx_field_msb_first,
     128x"1954BC718C55A33BA", 128x"BB98B54631C7A553", 128x"17C1BE82D27C32BB3", x"682FB07D"),
    (128, 1, 79, 32, rx_big_endian_bytes_lsb_first, x"96A6BA9C1718ABCDCAFEABBA98765432",
     x"4C2A6E195DD57F53B3D518E8395D6569", x"3E4933DF0A251D5FA2C483D59D9F1584", x"4A14BE67")
  );

  function f_capacity (test_case : natural) return positive is
  begin
    if test_case = 0 then
      return C_SPI_MAX_FRAME_BITS;
    end if;
    return 9;
  end function f_capacity;

  function f_clock (test_case : natural) return positive is
  begin
    if test_case = 0 then
      return 1501;
    end if;
    return 1000;
  end function f_clock;

  function f_register (index : natural) return t_spi_word is
  begin
    return std_logic_vector(unsigned'(x"8ACEFFF0") + index);
  end function f_register;

  function f_program (test_case : natural) return t_spi_program is
    variable v_frames : t_spi_program(0 to 5 + C_FRAMES'length);
    variable v_poll   : t_spi_ms := 1;
    variable v_period : t_spi_ms;
  begin
    case test_case is
      when 0 =>
        v_frames(0) := f_instruction(op_delay, delay_ms => 1);
        v_frames(1) := f_instruction(op_delay);
        v_frames(2) := f_instruction(op_write, device => 1, reg_addr => x"12345678",
                                     tx_frame => f_frame(x"96"), frame_bits => 8,
                                     value => C_NOISE, rx_bits => 128, rx_offset => 128);
        v_frames(3) := f_instruction(op_verify, device => 1, frame_bits => 7, tx_frame => f_frame("1010110"),
                                     rx_bits => 4, rx_offset => 2, rx_order => rx_field_lsb_first,
                                     value => x"0000000A", mask => x"00000005");
        v_frames(4) := C_CFG;
        for i in C_FRAMES'range loop
          v_frames(5 + i) := f_instruction(op_read, device => C_FRAMES(i).device, reg_addr => f_register(i),
                                           tx_frame => C_FRAMES(i).wire_tx, frame_bits => C_FRAMES(i).nbits,
                                           rx_offset => C_FRAMES(i).offset, rx_bits => C_FRAMES(i).width,
                                           rx_order => C_FRAMES(i).rx_order, result_id => 213);
        end loop;
        v_frames(v_frames'right) := C_END;
        return v_frames;

      when 1 | 5 =>
        if test_case = 5 then
          v_poll := 4;
        end if;
        return (C_CFG, f_instruction(op_wait_until, device => 1, tx_frame => f_frame("101001011"), frame_bits => 9,
                                     rx_offset => 2, rx_bits => 4, rx_order => rx_field_lsb_first,
                                     value => x"0000000A", mask => x"00000005", poll_ms => v_poll, timeout_ms => 12),
                C_END);

      when 2 | 3 | 4 =>
        case test_case is
          when 2 => v_period := 12;
          when 3 => v_period := 6;
          when others => v_period := 3;
        end case;
        return (C_CFG, f_instruction(op_loop_begin),
                f_instruction(op_read, tx_frame => f_frame(x"96"), frame_bits => 8, rx_offset => 2, rx_bits => 5,
                              reg_addr => x"0551A1DE", result_id => 131),
                f_instruction(op_loop_end, loop_ms => v_period));

      when others =>
        return (0 to 253 => f_instruction(op_delay), 254 => C_CFG, 255 => C_END);
    end case;
  end function f_program;

  constant C_CAPACITY : positive := f_capacity(g_case);
  constant C_DEVICES  : t_spi_device_array(0 to 1) := (
    f_device_config(200),
    f_device_config(400, cpol => '1', cpha => '1', msb_first => false)
  );

  signal clk_sys      : std_logic := '0';
  signal rst_n        : std_logic := '0';
  signal s_cmd_valid  : std_logic;
  signal s_cmd_ready  : std_logic := '0';
  signal s_cmd_device : t_spi_device_index;
  signal s_cmd_nbits  : t_spi_frame_length;
  signal s_cmd_data   : std_logic_vector(C_CAPACITY - 1 downto 0);
  signal s_rsp_valid  : std_logic := '0';
  signal s_rsp_ready  : std_logic;
  signal s_rsp_data   : std_logic_vector(C_CAPACITY - 1 downto 0) := (others => 'X');
  signal s_rsp_error  : std_logic := '1';

  signal s_busy, s_delay, s_cfg, s_done, s_error : std_logic;
  signal s_code : t_spi_seq_error;
  signal s_pc : t_spi_pc;
  signal s_expected, s_observed : t_spi_word;
  signal s_result     : std_logic;
  signal s_ready      : std_logic := '0';
  signal s_id         : t_spi_result_id;
  signal s_dev        : t_spi_device_index;
  signal s_reg        : t_spi_word;
  signal s_data       : t_spi_word;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2;

  inst_dut : entity work.lm_spi_sequencer
    generic map (
      g_clk_freq_hz => f_clock(g_case), g_max_frame_bits => C_CAPACITY,
      g_devices => C_DEVICES, g_program => f_program(g_case)
    )
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      cmd_valid_o => s_cmd_valid, cmd_ready_i => s_cmd_ready, cmd_device_o => s_cmd_device,
      cmd_nbits_o => s_cmd_nbits, cmd_data_o => s_cmd_data,
      rsp_valid_i => s_rsp_valid, rsp_ready_o => s_rsp_ready, rsp_data_i => s_rsp_data, rsp_cmd_error_i => s_rsp_error,
      busy_o => s_busy, delay_wait_o => s_delay, cfg_done_o => s_cfg, done_o => s_done,
      error_o => s_error, error_code_o => s_code, error_pc_o => s_pc,
      error_expected_o => s_expected, error_observed_o => s_observed,
      result_valid_o => s_result, result_ready_i => s_ready, result_id_o => s_id, result_dev_o => s_dev,
      result_reg_o => s_reg, result_data_o => s_data
    );

  proc_test : process
    variable v_cycle    : natural := 0;
    variable v_released : natural;
    variable v_command  : natural;
    variable v_accepted : natural;
    variable v_base     : natural;
    variable v_steps    : positive;
    constant C_POLL_TX  : t_spi_frame := 128x"1A5";
    constant C_MISS     : t_spi_frame := 128x"12C"; -- normalized 0xB
    constant C_MATCH    : t_spi_frame := 128x"1A1"; -- normalized 0x8, masked match with 0xA

    procedure p_tick is
    begin
      wait until rising_edge(clk_sys);
      wait for 1 ns;
      v_cycle := v_cycle + 1;
    end procedure p_tick;

    procedure p_quiet is
    begin
      assert s_cmd_valid = '0' and s_rsp_ready = '0' and s_result = '0'
        report "unexpected command, response readiness or result" severity failure;
    end procedure p_quiet;

    procedure p_reset is
    begin
      rst_n <= '0';
      p_tick;
      p_quiet;
      assert s_busy = '0' and s_delay = '0' and s_cfg = '0' and s_done = '0' and s_error = '0' and
             s_code = err_none and s_pc = 0 and s_expected = x"00000000" and s_observed = x"00000000" and
             s_id = 0 and s_dev = 0 and s_reg = x"00000000" and s_data = x"00000000"
        report "reset left stale state or diagnostics" severity failure;
      s_cmd_ready <= '0';
      s_rsp_valid <= '0';
      s_rsp_error <= '1';
      s_rsp_data  <= (others => 'X');
      s_ready     <= '0';
      rst_n       <= '1';
      v_released  := v_cycle;
    end procedure p_reset;

    procedure p_command (device, nbits : natural; tx : t_spi_frame; stall : natural := 0;
                         accept_command : boolean := true) is
    begin
      for i in 1 to 25 loop
        exit when s_cmd_valid = '1';
        p_quiet;
        assert s_error = '0' and s_done = '0' report "terminal before expected command" severity failure;
        p_tick;
      end loop;
      v_command := v_cycle;
      for i in 0 to stall loop
        assert s_cmd_valid = '1' and s_cmd_device = device and s_cmd_nbits = nbits and
               s_cmd_data = tx(s_cmd_data'range) and s_cmd_ready = '0'
          report "wrong command fields or unstable pending command, expected " & to_hstring(tx) &
                 " got " & to_hstring(s_cmd_data) severity failure;
        assert s_busy = '1' and s_delay = '0' and s_rsp_ready = '0' and s_result = '0' and s_error = '0'
          report "invalid status while command pending" severity failure;
        if i < stall then
          p_tick;
        end if;
      end loop;
      if accept_command then
        s_cmd_ready <= '1';
        p_tick;
        s_cmd_ready <= '0';
        v_accepted := v_cycle;
        assert s_cmd_valid = '0' and s_rsp_ready = '1' and s_result = '0' and s_error = '0'
          report "command failed to leave one outstanding response" severity failure;
      end if;
    end procedure p_command;

    procedure p_response (data : t_spi_frame; stall : natural := 0; failed : std_logic := '0') is
    begin
      for i in 0 to stall loop
        assert s_rsp_ready = '1' and s_cmd_valid = '0' and s_result = '0' and s_error = '0' and s_busy = '1'
          report "advanced without consuming valid response" severity failure;
        if i < stall then
          -- Poison invalid inputs, including the response error indication.
          s_rsp_data <= (others => 'X');
          if i mod 2 = 1 then
            s_rsp_data <= (others => '1');
          end if;
          s_rsp_error <= '1';
          p_tick;
        end if;
      end loop;
      s_rsp_valid <= '1';
      s_rsp_error <= failed;
      s_rsp_data  <= data(s_rsp_data'range);
      p_tick;
      s_rsp_valid <= '0';
      s_rsp_error <= '1';
      s_rsp_data  <= (others => 'X');
      assert s_rsp_ready = '0' report "response consumed more than once" severity failure;
    end procedure p_response;

    procedure p_result (device, id : natural; reg_addr, data : t_spi_word; stall : natural := 0;
                        consume : boolean := true) is
    begin
      assert s_result = '0' report "result issued before comparison dispatch" severity failure;
      p_tick;
      for i in 0 to stall loop
        assert s_result = '1' and s_dev = device and s_id = id and s_reg = reg_addr and s_data = data
          report "wrong or unstable result, expected " & to_hstring(data) & " got " & to_hstring(s_data)
          severity failure;
        assert s_cmd_valid = '0' and s_rsp_ready = '0' and s_busy = '1' and s_delay = '0' and s_cfg = '1'
          report "advanced while result was backpressured" severity failure;
        if i < stall then
          p_tick;
        end if;
      end loop;
      if consume then
        s_ready <= '1';
        p_tick;
        s_ready <= '0';
        assert s_result = '0' report "result published twice" severity failure;
      end if;
    end procedure p_result;

    procedure p_error (code : t_spi_seq_error; pc : t_spi_pc; expected, observed : t_spi_word;
                       configured : std_logic) is
    begin
      for i in 0 to 4 loop
        p_quiet;
        assert s_error = '1' and s_done = '0' and s_busy = '0' and s_delay = '0' and s_cfg = configured and
               s_code = code and s_pc = pc and s_expected = expected and s_observed = observed
          report "incorrect or unstable terminal diagnostics" severity failure;
        p_tick;
      end loop;
    end procedure p_error;

    procedure p_done (dispatch : natural) is
    begin
      for i in 1 to dispatch loop
        p_quiet;
        assert s_done = '0' and s_error = '0' report "premature finite completion" severity failure;
        p_tick;
      end loop;
      for i in 1 to 5 loop
        p_quiet;
        assert s_done = '1' and s_busy = '0' and s_cfg = '1' and s_code = err_none and s_error = '0'
          report "incorrect finite completion" severity failure;
        p_tick;
      end loop;
    end procedure p_done;

    procedure p_start_frames (stall : natural := 0; accept_write : boolean := true) is
    begin
      p_command(1, 8, 128x"69", stall, accept_write);
      assert v_command = v_released + 6 report "incorrect startup or zero-delay dispatch" severity failure;
    end procedure p_start_frames;

    procedure p_first_poll (stall : natural := 0) is
    begin
      p_command(1, 9, C_POLL_TX, stall);
      assert v_command = v_released + 3 and s_cfg = '1' report "wrong first poll presentation" severity failure;
      v_base := v_command;
    end procedure p_first_poll;

    procedure p_measure_poll (label_text : string) is
    begin
      report "MEASURE poll " & label_text & " present=" & natural'image(v_command - v_base) &
             " accept=" & natural'image(v_accepted - v_base) & " response=" & natural'image(v_cycle - v_base);
    end procedure p_measure_poll;

    procedure p_poll_failure (observed : t_spi_word) is
    begin
      report "MEASURE poll terminal=" & natural'image(v_cycle - v_base);
      p_error(err_poll_timeout, 1, x"0000000A", observed, '1');
    end procedure p_poll_failure;

    procedure p_monitor (stall : natural := 0; consume : boolean := true) is
    begin
      p_command(0, 8, 128x"96");
      p_response(128x"AD"); -- chronological field 10110 at positions 2..6
      p_result(0, 131, x"0551A1DE", x"00000016", stall, consume);
    end procedure p_monitor;

  begin
    p_reset;
    case g_case is
      when 0 =>
        p_tick;
        p_tick;
        assert s_delay = '1' report "startup reset must hit programmed delay" severity failure;
        p_reset;
        p_start_frames(stall => 4, accept_write => false);
        p_reset;
        p_start_frames;
        p_tick;
        assert s_rsp_ready = '1' report "response reset must hit outstanding command" severity failure;
        p_reset;
        p_start_frames;
        p_response((others => 'X'));
        p_reset;
        p_start_frames;
        p_response((others => 'X'), stall => 5);
        p_command(1, 7, 128x"35");
        p_response(C_MATCH);
        p_reset;
        for run in 0 to 1 loop
          p_start_frames(stall => 3);
          p_response((others => 'X'), stall => 2);
          p_command(1, 7, 128x"35");
          p_response(C_MATCH);
          for i in C_FRAMES'range loop
            p_command(C_FRAMES(i).device, C_FRAMES(i).nbits, C_FRAMES(i).master_tx, i mod 3);
            p_response(C_FRAMES(i).master_rx, (i + 1) mod 4);
            p_result(C_FRAMES(i).device, 213, f_register(i), C_FRAMES(i).result, i mod 4, run = 1);
            exit when run = 0;
          end loop;
          if run = 1 then
            p_done(1);
          end if;
          p_reset;
        end loop;
        p_start_frames;
        p_response((others => 'X'));
        p_command(1, 7, 128x"35");
        p_response(C_MISS);
        p_tick;
        p_error(err_verify, 3, x"0000000A", x"0000000B", '0');
        p_reset;
        p_start_frames;
        p_response((others => 'X'), failed => '1');
        p_error(err_master_command, 2, x"00000000", x"00000000", '0');

      when 1 =>
        p_first_poll(stall => 2);
        p_response(C_MISS, stall => 1);
        p_measure_poll("first miss");
        p_tick;
        assert s_cmd_valid = '1' report "one-clock retry missing or late" severity failure;
        p_command(1, 9, C_POLL_TX);
        p_response(C_MATCH, stall => 3);
        assert v_cycle - v_base = 11 report "fixture must consume just before deadline" severity failure;
        p_measure_poll("in-time retry");
        p_done(2);

        for late in 0 to 1 loop
          p_reset;
          p_first_poll(stall => 2);
          p_response(C_MATCH, stall => 8 + late);
          assert v_cycle - v_base = 12 + late report "fixture must consume at requested deadline edge" severity failure;
          p_measure_poll("matching boundary");
          p_poll_failure(x"00000008");
        end loop;

        p_reset;
        p_first_poll;
        p_response(C_MISS, stall => 9);
        assert v_cycle - v_base = 11 and s_error = '0' report "fixture must align retry and deadline" severity failure;
        p_measure_poll("retry tie");
        p_tick;
        p_poll_failure(x"0000000B");

        for after_deadline in 0 to 1 loop
          p_reset;
          p_first_poll;
          p_response(C_MISS);
          p_tick;
          assert v_cycle - v_base = 3 and s_cmd_valid = '1' report "one-clock retry missing or late" severity failure;
          p_command(1, 9, C_POLL_TX, stall => 8 + after_deadline);
          assert v_accepted - v_base = 12 + after_deadline
            report "fixture must accept retry at requested deadline edge" severity failure;
          p_response(C_MATCH);
          p_measure_poll("stalled retry");
          p_poll_failure(x"00000008");
        end loop;

        p_reset;
        p_first_poll(stall => 15);
        p_response(C_MISS);
        p_measure_poll("late mismatch");
        p_poll_failure(x"0000000B");

        p_reset;
        p_first_poll(stall => 15);
        p_response(C_MATCH, failed => '1');
        p_measure_poll("late master error");
        assert v_cycle - v_base = 17 report "fixture must receive late master error" severity failure;
        p_error(err_master_command, 1, x"00000000", x"00000000", '1');
        p_reset;
        p_first_poll;
        p_response(C_MATCH);
        p_done(2);

      when 2 | 3 | 4 =>
        p_monitor;
        assert v_command = v_released + 4 report "first monitoring pass was delayed" severity failure;
        v_base := v_command;
        v_steps := 6;
        if g_case = 2 then
          v_steps := 12;
        end if;
        p_monitor(15);
        assert v_command = v_base + v_steps report "incorrect scheduled start-to-start interval" severity failure;
        report "MEASURE monitoring short pass start-to-start=" & natural'image(v_command - v_base);
        for i in 1 to 2 loop
          v_base := v_command;
          p_monitor(15 * (2 - i));
          assert v_command = v_base + 21 report "monitoring overrun accumulated backlog or restarted late" severity failure;
          report "MEASURE monitoring overrun start-to-start=" & natural'image(v_command - v_base);
        end loop;
        v_base := v_command;
        p_monitor;
        assert v_command = v_base + v_steps report "monitoring lost the new period reference" severity failure;
        p_tick;
        if g_case = 2 then
          assert s_delay = '1' report "monitoring reset must hit loop delay" severity failure;
        end if;
        p_reset;
        p_monitor;
        assert v_command = v_released + 4 report "monitoring reset did not restart from PC zero" severity failure;

      when 5 =>
        p_first_poll;
        p_response(C_MISS);
        p_tick;
        assert s_delay = '1' report "poll reset must hit poll interval" severity failure;
        p_reset;
        p_first_poll;
        p_response(C_MISS);
        v_steps := v_cycle + 4;
        p_command(1, 9, C_POLL_TX);
        assert v_command = v_steps report "incorrect multi-cycle retry interval after reset" severity failure;
        p_response(C_MATCH);
        p_done(2);

      when others =>
        p_done(257);
    end case;
    report "PASS: SPI sequencer command contract";
    stop;
    wait;
  end process proc_test;
end architecture a_tb;
