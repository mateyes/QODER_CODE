--------------------------------------------------------------------------------
-- File     : sim/axi_lite_slave_model.vhd
-- Function : AXI4-Lite slave behavioral model (simulation only, not synthesizable)
--            models the Xilinx TEMAC AXI4-Lite management interface and MDIO registers:
--              0x500  MDIO Setup Word   (bit6 Enable, bits5:0 Clock Divide)
--              0x504  MDIO Control Word (TX_PHYAD[28:24], TX_REGAD[20:16],
--                                        TX_OP[15:14], Initiate[11] WO,
--                                        MDIO Ready[7] RO)
--              0x508  MDIO Write Data   (low 16 bits valid)
--              0x50C  MDIO Read Data    (bit16 = Ready copy, bits15:0 data)
-- Standard : VHDL-2008
--
-- Behavior:
--   * each channel asserts READY/VALID after a generic delay (backpressure test)
--   * a write to 0x504 with Initiate=1 and MDIO Enable=1 starts one "MDIO transfer":
--     Ready stays low for LAT_MDIO cycles; on completion, for OP=10 (read), set
--     Read Data = 0xA500 + REGAD
--   * built-in AXI4-Lite protocol checks (VALID dropped without handshake,
--     address/data changed while VALID, new transaction before the previous completes);
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity axi_lite_slave_model is
  generic (
    LAT_AWREADY : integer := 2;  -- AWREADY response delay (cycles)
    LAT_WREADY  : integer := 2;  -- WREADY  response delay (cycles)
    LAT_BVALID  : integer := 2;  -- BVALID  response delay (cycles)
    LAT_ARREADY : integer := 2;  -- ARREADY response delay (cycles)
    LAT_RVALID  : integer := 3;  -- RVALID  response delay (cycles)
    LAT_MDIO    : integer := 20  -- duration of one MDIO transfer (cycles)
  );
  port (
    clk              : in  std_logic;
    resetn           : in  std_logic;

    -- AXI4-Lite slave interface (no WSTRB)
    s_axi_awaddr     : in  std_logic_vector(11 downto 0);
    s_axi_awvalid    : in  std_logic;
    s_axi_awready    : out std_logic;
    s_axi_wdata      : in  std_logic_vector(31 downto 0);
    s_axi_wvalid     : in  std_logic;
    s_axi_wready     : out std_logic;
    s_axi_bresp      : out std_logic_vector(1 downto 0);
    s_axi_bvalid     : out std_logic;
    s_axi_bready     : in  std_logic;
    s_axi_araddr     : in  std_logic_vector(11 downto 0);
    s_axi_arvalid    : in  std_logic;
    s_axi_arready    : out std_logic;
    s_axi_rdata      : out std_logic_vector(31 downto 0);
    s_axi_rresp      : out std_logic_vector(1 downto 0);
    s_axi_rvalid     : out std_logic;
    s_axi_rready     : in  std_logic;

    -- debug observation ports (for TB self-checks)
    o_reg_0500       : out std_logic_vector(31 downto 0); -- current Setup register value
    o_reg_0504       : out std_logic_vector(31 downto 0); -- current Control register value
    o_reg_0508       : out std_logic_vector(31 downto 0); -- current Write Data register value
    o_mdio_read_data : out std_logic_vector(15 downto 0); -- latest MDIO read data
    o_mdio_ready     : out std_logic;                     -- current MDIO Ready value
    o_prot_err_cnt   : out integer                        -- accumulated protocol violation count
  );
end entity axi_lite_slave_model;

