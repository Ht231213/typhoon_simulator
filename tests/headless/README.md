# headless tests (1.3.2-stage0)

一键：

- Windows PowerShell 5.1：`powershell -ExecutionPolicy Bypass -File tools/test.ps1`
- PowerShell 7：`pwsh -File tools/test.ps1`
- 指定 Godot：`... -Godot "C:\path\godot.exe"`，或设环境变量 `GODOT`。

测试入口：`test_stage0.gd` / `test_stage0.tscn`（runner 退出码：0=全过，非0=有失败或脚本错误）。
覆盖矩阵（评审 §3.4 + 追加）：

1. 30 / 60 / 100 / 144 Hz 调度→同样 1 模拟日状态一致（wind/lat/lon/sst/shear/ACE/RNG）；`seconds_per_day` 只改真实时间换算；暂停清债务；掉帧丢债务（慢放）。
2. 改前 30Hz 基线：9 个固定状态 `_wind_delta_rate` 的 per-tick×120 = kt/天；1000 帧受控路径的 wind/lat/lon/sst/shear/sst_sum/dwell 对照。
3. 科氏 `|lat|<2` 两半球对称。
4. ACE：20kt TD（哪怕 peak 曾 C5）不加；100kt EX 不加；33.5 加未取整 33.5²×1e-4=0.112225；33.4 不加。
5. 阈值边界 33.4/33.5、63.4/63.5、136.4/136.5；`is_tropical_storm` 统一；编号/命名用同一个 TS 判据；旧 30kt/33kt 门槛已退役。
6. 规则版本 `1.3.2-stage0` 写入 StormRecord/session；旧存档缺字段不重算（AceArchive 标「旧规则」）。
7. 洋区 `basin_of`：W/B/C/S/P、边界；动态跨区重发新洋区编号、名字保留、旧号作废；同一洋区不重号；胚胎号也按洋区重发；非 W 不命名、不消耗 name cursor；`_step_storm` 跨 180°E 的集成验证。
8. 冷水坑：非热带不触发全图冷却；A/B 顺序无关；远处 B 不清 A 的 dwell；格内取最大 wind_kt（最强覆盖、不叠加）；`dwell_days`；恢复按模拟时间、0.125 天 apply、+0.05、封顶 base；无风暴也恢复。
9. `ResourcePacks.parse_options_text("")` / 空白返回 []（不报 JSON ERROR）。
10. 配置单一来源：`[ocean]` 旧 `land_decay_tau_*` 不存在，`[physics]` 18/16/9 与 `Const.LAND_DECAY_TAU_*` 一致；`debug.log` 已删并 .gitignore；测试未被忽略。
