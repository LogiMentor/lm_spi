--=============================================================================
-- Copyright 2024-2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Self-checking testbench for lm_spi_slave.
-- No external verification library is required.
--=============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.env.all;

entity tb_lm_spi_slave_selfcheck is
  generic (
    g_mode              : natural range 0 to 3 := 0;
    g_msb_first         : boolean                := true;
    g_data_width        : positive               := 8;
    g_ssel_active_level : std_logic              := '0'
  );
end entity tb_lm_spi_slave_selfcheck;

architecture tb of tb_lm_spi_slave_selfcheck is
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

  constant C_CPOL          : std_logic := f_cpol(g_mode);
  constant C_CPHA          : std_logic := f_cpha(g_mode);
  constant C_SSEL_INACTIVE : std_logic := not g_ssel_active_level;
  constant C_CLK_PERIOD    : time      := 10 ns;
  constant C_SCK_HALF      : time      := 50 ns;

  constant C_SLAVE_TX_1 : std_logic_vector(g_data_width - 1 downto 0) :=
    std_logic_vector(to_unsigned(16#96#, g_data_width));
  constant C_MASTER_TX_1 : std_logic_vector(g_data_width - 1 downto 0) :=
    std_logic_vector(to_unsigned(16#3D#, g_data_width));
  constant C_SLAVE_TX_2 : std_logic_vector(g_data_width - 1 downto 0) :=
    std_logic_vector(to_unsigned(16#A7#, g_data_width));
  constant C_MASTER_TX_2 : std_logic_vector(g_data_width - 1 downto 0) :=
    std_logic_vector(to_unsigned(16#52#, g_data_width));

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
  signal underflow_count : natural := 0;
begin
  clk_i <= not clk_i after C_CLK_PERIOD / 2;

  dut : entity work.lm_spi_slave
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

  receive_monitor : process(clk_i)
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
  end process receive_monitor;

  underflow_monitor : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        underflow_count <= 0;
      elsif tx_underflow_o = '1' then
        underflow_count <= underflow_count + 1;
      end if;
    end if;
  end process underflow_monitor;

  stimulus : process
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

    procedure spi_word(
      constant master_tx   : in std_logic_vector;
      variable master_rx   : out std_logic_vector;
      constant refill      : in boolean;
      constant refill_tx   : in std_logic_vector;
      constant refill_step : in natural
    ) is
      variable v_index : integer;
    begin
      for step in 0 to g_data_width - 1 loop
        if refill and step = refill_step then
          wait until tx_ready_o = '1' for 20 * C_CLK_PERIOD;
          assert tx_ready_o = '1'
            report "tx_ready_o did not reassert during the current TX word"
            severity failure;
          load_slave_tx(refill_tx);
        end if;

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
      end loop;
    end procedure;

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
      variable master_rx : out std_logic_vector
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
    begin
      v_zero := (others => '0');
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

      wait until underflow_count = 1 for 20 * C_CLK_PERIOD;
      assert underflow_count = 1
        report "late TX refill did not report exactly one underflow"
        severity failure;
    end procedure;

    procedure check_underflow(
      constant master_tx                : in std_logic_vector;
      constant expected_rx_count        : in natural;
      constant expected_underflow_count : in natural
    ) is
      variable v_master_rx : std_logic_vector(g_data_width - 1 downto 0);
      variable v_zero      : std_logic_vector(g_data_width - 1 downto 0);
    begin
      v_zero := (others => '0');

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

      wait until received_count = expected_rx_count for 20 * C_CLK_PERIOD;
      assert received_count = expected_rx_count
        report "RX word was not reported during the underflow test"
        severity failure;
      assert received_data = master_tx
        report "parallel RX mismatch during the underflow test"
        severity failure;
    end procedure;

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
    check_late_refill(
      C_SLAVE_TX_1, C_SLAVE_TX_2,
      C_MASTER_TX_1, C_MASTER_TX_2, C_MASTER_TX_1, 7
    );
    check_underflow(C_MASTER_TX_2, 8, 2);

    report "PASS: mode=" & integer'image(g_mode) &
      ", msb_first=" & boolean'image(g_msb_first) &
      ", width=" & integer'image(g_data_width) &
      ", ssel_active_level=" & std_logic'image(g_ssel_active_level)
      severity note;
    finish;
  end process stimulus;
end architecture tb;
