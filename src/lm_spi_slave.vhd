--=============================================================================
-- Copyright 2024-2026 LogiMentor Srl
-- SPDX-License-Identifier: Apache-2.0
--
-- Module Name : lm_spi_slave
-- Library     : -
-- Project     : -
-- Company     : LogiMentor Srl
-- Author      : ACA
-------------------------------------------------------------------------------
-- Description: SPI slave interface with toggle-based RX and TX clock-domain
-- crossings. clk_i shall be faster than spi_sck_i so consecutive completed
-- word events are observed without aliasing.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity lm_spi_slave is
  generic (
    -- active slave sel logic state
    g_ssel_level : std_logic := '0'; -- '0' active low ssel_n, '1' active high ssel
    -- shift direction: 0: LSB first, 1: MSB first
    g_shift_dir : natural range 0 to 1 := 1;
    -- Parallel word length
    g_n : positive := 32;
    -- SPI mode selection (mode 0 default)
    -- CPOL = clock polarity
    g_cpol : std_logic := '0';
    -- CPHA = clock phase
    g_cpha : std_logic := '0'
  );
  port (
    -- system clock
    clk_i : in std_logic;
    -- active-low reset; synchronous to clk_i and asynchronous to the SPI domain
    rst_n_i : in std_logic;
    ---- serial interface ----
    -- spi bus slave select line
    spi_ssel_i : in std_logic;
    -- spi bus sck clock (clocks the shift register core)
    spi_sck_i : in std_logic;
    -- spi bus mosi input
    spi_mosi_i : in std_logic;
    -- spi bus spi_miso_o output
    spi_miso_o : out std_logic;
    ---- parallel interface ----
    -- tx section ready to send another data
    ready_o : out std_logic;
    -- parallel load data in (clocked in on rising edge of clk_i)
    di_i : in std_logic_vector(g_n - 1 downto 0);
    -- user data write enable; accepted only while ready_o is high
    wren_i : in std_logic;
    -- one-clk_i-cycle pulse when an SPI word starts without queued TX data
    tx_underflow_o : out std_logic;
    -- do_o data valid strobe
    do_valid_o : out std_logic;
    -- parallel output
    do_o : out std_logic_vector(g_n - 1 downto 0)
  );
end entity lm_spi_slave;


