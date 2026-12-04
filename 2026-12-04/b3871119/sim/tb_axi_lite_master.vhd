--------------------------------------------------------------------------------
-- File     : sim/tb_axi_lite_master.vhd
-- Function : self-checking testbench
--            instantiates the DUT (axi_lite_master) and the slave BFM (axi_lite_slave_model),
--            generates the 100 MHz clock and reset, runs one full sequence, monitors AXI and does final checks
--
-- Self-checks (per requirements 7.3):
--   1) 35 write transactions; address/data sequence as expected
--   2) all reads access 0x50C, total >= 33
--   3) 0x500 readback = 0x00000059
--   4) 0x508 readback = 0x00003344
--   5) 0x504 readback = 0x071F8080 (control word of read #31)
--   6) o_mdio_reg_data slice n = 0xA500 + n (n = 0..31)
--   7) MDIO read data received by the BFM = 0xA51F
--   8) BFM protocol violation count = 0, DUT error = 0
--   9) busy / done timing: busy=0 at done, done width 1 cycle
--  10) 200 us global timeout watchdog
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_axi_lite_master is
end entity tb_axi_lite_master;

architecture sim of tb_axi_lite_master is

  constant C_CLK_PERIOD : time := 10 ns; -- 100 MHz

  signal clk    : std_logic := '0';
  signal resetn : std_logic := '0';
  signal start  : std_logic := '0';
  signal busy   : std_logic;
  signal done   : std_logic;
  signal dut_error : std_logic;

  -- AXI4-Lite interconnect signals
  signal awaddr  : std_logic_vector(11 downto 0);
  signal awvalid : std_logic;
  signal awready : std_logic;
  signal wdata   : std_logic_vector(31 downto 0);
  signal wvalid  : std_logic;
  signal wready  : std_logic;
  signal bresp   : std_logic_vector(1 downto 0);
  signal bvalid  : std_logic;
  signal bready  : std_logic;
  signal araddr  : std_logic_vector(11 downto 0);
  signal arvalid : std_logic;
  signal arready : std_logic;
  signal rdata   : std_logic_vector(31 downto 0);
  signal rresp   : std_logic_vector(1 downto 0);
  signal rvalid  : std_logic;
  signal rready  : std_logic;

  signal mdio_reg_data : std_logic_vector(511 downto 0);

  -- BFM observation signals
  signal bfm_reg0500  : std_logic_vector(31 downto 0);
  signal bfm_reg0504  : std_logic_vector(31 downto 0);
  signal bfm_reg0508  : std_logic_vector(31 downto 0);
  signal bfm_mdio_rd  : std_logic_vector(15 downto 0);
  signal bfm_mdio_rdy : std_logic;
  signal bfm_prot_err : integer;

  -- monitor statistics
  signal wr_cnt : integer := 0;
  signal rd_cnt : integer := 0;
  signal err_wr : integer := 0;
  signal err_rd : integer := 0;

