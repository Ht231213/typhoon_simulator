# 台风模拟器 Typhoon Simulator

**版本 1.3.1-beta.5** · Godot 4.7.2 · 由 Scratch / TurboWarp 工程移植重制

一个把「西北太平洋台风」做成可玩模拟器的游戏：你自己画台风路径，然后看它在海温、风切变、地形和季节里怎么发展、怎么登陆、怎么消散。

---

## 快速开始

1. 解压 `Typhoon1.3.1-beta.5.zip`，运行 `typhoon1.3.1-beta.5.exe`
2. 首次启动会在 exe 同目录**自动创建** `resources/` 文件夹
3. 解压 `SMCY1.3.zip` 资源包 → 把里面的文件放进 `resources/SMCY1.3/`
   （zip 里直接是包内文件：`pack.json`、`mainicon/`、`landfall/` …）
4. 启动 → 设置 → **资源包** → 选中 **SMCY 1.3** → 点 **应用**

> 没有资源包也能玩：内置的 **Default** 用程序化图标（无视频素材、无音乐）。

```
游戏目录/
├─ typhoon1.3.1-beta.5.exe
├─ typhoon1.3.1-beta.5.pck
├─ resources/            ← 首次启动自动创建
│   └─ SMCY1.3/
├─ config/               ← 设计参数（simulation.cfg 等）
└─ settings.cfg          ← 玩家设置（音量 / 窗口 / 资源包 …）
```

### 从源码运行 / 测试 / 导出

本仓库是源码工程，**不包含发布用的 zip / exe / pck**（它们由本地 `export_presets.cfg` 导出到 `../游戏导出/`）。

1. 安装 **Godot 4.7.2**（标准版）；在工程目录 `project.godot` 打开，或命令行 `godot --path <工程目录>`。
2. 运行 headless 测试：`powershell -ExecutionPolicy Bypass -File tools/test.ps1`（PowerShell 7 可用 `pwsh -File tools/test.ps1`）；默认用 `G:\typhoon\godot.exe`，可用 `-Godot <路径>` 或 `GODOT` 环境变量覆盖。测试源在 `tests/headless/`，已被 `.gitignore` 明确放行。
3. 导出：Godot 编辑器 → 项目 → 导出；预设输出名跟 `project.godot` 版本（当前 `1.3.1-beta.3`，发布文件 `Typhoon1.3.1-beta.3.html` / `typhoon1.3.1-beta.3.zip`）。

**文档**

- [docs/数据包规范.md](docs/数据包规范.md) —— 资源包（`resources/<包名>/`）的完整格式
- [docs/台风模拟公式.md](docs/台风模拟公式.md) —— 台风模拟用到的全部公式
- [docs/模拟核心设计-环流完整度r与后续.md](docs/模拟核心设计-环流完整度r与后续.md) —— 下一步模拟核心（环流组织度 r / IR-BD / 干湿 / 副热带）设计草案（文件名保留历史旧称）
- [docs/1.3.1-beta.3-阶段记录.md](docs/1.3.1-beta.3-阶段记录.md) —— 1.3.1-beta.3 各阶段（阶段0 基座 / 阶段1 可复现 / 阶段2）记录

---

## 一、玩法

### 标题画面

| 选项 | 说明 |
|---|---|
| **模拟单台** / **模拟多台** / *电影模式* | 多台模式最多 6 场台风同时在场（藤原效应、合并） |
| **自动模式** | 勾选 = 自动生成路径；不勾 = 手动画路径 |
| **风季模式** | 只模拟 1月1日 → 12月31日（公历大小月 + 闰年，365/366 天；旧版「每月 30 天」已废弃），结束后结算并写入 ACE 排行榜 |

风季模式下不能改日期、改模拟参数（防作弊）。

### 标路径

- **左键**依次点出路径点；**右键**取消最后一个点
- 每段代表 **6 小时**的移动
- 点够了按侧栏「**★ 投放台风**」

> 路径点画得越密，台风走得越慢；画得越稀，走得越快。

### 侧栏

- 实时状态：强度 / 气压 / 分类 / 海温 / 风切变 / 眼壁置换阶段 / ACE
- 暂停 / 继续
- **缩放**：1x ~ 8x（按钮，或键盘 `+` / `−`）；放大后跟随选中台风
- **调整日期**（风季模式下禁用）
- 风速单位：kt / m/s / km/h

