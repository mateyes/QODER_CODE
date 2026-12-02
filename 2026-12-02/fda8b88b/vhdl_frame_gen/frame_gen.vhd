--------------------------------------------------------------------------------
-- 文件名  : frame_gen.vhd
-- 功能    : 32 位计数器(0~10000 循环)控制产生帧长为 32 的帧数据
--           cnt = 1           : 0x1A
--           cnt = 2           : 0xCF
--           cnt = 3           : 0xFC
--           cnt = 4           : 0x1D
--           cnt = 5           : 8 位帧计数器(0~255 循环, 每帧加 1)
--           cnt = 6 ~ 32      : 0x00 ~ 0x1A
--           cnt = 0, 33~10000 : 帧间隔, frame_valid = '0', frame_data = 0x00
-- 说明    : 计数器每完成一个 0~10000 计数周期输出一帧,
--           帧周期 = 10001 个时钟, 帧内 32 个字节连续输出(每时钟 1 字节)
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity frame_gen is
  port (
    clk         : in  std_logic;                       -- 系统时钟
    rst_n       : in  std_logic;                       -- 异步复位, 低有效
    cnt_o       : out std_logic_vector(31 downto 0);   -- 32 位计数器当前值(观测)
    frame_data  : out std_logic_vector(7 downto 0);    -- 帧数据
    frame_valid : out std_logic;                       -- 帧内数据有效
    frame_start : out std_logic                        -- 帧起始指示(cnt = 1)
  );
end entity frame_gen;

architecture rtl of frame_gen is

  constant CNT_MAX   : natural := 10000;  -- 计数器循环上限
  constant FRAME_LEN : natural := 32;     -- 帧长(字节)

  signal cnt_r        : unsigned(31 downto 0) := (others => '0');
  signal frm_cnt_r    : unsigned(7 downto 0)  := (others => '0');
  signal frame_data_r : std_logic_vector(7 downto 0);

begin

  ------------------------------------------------------------------------------
  -- 32 位计数器: 0 ~ CNT_MAX 循环计数
  ------------------------------------------------------------------------------
  p_cnt : process (clk, rst_n)
  begin
    if rst_n = '0' then
      cnt_r <= (others => '0');
    elsif rising_edge(clk) then
      if cnt_r = CNT_MAX then
        cnt_r <= (others => '0');
      else
        cnt_r <= cnt_r + 1;
      end if;
    end if;
  end process p_cnt;

  ------------------------------------------------------------------------------
  -- 帧计数器: 每输出完一帧(到达 cnt = 32 之后)加 1, 8 位自然回绕(0~255)
  ------------------------------------------------------------------------------
  p_frm_cnt : process (clk, rst_n)
  begin
    if rst_n = '0' then
      frm_cnt_r <= (others => '0');
    elsif rising_edge(clk) then
      if cnt_r = FRAME_LEN then
        frm_cnt_r <= frm_cnt_r + 1;
      end if;
    end if;
  end process p_frm_cnt;

  ------------------------------------------------------------------------------
  -- 帧数据选择(组合逻辑, 与 cnt 同拍输出)
  ------------------------------------------------------------------------------
  p_frame_data : process (cnt_r, frm_cnt_r)
  begin
    case to_integer(cnt_r) is
      when 1       => frame_data_r <= x"1A";
      when 2       => frame_data_r <= x"CF";
      when 3       => frame_data_r <= x"FC";
      when 4       => frame_data_r <= x"1D";
      when 5       => frame_data_r <= std_logic_vector(frm_cnt_r);
      when 6 to 32 => frame_data_r <= std_logic_vector(to_unsigned(to_integer(cnt_r) - 6, 8));
      when others  => frame_data_r <= (others => '0');
    end case;
  end process p_frame_data;

  ------------------------------------------------------------------------------
  -- 输出
  ------------------------------------------------------------------------------
  cnt_o       <= std_logic_vector(cnt_r);
  frame_data  <= frame_data_r;
  frame_valid <= '1' when (cnt_r >= 1 and cnt_r <= FRAME_LEN) else '0';
  frame_start <= '1' when cnt_r = 1 else '0';

end architecture rtl;
