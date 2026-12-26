--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_slave_first_word
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Acceptance of one TX word at any time around slave select.
--
-- Each case runs three transactions. The first one can end before, at, or
-- after its first-word decision. The previous transaction length, inactive
-- time, select-to-SCK interval, acceptance time, and clock phase vary together.
-- The word must leave exactly once and whole, in the position given by the
-- contract, with one underflow event for every all-zero word.
--
-- With g_short_setup, the second transaction starts SCK too early for a late
-- word. The word is then accepted before selection, after the longer inactive
-- time that the contract requires for this case.
--
-- sim/run_first_word_regression.py adds the g_x_* delay generics to a temporary
-- copy of the slave. They do not exist in the repository RTL.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library std;
use std.env.all;

entity tb_lm_spi_slave_first_word is
  generic (
    g_mode              : natural range 0 to 3 := 0;
    g_msb_first         : boolean              := true;
    g_data_width        : positive             := 8;
    g_ssel_active_level : std_logic            := '0';
    g_sck_half_ps       : positive             := 30_000;
    g_short_setup       : boolean              := false;
    g_cases             : positive             := 500;
    g_seed              : positive             := 1;
    -- Delays, in picoseconds, of the separate readers of each crossing signal.
    g_req_cdc_ps        : natural := 0;
    g_req_data_ps       : natural := 0;
    g_req_miso_ps       : natural := 0;
    g_data_ps           : natural := 0;
    g_data_miso_ps      : natural := 0;
    g_ssel_ps           : natural := 0;
    g_release_ps        : natural := 0;
    g_first_ps          : natural := 0
  );
end entity tb_lm_spi_slave_first_word;

