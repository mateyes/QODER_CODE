--------------------------------------------------------------------------------
-- 文件名   : rtl/axi_lite_master.vhd
-- 功能     : AXI4-Lite 主机控制器，完成 TEMAC MDIO 寄存器配置与 32 路读回
-- 标准     : VHDL-2008（IEEE.NUMERIC_STD，仅使用 std_logic / std_logic_vector）
-- 参考     : 《MAC IP核中的AXI LITE控制接口.pdf》Table 12 / 40~43 / 76
--
-- 操作序列（详见需求文档 第 4 章）：
--   A1 : 写 0x500 = 0x00000059   （MDIO Enable=1，Clock Divide=25）
--   A2 : 写 0x508 = 0x11223344   （写数据低 16 位 = 0x3344）
--   A3 : 写 0x504 = 0x07004800   （PHYAD=7，REGAD=0，OP=01 写，Initiate=1）
--   A4 : 轮询读 0x50C 直到 RDATA(16)=1（等待 A3 的真实 MDIO 写完成）
--   B  : 对 n = 0..31 循环：
--        写 0x504 = (PHYAD<<24)|(n<<16)|(10<<14)|(1<<11)
--        轮询读 0x50C 直到 bit16=1（最多 G_POLL_MAX 次）
--        保存 RDATA(15:0) 到 o_mdio_reg_data(16*n+15 downto 16*n)
--
-- 实现要点：
--   * 单进程 Moore 型状态机，全部 AXI 输出均为寄存器输出
--   * VALID 一旦拉高保持到 READY 握手，不依赖 READY 产生
--   * 写地址/写数据双通道同拍发起，分别记录握手完成标志
--   * 无 WSTRB 信号（与 TEMAC 管理接口一致）
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity axi_lite_master is
  generic (
    G_PHYAD    : std_logic_vector(4 downto 0) := "00111"; -- TX_PHYAD，默认 PHY 地址 7
    G_POLL_MAX : integer := 64                            -- 单次 MDIO ready 最大轮询次数
  );
  port (
    clk              : in  std_logic;                      -- 主时钟 100 MHz
    resetn           : in  std_logic;                      -- 低有效异步复位
    start            : in  std_logic;                      -- 单周期脉冲，启动序列
    busy             : out std_logic;                      -- 序列执行中为 1
    done             : out std_logic;                      -- 完成脉冲（宽度 1 个时钟周期）
    error            : out std_logic;                      -- 错误标志（粘滞，重新 start 清除）

    -- AXI4-Lite 主机接口（12 位地址，仅访问 0x500 ~ 0x50C）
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

    -- 读结果：TX_REGAD=n 的 16 位数据位于 (16*n+15 downto 16*n)
    o_mdio_reg_data  : out std_logic_vector(511 downto 0)
  );
end entity axi_lite_master;

