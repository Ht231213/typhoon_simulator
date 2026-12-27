extends Node
## 全局数据表与仿真参数（autoload 单例，代码里用 Const.XXX 访问）。
##
## 这里所有数值都从原 Scratch 工程的 project.json 里逐字提取，未做任何四舍五入，
## 方便你对照 docs/ 里的分析文档逐项核对。

# ============================ 仿真基础节拍 ============================
# 这些值**从配置文件读**（`config/simulation.cfg`），不在代码里写死。
#
#   ① 打包在游戏里的默认值：`res://config/simulation.cfg`
#   ② 导出后想调参：把同名文件放到 **exe 同目录** 下的 `simulation.cfg`，会覆盖 ①
#
# 和玩家设置（游戏目录的 settings.cfg：音量 / 全屏）是**完全分开**的两套东西：
# 那份是运行时由玩家改的，这份是设计参数、随游戏发布。
#
# 背景：参考工程用 `wait(0.01)` 推进强度循环，名义 100 Hz，
# 但 Scratch / TurboWarp 默认只有 30 fps，`wait(0.01)` 实际约 1 帧 —— 真实速率是 30 次/秒。
# 按 100 Hz 照搬会把每模拟日的增量放大 3.33 倍。（用户 2026-10-15 指出）
# ⚠ 1.3.1-beta.3：物理已改为固定内部子步 SIM_SUBSTEP_DAYS=1/120 天，不随 physics_ticks_per_second 变；
#   下面的 TICKS_PER_SECOND/TICKS_PER_DAY/HOURS_PER_TICK 仅供旧调试显示（新物理不再读）。
const SIM_CONFIG_RES_PATH := "res://config/simulation.cfg"
const SIM_CONFIG_EXE_NAME := "simulation.cfg"

## 物理帧率（Hz）。启动时读配置 → 写进 `Engine.physics_ticks_per_second`。
var physics_ticks_per_second := 30
## 1 模拟日 = 多少真实秒
var SECONDS_PER_DAY := 4.0
## 无活跃台风时的空闲加速：1 模拟日 = 多少真实秒
var SECONDS_PER_DAY_IDLE := 1.0
## 1 真实秒 = 多少模拟小时（由 SECONDS_PER_DAY 反推）
var SIM_HOURS_PER_REAL_SECOND := 6.0

## 下面几个由上面的值派生，见 `_sync_tick_rate()`
var TICKS_PER_SECOND := 30
var TICKS_PER_DAY := 120
## 1.3.1-beta.3：物理固定内部子步 = 1/120 模拟日（原 30Hz 一步）；与引擎帧率、
## seconds_per_day、physics_ticks_per_second 无关。旧 per-tick 系数换算时 ×120。
const SIM_SUBSTEP_DAYS := 1.0 / 120.0
const SIM_SUBSTEPS_PER_DAY := 120.0

## 真正生效的配置文件路径（启动时会打到控制台）
var sim_config_source := "（内置默认值）"

# ------------------------- 导出（1.2.0 新增，`[export]` 段）-------------------------
## 最佳路径导出的初始 ISO 年份（**架空年份**，游戏内不显示年份）。
## 游戏内 `year_index` 从 1 开始；写盘时 ISO 年 = EXPORT_INITIAL_YEAR + year_index − 1。
var EXPORT_INITIAL_YEAR := 1
## 导出时的风速上限（kt）。只夹**导出值**，游戏内物理不受影响。
## 官方 IBTrACS 的 USA_WIND 文档范围是 0–300。
var EXPORT_MAX_WIND_KT := 300.0
## 是否把强度也填进 IBTrACS 的 USA 机构块。
## 默认 false = 只填共享块，导出文件里**不出现任何国家机构名**（用户 2026-10-20 的要求）。
var EXPORT_FILL_USA_AGENCY := false
## 最佳路径导出目录（`[export] best_track_dir`）。**空 = 游戏根目录下的 BestTrack/**。
## 用户 2026-10-30：游戏内 UI 不提供路径选择，但配置文件可以调。
var EXPORT_BEST_TRACK_DIR := ""
## 调试作弊面板（F6）是否允许打开。默认 false；开发期想让 F6 可用，
## 在 exe 同目录放一个 simulation.cfg 覆盖（[debug] allow_debug_cheats=true）。
## ⚠ 只限制「作弊」面板；其它显示类调试（F3+T 海温 / F3+W 风切变 / F4 / F5 / R / F7 等）不受影响。
var ALLOW_DEBUG_CHEATS := false

# ============================ 环流组织度 r（organize）v1（1.3.1-beta.3 stage2a）============================
## 文档：docs/模拟核心设计-环流完整度r与后续.md §2.6。
## 状态变量在 Storm.organize（0~1）；强度乘子 f(r)=clamp((r−0.30)/0.55,0,1) 只乘正增长且 phase==TROPICAL。
## sim cfg [organize] enabled=false → 完整旧模型（也使用旧切变直接系数 1.5）做 A/B 对照。
const ORG_GEN_BASE := 0.50
const ORG_GEN_SST_GAIN := 0.10
const ORG_GEN_NOISE := 0.06
const ORG_GEN_MIN := 0.38
const ORG_GEN_MAX := 0.66
const ORG_GEN_SST_LOW := 26.5
const ORG_GEN_SST_HIGH := 30.5
const ORG_GROW_PER_DAY := 0.80
const ORG_V_HALF := 120.0
const ORG_V_CAP := 170.0
const ORG_SST_MIN := 26.0
const ORG_SST_FULL := 29.0
const ORG_SHEAR_START := 12.0
const ORG_SHEAR_FULL := 40.0
## 1.3.1-beta.4 平衡重标（研究 24）：日回放后 6–10 月 10–20N 切变均值 17.9→24.7 kt，
## r 的切变 sink 需从旧统计的 0.55 降到 0.30（只改这一个 sink 值，growth/floor/ref 不动）。
const ORG_SHEAR_DECAY_PER_DAY := 0.30
const ORG_LAND_DECAY_PER_DAY := 0.70
const ORG_MOUNTAIN_DECAY_PER_DAY := 1.50
const ORG_FLOOR := 0.30
const ORG_REF := 0.85
const ORG_F_MAX := 1.00
## stage2b：RH600 干空气 → 环流组织度 r 的额外衰减（研究 22 §3 / 5；建议 0.15~0.25 取 0.20）。
## dry = clamp((60 − RH600)/20, 0, 1)；r -= 0.20/day × dry。
const ORG_DRY_RH_START := 60.0
const ORG_DRY_RH_FULL := 40.0
## var（默认 0.10；研究 24 从 0.20 降）便于纯 2a ODE 回归时临时置 0 隔离干空气项。
var ORG_DRY_DECAY_PER_DAY := 0.10
## 切变直接项（§2.7 去重）：旧 −1.5 → 新 −0.7 kt/天/kt。sim cfg [organize] shear_direct_kt_day_per_kt
var SHEAR_DIRECT_KT_DAY_PER_KT := 0.7
var ORGANIZE_ENABLED := true
const LEGACY_SHEAR_DIRECT_KT_DAY_PER_KT := 1.5
## 研究25 B / E1：离开 TROPICAL 后 r 不再按 S_sst/S_v 增长 → 改慢衰减（−0.15/天；
## EC/SC 在暖水也不再上涨，否则 SC gate 的 r 上限会失效）。取 0.15（研究员建议 0.10~0.20）。
const ORG_NON_TROPICAL_DECAY_PER_DAY := 0.15

## 研究25 A：跨半球硬规则（旋转方向与所在半球相反）。
##   wrong_hemi = (northern and lat < −0.5) or (not northern and lat > 0.5)  —— ±0.5° 为滞回带
##   一旦成立：r→0、禁止正增长、一次性 −30 kt；wrong_hemi_days≥0.5 天 或 |lat|≥1° → 直接消散；
##   northern 不翻、跨赤道不重编号（编号同步先跳过错误半球）。正常同半球风暴不受影响。
const WRONG_HEMI_LAT_BAND := 0.5
const WRONG_HEMI_PENALTY_KT := 30.0
const WRONG_HEMI_DISSOLVE_DAYS := 0.5
const WRONG_HEMI_DISSOLVE_ABS_LAT := 1.0


## r0：初生 0.38~0.66（SST 越高初始组织度略高）；noise 由该风暴 organize_rng 抽 U(−0.06,+0.06)。
static func organize_initial_r(sst: float, noise: float) -> float:
	return clampf(ORG_GEN_BASE + ORG_GEN_SST_GAIN * smoothstep(ORG_GEN_SST_LOW, ORG_GEN_SST_HIGH, sst) + noise,
		ORG_GEN_MIN, ORG_GEN_MAX)


## 强度效率乘子 f(r)：r≤0.30 → 0；r≥0.85 → 1。
static func organize_efficiency(r: float) -> float:
	return clampf((r - ORG_FLOOR) / (ORG_REF - ORG_FLOOR), 0.0, ORG_F_MAX)


static func organize_dry_factor(rh600: float) -> float:
	return clampf((ORG_DRY_RH_START - rh600) / (ORG_DRY_RH_START - ORG_DRY_RH_FULL), 0.0, 1.0)


# ============================ 暖心 / 眼径（只做显示，研究 21 §2.3 / §3.2）============================
## 暖心基准（K）：<34 = clamp(0.1·kt,0,4)；TS 4；C1 8；C2 10；C3/C4 12；C5+ 14。
static func warm_core_k_base(kt: float) -> float:
	if kt < 34.0:
		return clampf(0.1 * kt, 0.0, 4.0)
	if kt < 64.0:
		return 4.0
	if kt < 83.0:
		return 8.0
	if kt < 96.0:
		return 10.0
	if kt < 137.0:
		return 12.0
	return 14.0


## 眼径（显示，km）：RMW=rmw_km_from_kt；R_eye=clamp(0.8·RMW,8,50)；D_eye=2·R_eye·smoothstep(60,75,kt)。
## 1.3.1-beta.4 BUG2 / 研究25 D：门槛 60–75（53 kt 不能有眼；60 起显示；75 全开）；仅 phase==TROPICAL 由 Storm 层显示。
static func eye_radius_km(kt: float, lat: float) -> float:
	return clampf(0.8 * rmw_km_from_kt(kt, lat), 8.0, 50.0)


static func eye_open_factor(kt: float) -> float:
	return smoothstep(60.0, 75.0, kt)


static func eye_diameter_km(kt: float, lat: float) -> float:
	return 2.0 * eye_radius_km(kt, lat) * eye_open_factor(kt)


## TCHP 估算（仅显示，研究 23 §3.5）：0.41·(SST−26)·D26 kJ/cm²；D26<=0 或 SST<=26 → 0。
static func tchp_estimate_kj(sst: float, d26_m: float) -> float:
	if d26_m <= 0.0 or sst <= 26.0:
		return 0.0
	return 0.41 * (sst - 26.0) * d26_m


## TCHP 只作文字的阈值：<40 薄/不利；40~<60 过渡；60~<100 中等；≥100 深/有利。
static func tchp_text_label(tchp: float) -> String:
	if tchp < 40.0:
		return "薄/不利"
	if tchp < 60.0:
		return "过渡"
	if tchp < 100.0:
		return "中等"
	return "深/有利"



func _ready() -> void:
	_load_sim_config()
	_load_sst_data()
	_sync_tick_rate()


