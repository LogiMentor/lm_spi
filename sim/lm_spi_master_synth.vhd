--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_master_synth
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Concrete profiles for portable GHDL synthesis checks.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity lm_spi_master_synth is
  generic (
    g_device_count   : positive range 1 to 256 := 2;
    g_max_frame_bits : positive := 32
  );
  port (
    clk_i           : in std_logic;
    rst_n_i         : in std_logic;
    cmd_valid_i     : in std_logic;
    cmd_device_i    : in t_spi_device_index;
    cmd_nbits_i     : in t_spi_frame_length;
    cmd_data_i      : in std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_ready_i     : in std_logic;
    spi_miso_i      : in std_logic;
    cmd_ready_o     : out std_logic;
    rsp_valid_o     : out std_logic;
    rsp_data_o      : out std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_cmd_error_o : out std_logic;
    busy_o          : out std_logic;
    spi_sck_o       : out std_logic;
    spi_mosi_o      : out std_logic;
    spi_ssel_o      : out std_logic_vector(g_device_count - 1 downto 0)
  );
end entity lm_spi_master_synth;

architecture a_rtl of lm_spi_master_synth is
  constant C_BASE_DEVICES : t_spi_device_array(0 to 7) := (
    f_device_config(spi_freq_hz => 10_000_000),
    f_device_config(spi_freq_hz => 13_000_000, cpol => '1', cpha => '1', msb_first => false,
                    ssel_active_level => '1', cs_setup_ns => 22, cs_hold_ns => 31, cs_inactive_ns => 160),
    f_device_config(spi_freq_hz => 1_000_000, cpha => '1'),
    f_device_config(spi_freq_hz => 11_000_000, cpol => '1', msb_first => false, cs_setup_ns => 45),
    f_device_config(spi_freq_hz => 6_000_000, msb_first => false, cs_inactive_ns => 200),
    f_device_config(spi_freq_hz => 9_000_000, cpol => '1', cpha => '1', ssel_active_level => '1', cs_hold_ns => 110),
    f_device_config(spi_freq_hz => 30_000_000, cpha => '1', msb_first => false, cs_setup_ns => 86),
    f_device_config(spi_freq_hz => 8_000_000, cpol => '1', ssel_active_level => '1', cs_inactive_ns => 425)
  );

  function f_devices (count : positive; base : t_spi_device_array) return t_spi_device_array is
    variable v_devices : t_spi_device_array(0 to count - 1);
  begin
    for i in v_devices'range loop
      v_devices(i) := base(i mod base'length);
      if i >= base'length then
        -- Exercise the upper index bits in the constant profile lookup.
        v_devices(i).cs_setup_ns := 10 * i;
        v_devices(i).cs_hold_ns := 10 * (count - i);
      end if;
    end loop;
    return v_devices;
  end function f_devices;

  constant C_DEVICES : t_spi_device_array(0 to g_device_count - 1) := f_devices(g_device_count, C_BASE_DEVICES);
begin
  inst_master : entity work.lm_spi_master
    generic map (
      g_clk_freq_hz => 100_000_000,
      g_max_frame_bits => g_max_frame_bits,
      g_devices => C_DEVICES
    )
    port map (
      clk_i => clk_i, rst_n_i => rst_n_i,
      cmd_valid_i => cmd_valid_i, cmd_ready_o => cmd_ready_o, cmd_device_i => cmd_device_i,
      cmd_nbits_i => cmd_nbits_i, cmd_data_i => cmd_data_i,
      rsp_valid_o => rsp_valid_o, rsp_ready_i => rsp_ready_i,
      rsp_data_o => rsp_data_o, rsp_cmd_error_o => rsp_cmd_error_o, busy_o => busy_o,
      spi_sck_o => spi_sck_o, spi_mosi_o => spi_mosi_o, spi_miso_i => spi_miso_i, spi_ssel_o => spi_ssel_o
    );
end architecture a_rtl;
