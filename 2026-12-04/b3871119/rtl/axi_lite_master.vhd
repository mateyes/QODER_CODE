--------------------------------------------------------------------------------
-- File     : rtl/axi_lite_master.vhd
-- Function : AXI4-Lite master controller for TEMAC MDIO setup and 32-word readback
-- Standard : VHDL-2008 (IEEE.NUMERIC_STD, std_logic / std_logic_vector only)
-- Reference: "MAC IP AXI4-Lite Control Interface.pdf" Table 12 / 40~43 / 76
--
-- Operation sequence (see requirements document, Chapter 4):
--   A1 : write 0x500 = 0x00000059   (MDIO Enable=1, Clock Divide=25)
--   A2 : write 0x508 = 0x11223344   (write data low 16 bits = 0x3344)
--   A3 : write 0x504 = 0x07004800   (PHYAD=7, REGAD=0, OP=01 write, Initiate=1)
--   A4 : poll-read 0x50C until RDATA(16)=1 (wait for the real MDIO write of A3)
--   B  : loop for n = 0..31:
--        write 0x504 = (PHYAD<<24)|(n<<16)|(10<<14)|(1<<11)
--        poll-read 0x50C until bit16=1 (at most G_POLL_MAX times)
--        store RDATA(15:0) into o_mdio_reg_data(16*n+15 downto 16*n)
--
-- Implementation notes:
--   * single-process Moore FSM, all AXI outputs are registered
--   * VALID is held until the READY handshake and never derived from READY
--   * AW/W channels are issued in the same cycle, handshakes tracked separately
--   * no WSTRB signal (matches the TEMAC management interface)
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity axi_lite_master is
  generic (
    G_PHYAD    : std_logic_vector(4 downto 0) := "00111"; -- TX_PHYAD, default PHY address 7
    G_POLL_MAX : integer := 64                            -- max poll count per MDIO ready
  );
  port (
    clk              : in  std_logic;                      -- main clock 100 MHz
    resetn           : in  std_logic;                      -- active-low asynchronous reset
    start            : in  std_logic;                      -- single-cycle pulse, starts the sequence
    busy             : out std_logic;                      -- 1 while the sequence is running
    done             : out std_logic;                      -- completion pulse (1 clock cycle wide)
    error            : out std_logic;                      -- error flag (sticky, cleared by a new start)

    -- AXI4-Lite master interface (12-bit address, accesses 0x500 ~ 0x50C only)
    m_axi_awaddr     : out std_logic_vector(11 downto 0);
    m_axi_awvalid    : out std_logic;
    m_axi_awready    : in  std_logic;
    m_axi_wdata      : out std_logic_vector(31 downto 0);
    m_axi_wvalid     : out std_logic;
    m_axi_wready     : in  std_logic;
    m_axi_bresp      : in  std_logic_vector(1 downto 0);
    m_axi_bvalid     : in  std_logic;
    m_axi_bready     : out std_logic;
    m_axi_araddr     : out std_logic_vector(11 downto 0);
    m_axi_arvalid    : out std_logic;
    m_axi_arready    : in  std_logic;
    m_axi_rdata      : in  std_logic_vector(31 downto 0);
    m_axi_rresp      : in  std_logic_vector(1 downto 0);
    m_axi_rvalid     : in  std_logic;
    m_axi_rready     : out std_logic;

    -- read results: 16-bit data of TX_REGAD=n at (16*n+15 downto 16*n)
    o_mdio_reg_data  : out std_logic_vector(511 downto 0)
  );
end entity axi_lite_master;

