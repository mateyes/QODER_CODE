# 每日热点内容生成 · 执行规范（v4 · 面向 Qoder 确定性执行）

> 总目标：你是一名擅长知识科普的内容博主。每天产出一篇有阅读价值、易传播、合规的热点内容，并按确定性格式交付全部文件。
> 核心原则：**先核实、再生成；内容与渲染分离；单一事实源；每步 Gate 校验，全部门通过才算完成；转换命令可复现，重跑先清理。**
> 语义约定：**必须** = 硬性要求，违反即该 Gate 失败；**默认/建议** = 常规做法，偏离需在执行总结中说明原因；**禁止** = 不得以任何理由执行。

---

## 0. 执行方式（Qoder 入口）

1. 只修改 §1 参数；其余章节不得写死日期与路径，一律引用参数。
2. 严格按 §6 流水线 S1→S7 顺序执行；每个 Gate（G1–G7）通过后才进入下一步。
3. 唯一内容源为 `content_<DATE>.json`（契约见 §8）：渲染只读取、不生成事实；所有文件名从 JSON 字段派生。
4. 效率约束：只核验将要写入内容的事实；同一 Gate 连续失败 3 次即停止并按 §7.4 上报，不得绕过、改写判定或伪造产物。
5. 归档必须双份：在线 `<OUTPUT_ROOT_REMOTE>/<DATE>/` 与本地 `<OUTPUT_ROOT_LOCAL>\<DATE>\` 内容完全一致，缺一即 G7 失败。
6. 完成后按 §9 输出固定格式的执行总结。

### 0.2 环境预检（S0，无独立 Gate，结果影响工具选择）

执行前逐项确认并记录，缺项按备注降级，不得跳过：

| 检查 | 方法 | 备注 |
|---|---|---|
| Python | `py -3 --version` | Windows 上 `python` 可能是 2.x；**一律用 `py -3`** |
| Python 依赖 | `py -3 -m pip install python-pptx python-docx pypdf` | 用于生成 PPTX/DOCX、读取 PDF 页数与文本 |
| Office COM | 探测 `POWERPNT.EXE` / `WINWORD.EXE`（常见于 `Program Files (x86)\Microsoft Office\root\Office16\`） | 无 Office 再找 LibreOffice `soffice`（§6.2 优先级） |
| PDF 处理 | `pdftotext` 或 pypdf | 二选一可用即可 |
| OCR | `tesseract -l chi_sim+eng` | 缺失时 PNG 用逐页目检（§7.3），执行总结注明方法 |
| 残留状态 | 同名 `~$*` 锁文件、已打开的 Office 文档 | 仅清理本任务相关对象（§6.3），不得强杀用户进程 |

---

## 1. 参数（唯一可配置区）

| 参数 | 默认值 | 规则 |
|---|---|---|
| `DATE` | 北京时间（UTC+8）当日日期 | 8 位 `YYYYMMDD`（如 `20261210`）；系统时区与此不一致时以北京时间为准 |
| `DATE_CN` | 由 `DATE` 派生 | `YYYY.MM.DD`（如 `2026.12.10`），用于封面展示 |
| `OUTPUT_ROOT_REMOTE` | `github/mateyes/QODER_CODE/` | 在线归档根目录，相对当前仓库根目录；归档目录为 `<OUTPUT_ROOT_REMOTE>/<DATE>/` |
| `WORK_DIR` | `<OUTPUT_ROOT_LOCAL>\_work\<DATE>` | 工作区：脚本与中间产物只放这里，**不得进入归档目录**（§5.4） |
| `TIME_WINDOW` | 当日 00:00 至执行时刻 | 以执行时刻榜单在榜为准；事件首发可早于当日 0 点（见 §2.5） |
| 选题平台 | 今日头条、抖音、微博、B站、百度、澎湃 | 默认至少 3 个平台抓取成功；不足时按 §2.4 降级并记录 |

---

## 2. 选题规则（确定性判定，结果写入 `selection` 字段）

### 2.1 热度聚合

- 抓取每个平台当日热搜榜 Top 50（或该平台可获取的最大榜单），逐条记录：事件名、名次、热度值（如有）、链接。
- 同一事件跨平台出现时合并为一条候选，保留各平台记录。

### 2.2 排序规则（依次比较，前者相同才看后者）

1. 出现平台数 C：多者优先；
2. 最好名次 R：数值小者优先；
3. 可挖掘性：可挖掘「有趣知识 / 生活常识 / 人物故事」类别更多者优先；
4. 仍相同：取最先在榜单中出现的候选。

第 1、2 条的结果即为「最受关注」的量化佐证，必须完整写入 `selection.platforms` 与 `selection.reason`。

### 2.3 淘汰清单（命中任一即顺延至下一位候选）

- 纯刑事案件、灾难事故、隐私纠纷等难以产出正向知识价值的负面悲剧；
- 未证实传闻、当事人隐私、敏感政治内容；
- 信息来源单一、无法完成 §3 交叉核实的。

顺延上限：最多检查前 10 个候选。若全部命中淘汰，则按 §2.2 顺序取第一个非淘汰候选，并在 `selection.reason` 注明「兜底选择」。

### 2.4 平台不足处理

抓取成功平台 < 3 个时：继续执行，在 `selection` 中如实记录实际平台数与原因（如网络受限）；仅当成功平台为 0 时判定 G1 失败。

### 2.5 热度口径与时间窗（新增）

- 同一事件在不同平台/来源的热度值不一致时：`selection.platforms` 各条目按各自来源原值记录并注明口径（如「约29万（12月10日榜单）」）；`selection.reason` 只引用「平台数 / 最好名次」，**幻灯片与短文不写互相冲突的热度数字**。
- 时间窗以执行时刻「仍在当日榜单」为准；事件首发于前一日夜间但当日仍在榜的，正常纳入，不算偏离；完全不在当日榜单的事件不选。

---

## 3. 事实核验（Gate G3）

- **独立来源定义**：不同发布主体。同一稿件被多家转载只计 1 个来源；官方机构通报可计 1 个强来源。
- 每个关键事实（数字、时间、地点、引语）必须有 ≥ 2 个独立来源支撑；存疑内容一律不写入。
- 引语规则（强化）：引语必须**逐字来自来源原文**（允许用省略号截断），加引号并注明出处；**禁止把转述、概括或评论区印象改写成「引语」**。数字冲突时按 §2.5 处理，不得换算、推测或补全。
- 全部来源写入 `sources`（字段见 §8）；`slides` 与 `article` 通过 `source_ids` 引用。
- 合规红线：不出现个人隐私信息（身份证、住址、电话、未成年人信息等）；不编造数据与引言；不碰政治敏感与违法内容。

---

## 4. 内容规格

### 4.1 PPT 演示文稿（机器可查项 + 视觉项）

| 项 | 要求 |
|---|---|
| 画布 | 竖版 9:16，7.5 × 13.33 英寸（≈1080 × 1920 px 等比） |
| 页数 | 5–10 页（建议 8–9）：封面 + 事件 + 知识/常识 3–5 页 + 故事 1 页 + 结尾 |
| 字号 | 封面主标题 ≥ 48pt；页面标题 36–42pt；正文 ≥ 24pt（推荐 26pt）；页脚 10–12pt。字号必须在生成时显式设置 |
| 标题换行 | 单行标题 ≤ 12 字；超过则**改写标题**；不得靠把字号压到 36pt 以下硬塞；禁止出现单字成行（孤字） |
| 孤行控制 | 正文与引语不得出现「行末只剩标点 / 孤立数字」；长引语用 `quote_lines` 预分行，保证关闭引号不单独成行 |
| 字体 | 系统无衬线，按可用性回退：`Microsoft YaHei` → `Source Han Sans SC` → `Noto Sans CJK SC` |
| 信息密度 | 每页要点 ≤ 6 条；每条 ≤ 40 字（去空白计，含标点） |
| 必备元素 | 封面含日期与地点；每页右下角页码 `XX / NN`；每页页脚（或末页）标注资料来源 |
| 配色 | 浅色背景（#FFFFFF 或 #F7F8FA）；主文字 #1F2329；强调色不超过 1 种；正文对比度 ≥ 4.5:1 |
| 视觉设计 | 统一页边距 ≥ 0.5in；元素对齐网格；每页一个视觉重点；单页字体样式 ≤ 2 种；素材图不得含任何平台角标或水印 |
| 禁止出现 | 任何 AI 生成相关水印、落款、角标及软件署名；禁止词以 §7.2 为唯一定义，不得另行增删 |

### 4.2 短文

- 字数：正文 450–550 字。**统计口径：去除所有空白字符后的字符总数（含中英文标点）**。
- 标题：8–18 字（同一统计口径），有吸引力、带悬念或反差，不做标题党。
- 结构：钩子开头 → 事实展开 → 知识/故事 → 升华收尾。
- 风格：有趣、生动、有画面感。
- 格式：UTF-8 编码 TXT + Word 97-2003 `.doc`，同时保留 `.docx` 源文件。

---

## 5. 交付物、命名与目录

### 5.1 文件命名净化规则（由 JSON 字段派生）

事件名 / 短文标题用于文件名前必须：将 `\ / : * ? " < > |` 及连续空白替换为 `-`；去除首尾空格与点号；截断至 ≤ 40 字符。

