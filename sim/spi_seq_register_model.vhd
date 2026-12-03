--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : spi_seq_register_model
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Independent pin-level models of the fictional ADC and PLL.
--   ADC uses mode 0, active-low select. PLL uses mode 3, active-high select.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spi_seq_register_model is
  generic (g_pll : boolean);
  port (
    rst_n_i    : in  std_logic;
    spi_sck_i  : in  std_logic;
    spi_ssel_i : in  std_logic;
    spi_mosi_i : in  std_logic;
    lock_i     : in  std_logic;
    corrupt_i  : in  std_logic;
    spi_miso_o : out std_logic;
    frames_o   : out natural
  );
end entity spi_seq_register_model;

architecture a_behav of spi_seq_register_model is
  subtype t_adc_word is std_logic_vector(15 downto 0);
  type t_registers is array (0 to 127) of t_adc_word;
  constant C_INITIAL : t_registers := (3 => x"A135", 4 => x"6F82", others => x"0000");
  signal s_miso : std_logic := 'Z';
begin
  spi_miso_o <= s_miso;

  proc_device : process (rst_n_i, spi_ssel_i, spi_sck_i)
    variable v_registers : t_registers := C_INITIAL;
    variable v_frame     : std_logic_vector(0 to 31);
    variable v_status    : std_logic_vector(0 to 5);
    variable v_read_data : t_adc_word;
    variable v_count     : natural := 0;
    variable v_frames    : natural := 0;
    variable v_selected  : boolean := false;
    variable v_reg       : natural;
  begin
    if rst_n_i = '0' then
      v_registers := C_INITIAL;
      v_selected := false;
      v_frames := 0;
      frames_o <= 0;
      s_miso <= 'Z';
    elsif (g_pll and spi_ssel_i = '1') or (not g_pll and spi_ssel_i = '0') then
      if not v_selected then
        v_selected := true;
        v_count := 0;
        v_frame := (others => 'X');
        v_read_data := (others => '0');
        v_status := lock_i & "00101";
        if g_pll then
          assert spi_sck_i = '1' report "PLL selected without mode-3 idle" severity failure;
        else
          assert spi_sck_i = '0' report "ADC selected without mode-0 idle" severity failure;
        end if;
        s_miso <= '1';
      elsif rising_edge(spi_sck_i) then
        assert v_count < v_frame'length report "too many SPI sampling edges" severity failure;
        assert spi_mosi_i = '0' or spi_mosi_i = '1' report "nonbinary selected MOSI" severity failure;
        v_frame(v_count) := spi_mosi_i;
        v_count := v_count + 1;
        if not g_pll and v_count = 8 and v_frame(0) = '1' then
          v_reg := to_integer(unsigned(v_frame(1 to 7)));
          v_read_data := v_registers(v_reg);
          v_read_data(0) := v_read_data(0) xor corrupt_i;
        end if;
      elsif falling_edge(spi_sck_i) then
        if g_pll and v_count >= 7 and v_count < 13 then
          s_miso <= v_status(v_count - 7);
        elsif not g_pll and v_count >= 16 and v_count < 32 then
          s_miso <= v_read_data(31 - v_count);
        else
          s_miso <= '1';
        end if;
      end if;
    elsif v_selected then
      v_selected := false;
      s_miso <= 'Z';
      v_frames := v_frames + 1;
      frames_o <= v_frames;
      if g_pll then
        assert v_count = 13 and v_frame(0 to 12) = "1010110000000" and spi_sck_i = '1'
          report "PLL wire opcode, address, dummy or frame length incorrect" severity failure;
      else
        assert spi_sck_i = '0' report "ADC deselected while SCK active" severity failure;
        v_reg := to_integer(unsigned(v_frame(1 to 7)));
        if v_frame(0) = '0' then
          assert v_count = 24 and ((v_reg = 5 and v_frame(8 to 23) = x"1234") or
                                  (v_reg = 6 and v_frame(8 to 23) = x"3456"))
            report "ADC write wire address, data or frame length incorrect" severity failure;
          v_registers(v_reg) := v_frame(8 to 23);
        else
          assert v_count = 32 and v_reg >= 3 and v_reg <= 6 and v_frame(8 to 31) = x"000000"
            report "ADC read wire address, dummy, or frame length incorrect" severity failure;
        end if;
      end if;
    end if;
  end process proc_device;
end architecture a_behav;