architecture sim of axi_lite_slave_model is

  constant C_Z3  : std_logic_vector(2 downto 0)  := (others => '0');
  constant C_Z7  : std_logic_vector(6 downto 0)  := (others => '0');
  constant C_Z16 : std_logic_vector(15 downto 0) := (others => '0');
  constant C_Z25 : std_logic_vector(24 downto 0) := (others => '0');

  constant C_MDIO_BASE : unsigned(15 downto 0) := x"A500"; -- read-data model: 0xA500 + REGAD

  -- AW channel
  signal aw_ready_s   : std_logic := '0';
  signal aw_cntv      : integer := 0;
  signal aw_have      : std_logic := '0';
  signal aw_addr_lat  : std_logic_vector(11 downto 0) := (others => '0');
  signal aw_prev      : std_logic := '0';
  signal aw_hs_recent : std_logic := '0';
  signal aw_chk_addr  : std_logic_vector(11 downto 0) := (others => '0');

  -- W channel
  signal w_ready_s    : std_logic := '0';
  signal w_cntv       : integer := 0;
  signal w_have       : std_logic := '0';
  signal w_data_lat   : std_logic_vector(31 downto 0) := (others => '0');
  signal w_prev       : std_logic := '0';
  signal w_hs_recent  : std_logic := '0';
  signal w_chk_data   : std_logic_vector(31 downto 0) := (others => '0');

  -- B channel
  signal b_state      : integer range 0 to 2 := 0;
  signal b_cntv       : integer := 0;
  signal b_valid_s    : std_logic := '0';

  -- AR channel
  signal ar_ready_s   : std_logic := '0';
  signal ar_cntv      : integer := 0;
  signal ar_addr_lat  : std_logic_vector(11 downto 0) := (others => '0');
  signal ar_prev      : std_logic := '0';
  signal ar_hs_recent : std_logic := '0';
  signal ar_chk_addr  : std_logic_vector(11 downto 0) := (others => '0');

  -- R channel
  signal r_state      : integer range 0 to 2 := 0;
  signal r_cntv       : integer := 0;
  signal r_valid_s    : std_logic := '0';
  signal r_data_s     : std_logic_vector(31 downto 0) := (others => '0');

  -- register model
  signal mdio_en      : std_logic := '0';
  signal clk_div      : std_logic_vector(5 downto 0) := (others => '0');
  signal ctrl_phyad   : std_logic_vector(4 downto 0) := (others => '0');
  signal ctrl_regad   : std_logic_vector(4 downto 0) := (others => '0');
  signal ctrl_op      : std_logic_vector(1 downto 0) := (others => '0');
  signal write_data   : std_logic_vector(15 downto 0) := (others => '0');
  signal mdio_ready   : std_logic := '0';
  signal mdio_data    : std_logic_vector(15 downto 0) := (others => '0');
  signal mdio_timer   : integer := 0;
  signal pend_op      : std_logic_vector(1 downto 0) := (others => '0');
  signal pend_regad   : std_logic_vector(4 downto 0) := (others => '0');

  signal prot_err_w   : integer := 0; -- write-side protocol violation count
  signal prot_err_r   : integer := 0; -- read-side protocol violation count