### 台风分类（1 分钟持续风速）

| 分类 | kt |
|---|---|
| 热带扰动 | 20 ~ 24 |
| 热带低压 TD | 25 ~ 33 |
| 热带风暴 TS | 34 ~ 63 |
| C1 | 64 ~ 82 |
| C2 | 83 ~ 95 |
| C3 | 96 ~ 112 |
| C4 | 113 ~ 136 |
| C5 | ≥ 137 |

> 风速没有硬上限，靠「软自限」+ 超顶超阻尼遏制。

---

## 二、模拟了什么

| 机制 | 说明 |
|---|---|
| **海温** | 1° 月气候态场（12 个月，月间线性插值）＋ 海温偏移（默认 0，−10~+70℃）；26.5℃ 为基准，越高增强越快 |
| **风切变** | NCEP/NCAR R1 2018 逐日回放（u200/u850/v200/v850 分别加距平后向量差 ×1.94384；2.5°表→双线性）；固定季节=月气候态；−0.7×max(0,shear−10) kt/天（`organize_enabled=false` 旧模型 1.5） |
| **季节** | 由 12 个月环境场自带：SST 峰 8 月、10–20°N 切变 10 月最低（旧的全局季节项已删） |
| **科氏力** | 两半球同规则：当前 `|纬度| < 2°` 会被快速削弱（1.3.1-beta.3 修正旧南半球不对称） |
| **MPI 软自限** | 越接近该海温的理论上限，增强越慢，但不会硬顶 |
| **眼壁置换 ERC** | 超过 100 kt 后周期性发生；风切变太大 / 海温太低会失败 |
| **冷水坑** | 强台风搅冷下方海面，离开后缓慢恢复；外海格按 D26 暖水层乘 wlf=clamp(100/D26,0.6,2.0)（D26≤0→1），浅海 cap 格不叠加 |
| **陆地减弱** | 指数衰减趋于 0 kt 背景值（`LAND_DECAY_BG_KT=0`）；时间尺度 τ 平地 18h / 山区 16h / 高山 9h |
| **浅海热库上限** | 水深 <100m / <50m / <20m → 上限 140 / 110 / 80 kt |
| **变性** | B 指数触发变性中 → 结束须过 SC gate（SST≥21、10≤shear≤30、0.20≤r≤0.75、\|lat\|≤45）才可能落副热带（12%），否则温带（EX）；EC→SC 也须过 gate 且仅 2%/6h×mult（≤×2.5） |
| **跨半球** | 旋转方向与所在半球相反（北生风暴到 <−0.5° / 南生到 >+0.5°）：r→0 禁正增长、一次性 −30 kt；累计 ≥0.5 天或 \|lat\|≥1° 直接消散；northern 不翻、不重编号 |
| **多台风 藤原效应** | 同半球互旋 + 强度压制 + 近距合并；跨半球不互旋、改为弱径向排斥（F7 可看影响圈：北红南蓝） |
| **洋区编号/命名** | **跨区不换号**（研究 26 / ATCF 式）：洋区 W/C/B/S/P 随当前位置更新（`basin`）；TS 号在达到 TS 时所在洋区领、后缀终身固定（`id_basin`；01W 跨到 C 仍 01W）；9X 胚胎号冻结在出生洋区；名字保留；EX/残余/跨赤道不换号；命名只给 W；编号游标只在领号时消耗 |
| **超顶超阻尼** | 超过 170 kt 后正增长额外除以 `1+(Kt−170)/170` |
| **气压** | 三段式；≥183.87 kt 后用 Atkinson–Holliday 经验式延续（349 kt → 579 hPa） |

更细的公式、系数与出处见 [docs/台风模拟公式.md](docs/台风模拟公式.md)。

### 可复现性、实验预设、局中快照与强度诊断（1.3.1-beta.3）

