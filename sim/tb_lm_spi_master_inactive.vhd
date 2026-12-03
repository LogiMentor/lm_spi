--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master_inactive
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Cycle-exact select release, response, and command timing.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master_inactive is
  generic (g_inactive : natural range 0 to 500 := 3);
end entity tb_lm_spi_master_inactive;

architecture a_tb of tb_lm_spi_master_inactive is
  constant C_DEVICES : t_spi_device_array(0 to 1) := (
    f_device_config(spi_freq_hz => 50_000_000, cpol => '1', cs_inactive_ns => 10 * g_inactive),
    f_device_config(spi_freq_hz => 50_000_000, ssel_active_level => '1')
  );
  constant C_IDLE : std_logic_vector(1 downto 0) := "01";
  type t_followup is (queued_valid, no_command, queued_invalid);

  signal clk_main    : std_logic := '0';
  signal rst_n_main  : std_logic := '0';
  signal s_cmd_valid : std_logic := '0';
  signal s_device    : t_spi_device_index := 0;
  signal s_nbits     : t_spi_frame_length := 1;
  signal s_cmd_ready : std_logic;
  signal s_rsp_ready : std_logic := '0';
  signal s_rsp_valid : std_logic;
  signal s_rx        : std_logic_vector(0 downto 0);
  signal s_error     : std_logic;
  signal s_busy      : std_logic;
  signal s_sck       : std_logic;
  signal s_mosi      : std_logic;
  signal s_ssel      : std_logic_vector(C_IDLE'range);
begin
  clk_main <= not clk_main after 5 ns;

  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => 100_000_000, g_max_frame_bits => 1, g_devices => C_DEVICES)
    port map (
      clk_i => clk_main, rst_n_i => rst_n_main,
      cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => s_device,
      cmd_nbits_i => s_nbits, cmd_data_i => "1",
      rsp_valid_o => s_rsp_valid, rsp_ready_i => s_rsp_ready, rsp_data_o => s_rx, rsp_cmd_error_o => s_error,
      busy_o => s_busy, spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_miso_i => '1', spi_ssel_o => s_ssel
    );

  proc_watchdog : process
  begin
    wait for 900 us;
    assert false report "MASTER_INACTIVE_WATCHDOG" severity failure;
  end process proc_watchdog;

  proc_stimulus : process
    variable v_cycle    : natural := 0;
    variable v_accepted : boolean;
    variable v_consumed : boolean;

    procedure p_tick is
    begin
      wait until rising_edge(clk_main);
      v_cycle := v_cycle + 1;
      v_accepted := s_cmd_valid = '1' and s_cmd_ready = '1';
      v_consumed := s_rsp_valid = '1' and s_rsp_ready = '1';
      wait for 1 ns;
    end procedure p_tick;

    procedure p_offer (device : t_spi_device_index; nbits : t_spi_frame_length := 1) is
    begin
      s_device <= device;
      s_nbits <= nbits;
      s_cmd_valid <= '1';
    end procedure p_offer;

    procedure p_accept is
    begin
      p_tick;
      assert v_accepted and not v_consumed and s_cmd_ready = '0' and s_busy = '1'
        report "MASTER_INACTIVE_COMMAND_ACCEPTANCE" severity failure;
      s_cmd_valid <= '0';
    end procedure p_accept;

    procedure p_frame (cpol : std_logic; selected : std_logic_vector; select_at : out natural) is
    begin
      assert s_ssel = C_IDLE and s_sck = cpol and s_rsp_valid = '0'
        report "MASTER_INACTIVE_DISPATCH_PINS" severity failure;
      for offset in 1 to 4 loop
        p_tick;
        assert not v_accepted and not v_consumed and s_rsp_valid = '0' and s_cmd_ready = '0' and s_busy = '1'
          report "MASTER_INACTIVE_SELECTED_HANDSHAKE" severity failure;
        if offset < 4 then
          assert s_ssel = selected report "MASTER_INACTIVE_SELECT_WINDOW" severity failure;
        else
          assert s_ssel = C_IDLE and s_ssel'last_event = 1 ns
            report "MASTER_INACTIVE_RELEASE_EDGE" severity failure;
        end if;
        if offset = 1 then
          assert s_ssel'last_event = 1 ns report "MASTER_INACTIVE_ASSERT_EDGE" severity failure;
          select_at := v_cycle;
        end if;
        if offset = 2 then
          assert s_sck = not cpol report "MASTER_INACTIVE_CAPTURE_EDGE" severity failure;
        else
          assert s_sck = cpol report "MASTER_INACTIVE_IDLE_EDGE" severity failure;
        end if;
        assert s_mosi = '1' report "MASTER_INACTIVE_TX_BIT" severity failure;
      end loop;
    end procedure p_frame;

    procedure p_response (stall : natural; publish_at, consumed_at, ready_at : out natural) is
      constant C_CONSUME_GAP : positive := 2 + stall;
      constant C_READY_GAP   : positive := maximum(g_inactive, C_CONSUME_GAP);
      constant C_RELEASE_AT  : natural := v_cycle;
      constant C_SCK         : std_logic := s_sck;
      constant C_MOSI        : std_logic := s_mosi;
    begin
      publish_at := 0;
      consumed_at := 0;
      for gap in 1 to C_READY_GAP loop
        if gap = C_CONSUME_GAP then
          s_rsp_ready <= '1';
        end if;
        p_tick;
        assert not v_accepted report "MASTER_INACTIVE_EARLY_ACCEPTANCE" severity failure;
        assert v_consumed = (gap = C_CONSUME_GAP)
          report "MASTER_INACTIVE_RESPONSE_CONSUMPTION" severity failure;
        assert s_ssel = C_IDLE and s_sck = C_SCK and s_mosi = C_MOSI
          report "MASTER_INACTIVE_PINS_WHILE_WAITING" severity failure;
        if gap < C_CONSUME_GAP then
          assert s_rsp_valid = '1' and s_error = '0' and s_rx = "1"
            report "MASTER_INACTIVE_RESPONSE_PUBLICATION_OR_STABILITY" severity failure;
        else
          assert s_rsp_valid = '0' report "MASTER_INACTIVE_RESPONSE_DUPLICATED" severity failure;
        end if;
        if s_rsp_valid = '1' and s_rsp_valid'last_event = 1 ns then
          publish_at := v_cycle;
        end if;
        if v_consumed then
          consumed_at := v_cycle;
          s_rsp_ready <= '0';
        end if;
        assert (s_cmd_ready = '1') = (gap = C_READY_GAP) and s_busy = not s_cmd_ready
          report "MASTER_INACTIVE_READY_EDGE I=" & integer'image(g_inactive) &
            " stall=" & integer'image(stall) & " release+" & integer'image(gap) &
            " expected READY at release+" & integer'image(C_READY_GAP) severity failure;
      end loop;
      ready_at := v_cycle;
      assert publish_at = C_RELEASE_AT + 1 and consumed_at = C_RELEASE_AT + C_CONSUME_GAP
        report "MASTER_INACTIVE_RESPONSE_OFFSETS" severity failure;
    end procedure p_response;

    procedure p_idle is
    begin
      p_tick;
      assert not v_accepted and not v_consumed and s_rsp_valid = '0' and
        s_cmd_ready = '1' and s_busy = '0' and s_ssel = C_IDLE
        report "MASTER_INACTIVE_IDLE_WITHOUT_COMMAND" severity failure;
    end procedure p_idle;

    procedure p_invalid (ready_check : string) is
      constant C_SCK  : std_logic := s_sck;
      constant C_MOSI : std_logic := s_mosi;
    begin
      p_accept;
      assert s_rsp_valid = '1' and s_error = '1' and s_rx = "0"
        report "MASTER_INACTIVE_INVALID_RESPONSE" severity failure;
      assert s_ssel = C_IDLE and s_sck = C_SCK and s_mosi = C_MOSI
        report "MASTER_INACTIVE_INVALID_PINS" severity failure;
      s_rsp_ready <= '1';
      p_tick;
      assert v_consumed and not v_accepted and s_rsp_valid = '0'
        report "MASTER_INACTIVE_INVALID_CONSUMPTION" severity failure;
      assert s_cmd_ready = '1' and s_busy = '0' report ready_check severity failure;
      assert s_ssel = C_IDLE and s_sck = C_SCK and s_mosi = C_MOSI
        report "MASTER_INACTIVE_INVALID_PINS" severity failure;
      s_rsp_ready <= '0';
      p_idle;
    end procedure p_invalid;

    procedure p_case (stall : natural; followup : t_followup) is
      variable v_select_at   : natural;
      variable v_release_at  : natural;
      variable v_publish_at  : natural;
      variable v_consumed_at : natural;
      variable v_ready_at    : natural;
      variable v_accepted_at : natural;
    begin
      p_offer(1);
      p_accept;
      p_frame('0', "11", v_select_at);
      v_release_at := v_cycle;
      case followup is
        when queued_valid => p_offer(0);
        when queued_invalid => p_offer(0, 0);
        when no_command => null;
      end case;
      p_response(stall, v_publish_at, v_consumed_at, v_ready_at);
      case followup is
        when queued_valid =>
          p_accept;
          v_accepted_at := v_cycle;
          p_frame('1', "00", v_select_at);
          report "MASTER_INACTIVE_TIMING I=" & integer'image(g_inactive) &
            " stall=" & integer'image(stall) &
            " release=0 publish=" & integer'image(v_publish_at - v_release_at) &
            " consume=" & integer'image(v_consumed_at - v_release_at) &
            " ready=" & integer'image(v_ready_at - v_release_at) &
            " accept=" & integer'image(v_accepted_at - v_release_at) &
            " select=" & integer'image(v_select_at - v_release_at);
          p_response(0, v_publish_at, v_consumed_at, v_ready_at);
        when queued_invalid => p_invalid("MASTER_INACTIVE_INVALID_READY_EDGE");
        when no_command =>
          p_idle;
          p_idle;
      end case;
    end procedure p_case;

    procedure p_reset_during_interval is
      variable v_select_at : natural;
    begin
      p_offer(1);
      p_accept;
      p_frame('0', "11", v_select_at);
      s_rsp_ready <= '1';
      p_tick;
      assert s_rsp_valid = '1' report "MASTER_RESET_TEST_RESPONSE" severity failure;
      p_tick;
      assert v_consumed and s_cmd_ready = '0' and s_busy = '1' and s_sck = '0'
        report "MASTER_RESET_TEST_INACTIVE" severity failure;

      -- Reset one clock after consumption, with nearly all 500 cycles still pending.
      rst_n_main <= '0';
      s_rsp_ready <= '0';
      wait for 1 ns;
      assert s_sck = '0' and s_mosi = '1' and s_ssel = C_IDLE
        report "MASTER_RESET_PINS_BEFORE_SAMPLED_EDGE" severity failure;
      assert s_cmd_ready = '0' and s_rsp_valid = '0' and s_busy = '0'
        report "MASTER_RESET_HANDSHAKE_MASK" severity failure;
      p_tick;
      assert s_sck = '1' and s_mosi = '0' and s_ssel = C_IDLE
        report "MASTER_RESET_RESTORES_DEVICE_ZERO_CPOL" severity failure;
      rst_n_main <= '1';
      p_offer(0, 0);
      p_invalid("MASTER_RESET_STALE_INACTIVE_READY");
      p_case(0, queued_valid);
    end procedure p_reset_during_interval;
  begin
    p_tick;
    rst_n_main <= '1';

    if g_inactive <= 13 then
      for stall in 0 to g_inactive + 1 loop
        p_case(stall, queued_valid);
      end loop;
    else
      p_case(0, queued_valid);
      for stall in g_inactive - 3 to g_inactive + 1 loop
        p_case(stall, queued_valid);
      end loop;
    end if;
    p_case(0, no_command);
    p_case(0, queued_invalid);
    if g_inactive = 500 then
      p_reset_during_interval;
    end if;

    report "PASS: SPI master inactive timing";
    std.env.finish;
  end process proc_stimulus;
end architecture a_tb;
