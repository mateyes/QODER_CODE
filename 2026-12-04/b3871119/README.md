# AXI-Lite 主机控制器（TEMAC MDIO 配置/读回）设计与仿真使用说明

本工程按《AXI_AGENT需求.md》生成，实现一个 AXI4-Lite 主机控制器：对 Xilinx TEMAC
管理接口依次完成 MDIO 初始化、写数据、发起一次 MDIO 写传输，然后循环读取 32 个
MDIO 寄存器并输出 512 位结果向量。工程同时提供从机行为模型（BFM）、自检测试平台
（TB）与一键运行脚本。

---

## 1. 交付文件

| 文件 | 设计单元 | 说明 |
|---|---|---|
| `rtl/axi_lite_master.vhd` | `axi_lite_master` | AXI4-Lite 主机控制器（可综合，单状态机） |
| `sim/axi_lite_slave_model.vhd` | `axi_lite_slave_model` | 从机行为模型（仿真专用，模拟 TEMAC MDIO 寄存器） |
| `sim/tb_axi_lite_master.vhd` | `tb_axi_lite_master` | 自检测试平台（无端口） |
| `sim/run_modelsim.do` | — | ModelSim/QuestaSim 一键运行脚本 |
| `sim/run_xsim.tcl` | — | Vivado xsim 运行脚本 |

目录结构：

```
b3871119/
├── README.md                      ← 本文件
├── rtl/
│   └── axi_lite_master.vhd
└── sim/
    ├── axi_lite_slave_model.vhd
    ├── tb_axi_lite_master.vhd
    ├── run_modelsim.do
    └── run_xsim.tcl
```

---

## 2. 环境要求

- 全部源码为 **VHDL-2008**（使用 `ieee.numeric_std`、`to_hstring`、`std.env.finish`）。
- 仅依赖 IEEE 标准库，不依赖任何厂商原语，可移植到任意 VHDL-2008 工具。
- 目标工具：
  - Vivado 2018.3 及以上（`xvhdl -2008` / `xelab` / `xsim`）——**已用 Vivado 2018.3
    在本机完成干净编译与仿真验证，结果 TEST PASSED**；
  - ModelSim SE/PE / QuestaSim 10.5 及以上（`vcom -2008`）——脚本已提供但未实测。
- 注意：`report` 语句中的字符串一律使用 **ASCII 英文**。Vivado xvhdl 会拒绝字符串
  字面量中的非 ASCII 字符（VRFC 10-488），VHDL 注释中保留中文不受影响。

---

## 3. 设计说明（rtl/axi_lite_master.vhd）

### 3.1 接口与参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `G_PHYAD` | `"00111"`（PHY 7） | MDIO 控制字 TX_PHYAD[28:24] |
| `G_POLL_MAX` | `64` | 单次 MDIO ready 最大轮询次数，超限判定超时 |

端口要点：

- `start`：单周期脉冲启动；`busy` 执行期间为 1；`done` 完成脉冲（宽度 1 拍）；`error` 粘滞错误标志（重新 `start` 清除）。
- AXI4-Lite：12 位地址、32 位数据、**无 WSTRB**；`awlen/awsize` 等突发信号不存在（Lite 协议）。
- `o_mdio_reg_data`：512 位结果向量，`TX_REGAD=n` 的 16 位数据位于 `(16*n+15 downto 16*n)`。

### 3.2 操作序列

| 步骤 | 操作 | 说明 |
|---|---|---|
| A1 | 写 `0x500 = 0x00000059` | MDIO Enable=1，Clock Divide=25（100 MHz 下 MDC≈1.92 MHz） |
| A2 | 写 `0x508 = 0x11223344` | 写数据寄存器低 16 位 = `0x3344` |
| A3 | 写 `0x504 = 0x07004800` | PHYAD=7、REGAD=0、OP=01（写）、Initiate=1 → 触发真实 MDIO 写传输 |
| A4 | 轮询读 `0x50C` 直到 `RDATA(16)=1` | 等待 A3 的 MDIO 写完成，避免后续发起冲突 |
| B  | 对 n=0..31 循环 | ① 写 `0x504 = 0x0700_8800 + n*0x10000`（PHYAD=7、REGAD=n、OP=10 读、Initiate=1）② 轮询读 `0x50C` 直到 `bit16=1`（≤`G_POLL_MAX` 次）③ 保存 `RDATA(15:0)` 到结果向量第 n 段 |

读控制字构造（函数 `f_ctrl_rd`）：

```
CTRL_RD(n) = (G_PHYAD<<24) | (n<<16) | (2<<14) | (1<<11)
```

### 3.3 状态机