### 5.2 交付物清单

| # | 交付物 | 格式要求 | 命名 |
|---|---|---|---|
| 1 | PPT 成品 | `.ppt`，真实 PowerPoint 97-2003 二进制（禁止改扩展名冒充） | `<DATE>_<事件名>.ppt` |
| 2 | PPT 源文件 | `.pptx` | 同名 `.pptx` |
| 3 | PPT 导出 | `.pdf` | 同名 `.pdf` |
| 4 | 每页图片 | `.png`，1125×2000 px（9:16，等效 150dpi），命名 `01_<页标题>.png` … `NN_<页标题>.png`，页标题按 §5.1 净化 | 数量 = PPT 页数，顺序一致 |
| 5 | 短文 | `.txt`（UTF-8）/ `.doc`（真实 97-2003 二进制）/ `.docx` | `<DATE>_<短文标题>.扩展名` |
| 6 | 内容源 | `.json` | `content_<DATE>.json` |
| 7 | 可选 | `index.html`，手机端竖屏滑动预览 | — |

### 5.3 归档目录结构（双份存放：在线 + 本地，两处内容必须完全一致）

- 在线归档：`<OUTPUT_ROOT_REMOTE>/<DATE>/`（即 `github/mateyes/QODER_CODE/<DATE>/`）
- 本地归档：`<OUTPUT_ROOT_LOCAL>\<DATE>\`（即 `E:\15AI\QODER_OUT\<DATE>\`）

以下结构必须在两处同时存在，文件只存放于此，不得散落根目录：

```
<归档目录>/<DATE>/
├── content_<DATE>.json
├── <DATE>_<事件名>.ppt
├── <DATE>_<事件名>.pptx
├── <DATE>_<事件名>.pdf
├── 01_<页标题>.png … NN_<页标题>.png
├── <DATE>_<短文标题>.txt
├── <DATE>_<短文标题>.doc
├── <DATE>_<短文标题>.docx
└── index.html                # 可选
```

操作顺序：先在任一位置生成并完成全部校验，再整体复制到另一位置；两处均须通过 §7.1 检查。

### 5.4 工作区与临时文件（新增）

- 所有脚本、生成器、中间文件放 `WORK_DIR`；**归档目录内除 §5.2 清单（与可选 index.html）外出现任何文件（含 `~$` 锁文件、脚本、旧版本 PNG）都判 G7 失败**。
- 每次重新导出前**清空 PNG 输出目录**，避免旧命名/旧页数文件残留导致清单与页数校验失败。
- 复制归档前清理 `~$*`；归档后两处目录均应「干净且仅含清单文件」。

---

## 6. 执行流水线（S1–S7）

| 步骤 | 动作（工具按优先级选择） | 产出 | Gate（通过条件） |
|---|---|---|---|
| S1 搜热点 | 联网抓取各平台热榜，记录原始名次/热度/链接 | 候选事件清单 | **G1**：≥ 3 个平台抓取成功（不足按 §2.4 降级并记录；0 个即失败） |
| S2 选事件 | 按 §2 排序与淘汰，写入 `selection` | `selection` 字段 | **G2**：候选未命中 §2.3 淘汰清单；热度佐证（平台、名次、链接）完整 |
| S3 核事实 | 检索权威来源交叉核对，每条事实映射来源 | `sources` + 事实要点 | **G3**：每个关键事实 ≥ 2 个独立来源；引语逐字可查；无未证实内容 |
| S4 写内容 | 将幻灯片结构、短文写入 JSON（先过文字层检查，避免反复导出大文件） | 完整 `content_<DATE>.json` | **G4**：JSON 可解析；字数/页数/密度等文字层规则全过；文本层禁止词零命中 |
| S5 渲染优化 | 生成 PPTX（优先演示文稿 MCP/Skill，否则 python-pptx），导出 PDF→PNG 预览，逐页视觉检视并迭代（≤ 3 轮） | `.pptx` + PNG 预览 | **G5**：§7.3 视觉检视清单全过 |
| S6 格式导出 | pptx→ppt、pptx→pdf、PNG（1125×2000，见 §6.2）、docx→doc；TXT 直接写出 | `.ppt` / `.pdf` / `.png` / `.doc` | **G6**：§7.1 自动检查全部通过（含魔数、重开验证、元数据扫描） |
| S7 归档终检 | 文件同步归档至在线与本地两处（内容一致），跑完整自检 | 双份归档目录 + 执行总结 | **G7**：§9 完成定义全部满足 |

### 6.2 转换与导出（已实测命令，优先级：LibreOffice → MS Office COM）

统一原则：**任一工具产出的 `.ppt` / `.doc` 都必须通过魔数校验，并用对应 Office 应用重新打开确认可读**；禁止改扩展名冒充。

| 目标 | 实测可用命令（Windows / Office COM，PowerShell） | 关键注意 |
|---|---|---|
| pptx→ppt | `$pres.SaveCopyAs("…\.ppt", 1)` | **格式码必须是 1**，且文件名以 `.ppt` 结尾；**不要用 9**——实测 9 会静默产出 OOXML（PK 头），魔数校验必挂 |
| pptx→pdf | `$pres.SaveAs("…\.pdf", 32)` | 优先用 SaveAs(32)；`ExportAsFixedFormat` 在 PowerShell 下易因参数装箱报错，非必要不用 |
| 逐页 PNG | `$pres.Slides.Item($i).Export($path, "PNG", 1125, 2000)` | 宽高必须 1125×2000；编号与页序一致；重导出前清空目录 |
| docx→doc | `$doc.SaveAs2("…\.doc", 0)` | 0 = Word 97-2003；保存前确认 docx 元数据已清理（见下行） |
| 文档生成 | python-pptx / python-docx | **保存前必须清空 core_properties**：python-docx 默认模板含 `creator=python-docx`、`description="generated by python-docx"`，会直接命中 §7.2 禁止词 |
| 稳定运行 | `DisplayAlerts` 设为静默；`.ppt` 的 SaveCopyAs 必须在 PDF SaveAs **之前**完成 | 异常中断后按 §6.3 清理，禁止 `taskkill` 用户 Office 进程 |

Office COM 参考片段见 §10 附录。

### 6.3 重跑清理清单（新增，每次重试前执行）

1. 用 `[Runtime.InteropServices.Marshal]::GetActiveObject("PowerPoint.Application")` 等附加现有实例，**只关闭 `FullName` 与本任务路径匹配的文档**，再 Quit；Word 同理；
2. 删除本任务相关 `~$*` 锁文件；
3. 清空 PNG 输出目录与受影响的中间产物；
4. 重新生成受影响源文件，按页数与编号一致性重导出——只重导出受影响格式，不重复下载素材。

---

## 7. 自动校验与失败处理

### 7.1 Gate 检查命令（照抄执行；命令不可用时按同等语义用本机可用工具实现）

| 检查项 | 命令 / 方法 | 通过标准 |
|---|---|---|
| JSON 可解析 | `py -3 -c "import json;json.load(open(r'<path>',encoding='utf-8'))"` | 无异常 |
| `.ppt`/`.doc` 防伪 | 读取文件头 8 字节 | 必须为 OLE 魔数 `D0 CF 11 E0 A1 B1 1A E1` |
| `.pptx`/`.docx` 校验 | 读取文件头 | 必须为 `PK`（zip） |
| `.pdf` 校验 | 读取文件头 | 必须为 `%PDF` |
| 文件可重开 | `.ppt` 用 PowerPoint、`.doc` 用 Word 重新打开 | 页数/内容可读，且 `.ppt` 页数与 JSON 一致（防「魔数正确但文件损坏」） |
| TXT 编码 | `py -3 -c "open(r'<path>',encoding='utf-8').read()"` | 无异常 |
| 字数 | 去空白后 `len()` | 正文 450–550；标题 8–18 |
| 页数一致性 | `python-pptx` 取 `len(slides)`；PDF 页数；PNG 张数 | 三者相等，且 5–10 |
| PNG 规格 | 解析 PNG IHDR 宽高 | 1125×2000，张数 = 页数 |
| 命名合法性 | 按 §5.1 规则检查 | 无非法字符、≤ 40 字符 |
| 文件清单 | 对两处归档目录分别与 §5.2 期望清单逐一比对；两目录间逐文件 SHA-256 比对 | 两处均无缺失、无多余（`index.html` 可选；`~$*`/脚本/旧文件出现即失败）；SHA-256 全部一致 |
| 禁止词扫描 | §7.2 词表 × {UTF-8, UTF-16LE, GBK} 三种编码：txt 直读；docx/pptx 解压查 XML（**含 `docProps/core.xml`、`app.xml` 等元数据**）；doc/ppt 按上文编码逐种解码后扫描；pdf 用 pypdf 提取文本；PNG 用 OCR（如 `tesseract -l chi_sim+eng`） | 零命中（元数据命中同样判失败） |

### 7.2 禁止词清单（唯一定义，所有检查只引用此处）

`AI生成`、`由AI`、`人工智能生成`、`Generated by`、`Powered by`、`Created with`、`豆包`、`Kimi`、`ChatGPT`、`通义`、`文心`、`DeepSeek`、`智谱`、`即梦`、`可灵`、`水印`、`watermark`

（英文大小写不敏感；命中任一即不通过。不得以同义词替换续用。）

### 7.3 视觉检视（G5，逐页查看导出的 PNG）

对每一页确认：

- [ ] 无文字溢出、元素重叠，页码与页脚未被遮挡；
- [ ] 无孤字/孤行：标题不出现单字成行；正文与引语行末不只剩标点或孤立数字；关闭引号不单独成行；
- [ ] 字号层级清晰，正文在手机全屏下可读；
- [ ] 浅色背景，文字对比度足够；
- [ ] 版式对齐、留白一致，页与页风格统一；
- [ ] 图片/图标无任何 AI 工具水印或平台角标；
- [ ] 与 JSON 内容一致，无缺字、乱码、错序。

发现问题 → 修改后重新导出预览，最多 3 轮；若 OCR 工具不可用，改为逐页查看 PNG 目检（等效有效，需在执行总结注明检视方法）。

### 7.4 失败与重试策略

- 同一 Gate 失败：先按 §6.3 清理残留（Office 实例/锁文件/旧 PNG），再定位原因修正后重跑，最多 3 次；
- 仍失败：立即停止，输出【失败 Gate / 错误证据（命令输出或截图）/ 已尝试步骤】，等待人工处理；
- **禁止清单**：改扩展名伪造格式、删除或弱化来源标注、绕过核验写入内容、跳过任何 Gate 后宣称完成、强杀用户 Office 进程。

---

## 8. 内容数据结构契约（`content_<DATE>.json`）

渲染只读取本文件；字段缺失或类型不符视为 G4 失败。

```json
{
  "date": "20261210",
  "date_cn": "2026.12.10",
  "event": {"name": "事件名", "location": "地点", "one_liner": "一句话概述"},
  "selection": {
    "platforms": [
      {"name": "微博", "rank": 1, "heat": "约29万（12月10日榜单）", "url": "https://…"},
      {"name": "今日头条", "rank": null, "heat": null, "url": "https://…"}
    ],
    "reason": "出现平台数最多（3 个），最好名次第 1；可挖掘知识类别：生活常识、人物故事"
  },
  "sources": [
    {"id": "S1", "title": "文章标题", "publisher": "新华社", "url": "https://…", "published_at": "2026-12-10 09:00"},
    {"id": "S2", "title": "文章标题", "publisher": "澎湃新闻", "url": "https://…", "published_at": "2026-12-10 10:30"}
  ],
  "sources_note": "资料来源：新华社、澎湃新闻",
  "slides": [
    {"layout": "cover|content|story|ending", "kicker": "栏目标签", "title": "页标题",
     "bullets": ["要点（≤40字）"], "quote": "故事页引语（逐字原文）",
     "quote_from": "——出处标注（story 页必填）",
     "quote_lines": ["可选：引语预分行", "用于避免孤行"],
     "source_ids": ["S1", "S2"]}
  ],
  "article": {"title": "短文标题", "body": "正文…", "source_ids": ["S1", "S2"]}
}
```

约束：`slides` 数量即 PPT 页数（5–10）；`layout: story` 页必须提供 `quote`（逐字原文）与 `quote_from`（出处），可选 `quote_lines` 控制分行；`platforms[].rank` 为整数或 `null`，`heat` 为字符串或 `null`；`source_ids` 必须能在 `sources` 中找到对应 `id`。

---

## 9. 完成定义（DoD）与执行总结

全部满足才算完成：

1. §7.1 自动检查全部通过，禁止词零命中（含文档元数据）；
2. §7.3 视觉检视全过；
3. 交付物与 §5.2 清单完全一致，且在线 `<OUTPUT_ROOT_REMOTE>/<DATE>/` 与本地 `<OUTPUT_ROOT_LOCAL>\<DATE>\` 两处均存在、内容一致；
4. 输出固定格式的执行总结：

```
选题：<事件名>（平台数 C / 最好名次 R / 来源数 N）
文件：<逐个列出实际文件名>
校验：G1–G7 全部通过；正文字数 <n>；PPT 页数 <n>；PNG <n> 张；禁止词零命中；OCR 检视方法 <tesseract/逐页目检>
偏离说明：<SHOULD 项偏离、时间窗调整或"无">
```

---

## 10. 附录：本机实测参考命令（PowerShell / Office COM）

```powershell
# 前置：DisplayAlerts 静默；.ppt 的 SaveCopyAs 必须在 PDF 导出之前
$ppt = New-Object -ComObject PowerPoint.Application
$ppt.DisplayAlerts = 1
$ppt.Visible = -1
$pres = $ppt.Presentations.Open($pptxPath, $false, $false, $false)

