--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_master_pkg
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Public command and static device types for lm_spi_master.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

package lm_spi_master_pkg is
  constant C_SPI_MAX_FRAME_BITS : positive := 128;
  subtype t_spi_device_index is natural range 0 to 255;
  subtype t_spi_frame_length is natural range 0 to C_SPI_MAX_FRAME_BITS;

  type t_spi_device_config is record
    cpol              : std_logic;
    cpha              : std_logic;
    msb_first         : boolean;
    ssel_active_level : std_logic;
    spi_freq_hz       : positive;
    cs_setup_ns       : natural;
    cs_hold_ns        : natural;
    cs_inactive_ns    : natural;
  end record t_spi_device_config;

  type t_spi_device_array is array (natural range <>) of t_spi_device_config;

  function f_device_config (
    spi_freq_hz       : positive;
    cpol              : std_logic := '0';
    cpha              : std_logic := '0';
    msb_first         : boolean   := true;
    ssel_active_level : std_logic := '0';
    cs_setup_ns       : natural   := 0;
    cs_hold_ns        : natural   := 0;
    cs_inactive_ns    : natural   := 0
  ) return t_spi_device_config;
end package lm_spi_master_pkg;

package body lm_spi_master_pkg is
  function f_device_config (
    spi_freq_hz       : positive;
    cpol              : std_logic := '0';
    cpha              : std_logic := '0';
    msb_first         : boolean   := true;
    ssel_active_level : std_logic := '0';
    cs_setup_ns       : natural   := 0;
    cs_hold_ns        : natural   := 0;
    cs_inactive_ns    : natural   := 0
  ) return t_spi_device_config is
  begin
    return (
      cpol => cpol, cpha => cpha, msb_first => msb_first,
      ssel_active_level => ssel_active_level, spi_freq_hz => spi_freq_hz,
      cs_setup_ns => cs_setup_ns, cs_hold_ns => cs_hold_ns,
      cs_inactive_ns => cs_inactive_ns
    );
  end function f_device_config;
end package body lm_spi_master_pkg;