architecture rtl of axi_lite_master is

  ----------------------------------------------------------------------------
  -- TEMAC MDIO register addresses (12-bit AXI address)
  ----------------------------------------------------------------------------
  constant C_ADDR_SETUP : std_logic_vector(11 downto 0) := x"500"; -- MDIO Setup
  constant C_ADDR_CTRL  : std_logic_vector(11 downto 0) := x"504"; -- MDIO Control
  constant C_ADDR_WDATA : std_logic_vector(11 downto 0) := x"508"; -- MDIO Write Data
  constant C_ADDR_RDATA : std_logic_vector(11 downto 0) := x"50C"; -- MDIO Read Data

  ----------------------------------------------------------------------------
  -- phase A write values
  ----------------------------------------------------------------------------
  constant C_SETUP_VAL : std_logic_vector(31 downto 0) := x"00000059";
  constant C_WDATA_VAL : std_logic_vector(31 downto 0) := x"11223344";
  constant C_CTRL_VAL  : std_logic_vector(31 downto 0) := x"07004800";

  constant C_RESP_OKAY : std_logic_vector(1 downto 0) := "00";

  ----------------------------------------------------------------------------
  -- state encoding (constants, per requirements 4.3; S_WAIT_RDY is the a4_phase flag;
  -- S_POLL_CHK / S_STORE are merged into S_RD_RESP)
  ----------------------------------------------------------------------------
  constant S_IDLE     : std_logic_vector(2 downto 0) := "000"; -- wait for start
  constant S_WR_ISSUE : std_logic_vector(2 downto 0) := "001"; -- issue write (AW+W)
  constant S_WR_RESP  : std_logic_vector(2 downto 0) := "010"; -- wait for B response
  constant S_RD_ISSUE : std_logic_vector(2 downto 0) := "011"; -- issue read (AR+RREADY)
  constant S_RD_RESP  : std_logic_vector(2 downto 0) := "100"; -- sample R, check bit16
  constant S_DONE     : std_logic_vector(2 downto 0) := "101"; -- completion pulse
  constant S_ERROR    : std_logic_vector(2 downto 0) := "110"; -- error halt

  signal state : std_logic_vector(2 downto 0);

  signal wr_job   : integer range 0 to 3;   -- 0/1/2 = the three phase-A writes; 3 = read-loop control write
  signal n_reg    : integer range 0 to 31;  -- current TX_REGAD
  signal poll_cnt : integer range 0 to G_POLL_MAX; -- MDIO ready poll counter
  signal a4_phase : std_logic;              -- '1' = in the A4 wait phase
  signal aw_got   : std_logic;              -- write address channel handshaken
  signal w_got    : std_logic;              -- write data channel handshaken

  -- output registers (drive the ports directly)
  signal r_awaddr  : std_logic_vector(11 downto 0);
  signal r_awvalid : std_logic;
  signal r_wdata   : std_logic_vector(31 downto 0);
  signal r_wvalid  : std_logic;
  signal r_bready  : std_logic;
  signal r_araddr  : std_logic_vector(11 downto 0);
  signal r_arvalid : std_logic;
  signal r_rready  : std_logic;

  signal reg_data : std_logic_vector(511 downto 0);

  ----------------------------------------------------------------------------
  -- build the MDIO read control word: PHYAD<<24 | REGAD<<16 | OP="10" | Initiate=1
  ----------------------------------------------------------------------------
  function f_ctrl_rd(n : integer; phyad : std_logic_vector(4 downto 0))
    return std_logic_vector is
    variable v : std_logic_vector(31 downto 0);
  begin
    -- (n<<16) | OP="10" (bit15=1) | Initiate=1 (bit11=1) = 0x0000_8800
    v := std_logic_vector(shift_left(to_unsigned(n, 32), 16)) or x"00008800";
    v(28 downto 24) := phyad; -- TX_PHYAD
    return v;
  end function f_ctrl_rd;

