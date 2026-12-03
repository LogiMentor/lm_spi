--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_master_invalid
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Elaborate one unsupported master configuration per run.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

entity tb_lm_spi_master_invalid is
  generic (g_test_case : natural range 0 to 13 := 13);
end entity tb_lm_spi_master_invalid;

architecture a_tb of tb_lm_spi_master_invalid is
  constant C_DEVICE : t_spi_device_config := f_device_config(spi_freq_hz => 1_000_000);
  constant C_EMPTY : t_spi_device_array(1 to 0) := (others => C_DEVICE);
  constant C_NOT_ZERO : t_spi_device_array(1 to 1) := (others => C_DEVICE);
  constant C_DESCENDING : t_spi_device_array(1 downto 0) := (others => C_DEVICE);
  constant C_TOO_MANY : t_spi_device_array(0 to 256) := (others => C_DEVICE);

  function f_devices (test_case : natural) return t_spi_device_array is
    variable v_device : t_spi_device_config := C_DEVICE;
  begin
    case test_case is
      when 0 => return C_EMPTY;
      when 1 => return C_NOT_ZERO;
      when 2 => return C_DESCENDING;
      when 3 => return C_TOO_MANY;
      when 4 => v_device.cpol := 'X';
      when 5 => v_device.cpha := 'Z';
      when 6 => v_device.ssel_active_level := 'H';
      when 7 => v_device.spi_freq_hz := positive'high;
      when 8 => v_device.cs_setup_ns := 2_147_483_647;
      when 11 => v_device.spi_freq_hz := 16_666_667;
      when 12 => v_device.spi_freq_hz := 50_000_001;
      when others => null;
    end case;
    return (0 => v_device);
  end function f_devices;

  function f_case_value (actual_case, test_case, special_value, default_value : natural) return natural is
  begin
    if actual_case = test_case then
      return special_value;
    end if;
    return default_value;
  end function f_case_value;

  constant C_DEVICES : t_spi_device_array := f_devices(g_test_case);
  constant C_CLK_HZ : positive := f_case_value(g_test_case, 8, 2_147_483_647,
    f_case_value(g_test_case, 11, 33_333_333, 100_000_000));
  constant C_CAPACITY : natural := f_case_value(g_test_case, 9, 129, f_case_value(g_test_case, 10, 0, 32));
begin
  inst_master : entity work.lm_spi_master
    generic map (g_clk_freq_hz => C_CLK_HZ, g_max_frame_bits => C_CAPACITY, g_devices => C_DEVICES)
    port map (
      clk_i => '0', rst_n_i => '0',
      cmd_valid_i => '0', cmd_ready_o => open, cmd_device_i => 0,
      cmd_nbits_i => 0, cmd_data_i => (others => '0'),
      rsp_valid_o => open, rsp_ready_i => '0', rsp_data_o => open, rsp_cmd_error_o => open,
      busy_o => open, spi_sck_o => open, spi_mosi_o => open, spi_miso_i => '0', spi_ssel_o => open
    );

  proc_unexpected_accept : process
  begin
    wait for 1 ns;
    assert false report "MASTER_INVALID_TB_CONFIG_ACCEPTED" severity failure;
  end process proc_unexpected_accept;
end architecture a_tb;