begin

  ----------------------------------------------------------------------------
  -- port drivers
  ----------------------------------------------------------------------------
  s_axi_awready    <= aw_ready_s;
  s_axi_wready     <= w_ready_s;
  s_axi_bvalid     <= b_valid_s;
  s_axi_bresp      <= "00";            -- always OKAY
  s_axi_arready    <= ar_ready_s;
  s_axi_rvalid     <= r_valid_s;
  s_axi_rdata      <= r_data_s;
  s_axi_rresp      <= "00";            -- always OKAY

  o_reg_0500 <= C_Z25 & mdio_en & clk_div;
  o_reg_0504 <= C_Z3 & ctrl_phyad & C_Z3 & ctrl_regad & ctrl_op &
                "00" & '0' & C_Z3 & mdio_ready & C_Z7;
  o_reg_0508 <= C_Z16 & write_data;
  o_mdio_read_data <= mdio_data;
  o_mdio_ready     <= mdio_ready;
  o_prot_err_cnt   <= prot_err_w + prot_err_r;

  ----------------------------------------------------------------------------
  -- write side: AW / W / B channels + register side effects + MDIO transfer timer
  ----------------------------------------------------------------------------
  p_wr : process (clk)
    variable perr : integer;
  begin
    if resetn = '0' then
      aw_ready_s   <= '0';
      aw_cntv      <= 0;
      aw_have      <= '0';
      aw_addr_lat  <= (others => '0');
      aw_prev      <= '0';
      aw_hs_recent <= '0';
      aw_chk_addr  <= (others => '0');
      w_ready_s    <= '0';
      w_cntv       <= 0;
      w_have       <= '0';
      w_data_lat   <= (others => '0');
      w_prev       <= '0';
      w_hs_recent  <= '0';
      w_chk_data   <= (others => '0');
      b_state      <= 0;
      b_cntv       <= 0;
      b_valid_s    <= '0';
      mdio_en      <= '0';
      clk_div      <= (others => '0');
      ctrl_phyad   <= (others => '0');
      ctrl_regad   <= (others => '0');
      ctrl_op      <= (others => '0');
      write_data   <= (others => '0');
      mdio_ready   <= '0';
      mdio_data    <= (others => '0');
      mdio_timer   <= 0;
      pend_op      <= (others => '0');
      pend_regad   <= (others => '0');
      prot_err_w   <= 0;

    elsif rising_edge(clk) then
      perr := prot_err_w;

      ----------------------------------------------------------------
      -- MDIO transfer timer: set Ready on completion, fill Read Data for reads
      ----------------------------------------------------------------
      if mdio_timer > 0 then
        if mdio_timer = 1 then
          mdio_timer <= 0;
          mdio_ready <= '1';
          if pend_op = "10" then
            mdio_data <= std_logic_vector(C_MDIO_BASE + resize(unsigned(pend_regad), 16));
          end if;
        else
          mdio_timer <= mdio_timer - 1;
        end if;
      end if;

      ----------------------------------------------------------------
      -- AW channel: assert READY LAT_AWREADY cycles after VALID
      ----------------------------------------------------------------
      if s_axi_awvalid = '1' then
        if aw_ready_s = '0' and aw_have = '0' then
          if aw_cntv = 0 then
            aw_cntv <= LAT_AWREADY;
          elsif aw_cntv = 1 then
            aw_ready_s <= '1';
            aw_cntv    <= 0;
          else
            aw_cntv <= aw_cntv - 1;
          end if;
        end if;
        if aw_ready_s = '1' then
          aw_ready_s  <= '0';
          aw_have     <= '1';
          aw_addr_lat <= s_axi_awaddr;
        end if;
      end if;

      ----------------------------------------------------------------
      -- W channel: assert READY LAT_WREADY cycles after VALID
      ----------------------------------------------------------------
      if s_axi_wvalid = '1' then
        if w_ready_s = '0' and w_have = '0' then
          if w_cntv = 0 then
            w_cntv <= LAT_WREADY;
          elsif w_cntv = 1 then
            w_ready_s <= '1';
            w_cntv    <= 0;
          else
            w_cntv <= w_cntv - 1;
          end if;
        end if;
        if w_ready_s = '1' then
          w_ready_s  <= '0';
          w_have     <= '1';
          w_data_lat <= s_axi_wdata;
        end if;
      end if;

      ----------------------------------------------------------------
      -- B channel: write takes effect after both AW/W, BVALID after LAT_BVALID cycles
      ----------------------------------------------------------------
      case b_state is
        when 0 =>
          if aw_have = '1' and w_have = '1' then
            -- register write and side effects
            case aw_addr_lat is
              when x"500" =>
                mdio_en <= w_data_lat(6);
                clk_div <= w_data_lat(5 downto 0);
                if w_data_lat(6) = '1' then
                  if mdio_timer = 0 then
                    mdio_ready <= '1';
                  end if;
                else
                  mdio_ready <= '0';
                  mdio_timer <= 0;
                end if;
              when x"504" =>
                ctrl_phyad <= w_data_lat(28 downto 24);
                ctrl_regad <= w_data_lat(20 downto 16);
                ctrl_op    <= w_data_lat(15 downto 14);
                if w_data_lat(11) = '1' and mdio_en = '1' then
                  if mdio_timer = 0 and mdio_ready = '1' then
                    mdio_ready <= '0';
                    mdio_timer <= LAT_MDIO;
                    pend_op    <= w_data_lat(15 downto 14);
                    pend_regad <= w_data_lat(20 downto 16);
                  else
                    perr := perr + 1;
                    report "BFM WARNING: Initiate received while MDIO busy, ignored"
                      severity warning;
                  end if;
                end if;
              when x"508" =>
                write_data <= w_data_lat(15 downto 0);
              when others =>
                null;
            end case;
            b_cntv  <= LAT_BVALID;
            b_state <= 1;
          end if;
        when 1 =>
          if b_cntv = 1 then
            b_valid_s <= '1';
            b_state   <= 2;
          else
            b_cntv <= b_cntv - 1;
          end if;
        when 2 =>
          if s_axi_bready = '1' then
            b_valid_s <= '0';
            aw_have   <= '0';
            w_have    <= '0';
            b_state   <= 0;
          end if;
        when others =>
          b_state <= 0;
      end case;

      ----------------------------------------------------------------
      -- AW protocol checks
      ----------------------------------------------------------------
      if s_axi_awvalid = '1' then
        if aw_prev = '0' then
          if aw_have = '1' then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: new AW while previous write outstanding" severity error;
          end if;
          aw_chk_addr <= s_axi_awaddr;
        else
          if aw_chk_addr /= s_axi_awaddr then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: AWADDR changed while AWVALID high" severity error;
          end if;
        end if;
        if aw_ready_s = '1' then
          aw_hs_recent <= '1';
        end if;
      else
        if aw_prev = '1' and aw_hs_recent = '0' then
          perr := perr + 1;
          report "BFM PROTOCOL ERROR: AWVALID dropped without handshake" severity error;
        end if;
        if aw_prev = '1' then
          aw_hs_recent <= '0';
        end if;
      end if;
      aw_prev <= s_axi_awvalid;

      ----------------------------------------------------------------
      -- W protocol checks
      ----------------------------------------------------------------
      if s_axi_wvalid = '1' then
        if w_prev = '0' then
          if w_have = '1' then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: new W while previous write outstanding" severity error;
          end if;
          w_chk_data <= s_axi_wdata;
        else
          if w_chk_data /= s_axi_wdata then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: WDATA changed while WVALID high" severity error;
          end if;
        end if;
        if w_ready_s = '1' then
          w_hs_recent <= '1';
        end if;
      else
        if w_prev = '1' and w_hs_recent = '0' then
          perr := perr + 1;
          report "BFM PROTOCOL ERROR: WVALID dropped without handshake" severity error;
        end if;
        if w_prev = '1' then
          w_hs_recent <= '0';
        end if;
      end if;
      w_prev <= s_axi_wvalid;

      prot_err_w <= perr;
    end if;
  end process p_wr;

  ----------------------------------------------------------------------------
  -- read side: AR / R channels
  ----------------------------------------------------------------------------
  p_rd : process (clk)
    variable perr : integer;
    variable rv   : std_logic_vector(31 downto 0);
  begin
    if resetn = '0' then
      ar_ready_s   <= '0';
      ar_cntv      <= 0;
      ar_addr_lat  <= (others => '0');
      ar_prev      <= '0';
      ar_hs_recent <= '0';
      ar_chk_addr  <= (others => '0');
      r_state      <= 0;
      r_cntv       <= 0;
      r_valid_s    <= '0';
      r_data_s     <= (others => '0');
      prot_err_r   <= 0;

    elsif rising_edge(clk) then
      perr := prot_err_r;

      ----------------------------------------------------------------
      -- AR channel: assert READY LAT_ARREADY cycles after VALID
      ----------------------------------------------------------------
      if s_axi_arvalid = '1' then
        if ar_ready_s = '0' and r_state = 0 then
          if ar_cntv = 0 then
            ar_cntv <= LAT_ARREADY;
          elsif ar_cntv = 1 then
            ar_ready_s <= '1';
            ar_cntv    <= 0;
          else
            ar_cntv <= ar_cntv - 1;
          end if;
        end if;
        if ar_ready_s = '1' then
          ar_ready_s <= '0';
          if r_state = 0 then
            ar_addr_lat <= s_axi_araddr;
            r_cntv      <= LAT_RVALID;
            r_state     <= 1;
          else
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: new AR while previous read outstanding" severity error;
          end if;
        end if;
      end if;

      ----------------------------------------------------------------
      -- R channel: return read data after LAT_RVALID cycles
      ----------------------------------------------------------------
      case r_state is
        when 0 =>
          null;
        when 1 =>
          if r_cntv = 1 then
            rv := (others => '0');
            case ar_addr_lat is
              when x"500" =>
                rv(6)          := mdio_en;
                rv(5 downto 0) := clk_div;
              when x"504" =>
                rv(28 downto 24) := ctrl_phyad;
                rv(20 downto 16) := ctrl_regad;
                rv(15 downto 14) := ctrl_op;
                rv(7)            := mdio_ready;
              when x"508" =>
                rv(15 downto 0) := write_data;
              when x"50C" =>
                rv(16)          := mdio_ready;
                rv(15 downto 0) := mdio_data;
              when others =>
                null;
            end case;
            r_data_s  <= rv;
            r_valid_s <= '1';
            r_cntv    <= 0;
            r_state   <= 2;
          else
            r_cntv <= r_cntv - 1;
          end if;
        when 2 =>
          if s_axi_rready = '1' then
            r_valid_s <= '0';
            r_state   <= 0;
          end if;
        when others =>
          r_state <= 0;
      end case;

      ----------------------------------------------------------------
      -- AR protocol checks
      ----------------------------------------------------------------
      if s_axi_arvalid = '1' then
        if ar_prev = '0' then
          if r_state /= 0 then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: new AR while previous read outstanding" severity error;
          end if;
          ar_chk_addr <= s_axi_araddr;
        else
          if ar_chk_addr /= s_axi_araddr then
            perr := perr + 1;
            report "BFM PROTOCOL ERROR: ARADDR changed while ARVALID high" severity error;
          end if;
        end if;
        if ar_ready_s = '1' then
          ar_hs_recent <= '1';
        end if;
      else
        if ar_prev = '1' and ar_hs_recent = '0' then
          perr := perr + 1;
          report "BFM PROTOCOL ERROR: ARVALID dropped without handshake" severity error;
        end if;
        if ar_prev = '1' then
          ar_hs_recent <= '0';
        end if;
      end if;
      ar_prev <= s_axi_arvalid;

      prot_err_r <= perr;
    end if;
  end process p_rd;

end architecture sim;