## 读 `config/sst.txt` 里的 192 个基础海温值。
## 支持 exe 同目录覆盖（导出后想换海温，放个同名文件到 exe 旁边就行）。
##
## ⚠ 和 `_read_sim_cfg` 一样要**手动剥 BOM**：用户拿记事本或 PowerShell 存过的
##   文件很容易带 UTF-8 BOM，直接按字节解析会把第一个数字读坏。
func _load_sst_data() -> void:
	var exe_dir := OS.get_executable_path().get_base_dir()
	var user_sst := exe_dir.path_join("config").path_join(SST_DATA_EXE_NAME)
	# 首次运行（仅导出版）：把内置 sst.txt 释放到 exe 同目录 config/
	if OS.has_feature("template") and not FileAccess.file_exists(user_sst):
		var src := FileAccess.open(SST_DATA_RES_PATH, FileAccess.READ)
		if src != null:
			var txt := src.get_as_text()
			src.close()
			DirAccess.make_dir_recursive_absolute(user_sst.get_base_dir())
			var dst := FileAccess.open(user_sst, FileAccess.WRITE)
			if dst != null:
				dst.store_string(txt)
				dst.close()
	var path := SST_DATA_RES_PATH
	var legacy := exe_dir.path_join(SST_DATA_EXE_NAME)
	if FileAccess.file_exists(user_sst):
		path = user_sst
	elif FileAccess.file_exists(legacy):
		path = legacy
	sst_data_source = path

	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("[Const] 打不开海温数据：%s（将全部按 26.5℃ 处理）" % path)
		BASE_SST = []
		for i in CELL_COUNT:
			BASE_SST.append(26.5)
		return
	var text := f.get_as_text()
	f.close()
	text = _strip_bom(text)

	# 去掉每行的 `#` 注释，剩下的按空白切
	var clean := ""
	for raw_line in text.split("\n"):
		var line: String = raw_line
		var hash_at := line.find("#")
		if hash_at >= 0:
			line = line.substr(0, hash_at)
		clean += line + " "

	var vals: Array[float] = []
	for tok in clean.replace("\t", " ").split(" ", false):
		var t: String = tok.strip_edges()
		if t.is_valid_float():
			vals.append(t.to_float())

	if vals.size() != CELL_COUNT:
		push_error("[Const] 海温数据应有 %d 项，实际读到 %d 项：%s" % [
			CELL_COUNT, vals.size(), path])
	# 补齐 / 截断，保证后面任何下标都不会越界
	while vals.size() < CELL_COUNT:
		vals.append(26.5)
	if vals.size() > CELL_COUNT:
		vals.resize(CELL_COUNT)
	BASE_SST = vals
	print("[Const] 海温数据：%s（%d 项）" % [sst_data_source, BASE_SST.size()])


## 剥掉 UTF-8 BOM（U+FEFF）。
##
## ⚠ **不要**写成 `text.begins_with("\uFEFF")` —— 导出成编译版脚本（`script_export_mode=2`）时，
##   那个字符串常量里的 U+FEFF 会被**吃掉、变成空串**；而 `begins_with("")` 恒为 true，
##   结果每次都把文件的**第一个字符**剥掉：
##     · `config/simulation.cfg` 首字符是 `;` → 第一行变成 `===…` → ConfigFile 报
##       `Expected value, got ''=''`（错误码 43）→ 整份配置静默退回内置默认值
##       （1.1.0 / 1.1.1 的导出包就是这样：陆地海温从 26.5℃ 掉到代码默认值）
##     · `config/sst.txt` 首字符是 `#`，恰好是注释，剥掉也无所谓 → 所以这个 bug
##       只在 `.cfg` 上暴露，`sst.txt` 看起来一切正常，极难查。
##   用**码位**判断就不会被编译器优化掉。
func _strip_bom(text: String) -> String:
	if text.length() > 0 and text.unicode_at(0) == 0xFEFF:
		return text.substr(1)
	return text


## 读 `config/simulation.cfg`，没有就用代码里的默认值。
## exe 同目录下的 `simulation.cfg` 优先，方便导出后调参。
func _load_sim_config() -> void:
	var base := _read_sim_cfg(SIM_CONFIG_RES_PATH)
	var base_ok := base.has_section("timing")

	var over_path := OS.get_executable_path().get_base_dir().path_join(SIM_CONFIG_EXE_NAME)
	var over := _read_sim_cfg(over_path)
	var over_ok := over.has_section("timing")

	if over_ok:
		sim_config_source = over_path
	elif base_ok:
		sim_config_source = SIM_CONFIG_RES_PATH

	physics_ticks_per_second = int(_cfg_num(base, base_ok, over, over_ok,
		"physics_ticks_per_second", physics_ticks_per_second))
	SECONDS_PER_DAY = _cfg_num(base, base_ok, over, over_ok,
		"seconds_per_day", SECONDS_PER_DAY)
	SECONDS_PER_DAY_IDLE = _cfg_num(base, base_ok, over, over_ok,
		"seconds_per_day_idle", SECONDS_PER_DAY_IDLE)
	COOLING_APPLY_INTERVAL_SECONDS = _cfg_num(base, base_ok, over, over_ok,
		"cooling_apply_interval_seconds", COOLING_APPLY_INTERVAL_SECONDS)

	# 陆地海温（[ocean] 段）——台风在陆地上时海温按这个值算，见 TyphoonSim ①
	LAND_SST = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "land_sst", LAND_SST)
	# 浅海热库上限（[ocean] 段）
	SHELF_CAP_100 = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "shelf_cap_100m", SHELF_CAP_100)
	SHELF_CAP_50 = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "shelf_cap_50m", SHELF_CAP_50)
	SHELF_CAP_20 = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "shelf_cap_20m", SHELF_CAP_20)
	SHELF_EXCESS_PULL = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "shelf_excess_pull", SHELF_EXCESS_PULL)
	# 物理/环境参数统一从 [physics] 段读取（2026-11-29；旧 [ocean]/[intensity] 对应项不再加载）
	SST_EFFECT_BASE = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "sst_effect_base", SST_EFFECT_BASE)
	SST_EFFECT_RAMP_LOW = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "sst_effect_ramp_low", SST_EFFECT_RAMP_LOW)
	SST_EFFECT_RAMP_HIGH = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "sst_effect_ramp_high", SST_EFFECT_RAMP_HIGH)
	SST_EFFECT_FACTOR_LOW = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "sst_effect_factor_low", SST_EFFECT_FACTOR_LOW)
	SST_EFFECT_FACTOR_HIGH = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "sst_effect_factor_high", SST_EFFECT_FACTOR_HIGH)
	LAND_DECAY_TAU_PLAIN = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "land_decay_tau_plain", LAND_DECAY_TAU_PLAIN)
	LAND_DECAY_TAU_MOUNTAIN = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "land_decay_tau_mountain", LAND_DECAY_TAU_MOUNTAIN)
	LAND_DECAY_TAU_MOUNTAIN2500 = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "land_decay_tau_mountain2500", LAND_DECAY_TAU_MOUNTAIN2500)
	SUPER_LIMIT_KT = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "super_typhoon_start", SUPER_LIMIT_KT)
	SUPER_RAMP_KT = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "super_typhoon_ramp", SUPER_RAMP_KT)
	EXTRATROPICAL_WEAKENING = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "extratropical_weakening", EXTRATROPICAL_WEAKENING)
	EXTRATROPICAL_WEAKENING_DONE = _cfg_num_in(base, base_ok, over, over_ok,
		"physics", "extratropical_weakening_done", EXTRATROPICAL_WEAKENING_DONE)
	# 1.3.1：风切变改由 1° 环境场（EnvField）给出 → 旧的切变随机游走参数已删除（不再读取）。
	# 陆地背景衰减仍来自 [ocean]（不在 [physics] 的 13 项清单内）
	LAND_DECAY_BG_KT = _cfg_num_in(base, base_ok, over, over_ok,
		"ocean", "land_decay_bg_kt", LAND_DECAY_BG_KT)

	# 导出（[export] 段）。只影响导出文件，不影响物理
	EXPORT_INITIAL_YEAR = int(_cfg_num_in(base, base_ok, over, over_ok,
		"export", "initial_year", float(EXPORT_INITIAL_YEAR)))
	EXPORT_MAX_WIND_KT = _cfg_num_in(base, base_ok, over, over_ok,
		"export", "max_wind_kt", EXPORT_MAX_WIND_KT)
	EXPORT_FILL_USA_AGENCY = _cfg_bool_in(base, base_ok, over, over_ok,
		"export", "fill_usa_agency", EXPORT_FILL_USA_AGENCY)
	# 导出目录（空 = 游戏根目录 BestTrack/）。用户 2026-10-30：UI 不给选，但配置文件可调。
	var dir_base: Variant = base.get_value("export", "best_track_dir", "") if base_ok else ""
	var dir_over: Variant = over.get_value("export", "best_track_dir", "") if over_ok else ""
	var dir_str := str(dir_over if dir_over != null and str(dir_over) != "" else dir_base)
	EXPORT_BEST_TRACK_DIR = dir_str.strip_edges()
	# 年份至少从 1 起（0000 年不是合法 ISO 年份）
	EXPORT_INITIAL_YEAR = maxi(1, EXPORT_INITIAL_YEAR)
	EXPORT_MAX_WIND_KT = maxf(1.0, EXPORT_MAX_WIND_KT)
	# 调试作弊面板开关（F6）：默认关；exe 同目录 simulation.cfg 可覆盖
	ALLOW_DEBUG_CHEATS = _cfg_bool_in(base, base_ok, over, over_ok,
		"debug", "allow_debug_cheats", ALLOW_DEBUG_CHEATS)
	if ALLOW_DEBUG_CHEATS:
		print("[Const] 调试作弊面板（F6）已允许（[debug] allow_debug_cheats=true）")
	# 2a：环流组织度 r 开关 + 切变直接项系数（[organize] 段；exe 同目录可覆盖）
	# 规范键 organize_enabled；旧短键 enabled 作为同义兼容
	var org_enabled_default := _cfg_bool_in(base, base_ok, over, over_ok,
		"organize", "enabled", ORGANIZE_ENABLED)
	ORGANIZE_ENABLED = _cfg_bool_in(base, base_ok, over, over_ok,
		"organize", "organize_enabled", org_enabled_default)
	SHEAR_DIRECT_KT_DAY_PER_KT = clampf(_cfg_num_in(base, base_ok, over, over_ok,
		"organize", "shear_direct_kt_day_per_kt", SHEAR_DIRECT_KT_DAY_PER_KT), 0.0, 5.0)
	print("[Const] 环流组织度 r=%s；切变直接项系数=%.2f kt/天/kt%s" % [
		"开" if ORGANIZE_ENABLED else "关（旧模型 A/B：切变直接项用 %.2f）" % LEGACY_SHEAR_DIRECT_KT_DAY_PER_KT,
		SHEAR_DIRECT_KT_DAY_PER_KT,
		"" if ORGANIZE_ENABLED else "（enabled=false 时忽略新系数）"])

	# 夹到合理范围，避免配置文件写错把游戏搞崩
	physics_ticks_per_second = clampi(physics_ticks_per_second, 1, 1000)
	SECONDS_PER_DAY = clampf(SECONDS_PER_DAY, 0.1, 600.0)
	SECONDS_PER_DAY_IDLE = clampf(SECONDS_PER_DAY_IDLE, 0.05, SECONDS_PER_DAY)
	COOLING_APPLY_INTERVAL_SECONDS = clampf(COOLING_APPLY_INTERVAL_SECONDS, 0.01, 60.0)
	# ⚠ 上限别卡到 10 —— 默认值 26.5 就是「海温项归零」的意思，卡 10 会被夹掉
	LAND_SST = clampf(LAND_SST, -30.0, 40.0)
	# 浅海上限：必须单调（越浅上限越低），且不能为负
	SHELF_CAP_100 = clampf(SHELF_CAP_100, 0.0, 1000.0)
	SHELF_CAP_50 = clampf(SHELF_CAP_50, 0.0, SHELF_CAP_100)
	SHELF_CAP_20 = clampf(SHELF_CAP_20, 0.0, SHELF_CAP_50)
	SHELF_EXCESS_PULL = clampf(SHELF_EXCESS_PULL, 0.0, 0.1)
	# 陆地指数衰减：τ 必须为正且单调（越高越短）
	LAND_DECAY_BG_KT = clampf(LAND_DECAY_BG_KT, 0.0, 60.0)
	LAND_DECAY_TAU_PLAIN = clampf(LAND_DECAY_TAU_PLAIN, 1.0, 500.0)
	LAND_DECAY_TAU_MOUNTAIN = clampf(LAND_DECAY_TAU_MOUNTAIN, 1.0, LAND_DECAY_TAU_PLAIN)
	LAND_DECAY_TAU_MOUNTAIN2500 = clampf(LAND_DECAY_TAU_MOUNTAIN2500, 1.0,
		LAND_DECAY_TAU_MOUNTAIN)
	# 超顶超：门槛要大于 0，ramp 要大于 0（否则除零）
	SUPER_LIMIT_KT = clampf(SUPER_LIMIT_KT, 50.0, 600.0)
	SUPER_RAMP_KT = clampf(SUPER_RAMP_KT, 1.0, 600.0)

	SIM_HOURS_PER_REAL_SECOND = 24.0 / SECONDS_PER_DAY
	print("[Const] 仿真节拍配置：%s" % sim_config_source)
	print("[Const] 帧率=%d Hz  1 模拟日=%.2f 秒  空闲=%.2f 秒  降温间隔=%.2f 秒  陆地海温=%.1f℃" % [
		physics_ticks_per_second, SECONDS_PER_DAY, SECONDS_PER_DAY_IDLE,
		COOLING_APPLY_INTERVAL_SECONDS, LAND_SST])
	print("[Const] 超顶超抑制：超过 %.0f kt 后增长额外除以 1+(Kt−%.0f)/%.0f" % [
		SUPER_LIMIT_KT, SUPER_LIMIT_KT, SUPER_RAMP_KT])