begin

  ----------------------------------------------------------------------------
  -- port drivers
  ----------------------------------------------------------------------------
  m_axi_awaddr    <= r_awaddr;
  m_axi_awvalid   <= r_awvalid;
  m_axi_wdata     <= r_wdata;
  m_axi_wvalid    <= r_wvalid;
  m_axi_bready    <= r_bready;
  m_axi_araddr    <= r_araddr;
  m_axi_arvalid   <= r_arvalid;
  m_axi_rready    <= r_rready;
  o_mdio_reg_data <= reg_data;

  ----------------------------------------------------------------------------
  -- main state machine
  ----------------------------------------------------------------------------
  p_fsm : process (clk)
  begin
    if resetn = '0' then
      state     <= S_IDLE;
      wr_job    <= 0;
      n_reg     <= 0;
      poll_cnt  <= 0;
      a4_phase  <= '0';
      aw_got    <= '0';
      w_got     <= '0';
      r_awaddr  <= (others => '0');
      r_awvalid <= '0';
      r_wdata   <= (others => '0');
      r_wvalid  <= '0';
      r_bready  <= '0';
      r_araddr  <= (others => '0');
      r_arvalid <= '0';
      r_rready  <= '0';
      reg_data  <= (others => '0');
      busy      <= '0';
      done      <= '0';
      error     <= '0';

    elsif rising_edge(clk) then

      done <= '0'; -- done is a single-cycle pulse: cleared by default, set in S_DONE

      case state is

        ------------------------------------------------------------------
        -- idle: wait for the start pulse
        ------------------------------------------------------------------
        when S_IDLE =>
          if start = '1' then
            busy      <= '1';
            error     <= '0';
            reg_data  <= (others => '0');
            wr_job    <= 0;
            aw_got    <= '0';
            w_got     <= '0';
            n_reg     <= 0;
            poll_cnt  <= 0;
            a4_phase  <= '0';
            r_awaddr  <= C_ADDR_SETUP;
            r_wdata   <= C_SETUP_VAL;
            r_awvalid <= '1';
            r_wvalid  <= '1';
            state     <= S_WR_ISSUE;
          end if;

        ------------------------------------------------------------------
        -- write issue: AW / W channel handshakes
        ------------------------------------------------------------------
        when S_WR_ISSUE =>
          if r_awvalid = '1' and m_axi_awready = '1' then
            r_awvalid <= '0';
            aw_got    <= '1';
          end if;
          if r_wvalid = '1' and m_axi_wready = '1' then
            r_wvalid <= '0';
            w_got    <= '1';
          end if;
          if (aw_got = '1' or (r_awvalid = '1' and m_axi_awready = '1')) and
             (w_got  = '1' or (r_wvalid  = '1' and m_axi_wready  = '1')) then
            r_bready <= '1';
            state    <= S_WR_RESP;
          end if;

        ------------------------------------------------------------------
        -- write response: check BRESP and advance to the next job per wr_job
        ------------------------------------------------------------------
        when S_WR_RESP =>
          if m_axi_bvalid = '1' then
            r_bready <= '0';
            if m_axi_bresp /= C_RESP_OKAY then
              error <= '1';
              busy  <= '0';
              state <= S_ERROR;
            else
              case wr_job is
                when 0 => -- A1 done -> A2
                  wr_job    <= 1;
                  aw_got    <= '0';
                  w_got     <= '0';
                  r_awaddr  <= C_ADDR_WDATA;
                  r_wdata   <= C_WDATA_VAL;
                  r_awvalid <= '1';
                  r_wvalid  <= '1';
                  state     <= S_WR_ISSUE;

                when 1 => -- A2 done -> A3
                  wr_job    <= 2;
                  aw_got    <= '0';
                  w_got     <= '0';
                  r_awaddr  <= C_ADDR_CTRL;
                  r_wdata   <= C_CTRL_VAL;
                  r_awvalid <= '1';
                  r_wvalid  <= '1';
                  state     <= S_WR_ISSUE;

                when 2 => -- A3 done -> A4 wait for MDIO ready
                  a4_phase  <= '1';
                  poll_cnt  <= 0;
                  r_araddr  <= C_ADDR_RDATA;
                  r_arvalid <= '1';
                  r_rready  <= '1';
                  state     <= S_RD_ISSUE;

                when others => -- job=3: control word written -> poll read data
                  poll_cnt  <= 0;
                  r_araddr  <= C_ADDR_RDATA;
                  r_arvalid <= '1';
                  r_rready  <= '1';
                  state     <= S_RD_ISSUE;
              end case;
            end if;
          end if;

        ------------------------------------------------------------------
        -- read issue: AR channel handshake
        ------------------------------------------------------------------
        when S_RD_ISSUE =>
          if r_arvalid = '1' and m_axi_arready = '1' then
            r_arvalid <= '0';
            state     <= S_RD_RESP;
          end if;

        ------------------------------------------------------------------
        -- read response: check RRESP and MDIO Ready (RDATA bit16)
        ------------------------------------------------------------------
        when S_RD_RESP =>
          if m_axi_rvalid = '1' then
            r_rready <= '0';
            if m_axi_rresp /= C_RESP_OKAY then
              error <= '1';
              busy  <= '0';
              state <= S_ERROR;
            elsif m_axi_rdata(16) = '1' then
              if a4_phase = '1' then
                -- A4 done -> first read-loop round (n=0)
                a4_phase  <= '0';
                n_reg     <= 0;
                poll_cnt  <= 0;
                wr_job    <= 3;
                aw_got    <= '0';
                w_got     <= '0';
                r_awaddr  <= C_ADDR_CTRL;
                r_wdata   <= f_ctrl_rd(0, G_PHYAD);
                r_awvalid <= '1';
                r_wvalid  <= '1';
                state     <= S_WR_ISSUE;
              else
                -- store the read data of this round (low 16 bits)
                reg_data(16 * n_reg + 15 downto 16 * n_reg) <= m_axi_rdata(15 downto 0);
                if n_reg = 31 then
                  busy  <= '0';
                  done  <= '1';
                  state <= S_DONE;
                else
                  n_reg     <= n_reg + 1;
                  poll_cnt  <= 0;
                  aw_got    <= '0';
                  w_got     <= '0';
                  r_awaddr  <= C_ADDR_CTRL;
                  r_wdata   <= f_ctrl_rd(n_reg + 1, G_PHYAD);
                  r_awvalid <= '1';
                  r_wvalid  <= '1';
                  state     <= S_WR_ISSUE;
                end if;
              end if;
            else
              -- MDIO ready not set: retry or time out
              if poll_cnt >= G_POLL_MAX - 1 then
                error <= '1';
                busy  <= '0';
                state <= S_ERROR;
              else
                poll_cnt  <= poll_cnt + 1;
                r_araddr  <= C_ADDR_RDATA;
                r_arvalid <= '1';
                r_rready  <= '1';
                state     <= S_RD_ISSUE;
              end if;
            end if;
          end if;

        ------------------------------------------------------------------
        -- done: return to IDLE
        ------------------------------------------------------------------
        when S_DONE =>
          -- clear address/data outputs before returning to IDLE
          r_awaddr <= (others => '0');
          r_wdata  <= (others => '0');
          r_araddr <= (others => '0');
          state    <= S_IDLE;

        ------------------------------------------------------------------
        -- error: keep outputs low, wait for a new start
        ------------------------------------------------------------------
        when S_ERROR =>
          r_awvalid <= '0';
          r_wvalid  <= '0';
          r_bready  <= '0';
          r_arvalid <= '0';
          r_rready  <= '0';
          if start = '1' then
            error     <= '0';
            busy      <= '1';
            reg_data  <= (others => '0');
            wr_job    <= 0;
            aw_got    <= '0';
            w_got     <= '0';
            n_reg     <= 0;
            poll_cnt  <= 0;
            a4_phase  <= '0';
            r_awaddr  <= C_ADDR_SETUP;
            r_wdata   <= C_SETUP_VAL;
            r_awvalid <= '1';
            r_wvalid  <= '1';
            state     <= S_WR_ISSUE;
          end if;

        ------------------------------------------------------------------
        -- illegal-state guard (unreachable): enter error halt
        ------------------------------------------------------------------
        when others =>
          error <= '1';
          busy  <= '0';
          state <= S_ERROR;

      end case;
    end if;
  end process p_fsm;

end architecture rtl;
