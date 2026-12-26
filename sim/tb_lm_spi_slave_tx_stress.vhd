--=============================================================================
-- Copyright 2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : tb_lm_spi_slave_tx_stress
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-------------------------------------------------------------------------------
-- Description: Random TX traffic against a queue scoreboard.
--
-- Words are offered at any time while the controller sends continuous
-- transfers, aborts at any SCK edge, and deselects for as little as 1 ns.
-- Every accepted word must leave exactly once, whole, and in order. Every
-- all-zero word must give one underflow event. Reset empties the queue.
--
-- sim/run_first_word_regression.py adds the g_x_* delay generics to a temporary
-- copy of the slave. They do not exist in the repository RTL.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library std;
use std.env.all;

entity tb_lm_spi_slave_tx_stress is
  generic (
    g_mode              : natural range 0 to 3 := 0;
    g_msb_first         : boolean              := true;
    g_data_width        : positive             := 8;
    g_ssel_active_level : std_logic            := '0';
    g_sck_half_ps       : positive             := 30_000;
    g_transfers         : positive             := 300;
    g_seed              : positive             := 1;
    g_req_cdc_ps        : natural := 0;
    g_req_data_ps       : natural := 0;
    g_req_miso_ps       : natural := 0;
    g_data_ps           : natural := 0;
    g_data_miso_ps      : natural := 0;
    g_ssel_ps           : natural := 0;
    g_release_ps        : natural := 0;
    g_first_ps          : natural := 0
  );
end entity tb_lm_spi_slave_tx_stress;