## 读一个 .cfg 并解析。**手动读文本再 parse**，不要直接用 `ConfigFile.load()`：
##
## ⚠ `ConfigFile.load()` 遇到 **UTF-8 BOM** 会返回 OK 但解析出**空段**
##   （实测 `get_sections()` 只拿到 `[""]`，`has_section("timing")` 为 false）。
##   用户拿记事本 / PowerShell 存过的文件很容易带 BOM，那样配置会**静默失效**、
##   悄悄退回代码默认值，很难查。这里统一剥掉 BOM 再解析。
func _read_sim_cfg(path: String) -> ConfigFile:
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(path):
		return cfg
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("[Const] 打不开配置文件：%s" % path)
		return cfg
	var text := f.get_as_text()
	f.close()
	text = _strip_bom(text)
	var err := cfg.parse(text)
	if err != OK:
		push_warning("[Const] 配置文件解析失败（错误码 %d）：%s" % [err, path])
	return cfg


## 取一个配置值：[timing] 段。exe 旁边的覆盖文件优先，其次内置文件，最后用代码默认值
func _cfg_num(base: ConfigFile, base_ok: bool, over: ConfigFile, over_ok: bool,
		key: String, fallback: float) -> float:
	return _cfg_num_in(base, base_ok, over, over_ok, "timing", key, fallback)


## 取一个配置值（指定段）
func _cfg_num_in(base: ConfigFile, base_ok: bool, over: ConfigFile, over_ok: bool,
		section: String, key: String, fallback: float) -> float:
	if over_ok and over.has_section_key(section, key):
		return float(over.get_value(section, key))
	if base_ok and base.has_section_key(section, key):
		return float(base.get_value(section, key))
	return fallback


## 取一个布尔配置值（指定段）。配置文件里写 `true/false`（ConfigFile 会存成 bool）
func _cfg_bool_in(base: ConfigFile, base_ok: bool, over: ConfigFile, over_ok: bool,
		section: String, key: String, fallback: bool) -> bool:
	if over_ok and over.has_section_key(section, key):
		return bool(over.get_value(section, key))
	if base_ok and base.has_section_key(section, key):
		return bool(base.get_value(section, key))
	return fallback


## 把配置里的帧率真正应用到引擎，并同步所有「按 tick 计数」的派生量。
## ⚠ 必须在任何节点跑 _physics_process 之前调用（Const 是第一个 autoload，安全）。
func _sync_tick_rate() -> void:
	Engine.physics_ticks_per_second = physics_ticks_per_second
	TICKS_PER_SECOND = maxi(1, physics_ticks_per_second)
	TICKS_PER_DAY = maxi(1, int(round(SECONDS_PER_DAY * float(TICKS_PER_SECOND))))
	# 每个 tick 代表多少模拟小时（陆地指数衰减要用）
	HOURS_PER_TICK = 24.0 / float(TICKS_PER_DAY)
	COOLING_APPLY_INTERVAL_TICKS = maxi(1, int(round(
		COOLING_APPLY_INTERVAL_SECONDS * float(TICKS_PER_SECOND))))
	# 物理按模拟日计；固定参考 4 秒/天（旧默认）折算，不被 fps/seconds_per_day 改动影响
	COOLING_APPLY_INTERVAL_DAYS = clampf(COOLING_APPLY_INTERVAL_SECONDS / 4.0, 0.0001, 100.0)

# ============================ 地图与网格 ============================
## 地图逻辑尺寸（世界坐标）。WPAC.png 原始是 3000x2400，比例 1.25，这里按比例缩小。
const MAP_W := 1080.0
const MAP_H := 864.0
const MAP_ASPECT := MAP_W / MAP_H          # 1.25

const COLS := 16
const ROWS := 12
const CELL_W := MAP_W / COLS               # 67.5 px
const CELL_H := MAP_H / ROWS               # 72 px
const CELL_COUNT := COLS * ROWS            # 192

## WPAC.png 覆盖的地理范围。
##
## ⚠ 2026-10-11 校正：**比例尺原来是错的（小了 25%）**
##   旧值来自用户给的基准点（100°E=x80.5、120°E=x242.5、0°=y567、20°N=y405 …），
##   那批点是在一张 **810×648**（= 1080×864 的 75%）的图上量的，所以整批都小了 0.75 倍：
##       用户值 567 / 405 / 243 / 81   vs   真值 756 / 540 / 324 / 108   （比值正好 0.75）
##       用户值 8.1 像素/度             vs   真值 10.8 像素/度            （比值正好 0.75）
##
##   真值是从 **WPAC.png 自己印的经纬网标签**上直接读出来的（逐条交叉验证）：
##       印线在原图 y≈300  → 世界 108    →  60°N
##       印线在原图 y≈600  → 世界 216    →  50°N
##       印线在原图 y≈900  → 世界 324    →  40°N
##       印线在原图 y≈1200 → 世界 432    →  30°N
##     印线间距恒为 300 原图像素 = 10° → 30 原图像素/度 → **世界 10.8 像素/度**
##     外推：赤道在原图 y=2100 → **世界 y=756**；图幅 = 100°经 × 80°纬
##
##   旁证：按 10.8 算，16 列格子宽 67.5÷10.8 = 6.25°，与参考工程
##   `go to x:(-225+(列号*30))` 在 4.8 像素/度下的 30px = 6.25° 完全一致。
const GEO_LON_MIN := 90.06
const GEO_LON_MAX := 190.06
const GEO_LAT_MIN := -10.0
const GEO_LAT_MAX := 70.0
## 赤道在世界坐标里的 y（= 756）。纬度换算的唯一基准。
const EQUATOR_WORLD_Y := 756.0
## 1° 对应多少世界像素（= 30 原图像素/度 × 0.36）
const PX_PER_DEGREE := 10.8

## 台风活跃纬度上限。超过这里（且海温也够低）就开始向温带气旋变性。
const TYPHOON_LAT_LIMIT := 45.0
## 海温低于这个值才算具备变性条件（与纬度组成双条件）
const EXTRATROPICAL_SST_THRESHOLD := 24.0
## 变性过程持续多少模拟天（渐变：热带 → 变性中 → 温带气旋）
const EXTRATROPICAL_TRANSITION_DAYS := 0.75
## 「温带 → 热带」回退耗时 = 正向 × 2.5（现实里热带变性比正向变性罕见，
## 且比正向慢；用户 2026-10-30 要求可逆，Lead 要求 2~3 倍）
const EXTRATROPICAL_REVERT_DAYS := EXTRATROPICAL_TRANSITION_DAYS * 2.5

# ---- 温带变性（ET）连续指数（研究文档 10 号，用户 2026-11-06）----
## 触发指数下限（等效 30~42°N 动态触发）
const TRANSITION_B_START := 0.65
## 低于这个 B 则不再继续往温带推（滞回）
const TRANSITION_B_KEEP := 0.55
## 强度门槛：<20 kt 不变性；20~34 kt 概率减半
const TRANSITION_MIN_KT := 20.0
## 极端环境下的失败 → 非锋面 ET / 冷心消散（仍然显示 EX）
const TRANSITION_STRONG_B := 0.85
## 变回热带（TT）的苛刻条件
const TT_SST_MIN := 27.0
const TT_LAT_MAX := 30.0
const TT_SHEAR_MAX := 10.0

# ---- 副热带（SC）独立 gate（研究25 B；不再用 B 指数当 SC 判据）----
## gate：SST≥21 且 10≤shear≤30 且 0.20≤r≤0.75 且 |lat|≤45
##   · TRANSITIONING 结束：gate 通过 → SC 12%（原无条件 10%）；不过 → EC（SST<21 必 EC）
##   · EC→SC：gate 通过才 2%/6h × multiplier（封顶 ×2.5）；不过 → 0
##   · SC→TC：另需 r≥0.50；SC→EC：SST<21 或 r<0.15 → 确定性 EC，其余按 _sc_transition_probs
const SC_GATE_SST_MIN := 21.0
const SC_GATE_SHEAR_MIN := 10.0
const SC_GATE_SHEAR_MAX := 30.0
const SC_GATE_R_MIN := 0.20
const SC_GATE_R_MAX := 0.75
const SC_GATE_LAT_MAX := 45.0
const SC_TRANSITION_END_SC_CHANCE := 0.12
const EC_TO_SC_BASE_PER_6H := 0.02
const EC_TO_SC_MULT_CAP := 2.5
const SC_TO_TC_R_MIN := 0.50
const SC_TO_EC_SST_FLOOR := 21.0
const SC_TO_EC_R_FLOOR := 0.15

# ------------------------- 西风带 / 风切变 -------------------------
## 2026-12-21 / 1.3.1：风切变改由 1° 环境场（EnvField：12 月气候态 + 月间插值 + 每格 AR(1)）给出，
## 单位直接是 kt（旧的 0~500 内部刻度 + 纬度分档瞬间顶满 + 每 0.1s ±5 随机游走 已删除）。
## 旧的分档目标/步长/上限与随机游走常量已在 1.3.1 全部删除（切变改为 kt 环境场）。

