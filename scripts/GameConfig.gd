extends Node
## 可调模拟参数（2026-11-29）：config/simulation.cfg 的 [fujiwhara]/[merge]/[path] 等段。
## ⚠ 2026-12-06：`[equator]` 段已删除 —— 跨赤道惩罚按用户要求还原成 1.2.0 的硬编码科氏项
##（`TyphoonSim._wind_delta_rate` ③/⑦，没有可调参数）。
## 物理/藤原/合并参数改了要**重启游戏生效**（本自动加载只在启动 `_ready` 时 reload；运行中/下一局都不会重载）；
## 图标方案/窗口/音量走 GameSettings，立即生效。
## 这里只保存“值”；使用方读取 Config.f(group,key,默认值)。Constants.gd 仍是代码默认值来源。

const CONFIG_RES := "res://config/simulation.cfg"
const CONFIG_REL := "config/simulation.cfg"
const CONFIG_EXE_NAME := "simulation.cfg"
const DEFAULTS_RES := "res://config/simulation_defaults.cfg"

var values: Dictionary = {}
var load_source := "（内置默认值）"
var _cfg: ConfigFile = ConfigFile.new()


func _ready() -> void:
	reload()


func _defaults() -> Dictionary:
	return {
		"fujiwhara": {
			"k": Const.FUJIWHARA_K,
			"game_scale": Const.FUJIWHARA_GAME_SCALE,
			"max_v_kmh": Const.FUJIWHARA_MAX_V_KMH,
			"max_accel": Const.FUJIWHARA_MAX_ACCEL,
			"max_drift_kmh": Const.MAX_DRIFT_V_KMH,
			"near_boost": Const.FUJIWHARA_NEAR_BOOST,
			"drag_tau_h": Const.DRAG_TAU_H,
			"lateral_pull_kmh": Const.LATERAL_PULL_KMH,
			"lateral_pull_max_kmh": Const.LATERAL_PULL_MAX_KMH,
			"lateral_pull_start_h": Const.LATERAL_PULL_START_H,
			"lateral_pull_min_km": Const.LATERAL_PULL_MIN_KM,
			"abandon_px": Const.FORECAST_INVALID_PX,
			"strength_max_px": Const.STRENGTH_RANGE_MAX_PX,
			"strength_min_px": Const.STRENGTH_RANGE_MIN_PX,
			"strength_full_kt": Const.STRENGTH_RANGE_FULL_KT,
			"suppress_max_kt_day": Const.SUPPRESS_MAX_KT_PER_DAY,
			"suppress_cap_kt_day": Const.SUPPRESS_TOTAL_CAP_KT_PER_DAY,
		},
		"merge": {
			"hours": Const.MERGE_HOURS,
			"approach_h": Const.MERGE_APPROACH_H,
			"eject_prob": Const.EJECT_PROB,
			"eject_speed_kmh": Const.EJECT_SPEED_KMH,
			"eject_recoil": Const.EJECT_RECOIL,
			"eject_cooldown_h": Const.EJECT_COOLDOWN_H,
			"merge_km_min": Const.MERGE_KM_MIN,
			"merge_km_max": Const.MERGE_KM_MAX,
			"cap_km_min": Const.MERGE_CAP_KM_MIN,
			"cap_km_max": Const.MERGE_CAP_KM_MAX,
			# 1.3.1-beta.3 藤原重做（研究 20 号 §6）：核心必死范围
			"core_r34_coef": Const.CORE_R34_COEF,
			"core_wind_coef": Const.CORE_WIND_COEF,
			"core_km_min": Const.CORE_KM_MIN,
			"core_km_max": Const.CORE_KM_MAX,
			"core_dominance_ratio": Const.CORE_DOMINANCE_RATIO,
			"core_even_dip_fraction": Const.CORE_EVEN_DIP_FRACTION,
			"absorb_size_ratio": Const.MERGE_ABSORB_SIZE_RATIO,
			"absorb_kt_diff": Const.MERGE_ABSORB_KT_DIFF,
			"weaken_both_kt": Const.MERGE_WEAKEN_BOTH_KT,
			"reorg_delay_h": Const.MERGE_REORG_DELAY_H,
			"collapse_kt": Const.MERGE_COLLAPSE_KT,
			"collapse_dist_factor": Const.MERGE_COLLAPSE_DIST_FACTOR,
			"collapse_sst": Const.MERGE_COLLAPSE_SST,
			"collapse_shear": Const.MERGE_COLLAPSE_SHEAR,
			"mature_remaining_kt": Const.MERGE_REMAINING_MATURE_KT,
			"develop_remaining_kt": Const.MERGE_REMAINING_DEVELOP_KT,
			"env_sst_min": Const.MERGE_ENV_SST_MIN,
			"env_shear_max": Const.MERGE_ENV_SHEAR_MAX,
			"weaken_median_kt": Const.MERGE_WEAKEN_MEDIAN_KT,
			"weaken_min_kt": Const.MERGE_WEAKEN_MIN_KT,
			"enhance_median_kt": Const.MERGE_ENHANCE_MEDIAN_KT,
			"enhance_min_kt": Const.MERGE_ENHANCE_MIN_KT,
			"enhance_max_kt": Const.MERGE_ENHANCE_MAX_KT,
			"prob_mature_weaken": 0.80,
			"prob_mature_neutral": 0.12,
			"prob_mature_enhance": 0.08,
			"prob_develop_weaken": 0.40,
			"prob_develop_neutral": 0.22,
			"prob_develop_enhance": 0.38,
			"prob_unknown_weaken": 0.65,
			"prob_unknown_neutral": 0.18,
			"prob_unknown_enhance": 0.17,
		},
		"path": {
			"drag_tau_h": Const.DRAG_TAU_H,
			"lateral_pull_kmh": Const.LATERAL_PULL_KMH,
			"lateral_pull_max_kmh": Const.LATERAL_PULL_MAX_KMH,
			"lateral_pull_start_h": Const.LATERAL_PULL_START_H,
			"lateral_pull_min_km": Const.LATERAL_PULL_MIN_KM,
			"abandon_px": Const.FORECAST_INVALID_PX,
		},
	}


