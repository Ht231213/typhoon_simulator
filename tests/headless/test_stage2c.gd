extends Node
## 1.3.1-beta.3 stage2c：D26 进冷水坑 + CellInspector 的 D26/TCHP 显示。
## 运行：tools/test.ps1（stage0 → stage1 → stage2a → stage2c）；退出码 0=全过。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const OceanFieldClass := preload("res://scripts/OceanField.gd")
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false
var _orig_game_dir_override := ""


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	_orig_game_dir_override = GameSettings.game_dir_override
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("stage2c_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	var fake_game_dir := _tmp_dir.path_join("game")
	DirAccess.make_dir_recursive_absolute(fake_game_dir)
	GameSettings.game_dir_override = fake_game_dir
	print("STAGE2C START tmp=%s" % _tmp_dir)
	_test_data_and_sampling()
	await _test_cooling_scaling()
	await _test_cell_inspector()
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	GameSettings.game_dir_override = _orig_game_dir_override
	print("STAGE2C SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
	for m in _fails:
		print("FAILED: " + m)
	get_tree().quit(0 if _fails.is_empty() else 1)


func _ok(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("FAIL: " + msg)


func _close(a: float, b: float, eps: float, msg: String) -> void:
	_ok(absf(a - b) <= eps, "%s (got %.9f want %.9f eps %.9f)" % [msg, a, b, eps])


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _new_game(master: String) -> Node:
	GameSettings.master_seed_text = master
	GameSettings.best_track_enabled = false
	GameSettings.best_track_dir = _tmp_dir.path_join("besttrack")
	GameSettings.record_disturbances = false
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	GameSettings.mean_sst = 0.0
	Game.mode = Game.Mode.MANUAL
	Game.season_mode = false
	Game.multi_mode = false
	Game.pending_preset_paths.clear()
	Game.pending_snapshot = {}
	EnvFieldClass.reset_cache()
	var gr: Node = load("res://GameRoot.tscn").instantiate()
	add_child(gr)
	gr.sim.set_physics_process(false)
	await _frames(3)
	return gr


func _free_game(gr: Node) -> void:
	gr.queue_free()
	await _frames(2)


# ============================ data / sampling ============================

func _test_data_and_sampling() -> void:
	print("TEST D26 data / sampling / factor")
	_ok(EnvFieldClass.has_variable("d26"), "d26 12-month PNGs exist and has_variable('d26') true")
	var spec: Dictionary = EnvFieldClass.VARS.get("d26", {})
	_close(float(spec.get("vmin", -1.0)), 0.0, 1e-12, "d26 vmin=0")
	_close(float(spec.get("vmax", -1.0)), 200.0, 1e-12, "d26 vmax=200")
	_ok(str(spec.get("file", "")) == "d26/d26_m%02d.png", "d26 file template d26/d26_m%02d.png")
	# 点采样（15N 135E）：锁定当前 WOA 资产值
	_close(EnvFieldClass.d26(15.0, 135.0, 0.0), 109.22, 0.05, "d26(15N,135E,Jan)=109.22 m")
	_close(EnvFieldClass.d26(15.0, 135.0, 3.0), 123.33, 0.05, "d26(15N,135E,Apr)=123.33 m")
	_close(EnvFieldClass.d26(15.0, 135.0, 6.0), 119.02, 0.05, "d26(15N,135E,Jul)=119.02 m")
	_close(EnvFieldClass.d26(15.0, 140.0, 0.0), 112.35, 0.05, "d26(15N,140E,Jan)=112.35 m")
	# 月间线性（两月都有定义时）
	var m6: float = EnvFieldClass.d26(15.0, 135.0, 6.0)
	var m7: float = EnvFieldClass.d26(15.0, 135.0, 7.0)
	_close(EnvFieldClass.d26(15.0, 135.0, 6.5), 0.5 * (m6 + m7), 1e-6, "d26 monthly linear interpolation at 6.5")
	# 无定义/陆地严格 0（不是 0m 的冷水）
	_ok(EnvFieldClass.d26(40.0, 160.0, 0.0) <= 0.0, "d26(40N,160E,Jan)=0 undefined")
	_ok(EnvFieldClass.d26(60.0, 140.0, 6.0) <= 0.0, "d26(60N,140E,Jul)=0 undefined")
	_ok(EnvFieldClass.d26(25.0, 135.0, 0.0) <= 0.0, "d26(25N,135E,Jan)=0 undefined")
	_ok(EnvFieldClass.d26(30.0, 140.0, 6.0) > 0.0, "d26(30N,140E,Jul) has value")
	_ok(EnvFieldClass.d26(40.0, 160.0, 6.0) <= 0.0, "d26(40N,160E,Jul)=0")
	# 192 格面积平均月场（1-based）
	_close(EnvFieldClass.d26_cell(125, 6.0), 69.49, 0.05, "d26_cell[125] Jul=69.49 m")
	_close(EnvFieldClass.d26_cell(150, 6.0), 70.72, 0.05, "d26_cell[150] Jul=70.72 m")
	_close(EnvFieldClass.d26_cell(175, 6.0), 121.00, 0.05, "d26_cell[175] Jul=121.00 m")
	_close(EnvFieldClass.d26_cell(192, 6.0), 137.14, 0.05, "d26_cell[192] Jul=137.14 m")
	_ok(EnvFieldClass.d26_cell(16, 0.0) <= 0.0, "d26_cell[16] Jan=0 undefined")
	_ok(EnvFieldClass.d26_cell(117, 0.0) > 0.0, "d26_cell[117] Jan>0 (shallow open ocean)")
	_ok(EnvFieldClass.d26_cell(0, 0.0) == 0.0 and EnvFieldClass.d26_cell(193, 0.0) == 0.0, "d26_cell bounds 1..192")
	var c6: float = EnvFieldClass.d26_cell(125, 6.0)
	var c7: float = EnvFieldClass.d26_cell(125, 7.0)
	_close(EnvFieldClass.d26_cell(125, 6.5), 0.5 * (c6 + c7), 1e-6, "d26_cell monthly linear interpolation")
	# D26 每个月实际有值；整体 0 比例合理
	var pos_jul := 0
	for i in range(1, 193):
		if EnvFieldClass.d26_cell(i, 6.0) > 0.0:
			pos_jul += 1
	_ok(pos_jul > 0 and pos_jul < 192, "d26 cell field has both defined & undefined cells in Jul (pos=%d)" % pos_jul)
	# warm_layer_factor参考值
	_close(OceanFieldClass.warm_layer_factor(100.0), 1.0, 1e-12, "wlf D26=100 →1.0")
	_close(OceanFieldClass.warm_layer_factor(80.0), 1.25, 1e-12, "wlf D26=80 →1.25")
	_close(OceanFieldClass.warm_layer_factor(60.0), 1.6666666667, 1e-9, "wlf D26=60 →1.667")
	_close(OceanFieldClass.warm_layer_factor(40.0), 2.0, 1e-12, "wlf D26=40 →2.0 cap")
	_close(OceanFieldClass.warm_layer_factor(150.0), 0.6666666667, 1e-9, "wlf D26=150 →0.667")
	_close(OceanFieldClass.warm_layer_factor(200.0), 0.6, 1e-12, "wlf D26=200 →0.6 cap")
	_close(OceanFieldClass.warm_layer_factor(1000.0), 0.6, 1e-12, "wlf D26=1000 →0.6 cap")
	_close(OceanFieldClass.warm_layer_factor(0.0), 1.0, 1e-12, "wlf D26=0 fallback 1.0 (NOT 0m)")
	_close(OceanFieldClass.warm_layer_factor(-3.0), 1.0, 1e-12, "wlf D26<0 fallback 1.0")
	# TCHP 估算与文字阈值
	_close(Const.tchp_estimate_kj(29.0, 100.0), 123.0, 1e-9, "TCHP 0.41*(29−26)*100=123")
	_close(Const.tchp_estimate_kj(30.0, 60.0), 98.4, 1e-9, "TCHP 30℃/60m=98.4")
	_close(Const.tchp_estimate_kj(25.0, 100.0), 0.0, 1e-12, "TCHP SST<=26 →0")
	_ok(Const.tchp_text_label(39.9) == "薄/不利" and Const.tchp_text_label(40.0) == "过渡", "TCHP threshold 40")
	_ok(Const.tchp_text_label(59.9) == "过渡" and Const.tchp_text_label(60.0) == "中等", "TCHP threshold 60")
	_ok(Const.tchp_text_label(99.9) == "中等" and Const.tchp_text_label(100.0) == "深/有利", "TCHP threshold 100")


# ============================ update_cooling integration ============================

func _find_cell(field: Node, month_idx: float, want_band: int, want_d26: int) -> int:
	# want_d26: 0=<=0, 1=>0
	for i in 192:
		if field.land_mask[i] == 1:
			continue
		if field._cell_shelf_band(i) != want_band:
			continue
		var v: float = EnvFieldClass.d26_cell(i + 1, month_idx)
		if want_d26 == 0 and v > 0.0:
			continue
		if want_d26 == 1 and v <= 0.0:
			continue
		return i
	return -1


func _cool_once(field: Node, index: int, kt: float) -> void:
	# 只关心目标格：重置该格和计时器；dwell 设大确保过阈值。
	field._apply_accum_days = 0.0
	field.sst[index] = 30.0
	field.sst_base[index] = 30.0
	field.dwell_days[index] = 10.0
	field.cooling_rates.fill(0.0)
	field.update_cooling({index + 1: kt}, Const.COOLING_APPLY_INTERVAL_DAYS)


func _test_cooling_scaling() -> void:
	print("TEST update_cooling D26 scaling / shelf exclusion / zero fallback")
	var gr: Node = await _new_game("1101")
	var field = gr.field
	# 外海（shelf_band 0）且有 D26 的格：7 月 m=6
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 7
	var i_open := -1
	for ii in 192:
		if field.land_mask[ii] == 1 or field._cell_shelf_band(ii) != 0:
			continue
		var vv: float = EnvFieldClass.d26_cell(ii + 1, 6.0)
		if vv <= 0.0:
			continue
		var ww := OceanFieldClass.warm_layer_factor(vv)
		if ww > 0.65 and ww < 1.95:
			i_open = ii
			break
	_ok(i_open >= 0, "found open (shelf_band 0) cell with D26>0 in Jul")
	if i_open >= 0:
		var d26_open: float = EnvFieldClass.d26_cell(i_open + 1, 6.0)
		var wlf := OceanFieldClass.warm_layer_factor(d26_open)
		_ok(wlf > 0.6 and wlf < 2.0, "chosen open cell has interior wlf %.3f (D26 %.1f)" % [wlf, d26_open])
		_cool_once(field, i_open, 100.0)
		_close(field.cooling_rates[i_open], wlf, 1e-6, "open cell cooling_rates = factor×wlf (kt100 factor=1)")
		_close(field.sst[i_open], 30.0 - Const.COOLING_STEP * wlf, 1e-6, "open cell sst drop = COOLING_STEP×factor×wlf")
		# 同一格 D26 月变化 → 同一 kt 的降温率也随之变化
		GameSettings.season_fixed_month = 4
		var d26_apr: float = EnvFieldClass.d26_cell(i_open + 1, 3.0)
		var wlf_apr := OceanFieldClass.warm_layer_factor(d26_apr)
		_cool_once(field, i_open, 100.0)
		_close(field.cooling_rates[i_open], wlf_apr, 1e-6, "open cell rate follows monthly D26 (%s→%s)" % [str(d26_open), str(d26_apr)])
	# 浅海（shelf_band>0）有 D26：不缩放（旧 shelf_cap 行为）
	GameSettings.season_fixed_month = 1
	var i_shelf := _find_cell(field, 0.0, 1, 1)
	if i_shelf < 0:
		i_shelf = _find_cell(field, 0.0, 2, 1)
	if i_shelf < 0:
		i_shelf = _find_cell(field, 0.0, 3, 1)
	_ok(i_shelf >= 0, "found shelf (band>0) cell with D26>0 in Jan")
	if i_shelf >= 0:
		var band: int = int(field._cell_shelf_band(i_shelf))
		_cool_once(field, i_shelf, 100.0)
		_close(field.cooling_rates[i_shelf], 1.0, 1e-12, "shelf band %d: cooling_rates NOT D26-scaled (factor only)" % band)
		_close(field.sst[i_shelf], 30.0 - Const.COOLING_STEP, 1e-6, "shelf band: sst drop old step")
	# D26<=0（无定义）：fallback 1.0，不放大
	var i_zero := _find_cell(field, 0.0, 0, 0)
	_ok(i_zero >= 0, "found open cell with D26<=0 in Jan")
	if i_zero >= 0:
		_close(EnvFieldClass.d26_cell(i_zero + 1, 0.0), 0.0, 1e-12, "chosen zero cell d26_cell=0")
		_cool_once(field, i_zero, 100.0)
		_close(field.cooling_rates[i_zero], 1.0, 1e-12, "D26<=0 fallback: cooling_rates=factor (1.0) not 2.0")
		_close(field.sst[i_zero], 30.0 - Const.COOLING_STEP, 1e-6, "D26<=0 fallback: sst drop old step")
	# 其余规则没动：dwell 阈值、cooling_factor、恢复
	_close(OceanFieldClass.cooling_factor(34.0), 0.0, 1e-12, "cooling_factor unchanged at 34")
	_close(OceanFieldClass.cooling_factor(80.0), 1.0, 1e-12, "cooling_factor unchanged at 80")
	_close(OceanFieldClass.cooling_factor(150.0), 1.8, 1e-12, "cooling_factor unchanged at 150")
	_close(OceanFieldClass.dwell_required_days(100.0), roundf(Const.COOLING_DWELL_NUMERATOR / 100.0) / 120.0, 1e-12, "dwell threshold unchanged")
	# 恢复不乘 wlf：给某格一个冷却量，空 touches 走 15 子步 → +0.05（无 D26 因子）
	_cool_once(field, i_open, 100.0)
	var cooled_sst: float = field.sst[i_open]
	var cooled_base: float = field.sst_base[i_open] # 30.0
	for k in 15:
		field.update_cooling({}, Const.SIM_SUBSTEP_DAYS)
	_close(field.sst[i_open], minf(cooled_base, cooled_sst + Const.WARM_RECOVERY_STEP), 1e-4, "recovery is NOT scaled by D26 (unchanged +0.05 per interval)")
	await _free_game(gr)


# ============================ CellInspector ============================

func _test_cell_inspector() -> void:
	print("TEST CellInspector D26/TCHP display")
	var gr: Node = await _new_game("1102")
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 7
	var world: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(135.0, 15.0))
	var txt: String = gr.cell_probe._describe(world)
	_ok(txt.contains("D26"), "CellInspector warm-pool text contains D26")
	_ok(txt.contains("TCHP≈"), "CellInspector warm-pool text contains TCHP≈")
	_ok(txt.contains("kJ/cm²"), "CellInspector TCHP unit")
	var labels_any := txt.contains("薄/不利") or txt.contains("过渡") or txt.contains("中等") or txt.contains("深/有利")
	_ok(labels_any, "CellInspector TCHP threshold text present")
	# 无定义点：1 月 40N/160E
	GameSettings.season_fixed_month = 1
	var w2: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(160.0, 40.0))
	var txt2: String = gr.cell_probe._describe(w2)
	_ok(txt2.contains("D26") and txt2.contains("无 26℃ 等温线"), "CellInspector undefined D26 shows no-26C-isotherm text")
	_ok(not txt2.contains("TCHP≈"), "CellInspector undefined D26 does not invent TCHP")
	await _free_game(gr)
