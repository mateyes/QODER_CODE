--------------------------------------------------------------------------------
-- 文件名  : tb_frame_gen.vhd
-- 功能    : frame_gen 的自检测(testbench)
--           验证内容:
--             1) 32 位计数器在 0~10000 之间连续循环(10000 之后回 0)
--             2) cnt = 1/2/3/4 时帧数据分别为 0x1A/0xCF/0xFC/0x1D
--             3) cnt = 5 时数据为 8 位帧计数器, 每帧加 1(0~255 循环)
--             4) cnt = 6~32 时数据为 0x00~0x1A 递增
--             5) cnt 为 0 或 33~10000 时 frame_valid = '0', frame_data = 0x00
--             6) frame_start 仅在 cnt = 1 时为高
-- 用法    : 默认仿真 3 帧(约 200 us);
--           将 N_FRAMES 改为 258 可覆盖帧计数器 0xFF -> 0x00 的回绕
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_frame_gen is
  generic (
    N_FRAMES : natural := 3   -- 检查的帧数
  );
end entity tb_frame_gen;

architecture sim of tb_frame_gen is

  constant CLK_PERIOD   : time    := 10 ns;                -- 100 MHz
  constant CNT_MAX      : natural := 10000;
  constant FRAME_LEN    : natural := 32;
  constant FRAME_PERIOD : natural := CNT_MAX + 1;          -- 帧周期 = 10001 时钟
  constant SIM_TIME     : time    :=
      CLK_PERIOD * (5 + (N_FRAMES - 1) * FRAME_PERIOD + FRAME_LEN + 100);

  signal clk         : std_logic := '0';
  signal rst_n       : std_logic := '0';
  signal cnt_o       : std_logic_vector(31 downto 0);
  signal frame_data  : std_logic_vector(7 downto 0);
  signal frame_valid : std_logic;
  signal frame_start : std_logic;

  signal sim_done : boolean := false;

