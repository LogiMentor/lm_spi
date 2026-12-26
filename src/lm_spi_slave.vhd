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
    g_data_width        : positive  := 32;
    g_msb_first         : boolean   := true;
    g_cpol              : std_logic := '0';
    g_cpha              : std_logic := '0';
    g_ssel_active_level : std_logic := '0'
  );
  port (
    -- Clock and reset
    clk_i   : in std_logic;
    rst_n_i : in std_logic;

    -- SPI interface
    spi_ssel_i : in  std_logic;
    spi_sck_i  : in  std_logic;
    spi_mosi_i : in  std_logic;
    spi_miso_o : out std_logic;

    -- Application TX interface
    tx_data_i      : in  std_logic_vector(g_data_width - 1 downto 0);
    tx_valid_i     : in  std_logic;
    tx_ready_o     : out std_logic;
    tx_underflow_o : out std_logic;

    -- Application RX interface
    rx_data_o  : out std_logic_vector(g_data_width - 1 downto 0);
    rx_valid_o : out std_logic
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
  signal s_tx_load_toggle : std_logic; -- a word was accepted into the mailbox
  signal s_tx_req_toggle  : std_logic; -- the accepted word is visible to the SPI domain
  signal s_tx_req_d       : std_logic;
  signal s_tx_req_d2      : std_logic;
  signal s_tx_ack_toggle  : std_logic;
  signal s_tx_ack_d       : std_logic;
  signal s_tx_ack_d2      : std_logic;

  -- Slave select and the pending first-word decision, observed in clk_i.
  signal s_ssel_d      : std_logic;
  signal s_ssel_d2     : std_logic;
  signal s_tx_first_d  : std_logic;
  signal s_tx_first_d2 : std_logic;

  signal s_tx_underflow_toggle : std_logic;
  signal s_tx_underflow_d      : std_logic;
  signal s_tx_underflow_d2     : std_logic;
  signal s_tx_underflow_d3     : std_logic;

  -- internal state signals
  signal s_rx_cnt : unsigned(f_ceil_log2(g_data_width) - 1 downto 0);
  signal s_tx_cnt : unsigned(f_ceil_log2(g_data_width) - 1 downto 0);
  -- shift register
  signal s_rx_sh_reg : std_logic_vector(g_data_width - 1 downto 0);
  -- latched received data
  signal s_rx_data_recvd : std_logic_vector(g_data_width - 1 downto 0);
  -- buffered TX data signals for register and combinatorial stages
  signal s_di_reg        : std_logic_vector(g_data_width - 1 downto 0);
  signal s_tx_data_reg   : std_logic_vector(g_data_width - 1 downto 0);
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
  attribute ASYNC_REG of s_ssel_d : signal is "TRUE";
  attribute ASYNC_REG of s_ssel_d2 : signal is "TRUE";
  attribute ASYNC_REG of s_tx_first_d : signal is "TRUE";
  attribute ASYNC_REG of s_tx_first_d2 : signal is "TRUE";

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
    elsif g_cpha = '0' and tx_cnt = g_data_width - 1 then
      -- The last CPHA=0 change edge ends the current word. Do not consume
      -- the next mailbox entry until its first bit has actually been sampled.
      tx_started <= '0';
      tx_cnt     <= (tx_cnt'range => '0');
    elsif g_cpha = '1' and tx_cnt = g_data_width - 1 then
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

    if ssel = g_ssel_active_level then
      v_word_start :=
        (g_cpha = '0' and tx_started = '0') or
        (g_cpha = '1' and
          (tx_started = '0' or tx_cnt = g_data_width - 1));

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
  assert g_data_width >= 8
    report "SPI transfer width needs to be 8 bits minimum"
    severity failure;

  assert g_ssel_active_level = '0' or g_ssel_active_level = '1'
    report "g_ssel_active_level must be '0' or '1'"
    severity failure;

  assert g_cpol = '0' or g_cpol = '1'
    report "g_cpol must be '0' or '1'"
    severity failure;

  assert g_cpha = '0' or g_cpha = '1'
    report "g_cpha must be '0' or '1'"
    severity failure;

  -- Release MISO when this slave is not selected so multiple slaves may share
  -- the same bus.
  spi_miso_o <= s_spi_miso when spi_ssel_i = g_ssel_active_level else 'Z';

  --=============================================================================================
  --  REGISTER TRANSFER PROCESSES
  --=============================================================================================
  gen_rx_rising : if C_SHIFT_EDGE = '1' generate
    proc_rx_shift : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_active_level then
        s_rx_cnt    <= (others => '0');
        s_rx_sh_reg <= (others => '0');
      elsif rising_edge(spi_sck_i) then
        if not g_msb_first then
          s_rx_sh_reg(g_data_width - 1)          <= spi_mosi_i;
          s_rx_sh_reg(g_data_width - 2 downto 0) <= s_rx_sh_reg(g_data_width - 1 downto 1);
        else
          s_rx_sh_reg(0)                         <= spi_mosi_i;
          s_rx_sh_reg(g_data_width - 1 downto 1) <= s_rx_sh_reg(g_data_width - 2 downto 0);
        end if;

        if s_rx_cnt = g_data_width - 1 then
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
        if spi_ssel_i = g_ssel_active_level and s_rx_cnt = g_data_width - 1 then
          if not g_msb_first then
            s_rx_data_recvd <= spi_mosi_i & s_rx_sh_reg(g_data_width - 1 downto 1);
          else
            s_rx_data_recvd <= s_rx_sh_reg(g_data_width - 2 downto 0) & spi_mosi_i;
          end if;
          s_rx_toggle <= not s_rx_toggle;
        end if;
      end if;
    end process proc_rx_result;
  end generate gen_rx_rising;

  gen_rx_falling : if C_SHIFT_EDGE = '0' generate
    proc_rx_shift : process(spi_sck_i, spi_ssel_i, rst_n_i)
    begin
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_active_level then
        s_rx_cnt    <= (others => '0');
        s_rx_sh_reg <= (others => '0');
      elsif falling_edge(spi_sck_i) then
        if not g_msb_first then
          s_rx_sh_reg(g_data_width - 1)          <= spi_mosi_i;
          s_rx_sh_reg(g_data_width - 2 downto 0) <= s_rx_sh_reg(g_data_width - 1 downto 1);
        else
          s_rx_sh_reg(0)                         <= spi_mosi_i;
          s_rx_sh_reg(g_data_width - 1 downto 1) <= s_rx_sh_reg(g_data_width - 2 downto 0);
        end if;

        if s_rx_cnt = g_data_width - 1 then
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
        if spi_ssel_i = g_ssel_active_level and s_rx_cnt = g_data_width - 1 then
          if not g_msb_first then
            s_rx_data_recvd <= spi_mosi_i & s_rx_sh_reg(g_data_width - 1 downto 1);
          else
            s_rx_data_recvd <= s_rx_sh_reg(g_data_width - 2 downto 0) & spi_mosi_i;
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
        rx_data_o  <= (others => '0');
        rx_valid_o <= '0';
      else
        if s_rx_toggle_d2 /= s_rx_toggle_d3 then
          rx_data_o  <= s_rx_data_recvd;
          rx_valid_o <= '1';
        else
          rx_valid_o <= '0';
        end if;
      end if;
    end if;
  end process proc_rx_data;


  --=============================================================================================
  --  TX Transmitter Section
  --=============================================================================================
  -- The source mailbox is written only while empty. Its data remains stable
  -- until the SPI domain acknowledges that it has captured the whole word.
  --
  -- The SPI domain has no clock edge on which to synchronize the request for
  -- the first word. The request therefore stops changing before the first SCK
  -- edge: a word accepted after selection is observed stays in the mailbox
  -- until the first-word decision, or deselection, is observed. This needs the
  -- minimum select-to-SCK interval defined in README.md.
  proc_tx_interface : process(clk_i)
    variable v_load_toggle : std_logic;
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_di_reg         <= (others => '0');
        s_tx_load_toggle <= '0';
        s_tx_req_toggle  <= '0';
      else
        v_load_toggle := s_tx_load_toggle;
        if tx_valid_i = '1' and s_tx_load_toggle = s_tx_ack_d2 then
          if g_msb_first then
            s_di_reg <= f_swap_bits(tx_data_i);
          else
            s_di_reg <= tx_data_i;
          end if;
          v_load_toggle := not s_tx_load_toggle;
        end if;
        s_tx_load_toggle <= v_load_toggle;

        if s_ssel_d2 /= g_ssel_active_level or s_tx_first_d2 = '0' then
          s_tx_req_toggle <= v_load_toggle;
        end if;
      end if;
    end if;
  end process proc_tx_interface;

  tx_ready_o <= '1' when s_tx_load_toggle = s_tx_ack_d2 else '0';

  -- Synchronize the transaction state that holds the first-word request.
  -- Deselection sets s_tx_first_word. Both paths have therefore stopped
  -- releasing requests two clk_i edges after the one that samples selection.
  proc_resync_tx_hold : process(clk_i)
  begin
    if rising_edge(clk_i) then
      if rst_n_i = '0' then
        s_ssel_d      <= not g_ssel_active_level;
        s_ssel_d2     <= not g_ssel_active_level;
        s_tx_first_d  <= '1';
        s_tx_first_d2 <= '1';
      else
        s_ssel_d      <= spi_ssel_i;
        s_ssel_d2     <= s_ssel_d;
        s_tx_first_d  <= s_tx_first_word;
        s_tx_first_d2 <= s_tx_first_d;
      end if;
    end if;
  end process proc_resync_tx_hold;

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
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_active_level then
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
      if rst_n_i = '0' or spi_ssel_i /= g_ssel_active_level then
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
    if spi_ssel_i = g_ssel_active_level then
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