- **主种子**：开始模拟面板（标题「开始模拟」）新增「主种子」输入框 +「随机」按钮。留空 = 每局随机；填十进制非负整数 = 固定复现。实际主种子显示在右侧「模拟状态」。主种子按事件拆成独立子流：环境噪声 / 合并 / 投放 + 每场风暴的强度 / 变性 / ERC / 组织子流；每场风暴有自己的 seed（记录与快照都保存）。
- **实验预设**：开始模拟面板「导入预设…」；暂停菜单「导出实验预设…」。JSON 带 `format_version`、`rules_version`、seed、起始日期、mean_sst、固定季节状态、模式/自动/风季与路径点（lonlat + 精确世界坐标）。版本不匹配/字段越界明确拒绝。
- **局中快照**：暂停菜单「保存进度 / 读取进度」；开始模拟面板「读取进度」（标题画面不再有）。固定单槽 `saves/snapshot.json`；`format_version=2`（读档接受 1 和 2；v1 缺的字段默认 `id_basin=basin`、`wrong_hemi_*=0/false`）、`rules_version`；保存日历与小数日、全部活跃风暴模型状态（含 `id_basin`）、海洋 sst/dwell、各洋区命名/编号游标、pair/merge/dissolving 引用、best_track、全部种子/RNG state（十进制字符串）。读档用 `Game.pending_snapshot` + 重载 GameRoot 重建视图；不保存暂停/粒子/tween。stage2b 后旧 `environment.noise` 仅留快照兼容（新快照为空、不推进）。
- **原子存档**：`scripts/AtomicJson.gd` 统一 `.tmp → 重新读取校验 → .bak → 原子替换`；`ace_records.json`、快照、预设都走它。主档损坏/缺失且有合法 `.bak` → 把 `.bak` 复制回主档修复（原 `.bak` 保留）并向 UI 提示「加载备用档…」；主档与 `.bak` 都坏 → 提示「存档损坏」；保存时若旧主档损坏 → 不把坏档当备份（保留原 `.bak`）直接落新档；不再静默当空档。
- **强度诊断**：`TyphoonSim._wind_delta_detail()` 是唯一模型实现（总速率 + 加法分项 + 有序乘法/条件步骤的 before/after）；`_wind_delta_rate()` 只返回 total。选中台风的侧栏显示一行倾向摘要；**F3+D** 打开完整「强度倾向 · 为什么增强/减弱」窗口（只读缓存，不重算、不抽 RNG）。

### 环流组织度 r、眼径/暖心显示与双眼壁文案（1.3.1-beta.4 stage2a；研究25 改名/重标）

- **环流组织度 r（organize，0~1）**：旧显示名「环流完整度」（研究25 E1 改名「环流组织度」，内部仍 organize）。每场风暴初生按 SST+噪声设 r0（0.38~0.66），每固定子步在 `_update_shear` 之后、强度积分之前演化：
  `dr/dt=0.80·(1−r)·S_sst·S_v−0.30·f_shear−land`（`land`=陆地 0.70 / 山区 1.50 /天；切变 sink 0.55→0.30 为研究24 的日回放后平衡重标）。
  强度乘子 `f(r)=clamp((r−0.30)/0.55,0,1)` 只乘 `delta>0 且 phase==TROPICAL` 的正增长；负项/非热带不乘。`_wind_delta_detail()` 里有单独 `organize` mul 步骤（before/after/factor），Sidebar/DebugPanel/强度诊断显示「环流组织度 xx%」。
  **研究25**：离开 TROPICAL 后 r 不再按 S_sst/S_v 增长，改为 −0.15/天慢衰减；错误半球 → r=0 且禁止正增长。r=0 不代表消散（0% 只是 f(r)=0）；DebugPanel/F3+D tooltip 已注明。
- **去重**：切变直接项系数由 −1.5 → **−0.7 kt/天/kt**（`[organize] shear_direct_kt_day_per_kt=0.7`）。
- **A/B 开关**：`config/simulation.cfg` 的 `[organize] organize_enabled=true` 默认开启（短别名 `enabled` 兼容）；设 `organize_enabled=false` 时完整回到 stage1 旧模型（不演化 r、f=1，且切变直接项用旧系数 1.5）。常量 `ORG_*` 在 `Constants.gd`。`organize_rng` 是每场风暴独立子流；快照保存 `organize` / `organize_rate_per_day` / `organize_rng`（旧快照缺字段时给 r=0.5 并由 seed 重派生）。
- **眼径（只显示；beta.4 BUG2 / 研究25 D）**：`RMW=Const.rmw_km_from_kt(kt,lat)`，`R_eye=clamp(0.8·RMW,8,50)`，`eye_open=smoothstep(60,75,kt)`，`D_eye=2·R_eye·eye_open`；**仅 `phase==TROPICAL` 显示**（其余 0 /「—（无眼）」）。53kt→0；60kt 起显示；75kt 全开；100kt→43.1km，140kt→31.4km。旧 45–65 门槛与「60kt→50.0km」不再成立。
- **暖心（只显示）**：`wind_kt` 分段基值（<34:0.1kt；TS 4K；C1 8K；C2 10K；C3/C4 12K；C5+ 14K）× phase 系数（TROPICAL 1.0 / TRANSITIONING 0.7 / SUBTROPICAL 0.4 / EX 0→显示「冷心」）；Sidebar/DebugPanel 显示。
- **ERC 文案**：`erc_text()` 改为「双眼壁（外眼墙生成）」「双眼壁（内眼墙崩溃）」「双眼壁（新眼墙接管）」「双眼壁（结构崩溃后勉强恢复）」。

