# headless tests (1.3.1-beta.3)

一键：

- Windows PowerShell 5.1：`powershell -ExecutionPolicy Bypass -File tools/test.ps1`
- PowerShell 7：`pwsh -File tools/test.ps1`
- 指定 Godot：`... -Godot "C:\path\godot.exe"`，或设环境变量 `GODOT`。

测试入口（`tools/test.ps1` 依次跑三个场景；runner 退出码：0=全过，非0=有失败或脚本错误）：
- `test_stage0.gd` / `test_stage0.tscn`：285 checks + stage2a 状态检查，当前 300
- `test_stage1.gd` / `test_stage1.tscn`：116 checks（种子子流/预设/快照/原子写/诊断）
- `test_stage2a.gd` / `test_stage2a.tscn`：97 checks（organize r ODE/边界/乘子/开关 A/B、眼径、暖心、ERC 双眼壁文案、side UI）
合计 `300 + 116 + 97 = 513 checks`。

### stage2a 覆盖

- r0 公式/夹取、`_update_organize` 方程（V80/SST29/shear20 平衡 0.6726）、上下界、陆地 −0.70/山区 −1.50、0.5→0.85 ≈1.9 天。
- `_wind_delta_detail` 的 organize mul 步骤：f(r) 只在 `delta>0 且 TROPICAL` 乘；负 delta/非热带不乘；`organize_enabled=false` 完整回到旧率基线（trop100 20.923137、trop60 −2.134395、旧切变系数 1.5）；新系数 shear20 → −7。
- 眼径 100/140/60/40/45/65 kt、R_eye clamp；暖心分段与 4 phase 系数/冷心；ERC 四种文案；Sidebar/DebugPanel/强度诊断显示。
- 快照新增 organize/organize_rate_per_day/organize_rng 由 stage1 snapshot roundtrip 覆盖（续跑 120 子步仍逐状态相等；老快照缺字段默认 r=0.5 并由 seed 重派生）。

### stage0 覆盖

1. 30 / 60 / 100 / 144 Hz 调度→同样 1 模拟日状态一致（wind/lat/lon/sst/shear/ACE/RNG）；`seconds_per_day` 只改真实时间换算；暂停清债务；掉帧丢债务（慢放）。
2. 改前 30Hz 基线：9 个固定状态 `_wind_delta_rate` 的 per-tick×120 = kt/天仍逐位保持；1000 帧全路径因 stage1 拆分子流**重录一次**（master_seed "1101"），对照 wind/lat/lon/sst/shear/sst_sum/dwell。
3. 科氏 `|lat|<2` 两半球对称。
4. ACE：20kt TD（哪怕 peak 曾 C5）不加；100kt EX 不加；33.5 加未取整 33.5²×1e-4=0.112225；33.4 不加。
5. 阈值边界 33.4/33.5、63.4/63.5、136.4/136.5；`is_tropical_storm` 统一；编号/命名用同一个 TS 判据；旧 30kt/33kt 门槛已退役。
6. 规则版本 `1.3.1-beta.3` 写入 StormRecord/session；旧存档缺字段不重算（AceArchive 标「旧规则」）。
7. 洋区 `basin_of`：W/B/C/S/P、边界；动态跨区重发新洋区编号、名字保留、旧号作废；同一洋区不重号；胚胎号也按洋区重发；非 W 不命名、不消耗 name cursor；`_step_storm` 跨 180°E 的集成验证。
8. 冷水坑：非热带不触发全图冷却；A/B 顺序无关；远处 B 不清 A 的 dwell；格内取最大 wind_kt（最强覆盖、不叠加）；`dwell_days`；恢复按模拟时间、0.125 天 apply、+0.05、封顶 base；无风暴也恢复。
9. `ResourcePacks.parse_options_text("")` / 空白返回 []（不报 JSON ERROR）。
10. 配置单一来源：`[ocean]` 旧 `land_decay_tau_*` 不存在，`[physics]` 18/16/9 与 `Const.LAND_DECAY_TAU_*` 一致；`debug.log` 已删并 .gitignore；测试未被忽略。