architecture rtl of axi_lite_master is

  ----------------------------------------------------------------------------
  -- TEMAC MDIO 寄存器地址（12 位 AXI 地址）
  ----------------------------------------------------------------------------
  constant C_ADDR_SETUP : std_logic_vector(11 downto 0) := x"500"; -- MDIO Setup
  constant C_ADDR_CTRL  : std_logic_vector(11 downto 0) := x"504"; -- MDIO Control
  constant C_ADDR_WDATA : std_logic_vector(11 downto 0) := x"508"; -- MDIO Write Data
  constant C_ADDR_RDATA : std_logic_vector(11 downto 0) := x"50C"; -- MDIO Read Data

  ----------------------------------------------------------------------------
  -- 阶段 A 写入值
  ----------------------------------------------------------------------------
  constant C_SETUP_VAL : std_logic_vector(31 downto 0) := x"00000059";
  constant C_WDATA_VAL : std_logic_vector(31 downto 0) := x"11223344";
  constant C_CTRL_VAL  : std_logic_vector(31 downto 0) := x"07004800";

  constant C_RESP_OKAY : std_logic_vector(1 downto 0) := "00";

  ----------------------------------------------------------------------------
  -- 状态编码（常量定义，对应需求文档 4.3；S_WAIT_RDY 由 a4_phase 标志实现，
  -- S_POLL_CHK / S_STORE 的处理合并在 S_RD_RESP 内）
  ----------------------------------------------------------------------------
  constant S_IDLE     : std_logic_vector(2 downto 0) := "000"; -- 等待 start
  constant S_WR_ISSUE : std_logic_vector(2 downto 0) := "001"; -- 发起写（AW+W）
  constant S_WR_RESP  : std_logic_vector(2 downto 0) := "010"; -- 等待 B 响应
  constant S_RD_ISSUE : std_logic_vector(2 downto 0) := "011"; -- 发起读（AR+RREADY）
  constant S_RD_RESP  : std_logic_vector(2 downto 0) := "100"; -- 采样 R，检查 bit16
  constant S_DONE     : std_logic_vector(2 downto 0) := "101"; -- 完成脉冲
  constant S_ERROR    : std_logic_vector(2 downto 0) := "110"; -- 错误停机

  signal state : std_logic_vector(2 downto 0);

  signal wr_job   : integer range 0 to 3;   -- 0/1/2=阶段A三次写；3=读循环控制字写
  signal n_reg    : integer range 0 to 31;  -- 当前 TX_REGAD
  signal poll_cnt : integer range 0 to G_POLL_MAX; -- MDIO ready 轮询计数
  signal a4_phase : std_logic;              -- '1' 表示处于 A4 等待阶段
  signal aw_got   : std_logic;              -- 写地址通道已握手
  signal w_got    : std_logic;              -- 写数据通道已握手

  -- 输出寄存器（直接驱动端口）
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
  -- 构造 MDIO 读控制字：PHYAD<<24 | REGAD<<16 | OP="10" | Initiate=1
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
  -- 端口驱动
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
  -- 主状态机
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

      done <= '0'; -- done 为单周期脉冲：默认清零，进入 S_DONE 时置 1

      case state is

        ------------------------------------------------------------------
        -- 空闲：等待启动脉冲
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
        -- 写事务发起：AW / W 双通道握手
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
        -- 写响应：检查 BRESP 并按 wr_job 进入下一事务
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
                when 0 => -- A1 完成 -> A2
                  wr_job    <= 1;
                  aw_got    <= '0';
                  w_got     <= '0';
                  r_awaddr  <= C_ADDR_WDATA;
                  r_wdata   <= C_WDATA_VAL;
                  r_awvalid <= '1';
                  r_wvalid  <= '1';
                  state     <= S_WR_ISSUE;

                when 1 => -- A2 完成 -> A3
                  wr_job    <= 2;
                  aw_got    <= '0';
                  w_got     <= '0';
                  r_awaddr  <= C_ADDR_CTRL;
                  r_wdata   <= C_CTRL_VAL;
                  r_awvalid <= '1';
                  r_wvalid  <= '1';
                  state     <= S_WR_ISSUE;

                when 2 => -- A3 完成 -> A4 等待 MDIO ready
                  a4_phase  <= '1';
                  poll_cnt  <= 0;
                  r_araddr  <= C_ADDR_RDATA;
                  r_arvalid <= '1';
                  r_rready  <= '1';
                  state     <= S_RD_ISSUE;

                when others => -- job=3：控制字写完成 -> 轮询读数据
                  poll_cnt  <= 0;
                  r_araddr  <= C_ADDR_RDATA;
                  r_arvalid <= '1';
                  r_rready  <= '1';
                  state     <= S_RD_ISSUE;
              end case;
            end if;
          end if;

        ------------------------------------------------------------------
        -- 读事务发起：AR 通道握手
        ------------------------------------------------------------------
        when S_RD_ISSUE =>
          if r_arvalid = '1' and m_axi_arready = '1' then
            r_arvalid <= '0';
            state     <= S_RD_RESP;
          end if;

        ------------------------------------------------------------------
        -- 读响应：检查 RRESP 与 MDIO Ready（RDATA bit16）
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
                -- A4 完成 -> 读循环第一轮（n=0）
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
                -- 保存本轮读数据（低 16 位）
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
              -- MDIO ready 未置位：重试或超时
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
        -- 完成：返回 IDLE
        ------------------------------------------------------------------
        when S_DONE =>
          -- 返回空闲前清零地址/数据输出（IDLE 输出要求）
          r_awaddr <= (others => '0');
          r_wdata  <= (others => '0');
          r_araddr <= (others => '0');
          state    <= S_IDLE;

        ------------------------------------------------------------------
        -- 错误：输出保持低，等待重新 start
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
        -- 非法状态防护（不可达）：进入错误停机
        ------------------------------------------------------------------
        when others =>
          error <= '1';
          busy  <= '0';
          state <= S_ERROR;

      end case;
    end if;
  end process p_fsm;

end architecture rtl;