begin

  ----------------------------------------------------------------------------
  -- DUT
  ----------------------------------------------------------------------------
  u_dut : entity work.axi_lite_master
    generic map (
      G_PHYAD    => "00111",
      G_POLL_MAX => 64
    )
    port map (
      clk             => clk,
      resetn          => resetn,
      start           => start,
      busy            => busy,
      done            => done,
      error           => dut_error,
      m_axi_awaddr    => awaddr,
      m_axi_awvalid   => awvalid,
      m_axi_awready   => awready,
      m_axi_wdata     => wdata,
      m_axi_wvalid    => wvalid,
      m_axi_wready    => wready,
      m_axi_bresp     => bresp,
      m_axi_bvalid    => bvalid,
      m_axi_bready    => bready,
      m_axi_araddr    => araddr,
      m_axi_arvalid   => arvalid,
      m_axi_arready   => arready,
      m_axi_rdata     => rdata,
      m_axi_rresp     => rresp,
      m_axi_rvalid    => rvalid,
      m_axi_rready    => rready,
      o_mdio_reg_data => mdio_reg_data
    );

  ----------------------------------------------------------------------------
  -- slave BFM
  ----------------------------------------------------------------------------
  u_bfm : entity work.axi_lite_slave_model
    port map (
      clk              => clk,
      resetn           => resetn,
      s_axi_awaddr     => awaddr,
      s_axi_awvalid    => awvalid,
      s_axi_awready    => awready,
      s_axi_wdata      => wdata,
      s_axi_wvalid     => wvalid,
      s_axi_wready     => wready,
      s_axi_bresp      => bresp,
      s_axi_bvalid     => bvalid,
      s_axi_bready     => bready,
      s_axi_araddr     => araddr,
      s_axi_arvalid    => arvalid,
      s_axi_arready    => arready,
      s_axi_rdata      => rdata,
      s_axi_rresp      => rresp,
      s_axi_rvalid     => rvalid,
      s_axi_rready     => rready,
      o_reg_0500       => bfm_reg0500,
      o_reg_0504       => bfm_reg0504,
      o_reg_0508       => bfm_reg0508,
      o_mdio_read_data => bfm_mdio_rd,
      o_mdio_ready     => bfm_mdio_rdy,
      o_prot_err_cnt   => bfm_prot_err
    );

  ----------------------------------------------------------------------------
  -- 100 MHz clock
  ----------------------------------------------------------------------------
  p_clk : process
  begin
    clk <= '0';
    wait for C_CLK_PERIOD / 2;
    clk <= '1';
    wait for C_CLK_PERIOD / 2;
  end process p_clk;

  ----------------------------------------------------------------------------
  -- stimulus: reset >= 5 cycles -> 2 idle cycles -> single-cycle start pulse
  ----------------------------------------------------------------------------
  p_stim : process
  begin
    resetn <= '0';
    start  <= '0';
    wait for 100 ns; -- hold reset for 10 clock cycles
    wait until rising_edge(clk);
    resetn <= '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    start <= '1';
    wait until rising_edge(clk);
    start <= '0';
    wait;
  end process p_stim;

  ----------------------------------------------------------------------------
  -- write monitor: AW / W handshake sequence checks
  ----------------------------------------------------------------------------
  p_wr_mon : process (clk)
    variable idx      : integer := 0;
    variable widx     : integer := 0;
    variable verr     : integer;
    variable exp_addr : std_logic_vector(11 downto 0);
    variable exp_data : std_logic_vector(31 downto 0);
    variable log_addr : std_logic_vector(11 downto 0);
  begin
    if rising_edge(clk) then
      verr := err_wr;

      -- AW handshake
      if awvalid = '1' and awready = '1' then
        if idx >= 35 then
          verr := verr + 1;
          report "WR MON: unexpected extra write address transaction" severity error;
        else
          if idx = 0 then
            exp_addr := x"500";
          elsif idx = 1 then
            exp_addr := x"508";
          else
            exp_addr := x"504";
          end if;
          if awaddr /= exp_addr then
            verr := verr + 1;
            report "WR MON: write #" & integer'image(idx) & " addr expected " &
                   to_hstring(exp_addr) & " got " & to_hstring(awaddr) severity error;
          end if;
        end if;
        idx := idx + 1;
        wr_cnt <= idx;
      end if;

      -- W handshake
      if wvalid = '1' and wready = '1' then
        if widx >= 35 then
          verr := verr + 1;
          report "WR MON: unexpected extra write data transaction" severity error;
        else
          if widx = 0 then
            exp_data := x"00000059";
            log_addr := x"500";
          elsif widx = 1 then
            exp_data := x"11223344";
            log_addr := x"508";
          elsif widx = 2 then
            exp_data := x"07004800";
            log_addr := x"504";
          else
            exp_data := std_logic_vector(to_unsigned(16#07008800# + (widx - 3) * 16#10000#, 32));
            log_addr := x"504";
          end if;
          if wdata /= exp_data then
            verr := verr + 1;
            report "WR MON: write #" & integer'image(widx) & " data expected " &
                   to_hstring(exp_data) & " got " & to_hstring(wdata) severity error;
          end if;
          report "WR addr=0x" & to_hstring(log_addr) & " data=0x" & to_hstring(wdata) severity note;
        end if;
        widx := widx + 1;
      end if;

      -- write response
      if bvalid = '1' and bready = '1' then
        report "BRESP=" & to_hstring(bresp) severity note;
        if bresp /= "00" then
          verr := verr + 1;
          report "WR MON: BRESP not OKAY" severity error;
        end if;
      end if;

      err_wr <= verr;
    end if;
  end process p_wr_mon;

  ----------------------------------------------------------------------------
  -- read monitor: AR / R handshake checks
  ----------------------------------------------------------------------------
  p_rd_mon : process (clk)
    variable cnt  : integer := 0;
    variable verr : integer;
  begin
    if rising_edge(clk) then
      verr := err_rd;

      if arvalid = '1' and arready = '1' then
        report "RD addr=0x" & to_hstring(araddr) severity note;
        if araddr /= x"50C" then
          verr := verr + 1;
          report "RD MON: read addr expected 50C got " & to_hstring(araddr) severity error;
        end if;
        cnt := cnt + 1;
        rd_cnt <= cnt;
      end if;

      if rvalid = '1' and rready = '1' then
        report "RDATA=0x" & to_hstring(rdata) & " RRESP=" & to_hstring(rresp) severity note;
        if rresp /= "00" then
          verr := verr + 1;
          report "RD MON: RRESP not OKAY" severity error;
        end if;
      end if;

      err_rd <= verr;
    end if;
  end process p_rd_mon;

  ----------------------------------------------------------------------------
  -- final check: wait for done, verify timing and all values, print TEST PASSED / FAILED
  ----------------------------------------------------------------------------
  p_chk : process (clk)
    variable phase : integer := 0;
    variable cnt   : integer := 0;
    variable width : integer := 0;
    variable fails : integer := 0;
    variable exp16 : std_logic_vector(15 downto 0);
  begin
    if rising_edge(clk) then
      case phase is

        -- 0: wait for start
        when 0 =>
          if start = '1' then
            phase := 1;
            cnt   := 0;
          end if;

        -- 1: wait for done (200 us timeout), busy must stay 1
        when 1 =>
          if done = '1' then
            width := 1;
            phase := 2;
          else
            if busy /= '1' then
              fails := fails + 1;
              report "CHECK FAILED: busy must be 1 during sequence" severity error;
            end if;
            cnt := cnt + 1;
            if cnt > 20000 then
              report "TEST FAILED: global timeout 200 us, done not seen" severity failure;
            end if;
          end if;

        -- 2: measure done pulse width (includes the sampling cycle, must be 1)
        when 2 =>
          if done = '1' then
            width := width + 1;
          else
            if width /= 1 then
              fails := fails + 1;
              report "CHECK FAILED: done pulse width expected 1 cycle, got " &
                     integer'image(width) severity error;
            end if;
            phase := 3;
            cnt   := 0;
          end if;

        -- 3: run all value checks after 3 stable cycles
        when 3 =>
          cnt := cnt + 1;
          if cnt = 3 then
            if bfm_reg0500 /= x"00000059" then
              fails := fails + 1;
              report "CHECK FAILED: 0x500 readback expected 00000059 got " &
                     to_hstring(bfm_reg0500) severity error;
            end if;
            if bfm_reg0508 /= x"00003344" then
              fails := fails + 1;
              report "CHECK FAILED: 0x508 readback expected 00003344 got " &
                     to_hstring(bfm_reg0508) severity error;
            end if;
            if bfm_reg0504 /= x"071F8080" then
              fails := fails + 1;
              report "CHECK FAILED: 0x504 readback expected 071F8080 got " &
                     to_hstring(bfm_reg0504) severity error;
            end if;
            if bfm_mdio_rd /= x"A51F" then
              fails := fails + 1;
              report "CHECK FAILED: BFM MDIO read data expected A51F got " &
                     to_hstring(bfm_mdio_rd) severity error;
            end if;
            if bfm_prot_err /= 0 then
              fails := fails + 1;
              report "CHECK FAILED: BFM protocol violation count expected 0, got " &
                     integer'image(bfm_prot_err) severity error;
            end if;
            if dut_error /= '0' then
              fails := fails + 1;
              report "CHECK FAILED: DUT error flag expected 0" severity error;
            end if;
            if wr_cnt /= 35 then
              fails := fails + 1;
              report "CHECK FAILED: write transaction count expected 35, got " & integer'image(wr_cnt) severity error;
            end if;
            if rd_cnt < 33 then
              fails := fails + 1;
              report "CHECK FAILED: read transaction count must be >= 33, got " & integer'image(rd_cnt) severity error;
            end if;

            for n in 0 to 31 loop
              exp16 := std_logic_vector(to_unsigned(16#A500# + n, 16));
              if mdio_reg_data(16 * n + 15 downto 16 * n) /= exp16 then
                fails := fails + 1;
                report "CHECK FAILED: o_mdio_reg_data[" & integer'image(n) & "] expected " &
                       to_hstring(exp16) & " got " &
                       to_hstring(mdio_reg_data(16 * n + 15 downto 16 * n)) severity error;
              end if;
            end loop;

            if fails = 0 and err_wr = 0 and err_rd = 0 then
              report "TEST PASSED: 35 writes, " & integer'image(rd_cnt) &
                     " reads and 32 MDIO words verified" severity note;
              std.env.finish;
            else
              report "TEST FAILED: fails=" & integer'image(fails) &
                     " err_wr=" & integer'image(err_wr) &
                     " err_rd=" & integer'image(err_rd) severity failure;
            end if;
            phase := 4;
          end if;

        when others =>
          null;
      end case;
    end if;
  end process p_chk;

end architecture sim;