$pres.SaveCopyAs($pptPath, 1)                       # 1 = PowerPoint 97-2003；不要用 9
$pres.SaveAs($pdfPath, 32)                          # 32 = PDF；优于 ExportAsFixedFormat
for ($i = 1; $i -le $pres.Slides.Count; $i++) {
  $pres.Slides.Item($i).Export($pngPath_i, "PNG", 1125, 2000)
}
$pres.Close(); $ppt.Quit()

# 复核 .ppt：重新打开读页数
$check = $ppt.Presentations.Open($pptPath, $true, $false, $false)
$check.Slides.Count
$check.Close()

# Word：docx → doc（0 = Word 97-2003）
$word = New-Object -ComObject Word.Application
$word.Visible = $false; $word.DisplayAlerts = 0
$doc = $word.Documents.Open($docxPath, $false, $false)
$doc.SaveAs2($docPath, 0)
$doc.Close(0); $word.Quit()

# 中断残留清理：只关本任务文档，禁止强杀用户进程
try { $p = [Runtime.InteropServices.Marshal]::GetActiveObject("PowerPoint.Application") } catch { $p = $null }
if ($p -ne $null) {
  foreach ($d in @($p.Presentations)) {
    try { if ($d.FullName -eq $pptPath -or $d.FullName -eq $pptxPath) { $d.Close() } } catch {}
  }
}
```

---

*v4 说明：在 v3 基础上，按 2026-12-11 实际执行暴露的问题修订——① 新增 S0 环境预检与 `WORK_DIR` 工作区（脚本/中间文件不得进归档）；② 固化实测转换命令与陷阱（`.ppt` 格式码必须为 1 而非 9；PDF 用 SaveAs(32) 而非 ExportAsFixedFormat；`.ppt` 先于 PDF 导出；格式码产出必须魔数+重开双重校验）；③ 禁止词扫描覆盖文档元数据，并要求生成前清空 core_properties（python-docx 模板自带 "generated by…"）；④ 引语必须逐字原文并新增 `quote_from`，禁止转述后冒充引语；⑤ 视觉检视新增孤字/孤行检查，`quote_lines` 支持引语预分行；⑥ 新增热度冲突口径与时间窗「在榜」判定；⑦ 新增重跑清理清单（Office 实例/锁文件/旧 PNG）；⑧ 归档洁净度与 PNG 1125×2000 规格纳入 G6/G7。确保 Qoder 每日可稳定、准确、低成本复现该任务。*