### 研究25（A/B/C/D/E1）与 beta.4 测试反馈修复

- **A 跨半球硬规则**：`wrong_hemi = (northern and lat<−0.5) or (not northern and lat>0.5)`；一旦成立 r→0 禁正增长、一次性 −30 kt、`wrong_hemi_days` 累计 ≥0.5 天或 `|lat|≥1°` → 直接消散（既有消散/残涡流程）；不重编号、`northern` 不翻。快照新增 `wrong_hemi_days`/`wrong_hemi_penalty_applied`（旧档默认 0/false）。
- **B SC gate**：SST≥21 且 10≤shear≤30 且 0.20≤r≤0.75 且 |lat|≤45。变性结束 gate 通过 → SC 12% 否则 EC（SST<21 必 EC）；EC→SC 须过 gate 且 2%/6h×min(mult,2.5)（否则 0）；SC→TC 另需 r≥0.50；SC 在 SST<21 或 r<0.15 时确定性转 EC；非 TROPICAL 时 r 慢衰减（−0.15/天）。
- **C 洋区编号**：原研究25「跨区换号」已被研究 26 更正为 **ATCF 式：跨区不换号**（TS 号终身固定；9X 冻结在出生洋区；`basin` 随位置更新，显示后缀用 `id_basin`）；详见下一节「beta.5 修复版」。
- **D/E 之外**：D 眼径见上；E1 改名「环流组织度」。E2–E5（辐合辐散/陆温/单台/三维温度场/gradual 暖心）**未做**（按 lead/研究员：以后版本再说）。
- **bug 批次**：F3 探针文案简化（删 LAND_SST 行与「回放」字样，海洋不显示陆温行）；读档图标不可见根因修复（`TyphoonSim._ready` 延后应用快照，避免 MapLayer setup 期间 `add_child` 失败产生孤儿 StormView）；风季结算面板改为模态（tree paused、关浮层、ESC 不叠暂停菜单）；地图滚轮在模态/浮层打开时不缩放；MusicManager 跟随 `icon_pack` 切换重选/静音并保留暂停态；AtomicJson 读坏主档用 `.bak` 修复并保留备份、保存可覆盖坏主档。细节见 [docs/台风模拟公式.md](docs/台风模拟公式.md)「1.3.1-beta.4 研究25…与测试反馈修复」。

### 1.3.1-beta.5 修复版（2026-12-27）