# ============================ 强度自限（B′ + 眼壁置换）============================
# 背景：参考的 ΔKt 公式里**没有任何与 Kt 有关的负反馈**（唯一相关的是地转项 Kt/20），
# 所以只要暖池正效应 > 0，就以恒定的 ≈ +34 kt/秒 一路涨，没有任何东西能让它慢下来。
# 实测：Kt = 40 / 120 / 300 / 400 时 ΔKt 都是 +0.347/tick。
# 参考工程自己的存档里 `巅峰风速 = 503.54`，说明它本来就这样。
# 用户 2026-10-15 决定：不设硬顶（要大数值），改用下面两套「软」机制。

## （`TICKS_PER_SECOND` / `TICKS_PER_DAY` 定义在文件顶部「仿真基础节拍」一节，
##   由 `config/simulation.cfg` + `_sync_tick_rate()` 算出，别在这里再声明。）

# ------------------------- B′：MPI 软自限 -------------------------
## 海温 → 潜在最大强度（kt）。26.5℃ 基准给 120 kt，每升 1℃ 加 20 kt。
## 取 30.0 做地板，避免低海温算出负数。
## 用法：ΔKt /= (1 + Kt/MPI)。Kt = MPI 时减半，Kt = 4×MPI 时降到 1/5，
## **永不归零**，所以仍然能涨到大数值，只是越来越慢。
## 2026-12-22 再标定：110 → 120（29.11℃→172.2，预热池 169.8→179.8）。
static func mpi_for_sst(sst: float) -> float:
	return maxf(30.0, 120.0 + (sst - 26.5) * 20.0)

# ------------------------- 海温效应（原参考「效应-海温」）-------------------------
# 参考原文是三段分支（ΔT = 当前海温 − 26.5）：
#     ΔT > 3.5 且不在陆地 → ΔT × 0.8
#     1.0 < ΔT < 3.5      → ΔT × 0.3
#     其余                → ΔT × 0.8
#
# ⚠ 这个写法有两个**断崖**（严格大于号，台阶实际落在 27.5→27.6 和 29.9→30.0 这两步上，
#   实测扫过一遍，见 task-2 的曲线测试）：
#     27.5℃ → 0.80   27.6℃ → 0.33   （一步掉了 0.47）
#     29.9℃ → 1.02   30.0℃ → 2.80   （一步涨了 2.75 倍）
#   后果不只是数值难看，而是**方向错了**：夏季近岸浅水常 >30℃ 走强支、
#   开阔洋面 29~30℃ 走弱支 → **近岸比外海更适合增强**，与实际相反
#   （用户实测 8-9 月近岸 150 kt → 180 kt）。
#
# 改法（Lead 2026-10-16 定的规格，task-2）：保留「暖池才爆发」的设计意图，
# 但把台阶换成**平滑门限**：
#     系数 = 0.3 + 0.5 × smoothstep(26.5, 30.5, 海温)
#   26.5℃ 给 0.3、30.5℃ 给 0.8，中间单调过渡，**处处连续**。
#   两端的取值就是原来那两条直线（×0.3 与 ×0.8），所以冷端和高海温端行为不变，
#   只有 1.0 < ΔT < 3.5 这一段被抬起来——它原来被系统性压低，
#   而现实中 28~30℃ 恰恰是台风增强的主力区间（见 docs/研究/01 的 A 节）。
#
# ⚠ 顺带清掉的两处（都**不改变数值**）：
#   · `not storm.landfall` 是**死代码**：陆地上 ΔT > 3.5 时第一支为假，
#     第二支又要求 ΔT < 3.5 也为假 → 落进 `else` 仍是 ×0.8，与不在陆地时完全一样。
#   · 原来的 `else: ΔT × 0.8` 和第一支同值，直接合并。
#
# ⚠ Godot 内置的 `smoothstep` 是**三次 Hermite**（两端导数为 0），不是直线段。
#   端点值与规格给的 0.3 / 0.8 完全一致，中间比直线更平缓，仍然单调连续。
var SST_EFFECT_BASE := 26.5          # 参考的基准海温，ΔT = 海温 − 它
var SST_EFFECT_RAMP_LOW := 26.5      # 平滑门起点：系数 = 0.3
var SST_EFFECT_RAMP_HIGH := 29.5     # 平滑门终点：系数 = 0.8（包 E：30.5 → 29.5）
var SST_EFFECT_FACTOR_LOW := 0.3     # 参考中间带（1<ΔT<3.5）的系数
var SST_EFFECT_FACTOR_HIGH := 0.8    # 参考强支（ΔT>3.5）的系数


## 原参考的「效应-海温」。返回值在 TyphoonSim._wind_delta_rate 里还要再
## `×2.4 + 0.5`（包 E）才进主体公式，别在这里提前乘。
func sst_effect(sst: float) -> float:
	var sst_diff := sst - SST_EFFECT_BASE
	var t: float = smoothstep(SST_EFFECT_RAMP_LOW, SST_EFFECT_RAMP_HIGH, sst)
	return sst_diff * (SST_EFFECT_FACTOR_LOW
		+ (SST_EFFECT_FACTOR_HIGH - SST_EFFECT_FACTOR_LOW) * t)

# ------------------------- 眼壁置换循环（ERC）-------------------------
# 按真实气象学：强台风外围生成**第二圈眼墙** → 外眼墙收缩、切断内眼墙水汽 →
# 内眼墙崩溃、**强度暂时下降** → 外眼墙接管成新眼墙 → **重新增强**，常常超过原强度。
# 真实周期约 1~3 天，其中减弱阶段 6~24 小时，可反复发生（如 2004 年的 Ivan）。
## 低于这个强度不会发生（约等于 C3；真实 ERC 也基本只在强台风上出现）
const ERC_MIN_KT := 100.0
## ⚠ 触发用的是**倒计时**，不是「每 tick 掷骰子」。
##   以前的写法是每 tick 概率 = sim_delta / 3天，平均要等 3 天才触发——
##   可台风 3 天就从 100 kt 涨到 170 kt 了，所以实际变成「170 kt 才置换」。
##   现在改成：强度第一次够上 ERC_MIN_KT 后，只等下面这么点时间就触发。
const ERC_FIRST_WAIT_MIN := 0.08
const ERC_FIRST_WAIT_MAX := 0.30
## 之后两次置换之间的间隔（天），随机取。加上三个阶段共 1.55 天，
## 总周期约 2.0~3.0 天，和真实（1~3 天）一致。
const ERC_INTERVAL_MIN := 0.5
const ERC_INTERVAL_MAX := 1.5
## ① 外眼墙生成期（天）：强度停滞
const ERC_FORMING_DAYS := 0.5
##   停滞期还保留多少增长（0.15 = 只留 15%）
const ERC_FORMING_SUPPRESS := 0.15
## ② 内眼墙崩溃期（天）：在这段时间里把目标跌幅扣完
const ERC_COLLAPSE_DAYS := 0.35
## ③ 新眼墙接管、重新增强期（天）。失败时改用 ERC_FAIL_RECOVERY_DAYS
const ERC_RECOVERY_DAYS := 0.7
## 跌幅 = 触发时的强度 × 下面的比例
## 成功：外眼墙组织成功 → 只是短暂减弱，随后爆发式恢复
const ERC_SUCCESS_DIP_FRACTION := 0.12
## 失败：外眼墙没组织起来 → **核心结构崩溃**，掉一大截
const ERC_FAIL_DIP_FRACTION := 0.35

# ---- 失败判定：风切变太大 或 海温太低 ----
# 真实原因：强垂直风切变会把涡旋切歪、外眼墙组织不起来；
# 海温不够时也没有多余能量去维持内外两圈眼墙。
## 切变改 kt 后按研究 08 号 §5.2 重标：15 / 30 kt（原来是内部刻度 40 / 100）。
const ERC_FAIL_SHEAR_START := 15.0
## 风切变到这里基本必崩
const ERC_FAIL_SHEAR_FULL := 30.0
## 海温低于这里开始危险
const ERC_FAIL_SST_START := 27.0
## 海温低到这里基本必崩
const ERC_FAIL_SST_FULL := 25.0
## 失败概率的上限（永远留一点运气，不会 100% 必崩）
const ERC_FAIL_MAX_P := 0.95

# ---- 恢复期 ----
## 成功后重新增强的放大倍数（爆发式）
const ERC_SUCCESS_RECOVERY_BONUS := 1.35
## 失败后恢复期的放大倍数（< 1 = 恢复得很吃力）
const ERC_FAIL_RECOVERY_BONUS := 0.6
## 失败后恢复期延长到多少天（结构坏了要更久才缓过来）
const ERC_FAIL_RECOVERY_DAYS := 1.2

# ------------------------- 半球（地转偏向力）-------------------------
# ⚠ 2026-12-06 用户要求：跨赤道惩罚**还原成 1.2.0 那套**（1.2.0 commit dd215c9），
#   即 `TyphoonSim._wind_delta_rate` ③/⑦ 的「科氏项」，本文件没有额外常量（数值硬编码在那边）。
#
# ⚠ `Storm.northern` 在投放时按**起始纬度**定一次，之后**永不改变**。
#   这是参考的行为，也是正确的：半球是台风所属区域的属性，不该跟着赤道翻。
#   （曾经试过「每 tick 跟随当前位置」，那是错的，已撤销。）
#
# ⚠ 但要注意参考那两支条件本身是不对称的：
#     北半球：`当前纬度 < 2`        → 效应 = −1
#     南半球：`−2 < 当前纬度`       → 效应 = −1
#   后一个条件对**任何北纬**都成立。所以如果一场台风的起始纬度在南半球
#   （`northern = false`），它北上过赤道后会一直吃 `ΔKt −= Kt/20`。
#   实测 Kt=53.9、纬度 22°N 时是 **−269 kt/秒**，1 秒就掉到 2 kt。
#   这是参考原样，**没有改**；投放时要注意别把起始点放在赤道以南。

# ------------------------- 多台「半自动路径」（2026-11-29，研究员文档 13 号）-------------------------
# 模型 B：路径=引导意图；路径时钟**不冻结**；藤原给 drift_vel（泄漏积分，τ=6h）；
# 干扰消失后方向回正、偏移保留；横向用 6 km/h 慢回拉（0=纯 A 真实向）。
# 单台模式 drift 恒 0（严格沿路径）。

## 世界坐标 ↔ 公里（PathLayer.KM_TO_WORLD_PX 同一换算）
const KM_TO_WORLD_PX := 0.0973
const WORLD_PX_TO_KM := 1.0 / 0.0973

## 引导调整时间常数（小时）：a = v_target/τ；研究员 §5.2
const DRAG_TAU_H := 6.0
## 藤原互旋公式 K：v_rel = K·(V1+V2)/d [km/h]（研究员真实值 50）
const FUJIWHARA_K := 50.0
## 游戏性放大系数（2026-11-29 用户：影响幅度太小；建议 ×2，可回退 1.0）
const FUJIWHARA_GAME_SCALE := 2.0
## 近距增强：v_rel 在 d_int 内额外乘 (1 + NEAR_BOOST·(1-d/d_int))，近处更陡
const FUJIWHARA_NEAR_BOOST := 0.8
## 两阶段阈值（2026-11-29 用户）：强度影响从约 100px（≈1030km）开始；
## C2 以下随平均 kt 降低而缩小，极弱约 30px（≈308km）。
const STRENGTH_RANGE_MAX_PX := 100.0
const STRENGTH_RANGE_MIN_PX := 30.0
const STRENGTH_RANGE_FULL_KT := 83.0
## 单对每颗的互旋线速度上限（km/h；配合 GAME_SCALE 提到 20）
const FUJIWHARA_MAX_V_KMH := 20.0
## 单对路径加速度上限（px/h²）：a = v_target/τ
const FUJIWHARA_MAX_ACCEL := 0.35
## N 体（≤6 台）叠加后的总加速度上限（px/h²）
const MAX_INTERFERENCE_ACCEL := 0.7
## drift 总速度上限（km/h，防多对叠加过大）
const MAX_DRIFT_V_KMH := 25.0
## 干扰强度淡入淡出时长（模拟小时）
const INTERFERENCE_SMOOTH_H := 0.75
const INTERFERENCE_EPS := 0.01

