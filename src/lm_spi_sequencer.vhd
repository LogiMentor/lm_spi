--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_sequencer
-- Library     : -
-- Project     : lm_spi
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Execute a static register program through SPI frame commands.
--   The sequencer and its exclusively connected master share clk_i and the
--   active-low synchronous reset rst_n_i.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.lm_spi_master_pkg.all;
use work.lm_spi_seq_pkg.all;

entity lm_spi_sequencer is
  generic (
    g_clk_freq_hz    : positive range 1 to 2_147_483_647;
    g_max_frame_bits : natural := C_SPI_MAX_FRAME_BITS;
    g_devices        : t_spi_device_array;
    g_program        : t_spi_program
  );
  port (
    clk_i           : in  std_logic;
    rst_n_i         : in  std_logic;

    -- Master command and response.
    cmd_ready_i     : in  std_logic;
    rsp_valid_i     : in  std_logic;
    rsp_data_i      : in  std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_cmd_error_i : in  std_logic;
    result_ready_i  : in  std_logic;

    cmd_valid_o     : out std_logic;
    cmd_device_o    : out t_spi_device_index;
    cmd_nbits_o     : out t_spi_frame_length;
    cmd_data_o      : out std_logic_vector(g_max_frame_bits - 1 downto 0);
    rsp_ready_o     : out std_logic;

    -- Application status and results.
    busy_o           : out std_logic;
    delay_wait_o     : out std_logic;
    cfg_done_o       : out std_logic;
    done_o           : out std_logic;
    error_o          : out std_logic;
    error_code_o     : out t_spi_seq_error;
    error_pc_o       : out t_spi_pc;
    error_expected_o : out t_spi_word;
    error_observed_o : out t_spi_word;

    result_valid_o : out std_logic;
    result_id_o    : out t_spi_result_id;
    result_dev_o   : out t_spi_device_index;
    result_reg_o   : out t_spi_word;
    result_data_o  : out t_spi_word
  );
end entity lm_spi_sequencer;