architecture a_tb of tb_lm_spi_slave_tx_stress is

  function f_level(condition : boolean) return std_logic is
  begin
    if condition then
      return '1';
    end if;
    return '0';
  end function;

  constant C_CPOL         : std_logic := f_level(g_mode >= 2);
  constant C_CPHA         : std_logic := f_level(g_mode mod 2 = 1);
  constant C_TCLK_PS      : positive  := 10_000;
  constant C_TCLK         : time      := C_TCLK_PS * 1 ps;
  constant C_SCK_HALF     : time      := g_sck_half_ps * 1 ps;
  constant C_WORD_EDGES   : positive  := 2 * g_data_width;
  -- Contract: four clk_i periods and, with CPHA 0, three periods plus the
  -- complete request and data delay to the controller sample. The 1 ns term
  -- is the controller setup, checked as MISO stability.
  function f_min_setup_ps return positive is
  begin
    if C_CPHA = '0' then
      return maximum(4 * C_TCLK_PS, 3 * C_TCLK_PS + maximum(g_req_miso_ps, g_data_miso_ps) + 1_000);
    end if;
    return 4 * C_TCLK_PS;
  end function;

  constant C_MIN_SETUP_PS : positive  := f_min_setup_ps;
  -- Longest load gap plus the acknowledgement and underflow latency.
  constant C_LOAD_GAP     : positive  := 60;
  constant C_SETTLE       : time      := (C_LOAD_GAP + 20) * C_TCLK;

  subtype t_word is std_logic_vector(g_data_width - 1 downto 0);
  type t_words is array (0 to 255) of t_word;

  function f_index(position : natural) return natural is
  begin
    if g_msb_first then
      return g_data_width - 1 - position;
    end if;
    return position;
  end function;

  signal clk         : std_logic := '0';
  signal rst_n       : std_logic := '0';
  signal s_ssel      : std_logic := not g_ssel_active_level;
  signal s_sck       : std_logic := C_CPOL;
  signal s_miso      : std_logic;
  signal s_tx_data   : t_word    := (others => '0');
  signal s_tx_valid  : std_logic := '0';
  signal s_tx_ready  : std_logic;
  signal s_underflow : std_logic;

  signal s_queue           : t_words;
  signal s_accepted        : natural := 0;
  signal s_load_enable     : boolean := true;
  signal s_underflow_count : natural := 0;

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
    variable v_seed_1 : positive := g_seed;
    variable v_seed_2 : positive := 77;
    variable v_random : real;
    variable v_word   : t_word;
    variable v_held   : boolean;
  begin
    wait until rising_edge(clk) and rst_n = '1';
    uniform(v_seed_1, v_seed_2, v_random);
    for gap in 1 to integer(floor(v_random * real(C_LOAD_GAP))) loop
      wait until rising_edge(clk);
    end loop;
    for i in v_word'range loop
      uniform(v_seed_1, v_seed_2, v_random);
      v_word(i) := f_level(v_random > 0.5);
    end loop;
    -- The first transmitted bit is '1', so it shows which decision MISO followed.
    v_word(f_index(0)) := '1';
    uniform(v_seed_1, v_seed_2, v_random);
    v_held := v_random > 0.5;
    wait until falling_edge(clk);
    if s_load_enable and rst_n = '1' and (s_tx_ready = '1' or v_held) then
      -- Offer the word while the mailbox is empty, or hold it until accepted.
      s_tx_data  <= v_word;
      s_tx_valid <= '1';
      wait until rising_edge(clk) and (s_tx_ready = '1' or rst_n = '0');
      if rst_n = '1' then
        s_queue(s_accepted mod s_queue'length) <= v_word;
        s_accepted <= s_accepted + 1;
      end if;
      wait until falling_edge(clk);
      s_tx_valid <= '0';
      s_tx_data  <= not v_word;
    end if;
  end process proc_load;

  proc_stimulus : process
    variable v_seed_1     : positive := g_seed + 1000;
    variable v_seed_2     : positive := 991;
    variable v_random     : real;
    variable v_edges      : natural;
    variable v_edge       : positive;
    variable v_sent       : natural := 0;
    variable v_total_sent : natural := 0;
    variable v_zero_words : natural := 0;
    variable v_total_zero : natural := 0;
    variable v_full       : boolean;
    variable v_expected   : t_word;

    impure function f_random(low : natural; high : natural) return natural is
    begin
      uniform(v_seed_1, v_seed_2, v_random);
      return low + integer(floor(v_random * real(high - low + 1)));
    end function;

    procedure p_check(condition : boolean; message : string) is
    begin
      assert condition
        report message & ": mode=" & integer'image(g_mode) & " time=" & time'image(now) &
          " sent=" & integer'image(v_sent) & " accepted=" & integer'image(s_accepted)
        severity failure;
    end procedure;

    procedure p_observe(position : natural) is
    begin
      p_check(s_miso'last_event >= 1 ns, "TX_STRESS_MISO_NOT_STABLE");
      if position = 0 then
        v_full     := s_miso = '1';
        v_expected := (others => '0');
        if v_full then
          p_check(v_sent < s_accepted, "TX_STRESS_WORD_FROM_EMPTY_QUEUE");
          v_expected := s_queue(v_sent mod s_queue'length);
        end if;
      end if;
      p_check(s_miso = v_expected(f_index(position)), "TX_STRESS_BIT_MISMATCH");
    end procedure;

    procedure p_consume is
    begin
      if v_full then
        v_sent       := v_sent + 1;
        v_total_sent := v_total_sent + 1;
      else
        v_zero_words := v_zero_words + 1;
        v_total_zero := v_total_zero + 1;
      end if;
    end procedure;

    procedure p_settle_and_check is
    begin
      s_load_enable <= false;
      wait for C_SETTLE;
      p_check(s_underflow_count = v_zero_words, "TX_STRESS_UNDERFLOW_COUNT");
      p_check((s_tx_ready = '1') = (v_sent = s_accepted), "TX_STRESS_READY");
    end procedure;
  begin
    wait for 4 * C_TCLK;
    wait until falling_edge(clk);
    rst_n <= '1';
    wait for 4 * C_TCLK;

    for transfer in 1 to g_transfers loop
      case f_random(0, 3) is
        when 0      => v_edges := C_WORD_EDGES * f_random(1, 3);
        when 1      => v_edges := f_random(0, 3);
        when others => v_edges := f_random(0, 2 * C_WORD_EDGES);
      end case;

      wait for f_random(0, C_TCLK_PS - 1) * 1 ps;
      s_ssel <= g_ssel_active_level;
      if v_edges = 0 then
        wait for f_random(1, 6 * C_TCLK_PS) * 1 ps;
      end if;
      for edge in 1 to v_edges loop
        if edge > 1 then
          wait for C_SCK_HALF;
        elsif f_random(0, 1) = 0 then
          wait for C_MIN_SETUP_PS * 1 ps;
        else
          wait for f_random(C_MIN_SETUP_PS, C_MIN_SETUP_PS + 10 * C_TCLK_PS) * 1 ps;
        end if;
        v_edge := (edge - 1) mod C_WORD_EDGES + 1;
        if (v_edge mod 2 = 1) = (C_CPHA = '0') then
          p_observe((v_edge - 1) / 2);
        end if;
        s_sck <= not s_sck;
        if v_edge = 2 then
          p_consume;
        end if;
      end loop;
      -- Deselect close to the last edge, or after a complete half-period.
      wait for 3 ns;
      if C_CPHA = '1' and v_edges mod C_WORD_EDGES = 1 then
        -- The word is consumed although the controller never samples it.
        p_observe(0);
        p_consume;
      end if;
      wait for f_random(1, g_sck_half_ps) * 1 ps;
      s_ssel <= not g_ssel_active_level;
      s_sck  <= C_CPOL;
      if f_random(0, 1) = 0 then
        wait for 1 ns;
      else
        wait for f_random(1_000, 6 * C_TCLK_PS) * 1 ps;
      end if;
      p_check(s_miso = 'Z', "TX_STRESS_MISO_NOT_RELEASED");

      if transfer mod 20 = 0 then
        p_settle_and_check;
        if f_random(0, 1) = 0 then
          wait until falling_edge(clk);
          rst_n <= '0';
          wait for 4 * C_TCLK;
          wait until falling_edge(clk);
          rst_n        <= '1';
          v_sent       := s_accepted;
          v_zero_words := 0;
          wait for 2 * C_TCLK;
          p_check(s_tx_ready = '1' and s_underflow_count = 0, "TX_STRESS_RESET_STATE");
        end if;
        s_load_enable <= true;
      end if;
    end loop;

    p_settle_and_check;
    assert v_total_sent > 0 and v_total_zero > 0
      report "TX_STRESS_COVERAGE" severity failure;
    report "PASS: SPI slave TX stress, mode=" & integer'image(g_mode);
    finish;
  end process proc_stimulus;

end architecture a_tb;
