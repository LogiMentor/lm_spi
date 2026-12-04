--=============================================================================
-- Module Name : tb_lm_spi_generated_frames
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Literal chronological wire fixtures with mode 0, 1, and 2 peripherals.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;
use work.board_config_pkg.all;

entity tb_lm_spi_generated_frames is
  generic (
    g_case     : natural range 0 to 2 := 0;
    g_spi_mode : natural range 0 to 2 := 0
  );
end entity tb_lm_spi_generated_frames;

architecture a_tb of tb_lm_spi_generated_frames is
  constant C_PERIOD : time := 1 sec / C_CLK_FREQ_HZ;
  -- The peripheral expects the mode selected by the test case, independently of C_DEVICES.
  constant C_IDLE_BY_MODE : std_logic_vector(0 to 2) := "001";
  constant C_SCK_IDLE : std_logic := C_IDLE_BY_MODE(g_spi_mode);
  constant C_CAPTURE_TRAILING : boolean := g_spi_mode = 1;
  signal clk_sys : std_logic := '0';
  signal rst_n : std_logic := '0';
  signal s_stop : boolean := false;
  signal s_sck, s_mosi : std_logic;
  signal s_miso : std_logic := 'Z';
  signal s_select : std_logic_vector(C_DEVICES'length - 1 downto 0);
  signal s_busy, s_cfg, s_done, s_error, s_result : std_logic;
  signal s_ready : std_logic := '0';
  signal s_dev : t_spi_device_index;
  signal s_id : t_spi_result_id;
  signal s_reg, s_data : t_spi_word;
begin
  clk_sys <= not clk_sys after C_PERIOD / 2 when not s_stop else '0';

  inst_top : entity work.generated_config_top
    port map (
      clk_i => clk_sys, rst_n_i => rst_n,
      spi_miso_i => s_miso, result_ready_i => s_ready,
      spi_sck_o => s_sck, spi_mosi_o => s_mosi, spi_ssel_o => s_select,
      busy_o => s_busy, delay_wait_o => open, cfg_done_o => s_cfg,
      done_o => s_done, error_o => s_error, error_code_o => open, error_pc_o => open,
      error_expected_o => open, error_observed_o => open,
      result_valid_o => s_result, result_id_o => s_id, result_dev_o => s_dev,
      result_reg_o => s_reg, result_data_o => s_data
    );

  proc_test : process
    procedure p_tick is
    begin
      wait until rising_edge(clk_sys);
      wait for C_PERIOD / 10;
      assert s_error = '0' report "generated program entered an error state" severity failure;
    end procedure p_tick;

    procedure p_exchange (device : t_spi_device_index; active : std_logic;
                          tx, rx : std_logic_vector) is
      alias chronological_tx : std_logic_vector(0 to tx'length - 1) is tx;
      alias chronological_rx : std_logic_vector(0 to rx'length - 1) is rx;
      variable v_idle : std_logic_vector(s_select'range) := (others => '1');
      variable v_selected : std_logic_vector(s_select'range);
    begin
      assert tx'length = rx'length severity failure;
      v_idle(device) := not active;
      v_selected := v_idle;
      v_selected(device) := active;
      wait on s_select;
      assert s_select = v_selected report "wrong selected device or select polarity" severity failure;
      assert s_sck = C_SCK_IDLE
        report "wrong SCK idle for SPI mode" & integer'image(g_spi_mode) severity failure;
      for bit_index in chronological_tx'range loop
        if not C_CAPTURE_TRAILING then
          -- The first bit launches with select, and later bits launch on the trailing edge.
          assert s_mosi = chronological_tx(bit_index)
            report "wrong chronological MOSI at launch, bit " & integer'image(bit_index) severity failure;
          s_miso <= chronological_rx(bit_index);
        end if;
        wait on s_sck, s_select, s_mosi;
        assert s_sck'event and s_sck = not C_SCK_IDLE and s_select = v_selected
          report "wrong leading edge, off-edge MOSI launch, or short frame" severity failure;
        if C_CAPTURE_TRAILING then
          assert s_mosi = chronological_tx(bit_index)
            report "wrong chronological MOSI at launch, bit " & integer'image(bit_index) severity failure;
          s_miso <= chronological_rx(bit_index);
        else
          assert not s_mosi'event and s_mosi = chronological_tx(bit_index)
            report "wrong chronological MOSI at capture, bit " & integer'image(bit_index) severity failure;
        end if;
        wait on s_sck, s_select, s_mosi;
        assert s_sck'event and s_sck = C_SCK_IDLE and s_select = v_selected
          report "wrong trailing edge, off-edge MOSI launch, or short frame" severity failure;
        if C_CAPTURE_TRAILING then
          assert not s_mosi'event and s_mosi = chronological_tx(bit_index)
            report "wrong chronological MOSI at capture, bit " & integer'image(bit_index) severity failure;
        end if;
      end loop;
      wait on s_sck, s_select, s_mosi;
      assert s_select = v_idle and s_sck = C_SCK_IDLE and not s_sck'event and not s_mosi'event
        report "extra bit or incorrect deselect" severity failure;
      s_miso <= 'Z';
    end procedure p_exchange;

    procedure p_result (device : t_spi_device_index; id : t_spi_result_id; reg_addr, data : t_spi_word) is
    begin
      while s_result /= '1' loop
        p_tick;
      end loop;
      assert s_dev = device and s_id = id and s_reg = reg_addr and s_data = data and s_miso = 'Z'
        report "wrong normalized result, ID, or register" severity failure;
      s_ready <= '1';
      p_tick;
      s_ready <= '0';
      assert s_result = '0' report "result was not consumed" severity failure;
    end procedure p_result;

    constant C_WIDE_TX : std_logic_vector(0 to 127) := x"9601234589ABCDEF123456789B000000";
    constant C_WIDE_RX : std_logic_vector(0 to 127) := "10101" & x"89ABCDEF" & (0 to 90 => '0');
    variable v_boundary_start : time;
  begin
    p_tick;
    p_tick;
    rst_n <= '1';
    case g_case is
      when 0 =>
        assert C_FRAME_BITS = 32 and C_DEVICES'length = 1 severity failure;
        -- Split 12-bit address and reordered 16-bit value slices crossing the byte boundary.
        p_exchange(0, '1', x"A8BC8246", x"FFFFFFFF");
        -- Four encodings of the same word at offset 3, with unrelated leading/trailing bits.
        p_exchange(0, '1', x"960001", "101" & x"1234" & "01101");
        p_result(0, 20, x"00000100", x"00001234");
        p_exchange(0, '1', x"960002", "101" & x"2C48" & "01101");
        p_result(0, 21, x"00000101", x"00001234");
        p_exchange(0, '1', x"960003", "101" & x"3412" & "01101");
        p_result(0, 22, x"00000102", x"00001234");
        p_exchange(0, '1', x"960004", "101" & x"482C" & "01101");
        p_result(0, 23, x"00000103", x"00001234");
        p_exchange(0, '1', "0010000000111", "1010101011" & "110");
        p_result(0, 24, x"00000203", x"00000003");
        p_exchange(0, '1', "1", "1");
        p_result(0, 25, x"00000000", x"00000001");
      when 1 =>
        assert C_FRAME_BITS = 8 and C_PROGRAM'length = 256 and C_PROGRAM(255).opcode = op_end_program
          severity failure;
        v_boundary_start := now;
        p_exchange(0, '0', x"43", x"A5");
        assert now - v_boundary_start > 252 * C_PERIOD report "high-PC read executed too early" severity failure;
        p_result(0, 253, x"00000043", x"000000A5");
        p_exchange(0, '0', x"96", x"E1");
        p_result(0, 254, x"00000096", x"000000E1");
      when 2 =>
        assert C_FRAME_BITS = 128 and C_DEVICES'length = 256 severity failure;
        p_exchange(255, '0', C_WIDE_TX, C_WIDE_RX);
        p_result(255, 255, x"0000009B", x"89ABCDEF");
    end case;
    while s_done /= '1' loop
      p_tick;
    end loop;
    for hold in 1 to 5 loop
      assert s_cfg = '1' and s_busy = '0' and s_done = '1' and s_result = '0' and s_miso = 'Z'
        report "wrong finite completion state" severity failure;
      p_tick;
    end loop;
    report "JSON-generated SPI frame self-check passed";
    s_stop <= true;
    wait;
  end process proc_test;
end architecture a_tb;
