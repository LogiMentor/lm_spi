--=============================================================================
-- Module Name : lm_spi_seq_pkg
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description:
--  Static instruction and diagnostic types for the SPI sequencer.
-------------------------------------------------------------------------------
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--=============================================================================

library ieee;
use ieee.std_logic_1164.all;

use work.lm_spi_master_pkg.all;

package lm_spi_seq_pkg is

  type t_spi_opcode is (
    op_write, op_read, op_verify, op_delay, op_wait_until,
    op_config_done, op_loop_begin, op_loop_end, op_end_program
  );

  subtype t_spi_word is std_logic_vector(31 downto 0);
  subtype t_spi_frame is std_logic_vector(C_SPI_MAX_FRAME_BITS - 1 downto 0);
  subtype t_spi_frame_offset is natural range 0 to C_SPI_MAX_FRAME_BITS;
  -- Allow invalid descriptors to receive a PC-specific elaboration diagnostic.
  subtype t_spi_data_length is natural range 0 to C_SPI_MAX_FRAME_BITS;
  subtype t_spi_ms is natural range 0 to 65_535;
  subtype t_spi_result_id is natural range 0 to 255;
  subtype t_spi_pc is natural range 0 to 255;

  type t_spi_rx_order is (
    rx_field_msb_first,
    rx_field_lsb_first,
    rx_little_endian_bytes_msb_first,
    rx_big_endian_bytes_lsb_first
  );

  type t_spi_instruction is record
    opcode     : t_spi_opcode;
    device     : t_spi_device_index;
    reg_addr   : t_spi_word;
    tx_frame   : t_spi_frame;
    frame_bits : t_spi_frame_length;
    rx_offset  : t_spi_frame_offset;
    rx_bits    : t_spi_data_length;
    rx_order   : t_spi_rx_order;
    value      : t_spi_word;
    mask       : t_spi_word;
    delay_ms   : t_spi_ms;
    poll_ms    : t_spi_ms;
    timeout_ms : t_spi_ms;
    result_id  : t_spi_result_id;
    loop_ms    : t_spi_ms;
  end record t_spi_instruction;

  type t_spi_program is array (natural range <>) of t_spi_instruction;
  type t_spi_seq_error is (err_none, err_master_command, err_verify, err_poll_timeout);

  -- Interpret the vector left-to-right in wire order, regardless of direction.
  function f_frame (bits : std_logic_vector) return t_spi_frame;

  function f_instruction (
    opcode     : t_spi_opcode;
    device     : t_spi_device_index  := 0;
    reg_addr   : t_spi_word          := x"00000000";
    tx_frame   : t_spi_frame         := (others => '0');
    frame_bits : t_spi_frame_length  := 0;
    rx_offset  : t_spi_frame_offset  := 0;
    rx_bits    : t_spi_data_length   := 0;
    rx_order   : t_spi_rx_order      := rx_field_msb_first;
    value      : t_spi_word          := x"00000000";
    mask       : t_spi_word          := x"00000000";
    delay_ms   : t_spi_ms            := 0;
    poll_ms    : t_spi_ms            := 0;
    timeout_ms : t_spi_ms            := 0;
    result_id  : t_spi_result_id     := 0;
    loop_ms    : t_spi_ms            := 0
  ) return t_spi_instruction;

end package lm_spi_seq_pkg;

package body lm_spi_seq_pkg is

  function f_frame (bits : std_logic_vector) return t_spi_frame is
    variable v_frame : t_spi_frame := (others => '0');
  begin
    if bits'length = 0 or bits'length > v_frame'length then
      assert false report "SPI_SEQ_FRAME_LITERAL_LENGTH: f_frame requires 1 to 128 bits" severity failure;
      return v_frame;
    end if;
    if bits /= to_x01(bits) or is_x(bits) then
      assert false report "SPI_SEQ_FRAME_LITERAL_BINARY: f_frame requires binary bits" severity failure;
      return v_frame;
    end if;
    v_frame(bits'length - 1 downto 0) := bits;
    return v_frame;
  end function f_frame;

  function f_instruction (
    opcode     : t_spi_opcode;
    device     : t_spi_device_index  := 0;
    reg_addr   : t_spi_word          := x"00000000";
    tx_frame   : t_spi_frame         := (others => '0');
    frame_bits : t_spi_frame_length  := 0;
    rx_offset  : t_spi_frame_offset  := 0;
    rx_bits    : t_spi_data_length   := 0;
    rx_order   : t_spi_rx_order      := rx_field_msb_first;
    value      : t_spi_word          := x"00000000";
    mask       : t_spi_word          := x"00000000";
    delay_ms   : t_spi_ms            := 0;
    poll_ms    : t_spi_ms            := 0;
    timeout_ms : t_spi_ms            := 0;
    result_id  : t_spi_result_id     := 0;
    loop_ms    : t_spi_ms            := 0
  ) return t_spi_instruction is
  begin
    return (
      opcode => opcode, device => device, reg_addr => reg_addr,
      tx_frame => tx_frame, frame_bits => frame_bits,
      rx_offset => rx_offset, rx_bits => rx_bits, rx_order => rx_order,
      value => value, mask => mask, delay_ms => delay_ms, poll_ms => poll_ms,
      timeout_ms => timeout_ms, result_id => result_id, loop_ms => loop_ms
    );
  end function f_instruction;

end package body lm_spi_seq_pkg;