architecture a_rtl of lm_spi_slave is

  function f_swap_bits (a : in std_logic_vector)
  return std_logic_vector is
  variable v_res : std_logic_vector(a'RANGE);
  alias aa       : std_logic_vector(a'reverse_range) is a;
begin
  for i in aa'range loop
    v_res(i) := aa(i);
  end loop;
  return v_res;
end;

function f_ceil_log2(n : natural) return natural is
  variable v_i, v_bitcount : natural;
begin
  if n = 1 then
    v_bitcount := 1;
  else
    v_i        := n-1;
    v_bitcount := 0;
    while (v_i > 0) loop
      v_bitcount := v_bitcount + 1;
      v_i        := to_integer(shift_right(to_unsigned(v_i, 32), 1));
    end loop;
  end if;
  return v_bitcount;
end;
  -- constants to control FlipFlop synthesis
  constant C_SHIFT_EDGE  : std_logic := (g_cpol xnor g_cpha); -- MOSI data is captured and shifted at this SCK edge
  constant C_CHANGE_EDGE : std_logic := (g_cpol xor g_cpha);  -- MISO data is updated at this SCK edge

  -- Each completed RX word toggles this bit. The toggle and its associated
  -- data remain stable across slave deselection until the next complete word.
  signal s_rx_toggle    : std_logic;
  signal s_rx_toggle_d  : std_logic;
  signal s_rx_toggle_d2 : std_logic;
  signal s_rx_toggle_d3 : std_logic;

  -- TX uses a one-entry source-domain mailbox. The request toggle crosses
  -- into the SPI domain and the acknowledgement toggle crosses back only
  -- after the complete multi-bit word has been captured.
  signal s_tx_req_toggle : std_logic;
  signal s_tx_req_d      : std_logic;
  signal s_tx_req_d2     : std_logic;
  signal s_tx_ack_toggle : std_logic;
  signal s_tx_ack_d      : std_logic;
  signal s_tx_ack_d2     : std_logic;

  signal s_tx_underflow_toggle : std_logic;
  signal s_tx_underflow_d      : std_logic;
  signal s_tx_underflow_d2     : std_logic;
  signal s_tx_underflow_d3     : std_logic;

  -- internal state signals
  signal s_rx_cnt : unsigned(f_ceil_log2(g_n) - 1 downto 0);
  signal s_tx_cnt : unsigned(f_ceil_log2(g_n) - 1 downto 0);
  -- shift register
  signal s_rx_sh_reg : std_logic_vector(g_n - 1 downto 0);
  -- latched received data
  signal s_rx_data_recvd : std_logic_vector(g_n - 1 downto 0);
  -- buffered di_i data signals for register and combinatorial stages
  signal s_di_reg        : std_logic_vector(g_n-1 downto 0);
  signal s_tx_data_reg   : std_logic_vector(g_n-1 downto 0);
  signal s_spi_miso      : std_logic;
  signal s_tx_started    : std_logic;
  signal s_tx_first_word : std_logic;

  attribute ASYNC_REG : string;
  attribute ASYNC_REG of s_rx_toggle_d : signal is "TRUE";
  attribute ASYNC_REG of s_rx_toggle_d2 : signal is "TRUE";
  attribute ASYNC_REG of s_tx_req_d : signal is "TRUE";
  attribute ASYNC_REG of s_tx_req_d2 : signal is "TRUE";
  attribute ASYNC_REG of s_tx_ack_d : signal is "TRUE";
  attribute ASYNC_REG of s_tx_ack_d2 : signal is "TRUE";
  attribute ASYNC_REG of s_tx_underflow_d : signal is "TRUE";
  attribute ASYNC_REG of s_tx_underflow_d2 : signal is "TRUE";

  procedure p_tx_state_edge(
    signal tx_cnt        : inout unsigned;
    signal tx_data_reg   : inout std_logic_vector;
    signal tx_started    : inout std_logic;
    signal tx_first_word : inout std_logic;
    signal di_reg        : in std_logic_vector;
    signal req_toggle    : in std_logic;
    signal req_d2        : in std_logic;
    signal ack_toggle    : in std_logic
  ) is
    variable v_pending : boolean;
  begin
    if tx_started = '0' then
      if tx_first_word = '1' then
        v_pending := req_toggle /= ack_toggle;
      else
        v_pending := req_d2 /= ack_toggle;
      end if;

      if v_pending then
        tx_data_reg <= di_reg;
      else
        tx_data_reg <= (tx_data_reg'range => '0');
      end if;

      tx_started    <= '1';
      tx_first_word <= '0';
      if g_cpha = '0' then
        tx_cnt <= to_unsigned(1, tx_cnt'length);
      else
        tx_cnt <= (tx_cnt'range => '0');
      end if;
    elsif g_cpha = '0' and tx_cnt = g_n-1 then
      -- The last CPHA=0 change edge ends the current word. Do not consume
      -- the next mailbox entry until its first bit has actually been sampled.
      tx_started <= '0';
      tx_cnt     <= (tx_cnt'range => '0');
    elsif g_cpha = '1' and tx_cnt = g_n-1 then
      v_pending := req_d2 /= ack_toggle;
      if v_pending then
        tx_data_reg <= di_reg;
      else
        tx_data_reg <= (tx_data_reg'range => '0');
      end if;
      tx_cnt <= (tx_cnt'range => '0');
    else
      tx_cnt <= tx_cnt + 1;
    end if;
  end procedure;

  procedure p_tx_cdc_edge(
    signal req_d            : inout std_logic;
    signal req_d2           : inout std_logic;
    signal ack_toggle       : inout std_logic;
    signal underflow_toggle : inout std_logic;
    signal req_toggle       : in std_logic;
    signal tx_cnt           : in unsigned;
    signal tx_started       : in std_logic;
    signal tx_first_word    : in std_logic;
    signal ssel             : in std_logic
  ) is
    variable v_word_start : boolean;
    variable v_pending    : boolean;
  begin
    req_d  <= req_toggle;
    req_d2 <= req_d;

    if ssel = g_ssel_level then
      v_word_start :=
        (g_cpha = '0' and tx_started = '0') or
        (g_cpha = '1' and
          (tx_started = '0' or tx_cnt = g_n-1));

      if v_word_start then
        if tx_started = '0' and tx_first_word = '1' then
          v_pending := req_toggle /= ack_toggle;
          if v_pending then
            ack_toggle <= req_toggle;
          end if;
        else
          v_pending := req_d2 /= ack_toggle;
          if v_pending then
            ack_toggle <= req_d2;
          end if;
        end if;

        if not v_pending then
          underflow_toggle <= not underflow_toggle;
        end if;
      end if;
    end if;
  end procedure;

begin
  --=============================================================================================
  --  GENERICS CONSTRAINTS CHECKING
  --=============================================================================================
  -- minimum SPI transfer length is 8 bits
  assert g_n >= 8
    report "SPI transfer width needs to be 8 bits minimum"
    severity failure;

  assert g_ssel_level = '0' or g_ssel_level = '1'
    report "g_ssel_level must be '0' or '1'"
    severity failure;

  assert g_cpol = '0' or g_cpol = '1'
    report "g_cpol must be '0' or '1'"
    severity failure;

  assert g_cpha = '0' or g_cpha = '1'
    report "g_cpha must be '0' or '1'"
    severity failure;

  -- Release MISO when this slave is not selected so multiple slaves may share
  -- the same bus.
  spi_miso_o <= s_spi_miso when spi_ssel_i = g_ssel_level else 'Z';

  --=============================================================================================
  --  REGISTER TRANSFER PROCESSES
  --=============================================================================================
  gen_rx_rising : if C_SHIFT_EDGE = '1' generate
    proc_rx_shift : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_level then
        s_rx_cnt    <= (others => '0');
        s_rx_sh_reg <= (others => '0');
      elsif rising_edge(spi_sck_i) then
        if g_shift_dir = 0 then
          s_rx_sh_reg(g_n-1)            <= spi_mosi_i;
          s_rx_sh_reg(g_n - 2 downto 0) <= s_rx_sh_reg(g_n - 1 downto 1);
        else
          s_rx_sh_reg(0)                <= spi_mosi_i;
          s_rx_sh_reg(g_n - 1 downto 1) <= s_rx_sh_reg(g_n - 2 downto 0);
        end if;

        if s_rx_cnt = g_n-1 then
          s_rx_cnt <= (others => '0');
        else
          s_rx_cnt <= s_rx_cnt + 1;
        end if;
      end if;
    end process proc_rx_shift;

    proc_rx_result : process(spi_sck_i, rst_n_i)
    begin
      if rst_n_i = '0' then
        s_rx_data_recvd <= (others => '0');
        s_rx_toggle     <= '0';
      elsif rising_edge(spi_sck_i) then
        if spi_ssel_i = g_ssel_level and s_rx_cnt = g_n-1 then
          if g_shift_dir = 0 then
            s_rx_data_recvd <= spi_mosi_i & s_rx_sh_reg(g_n - 1 downto 1);
          else
            s_rx_data_recvd <= s_rx_sh_reg(g_n - 2 downto 0) & spi_mosi_i;
          end if;
          s_rx_toggle <= not s_rx_toggle;
        end if;
      end if;
    end process proc_rx_result;
  end generate gen_rx_rising;

  gen_rx_falling : if C_SHIFT_EDGE = '0' generate
    proc_rx_shift : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_level then
        s_rx_cnt    <= (others => '0');
        s_rx_sh_reg <= (others => '0');
      elsif falling_edge(spi_sck_i) then
        if g_shift_dir = 0 then
          s_rx_sh_reg(g_n-1)            <= spi_mosi_i;
          s_rx_sh_reg(g_n - 2 downto 0) <= s_rx_sh_reg(g_n - 1 downto 1);
        else
          s_rx_sh_reg(0)                <= spi_mosi_i;
          s_rx_sh_reg(g_n - 1 downto 1) <= s_rx_sh_reg(g_n - 2 downto 0);
        end if;

        if s_rx_cnt = g_n-1 then
          s_rx_cnt <= (others => '0');
        else
          s_rx_cnt <= s_rx_cnt + 1;
        end if;
      end if;
    end process proc_rx_shift;

    proc_rx_result : process(spi_sck_i, rst_n_i)
    begin
      if rst_n_i = '0' then
        s_rx_data_recvd <= (others => '0');
        s_rx_toggle     <= '0';
      elsif falling_edge(spi_sck_i) then
        if spi_ssel_i = g_ssel_level and s_rx_cnt = g_n-1 then
          if g_shift_dir = 0 then
            s_rx_data_recvd <= spi_mosi_i & s_rx_sh_reg(g_n - 1 downto 1);
          else
            s_rx_data_recvd <= s_rx_sh_reg(g_n - 2 downto 0) & spi_mosi_i;
          end if;
          s_rx_toggle <= not s_rx_toggle;
        end if;
      end if;
    end process proc_rx_result;
  end generate gen_rx_falling;

  -- Synchronize the completed-word toggle into the system clock domain.
  proc_resync_rxtoggle : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_rx_toggle_d  <= '0';
        s_rx_toggle_d2 <= '0';
        s_rx_toggle_d3 <= '0';
      else
        s_rx_toggle_d  <= s_rx_toggle;
        s_rx_toggle_d2 <= s_rx_toggle_d;
        s_rx_toggle_d3 <= s_rx_toggle_d2;
      end if;
    end if;
  end process proc_resync_rxtoggle;

  -- receiver data register, data latched on rx done signal
  proc_rx_data : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        do_o       <= (others => '0');
        do_valid_o <= '0';
      else
        if s_rx_toggle_d2 /= s_rx_toggle_d3 then
          do_o       <= s_rx_data_recvd;
          do_valid_o <= '1';
        else
          do_valid_o <= '0';
        end if;
      end if;
    end if;
  end process proc_rx_data;


  --=============================================================================================
  --  TX Transmitter Section
  --=============================================================================================
  -- The source mailbox is written only while empty. Its data remains stable
  -- until the SPI domain acknowledges that it has captured the whole word.
  proc_tx_interface : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_di_reg        <= (others => '0');
        s_tx_req_toggle <= '0';
      else
        if wren_i = '1' and s_tx_req_toggle = s_tx_ack_d2 then
          if g_shift_dir = 1 then
            s_di_reg <= f_swap_bits(di_i);
          else
            s_di_reg <= di_i;
          end if;
          s_tx_req_toggle <= not s_tx_req_toggle;
        end if;
      end if;
    end if;
  end process proc_tx_interface;

  ready_o <= '1' when s_tx_req_toggle = s_tx_ack_d2 else '0';

  -- Synchronize the acknowledgement and underflow event into clk_i.
  proc_resync_tx_status : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_tx_ack_d          <= '0';
        s_tx_ack_d2         <= '0';
        s_tx_underflow_d    <= '0';
        s_tx_underflow_d2   <= '0';
        s_tx_underflow_d3   <= '0';
        tx_underflow_o      <= '0';
      else
        s_tx_ack_d        <= s_tx_ack_toggle;
        s_tx_ack_d2       <= s_tx_ack_d;
        s_tx_underflow_d  <= s_tx_underflow_toggle;
        s_tx_underflow_d2 <= s_tx_underflow_d;
        s_tx_underflow_d3 <= s_tx_underflow_d2;
        tx_underflow_o    <= s_tx_underflow_d2 xor s_tx_underflow_d3;
      end if;
    end if;
  end process proc_resync_tx_status;

  -- SPI TX registers change directly on the selected SCK edge. Conditional
  -- generate statements keep spi_sck_i on clock pins without derived clocks.
  gen_tx_change_rising : if C_CHANGE_EDGE = '1' generate
    proc_tx_cdc : process(spi_sck_i, rst_n_i)
    begin
      if rst_n_i = '0' then
        s_tx_req_d            <= '0';
        s_tx_req_d2           <= '0';
        s_tx_ack_toggle       <= '0';
        s_tx_underflow_toggle <= '0';
      elsif rising_edge(spi_sck_i) then
        p_tx_cdc_edge(
          s_tx_req_d, s_tx_req_d2, s_tx_ack_toggle,
          s_tx_underflow_toggle, s_tx_req_toggle, s_tx_cnt,
          s_tx_started, s_tx_first_word, spi_ssel_i
        );
      end if;
    end process proc_tx_cdc;

    proc_tx_registers : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_level then
        s_tx_cnt        <= (others => '0');
        s_tx_data_reg   <= (others => '0');
        s_tx_started    <= '0';
        s_tx_first_word <= '1';
      elsif rising_edge(spi_sck_i) then
        p_tx_state_edge(
          s_tx_cnt, s_tx_data_reg, s_tx_started, s_tx_first_word,
          s_di_reg, s_tx_req_toggle, s_tx_req_d2, s_tx_ack_toggle
        );
      end if;
    end process proc_tx_registers;
  end generate gen_tx_change_rising;

  gen_tx_change_falling : if C_CHANGE_EDGE = '0' generate
    proc_tx_cdc : process(spi_sck_i, rst_n_i)
    begin
      if rst_n_i = '0' then
        s_tx_req_d            <= '0';
        s_tx_req_d2           <= '0';
        s_tx_ack_toggle       <= '0';
        s_tx_underflow_toggle <= '0';
      elsif falling_edge(spi_sck_i) then
        p_tx_cdc_edge(
          s_tx_req_d, s_tx_req_d2, s_tx_ack_toggle,
          s_tx_underflow_toggle, s_tx_req_toggle, s_tx_cnt,
          s_tx_started, s_tx_first_word, spi_ssel_i
        );
      end if;
    end process proc_tx_cdc;

    proc_tx_registers : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_level then
        s_tx_cnt        <= (others => '0');
        s_tx_data_reg   <= (others => '0');
        s_tx_started    <= '0';
        s_tx_first_word <= '1';
      elsif falling_edge(spi_sck_i) then
        p_tx_state_edge(
          s_tx_cnt, s_tx_data_reg, s_tx_started, s_tx_first_word,
          s_di_reg, s_tx_req_toggle, s_tx_req_d2, s_tx_ack_toggle
        );
      end if;
    end process proc_tx_registers;
  end generate gen_tx_change_falling;

  proc_tx_gen : process(
    spi_ssel_i, s_tx_started, s_tx_first_word,
    s_tx_req_toggle, s_tx_ack_toggle, s_tx_req_d2,
    s_di_reg, s_tx_data_reg, s_tx_cnt
  )
    variable v_pending : boolean;
  begin
    s_spi_miso <= '0';
    if spi_ssel_i = g_ssel_level then
      if g_cpha = '0' and s_tx_started = '0' then
        if s_tx_first_word = '1' then
          v_pending := s_tx_req_toggle /= s_tx_ack_toggle;
        else
          v_pending := s_tx_req_d2 /= s_tx_ack_toggle;
        end if;

        if v_pending then
          s_spi_miso <= s_di_reg(0);
        end if;
      elsif s_tx_started = '1' then
        s_spi_miso <= s_tx_data_reg(to_integer(s_tx_cnt));
      end if;
    end if;
  end process proc_tx_gen;

end architecture a_rtl;