- **滚轮 / 快捷键守卫（D2 回归）**：`_is_map_modal_open()` 不再包含 F3 海温探针（CellInspector 只是鼠标悬浮提示，`mouse_filter=IGNORE`）→ 探针开着时滚轮缩放、F3 前缀/组合键、F4–F7、R、+/− 等快捷键全部照常，单按 F3 仍可关探针。其它模态（F6 DebugPanel、F3+D、F3+Q、日期框、风季结算、ESC 暂停/设置、PauseLayer root/_settings、`get_tree().paused`）开着时滚轮不缩放，且 `GameRoot._unhandled_input` 在 F3 前缀/组合键、F4–F7、R、+/− 之前直接 return（不处理快捷键；**不吞 ESC**，各面板自己的 `_unhandled_input` 仍能关）。
- **F3+D ESC**：`IntensityDiagPanel` 新增 `_unhandled_input`：可见时 ESC → `close()` + `set_input_as_handled()`；`PauseLayer` 的 ESC 守卫加 `intensity_diag`（它开着时 ESC 只关它，不弹暂停菜单）。关完后 `_is_map_modal_open` 变 false，滚轮/快捷键立即恢复。
- **跨洋区编号（研究 26 / ATCF 式）**：跨区**不换号**。`Storm.id_basin` = 领号时的洋区：TS 号在达到 TS 时所在洋区领、字母后缀终身固定（01W 跨到 C 仍 01W）；<TS 的 9X 胚胎号冻结在出生洋区（90W 跨区仍 90W），到 TS 时在当时所在洋区领正式号。`Storm.basin` 仍按当前位置每子步更新（物理/统计用）。`number_text()` 用 `id_basin`；EX/残余/错误半球同样只更新 basin、不换号；`cancel_storm` 回退游标也按 `id_basin`。名字跨区保留。
- **快照 format_version 1 → 2**：新快照写 v2（含 `id_basin`）；`validate_snapshot` 接受 1 和 2；v1 旧档读入时缺的字段给默认值（`id_basin = basin`、`wrong_hemi_* = 0/false`）。ace_records 结构不变。
- **config 注释修订**：`config/simulation.cfg` 与 `config/simulation_defaults.cfg` 同步改注释（两份保持一致）：修正旧帧率依赖/单位（固定 1/120 日子步）、旧名（环流组织度）、`land_sst=10` 与 `Vb=0` 的当前口径；标清代码真正读的键与「已废弃、不再读」的键（`[intensity]` 整段、`[path]` 整段、`[fujiwhara]` 的 `strength_*`/`abandon_px`、`[merge]` 多数旧键、`[organize]`/`[physics]` 生效键说明）；不改数值/键名。

### D26 上半层暖水厚度（1.3.1-beta.4 stage2c）

- **数据**：`assets/env/d26/d26_m01..12.png`（WOA 月气候态，0–200 m，code0=陆地/无 26℃ 等温线）；`EnvField.VARS` 加 `d26`，`EnvField.d26(lat,lon,month_frac)` 双线性+月插值（0=无数据，不当 0 m），`EnvField.d26_cell(cell,month_frac)` 是 192 格面积平均（覆盖 1° 格心、cos(lat) 权重、只有正值参与；全无→0）。
- **冷水坑 scaling**：`wlf = 1.0 if D26_cell<=0 else clamp(100/D26_cell,0.6,2.0)`；只在 `shelf_band==0` 的外海格：`cooling_rates=factor*wlf`、`sst -= COOLING_STEP*factor*wlf`。shelf_band>0 继续用 shelf_cap、不双重缩放；不改 dwell 阈值、`cooling_factor`、`COOLING_STEP`、恢复规律（恢复不乘 wlf）、MPI、sst_effect、r。
- **显示**：F3 探针 CellInspector 加「D26 xx m · TCHP≈xx kJ/cm²（薄/不利|过渡|中等|深/有利）」；无定义显示「—（…无 26℃ 等温线）」。TCHP 仅显示估算 `0.41·(SST−26)·D26`；阈值只作文本。

### NCEP 2018 逐日回放 · RH600 · 陆面温度（1.3.1-beta.4 stage2b）

- **数据**：`assets/env/daily_2018/` 六场 int16 `.bin`（u200/u850/v200/v850/rh600/tland）+ `manifest.json`；365×33×41、[day][lat][lon]、90–190E/10S–70N、2.5°；6 场共 5.93 MB。`[day][lat][lon]`；scale/offset/vmin/vmax 全在 manifest。`export_presets.cfg` include_filter 已包含。
- **回放**：`F=clim_month+(D_daily2018−mean_month_2018)`（NCEP 1981–2010 LTM + 2018 同月距平）；**u/v 各自加距平再按向量差**重建切变 ×1.94384；`doy_f=month_frac/12×365`，线性插值、12→0 环绕；固定季节（pause_timeline）用该月气候态；无随机。
- **AR(1) 已退役**：切变不再叠天气噪声；旧 `environment.noise` 只留快照 schema 兼容（新快照为空、不推进）。`EnvField.shear` / `rh600` / `land_t` 走逐日表。
- **RH600→r**：`dry=clamp((60−RH600)/20,0,1)`；`r -= 0.10/day × dry`（研究24 从 0.20 重标；`ORG_DRY_*` 常量；`organize_enabled=false` 时仍完整旧模型）。F3+D 显示 RH600/dry。
- **陆面温度**：`EnvField.land_t`（air.sig995→℃）只在 F3 探针显示「陆面温度 xx.x ℃」（海洋点不显示该行；也不显示 LAND_SST 哨兵行）；不喂 sst_effect / MPI / r，`LAND_SST=10` 与 land_decay 不动。
- 回归（研究24 重标 0.30/0.10 后）：organize 开 5 种子 mean peak **45.9**、ACE **61.6**、C1 **6.4**、C3 **0.2**、peak max **100.1**、受控10月峰值 **154.8**；organize 关不变（mean 48.2、ACE 69.5；对照 2a/2c 47.9/74.7）。详细数见探针日志。

