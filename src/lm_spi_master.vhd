--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_master
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Multi-device full-duplex SPI master, one frame per command.
--              All state uses clk_i with active-low synchronous reset.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.lm_spi_master_pkg.all;

entity lm_spi_master is
  generic (
    g_clk_freq_hz    : positive;
    g_max_frame_bits : natural := C_SPI_MAX_FRAME_BITS;
    g_devices        : t_spi_device_array
  );
  port (
    -- Rising-edge application clock and active-low synchronous reset
    clk_i           : in  std_logic;
    rst_n_i         : in  std_logic;

    -- One right-aligned frame, accepted when both VALID and READY are high
    cmd_valid_i     : in  std_logic;
    cmd_device_i    : in  t_spi_device_index;
    cmd_nbits_i     : in  t_spi_frame_length;
    cmd_data_i      : in  std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_ready_i     : in  std_logic;
    spi_miso_i      : in  std_logic;

    -- One response per accepted command, held until consumed
    cmd_ready_o     : out std_logic;
    rsp_valid_o     : out std_logic;
    rsp_data_o      : out std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_cmd_error_o : out std_logic;
    busy_o          : out std_logic;

    -- Registered SPI outputs, with one ssel pin per device
    spi_sck_o       : out std_logic;
    spi_mosi_o      : out std_logic;
    spi_ssel_o      : out std_logic_vector(g_devices'length - 1 downto 0)
  );
end entity lm_spi_master;

architecture a_rtl of lm_spi_master is
  constant C_MAX_TIMING_VALUE : positive := 2_147_483_647;
  constant C_NS_PER_SECOND   : positive := 1_000_000_000;

  type t_device_cycles is record
    half_reload  : natural;
    setup_reload : natural;
    hold_reload  : natural;
    inactive     : natural;
  end record t_device_cycles;
  type t_device_cycle_array is array (natural range <>) of t_device_cycles;

  function f_max (a, b : natural) return natural is
  begin
    if a > b then
      return a;
    end if;
    return b;
  end function f_max;

  function f_frame_capacity (capacity : natural) return positive is
  begin
    if capacity = 0 or capacity > C_SPI_MAX_FRAME_BITS then
      assert false report "SPI_MASTER_CONFIG_FRAME: g_max_frame_bits must be in 1 to 128" severity failure;
      return 1;
    end if;
    return capacity;
  end function f_frame_capacity;

  function f_ns_to_cycles (clk_hz : positive; ns : natural) return natural is
    variable v_product : unsigned(63 downto 0);
    variable v_cycles  : unsigned(63 downto 0);
  begin
    assert ns <= C_MAX_TIMING_VALUE
      report "SPI_MASTER_CONFIG_TIMING: timing in ns exceeds the supported range"
      severity failure;
    v_product := to_unsigned(clk_hz, 32) * to_unsigned(ns, 32);
    v_cycles := (v_product + (C_NS_PER_SECOND - 1)) / C_NS_PER_SECOND;
    assert v_cycles <= to_unsigned(C_MAX_TIMING_VALUE, v_cycles'length)
      report "SPI_MASTER_CONFIG_TIMING: timing interval exceeds 2147483647 clk_i cycles"
      severity failure;
    return to_integer(v_cycles);
  end function f_ns_to_cycles;

  function f_device_cycles (clk_hz : positive; devices : t_spi_device_array)
    return t_device_cycle_array is
    constant C_INDEXED : t_spi_device_array(0 to devices'length - 1) := devices;
    variable v_cycles : t_device_cycle_array(C_INDEXED'range);
  begin
    if devices'length = 0 then
      assert false report "SPI_MASTER_CONFIG_EMPTY: g_devices must be nonempty" severity failure;
    elsif not devices'ascending then
      assert false report "SPI_MASTER_CONFIG_DIRECTION: g_devices must be ascending" severity failure;
    elsif devices'left /= 0 then
      assert false report "SPI_MASTER_CONFIG_START: g_devices must start at zero" severity failure;
    end if;
    assert devices'length <= t_spi_device_index'high + 1
      report "SPI_MASTER_CONFIG_COUNT: g_devices supports at most 256 devices" severity failure;
    assert clk_hz <= C_MAX_TIMING_VALUE
      report "SPI_MASTER_CONFIG_TIMING: g_clk_freq_hz exceeds 2147483647 Hz" severity failure;

    for i in C_INDEXED'range loop
      assert C_INDEXED(i).cpol = '0' or C_INDEXED(i).cpol = '1'
        report "SPI_MASTER_CONFIG_CPOL: invalid CPOL for device " & natural'image(i) severity failure;
      assert C_INDEXED(i).cpha = '0' or C_INDEXED(i).cpha = '1'
        report "SPI_MASTER_CONFIG_CPHA: invalid CPHA for device " & natural'image(i) severity failure;
      assert C_INDEXED(i).ssel_active_level = '0' or C_INDEXED(i).ssel_active_level = '1'
        report "SPI_MASTER_CONFIG_SSEL: invalid ssel polarity for device " & natural'image(i) severity failure;

      -- With a zero-ending countdown, reload with the number of cycles minus one.
      -- Check before doubling so even an out-of-range request cannot overflow.
      if C_INDEXED(i).spi_freq_hz > clk_hz / 2 then
        assert false
          report "SPI_MASTER_CONFIG_FREQ: requested SCK exceeds clk_i / 2 for device " & natural'image(i)
          severity failure;
        v_cycles(i).half_reload := 0;
      else
        v_cycles(i).half_reload := (clk_hz - 1) / (2 * C_INDEXED(i).spi_freq_hz);
      end if;
      v_cycles(i).setup_reload := f_max(1, f_ns_to_cycles(clk_hz, C_INDEXED(i).cs_setup_ns)) - 1;
      v_cycles(i).hold_reload := f_max(1, f_ns_to_cycles(clk_hz, C_INDEXED(i).cs_hold_ns)) - 1;
      v_cycles(i).inactive := f_ns_to_cycles(clk_hz, C_INDEXED(i).cs_inactive_ns);
    end loop;
    return v_cycles;
  end function f_device_cycles;

  function f_max_timer (cycles : t_device_cycle_array) return natural is
    variable v_max : natural := 0;
  begin
    for i in cycles'range loop
      v_max := f_max(v_max, f_max(cycles(i).half_reload, f_max(cycles(i).setup_reload, cycles(i).hold_reload)));
    end loop;
    return v_max;
  end function f_max_timer;

  function f_inactive_cycles (cycles : t_device_cycle_array) return natural is
    variable v_max : natural := 0;
  begin
    for i in cycles'range loop
      v_max := f_max(v_max, cycles(i).inactive);
    end loop;
    return v_max;
  end function f_inactive_cycles;

  function f_ssel_idle (devices : t_spi_device_array) return std_logic_vector is
    variable v_levels : std_logic_vector(devices'length - 1 downto 0);
  begin
    for i in devices'range loop
      v_levels(i) := not devices(i).ssel_active_level;
    end loop;
    return v_levels;
  end function f_ssel_idle;

  function f_reset_cpol (devices : t_spi_device_array) return std_logic is
  begin
    if devices'length > 0 then
      return devices(devices'left).cpol;
    end if;
    return '0';
  end function f_reset_cpol;

  -- Width to represent both zero and the maximum, including single-valued counters.
  function f_counter_width (maximum : natural) return positive is
    variable v_remaining : natural := maximum;
    variable v_width     : positive := 1;
  begin
    while v_remaining > 1 loop
      v_remaining := v_remaining / 2;
      v_width := v_width + 1;
    end loop;
    return v_width;
  end function f_counter_width;

  constant C_CAPACITY        : positive := f_frame_capacity(g_max_frame_bits);
  constant C_DEVICES         : t_spi_device_array(0 to g_devices'length - 1) := g_devices;
  constant C_CYCLES          : t_device_cycle_array(C_DEVICES'range) := f_device_cycles(g_clk_freq_hz, g_devices);
  constant C_INACTIVE        : natural := f_inactive_cycles(C_CYCLES);
  constant C_TIMER_WIDTH     : positive := f_counter_width(f_max_timer(C_CYCLES));
  constant C_INACTIVE_WIDTH  : positive := f_counter_width(C_INACTIVE);
  constant C_LENGTH_WIDTH    : positive := f_counter_width(t_spi_frame_length'high);
  constant C_INDEX_WIDTH     : positive := f_counter_width(C_CAPACITY - 1);
  constant C_SSEL_IDLE       : std_logic_vector(spi_ssel_o'range) := f_ssel_idle(C_DEVICES);
  constant C_RESET_CPOL      : std_logic := f_reset_cpol(C_DEVICES);
  subtype t_timer is unsigned(C_TIMER_WIDTH - 1 downto 0);
  type t_profile is record
    cpol         : std_logic;
    cpha         : std_logic;
    msb_first    : boolean;
    half_reload  : t_timer;
    setup_reload : t_timer;
    hold_reload  : t_timer;
  end record t_profile;
  type t_profiles is array (natural range <>) of t_profile;

  function f_profiles (devices : t_spi_device_array; cycles : t_device_cycle_array) return t_profiles is
    variable v_profiles : t_profiles(devices'range);
  begin
    for i in devices'range loop
      v_profiles(i) := (
        cpol => devices(i).cpol, cpha => devices(i).cpha, msb_first => devices(i).msb_first,
        half_reload => to_unsigned(cycles(i).half_reload, t_timer'length),
        setup_reload => to_unsigned(cycles(i).setup_reload, t_timer'length),
        hold_reload => to_unsigned(cycles(i).hold_reload, t_timer'length)
      );
    end loop;
    return v_profiles;
  end function f_profiles;

  -- Pack only the bits required in the run-time lookup.
  constant C_PROFILES        : t_profiles(C_DEVICES'range) := f_profiles(C_DEVICES, C_CYCLES);

  subtype t_bit_index is unsigned(C_INDEX_WIDTH - 1 downto 0);

  type t_state is (st_idle, st_dispatch, st_leading, st_trailing, st_hold,
                   st_publish, st_response, st_inactive);
  signal s_state           : t_state;
  signal s_device          : natural range 0 to g_devices'length - 1;
  signal s_profile_device  : natural range 0 to g_devices'length - 1;
  signal s_profile         : t_profile;
  signal s_timer           : t_timer;
  signal s_inactive        : unsigned(C_INACTIVE_WIDTH - 1 downto 0);
  signal s_bit_index       : t_bit_index;
  signal s_last_bit        : t_bit_index;
  signal s_tx_data         : std_logic_vector(cmd_data_i'range);
  signal s_rx_data         : std_logic_vector(cmd_data_i'range);
  signal s_cmd_error       : std_logic;
  signal s_sck             : std_logic;
  signal s_mosi            : std_logic;
  signal s_ssel            : std_logic_vector(C_SSEL_IDLE'range);

begin
  cmd_ready_o <= '1' when rst_n_i = '1' and s_state = st_idle else '0';
  rsp_valid_o <= '1' when rst_n_i = '1' and s_state = st_response else '0';
  busy_o <= '1' when rst_n_i = '1' and s_state /= st_idle else '0';
  rsp_data_o <= s_rx_data;
  rsp_cmd_error_o <= s_cmd_error;
  spi_sck_o <= s_sck;
  spi_mosi_o <= s_mosi;
  spi_ssel_o <= s_ssel;
  -- Share the lookup between idle command dispatch and the captured device.
  s_profile_device <= cmd_device_i when s_state = st_idle and cmd_device_i < g_devices'length else s_device;
  s_profile <= C_PROFILES(s_profile_device);

  proc_master : process (clk_i)
    variable v_end_index  : t_bit_index;
    variable v_next_index : t_bit_index;
    variable v_mosi_index : t_bit_index;
    variable v_launch     : boolean;
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_state     <= st_idle;
        s_device    <= 0;
        s_timer     <= (others => '0');
        s_inactive  <= (others => '0');
        s_bit_index <= (others => '0');
        s_last_bit  <= (others => '0');
        s_tx_data   <= (others => '0');
        s_rx_data   <= (others => '0');
        s_cmd_error <= '0';
        s_sck       <= C_RESET_CPOL;
        s_mosi      <= '0';
        s_ssel      <= C_SSEL_IDLE;
      else
        v_launch := false;
        v_mosi_index := s_bit_index;
        if s_inactive /= 0 then
          s_inactive <= s_inactive - 1;
        end if;

        case s_state is
          when st_idle =>
            if cmd_valid_i = '1' then
              s_rx_data <= (others => '0');
              if cmd_device_i >= g_devices'length or cmd_nbits_i = 0 or cmd_nbits_i > C_CAPACITY then
                s_cmd_error <= '1';
                s_state <= st_response;
              else
                s_cmd_error <= '0';
                s_device <= cmd_device_i;
                s_tx_data <= cmd_data_i;
                v_end_index := resize(to_unsigned(cmd_nbits_i, C_LENGTH_WIDTH) - 1, C_INDEX_WIDTH);
                if s_profile.msb_first then
                  s_bit_index <= v_end_index;
                  s_last_bit <= (others => '0');
                else
                  s_bit_index <= (others => '0');
                  s_last_bit <= v_end_index;
                end if;
                s_sck <= s_profile.cpol;
                s_state <= st_dispatch;
              end if;
            end if;

          when st_dispatch =>
            -- SCK has been at the new idle polarity for a full clk_i cycle.
            for i in C_DEVICES'range loop
              if i = s_device then
                s_ssel(i) <= C_DEVICES(i).ssel_active_level;
              end if;
            end loop;
            if s_profile.cpha = '0' then
              v_launch := true;
            end if;
            s_timer <= s_profile.setup_reload;
            s_state <= st_leading;

          when st_leading | st_trailing =>
            if s_timer /= 0 then
              s_timer <= s_timer - 1;
            else
              -- MISO is sampled on the clk_i edge that launches the capture
              -- edge at the SCK output. The pin must already be stable here.
              if (s_state = st_leading and s_profile.cpha = '0') or
                 (s_state = st_trailing and s_profile.cpha = '1') then
                for i in s_rx_data'range loop
                  if s_bit_index = i then
                    s_rx_data(i) <= spi_miso_i;
                  end if;
                end loop;
              end if;

              s_timer <= s_profile.half_reload;
              if s_state = st_leading then
                s_sck <= not s_profile.cpol;
                if s_profile.cpha = '1' then
                  v_launch := true;
                end if;
                s_state <= st_trailing;
              else
                s_sck <= s_profile.cpol;
                if s_bit_index = s_last_bit then
                  s_timer <= s_profile.hold_reload;
                  s_state <= st_hold;
                else
                  if s_profile.msb_first then
                    v_next_index := s_bit_index - 1;
                  else
                    v_next_index := s_bit_index + 1;
                  end if;
                  s_bit_index <= v_next_index;
                  if s_profile.cpha = '0' then
                    v_launch := true;
                    v_mosi_index := v_next_index;
                  end if;
                  s_state <= st_leading;
                end if;
              end if;
            end if;

          when st_hold =>
            if s_timer = 0 then
              s_ssel <= C_SSEL_IDLE;
              s_inactive <= to_unsigned(C_INACTIVE, C_INACTIVE_WIDTH);
              s_state <= st_publish;
            else
              s_timer <= s_timer - 1;
            end if;

          when st_publish =>
            s_state <= st_response;

          when st_response =>
            if rsp_ready_i = '1' then
              if s_inactive <= 1 then
                s_state <= st_idle;
              else
                s_state <= st_inactive;
              end if;
            end if;

          when st_inactive =>
            if s_inactive <= 1 then
              s_state <= st_idle;
            end if;
        end case;

        if v_launch then
          s_mosi <= s_tx_data(to_integer(v_mosi_index));
        end if;
      end if;
    end if;
  end process proc_master;
end architecture a_rtl;