architecture a_tb of tb_lm_spi_slave_first_word is

  function f_level(condition : boolean) return std_logic is
  begin
    if condition then
      return '1';
    end if;
    return '0';
  end function;

  constant C_CPOL       : std_logic := f_level(g_mode >= 2);
  constant C_CPHA       : std_logic := f_level(g_mode mod 2 = 1);
  constant C_TCLK_PS    : positive  := 10_000;
  constant C_TCLK       : time      := C_TCLK_PS * 1 ps;
  constant C_SCK_HALF   : time      := g_sck_half_ps * 1 ps;
  constant C_WORD_EDGES : positive  := 2 * g_data_width;

  -- SCK edge, counted from 1 in each word, that consumes the word.
  constant C_DECISION_EDGE : positive := 2 - (g_mode mod 2);

  -- Budget from the published request to its last reader: one clk_i period or,
  -- with CPHA 0, the complete delay to the controller sample if it is longer.
  -- The 1 ns term is the controller setup, checked as MISO stability.
  function f_request_path_ps return positive is
  begin
    if C_CPHA = '0' then
      return maximum(C_TCLK_PS, maximum(g_req_miso_ps, g_data_miso_ps) + 1_000);
    end if;
    return C_TCLK_PS;
  end function;

  constant C_REQUEST_PATH_PS   : positive := f_request_path_ps;
  constant C_MIN_SETUP_PS      : positive := 3 * C_TCLK_PS + C_REQUEST_PATH_PS;
  constant C_SHORT_INACTIVE_PS : positive := 4 * C_TCLK_PS + C_REQUEST_PATH_PS;
  constant C_MIN_INACTIVE  : time     := 2 * C_TCLK;
  -- Last acceptance after selection that can still be sent first.
  constant C_LAST_FIRST    : time     := 2 * C_TCLK + maximum(g_ssel_ps, g_first_ps) * 1 ps;

  subtype t_word is std_logic_vector(g_data_width - 1 downto 0);

  function f_index(position : natural) return natural is
  begin
    if g_msb_first then
      return g_data_width - 1 - position;
    end if;
    return position;
  end function;

  -- The first transmitted bit is '1', so it shows which decision MISO followed.
  function f_word return t_word is
    constant C_PATTERN : std_logic_vector(0 to 7) := "11010010";
    variable v_word    : t_word;
  begin
    for position in 0 to g_data_width - 1 loop
      v_word(f_index(position)) := C_PATTERN(position mod C_PATTERN'length);
    end loop;
    return v_word;
  end function;

  constant C_WORD : t_word := f_word;

  signal clk         : std_logic := '0';
  signal rst_n       : std_logic := '0';
  signal s_ssel      : std_logic := not g_ssel_active_level;
  signal s_sck       : std_logic := C_CPOL;
  signal s_miso      : std_logic;
  signal s_tx_data   : t_word    := (others => '0');
  signal s_tx_valid  : std_logic := '0';
  signal s_tx_ready  : std_logic;
  signal s_underflow : std_logic;

  signal s_underflow_count : natural := 0;
  signal s_load            : boolean := false;
  signal s_load_time       : time    := 0 ns;
  signal s_accepted        : boolean := false;
  signal s_accept_time     : time    := 0 ns;

begin

  clk <= not clk after C_TCLK / 2;

  inst_dut : entity work.lm_spi_slave
    generic map (
      g_x_req_cdc         => g_req_cdc_ps * 1 ps,
      g_x_req_data        => g_req_data_ps * 1 ps,
      g_x_req_miso        => g_req_miso_ps * 1 ps,
      g_x_data            => g_data_ps * 1 ps,
      g_x_data_miso       => g_data_miso_ps * 1 ps,
      g_x_ssel            => g_ssel_ps * 1 ps,
      g_x_release         => g_release_ps * 1 ps,
      g_x_first           => g_first_ps * 1 ps,
      g_data_width        => g_data_width,
      g_msb_first         => g_msb_first,
      g_cpol              => C_CPOL,
      g_cpha              => C_CPHA,
      g_ssel_active_level => g_ssel_active_level
    )
    port map (
      clk_i          => clk,
      rst_n_i        => rst_n,
      spi_ssel_i     => s_ssel,
      spi_sck_i      => s_sck,
      spi_mosi_i     => '0',
      spi_miso_o     => s_miso,
      tx_data_i      => s_tx_data,
      tx_valid_i     => s_tx_valid,
      tx_ready_o     => s_tx_ready,
      tx_underflow_o => s_underflow,
      rx_data_o      => open,
      rx_valid_o     => open
    );

  proc_count_underflow : process(clk)
  begin
    if rising_edge(clk) then
      if rst_n = '0' then
        s_underflow_count <= 0;
      elsif s_underflow = '1' then
        s_underflow_count <= s_underflow_count + 1;
      end if;
    end if;
  end process proc_count_underflow;

  proc_load : process
  begin
    wait until s_load;
    s_accepted <= false;
    if s_load_time > now then
      wait for s_load_time - now;
    end if;
    wait until falling_edge(clk);
    s_tx_data  <= C_WORD;
    s_tx_valid <= '1';
    wait until rising_edge(clk);
    assert s_tx_ready = '1' report "FIRST_WORD_NOT_READY" severity failure;
    s_accept_time <= now;
    s_accepted    <= true;
    wait until falling_edge(clk);
    s_tx_valid <= '0';
    s_tx_data  <= not C_WORD;
  end process proc_load;

  proc_stimulus : process
    type t_times is array (1 to 3) of time;

    variable v_seed_1        : positive := g_seed;
    variable v_seed_2        : positive := 991;
    variable v_random        : real;
    variable v_select_time   : t_times;
    variable v_decision_time : t_times;
    variable v_edges         : natural;
    variable v_inactive      : time;
    variable v_setup         : time;
    variable v_received      : t_word;
    variable v_sent_count    : natural;
    variable v_sent_in       : natural;
    variable v_sent_word     : natural;
    variable v_zero_words    : natural;
    variable v_underflows    : natural;
    variable v_published     : time;
    variable v_latest_load   : time;
    variable v_first_cases   : natural := 0;
    variable v_late_cases    : natural := 0;

    impure function f_random(low : integer; high : integer) return integer is
    begin
      uniform(v_seed_1, v_seed_2, v_random);
      return low + integer(floor(v_random * real(high - low + 1)));
    end function;

    procedure p_check(condition : boolean; message : string) is
    begin
      assert condition
        report message & ": mode=" & integer'image(g_mode) &
          " previous_edges=" & integer'image(v_edges) &
          " inactive=" & time'image(v_inactive) &
          " setup=" & time'image(v_setup) &
          " accepted=" & time'image(s_accept_time - v_select_time(2)) & " after select" &
          " transaction=" & integer'image(v_sent_in) & " word=" & integer'image(v_sent_word)
        severity failure;
    end procedure;

    procedure p_count_word(index : positive; word : positive) is
    begin
      if v_received(f_index(0)) = '1' then
        v_sent_count := v_sent_count + 1;
        v_sent_in    := index;
        v_sent_word  := word;
      else
        v_zero_words := v_zero_words + 1;
      end if;
    end procedure;

    procedure p_sample(position : natural) is
      variable v_expected : std_logic := '0';
    begin
      p_check(s_miso'last_event >= 1 ns, "FIRST_WORD_MISO_NOT_STABLE");
      v_received(f_index(position)) := s_miso;
      if v_received(f_index(0)) = '1' then
        v_expected := C_WORD(f_index(position));
      end if;
      p_check(s_miso = v_expected, "FIRST_WORD_MIXED");
    end procedure;

    procedure p_transfer(index : positive; edges : natural; setup : time) is
      variable v_edge : positive;
      variable v_word : positive;
    begin
      s_ssel <= g_ssel_active_level;
      v_select_time(index)   := now;
      v_decision_time(index) := time'high;
      if edges = 0 then
        wait for setup;
      end if;
      for edge in 1 to edges loop
        if edge = 1 then
          wait for setup;
        else
          wait for C_SCK_HALF;
        end if;
        v_word := (edge - 1) / C_WORD_EDGES + 1;
        v_edge := (edge - 1) mod C_WORD_EDGES + 1;
        if (v_edge mod 2 = 1) = (C_CPHA = '0') then
          p_sample((v_edge - 1) / 2);
        end if;
        s_sck <= not s_sck;
        if edge = C_DECISION_EDGE then
          v_decision_time(index) := now;
        end if;
        if v_edge = 2 then
          p_count_word(index, v_word);
        end if;
      end loop;
      wait for 5 ns;
      if C_CPHA = '1' and edges mod C_WORD_EDGES = 1 then
        -- The word is consumed although the controller never samples it.
        v_received(f_index(0)) := s_miso;
        p_count_word(index, edges / C_WORD_EDGES + 1);
      end if;
      wait for 2 ns;
      s_ssel <= not g_ssel_active_level;
      s_sck  <= C_CPOL;
    end procedure;

    -- Position of the word, for the cases in which the contract defines it.
    procedure p_check_position is
      variable v_second_decision : time;
    begin
      -- A held request is released by the observed first-word decision. It
      -- then needs two change edges before the one that starts the next word.
      for index in 1 to 2 loop
        if (v_sent_in > index or (v_sent_in = index and v_sent_word > 1)) and
           (index = 2 or v_edges = 2 * C_WORD_EDGES) then
          v_published := maximum(s_accept_time, v_decision_time(index) + g_first_ps * 1 ps + 3 * C_TCLK);
          v_second_decision := v_decision_time(index) + C_WORD_EDGES * C_SCK_HALF;
          if v_published + g_req_cdc_ps * 1 ps < v_second_decision - 4 * C_SCK_HALF then
            p_check(v_sent_in = index, "FIRST_WORD_HELD_NOT_NEXT");
          end if;
        end if;
      end loop;

      for index in 1 to 2 loop
        exit when v_sent_in < index;
        if v_decision_time(index) /= time'high then
          if s_accept_time < v_select_time(index) and (index = 1 or v_inactive >= C_MIN_INACTIVE) then
            p_check(v_sent_in = index and v_sent_word = 1, "FIRST_WORD_PRELOADED_NOT_FIRST");
            v_first_cases := v_first_cases + 1;
          elsif s_accept_time > v_select_time(index) + C_LAST_FIRST then
            p_check(v_sent_in > index or v_sent_word > 1, "FIRST_WORD_LATE_SENT_FIRST");
            v_late_cases := v_late_cases + 1;
          end if;
        end if;
      end loop;

      if v_sent_in = 3 then
        p_check(v_sent_word = 1, "FIRST_WORD_HELD_NOT_NEXT_TRANSACTION");
      end if;
    end procedure;
  begin
    wait for 4 * C_TCLK;
    wait until falling_edge(clk);
    rst_n <= '1';

    for test_case in 1 to g_cases loop
      wait for 4 * C_TCLK;
      wait until rising_edge(clk);
      wait for f_random(0, C_TCLK_PS - 1) * 1 ps;

      v_sent_count := 0;
      v_sent_in    := 0;
      v_sent_word  := 0;
      v_zero_words := 0;
      v_underflows := s_underflow_count;

      case f_random(0, 5) is
        when 0      => v_edges := 0;
        when 1      => v_edges := 1;
        when 2      => v_edges := 2;
        when 3      => v_edges := 3;
        when 4      => v_edges := C_WORD_EDGES;
        when others => v_edges := 2 * C_WORD_EDGES;
      end case;
      case f_random(0, 3) is
        when 0      => v_inactive := f_random(100, 2 * C_TCLK_PS) * 1 ps;
        when 1      => v_inactive := C_MIN_INACTIVE;
        when others => v_inactive := f_random(2 * C_TCLK_PS, 6 * C_TCLK_PS) * 1 ps;
      end case;
      case f_random(0, 2) is
        when 0      => v_setup := C_MIN_SETUP_PS * 1 ps;
        when 1      => v_setup := f_random(C_MIN_SETUP_PS, C_MIN_SETUP_PS + 3 * C_TCLK_PS) * 1 ps;
        when others => v_setup := f_random(C_MIN_SETUP_PS, 30 * C_TCLK_PS) * 1 ps;
      end case;

      if g_short_setup then
        v_setup    := f_random(1_100, C_MIN_SETUP_PS) * 1 ps;
        v_inactive := C_SHORT_INACTIVE_PS * 1 ps;
        if f_random(0, 1) = 0 then
          v_inactive := f_random(C_SHORT_INACTIVE_PS, C_SHORT_INACTIVE_PS + 2 * C_TCLK_PS) * 1 ps;
        end if;
      end if;

      -- The first transaction starts 40 ns from now. Draw the load time from
      -- before that selection until after the first edges of the second one.
      v_select_time(2) := now + 40 ns + C_MIN_SETUP_PS * 1 ps + 7 ns + v_inactive;
      if v_edges > 1 then
        v_select_time(2) := v_select_time(2) + (v_edges - 1) * C_SCK_HALF;
      end if;
      s_load_time <= now +
        f_random(0, (v_select_time(2) + v_setup + 6 * C_SCK_HALF - now) / 1 ps) * 1 ps;
      if f_random(0, 1) = 0 then
        s_load_time <= v_select_time(2) +
          f_random(-6 * C_TCLK_PS, v_setup / 1 ps + 2 * C_TCLK_PS) * 1 ps;
      end if;
      if g_short_setup then
        -- proc_load needs at most 1.5 periods to complete the handshake.
        v_latest_load := v_select_time(2) - C_REQUEST_PATH_PS * 1 ps - 1.5 * C_TCLK;
        s_load_time <= now + f_random(0, (v_latest_load - now) / 1 ps) * 1 ps;
        if f_random(0, 1) = 0 then
          s_load_time <= v_latest_load - f_random(0, C_SHORT_INACTIVE_PS + 2 * C_TCLK_PS) * 1 ps;
        end if;
      end if;
      s_load <= true;
      wait for 40 ns;

      p_transfer(1, v_edges, C_MIN_SETUP_PS * 1 ps);
      wait for v_inactive;
      p_transfer(2, 2 * C_WORD_EDGES, v_setup);
      wait for 10 * C_TCLK;
      p_transfer(3, 2 * C_WORD_EDGES, C_MIN_SETUP_PS * 1 ps);
      s_load <= false;
      wait for 10 * C_TCLK;

      p_check(s_accepted, "FIRST_WORD_NOT_ACCEPTED");
      p_check(v_sent_count > 0, "FIRST_WORD_LOST");
      p_check(v_sent_count = 1, "FIRST_WORD_DUPLICATED");
      p_check(s_underflow_count - v_underflows = v_zero_words, "FIRST_WORD_UNDERFLOW_COUNT");
      p_check(s_tx_ready = '1', "FIRST_WORD_MAILBOX_NOT_EMPTY");
      p_check_position;

      -- Reset only sometimes, so state is also carried between cases.
      if test_case mod 8 = 0 then
        wait until falling_edge(clk);
        rst_n <= '0';
        wait for 4 * C_TCLK;
        rst_n <= '1';
      end if;
    end loop;

    assert v_first_cases > 0 and (g_short_setup or v_late_cases > 0)
      report "FIRST_WORD_COVERAGE" severity failure;
    report "PASS: SPI slave first TX word, mode=" & integer'image(g_mode) &
      " short_setup=" & boolean'image(g_short_setup);
    finish;
  end process proc_stimulus;

end architecture a_tb;
