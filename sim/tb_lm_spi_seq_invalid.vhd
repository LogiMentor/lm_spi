--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_seq_invalid
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: One independently diagnosed elaboration failure per case.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity tb_lm_spi_seq_invalid is
  generic (g_case : natural range 0 to 46 := 46);
end entity tb_lm_spi_seq_invalid;

architecture a_tb of tb_lm_spi_seq_invalid is
  constant C_CFG   : t_spi_instruction := f_instruction(op_config_done);
  constant C_END   : t_spi_instruction := f_instruction(op_end_program);
  constant C_LOOP  : t_spi_instruction := f_instruction(op_loop_begin);
  constant C_CLOSE : t_spi_instruction := f_instruction(op_loop_end, loop_ms => 1);
  constant C_DELAY : t_spi_instruction := f_instruction(op_delay);
  constant C_PROFILE : t_spi_device_config := f_device_config(500);

  function f_capacity (test_case : natural) return natural is
  begin
    case test_case is
      when 32 => return 0;
      when 33 => return 129;
      when others => return 64;
    end case;
  end function f_capacity;

  function f_devices (test_case : natural) return t_spi_device_array is
    constant C_EMPTY : t_spi_device_array(1 to 0) := (others => C_PROFILE);
    constant C_SHIFT : t_spi_device_array(1 to 1) := (others => C_PROFILE);
    constant C_DOWN  : t_spi_device_array(1 downto 0) := (others => C_PROFILE);
    constant C_LONG  : t_spi_device_array(0 to 256) := (others => C_PROFILE);
  begin
    case test_case is
      when 34 => return C_EMPTY;
      when 35 => return C_SHIFT;
      when 36 => return C_DOWN;
      when 37 => return C_LONG;
      when others => return (0 => C_PROFILE);
    end case;
  end function f_devices;

  function f_program (test_case : natural) return t_spi_program is
    constant C_EMPTY : t_spi_program(1 to 0) := (others => C_END);
    constant C_SHIFT : t_spi_program(1 to 2) := (C_CFG, C_END);
    constant C_DOWN  : t_spi_program(1 downto 0) := (C_CFG, C_END);
    constant C_LONG  : t_spi_program(0 to 256) := (0 => C_CFG, 256 => C_END, others => C_DELAY);
    constant C_WIDE  : std_logic_vector(128 downto 0) := (others => '0');
    constant C_NULL  : std_logic_vector(0 downto 1) := (others => '0');
    variable v_instr : t_spi_instruction :=
      f_instruction(op_read, tx_frame => f_frame(x"96"), frame_bits => 8, rx_bits => 8,
                    value => x"00000005", mask => x"00000001", poll_ms => 1, timeout_ms => 10);
  begin
    case test_case is
      when 0  => return C_EMPTY;
      when 1  => return (0 => C_END);
      when 2  => return C_SHIFT;
      when 3  => return C_DOWN;
      when 4  => return C_LONG;
      when 5  => v_instr.device := 1;
      when 6  =>
        v_instr.opcode := op_write;
        v_instr.frame_bits := 0;
        v_instr.tx_frame := (others => '0');
      when 7  => v_instr.frame_bits := 65;
      when 8  => v_instr.tx_frame(4) := 'X';
      when 9  => v_instr.tx_frame(127) := '1';
      when 10 => v_instr.rx_bits := 0;
      when 11 => v_instr.frame_bits := 64; v_instr.rx_bits := 33;
      when 12 => v_instr.rx_offset := 128;
      when 13 => v_instr.rx_offset := 3;
      when 14 => v_instr.rx_order := rx_little_endian_bytes_msb_first; v_instr.rx_bits := 7;
      when 15 => v_instr.reg_addr(31) := 'H';
      when 16 => v_instr.opcode := op_verify; v_instr.value(2) := 'X';
      when 17 => v_instr.opcode := op_verify; v_instr.value(8) := '1';
      when 18 => v_instr.opcode := op_verify; v_instr.mask(0) := 'L';
      when 19 => v_instr.opcode := op_verify; v_instr.mask(8) := '1';
      when 20 => v_instr.opcode := op_wait_until; v_instr.mask := (others => '0');
      when 21 => v_instr.opcode := op_wait_until; v_instr.poll_ms := 0;
      when 22 => v_instr.opcode := op_wait_until; v_instr.timeout_ms := 0;
      when 23 => return (C_CFG, C_LOOP, v_instr, f_instruction(op_loop_end));
      when 24 => return (C_LOOP, C_CFG, v_instr, C_CLOSE);
      when 25 => return (C_CFG, C_LOOP, C_LOOP, v_instr, C_CLOSE);
      when 26 => return (C_DELAY, C_CFG, C_CLOSE);
      when 27 => return (C_CFG, C_LOOP, C_CLOSE);
      when 28 => return (C_CFG, C_LOOP, C_DELAY, C_CLOSE);
      when 29 => return (C_CFG, C_LOOP, v_instr, C_END);
      when 30 => return (C_CFG, C_CFG, C_END);
      when 31 => return (C_CFG, C_LOOP, v_instr, C_CLOSE, C_END);
      when 38 => return (C_CFG, C_END, v_instr);
      when 39 => return (C_DELAY, C_END);
      when 40 => return (C_CFG, v_instr);
      when 41 => v_instr.tx_frame := f_frame(C_WIDE);
      when 42 => v_instr.tx_frame := f_frame(C_NULL);
      when 43 => v_instr.tx_frame := f_frame("0000000H");
      when 44 => v_instr.rx_bits := 7; v_instr.rx_order := rx_big_endian_bytes_lsb_first;
      when 45 => v_instr.tx_frame(127) := 'L';
      when others => return (C_CFG, C_END);
    end case;
    return (v_instr, C_CFG, C_END);
  end function f_program;

  constant C_CAPACITY : natural := f_capacity(g_case);
begin
  inst_dut : entity work.lm_spi_sequencer
    generic map (
      g_clk_freq_hz => 1000, g_max_frame_bits => C_CAPACITY,
      g_devices => f_devices(g_case), g_program => f_program(g_case)
    )
    port map (
      clk_i => '0', rst_n_i => '0',
      cmd_valid_o => open, cmd_ready_i => '0', cmd_device_o => open,
      cmd_nbits_o => open, cmd_data_o => open, rsp_valid_i => '0', rsp_ready_o => open,
      rsp_data_i => (others => '0'), rsp_cmd_error_i => '0',
      busy_o => open, delay_wait_o => open, cfg_done_o => open, done_o => open,
      error_o => open, error_code_o => open, error_pc_o => open, error_expected_o => open, error_observed_o => open,
      result_valid_o => open, result_ready_i => '0', result_id_o => open,
      result_dev_o => open, result_reg_o => open, result_data_o => open
    );
end architecture a_tb;