## 横向慢回拉（B 型；0 = 纯 A 真实向）：只作用在法向，沿路径方向不拉
const LATERAL_PULL_KMH := 6.0
const LATERAL_PULL_MAX_KMH := 8.0
const LATERAL_PULL_START_H := 12.0     # 交互结束后 12h 才启动
const LATERAL_PULL_MIN_KM := 10.0      # 偏差小于 ~10km 不回拉
## 偏差超过此值 → UI 显示「预报失效」（仅提示，不改变物理）
const FORECAST_INVALID_PX := 100.0

## 强度压制（研究 20 号 §4.2）：−12·smoothstep(1−d/d_moist)·2w_other/(w_self+w_other) [kt/天]
const SUPPRESS_MAX_KT_PER_DAY := 12.0
const SUPPRESS_TOTAL_CAP_KT_PER_DAY := 15.0
## 距离衰减：d_moist = 0.8·d_int；g = smoothstep(1 − d/d_moist)；d_int 见 pair_geometry

## 合并/核心必死范围（研究 20 号 §3 / §6）
## d_core = clamp(CORE_R34_COEF·(R34a+R34b) + CORE_WIND_COEF·max(wind_a,wind_b), 80, 300) km
const CORE_R34_COEF := 0.25
const CORE_WIND_COEF := 0.30
const CORE_KM_MIN := 80.0
const CORE_KM_MAX := 300.0
const CORE_DOMINANCE_RATIO := 1.25
const CORE_EVEN_DIP_FRACTION := 0.15
## d_merge 已退休（旧 0.5·sum 150–420）；以下两常量仅留作历史/旧外部引用
const MERGE_KM_MIN := 150.0
const MERGE_KM_MAX := 420.0
const MERGE_CAP_KM_MIN := 350.0        # d_cap = clamp(0.9(R34a+R34b), 350, 650)
const MERGE_CAP_KM_MAX := 650.0
## 从 d_cap 圈内累计 6h 允许甩飞；进入 d_core 后的核心合并/衰亡也在此时间内完成
const MERGE_HOURS := 6.0
## 捕获阶段：d<d_cap 圈内**累计** >= 此小时数才允许甩飞/合并（2026-12-22 重做；不再要求距离连续减小）
const MERGE_APPROACH_H := 6.0
## 捕获后先 roll 甩飞：30% 甩飞 / 70% 不甩（继续到 d_core 核心结算）
const EJECT_PROB := 0.30
## 被甩者获得的速度（km/h）与给对方的反冲比例
const EJECT_SPEED_KMH := 25.0
const EJECT_RECOIL := 0.25
## 同一对台风甩飞后的冷却（小时），防反复甩
const EJECT_COOLDOWN_H := 48.0
const MERGE_ABSORB_SIZE_RATIO := 1.8   # A 大吞小：R34 比 ≥1.8 或 kt 差 ≥40
const MERGE_ABSORB_KT_DIFF := 40.0
const MERGE_BONUS_MIN_KT := 3.0        # 幸存者 = 取大 + 3~8（上限 +10）
const MERGE_BONUS_MAX_KT := 8.0
const MERGE_BONUS_CAP_KT := 10.0
const MERGE_EVEN_SIZE_MIN := 0.67      # B 势均力敌：R34 比 0.67~1.5 且 |Δkt|<25
const MERGE_EVEN_SIZE_MAX := 1.5
const MERGE_EVEN_KT_DIFF := 25.0
const MERGE_WEAKEN_BOTH_KT := 10.0     # 过渡期双方各 −10
const MERGE_REORG_DELAY_H := 6.0       # B 合并后 6~12h 重组期
const MERGE_COLLAPSE_KT := 40.0        # C 两败俱伤：双方 kt<40 且 d<0.5·d_merge 且环境差
const MERGE_COLLAPSE_DIST_FACTOR := 0.5
const MERGE_COLLAPSE_SST := 26.5
const MERGE_COLLAPSE_SHEAR := 15.0
## 合并以强度表达后的概率：多数双方减弱；少数一方增强；两败俱伤
## 幸存者成熟度：剩余增强空间（MPI/峰值 - 当前 kt）
const MERGE_REMAINING_MATURE_KT := 10.0   # 剩余 <10kt → 成熟/近峰值
const MERGE_REMAINING_DEVELOP_KT := 15.0  # 剩余 >15kt 且环境好 → 发展期
const MERGE_ENV_SST_MIN := 26.5
const MERGE_ENV_SHEAR_MAX := 10.0
## 合并强度结算幅度（研究员表）：减弱中位 -8（-3~-45）、增强中位 +5（+3~+15）
const MERGE_WEAKEN_MEDIAN_KT := -8.0
const MERGE_WEAKEN_MIN_KT := -45.0
const MERGE_ENHANCE_MEDIAN_KT := 5.0
const MERGE_ENHANCE_MIN_KT := 3.0
const MERGE_ENHANCE_MAX_KT := 15.0
const MERGE_ENHANCE_BONUS_KT := 5.0
## D（一方消失）占余下 8%

## R34（34kt 风圈四象限平均半径）：峰值 103 kt ≈ 278 km，之后缓降；研究员 §4.2
static func r34_km_from_kt(kt: float) -> float:
	var r := 0.0
	if kt <= 103.0:
		r = 130.0 + 2.176 * (kt - 35.0)     # 35→130, 103→278
	else:
		r = 278.0 - 0.65 * (kt - 103.0)     # 103→278, 175→231
	return maxf(r, 90.0)

## RMW（Willoughby 2006；研究员 §4.2）：仅展示/将来用
static func rmw_km_from_kt(kt: float, lat: float) -> float:
	var v_ms := kt * 0.514
	var r := 46.4 * exp(-0.0155 * v_ms + 0.0169 * absf(lat))
	return clampf(r, 10.0, 80.0)
## 变性中每天的额外衰减（节/天）。参考里没有这一项，是本工程保留的附加项。
var EXTRATROPICAL_WEAKENING := 4.5
## 完全变性后每天的额外衰减（节/天），比变性中更快
var EXTRATROPICAL_WEAKENING_DONE := 5.5

## 地图上的经纬网刻度（只用于显示）
const GRID_LON_STEP := 10.0
const GRID_LAT_STEP := 5.0

## 便捷换算：坐标 ↔ 经纬度（和 GEO_* 范围严格等价，改用 GEO_LON_MIN / EQUATOR_WORLD_Y）
static func world_x_from_lon(lon: float) -> float:
	return (lon - GEO_LON_MIN) * PX_PER_DEGREE


static func world_y_from_lat(lat: float) -> float:
	return EQUATOR_WORLD_Y - lat * PX_PER_DEGREE


static func lon_from_world_x(x: float) -> float:
	return x / PX_PER_DEGREE + GEO_LON_MIN


static func lat_from_world_y(y: float) -> float:
	return (EQUATOR_WORLD_Y - y) / PX_PER_DEGREE

# ============================ 坐标换算 ============================
# 三套坐标，转换函数都集中在这里，别在别处手算：
#   ① uv        0..1 归一化坐标（存档、设置项里用它最稳）
#   ② 世界坐标  地图左上角为原点，(0,0)..(MAP_W, MAP_H)
#   ③ 经纬度    100°E–180°E / 0°N–45°N

## 经纬度 → uv
static func uv_from_lonlat(lon: float, lat: float) -> Vector2:
	return Vector2(
		(lon - GEO_LON_MIN) / (GEO_LON_MAX - GEO_LON_MIN),
		(GEO_LAT_MAX - lat) / (GEO_LAT_MAX - GEO_LAT_MIN)
	)


## uv → 经纬度
static func lonlat_from_uv(uv: Vector2) -> Vector2:
	return Vector2(
		GEO_LON_MIN + uv.x * (GEO_LON_MAX - GEO_LON_MIN),
		GEO_LAT_MAX - uv.y * (GEO_LAT_MAX - GEO_LAT_MIN)
	)


## uv → 世界坐标
static func world_from_uv(uv: Vector2) -> Vector2:
	return Vector2(uv.x * MAP_W, uv.y * MAP_H)


## 世界坐标 → uv
static func uv_from_world(pos: Vector2) -> Vector2:
	return Vector2(pos.x / MAP_W, pos.y / MAP_H)


## 显示用经度文本（2026-12-21 用户）：地图数据用 0~360 东经约定，但 **>180° 显示为西经**
## （360−lon）°W：184.2 → 175.8°W。180° 整显示 180.0°E。
## ⚠ 只用于**显示文本**；数据 / 导出（actual_lonlat、BestTrack 的 lon、IBTrACS 等）仍是 0~360 东经，别动。
static func lon_text(lon: float, digits: int = 1) -> String:
	var l := fposmod(lon, 360.0)
	var fmt := "%." + str(maxi(0, digits)) + "f°%s"
	if l > 180.0:
		return fmt % [360.0 - l, "W"]
	return fmt % [l, "E"]


## 世界坐标 → 海区编号（1..192）
static func cell_index_from_world(pos: Vector2) -> int:
	var col := clampi(int(floor(pos.x / CELL_W)), 0, COLS - 1)
	var row := clampi(int(floor(pos.y / CELL_H)), 0, ROWS - 1)
	return cell_index_of(row, col)


static func cell_index_of(row: int, col: int) -> int:
	return row * COLS + col + 1


## 海区编号 → 该格中心的世界坐标
static func cell_center_world(index: int) -> Vector2:
	var i := clampi(index - 1, 0, CELL_COUNT - 1)
	var row := i / COLS
	var col := i % COLS
	return Vector2(col * CELL_W + CELL_W * 0.5, row * CELL_H + CELL_H * 0.5)


## 海区编号 → 该格的世界坐标矩形（用于画格子和采样）
static func cell_rect_world(index: int) -> Rect2:
	var i := clampi(index - 1, 0, CELL_COUNT - 1)
	var row := i / COLS
	var col := i % COLS
	return Rect2(col * CELL_W, row * CELL_H, CELL_W, CELL_H)


# ============================ 观测数据 ============================

# ------------------------- 基础海温数据 -------------------------
# ⚠ 数据本体在 **`config/sst.txt`**，不在代码里（用户 2026-10-17 决定）。
#   想改海温直接改那个文本文件，不用碰 scripts/。
#
#   文件格式：忽略 `#` 注释和空行，空白分隔的数字都算；按 12 行 × 16 列排，
#   行优先，`对应海区 = 行号 * 16 + 列号 + 1`（1..192，1 起算）。
#
#   数据来源：`docs/原始海温数据.txt`（用户提供），2026-10-11 逐项核对过与原表一致。
const SST_DATA_RES_PATH := "res://config/sst.txt"
const SST_DATA_EXE_NAME := "sst.txt"

## 192 项基础海温（℃），启动时从文件读。**代码里不再写死数值。**
var BASE_SST: Array[float] = []

## 真正生效的 SST 数据来源（启动时打到控制台）
var sst_data_source := "（未加载）"