| 状态 | 功能 | 转移 |
|---|---|---|
| `S_IDLE` | 等待启动脉冲 | `start=1` → `S_WR_ISSUE`（发起 A1） |
| `S_WR_ISSUE` | AW/W 双通道握手（同拍发起，分别记录完成标志） | 双通道均握手 → `S_WR_RESP` |
| `S_WR_RESP` | 等待 `BVALID`，检查 `BRESP` | OKAY → 按 `wr_job` 推进（A2/A3/A4/读循环）；非 OKAY → `S_ERROR` |
| `S_RD_ISSUE` | AR + RREADY 同拍发出，等待握手 | 握手完成 → `S_RD_RESP` |
| `S_RD_RESP` | 采样 `RVALID`，检查 `RRESP` 与 `RDATA(16)`（含 `S_POLL_CHK`/`S_STORE` 的轮询计数与保存逻辑） | `bit16=1`：A4 阶段 → 进入读循环第一轮；读循环 → 存数并推进 n（n=31 时 `done`）；`bit16=0` → 重试或超时（→ `S_ERROR`）；RRESP 非 OKAY → `S_ERROR` |
| `S_DONE` | 输出 `done` 后返回空闲 | → `S_IDLE` |
| `S_ERROR` | 错误停机，输出保持低 | `start=1` → 重新从 A1 开始 |

状态编码使用 3 位常量（`S_IDLE="000"` … `S_ERROR="110"`），`case` 语句含 `when others` 防护分支（转入 `S_ERROR`）。

### 3.4 AXI4-Lite 实现要点

- 所有 AXI 输出均为寄存器输出（`r_*` 信号直接驱动端口）。
- VALID 拉高后保持到对应 READY 握手，不依赖 READY 产生。
- 非流水设计：任一时刻最多一笔写在途、一笔读在途，天然满足“单未完成事务”约束。
- `BREADY` 在 AW/W 握手完成后置起直到 B 握手；`RREADY` 随 AR 发起置起直到 R 握手。
- VALID 期间地址/数据保持稳定；每次握手后撤销 VALID。
- `BRESP/RRESP ≠ "00"` 视为错误，进入 `S_ERROR`。

---

## 4. 仿真平台说明

### 4.1 结构

```
tb_axi_lite_master
 ├── u_dut : axi_lite_master          （G_PHYAD="00111"，G_POLL_MAX=64）
 ├── u_bfm : axi_lite_slave_model     （默认延迟参数）
 ├── p_clk    : 100 MHz 时钟（10 ns）
 ├── p_stim   : 复位 100 ns → 空闲 2 拍 → start 单周期脉冲
 ├── p_wr_mon : AW/W/B 握手监视与序列检查，打印 WR addr/data、BRESP
 ├── p_rd_mon : AR/R 握手监视，打印 RD addr、RDATA/RRESP
 └── p_chk    : done 捕获、busy/done 时序检查、200 µs 看门狗、全部数值终检
```

### 4.2 BFM 寄存器模型（sim/axi_lite_slave_model.vhd）

| 地址 | 读回值 | 写行为 |
|---|---|---|
| `0x500` | `{25'h0, mdio_en, clk_div}` | 存 bit6（Enable）、bits5:0（Divide）；Enable=1 时 ready=1，Enable=0 时 ready=0 |
| `0x504` | `{3'h0, phyad, 3'h0, regad, op, 2'h0, 1'b0, 3'h0, mdio_ready, 7'h0}` | 存 PHYAD/REGAD/OP；`Initiate=1` 且 Enable=1 时启动一次 MDIO 传输：ready 拉低 `LAT_MDIO` 拍，完成后 OP=10 置 `mdio_data = 0xA500 + REGAD`，ready 拉回 1 |
| `0x508` | `{16'h0, write_data}` | 存低 16 位 |
| `0x50C` | `{15'h0, mdio_ready, mdio_data}` | 只读；bit16 为 ready 副本 |
| 其他 | `0x00000000` | 忽略 |

### 4.3 BFM 延迟参数（generic）

| 参数 | 默认 | 行为 |
|---|---|---|
| `LAT_AWREADY` | 2 | 检测到 `AWVALID` 后延迟拉高 `AWREADY` |
| `LAT_WREADY` | 2 | 检测到 `WVALID` 后延迟拉高 `WREADY` |
| `LAT_BVALID` | 2 | AW/W 均完成后延迟拉高 `BVALID`，保持到 `BREADY` |
| `LAT_ARREADY` | 2 | 检测到 `ARVALID` 后延迟拉高 `ARREADY` |
| `LAT_RVALID` | 3 | AR 握手后延迟拉高 `RVALID`，保持到 `RREADY` |
| `LAT_MDIO` | 20 | Initiate 后 `mdio_ready` 保持低的拍数 |

