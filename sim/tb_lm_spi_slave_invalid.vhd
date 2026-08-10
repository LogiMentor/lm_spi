--=============================================================================
-- Copyright 2024-2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_slave_invalid
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description:
--  Expected-failure harness for invalid lm_spi_slave generic values.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity tb_lm_spi_slave_invalid is
  generic (
    g_test_case : natural := 4
  );
end entity tb_lm_spi_slave_invalid;

architecture a_tb of tb_lm_spi_slave_invalid is

  function f_data_width(test_case : natural) return positive is
  begin
    if test_case = 0 then
      return 7;
    end if;
    return 8;
  end function f_data_width;

  function f_generic_level(
    test_case   : natural;
    invalid_case : natural
  ) return std_logic is
  begin
    if test_case = invalid_case then
      return 'X';
    end if;
    return '0';
  end function f_generic_level;

  constant C_DATA_WIDTH        : positive  := f_data_width(g_test_case);
  constant C_CPOL              : std_logic := f_generic_level(g_test_case, 1);
  constant C_CPHA              : std_logic := f_generic_level(g_test_case, 2);
  constant C_SSEL_ACTIVE_LEVEL : std_logic := f_generic_level(g_test_case, 3);

  signal s_clk : std_logic := '0';

begin

  proc_clock : process
  begin
    s_clk <= '0';
    wait for 5 ns;
    s_clk <= '1';
    wait for 5 ns;
  end process proc_clock;

  inst_dut : entity work.lm_spi_slave
    generic map (
      g_data_width        => C_DATA_WIDTH,
      g_msb_first         => true,
      g_cpol              => C_CPOL,
      g_cpha              => C_CPHA,
      g_ssel_active_level => C_SSEL_ACTIVE_LEVEL
    )
    port map (
      clk_i          => s_clk,
      rst_n_i        => '0',
      spi_ssel_i     => not C_SSEL_ACTIVE_LEVEL,
      spi_sck_i      => '0',
      spi_mosi_i     => '0',
      spi_miso_o     => open,
      tx_data_i      => (others => '0'),
      tx_valid_i     => '0',
      tx_ready_o     => open,
      tx_underflow_o => open,
      rx_data_o      => open,
      rx_valid_o     => open
    );

  proc_stimulus : process
  begin
    assert g_test_case <= 3
      report "tb_lm_spi_slave_invalid: unsupported test case"
      severity failure;

    if g_test_case <= 3 then
      wait for 100 ns;
      assert false
        report "tb_lm_spi_slave_invalid: expected DUT failure was not raised"
        severity failure;
    end if;

    wait;
  end process proc_stimulus;

end architecture a_tb;
