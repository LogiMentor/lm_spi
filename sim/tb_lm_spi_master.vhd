--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Cycle-checked SPI peripheral and command/response scoreboard.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master is
  generic (
    g_capacity    : positive := 128;
    g_max_devices : boolean := false
  );
end entity tb_lm_spi_master;

architecture a_tb of tb_lm_spi_master is
  constant C_CLK_PERIOD : time := 10 ns;
  constant C_PROFILES : t_spi_device_array(0 to 9) := (
    f_device_config(spi_freq_hz => 50_000_000),
    f_device_config(spi_freq_hz => 25_000_000, cpol => '1', cpha => '1', msb_first => false,
                    ssel_active_level => '1', cs_setup_ns => 21, cs_hold_ns => 31),
    f_device_config(spi_freq_hz => 20_000_000, cpha => '1', ssel_active_level => '1',
                    cs_setup_ns => 10, cs_hold_ns => 11),
    f_device_config(spi_freq_hz => 12_500_000, cpol => '1', msb_first => false,
                    cs_setup_ns => 37, cs_hold_ns => 45, cs_inactive_ns => 20),
    f_device_config(spi_freq_hz => 11_000_000, msb_first => false, ssel_active_level => '1', cs_setup_ns => 42),
    f_device_config(spi_freq_hz => 9_000_000, cpol => '1', cpha => '1', cs_hold_ns => 52),
    f_device_config(spi_freq_hz => 8_000_000, cpha => '1', msb_first => false, cs_setup_ns => 66, cs_hold_ns => 61),
    f_device_config(spi_freq_hz => 7_000_000, cpol => '1', ssel_active_level => '1',
                    cs_setup_ns => 79, cs_hold_ns => 72, cs_inactive_ns => 123),
    -- Distinct profiles for the two highest indices in the 256-device run.
    f_device_config(spi_freq_hz => 6_000_000, cpha => '1', ssel_active_level => '1',
                    cs_setup_ns => 81, cs_hold_ns => 91),
    f_device_config(spi_freq_hz => 26_000_000, cpol => '1', msb_first => false,
                    cs_setup_ns => 101, cs_hold_ns => 111)
  );
  function f_profile_index (device : t_spi_device_index) return natural is
  begin
    case device is
      when 254 => return 8;
      when 255 => return 9;
      when others => return device mod 8;
    end case;
  end function f_profile_index;

  function f_devices (max_devices : boolean) return t_spi_device_array is
    variable v_devices : t_spi_device_array(0 to t_spi_device_index'high);
  begin
    if not max_devices then
      return C_PROFILES(0 to 7);
    end if;
    for i in v_devices'range loop
      v_devices(i) := C_PROFILES(f_profile_index(i));
    end loop;
    return v_devices;
  end function f_devices;

  function f_select_idle (devices : t_spi_device_array) return std_logic_vector is
    variable v_idle : std_logic_vector(devices'high downto 0);
  begin
    for i in devices'range loop
      if devices(i).ssel_active_level = '0' then
        v_idle(i) := '1';
      else
        v_idle(i) := '0';
      end if;
    end loop;
    return v_idle;
  end function f_select_idle;

  constant C_DEVICES : t_spi_device_array := f_devices(g_max_devices);
  type t_cycles is array (C_PROFILES'range) of positive;
  type t_levels is array (C_PROFILES'range) of std_logic;
  constant C_HALF     : t_cycles := (1, 2, 3, 4, 5, 6, 7, 8, 9, 2);
  constant C_SETUP    : t_cycles := (1, 3, 1, 4, 5, 1, 7, 8, 9, 11);
  constant C_HOLD     : t_cycles := (1, 4, 2, 5, 1, 6, 7, 8, 10, 12);
  constant C_CPOL     : t_levels := ('0', '1', '0', '1', '0', '1', '0', '1', '0', '1');
  constant C_CPHA     : t_levels := ('0', '1', '1', '0', '0', '1', '1', '0', '1', '0');
  constant C_MSB      : t_levels := ('1', '0', '1', '0', '0', '1', '0', '1', '1', '0');
  constant C_SSEL_IDLE: std_logic_vector := f_select_idle(C_DEVICES);
  constant C_INACTIVE : positive := 13;

  subtype t_frame is std_logic_vector(g_capacity - 1 downto 0);
  type t_lengths is array (natural range <>) of positive;
  constant C_LENGTHS : t_lengths := (1, 2, 7, 8, 9, 12, 16, 24, 31, 32, 33, 63, 64, 65, 127, 128);
  constant C_TX : std_logic_vector(127 downto 0) := x"F2B90CA4516D8EFA4DB370C65EA9DB96";
  constant C_RX : std_logic_vector(127 downto 0) := x"A851246BA3D0176E7F5E9CD27368A7EB";

  signal clk_main    : std_logic := '0';
  signal rst_n_main  : std_logic := '0';
  signal s_cmd_valid : std_logic := '0';
  signal s_cmd_ready : std_logic;
  signal s_device    : t_spi_device_index := 0;
  signal s_nbits     : t_spi_frame_length := 0;
  signal s_tx        : t_frame := (others => '0');
  signal s_rsp_valid : std_logic;
  signal s_rsp_ready : std_logic := '0';
  signal s_rx        : t_frame;
  signal s_error     : std_logic;
  signal s_busy      : std_logic;
  signal s_sck       : std_logic;
  signal s_mosi      : std_logic;
  signal s_miso      : std_logic := '0';
  signal s_ssel      : std_logic_vector(C_SSEL_IDLE'range);

begin
  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => 100_000_000, g_max_frame_bits => g_capacity, g_devices => C_DEVICES)
    port map (
      clk_i => clk_main, rst_n_i => rst_n_main,
      cmd_valid_i => s_cmd_valid, cmd_ready_o => s_cmd_ready, cmd_device_i => s_device,
      cmd_nbits_i => s_nbits, cmd_data_i => s_tx,
      rsp_valid_o => s_rsp_valid, rsp_ready_i => s_rsp_ready, rsp_data_o => s_rx, rsp_cmd_error_o => s_error,
      busy_o => s_busy, spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_miso_i => s_miso, spi_ssel_o => s_ssel
    );

  clk_main <= not clk_main after C_CLK_PERIOD / 2;

  proc_watchdog : process
  begin
    wait for 900 us;
    assert false report "MASTER_TB_WATCHDOG" severity failure;
  end process proc_watchdog;

  proc_pins : process (s_sck, s_mosi, s_ssel)
    variable v_selected : natural;
  begin
    if now > 0 ns then
      assert clk_main = '1' and clk_main'last_event = 0 ns
        report "MASTER_PIN_CLOCK: output changed off the system rising edge" severity failure;
      v_selected := 0;
      for i in s_ssel'range loop
        if s_ssel(i) /= C_SSEL_IDLE(i) then
          v_selected := v_selected + 1;
        end if;
      end loop;
      assert v_selected <= 1 report "MASTER_MULTI_SELECT" severity failure;
      if rst_n_main = '0' then
        assert v_selected = 0 report "MASTER_RESET_EDGE_WHILE_SELECTED" severity failure;
      end if;
    end if;
  end process proc_pins;

  proc_scoreboard : process (clk_main)
    variable v_pending : boolean := false;
  begin
    if rising_edge(clk_main) then
      if rst_n_main = '0' then
        assert s_cmd_ready = '0' and s_rsp_valid = '0' report "MASTER_HANDSHAKE_IN_RESET" severity failure;
        v_pending := false;
      else
        if s_cmd_valid = '1' and s_cmd_ready = '1' then
          assert not v_pending report "MASTER_DUPLICATE_ACCEPT" severity failure;
          v_pending := true;
        end if;
        if s_rsp_valid = '1' then
          assert v_pending report "MASTER_DUPLICATE_RESPONSE" severity failure;
          assert s_cmd_ready = '0' report "MASTER_READY_DURING_RESPONSE" severity failure;
          assert s_ssel = C_SSEL_IDLE report "MASTER_RESPONSE_WHILE_SELECTED" severity failure;
          if s_rsp_ready = '1' then
            v_pending := false;
          end if;
        end if;
      end if;
    end if;
  end process proc_scoreboard;

  proc_stimulus : process
    procedure p_tick is
    begin
      wait until rising_edge(clk_main);
      wait for 1 ns;
    end procedure p_tick;

    procedure p_offer (device : t_spi_device_index; nbits : t_spi_frame_length; tx : t_frame) is
    begin
      s_device <= device;
      s_nbits <= nbits;
      s_tx <= tx;
      s_cmd_valid <= '1';
    end procedure p_offer;

    procedure p_accept is
    begin
      wait until rising_edge(clk_main);
      assert s_cmd_ready = '1' and s_cmd_valid = '1' and rst_n_main = '1'
        report "MASTER_ACCEPT_MISSING" severity failure;
      -- Change every field in the delta cycle following the acceptance edge.
      s_cmd_valid <= '0';
      s_device <= (s_device + 1) mod (t_spi_device_index'high + 1);
      s_nbits <= 0;
      s_tx <= not s_tx;
      wait for 1 ns;
      assert s_cmd_ready = '0' and s_busy = '1' report "MASTER_ACCEPT_STATE" severity failure;
    end procedure p_accept;

    procedure p_check_idle (cycles : positive) is
      variable v_sck  : std_logic := s_sck;
      variable v_mosi : std_logic := s_mosi;
    begin
      for i in 1 to cycles loop
        p_tick;
        assert s_cmd_ready = '1' and s_busy = '0' and s_rsp_valid = '0'
          report "MASTER_IDLE_STATE" severity failure;
        assert s_ssel = C_SSEL_IDLE and s_sck = v_sck and s_mosi = v_mosi
          report "MASTER_IDLE_PIN_ACTIVITY" severity failure;
      end loop;
    end procedure p_check_idle;

    procedure p_bus_frame (
      device : t_spi_device_index; nbits : positive; tx, rx : t_frame;
      measure : boolean := false
    ) is
      constant C_PROFILE   : natural := f_profile_index(device);
      variable v_select    : std_logic_vector(C_SSEL_IDLE'range) := C_SSEL_IDLE;
      variable v_word_tx   : std_logic_vector(1 to nbits);
      variable v_word_rx   : std_logic_vector(1 to nbits);
      variable v_mosi      : std_logic := s_mosi;
      variable v_select_at : time;
      variable v_first_at  : time;
      variable v_final_at  : time;
      variable v_half_time : time;

      procedure p_selected is
      begin
        assert s_ssel = v_select report "MASTER_SELECT_CONTINUITY" severity failure;
        assert s_busy = '1' and s_cmd_ready = '0' and s_rsp_valid = '0'
          report "MASTER_ACTIVE_STATE" severity failure;
      end procedure p_selected;

      procedure p_edge (cycles : positive; next_sck : std_logic; timing_check : string) is
      begin
        for i in 1 to cycles - 1 loop
          p_tick;
          p_selected;
          assert s_sck = not next_sck report timing_check severity failure;
          assert s_mosi = v_mosi report "MASTER_MOSI_CHANGE_BETWEEN_EDGES" severity failure;
        end loop;
        p_tick;
        p_selected;
        assert s_sck = next_sck report timing_check severity failure;
      end procedure p_edge;
    begin
      -- Convert the two application words into chronological wire sequences.
      if C_MSB(C_PROFILE) = '1' then
        v_word_tx := tx(nbits - 1 downto 0);
        v_word_rx := rx(nbits - 1 downto 0);
      else
        for i in v_word_tx'range loop
          v_word_tx(i) := tx(i - 1);
          v_word_rx(i) := rx(i - 1);
        end loop;
      end if;

      assert s_ssel = C_SSEL_IDLE and s_sck = C_CPOL(C_PROFILE)
        report "MASTER_MODE_DISPATCH_IDLE" severity failure;
      s_miso <= not v_word_rx(1);
      p_tick;
      v_select(device) := not C_SSEL_IDLE(device);
      assert s_ssel = v_select report "MASTER_DEVICE_SELECTION" severity failure;
      assert s_sck = C_CPOL(C_PROFILE) and s_sck'last_event >= C_CLK_PERIOD
        report "MASTER_MODE_SETTLE" severity failure;
      v_select_at := now;

      if C_CPHA(C_PROFILE) = '0' then
        v_mosi := v_word_tx(1);
        assert s_mosi = v_mosi report "MASTER_CPHA0_PRELOAD" severity failure;
        s_miso <= v_word_rx(1);
      else
        assert s_mosi = v_mosi report "MASTER_CPHA1_EARLY_LAUNCH" severity failure;
      end if;

      for i in v_word_tx'range loop
        if i = 1 then
          p_edge(C_SETUP(C_PROFILE), not C_CPOL(C_PROFILE), "MASTER_SETUP_TIMING");
          v_first_at := now;
        else
          p_edge(C_HALF(C_PROFILE), not C_CPOL(C_PROFILE), "MASTER_HALF_PERIOD");
        end if;
        if C_CPHA(C_PROFILE) = '1' then
          v_mosi := v_word_tx(i);
          s_miso <= v_word_rx(i);
        else
          s_miso <= not v_word_rx(i);
        end if;
        assert s_mosi = v_word_tx(i) report "MASTER_MOSI_BIT" & integer'image(i) severity failure;
        if C_CPHA(C_PROFILE) = '0' then
          assert s_mosi'last_event > 1 ns report "MASTER_MOSI_CHANGED_ON_CAPTURE" severity failure;
        end if;

        v_half_time := now;
        p_edge(C_HALF(C_PROFILE), C_CPOL(C_PROFILE), "MASTER_HALF_PERIOD");
        v_half_time := now - v_half_time;
        if C_CPHA(C_PROFILE) = '1' then
          assert s_mosi = v_word_tx(i) and s_mosi'last_event > 1 ns
            report "MASTER_MOSI_TRAILING_CAPTURE" severity failure;
          s_miso <= not v_word_rx(i);
        elsif i < nbits then
          v_mosi := v_word_tx(i + 1);
          assert s_mosi = v_mosi report "MASTER_MOSI_CHANGE_BIT" & integer'image(i + 1) severity failure;
          s_miso <= v_word_rx(i + 1);
        end if;
      end loop;

      v_final_at := now;
      for i in 1 to C_HOLD(C_PROFILE) loop
        p_tick;
        assert s_sck = C_CPOL(C_PROFILE) and s_sck'last_event > 1 ns
          report "MASTER_EXTRA_SCK_EDGE" severity failure;
        assert s_mosi = v_mosi report "MASTER_MOSI_AFTER_FRAME" severity failure;
        if i < C_HOLD(C_PROFILE) then
          assert s_ssel = v_select report "MASTER_HOLD_TIMING" severity failure;
        end if;
      end loop;
      assert s_ssel = C_SSEL_IDLE report "MASTER_HOLD_RELEASE" severity failure;
      assert s_rsp_valid = '0' and s_cmd_ready = '0' and s_busy = '1'
        report "MASTER_EARLY_RESPONSE" severity failure;
      if measure then
        report "MASTER_TIMING device" & integer'image(device) & " setup=" & time'image(v_first_at - v_select_at) &
          " half=" & time'image(v_half_time) & " hold=" & time'image(now - v_final_at);
      end if;
    end procedure p_bus_frame;

    procedure p_complete (expected : t_frame; stall : natural) is
      variable v_idle_at : time := now;
      variable v_sck     : std_logic := s_sck;
      variable v_mosi    : std_logic := s_mosi;

      procedure p_check_response (payload_check : string) is
      begin
        assert s_rsp_valid = '1' and s_busy = '1' and s_cmd_ready = '0'
          report "MASTER_RESPONSE_MISSING_OR_UNSTABLE" severity failure;
        assert s_error = '0' and s_rx = expected report payload_check severity failure;
        assert s_ssel = C_SSEL_IDLE and s_sck = v_sck and s_mosi = v_mosi
          report "MASTER_PINS_DURING_RESPONSE" severity failure;
      end procedure p_check_response;
    begin
      p_tick;
      p_check_response("MASTER_RESPONSE_PAYLOAD");
      for i in 1 to stall loop
        p_tick;
        p_check_response("MASTER_BACKPRESSURE_PAYLOAD");
      end loop;

      s_rsp_ready <= '1';
      p_tick;
      s_rsp_ready <= '0';
      assert s_rsp_valid = '0' report "MASTER_RESPONSE_NOT_CONSUMED" severity failure;
      while now - v_idle_at < C_INACTIVE * C_CLK_PERIOD loop
        assert s_cmd_ready = '0' and s_busy = '1' report "MASTER_INACTIVE_TIMING" severity failure;
        assert s_ssel = C_SSEL_IDLE and s_sck = v_sck and s_mosi = v_mosi
          report "MASTER_PINS_DURING_INACTIVE" severity failure;
        p_tick;
        assert s_rsp_valid = '0' report "MASTER_DUPLICATE_RESPONSE" severity failure;
      end loop;
      assert s_cmd_ready = '1' and s_busy = '0' report "MASTER_INACTIVE_EXIT" severity failure;
    end procedure p_complete;

    procedure p_transfer (device : t_spi_device_index; nbits : positive; stall : natural; measure : boolean := false) is
      variable v_rx : t_frame := (others => '0');
    begin
      v_rx(nbits - 1 downto 0) := C_RX(nbits - 1 downto 0);
      p_offer(device, nbits, C_TX(t_frame'range));
      p_accept;
      p_bus_frame(device, nbits, C_TX(t_frame'range), v_rx, measure);
      p_complete(v_rx, stall);
    end procedure p_transfer;

    procedure p_invalid (device : t_spi_device_index; nbits : t_spi_frame_length) is
      variable v_sck  : std_logic;
      variable v_mosi : std_logic;
    begin
      -- C_RX(0) is one. Seed each rejection class independently.
      p_transfer(1, 1, 0);
      v_sck := s_sck;
      v_mosi := s_mosi;
      p_offer(device, nbits, C_TX(t_frame'range));
      p_accept;
      for i in 0 to 5 loop
        assert s_rsp_valid = '1' and s_error = '1' and
          s_busy = '1' and s_cmd_ready = '0' report "MASTER_INVALID_RESPONSE" severity failure;
        assert s_rx = (t_frame'range => '0')
          report "MASTER_INVALID_RX_NOT_ZERO device=" & integer'image(device) &
            " length=" & integer'image(nbits) severity failure;
        assert s_ssel = C_SSEL_IDLE and s_sck = v_sck and s_mosi = v_mosi
          report "MASTER_INVALID_PIN_ACTIVITY" severity failure;
        p_tick;
      end loop;
      s_rsp_ready <= '1';
      p_tick;
      s_rsp_ready <= '0';
      assert s_rsp_valid = '0' and s_cmd_ready = '1' and s_busy = '0'
        report "MASTER_INVALID_RECOVERY" severity failure;
      assert s_ssel = C_SSEL_IDLE and s_sck = v_sck and s_mosi = v_mosi
        report "MASTER_INVALID_PIN_ACTIVITY" severity failure;
      p_check_idle(1);
    end procedure p_invalid;

    procedure p_reset is
    begin
      -- Both peers attempt a handshake while reset is asserted.
      rst_n_main <= '0';
      s_cmd_valid <= '1';
      s_rsp_ready <= '1';
      p_tick;
      assert s_ssel = C_SSEL_IDLE and s_sck = '0' and s_mosi = '0'
        report "MASTER_RESET_PINS" severity failure;
      assert s_rsp_valid = '0' and s_error = '0' and s_rx = (t_frame'range => '0') and
        s_busy = '0' and s_cmd_ready = '0' report "MASTER_RESET_STATUS" severity failure;
      s_cmd_valid <= '0';
      s_rsp_ready <= '0';
      rst_n_main <= '1';
      p_check_idle(2);
    end procedure p_reset;

    procedure p_abort (
      offset : natural; stage : string; selected, response, ready : std_logic
    ) is
      variable v_select : std_logic_vector(C_SSEL_IDLE'range) := C_SSEL_IDLE;
    begin
      p_offer(1, 9, C_TX(t_frame'range));
      p_accept;
      s_rsp_ready <= ready;
      for i in 1 to offset loop
        p_tick;
      end loop;
      if selected = '1' then
        v_select(1) := not C_SSEL_IDLE(1);
      end if;
      assert s_ssel = v_select and s_busy = '1' and s_rsp_valid = response
        report "MASTER_RESET_TEST_STAGE " & stage severity failure;
      p_reset;
      p_transfer(0, 1, 0);
    end procedure p_abort;

    variable v_first_rx   : t_frame := (0 => '1', others => '0');
    variable v_second_rx  : t_frame := (others => '0');
    variable v_release_at : time;
    variable v_stall      : natural;
    variable v_ready_gap  : positive;
  begin
    p_reset;
    if g_max_devices then
      p_transfer(0, 64, 0, true);
      p_transfer(254, 65, 1, true);
      p_transfer(255, 128, 2, true);
      p_transfer(254, 1, 0);
      p_transfer(255, 8, 0);
      p_reset;
      p_transfer(0, 9, 0);
      report "PASS: SPI master 256-device pin-level contract";
      std.env.finish;
      wait;
    end if;

    for i in C_DEVICES'range loop
      -- Use 0x96 at both wire orders when the instantiated width allows it.
      if g_capacity >= 8 then
        p_transfer(i, 8, 0, true);
      else
        p_transfer(i, 1, 0, true);
      end if;
    end loop;
    for i in C_LENGTHS'range loop
      if C_LENGTHS(i) <= g_capacity then
        p_transfer(i mod C_DEVICES'length, C_LENGTHS(i), i mod 5);
      end if;
    end loop;

    -- Queue a command on the first unavailable cycle and hold it through
    -- backpressure and inactive time. Run once with each condition ending last.
    for i in 0 to 1 loop
      p_offer(0, 1, C_TX(t_frame'range));
      p_accept;
      p_offer(1, 1, not C_TX(t_frame'range));
      p_bus_frame(0, 1, C_TX(t_frame'range), v_first_rx);
      v_release_at := now;
      v_stall := i * 20;
      v_ready_gap := C_INACTIVE;
      if 2 + v_stall > C_INACTIVE then
        v_ready_gap := 2 + v_stall;
      end if;
      p_complete(v_first_rx, v_stall);
      p_accept;
      p_bus_frame(1, 1, not C_TX(t_frame'range), v_second_rx);
      assert now - v_release_at =
        (v_ready_gap + 2 + C_SETUP(1) + C_HALF(1) + C_HOLD(1)) * C_CLK_PERIOD
        report "MASTER_BACK_TO_BACK_TIMING" severity failure;
      report "MASTER_TIMING queued device select gap=" & time'image(
        now - v_release_at - (C_SETUP(1) + C_HALF(1) + C_HOLD(1)) * C_CLK_PERIOD);
      p_complete(v_second_rx, 2);
    end loop;

    p_invalid(8, 1);
    p_invalid(255, 1);
    p_invalid(0, 0);
    if g_capacity < t_spi_frame_length'high then
      p_invalid(0, g_capacity + 1);
      if g_capacity + 1 < t_spi_frame_length'high then
        p_invalid(0, t_spi_frame_length'high);
      end if;
    end if;
    p_transfer(2, 1, 1);

    if g_capacity >= 9 then
      p_reset;
      -- Device 1 asserts at +1, clocks at +4,+6,...,+38, releases at
      -- +42, publishes at +43, and consumes at +44 if READY is high.
      p_abort(0,  "mode setup",            '0', '0', '0');
      p_abort(2,  "ssel setup",            '1', '0', '0');
      p_abort(4,  "early transfer",        '1', '0', '0');
      p_abort(17, "mid-transfer",          '1', '0', '0');
      p_abort(36, "final bit",             '1', '0', '0');
      p_abort(39, "ssel hold",             '1', '0', '0');
      p_abort(43, "response pending",      '0', '1', '1');
      p_abort(47, "response backpressure", '0', '1', '0');
      p_abort(45, "inactive interval",     '0', '0', '1');
    end if;

    p_check_idle(3);
    report "PASS: SPI master pin-level contract";
    std.env.finish;
  end process proc_stimulus;
end architecture a_tb;