## 当台风被判定在陆地上时，海温按这个值算（陆地上没有海表面温度）。
## 参考用「海温 ≤ 10℃」编码陆地；这里取 2.0（参考里最常见的陆地编码值）。
## 值在 config/simulation.cfg 的 [ocean] 段里可调。
## 台风能"读到"的海温上限（℃）。1.3.1：EnvField SST + mean_sst 偏移 − 冷水坑后 clamp 到它。
## 用户 2026-10-17：大数值增加可玩性；上限防止 MPI 软限算出荒谬的数。
const SST_READ_CAP := 100.0
var LAND_SST := 2.0

# ------------------------- 浅海热库上限 -------------------------
# 近岸浅海的暖水层被海底封顶 → 可提取的热量少 → 撑不起超强台风。
# 水深档由 `WPAC_SHELF20/50/100.png` **逐像素**判定（6.3 km/px，比 700 km 的
# 192 格细 110 倍），档位见 `OceanField.shelf_band_at_world()`：
#   0 = >100m（不限制）  1 = <100m  2 = <50m  3 = <20m
#
# 数值依据（OHC ≈ 0.41 × (海温−26) × 暖水层厚度，kJ/cm²）：
#   暖水层 20m / 30℃ → 33 kJ/cm²，低于快速增强门槛(50~60) → 撑不起强台风
#   暖水层 50m / 30℃ → 82 kJ/cm²，能到 C2 左右
#   暖水层 100m/ 30℃ → 164 kJ/cm²，完全支持
#
# ⚠ 用户 2026-10-17 明确要求：**不加移速调制**（不要因为走得快就放宽）。
var SHELF_CAP_100 := 140.0
var SHELF_CAP_50 := 110.0
var SHELF_CAP_20 := 80.0
## 超过上限后每 tick 往下拽的系数（0.004 → 超出 50 kt 时约 −24 kt/模拟日）
var SHELF_EXCESS_PULL := 0.004


## 某档水深的强度上限（kt）。0 档返回一个足够大的数 = 不限制。
func shelf_cap_kt(band: int) -> float:
	match band:
		3: return SHELF_CAP_20
		2: return SHELF_CAP_50
		1: return SHELF_CAP_100
	return 1.0e9


# ------------------------- 超顶超增长抑制 -------------------------
# 参考工程没有强度上限，台风能一路涨到 500+ kt（原版存档里就是 503.54）。
# B′ 的 MPI 软自限虽然会减速，但过了一定强度后增长还是嫌快。
#
# 用户 2026-10-17 决定：**超过 170 kt（超顶超）之后额外压一下增长**，
# 但不要硬顶——仍然要能慢慢爬到 300~400 kt 增加可玩性。
#
# 施加方式：只在 ΔKt > 0（正增长）时除以下面这个因子，衰减不受影响。
#   divisor = 1 + (Kt − 170) / ramp
#   Kt=170 → 1.0（无影响）
#   Kt=255 → 1.5      Kt=340 → 2.0      Kt=510 → 3.0
# 叠加 B′ 之后，Kt=340 时总抑制约 6 倍 → 增长从 ~36 kt/日 降到 ~6 kt/日。
var SUPER_LIMIT_KT := 170.0
var SUPER_RAMP_KT := 170.0


## 超过超顶超门槛后，正增长要额外除的因子。没超过返回 1.0（不影响）。
func super_typhoon_damping(wind_kt: float) -> float:
	if wind_kt <= SUPER_LIMIT_KT or SUPER_RAMP_KT <= 0.0:
		return 1.0
	return 1.0 + (wind_kt - SUPER_LIMIT_KT) / SUPER_RAMP_KT


# ------------------------- 陆地衰减（指数式）-------------------------
# **本工程对参考的改写**，依据 `docs/研究/01` 第 ⑥ 节的现实标定。
#
# 参考原文只有一句 `ΔKt -= 0.5`（山区再 -1），是**线性**扣减：
# 结果越弱掉得越快，会一路崩到 0。而现实是指数衰减、趋于一个背景强度
#   V(t) = Vb + (V0 − Vb)·e^(−t/τ)
# 强台风初期绝对跌幅大、弱台风拖很久（内陆残涡能维持好几天）。
#
# 实测对照（100 kt 登陆，τ=30h）：
#     +12h ≈ 69 kt   +24h ≈ 51 kt   +48h ≈ 33 kt   渐近 26.7
# 现实区间 −30 ~ −65 kt/24h（NHC「24h 减半」=50、Kaplan–DeMaria τ=10.5h = 33、
# 中国统计约 80~85 但被弱台风摊薄）。
#
# ⚠ **Vb 不是消散地板**：Kaplan–DeMaria 的 26.7 kt 是「环境背景风」拟合常数，
#   拿它当背景值会让弱台风永远停在 26.7 kt（1.2.1 修）。真实残涡只有 **5~10 kt**
#   → Vb 改成 8.0；配 τ=18h：100 kt 登陆 → +24h ≈26 → +48h ≈15 → +72h ≈11 kt。
#
# ⚠ **τ 按「游戏内驻留时间」标定，不能照抄现实 τ=10.5h**：
#   游戏 1 模拟日 = 4 真实秒，台风移动是现实约 2 倍（现实穿越吕宋 12~18h，游戏 5~8h），
#   照抄会「一登陆就没了」。τ=16h 反推：140 kt 过吕宋 → ≈98.7 kt（C3），
#   符合实测「C5 过吕宋 6~12h 降到 C3」。
#
# τ 按地形分三档（研究结论：地形 > 移速 > 土壤湿度 > 大小结构）：
#   平地 18h ｜ 1000m 山区 16h ｜ 2500m 高山 9h
# 2500m 那档专门用来复现「穿过台湾中央山脉 / 吕宋高山」的急降。
var LAND_DECAY_BG_KT := 0.0

var LAND_DECAY_TAU_PLAIN := 18.0
var LAND_DECAY_TAU_MOUNTAIN := 16.0
var LAND_DECAY_TAU_MOUNTAIN2500 := 9.0

## 旧 HOURS_PER_TICK（1.3.1-beta.3 起物理已不用；land_decay_delta 改为 kt/天 = *24）
var HOURS_PER_TICK := 0.2


## 陆地衰减的「每模拟日应扣多少」（正数 = 减弱）。
## 指数式：dKt/dt = −(Kt − Vb) / τ [kt/小时] × 24 小时/天。
## 旧版返回「每 tick」用 HOURS_PER_TICK；1.3.1-beta.3 改为 kt/天（默认30Hz ×120 等价）。
## 低于背景强度时不扣（不然内陆残涡会被"越弱越涨"拉回 Vb，不合物理）。
func land_decay_delta(wind_kt: float, tau_hours: float) -> float:
	var excess: float = maxf(0.0, wind_kt - LAND_DECAY_BG_KT)
	if excess <= 0.0 or tau_hours <= 0.0:
		return 0.0
	return -(excess / tau_hours) * 24.0

## 原始地面气压（全部为标准大气压）
const BASE_PRESSURE := 1013.0

## 陆地区域（参考把 BASE_SST <= 10 的格子视为陆地）
const LAND_SST_THRESHOLD := 10.0

## 默认演示路径（经度、纬度），一条典型的西北太平洋台风：
## 从关岛以东生成，向西北移动，掠过菲律宾北部后转向台湾一带登陆。
## 自动模式下会在这条路径上叠加随机摆动；手动模式下由玩家自己点路径点。
const DEFAULT_TRACK_LONLAT: Array[Vector2] = [
	# 方案 A（用户 2026-11-08 选定）：起点移到东南 155°E/8°N，
	# 先西北行进到 130°E/21°N 再北转，给发展留更多空间（旧路径 148°E/12°N 起、很早就出图）。
	Vector2(155.0, 8.0),
	Vector2(152.0, 9.5),
	Vector2(149.0, 11.0),
	Vector2(146.0, 12.5),
	Vector2(143.0, 14.0),
	Vector2(140.0, 15.5),
	Vector2(137.0, 17.0),
	Vector2(134.0, 18.5),
	Vector2(131.5, 20.0),
	Vector2(130.0, 21.5),
	Vector2(129.5, 23.0),
	Vector2(130.0, 24.5),
	Vector2(131.5, 26.0),
	Vector2(134.0, 27.5),
	Vector2(137.0, 29.0),
	Vector2(140.5, 30.5),
	Vector2(144.0, 32.0),
	Vector2(148.0, 34.0),
	Vector2(152.0, 36.5),
	Vector2(156.0, 39.0),
	Vector2(160.0, 41.0),
]

## 西北太平洋台风命名表（140 项，逐字提取）
const STORM_NAMES: Array[String] = ["Damrey", "Haikui", "Kirogi", "Yun-yeung", "Koinu", "Bolaven", "Sanba", "Jelawat", "Ewiniar", "Maliksi", "Gaemi", "Prapiroon", "Maria", "Saomai", "Bopha", "Wukong", "Jongdari", "Shanshan", "Yagi", "Leepi", "Bebinca", "Rumbia", "Soulik", "Cimaron", "Jebi", "Mangkhut", "Barijat", "Trami", "Kong-rey", "Yutu", "Toraji", "Man-yi", "Usagi", "Pabuk", "Wutip", "Sepat", "Mun", "Danas", "Nari", "Wipha", "Francisco", "Lekima", "Krosa", "Haiyan", "Podul", "Lingling", "Kajiki", "Faxai", "Peipah", "Tapah", "Mitag", "Hagibis", "Neoguri", "Rammasun", "Matmo", "Halong", "Nakri", "Fengshen", "Kalmaegi", "Fung-wong", "Kammuri", "Nokaen", "Vongfong", "Nuri", "Sinlaku", "Hagupit", "Jangmi", "Mekkhala", "Higos", "Bavi", "Maysak", "Haishen", "Noul", "Dolphin", "Kujira", "Chan-hom", "Peilou", "Nangka", "Soudelor", "Narra", "Goni", "Atsani", "Etau", "Vamco", "Krovanh", "Dujuan", "Surigae", "Choi-wan", "Koguma", "Champi", "In-Fa", "Cempaka", "Nepartak", "Lupit", "Mirinae", "Nida", "Omais", "Conson", "Chanthu", "Dianmu", "Mindulle", "Lionrock", "Kompasu", "Namtheun", "Malou", "Meranti", "Rai", "Malakas", "Megi", "Chaba", "Aere", "Songda", "Trases", "Haima", "Meari", "Ma-on", "Tokage", "Hinnamnor", "Muifa", "Merbok", "Nanmadol", "Talas", "Noru", "Kulap", "Roke", "Sonca", "Nesat", "Haitang", "Nalgae", "Banyan", "Hato", "Pakhar", "Sanvu", "Mawar", "Guchol", "Talim", "Doksuri", "Khanun", "Lan", "Saola"]

# ============================ 仿真参数 ============================
const START_MONTH := 1
const START_DAY := 1

## 2026-12-21 / 1.3.1：日历改为**公历大小月 + 闰年**（原来是每月固定 30 天 = 360 天）。
## 1 月 31、2 月 28/29、3 月 31、4 月 30、5 月 31、6 月 30、
## 7 月 31、8 月 31、9 月 30、10 月 31、11 月 30、12 月 31。
## year 是游戏内的「第 N 年」，直接代入公历规则。
const MONTHS_PER_YEAR := 12
const MONTH_DAYS: Array[int] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]


## 标准公历闰年规则：year%4==0 且（year%100!=0 或 year%400==0）。
static func is_leap_year(year: int) -> bool:
	return year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)


## 某年某月多少天（month 1~12；非法 month 夹紧）。
static func days_in_month(month: int, year: int) -> int:
	var m := clampi(month, 1, MONTHS_PER_YEAR)
	if m == 2 and is_leap_year(year):
		return 29
	return MONTH_DAYS[m - 1]