architecture a_rtl of lm_spi_sequencer is

  function f_is_binary (bits : std_logic_vector) return boolean is
  begin
    return bits = to_x01(bits) and not is_x(bits);
  end function f_is_binary;

  function f_fits (word : t_spi_word; width : natural) return boolean is
  begin
    for i in width to word'high loop
      if word(i) /= '0' then
        return false;
      end if;
    end loop;
    return f_is_binary(word);
  end function f_fits;

  function f_rx_order_supported (instr : t_spi_instruction) return boolean is
  begin
    return instr.rx_bits mod 8 = 0 or instr.rx_order = rx_field_msb_first or instr.rx_order = rx_field_lsb_first;
  end function f_rx_order_supported;

  function f_validate (
    program : t_spi_program; devices : t_spi_device_array; capacity : natural
  ) return t_spi_program is
    variable v_cfg_seen : boolean := false;
    variable v_in_loop  : boolean := false;
    variable v_terminal : boolean := false;
    variable v_loop_pc  : natural := 0;
    variable v_instr    : t_spi_instruction;
  begin
    assert capacity >= 1 and capacity <= C_SPI_MAX_FRAME_BITS
      report "SPI_SEQ_CONFIG_CAPACITY: g_max_frame_bits must be in 1 to 128" severity failure;
    assert devices'length > 0 and devices'length <= t_spi_device_index'high + 1 and
           devices'ascending and devices'left = 0
      report "SPI_SEQ_CONFIG_DEVICES: g_devices must have 1 to 256 ascending indices starting at 0"
      severity failure;

    if program'length < 2 or program'length > t_spi_pc'high + 1 then
      assert false report "SPI_SEQ_PROGRAM_LENGTH: expected 2 to 256 instructions" severity failure;
      return (0 => f_instruction(op_config_done), 1 => f_instruction(op_end_program));
    elsif not program'ascending or program'left /= 0 then
      assert false report "SPI_SEQ_PROGRAM_INDEX: expected ascending indices starting at 0" severity failure;
      return (0 => f_instruction(op_config_done), 1 => f_instruction(op_end_program));
    end if;

    for pc in program'range loop
      v_instr := program(pc);
      if v_terminal then
        assert false
          report "SPI_SEQ_PROGRAM_TRAILING: instruction after terminal opcode at PC " & natural'image(pc)
          severity failure;
        exit;
      end if;
      case v_instr.opcode is
        when op_write | op_read | op_verify | op_wait_until =>
          assert v_instr.device < devices'length
            report "SPI_SEQ_OPERAND_DEVICE: unknown device at PC " & natural'image(pc) severity failure;
          assert v_instr.frame_bits > 0 and v_instr.frame_bits <= capacity
            report "SPI_SEQ_OPERAND_FRAME: frame length outside capacity at PC " & natural'image(pc)
            severity failure;
          assert f_is_binary(v_instr.tx_frame(v_instr.frame_bits - 1 downto 0))
            report "SPI_SEQ_OPERAND_TX: nonbinary active TX bits at PC " & natural'image(pc) severity failure;
          assert v_instr.tx_frame(v_instr.tx_frame'high downto v_instr.frame_bits) =
                 (v_instr.tx_frame'high downto v_instr.frame_bits => '0')
            report "SPI_SEQ_OPERAND_PADDING: upper TX padding must be zero at PC " & natural'image(pc)
            severity failure;
          assert f_is_binary(v_instr.reg_addr)
            report "SPI_SEQ_OPERAND_REG: nonbinary logical register at PC " & natural'image(pc) severity failure;

          if v_instr.opcode /= op_write then
            assert v_instr.rx_bits > 0 and v_instr.rx_bits <= t_spi_word'length
              report "SPI_SEQ_OPERAND_RX_WIDTH: expected 1 to 32 RX bits at PC " & natural'image(pc)
              severity failure;
            assert v_instr.rx_offset + v_instr.rx_bits <= v_instr.frame_bits
              report "SPI_SEQ_OPERAND_RX_RANGE: RX field outside active frame at PC " & natural'image(pc)
              severity failure;
            assert f_rx_order_supported(v_instr)
              report "SPI_SEQ_OPERAND_RX_ORDER: byte order requires whole bytes at PC " & natural'image(pc)
              severity failure;
          end if;

          if v_instr.opcode = op_verify or v_instr.opcode = op_wait_until then
            assert f_fits(v_instr.value, v_instr.rx_bits)
              report "SPI_SEQ_OPERAND_VALUE: expected value must be binary and fit RX width at PC " & natural'image(pc)
              severity failure;
            assert v_instr.mask /= x"00000000" and f_fits(v_instr.mask, v_instr.rx_bits)
              report "SPI_SEQ_OPERAND_MASK: mask must be nonzero, binary and fit RX width at PC " & natural'image(pc)
              severity failure;
          end if;

          if v_instr.opcode = op_wait_until then
            assert v_instr.poll_ms > 0 and v_instr.timeout_ms > 0
              report "SPI_SEQ_OPERAND_POLL: interval and timeout must be positive at PC " & natural'image(pc)
              severity failure;
          end if;

        when op_delay =>
          assert not v_in_loop
            report "SPI_SEQ_PROGRAM_LOOP_BODY: expected register instruction at PC " & natural'image(pc)
            severity failure;

        when op_config_done =>
          assert not v_cfg_seen
            report "SPI_SEQ_PROGRAM_CFG_REPEAT: duplicate CONFIG_DONE at PC " & natural'image(pc) severity failure;
          v_cfg_seen := true;

        when op_loop_begin =>
          assert v_cfg_seen
            report "SPI_SEQ_PROGRAM_LOOP_BEFORE_CFG: LOOP_BEGIN before CONFIG_DONE at PC " & natural'image(pc)
            severity failure;
          assert not v_in_loop
            report "SPI_SEQ_PROGRAM_LOOP_NESTED: nested LOOP_BEGIN at PC " & natural'image(pc) severity failure;
          v_in_loop := true;
          v_loop_pc := pc;

        when op_loop_end =>
          assert v_in_loop
            report "SPI_SEQ_PROGRAM_LOOP_END: LOOP_END without LOOP_BEGIN at PC " & natural'image(pc)
            severity failure;
          assert pc > v_loop_pc + 1
            report "SPI_SEQ_PROGRAM_LOOP_EMPTY: empty monitoring body at PC " & natural'image(pc) severity failure;
          assert v_instr.loop_ms > 0
            report "SPI_SEQ_OPERAND_LOOP: interval must be positive at PC " & natural'image(pc) severity failure;
          v_terminal := true;

        when op_end_program =>
          assert not v_in_loop
            report "SPI_SEQ_PROGRAM_LOOP_TERMINAL: periodic program must end with LOOP_END at PC " & natural'image(pc)
            severity failure;
          v_terminal := true;
      end case;
    end loop;

    assert v_cfg_seen report "SPI_SEQ_PROGRAM_CFG_MISSING: program requires CONFIG_DONE" severity failure;
    assert v_terminal report "SPI_SEQ_PROGRAM_NO_TERMINAL: program requires END_PROGRAM or LOOP_END" severity failure;
    return program;
  end function f_validate;

  constant C_PROGRAM : t_spi_program := f_validate(g_program, g_devices, g_max_frame_bits);
  subtype t_frame_port is std_logic_vector(g_max_frame_bits - 1 downto 0);

  -- The product uses 31 clock bits and 16 time bits, with room for rounding.
  subtype t_wide_cycles is unsigned(46 downto 0);

  function f_cycles (clock_hz : positive; ms : t_spi_ms) return t_wide_cycles is
    variable v_product : t_wide_cycles;
  begin
    v_product := to_unsigned(clock_hz, 31) * to_unsigned(ms, 16);
    return (v_product + 999) / 1000;
  end function f_cycles;

  function f_timer_bits (program : t_spi_program; clock_hz : positive) return positive is
    variable v_max_ms : t_spi_ms := 0;
    variable v_time   : t_spi_ms;
    variable v_cycles : t_wide_cycles;
  begin
    for pc in program'range loop
      case program(pc).opcode is
        when op_delay =>
          v_time := program(pc).delay_ms;
        when op_wait_until =>
          v_time := program(pc).timeout_ms;
          if program(pc).poll_ms > v_time then
            v_time := program(pc).poll_ms;
          end if;
        when op_loop_end =>
          v_time := program(pc).loop_ms;
        when others =>
          v_time := 0;
      end case;
      if v_time > v_max_ms then
        v_max_ms := v_time;
      end if;
    end loop;
    v_cycles := f_cycles(clock_hz, v_max_ms);
    for i in v_cycles'range loop
      if v_cycles(i) = '1' then
        return i + 1;
      end if;
    end loop;
    return 1;
  end function f_timer_bits;

  constant C_TIMER_BITS : positive := f_timer_bits(C_PROGRAM, g_clk_freq_hz);
  subtype t_cycles is unsigned(C_TIMER_BITS - 1 downto 0);

  -- Each entry is one fixed numerical master RX bit, or -1 for zero.
  type t_rx_route is array (t_spi_word'range) of integer range -1 to C_SPI_MAX_FRAME_BITS - 1;
  type t_rx_routes is array (natural range <>) of t_rx_route;
  type t_rx_words is array (natural range <>) of t_spi_word;

  type t_instruction_setup is record
    opcode         : t_spi_opcode;
    device         : t_spi_device_index;
    frame_bits     : t_spi_frame_length;
    reg_addr       : t_spi_word;
    result_id      : t_spi_result_id;
    value          : t_spi_word;
    mask           : t_spi_word;
    tx_data        : t_frame_port;
    rx_route       : natural range 0 to t_spi_pc'high + 1;
    wait_cycles    : t_cycles;
    timeout_cycles : t_cycles;
  end record t_instruction_setup;
  type t_program_setup is array (natural range <>) of t_instruction_setup;

  type t_setup is record
    instructions : t_program_setup(C_PROGRAM'range);
    routes       : t_rx_routes(0 to C_PROGRAM'length);
    last_route   : natural range 0 to C_PROGRAM'length;
    loop_start   : t_spi_pc;
    loop_cycles  : t_cycles;
  end record t_setup;

  function f_rx_route (instr : t_spi_instruction; msb_first : boolean) return t_rx_route is
    variable v_route : t_rx_route := (others => -1);
    variable v_wire  : natural;
    variable v_dest  : natural;
  begin
    for i in 0 to instr.rx_bits - 1 loop
      v_wire := instr.rx_offset + i;
      case instr.rx_order is
        when rx_field_msb_first =>
          v_dest := instr.rx_bits - 1 - i;
        when rx_field_lsb_first =>
          v_dest := i;
        when rx_little_endian_bytes_msb_first =>
          v_dest := 8 * (i / 8) + 7 - (i mod 8);
        when rx_big_endian_bytes_lsb_first =>
          v_dest := instr.rx_bits - 8 - 8 * (i / 8) + (i mod 8);
      end case;
      if msb_first then
        v_route(v_dest) := instr.frame_bits - 1 - v_wire;
      else
        v_route(v_dest) := v_wire;
      end if;
    end loop;
    return v_route;
  end function f_rx_route;

  -- f_setup runs at elaboration. Its architecture-local constraints and
  -- constants specialize the instruction data for this instance's program.
  -- These declarations are static and free of runtime signal and mutable
  -- state dependencies. Using them here avoids duplicating type and width
  -- information in the function's arguments.
  function f_setup (
    program : t_spi_program; devices : t_spi_device_array; clock_hz : positive
  ) return t_setup is
    constant C_INDEXED : t_spi_device_array(0 to devices'length - 1) := devices;
    variable v_setup : t_setup := (
      instructions => (others => (
        opcode => op_end_program, device => 0, frame_bits => 0, reg_addr => (others => '0'),
        result_id => 0, value => (others => '0'), mask => (others => '0'),
        tx_data => (others => '0'), rx_route => 0, wait_cycles => (others => '0'), timeout_cycles => (others => '0')
      )),
      routes => (others => (others => -1)), last_route => 0,
      loop_start => 0, loop_cycles => (others => '0')
    );
    variable v_instr : t_spi_instruction;
    variable v_route : t_rx_route;
    variable v_index : natural;
    variable v_msb   : boolean;
  begin
    for pc in program'range loop
      v_instr := program(pc);
      v_setup.instructions(pc).opcode := v_instr.opcode;
      case v_instr.opcode is
        when op_write | op_read | op_verify | op_wait_until =>
          v_setup.instructions(pc).device := v_instr.device;
          v_setup.instructions(pc).frame_bits := v_instr.frame_bits;
          if v_instr.opcode = op_read then
            v_setup.instructions(pc).reg_addr := v_instr.reg_addr;
            v_setup.instructions(pc).result_id := v_instr.result_id;
          elsif v_instr.opcode = op_verify or v_instr.opcode = op_wait_until then
            v_setup.instructions(pc).value := v_instr.value;
            v_setup.instructions(pc).mask := v_instr.mask;
          end if;
          if v_instr.device < C_INDEXED'length and v_instr.frame_bits <= t_frame_port'length then
            v_msb := C_INDEXED(v_instr.device).msb_first;
            for i in 0 to v_instr.frame_bits - 1 loop
              if v_msb then
                v_setup.instructions(pc).tx_data(i) := v_instr.tx_frame(i);
              else
                v_setup.instructions(pc).tx_data(i) := v_instr.tx_frame(v_instr.frame_bits - 1 - i);
              end if;
            end loop;
            if v_instr.opcode /= op_write and v_instr.rx_bits <= t_spi_word'length and
               v_instr.rx_offset + v_instr.rx_bits <= v_instr.frame_bits and f_rx_order_supported(v_instr) then
              v_route := f_rx_route(v_instr, v_msb);
              v_index := 1;
              while v_index <= v_setup.last_route loop
                exit when v_route = v_setup.routes(v_index);
                v_index := v_index + 1;
              end loop;
              if v_index > v_setup.last_route then
                v_setup.last_route := v_index;
                v_setup.routes(v_index) := v_route;
              end if;
              v_setup.instructions(pc).rx_route := v_index;
            end if;
          end if;
          if v_instr.opcode = op_wait_until then
            v_setup.instructions(pc).wait_cycles := resize(f_cycles(clock_hz, v_instr.poll_ms), C_TIMER_BITS);
            v_setup.instructions(pc).timeout_cycles := resize(f_cycles(clock_hz, v_instr.timeout_ms), C_TIMER_BITS);
          end if;

        when op_delay =>
          v_setup.instructions(pc).wait_cycles := resize(f_cycles(clock_hz, v_instr.delay_ms), C_TIMER_BITS);

        when op_loop_begin =>
          if pc < t_spi_pc'high then
            v_setup.loop_start := pc + 1;
          end if;

        when op_loop_end =>
          v_setup.loop_cycles := resize(f_cycles(clock_hz, v_instr.loop_ms), C_TIMER_BITS);

        when others =>
          null;
      end case;
    end loop;
    return v_setup;
  end function f_setup;

  constant C_SETUP : t_setup := f_setup(C_PROGRAM, g_devices, g_clk_freq_hz);
  -- Keep the dynamically indexed ROM separate from the other setup constants.
  constant C_INSTRUCTION_SETUP : t_program_setup(C_PROGRAM'range) := C_SETUP.instructions;

  function f_wire_rx (data : t_frame_port; route : t_rx_route) return t_spi_word is
    variable v_word : t_spi_word := (others => '0');
  begin
    for i in route'range loop
      if route(i) >= 0 then
        v_word(i) := data(route(i));
      end if;
    end loop;
    return v_word;
  end function f_wire_rx;

  type t_state is (
    st_reset, st_execute, st_delay, st_command, st_response, st_read_complete,
    st_poll_delay, st_result, st_loop_delay, st_done, st_error
  );

  signal s_state       : t_state;
  signal s_pc          : natural range C_PROGRAM'range;
  signal s_instr       : t_instruction_setup;
  signal s_rx_words    : t_rx_words(0 to C_SETUP.last_route);
  signal s_rx          : t_spi_word;
  signal s_read_data   : t_spi_word;
  signal s_wait_cycles : t_cycles;
  signal s_deadline    : t_cycles;
  signal s_loop_timer  : t_cycles;

begin

  s_instr <= C_INSTRUCTION_SETUP(s_pc);

  -- A fixed wiring for each distinct RX layout, selected by the instruction ROM.
  gen_rx : for i in s_rx_words'range generate
    s_rx_words(i) <= f_wire_rx(rsp_data_i, C_SETUP.routes(i));
  end generate gen_rx;
  s_rx <= s_rx_words(s_instr.rx_route);

  busy_o <= '0' when s_state = st_reset or s_state = st_done or s_state = st_error else '1';
  delay_wait_o <= '1' when s_state = st_delay or s_state = st_poll_delay or s_state = st_loop_delay else '0';
  done_o <= '1' when s_state = st_done else '0';
  error_o <= '1' when s_state = st_error else '0';

  cmd_valid_o <= '1' when s_state = st_command else '0';
  cmd_device_o <= s_instr.device;
  cmd_nbits_o <= s_instr.frame_bits;
  cmd_data_o <= s_instr.tx_data;
  rsp_ready_o <= '1' when s_state = st_response else '0';

  result_valid_o <= '1' when s_state = st_result else '0';
  result_id_o <= s_instr.result_id when s_state = st_result else 0;
  result_dev_o <= s_instr.device when s_state = st_result else 0;
  result_reg_o <= s_instr.reg_addr when s_state = st_result else (others => '0');
  result_data_o <= s_read_data when s_state = st_result else (others => '0');

  proc_sequencer : process (clk_i)
    procedure p_fail (code : t_spi_seq_error) is
    begin
      error_code_o <= code;
      error_pc_o   <= s_pc;
      s_state      <= st_error;
    end procedure p_fail;

    procedure p_compare_fail (code : t_spi_seq_error; observed : t_spi_word) is
    begin
      p_fail(code);
      error_expected_o <= s_instr.value;
      error_observed_o <= observed;
    end procedure p_compare_fail;

    procedure p_next_instruction is
    begin
      s_pc    <= s_pc + 1;
      s_state <= st_execute;
    end procedure p_next_instruction;

    procedure p_schedule_poll_retry is
    begin
      -- A counter of one expires on this edge. This applies on the
      -- comparison edge too, so a one-clock retry has no extra dispatch cycle.
      if s_deadline <= 1 then
        p_compare_fail(err_poll_timeout, s_read_data);
      elsif s_wait_cycles <= 1 then
        s_state <= st_command;
      else
        s_state <= st_poll_delay;
      end if;
    end procedure p_schedule_poll_retry;

    procedure p_start_pass is
    begin
      s_loop_timer <= C_SETUP.loop_cycles;
      s_pc         <= C_SETUP.loop_start;
      s_state      <= st_execute;
    end procedure p_start_pass;

  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_state          <= st_reset;
        s_pc             <= 0;
        s_read_data      <= (others => '0');
        s_wait_cycles    <= (others => '0');
        s_deadline       <= (others => '0');
        s_loop_timer     <= (others => '0');
        cfg_done_o       <= '0';
        error_code_o     <= err_none;
        error_pc_o       <= 0;
        error_expected_o <= (others => '0');
        error_observed_o <= (others => '0');
      else
        if s_wait_cycles /= 0 then
          s_wait_cycles <= s_wait_cycles - 1;
        end if;
        if s_deadline /= 0 then
          s_deadline <= s_deadline - 1;
        end if;
        if s_loop_timer /= 0 then
          s_loop_timer <= s_loop_timer - 1;
        end if;

        case s_state is
          when st_reset =>
            s_state <= st_execute;

          when st_execute =>
            case s_instr.opcode is
              when op_write | op_read | op_verify | op_wait_until =>
                s_read_data <= (others => '0');
                if s_instr.opcode = op_wait_until then
                  s_deadline <= s_instr.timeout_cycles;
                end if;
                s_state <= st_command;

              when op_delay =>
                if s_instr.wait_cycles = 0 then
                  p_next_instruction;
                else
                  s_wait_cycles <= s_instr.wait_cycles;
                  s_state       <= st_delay;
                end if;

              when op_config_done =>
                cfg_done_o <= '1';
                p_next_instruction;

              when op_loop_begin =>
                p_start_pass;

              when op_loop_end =>
                if s_loop_timer <= 1 then
                  p_start_pass;
                else
                  s_state <= st_loop_delay;
                end if;

              when op_end_program =>
                s_state <= st_done;
            end case;

          when st_delay =>
            if s_wait_cycles <= 1 then
              p_next_instruction;
            end if;

          when st_command =>
            if cmd_ready_i = '1' then
              s_state <= st_response;
            end if;

          when st_response =>
            if rsp_valid_i = '1' then
              if rsp_cmd_error_i = '1' then
                p_fail(err_master_command);
              elsif s_instr.opcode = op_write then
                p_next_instruction;
              else
                s_read_data <= s_rx;
                -- Classify lateness on the response handshake, before comparison.
                if s_instr.opcode = op_wait_until and s_deadline <= 1 then
                  p_compare_fail(err_poll_timeout, s_rx);
                else
                  s_wait_cycles <= s_instr.wait_cycles;
                  s_state       <= st_read_complete;
                end if;
              end if;
            end if;

          when st_read_complete =>
            if s_instr.opcode = op_read then
              s_state <= st_result;
            elsif (s_read_data and s_instr.mask) = (s_instr.value and s_instr.mask) then
              s_deadline <= (others => '0');
              p_next_instruction;
            elsif s_instr.opcode = op_verify then
              p_compare_fail(err_verify, s_read_data);
            else
              p_schedule_poll_retry;
            end if;

          when st_poll_delay =>
            p_schedule_poll_retry;

          when st_result =>
            if result_ready_i = '1' then
              p_next_instruction;
            end if;

          when st_loop_delay =>
            if s_loop_timer <= 1 then
              p_start_pass;
            end if;

          when st_done | st_error =>
            null;
        end case;
      end if;
    end if;
  end process proc_sequencer;

end architecture a_rtl;