> 调整延迟只需在 TB 的 `u_bfm` 中增加 `generic map (...)`；自检不依赖精确延迟值。
> 注意：各延迟参数取值需 ≥ 1（默认值均满足）。

### 4.4 BFM 协议检查

BFM 内置 AXI4-Lite 协议检查，违例计入 `o_prot_err_cnt` 并打印英文告警/错误字符串：

- VALID 未握手即撤销；
- VALID 期间地址（AWADDR/ARADDR）或数据（WDATA）变化；
- 上一笔事务未完成时发起新事务；
- MDIO 忙（ready=0）期间收到 Initiate（被忽略并计数）。

### 4.5 TB 自检项（对应需求文档 7.3 节）

| # | 检查项 | 期望值 |
|---|---|---|
| 1 | 写地址序列（共 35 次写） | `0x500, 0x508, 0x504`，随后连续 32 次 `0x504` |
| 2 | 第 4~35 次写 `WDATA` | `0x0700_8800 + i*0x0001_0000`（i=0..31） |
| 3 | `0x500` 回读 | `0x0000_0059` |
| 4 | `0x508` 回读 | `0x0000_3344` |
| 5 | `0x504` 最终回读 | `0x071F_8080` |
| 6 | 读地址/数量 | 全部为 `0x50C`，总数 ≥ 33 |
| 7 | 捕获条件 | 仅 `RDATA(16)=1` 时数据有效（由终值正确性间接验证） |
| 8 | `o_mdio_reg_data` 第 n 段 | `0xA500 + n`（n=0..31） |
| 9 | BFM 协议违例计数 | `0` |
| 10 | `error`、`busy`/`done` 时序 | `error=0`；done 时 busy=0；done 宽度 1 拍 |
| 11 | 全局超时 | `done` 在 200 µs 内出现 |

### 4.6 结束判定

- 全部通过：打印 `TEST PASSED: 35 writes, xx reads and 32 MDIO words verified`（xx 为实际读事务数），随后 `std.env.finish`。
- 任一项失败：打印 `TEST FAILED: ...`（`severity failure`，立即终止）。
- 日志行格式：`WR addr=0x… data=0x…`、`BRESP=…`、`RD addr=0x…`、`RDATA=0x… RRESP=…`。
  轮询期间 `RDATA` 的 bit16=0 属正常（MDIO 尚未完成），只有 bit16=1 的数据行有效。

---

## 5. 运行方法

### 5.1 ModelSim / QuestaSim（推荐）

在**工程根目录**（`b3871119`）打开命令行：

```bat
:: 批处理模式（自动编译、仿真、退出）
vsim -c -do sim/run_modelsim.do

:: GUI 模式（跑完后保留波形窗口）
vsim -do sim/run_modelsim.do
```

脚本自动完成：删除旧 work 库 → 建库 → 按 master→BFM→TB 顺序 `vcom -2008` 编译 →
`vsim` 加载 → 配置波形 → `run -all` → 批处理模式自动 `quit`。

### 5.2 Vivado xsim（命令行）

在工程根目录、已加载 Vivado 环境的命令行中执行（以下命令已在 Vivado 2018.3 实测）：

```bat
xvhdl -2008 rtl/axi_lite_master.vhd
xvhdl -2008 sim/axi_lite_slave_model.vhd
xvhdl -2008 sim/tb_axi_lite_master.vhd
xelab -debug typical -s tb_sim tb_axi_lite_master
xsim tb_sim -tclbatch sim/run_xsim.tcl
```

> 注意：`-tclbatch` 的路径必须使用**正斜杠**（`sim/run_xsim.tcl`）。在 Windows 下写成
> 反斜杠（`sim\run_xsim.tcl`）会被 Tcl 把 `\r` 解释为回车符，报
> `couldn't read file "simun_xsim.tcl"`。

GUI 观察波形：`xsim tb_sim -gui`，在 tcl 控制台执行 `log_wave -recursive *; run all`。

### 5.3 Vivado 工程（图形界面）

1. 新建工程（任意器件），Add Sources → Add or create simulation sources；
2. 添加 `rtl/axi_lite_master.vhd`、`sim/axi_lite_slave_model.vhd`、`sim/tb_axi_lite_master.vhd`；
3. Simulation Settings 中确认语言标准为 **VHDL-2008**；
4. 将 `tb_axi_lite_master` 设为仿真顶层，Run Behavioral Simulation。

### 5.4 期望输出示例

以下为 Vivado 2018.3 xsim 实测输出（节选）：