## 某年共多少天：平年 365 / 闰年 366。
static func days_in_year(year: int) -> int:
	return 366 if is_leap_year(year) else 365


## 年内第 d 天（0 = 1月1日）→ (month, day)。越界时夹到当年范围。
static func month_day_from_day_of_year(d: int, year: int) -> Vector2i:
	var rem := clampi(d, 0, days_in_year(year) - 1)
	var m := 1
	while m < MONTHS_PER_YEAR:
		var n := days_in_month(m, year)
		if rem < n:
			break
		rem -= n
		m += 1
	return Vector2i(m, rem + 1)

# ---- 时间模型（三者必须自洽）----
# 原工程：路径点之间 1 秒走完，两点之间代表 6 小时；时间轴同样是 4 秒 = 1 天。
# 6 小时/秒 × 4 秒 = 24 小时，正好 1 天 —— 这套换算是自洽的。
#
# ⚠ `SIM_HOURS_PER_REAL_SECOND` 和 `SECONDS_PER_DAY` 现在是**变量**，
#   定义在文件顶部「仿真基础节拍」一节，由 `config/simulation.cfg` 决定
#   （`SECONDS_PER_DAY = 24 / SIM_HOURS_PER_REAL_SECOND`，两者永远自洽）。
const SECONDS_PER_SEGMENT := 1.0           # 相邻两个路径点之间走 1 秒
const HOURS_PER_SEGMENT := 6.0             # 这两点之间代表 6 小时的移动

## 自检要跑多少模拟日
const SELFTEST_DAYS := 40

# ============================ 海温「冷水坑」算法 ============================
# 严格照参考「基础系统与舞台.md」里那段标了「不要改数值和运算」的代码。
# 台风把暖水搅上来、留下冷尾流，这个冷坑反过来抑制台风自己。

## 降温强度分档（参考的 ↓降温↓）：
##   Kt < 34    → 0
##   34 ≤ Kt < 80  → (Kt−34)/46
##   80 ≤ Kt < 150 → 0        （照抄参考：这一段不降温）
##   Kt ≥ 150   → 1.8
## 原样保留在 OceanField.cooling_factor() 里，这里是文档。

## 停留阈值系数。参考原文：`if (round(((240 * 34) / round(Kt))) < 计时)`
## 也就是需要 240×34/Kt = 8160/Kt 个 tick 才开始降温。
const COOLING_DWELL_NUMERATOR := 240.0 * 34.0
## 单次降温幅度系数（参考：`基础海温数据 − (0.05 * ↓降温↓)`）
const COOLING_STEP := 0.05

# ------------------------- ⚠ 频率修正（偏离参考，经用户同意）-------------------------
# 参考的降温循环里 `wait(0.01)` 在**阈值分支内部**，名义上是每 0.01 秒降一次。
# 本工程按 100 Hz 照搬 → 每个 tick 都扣：
#     0.05 × 1.8 = 0.09℃/tick × 100 tick/秒 = **-9℃/秒**
# 台风穿过一格要 9 秒 → 理论能扣 81℃，海温被直接抠穿（实测 1 秒掉 5.76℃）。
# 于是台风被自己的冷坑打成 10kt 死区，卡在那里不动。
#
# 所以：**起始等待时间不变**（仍按 COOLING_DWELL_NUMERATOR 算 tick），
#       但降温本身每 COOLING_APPLY_INTERVAL_SECONDS 秒才执行一次。
#
# 取 0.5 秒（= 2 次/秒）的效果：
#     Kt≥150：0.09 × 2 = 0.18℃/秒 → 穿一格(约9秒)扣约 1.6℃
#     Kt=50 ：0.0175 × 2 = 0.035℃/秒 → 扣约 0.3℃
#     回升同样降到 0.1℃/秒，掉 2℃ 约 20 秒回来
# ⚠ 现在按**秒**表达，不再写死 tick 数 —— 换物理帧率时自动换算（见 _sync_tick_rate）。
#   想更快/更慢就改 `config/simulation.cfg` 里的 cooling_apply_interval_seconds。
var COOLING_APPLY_INTERVAL_SECONDS := 0.5
## 实际间隔（tick）——1.3.1-beta.3 起物理已不用它，保留仅作旧调试显示
var COOLING_APPLY_INTERVAL_TICKS := 15
## 1.3.1-beta.3：降温/回升应用的固定模拟日间隔 = COOLING_APPLY_INTERVAL_SECONDS / 4.0
## （以旧默认 4 秒/天为参考；默认 0.5s → 0.125 天 = 15 个 1/120 子步）。
## 不再随 physics_ticks_per_second / seconds_per_day / 帧率改变。
var COOLING_APPLY_INTERVAL_DAYS := 0.125

## 低于这个海温就不再继续降温（参考：`if (item 对应海区 of 基础海温数据 > 20)`）
const COOLING_SST_FLOOR := 20.0
## 台风离开后每个 tick 回升多少（参考：`+ 0.05`）
const WARM_RECOVERY_STEP := 0.05

## 风季模式的时长
const SEASON_MONTHS := 12

## ⑤A-1 多台风：同屏最多同时存在的台风数（用户 2026-11-22 定 6）
const MAX_ACTIVE_STORMS := 6
## ⑤A-1：**自动模式（非风季）**两场投放之间的间隔（模拟天）。
## 不能沿用风季的 5~15 天：自动模式台风寿命约 7~9 天，5~15 天间隔几乎不会并存；
## 2~6 天 → 同屏常见 2~3 场（风季仍用 DEPLOY_COOLDOWN_MIN/MAX 保持原来的节奏）。
const AUTO_DEPLOY_GAP_MIN := 2.0
const AUTO_DEPLOY_GAP_MAX := 6.0


## 上一场台风结束后，需要等待多少模拟日才允许投放下一场（随机区间）
const DEPLOY_COOLDOWN_MIN := 5.0
const DEPLOY_COOLDOWN_MAX := 15.0

## 1.3.1：旧的 sin 季节海温振幅与固定 30℃ 基准已删除；
## SST 的 12 个月场自带季节循环，mean_sst 只是 GameSettings 的全局偏移（默认 0）。
const INITIAL_WIND_KT := 20.0        # 台风基础风速
const WESTERLY_LATITUDE := 39.89473684210526
const CALM_PRESSURE := 1013.0
const SST_ADJUSTMENT := 0.75         # 海温增幅（最终）
const NAME_CURSOR_START := 1         # 台风名游标初值（1-based）

# ============================ 编号系统 ============================
## 台风胚胎编号：90 → 99 → 90 循环，只给"热带低压及以下"用
const DEPRESSION_NUMBER_START := 90
const DEPRESSION_NUMBER_END := 99
## 热带风暴编号：01W → 99W 循环，只给达到热带风暴级及以上的用
const STORM_NUMBER_START := 1
const STORM_NUMBER_END := 99
## 1.3.1-beta.3：旧的 30kt 编号门槛（STORM_NUMBER_THRESHOLD_KT）与 33kt 命名门槛
## （NAMING_THRESHOLD_KT）退役；编号/命名统一在 `is_tropical_storm(kt)`（TS，round≥34）时触发。
## 此前只显示 90–99 胚胎号（90–99 独立循环，按洋区）。

## 1.3.1-beta.3：规则版本标记。旧存档没有 rules_version 字段 → 按「旧规则」展示，不静默重算。
const RULES_VERSION := "1.3.1-beta.5"

## 洋区（研究 26 / ATCF 式）：`basin` 每子步按当前位置算（动态）；**跨区不换号**——
## 编号字母后缀用 `Storm.id_basin`（TS 号 = 达到 TS 时所在洋区；9X 胚胎号 = 出生洋区），名称保留。
## 地图约 90–190E / 10S–70N（纬度≥0 北半球；经度按东经 0–360，内部先 fposmod）。
##   lat≥0: lon<100 → B(北印度洋/孟加拉湾)；100≤lon<180 → W(西北太平洋)；lon≥180 → C(中北太平洋)
##   lat<0 : lon<135 → S(南印度洋)；lon≥135 → P(南太平洋)
const BASIN_IDS := ["W", "C", "B", "S", "P"]

static func basin_of(lat: float, lon: float) -> String:
	var x := fposmod(lon, 360.0)
	if lat >= 0.0:
		if x < 100.0:
			return "B"
		if x < 180.0:
			return "W"
		return "C"
	if x < 135.0:
		return "S"
	return "P"

# ============================ 强度分级 ============================
# 1.3.1-beta.3 对齐 15 档图标后：扰动 20–24 / 热带低压 25–33 / 热带风暴 34–63 / C1 64+ / C2 83+ ...
# 2026-12-22 藤原重做、1.3.1-beta.3 阈值统一：一律先 `roundf(kt)` 再按这张表比较。
#   类型 −4  纬度 > 西风带纬度        → 温带气旋
#   类型 −3  round(Kt) < 19          → 参考里没有名称
#   类型 −2  19 < round(Kt) < 25     → 热带扰动
#   类型 −1  25 ≤ round(Kt) ≤ 33     → 热带低压
#   类型  0  34 ≤ round(Kt) ≤ 63     → 热带风暴（编号/命名/ACE 统一门槛）
#   类型  1..5  64/83/96/113/137 ≤   → C1..C5
const CAT_UNKNOWN := -10          ## 初始值，还没测过强度
const CAT_SUBTROPICAL := -5       ## 副热带气旋（变性中途的显示子状态，用户 2026-11-07）
const CAT_EXTRATROPICAL := -4     ## 温带气旋（纬度越过西风带）
const CAT_WEAK := -3              ## round(Kt) < 19
const CAT_DISTURBANCE := -2       ## 热带扰动
const CAT_DEPRESSION := -1        ## 热带低压
const CAT_TROPICAL_STORM := 0     ## 热带风暴（命名门槛）
const CAT_C1 := 1
const CAT_C2 := 2
const CAT_C3 := 3
const CAT_C4 := 4
const CAT_C5 := 5

## 「已命名 / 开始计 ACE」的门槛。参考原文：`if (-1 < 巅峰强度)`
const CAT_NAMED := CAT_TROPICAL_STORM


## 风速（节）→ 类型。逐条照抄参考「检测类型」里的顺序 if，不做任何改动。
static func category_from_wind(kt: float) -> int:
	var k := roundf(kt)
	var t := CAT_WEAK
	# 1.3.1-beta.3：与 15 档图标系统对齐 —— 扰动 20–24（L）/ 热带低压 25–33（TD）/ 34+ TS
	# （旧 Scratch 阈值 20–30 L / 31–33 TD 会让 25–30kt 图标已是 TD、文字却是 L）
	if 19.0 < k and k < 25.0:
		t = CAT_DISTURBANCE
	if 25.0 <= k:
		t = CAT_DEPRESSION
	if 33.0 < k:
		t = CAT_TROPICAL_STORM
		if 63.0 < k:
			t = CAT_C1
		if 82.0 < k:
			t = CAT_C2
		if 95.0 < k:
			t = CAT_C3
		if 112.0 < k:
			t = CAT_C4
		if 136.0 < k:
			t = CAT_C5
	return t


## 1.3.1-beta.3：**唯一**热带风暴判据。先 roundf(kt)，再与同一张 category 表比较：
## 33.4 → TD(不通过)，33.5 → TS(通过)；编号/命名/ACE/战报显示全部调用它。
static func is_tropical_storm(kt: float) -> bool:
	return category_from_wind(kt) >= CAT_NAMED


