--=============================================================================
-- Copyright 2024-2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Self-checking testbench for lm_spi_slave.
-- No external verification library is required.
--=============================================================================
library ieee;
use ieee.std_logic_1164.all;

library std;
use std.env.all;

entity tb_lm_spi_slave is
  generic (
    g_mode              : natural range 0 to 3 := 0;
    g_msb_first         : boolean                := true;
    g_data_width        : positive               := 8;
    g_ssel_active_level : std_logic              := '0'
  );
end entity tb_lm_spi_slave;

architecture a_tb of tb_lm_spi_slave is
  function f_cpol(mode : natural) return std_logic is
  begin
    if mode >= 2 then
      return '1';
    end if;
    return '0';
  end function;

  function f_cpha(mode : natural) return std_logic is
  begin
    if (mode mod 2) = 1 then
      return '1';
    end if;
    return '0';
  end function;

  function f_pattern(
    width : positive;
    seed  : std_logic_vector(7 downto 0)
  ) return std_logic_vector is
    variable v_result : std_logic_vector(width - 1 downto 0);
  begin
    for i in v_result'range loop
      v_result(i) := seed(i mod seed'length);
    end loop;
    v_result(width - 1) := '1';
    return v_result;
  end function;

  constant C_CPOL          : std_logic := f_cpol(g_mode);
  constant C_CPHA          : std_logic := f_cpha(g_mode);
  constant C_SSEL_INACTIVE : std_logic := not g_ssel_active_level;
  constant C_CLK_PERIOD    : time      := 10 ns;
  constant C_SCK_HALF      : time      := 50 ns;

  constant C_SLAVE_TX_1 : std_logic_vector(g_data_width - 1 downto 0) :=
    f_pattern(g_data_width, x"96");
  constant C_MASTER_TX_1 : std_logic_vector(g_data_width - 1 downto 0) :=
    f_pattern(g_data_width, x"3D");
  constant C_SLAVE_TX_2 : std_logic_vector(g_data_width - 1 downto 0) :=
    f_pattern(g_data_width, x"A7");
  constant C_MASTER_TX_2 : std_logic_vector(g_data_width - 1 downto 0) :=
    f_pattern(g_data_width, x"52");

  signal clk_i          : std_logic := '0';
  signal rst_n_i        : std_logic := '0';
  signal spi_ssel_i     : std_logic := C_SSEL_INACTIVE;
  signal spi_sck_i      : std_logic := C_CPOL;
  signal spi_mosi_i     : std_logic := '0';
  signal spi_miso_o     : std_logic;
  signal tx_data_i      : std_logic_vector(g_data_width - 1 downto 0) := (others => '0');
  signal tx_valid_i     : std_logic := '0';
  signal tx_ready_o     : std_logic;
  signal tx_underflow_o : std_logic;
  signal rx_data_o      : std_logic_vector(g_data_width - 1 downto 0);
  signal rx_valid_o     : std_logic;

  signal received_count : natural := 0;
  signal received_data  : std_logic_vector(g_data_width - 1 downto 0) := (others => '0');
  signal underflow_count    : natural := 0;
  signal underflow_previous : std_logic := '0';
begin

  proc_clock : process
  begin
    clk_i <= '0';
    wait for C_CLK_PERIOD / 2;
    clk_i <= '1';
    wait for C_CLK_PERIOD / 2;
  end process proc_clock;

  inst_dut : entity work.lm_spi_slave
    generic map (
      g_data_width        => g_data_width,
      g_msb_first         => g_msb_first,
      g_cpol              => C_CPOL,
      g_cpha              => C_CPHA,
      g_ssel_active_level => g_ssel_active_level
    )
    port map (
      clk_i          => clk_i,
      rst_n_i        => rst_n_i,
      spi_ssel_i     => spi_ssel_i,
      spi_sck_i      => spi_sck_i,
      spi_mosi_i     => spi_mosi_i,
      spi_miso_o     => spi_miso_o,
      tx_data_i      => tx_data_i,
      tx_valid_i     => tx_valid_i,
      tx_ready_o     => tx_ready_o,
      tx_underflow_o => tx_underflow_o,
      rx_data_o      => rx_data_o,
      rx_valid_o     => rx_valid_o
    );

  proc_receive_monitor : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        received_count <= 0;
        received_data  <= (others => '0');
      elsif rx_valid_o = '1' then
        received_count <= received_count + 1;
        received_data  <= rx_data_o;
      end if;
    end if;
  end process proc_receive_monitor;

  proc_underflow_monitor : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        underflow_count    <= 0;
        underflow_previous <= '0';
      else
        assert not (underflow_previous = '1' and tx_underflow_o = '1')
          report "tx_underflow_o remained high for more than one clk_i cycle"
          severity failure;

        underflow_previous <= tx_underflow_o;
        if tx_underflow_o = '1' then
          underflow_count <= underflow_count + 1;
        end if;
      end if;
    end if;
  end process proc_underflow_monitor;

  proc_stimulus : process
    procedure load_slave_tx(
      constant data : in std_logic_vector
    ) is
    begin
      wait until falling_edge(clk_i);
      assert tx_ready_o = '1'
        report "tx_ready_o is low before loading TX data"
        severity failure;

      tx_data_i  <= data;
      tx_valid_i <= '1';
      wait until rising_edge(clk_i);
      wait for 1 ns;
      tx_valid_i <= '0';

      wait until rising_edge(clk_i);
      wait for 1 ns;
      assert tx_ready_o = '0'
        report "tx_ready_o did not deassert after loading TX data"
        severity failure;
    end procedure;

    procedure attempt_write_while_busy(
      constant data : in std_logic_vector
    ) is
    begin
      wait until falling_edge(clk_i);
      assert tx_ready_o = '0'
        report "tx_ready_o unexpectedly high before blocked write test"
        severity failure;

      tx_data_i  <= data;
      tx_valid_i <= '1';
      wait until rising_edge(clk_i);
      wait for 1 ns;
      tx_valid_i <= '0';

      wait until rising_edge(clk_i);
      wait for 1 ns;
      assert tx_ready_o = '0'
        report "a write presented while busy was incorrectly accepted"
        severity failure;
    end procedure;

    procedure spi_step(
      constant master_tx : in std_logic_vector;
      variable master_rx : inout std_logic_vector;
      constant step      : in natural
    ) is
      variable v_index : integer;
    begin
      if g_msb_first then
        v_index := g_data_width - 1 - step;
      else
        v_index := step;
      end if;

      if C_CPHA = '0' then
        spi_mosi_i <= master_tx(v_index);
        wait for C_SCK_HALF;
        spi_sck_i <= not C_CPOL;
        wait for 1 ns;
        master_rx(v_index) := spi_miso_o;
        wait for C_SCK_HALF - 1 ns;
        spi_sck_i <= C_CPOL;
      else
        wait for C_SCK_HALF;
        spi_sck_i  <= not C_CPOL;
        spi_mosi_i <= master_tx(v_index);
        wait for C_SCK_HALF;
        spi_sck_i <= C_CPOL;
        wait for 1 ns;
        master_rx(v_index) := spi_miso_o;
      end if;
    end procedure spi_step;

    procedure spi_word(
      constant master_tx   : in std_logic_vector;
      variable master_rx   : inout std_logic_vector;
      constant refill      : in boolean;
      constant refill_tx   : in std_logic_vector;
      constant refill_step : in natural
    ) is
    begin
      for step in 0 to g_data_width - 1 loop
        if refill and step = refill_step then
          wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
          assert tx_ready_o = '1'
            report "tx_ready_o did not reassert during the current TX word"
            severity failure;
          load_slave_tx(refill_tx);
        end if;

        spi_step(master_tx, master_rx, step);
      end loop;
    end procedure spi_word;

    procedure release_spi_bus is
    begin
      -- Deliberately shorter than one clk_i period. RX data and completion
      -- must survive immediate slave deselection.
      wait for 1 ns;
      spi_ssel_i <= C_SSEL_INACTIVE;
      wait for 1 ns;
      assert spi_miso_o = 'Z'
        report "MISO is not released while the slave is deselected"
        severity failure;
    end procedure;

    procedure spi_transfer(
      constant master_tx : in std_logic_vector;
      variable master_rx : inout std_logic_vector
    ) is
    begin
      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      spi_word(master_tx, master_rx, false, master_tx, 0);
      release_spi_bus;
    end procedure;

    procedure check_transfer(
      constant slave_tx           : in std_logic_vector;
      constant master_tx          : in std_logic_vector;
      constant expected_rx_count  : in natural;
      constant test_blocked_write : in boolean := false
    ) is
      variable v_master_rx : std_logic_vector(g_data_width - 1 downto 0);
    begin
      load_slave_tx(slave_tx);
      if test_blocked_write then
        attempt_write_while_busy(not slave_tx);
      end if;
      spi_transfer(master_tx, v_master_rx);

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "rx_valid_o was not observed for the completed transfer"
        severity failure;
      assert received_data = master_tx
        report "parallel RX data mismatch"
        severity failure;
      assert v_master_rx = slave_tx
        report "serial MISO data mismatch"
        severity failure;

      wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
      assert tx_ready_o = '1'
        report "tx_ready_o did not reassert after the transfer"
        severity failure;
    end procedure;

    procedure check_continuous_transfer(
      constant first_slave_tx    : in std_logic_vector;
      constant second_slave_tx   : in std_logic_vector;
      constant first_master_tx   : in std_logic_vector;
      constant second_master_tx  : in std_logic_vector;
      constant expected_rx_count : in natural
    ) is
      variable v_first_master_rx  : std_logic_vector(g_data_width - 1 downto 0);
      variable v_second_master_rx : std_logic_vector(g_data_width - 1 downto 0);
    begin
      load_slave_tx(first_slave_tx);

      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      spi_word(first_master_tx, v_first_master_rx, true, second_slave_tx, 2);
      spi_word(
        second_master_tx, v_second_master_rx, false, second_slave_tx, 0
      );
      release_spi_bus;

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "back-to-back RX words were not both reported"
        severity failure;
      assert received_data = second_master_tx
        report "last back-to-back parallel RX word mismatch"
        severity failure;
      assert v_first_master_rx = first_slave_tx
        report "first back-to-back MISO word mismatch"
        severity failure;
      assert v_second_master_rx = second_slave_tx
        report "second back-to-back MISO word mismatch"
        severity failure;
      assert underflow_count = 0
        report "continuous transfer unexpectedly reported TX underflow"
        severity failure;
    end procedure;

    procedure check_held_valid_transfer(
      constant first_slave_tx    : in std_logic_vector;
      constant second_slave_tx   : in std_logic_vector;
      constant first_master_tx   : in std_logic_vector;
      constant second_master_tx  : in std_logic_vector;
      constant expected_rx_count : in natural
    ) is
      variable v_first_master_rx  : std_logic_vector(g_data_width - 1 downto 0);
      variable v_second_master_rx : std_logic_vector(g_data_width - 1 downto 0);
      variable v_first_index      : natural;
      variable v_change_time      : time;
      variable v_remaining_time   : time;
    begin
      v_first_master_rx  := (others => '0');
      v_second_master_rx := (others => '0');
      if g_msb_first then
        v_first_index := g_data_width - 1;
      else
        v_first_index := 0;
      end if;

      load_slave_tx(first_slave_tx);

      wait until falling_edge(clk_i);
      assert tx_ready_o = '0'
        report "tx_ready_o unexpectedly high before held-valid test"
        severity failure;
      tx_data_i  <= second_slave_tx;
      tx_valid_i <= '1';

      wait until rising_edge(clk_i);
      wait for 1 ns;
      assert tx_ready_o = '0'
        report "held TX word was accepted while tx_ready_o was low"
        severity failure;
      assert tx_valid_i = '1' and tx_data_i = second_slave_tx
        report "held TX valid/data changed before the handshake"
        severity failure;

      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      if C_CPHA = '0' then
        spi_mosi_i <= first_master_tx(v_first_index);
        wait for C_SCK_HALF;
        spi_sck_i <= not C_CPOL;
        wait for 1 ns;
        v_first_master_rx(v_first_index) := spi_miso_o;
        wait for C_SCK_HALF - 1 ns;
        spi_sck_i <= C_CPOL;
      else
        wait for C_SCK_HALF;
        spi_sck_i  <= not C_CPOL;
        spi_mosi_i <= first_master_tx(v_first_index);
        v_change_time := now;
      end if;

      wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
      assert tx_ready_o = '1'
        report "tx_ready_o did not reassert for held-valid acceptance"
        severity failure;
      assert tx_valid_i = '1' and tx_data_i = second_slave_tx
        report "held TX valid/data was not stable when ready reasserted"
        severity failure;

      wait until rising_edge(clk_i);
      wait for 1 ns;
      assert tx_ready_o = '0'
        report "held TX word was not accepted on the first ready clock edge"
        severity failure;
      tx_valid_i <= '0';

      if C_CPHA = '1' then
        assert now - v_change_time < C_SCK_HALF
          report "held-valid handshake exceeded the available CPHA=1 half-cycle"
          severity failure;
        v_remaining_time := C_SCK_HALF - (now - v_change_time);
        wait for v_remaining_time;
        spi_sck_i <= C_CPOL;
        wait for 1 ns;
        v_first_master_rx(v_first_index) := spi_miso_o;
      end if;

      for step in 1 to g_data_width - 1 loop
        spi_step(first_master_tx, v_first_master_rx, step);
      end loop;
      spi_word(
        second_master_tx, v_second_master_rx, false, second_slave_tx, 0
      );
      release_spi_bus;

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "held-valid transfer did not report both RX words"
        severity failure;
      assert received_data = second_master_tx
        report "held-valid transfer produced the wrong final RX word"
        severity failure;
      assert v_first_master_rx = first_slave_tx
        report "TX data changed before the held-valid handshake"
        severity failure;
      assert v_second_master_rx = second_slave_tx
        report "held-valid TX word was not transmitted after acceptance"
        severity failure;
      assert underflow_count = 0
        report "held-valid transfer unexpectedly reported TX underflow"
        severity failure;
    end procedure check_held_valid_transfer;

    procedure check_partial_transfer(
      constant partial_slave_tx  : in std_logic_vector;
      constant queued_slave_tx   : in std_logic_vector;
      constant partial_master_tx : in std_logic_vector;
      constant next_master_tx    : in std_logic_vector;
      constant expected_rx_count : in natural
    ) is
      variable v_partial_master_rx : std_logic_vector(g_data_width - 1 downto 0);
      variable v_next_master_rx    : std_logic_vector(g_data_width - 1 downto 0);
      variable v_rx_count_before   : natural;
    begin
      v_partial_master_rx := (others => '0');
      v_next_master_rx    := (others => '0');
      v_rx_count_before   := received_count;

      load_slave_tx(partial_slave_tx);
      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      for step in 0 to 2 loop
        spi_step(partial_master_tx, v_partial_master_rx, step);
      end loop;

      wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
      assert tx_ready_o = '1'
        report "current TX word was not consumed at partial-word start"
        severity failure;
      load_slave_tx(queued_slave_tx);
      release_spi_bus;

      for cycle in 1 to 5 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;
      assert received_count = v_rx_count_before and rx_valid_o = '0'
        report "partial SPI word incorrectly generated an RX-valid event"
        severity failure;
      assert spi_miso_o = 'Z'
        report "MISO was not released after partial-word deselection"
        severity failure;
      assert tx_ready_o = '0'
        report "queued TX word did not survive partial-word deselection"
        severity failure;

      spi_transfer(next_master_tx, v_next_master_rx);
      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "valid transfer after partial deselection was not received"
        severity failure;
      assert received_data = next_master_tx
        report "RX shift state was not cleared by partial-word deselection"
        severity failure;
      assert v_next_master_rx = queued_slave_tx
        report "queued TX word was lost or the partial TX word was replayed"
        severity failure;
      assert underflow_count = 0
        report "partial-word recovery unexpectedly reported TX underflow"
        severity failure;
    end procedure check_partial_transfer;

    procedure check_late_refill(
      constant first_slave_tx    : in std_logic_vector;
      constant late_slave_tx     : in std_logic_vector;
      constant first_master_tx   : in std_logic_vector;
      constant second_master_tx  : in std_logic_vector;
      constant third_master_tx   : in std_logic_vector;
      constant expected_rx_count : in natural
    ) is
      variable v_first_master_rx  : std_logic_vector(g_data_width - 1 downto 0);
      variable v_second_master_rx : std_logic_vector(g_data_width - 1 downto 0);
      variable v_third_master_rx  : std_logic_vector(g_data_width - 1 downto 0);
      variable v_zero             : std_logic_vector(g_data_width - 1 downto 0);
      variable v_underflow_before : natural;
    begin
      v_zero             := (others => '0');
      v_underflow_before := underflow_count;
      load_slave_tx(first_slave_tx);

      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      spi_word(
        first_master_tx, v_first_master_rx, true, late_slave_tx, g_data_width - 1
      );
      spi_word(
        second_master_tx, v_second_master_rx, false, late_slave_tx, 0
      );
      spi_word(
        third_master_tx, v_third_master_rx, false, late_slave_tx, 0
      );
      release_spi_bus;

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "late-refill RX words were not all reported"
        severity failure;
      assert received_data = third_master_tx
        report "last late-refill parallel RX word mismatch"
        severity failure;
      assert v_first_master_rx = first_slave_tx
        report "first late-refill MISO word mismatch"
        severity failure;
      assert v_second_master_rx = v_zero
        report "late TX data produced a torn word instead of underflow data"
        severity failure;
      assert v_third_master_rx = late_slave_tx
        report "late TX data was not preserved for the following word"
        severity failure;

      wait until underflow_count = v_underflow_before + 1
        for 20 * C_CLK_PERIOD;
      assert underflow_count = v_underflow_before + 1
        report "late TX refill did not report exactly one underflow"
        severity failure;
      for cycle in 1 to 3 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;
      assert tx_underflow_o = '0' and
        underflow_count = v_underflow_before + 1
        report "late-refill underflow pulse was not one cycle or repeated"
        severity failure;
    end procedure;

    procedure check_underflow(
      constant master_tx                : in std_logic_vector;
      constant expected_rx_count        : in natural;
      constant expected_underflow_count : in natural
    ) is
      variable v_master_rx : std_logic_vector(g_data_width - 1 downto 0);
      variable v_zero      : std_logic_vector(g_data_width - 1 downto 0);
      variable v_underflow_before : natural;
    begin
      v_zero             := (others => '0');
      v_underflow_before := underflow_count;

      assert expected_underflow_count = v_underflow_before + 1
        report "underflow test expected-count sequence is inconsistent"
        severity failure;

      wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
      assert tx_ready_o = '1'
        report "TX mailbox is not empty before the underflow test"
        severity failure;

      spi_transfer(master_tx, v_master_rx);

      wait until underflow_count = expected_underflow_count
        for 20 * C_CLK_PERIOD;
      assert underflow_count = expected_underflow_count
        report "missing TX underflow pulse"
        severity failure;
      assert v_master_rx = v_zero
        report "an empty TX mailbox did not transmit an all-zero word"
        severity failure;

      for cycle in 1 to 3 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;
      assert tx_underflow_o = '0' and
        underflow_count = expected_underflow_count
        report "underflow pulse was not one cycle or repeated"
        severity failure;

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "RX word was not reported during the underflow test"
        severity failure;
      assert received_data = master_tx
        report "parallel RX mismatch during the underflow test"
        severity failure;
    end procedure check_underflow;

    -- Deselect a given number of SCK edges after a word boundary. The boundary
    -- is slave selection for the first word, or the edge that closes the
    -- previous word for a following word. A queued word is consumed, and a
    -- missing one is reported as underflow, at the edge defined below.
    procedure check_consumption_point(
      constant following_word : in boolean;
      constant queued         : in boolean;
      constant edges          : in natural
    ) is
      variable v_consume_edge     : positive;
      variable v_reached          : boolean;
      variable v_master_rx        : std_logic_vector(g_data_width - 1 downto 0);
      variable v_expected_tx      : std_logic_vector(g_data_width - 1 downto 0);
      variable v_rx_before        : natural;
      variable v_underflow_before : natural;
    begin
      if C_CPHA = '0' then
        -- The change edge that follows the first capture edge of the word.
        v_consume_edge := 2;
      else
        -- The change edge that launches the first bit of the word.
        v_consume_edge := 1;
      end if;
      v_reached          := edges >= v_consume_edge;
      v_rx_before        := received_count;
      v_underflow_before := underflow_count;

      if following_word then
        load_slave_tx(C_SLAVE_TX_1);
      elsif queued then
        load_slave_tx(C_SLAVE_TX_2);
      end if;
      spi_ssel_i <= g_ssel_active_level;
      wait for C_SCK_HALF;
      if following_word then
        spi_word(C_MASTER_TX_1, v_master_rx, queued, C_SLAVE_TX_2, 2);
        assert v_master_rx = C_SLAVE_TX_1
          report "consumption-point test corrupted the previous MISO word"
          severity failure;
        v_rx_before := v_rx_before + 1;
      end if;
      for edge in 1 to edges loop
        wait for C_SCK_HALF;
        spi_sck_i <= not spi_sck_i;
      end loop;
      release_spi_bus;
      spi_sck_i <= C_CPOL;
      for cycle in 1 to 8 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;

      assert received_count = v_rx_before
        report "aborted word changed the completed RX word count"
        severity failure;
      if queued then
        assert (tx_ready_o = '1') = v_reached
          report "TX word was not consumed exactly at the documented edge"
          severity failure;
        assert underflow_count = v_underflow_before
          report "aborted queued TX word reported underflow"
          severity failure;
      else
        assert tx_ready_o = '1'
          report "empty TX mailbox is not ready after an aborted word"
          severity failure;
        if v_reached then
          v_underflow_before := v_underflow_before + 1;
        end if;
        assert underflow_count = v_underflow_before
          report "underflow was not reported exactly at the documented edge"
          severity failure;
      end if;

      -- An unconsumed word is sent whole. Otherwise the mailbox is empty.
      v_expected_tx := (others => '0');
      if queued and not v_reached then
        v_expected_tx := C_SLAVE_TX_2;
      else
        v_underflow_before := v_underflow_before + 1;
      end if;
      spi_transfer(C_MASTER_TX_2, v_master_rx);
      wait until received_count = v_rx_before + 1 for 20 * C_CLK_PERIOD;
      for cycle in 1 to 8 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;
      assert received_count = v_rx_before + 1 and received_data = C_MASTER_TX_2
        report "transfer after an aborted word was not received"
        severity failure;
      assert v_master_rx = v_expected_tx
        report "wrong MISO word after the consumption-point test"
        severity failure;
      assert tx_ready_o = '1' and underflow_count = v_underflow_before
        report "wrong TX state after the consumption-point test"
        severity failure;
    end procedure check_consumption_point;

    procedure check_post_activity_reset is
      variable v_zero : std_logic_vector(g_data_width - 1 downto 0);
    begin
      v_zero := (others => '0');

      -- Leave a real TX request pending, then reset only while the SPI bus is
      -- deselected and SCK is at its documented idle level.
      load_slave_tx(C_SLAVE_TX_2);
      assert tx_ready_o = '0'
        report "TX mailbox was not pending before post-activity reset"
        severity failure;
      spi_ssel_i <= C_SSEL_INACTIVE;
      spi_sck_i  <= C_CPOL;

      wait until falling_edge(clk_i);
      rst_n_i <= '0';
      wait for 3 * C_CLK_PERIOD;
      wait until rising_edge(clk_i);
      wait for 1 ns;

      assert tx_ready_o = '1'
        report "post-activity reset did not empty the TX mailbox"
        severity failure;
      assert rx_valid_o = '0' and rx_data_o = v_zero
        report "post-activity reset did not clear the RX interface"
        severity failure;
      assert tx_underflow_o = '0' and underflow_count = 0
        report "post-activity reset did not clear underflow state"
        severity failure;
      assert received_count = 0 and received_data = v_zero
        report "post-activity reset did not clear RX monitor state"
        severity failure;
      assert spi_miso_o = 'Z'
        report "MISO was not released during deselected post-activity reset"
        severity failure;

      wait until falling_edge(clk_i);
      rst_n_i <= '1';
      for cycle in 1 to 3 loop
        wait until rising_edge(clk_i);
      end loop;
      wait for 1 ns;

      assert tx_ready_o = '1' and rx_valid_o = '0'
        report "interface state changed unexpectedly after reset release"
        severity failure;
      assert tx_underflow_o = '0' and underflow_count = 0
        report "stale underflow event appeared after reset release"
        severity failure;
      assert spi_sck_i = C_CPOL and spi_miso_o = 'Z'
        report "SPI bus was not idle and released after reset"
        severity failure;

      check_transfer(C_SLAVE_TX_1, C_MASTER_TX_1, 1);
    end procedure check_post_activity_reset;

    variable v_expected_zero : std_logic_vector(g_data_width - 1 downto 0);
  begin
    v_expected_zero := (others => '0');

    spi_ssel_i <= C_SSEL_INACTIVE;
    spi_sck_i  <= C_CPOL;
    wait for 3 * C_CLK_PERIOD;
    wait until rising_edge(clk_i);
    wait for 1 ns;

    assert tx_ready_o = '1'
      report "tx_ready_o is not asserted during reset"
      severity failure;
    assert rx_valid_o = '0'
      report "rx_valid_o is not cleared by reset"
      severity failure;
    assert tx_underflow_o = '0'
      report "tx_underflow_o is not cleared by reset"
      severity failure;
    assert rx_data_o = v_expected_zero
      report "rx_data_o is not cleared by reset"
      severity failure;
    assert spi_miso_o = 'Z'
      report "MISO is not released during reset while deselected"
      severity failure;

    wait until falling_edge(clk_i);
    rst_n_i <= '1';
    wait until rising_edge(clk_i);
    wait for 1 ns;

    check_transfer(C_SLAVE_TX_1, C_MASTER_TX_1, 1, true);
    check_transfer(C_SLAVE_TX_2, C_MASTER_TX_2, 2);
    check_continuous_transfer(
      C_SLAVE_TX_1, C_SLAVE_TX_2, C_MASTER_TX_1, C_MASTER_TX_2, 4
    );
    check_held_valid_transfer(
      C_SLAVE_TX_1, C_SLAVE_TX_2, C_MASTER_TX_1, C_MASTER_TX_2, 6
    );
    check_partial_transfer(
      C_SLAVE_TX_1, C_SLAVE_TX_2, C_MASTER_TX_1, C_MASTER_TX_2, 7
    );
    check_late_refill(
      C_SLAVE_TX_1, C_SLAVE_TX_2,
      C_MASTER_TX_1, C_MASTER_TX_2, C_MASTER_TX_1, 10
    );
    check_underflow(C_MASTER_TX_2, 11, 2);
    check_underflow(C_MASTER_TX_1, 12, 3);
    for edges in 0 to 3 loop
      check_consumption_point(false, true, edges);
      check_consumption_point(false, false, edges);
      check_consumption_point(true, true, edges);
      check_consumption_point(true, false, edges);
    end loop;
    check_post_activity_reset;

    report "PASS: mode=" & integer'image(g_mode) &
      ", msb_first=" & boolean'image(g_msb_first) &
      ", width=" & integer'image(g_data_width) &
      ", ssel_active_level=" & std_logic'image(g_ssel_active_level)
      severity note;
    finish;
  end process proc_stimulus;
end architecture a_tb;