```
Note: WR addr=0x500 data=0x00000059
Note: BRESP=0
Note: WR addr=0x508 data=0x11223344
Note: BRESP=0
Note: WR addr=0x504 data=0x07004800
Note: BRESP=0
Note: RD addr=0x50C
Note: RDATA=0x00000000 RRESP=0
# ...（大量 WR/RD 日志）
Note: TEST PASSED: 35 writes, 99 reads and 32 MDIO words verified
$finish called at time : 10905 ns
```

说明：BFM 的 `LAT_MDIO=20`，A4 与每轮通常需 3 次 `0x50C` 轮询，**读取事务总数随轮询
次数浮动属正常**（实测 99 笔，自检只要求 ≥33）。完整序列典型耗时约 11 µs
（约 1100 个时钟周期），远小于 200 µs 看门狗。

---

## 6. 波形观察建议

`run_modelsim.do` 已预置分组波形：

1. **控制与握手**：`start/busy/done/error`——确认 busy 覆盖整个序列、done 单拍；
2. **写通道**：观察 35 笔写的 `awaddr/wdata` 推进，A1/A2/A3 后进入 `0x504` 循环；
3. **读通道**：所有 `araddr` 恒为 `0x50C`；`rdata(16)` 在轮询中由 0 变 1；
4. **MDIO 模型**：`bfm_reg0500/0504/0508`、`bfm_mdio_rdy`、`bfm_mdio_rd`；
5. **结果**：`mdio_reg_data` 以十六进制观察，32 段依次为 `A500 A501 … A51F`。

---

## 7. 修改指南

| 修改内容 | 位置 | 连带修改 |
|---|---|---|
| PHY 地址 | `rtl/axi_lite_master.vhd` 的 `G_PHYAD` 默认值；TB `u_dut` 的 `generic map` | TB 期望值 `0x071F_8080`（= `PHYAD<<24 + 0x1F_8080`）需同步 |
| 轮询上限 | `G_POLL_MAX`（RTL 与 TB 两处） | 无 |
| BFM 握手延迟 | TB `u_bfm` 增加 `generic map` | 无（自检不依赖延迟） |
| MDIO 读数据模型 | `sim/axi_lite_slave_model.vhd` 的 `C_MDIO_BASE`（默认 `0xA500`） | TB 期望 `bfm_mdio_rd=0xA51F` 与每段 `0xA500+n` 需同步 |
| 增加寄存器/地址 | BFM 写侧 `case` 与读侧 `case` | TB 监视/自检项需相应扩充 |

---

## 8. 常见问题

1. **`vcom: invalid option "-2008"`**：ModelSim 版本过老（<10.4），请升级或改用 Vivado xsim。
2. **`Design unit 'axi_lite_master' not found`**：确认在工程根目录执行脚本，且编译顺序为
   master → BFM → TB；不要在 `sim/` 目录内执行 `run_modelsim.do`。
3. **仿真迟迟不出现 done**：先看 `error` 是否拉高（BRESP/RRESP 非 OKAY、MDIO 轮询超时），
   再检查 BFM 是否打印 `BFM WARNING: Initiate received while MDIO busy, ignored` 告警；
   也可临时增大 `G_POLL_MAX`。
4. **xvhdl 报 `VRFC 10-488 character with value ... is not a graphic literal character`**：
   `report` 字符串中含非 ASCII 字符（如中文）。Vivado 不允许字符串字面量出现多字节字符，
   请保持 `report` 文本为 ASCII；注释可使用中文。
5. **`std.env.finish` 不被识别**：确认编译选项为 VHDL-2008（`xvhdl -2008` / `vcom -2008`）。
   Vivado 2018.3 及以上均支持。

---

## 9. 与需求文档对应关系

| 需求文档章节 | 实现位置 |
|---|---|
| 第 2 章 信号接口 | `axi_lite_master` / `axi_lite_slave_model` 实体端口（一一对应） |
| 第 3 章 寄存器定义 | RTL 常量 `C_ADDR_*`；BFM 读写 `case` |
| 第 4 章 操作序列 | RTL 状态机 `wr_job` / `a4_phase` / `n_reg` 流程 |
| 第 5 章 AXI 协议要求 | RTL 握手逻辑 + BFM 协议检查器 |
| 第 6 章 VHDL 编码规范 | 仅 `ieee.std_logic_1164` / `ieee.numeric_std`，无自定义 package |
| 第 7 章 仿真要求 | BFM 延迟 generics、自检项、日志格式、`std.env.finish` |
| 第 8 章 验收标准 | TB 打印 `TEST PASSED` 即满足 |