## ------------------------- 图标「形态」15 档（1.2.0 新增）-------------------------
##
## 参考工程的图标不是按 `category_from_wind` 那 9 类切的，而是 15 档 `形态`
## （见 docs/参考_图标伪代码.md §3）。这里只给**图标/配色**用，不动
## `category_from_wind()`（它同时管侧栏文字/轨迹配色/最佳路径，改了会牵连一片）。
##
## 档位（和参考一一对应）：
##   1  = 已转温带（EX，**不可逆**：参考里 `形态=1` 后不再按风档分类）
##   2  = 14–25 kt（扰动）        3  = 24–34 kt（低压）
##   4  = 33–64 kt（TS）          5  = 63–83 kt（强 TS）
##   6  = 82–96 kt（C1）          7  = 95–113 kt（C2）
##   8  = 112–137 kt（C3）        9  = 136–155 kt（C4）
##   10 = 154–170 kt（C4+）       11 = 169–200 kt（C5）★开始变亮蓝
##   12 = 199–300 kt（超顶超）    14 = >299 kt
##   13 = 消散（<1 kt）           15 = 0–15 kt（残涡）
const FORM_EX := 1
const FORM_DB := 2
const FORM_TD := 3
const FORM_TS := 4
const FORM_TS_PLUS := 5
const FORM_C1 := 6
const FORM_C2 := 7
const FORM_C3 := 8
const FORM_C4 := 9
const FORM_C4_PLUS := 10
const FORM_C5 := 11
const FORM_SUPER := 12
const FORM_DISSIPATING := 13
const FORM_EXTREME := 14
const FORM_REMNANT := 15


## 风速 → 图标形态（15 档，不含「已转温带」——那个由调用方按 phase 覆盖成 FORM_EX）
static func icon_form(kt: float) -> int:
	var k := roundf(kt)
	if k < 1.0:
		return FORM_DISSIPATING
	if k < 15.0:
		return FORM_REMNANT
	if k < 25.0:
		return FORM_DB
	if k < 34.0:
		return FORM_TD
	if k < 64.0:
		return FORM_TS
	if k < 83.0:
		return FORM_TS_PLUS
	if k < 96.0:
		return FORM_C1
	if k < 113.0:
		return FORM_C2
	if k < 137.0:
		return FORM_C3
	if k < 155.0:
		return FORM_C4
	if k < 170.0:
		return FORM_C4_PLUS
	if k < 200.0:
		return FORM_C5
	if k < 300.0:
		return FORM_SUPER
	return FORM_EXTREME


## 15 档形态 → 旧 9 档分类（给**没写 [form] 段**的自定义方案兜底，保证还能出图标）
static func form_to_category(form: int) -> int:
	match form:
		FORM_EX:
			return CAT_EXTRATROPICAL
		FORM_DB:
			return CAT_DISTURBANCE
		FORM_TD:
			return CAT_DEPRESSION
		FORM_TS, FORM_TS_PLUS:
			return CAT_TROPICAL_STORM
		FORM_C1:
			return CAT_C1
		FORM_C2:
			return CAT_C2
		FORM_C3:
			return CAT_C3
		FORM_C4, FORM_C4_PLUS:
			return CAT_C4
		FORM_C5, FORM_SUPER, FORM_EXTREME:
			return CAT_C5
		_:
			return CAT_WEAK          # 消散 / 残涡 / 未知


## 等级的用户可见文字（用户 2026-10-31：内部数字保留，**显示一律用文字**）。
##   L  = 扰动/弱低压（-3 / -2）
##   TD = 热带低压（-1）
##   TS = 热带风暴（0）
##   C1..C5 = 1..5
##   EX = 已变性温带气旋（-4）
## 档内进度（用户 2026-11-07）：在当前档位的风速区间里 0~1。
## 参考界面「等级进度」图；给方案包（扩展档位格式）的视频图标做亮度渐变用。
## x / ST / EX / >=170 kt 都返回 0（无档位或交给 effect）。
static func tier_progress(kt: float) -> float:
	const TIERS: Array = [
		[15.0, 22.0], [22.0, 34.0], [34.0, 64.0], [64.0, 83.0],
		[83.0, 97.0], [97.0, 113.0], [113.0, 137.0], [137.0, 170.0],
	]
	for tier in TIERS:
		var lo := float(tier[0])
		var hi := float(tier[1])
		if kt >= lo and kt < hi:
			return clampf((kt - lo) / (hi - lo), 0.0, 1.0)
	return 0.0


## 档内颜色渐变（Beta.5 版，用户 2026-11-08 选择恢复）：
##   l 档 15→22 kt：0 → −25°（渐变成 D 的蓝）
##   d 档 22→34 kt：0 → −57°（渐变成青绿）
## 其它档位用素材里的 +/- 变体图标，不做染色。
static func tier_hue_shift(kt: float) -> float:
	const DELTAS: Array = [
		[15.0, 22.0, -25.0],    # l → d
		[22.0, 34.0, -57.0],    # d → ts
	]
	for d in DELTAS:
		if kt >= float(d[0]) and kt < float(d[1]):
			return tier_progress(kt) * float(d[2])
	return 0.0


static func category_label(cat: int) -> String:
	match cat:
		CAT_SUBTROPICAL: return "ST"
		CAT_EXTRATROPICAL: return "EX"
		CAT_WEAK, CAT_DISTURBANCE: return "L"
		CAT_DEPRESSION: return "TD"
		CAT_TROPICAL_STORM: return "TS"
		CAT_C1: return "C1"
		CAT_C2: return "C2"
		CAT_C3: return "C3"
		CAT_C4: return "C4"
		CAT_C5: return "C5"
	return "L"


## 战报/台风列表的短标签（用户 2026-10-31：和 category_label 用同一套文字）。
## ⚠ 类型 0 是**热带风暴（TS）**，不是 C0；类型 < 0（未命名）统一显示 **L**。
static func category_short(cat: int) -> String:
	return category_label(cat)


# ============================ 配色 ============================
const SST_MIN := 2.0
const SST_MAX := 31.0
const WATER_COLD := Color("1d4f8f")
const WATER_WARM := Color("d9534f")
const LAND_COLOR := Color("2f3a2c")
const GRID_LINE := Color(0.0, 0.0, 0.0, 0.14)

static func sst_color(sst: float) -> Color:
	var t: float = clampf((sst - SST_MIN) / (SST_MAX - SST_MIN), 0.0, 1.0)
	return WATER_COLD.lerp(WATER_WARM, t)


## 台风轨迹配色（用户 2026-11-08 二次提供的官方 15 类精确色值）：
##   TD 0~21 白灰 / TD 22~33 蓝 / TS 34~63 绿 / C1 64~82 黄 / C2 83~96 橙黄
##   C3 97~112 橙 / C4 113~136 红 / C5 137~154 品红 / C5 155~169 紫 / C5 170+ 深紫
## 按风速在节点间线性插值（连续、无段间跳变）。
const TRACK_COLORS: Array[Color] = [
	Color8(240, 240, 240),   # 0~21 kt  热带扰动/低压：白灰  #F0F0F0
	Color8(0, 96, 255),      # 22~33    TD：蓝              #0060FF
	Color8(0, 255, 0),       # 34~63    TS：绿              #00FF00
	Color8(255, 255, 0),     # 64~82    C1：黄              #FFFF00
	Color8(255, 176, 0),     # 83~96    C2：橙黄            #FFB000
	Color8(255, 112, 0),     # 97~112   C3：橙              #FF7000
	Color8(255, 0, 0),       # 113~136  C4：红              #FF0000
	Color8(255, 0, 255),     # 137~154  C5：品红            #FF00FF
	Color8(191, 0, 255),     # 155~169  C5：紫              #BF00FF
	Color8(128, 0, 255),     # 170+     C5：深紫            #8000FF
]
## 与 TRACK_COLORS 一一对应的风速节点（kt）
const TRACK_COLOR_KT: Array[float] = [0.0, 22.0, 34.0, 64.0, 83.0, 97.0, 113.0, 137.0, 155.0, 170.0]

## 名称/登陆文字专用色表（图 3，8 档；上半段=字体/亮色，下半段=阴影/边框暗色）
const NAME_COLORS_TOP: Array[Color] = [
	Color8(240,240,240), Color8(0,96,255), Color8(0,255,0), Color8(255,255,0),
	Color8(255,176,0), Color8(255,96,0), Color8(255,0,0), Color8(255,0,255),
]
const NAME_COLORS_BOTTOM: Array[Color] = [
	Color8(0,0,0), Color8(63,72,204), Color8(14,209,69), Color8(172,227,0),
	Color8(232,220,0), Color8(225,92,0), Color8(223,0,0), Color8(197,0,200),
]
const NAME_COLOR_KT: Array[float] = [0.0, 22.0, 34.0, 64.0, 83.0, 97.0, 113.0, 137.0]

static func name_color_top(kt: float) -> Color:
	var i := 0
	for k in NAME_COLOR_KT.size():
		if kt >= NAME_COLOR_KT[k]:
			i = k
	return NAME_COLORS_TOP[i]

static func name_color_bottom(kt: float) -> Color:
	var i := 0
	for k in NAME_COLOR_KT.size():
		if kt >= NAME_COLOR_KT[k]:
			i = k
	return NAME_COLORS_BOTTOM[i]


## 温带段（phase=2）的线色：照参考工程 `option/RGB-EX.txt` 的表
##   风速 60→(100,100,100) 65→(100,100,50) 70→(120,100,50) … 90→(200,100,50)
## 表是 5 kt 一档，这里线性插值成连续函数。
static func ex_track_color(kt: float) -> Color:
	const WINDS := [60.0, 65.0, 70.0, 75.0, 80.0, 85.0, 90.0]
	const RGBS := [
		Vector3i(100, 100, 100), Vector3i(100, 100, 50), Vector3i(120, 100, 50),
		Vector3i(140, 100, 50), Vector3i(160, 100, 50), Vector3i(180, 100, 50),
		Vector3i(200, 100, 50),
	]
	if kt <= float(WINDS[0]):
		return Color8(RGBS[0].x, RGBS[0].y, RGBS[0].z)
	for i in range(1, WINDS.size()):
		if kt <= float(WINDS[i]):
			var t := (kt - float(WINDS[i - 1])) / (float(WINDS[i]) - float(WINDS[i - 1]))
			var c: Vector3 = Vector3(RGBS[i - 1]).lerp(Vector3(RGBS[i]), clampf(t, 0.0, 1.0))
			return Color8(int(c.x), int(c.y), int(c.z))
	return Color8(RGBS[RGBS.size() - 1].x, RGBS[RGBS.size() - 1].y, RGBS[RGBS.size() - 1].z)

static func track_color(kt: float) -> Color:
	# 用户 2026-11-08：**离散取色**（不插值）—— 路径线是一段段纯色，段间硬切换。
	if kt <= 21.0:
		return TRACK_COLORS[0]    # #F0F0F0 白灰
	if kt <= 33.0:
		return TRACK_COLORS[1]    # #0060FF 蓝
	if kt <= 63.0:
		return TRACK_COLORS[2]    # #00FF00 绿
	if kt <= 82.0:
		return TRACK_COLORS[3]    # #FFFF00 黄
	if kt <= 96.0:
		return TRACK_COLORS[4]    # #FFB000 橙黄
	if kt <= 112.0:
		return TRACK_COLORS[5]    # #FF7000 橙
	if kt <= 136.0:
		return TRACK_COLORS[6]    # #FF0000 红
	if kt <= 154.0:
		return TRACK_COLORS[7]    # #FF00FF 品红
	if kt <= 169.0:
		return TRACK_COLORS[8]    # #BF00FF 紫
	return TRACK_COLORS[9]        # #8000FF 深紫