---

## 三、资源包（1.3.0）

- **外置**：`resources/<包名>/`，不用重新导出 exe 就能换图标 / 音乐 / 字体 / 特效 / 配色
- 一个包由 `pack.json`（`pack.version = 9` 起）+ 若干数据文件 / 素材目录组成
- 内置 **Default**（虚拟包，程序化图标，不占磁盘）
- 设置 → **资源包**：卡片列表、预览、字体下拉、选项勾选、应用 / 刷新 / 重置
- **格式说明**：[docs/数据包规范.md](docs/数据包规范.md)

### 公开版 SMCY1.3 的取舍（版权）

| 缺的 | 原因 |
|---|---|
| **音乐** | 曲目（Force Thirteen 等）未获再分发授权 |
| **创中黑字体** | 「字魂58号-创中黑」商用需授权 |

想要的话自己放进 `resources/SMCY1.3/music/simulation/`、`front/` → 回到设置点「刷新」。

- **台风图标**：作者 **麦块姚是屑**（SMCY）。作者声明允许下载用于制作并发布风季动画、修改并发布图标；**转载图标本身需标注为转载**。
- 公开包自带 **Noto Sans SC**（SIL OFL 1.1）字体。
- 详细见资源包内 `NOTICE.txt`。

---

## 四、调试按键

| 键 | 作用 |
|---|---|
| `F3`（单按） | 探针：海温 / 风切变悬浮窗 开 / 关 |
| `F3+C` | 调试信息到控制台 |
| `F3+T` | 海温色块查看（1° 环境场 + 偏移 − 冷水坑；不开关探针） |
| `F3+Q` | 快捷键窗口 |
| `F3+W` | 全图风切变强度叠层 |
| `F3+D` | 强度倾向诊断（为什么增强/减弱；可展开全部数字） |
| `R` | 重新采样陆地掩膜（输出到控制台） |
| `F4` | 掩膜可视化循环（陆地 / 山区 / 浅海 …） |
| `F5` | 格子显示：陆地 → 全部 → 关 |
| `F6` | 调试 / 作弊面板（需 `config/simulation.cfg` 的 `[debug] allow_debug_cheats=true`） |
| `F7` | 藤原 / 影响圈显示（北红南蓝） |
| `Ctrl+Z` / `Ctrl+Y` | 路径点 撤销 / 重做 |
| `+` / `−`（含小键盘） | 缩放 |
| `Esc` | 关闭当前浮层 / 暂停菜单（F3+D、F6 调试、F3+Q 快捷键、风季结算各自由自己的 ESC 先关；F3 探针不挡快捷键） |

> `F3+…` = F3 按住时再按对应键（同时按住判断，没有等待时间）。`F3+T` 只切海温色块，不开关探针。
>
> **模态守卫**：F6 调试面板 / F3+D / F3+Q / 日期框 / 风季结算 / ESC 暂停 / 设置 / `paused` 开着时，滚轮缩放与 F3 前缀/组合键、F4–F7、R、+/− 等快捷键全部不处理（各面板自己的 ESC/关闭键仍有效）。**F3 海温探针不算模态**：只是鼠标悬浮提示，开着时滚轮与快捷键照常。

---

## 五、配置文件

### 玩家设置 `settings.cfg`（游戏目录）

音量、全屏、窗口大小、资源包、资源包选项 / 字体、单位、最佳路径导出方式……

> ⚠ **「模拟」标签页里的设置不写盘**：每次启动都回到默认
> （海温全局偏移 0℃、固定季节关、显示路径/名称/登陆信息开、记录扰动关）。

### 设计参数 `config/`（游戏目录）

`config/simulation.cfg` 分这些段：