## 玩家可写配置：exe 同目录/config/simulation.cfg（导出版可写；res:// 在 pck 内只读）
func user_config_path() -> String:
	return OS.get_executable_path().get_base_dir().path_join(CONFIG_REL)


## 首次启动（仅导出版）把内置 cfg 释放到 exe 同目录 config/，玩家才能改
func ensure_user_config() -> void:
	if not OS.has_feature("template"):
		return               # 编辑器里不往 Godot 可执行文件目录写
	var user := user_config_path()
	if FileAccess.file_exists(user):
		return
	var src := FileAccess.open(CONFIG_RES, FileAccess.READ)
	if src == null:
		return
	var text := src.get_as_text()
	src.close()
	var dir := user.get_base_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var dst := FileAccess.open(user, FileAccess.WRITE)
	if dst != null:
		dst.store_string(text)
		dst.close()


func reload() -> void:
	values = _defaults()
	ensure_user_config()
	var user := user_config_path()
	var path := user if FileAccess.file_exists(user) else CONFIG_RES
	# 兼容旧版：exe 根目录直接放 simulation.cfg 也认
	var legacy := OS.get_executable_path().get_base_dir().path_join(CONFIG_EXE_NAME)
	if not FileAccess.file_exists(path) and FileAccess.file_exists(legacy):
		path = legacy
	load_source = path
	var err := _cfg.load(path)
	if err != OK:
		# 兼容 BOM：手动读文本再 parse
		_cfg = ConfigFile.new()
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			return
		var text := f.get_as_text()
		f.close()
		if text.length() > 0 and text.unicode_at(0) == 0xFEFF:
			text = text.substr(1)
		_cfg.parse(text)
	for group in values.keys():
		for key in (values[group] as Dictionary).keys():
			var section: String = group
			var lookup_key: String = key
			if _cfg.has_section_key(section, lookup_key):
				var v: Variant = _cfg.get_value(section, lookup_key)
				if typeof(v) in [TYPE_INT, TYPE_FLOAT]:
					values[group][key] = float(v)
				elif typeof(v) == TYPE_BOOL:
					values[group][key] = 1.0 if bool(v) else 0.0


func f(group: String, key: String, fallback: float) -> float:
	if values.has(group) and (values[group] as Dictionary).has(key):
		return float(values[group][key])
	return fallback


## 把当前默认值写回 config/simulation.cfg（只写文件；不 reload，需重启游戏后生效）
func reset_to_defaults() -> bool:
	# 默认模板不存在时，用当前 cfg 作模板（保住已有 [timing]/[ocean]/... 段）
	var base := ""
	if FileAccess.file_exists(DEFAULTS_RES):
		var bf := FileAccess.open(DEFAULTS_RES, FileAccess.READ)
		if bf != null:
			base = bf.get_as_text()
			bf.close()
	if base == "":
		var cf := FileAccess.open(CONFIG_RES, FileAccess.READ)
		if cf != null:
			base = cf.get_as_text()
			cf.close()
	# 补上新参数分组（模板里已有则跳过）
	var lines := PackedStringArray([base])
	var defaults := _defaults()
	for group in defaults.keys():
		if base.find("[%s]" % group) >= 0:
			continue
		lines.append("")
		lines.append("[%s]" % group)
		for key in (defaults[group] as Dictionary).keys():
			lines.append("%s=%.6f" % [key, float(defaults[group][key])])
	lines.append("")
	lines.append("; 物理参数改动需重启游戏生效；窗口/音量/图标方案由 GameSettings 管理，不在本文件")
	var text := "\n".join(lines) + "\n"
	# 只写 exe 同目录/config/simulation.cfg（导出版可写）；res:// 只读，不写
	var user := user_config_path()
	DirAccess.make_dir_recursive_absolute(user.get_base_dir())
	var f := FileAccess.open(user, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	# 不 reload：当前进程继续用旧值；GameConfig 只在启动 _ready() 重新读取（重启游戏生效）
	return true