begin

  ------------------------------------------------------------------------------
  -- DUT
  ------------------------------------------------------------------------------
  u_dut : entity work.frame_gen
    port map (
      clk         => clk,
      rst_n       => rst_n,
      cnt_o       => cnt_o,
      frame_data  => frame_data,
      frame_valid => frame_valid,
      frame_start => frame_start
    );

  ------------------------------------------------------------------------------
  -- 时钟: 在 sim_done 后停止
  ------------------------------------------------------------------------------
  p_clk : process
  begin
    while not sim_done loop
      clk <= '0';
      wait for CLK_PERIOD / 2;
      clk <= '1';
      wait for CLK_PERIOD / 2;
    end loop;
    wait;
  end process p_clk;

  ------------------------------------------------------------------------------
  -- 复位: 5 个时钟后, 在下降沿释放(避免与上升沿竞争)
  ------------------------------------------------------------------------------
  p_reset : process
  begin
    rst_n <= '0';
    wait for CLK_PERIOD * 5;
    wait until falling_edge(clk);
    rst_n <= '1';
    wait;
  end process p_reset;

  ------------------------------------------------------------------------------
  -- 自检进程: 在每个下降沿采样(此时 DUT 输出已稳定)
  ------------------------------------------------------------------------------
  p_check : process
    variable frm_model : natural := 0;   -- 期望的帧计数器值
    variable prev_cnt  : natural := 0;   -- 上一采样点的计数器值
    variable cur_cnt   : natural;
    variable exp_data  : std_logic_vector(7 downto 0);
    variable n_checked : natural := 0;
    variable frames_seen : natural := 0;   -- 注意: 不能命名为 n_frames,
                                           -- VHDL 大小写不敏感, 会与泛型 N_FRAMES 同名
    variable n_errors  : natural := 0;
  begin
    wait until rst_n = '1';
    wait until falling_edge(clk);

    loop
      cur_cnt := to_integer(unsigned(cnt_o));

      -- 1) 计数器连续性: 0~10000 循环, 步进 1
      if prev_cnt = CNT_MAX then
        if cur_cnt /= 0 then
          report "CNT ERROR: expected 0 after 10000, got " &
                 integer'image(cur_cnt) severity error;
          n_errors := n_errors + 1;
        end if;
      elsif cur_cnt /= prev_cnt + 1 then
        report "CNT ERROR: expected " & integer'image(prev_cnt + 1) &
               ", got " & integer'image(cur_cnt) severity error;
        n_errors := n_errors + 1;
      end if;

      -- 2) 帧内(cnt = 1~32): 检查有效标志与数据映射
      if cur_cnt >= 1 and cur_cnt <= FRAME_LEN then
        if frame_valid /= '1' then
          report "VALID ERROR: frame_valid should be '1' at cnt=" &
                 integer'image(cur_cnt) severity error;
          n_errors := n_errors + 1;
        end if;

        case cur_cnt is
          when 1      => exp_data := x"1A";
          when 2      => exp_data := x"CF";
          when 3      => exp_data := x"FC";
          when 4      => exp_data := x"1D";
          when 5      => exp_data := std_logic_vector(to_unsigned(frm_model, 8));
          when others => exp_data := std_logic_vector(to_unsigned(cur_cnt - 6, 8));
        end case;

        if frame_data /= exp_data then
          report "DATA ERROR at cnt=" & integer'image(cur_cnt) &
                 ": expected " & integer'image(to_integer(unsigned(exp_data))) &
                 ", got " & integer'image(to_integer(unsigned(frame_data))) severity error;
          n_errors := n_errors + 1;
        end if;

        if cur_cnt = 1 then
          frames_seen := frames_seen + 1;
        end if;

      -- 3) 帧间隔: 有效标志应为 0, 数据应为 0x00
      else
        if frame_valid /= '0' then
          report "VALID ERROR: frame_valid should be '0' at cnt=" &
                 integer'image(cur_cnt) severity error;
          n_errors := n_errors + 1;
        end if;
        if frame_data /= x"00" then
          report "DATA ERROR: frame_data should be 0x00 outside frame, cnt=" &
                 integer'image(cur_cnt) severity error;
          n_errors := n_errors + 1;
        end if;
      end if;

      -- 4) frame_start 仅在 cnt = 1 时为高
      if (cur_cnt = 1 and frame_start /= '1') or
         (cur_cnt /= 1 and frame_start /= '0') then
        report "FRAME_START ERROR: wrong frame_start at cnt=" &
               integer'image(cur_cnt) severity error;
        n_errors := n_errors + 1;
      end if;

      -- 5) 帧计数器模型: DUT 在 cnt 32 -> 33 的时钟沿自增
      if prev_cnt = FRAME_LEN then
        frm_model := (frm_model + 1) mod 256;
      end if;

      n_checked := n_checked + 1;
      prev_cnt  := cur_cnt;

      -- 完成 N_FRAMES 帧(观察到第 N_FRAMES 次 cnt=32)后结束
      exit when frames_seen = N_FRAMES and cur_cnt = FRAME_LEN;

      wait until falling_edge(clk);
    end loop;

    -- 结果汇总
    report "==================================================" severity note;
    report "TB frame_gen finished." severity note;
    report "Checked samples : " & integer'image(n_checked) severity note;
    report "Frames observed : " & integer'image(frames_seen) severity note;
    if n_errors = 0 then
      report "RESULT: PASS - all checks succeeded." severity note;
    else
      report "RESULT: FAIL - " & integer'image(n_errors) & " error(s) found!" severity failure;
    end if;
    report "==================================================" severity note;

    sim_done <= true;
    wait;
  end process p_check;

  ------------------------------------------------------------------------------
  -- 超时看门狗
  ------------------------------------------------------------------------------
  p_watchdog : process
  begin
    wait for SIM_TIME;
    if not sim_done then
      report "TIMEOUT: testbench did not finish in time!" severity failure;
    end if;
    wait;
  end process p_watchdog;

end architecture sim;