```
[timing] [ocean] [intensity] [export] [debug] [fujiwhara] [merge] [path] [physics] [organize]
```

另有 `config/simulation_defaults.cfg`（重置模板）和 `config/sst.txt`（192 格基准海温，12 行 × 16 列）。

`[intensity]` 已废弃、不再读（超顶超抑制读 `[physics] super_typhoon_start/ramp`）；`[path]` 整段与部分旧键标了「已废弃、不再读」，文件内注释写明了每个键是否生效。

导出成 exe 后覆盖（2026-12-27 统一；`Constants` 与 `GameConfig` 共用 [scripts/SimConfigPaths.gd](scripts/SimConfigPaths.gd) 的**同一套优先级**，逐键覆盖、对所有段生效）：

1. **`<exe 目录>/config/simulation.cfg`** —— 首选；导出版首次启动自动释放内置副本，玩家可直接改。
2. **`<exe 目录>/simulation.cfg`** —— 旧版放置习惯，兼容回退（若已有它，首次启动**不会**再生成外部 config 把旧文件遮住）。
3. 打包在游戏里的 `res://config/simulation.cfg`。

任何段缺的键都会逐层往回归位（外部缺 → 旧版 → 内置 → 代码默认值）。配置改动一律**重启游戏后生效**（只在启动读取，运行中不会重载）。

---

## 六、与原版的差异

移植时刻意修正的地方（都有依据）：

1. **物理帧率 100 → 30 Hz**（Scratch 实际 30 fps，按 100 Hz 照搬会放大 3.33 倍）
2. **海温效应断崖 → 平滑门限**
3. **陆地减弱 → 指数式**（趋向 0 kt 背景强度；1.3.1-beta.3 前的文档写的 ~27 kt 是历史误值）
4. **陆地判定 → 像素级掩膜**（原版只填了高纬三行陆地，低纬陆地照样增强）
5. **新增浅海热库上限**（原版没有水深概念）
6. **地图经纬映射修正**
7. 1.3.0 起：**多台风**（藤原 / 合并）、**南半球图标**、**季节**按月份、**气压**极端值 Atkinson–Holliday 延续 等

---

## 七、技术信息

- **引擎**：Godot 4.7.2
- **地图**：`WPAC.png` 3000×2400（显示 1080×864），90°E ~ 190°E，10°S ~ 70°N
- **环境场**：1° 网格 100×80（SST / 风切变，12 个月，月间插值）；旧 16×12 = 192 格只留冷水坑 / 气压；陆地 / 地形 / 水深用**逐像素掩膜**
- **图标视频**：Theora `.ogv`，反预乘着色器 `assets/shaders/video_unpremultiply.gdshader`
- **存档**：`saves/ace_records.json`；最佳路径默认 `BestTrack/`
- **平台**：Windows（Web 版自 Beta.3 起停止提供）

---

## 八、版本历史

| 版本 | 说明 |
|---|---|
| **1.0.0** | 首个正式版：物理重写（指数陆地衰减、浅海热库上限、海温断崖修正）、海温数据外置、调试工具 |
| **1.1.0** | 模拟设置页、最佳路径数据集导出、超顶超增长抑制、扰动记录开关 |
| **1.1.1** | 修 3 个打包后暴露的 bug |
| **1.2.0** | 图标系统 / 轨迹线重做、最佳路径导出可选 NOAA / CMA、性能优化 |
| **1.3.0** | 资源包 v9 外置（图标 / 音乐 / 字体 / 特效 / 配色）；多台风 + 藤原效应；南半球图标；消散渐隐；季节曲线；RGB 曲线调色 + 1D LUT；缩放 ± 与跟随镜头；登陆信息多条；极端气压 AH 延续；固定季节 … |
| Alpha 1.0.0 | 首个可用版本：Scratch → Godot 的渲染与交互移植 |

---

## 九、许可证

**GNU General Public License v3.0** —— 见 [LICENSE](LICENSE)。

本工程是把一个 Scratch / TurboWarp 作品移植到 Godot 4 的重制版。

随包分发的第三方素材（只有这些）：

- **Noto Sans SC** — SIL Open Font License 1.1
- **台风图标** — 麦块姚是屑（SMCY），作者声明允许用于衍生作品，转载需标注
- **地图** — 麦块姚是屑

不在公开包内：**音乐**（版权归各曲作者）、**创中黑字体**。
