extends Node
## 1.3.1-beta.3 stage2a：环流组织度 r（organize）+ 眼径 / 暖心显示 / ERC 双眼壁文案。
## 运行：tools/test.ps1（stage0 → stage1 → stage2a）；退出码 0=全过。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const DT30 := 1.0 / 30.0
const ANCHORS: Array = [[150.0, 10.0], [140.0, 13.0], [130.0, 17.0], [126.0, 22.0]]
const SEG_COUNTS: Array = [19, 14, 12]
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false
var _orig_organize_enabled := true
var _orig_game_dir_override := ""


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	_orig_organize_enabled = Const.ORGANIZE_ENABLED
	_orig_game_dir_override = GameSettings.game_dir_override
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("stage2a_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	var fake_game_dir := _tmp_dir.path_join("game")
	DirAccess.make_dir_recursive_absolute(fake_game_dir)
	GameSettings.game_dir_override = fake_game_dir
	print("STAGE2A START tmp=%s" % _tmp_dir)
	_test_functions_and_display_helpers()
	await _test_organize_ode()
	await _test_detail_ab()
	await _test_deploy_init_and_ui()
	Const.ORGANIZE_ENABLED = _orig_organize_enabled
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	GameSettings.game_dir_override = _orig_game_dir_override
	print("STAGE2A SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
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


func _reset_base_settings(master: String) -> void:
	Game.mode = Game.Mode.MANUAL
	Game.season_mode = false
	Game.multi_mode = false
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 10
	GameSettings.mean_sst = 0.0
	GameSettings.start_month = 1
	GameSettings.start_day = 1
	GameSettings.master_seed_text = master
	GameSettings.best_track_enabled = false
	GameSettings.record_disturbances = false
	GameSettings.best_track_dir = _tmp_dir.path_join("besttrack")
	EnvFieldClass.reset_cache()


func _spawn_game() -> Node:
	var gr: Node = load("res://GameRoot.tscn").instantiate()
	add_child(gr)
	gr.sim.set_physics_process(false)
	await _frames(3)
	return gr


func _new_game(master: String) -> Node:
	_reset_base_settings(master)
	return await _spawn_game()


func _free_game(gr: Node) -> void:
	gr.queue_free()
	await _frames(2)


func _build_waypoints() -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in range(ANCHORS.size() - 1):
		var a: Array = ANCHORS[i]
		var b: Array = ANCHORS[i + 1]
		var n: int = int(SEG_COUNTS[i])
		for k in range(0 if i == 0 else 1, n + 1):
			var t := float(k) / float(n)
			pts.append(Const.world_from_uv(Const.uv_from_lonlat(
				lerpf(float(a[0]), float(b[0]), t), lerpf(float(a[1]), float(b[1]), t))))
	return pts


func _deploy_path(gr: Node) -> Storm:
	SimClock.set_date(10, 1)
	var ok: bool = gr.sim.deploy_manual_storm(_build_waypoints())
	_ok(ok and gr.sim.storms.size() == 1, "stage2a test deploy path")
	return gr.sim.storms[0]


## 合成风暴（与 stage0/1 的 _new_storm_case/_mk_storm 同构；默认 organize=0.5，需调用方自设）
func _mk(wind: float, sst: float, shear: float, lat: float, phase: int = 0,
		land: bool = false, mountain: bool = false) -> Storm:
	var s: Storm = Storm.new(PackedVector2Array([Vector2(600, 500), Vector2(610, 500)]), 1, 1)
	s.wind_kt = wind
	s.sst_here = sst
	s.shear = shear
	s.shear_display = shear
	s.latitude = lat
	s.northern = true
	s.phase = phase as Storm.Phase
	s.landfall = land
	s.mountain = mountain
	s.erc_phase = Storm.Erc.NONE
	s.erc_dip_kt = 0.0
	s.category = Const.category_from_wind(wind)
	s.peak_category = s.category
	s.merge_recover_h = 0.0
	s.intensity_interact_per_day = 0.0
	return s


func _find_step(d: Dictionary, id: String) -> Dictionary:
	for sv in (d.get("steps", []) as Array):
		if str((sv as Dictionary).get("id", "")) == id:
			return sv
	return {}


# ============================ helpers: constants / display ============================

func _test_functions_and_display_helpers() -> void:
	print("TEST stage2a helpers (r/f/eye/warm/ERC text)")
	# init r0
	_close(Const.organize_initial_r(26.5, 0.0), 0.50, 1e-12, "r0 at sst 26.5 = 0.50")
	_close(Const.organize_initial_r(30.5, 0.0), 0.60, 1e-12, "r0 at sst 30.5 = 0.60")
	_close(Const.organize_initial_r(30.5, 0.06), 0.66, 1e-12, "r0 +noise clamps max 0.66")
	_close(Const.organize_initial_r(0.0, -1.0), 0.38, 1e-12, "r0 clamps min 0.38")
	_close(Const.organize_initial_r(28.0, 0.0),
		clampf(0.50 + 0.10 * smoothstep(26.5, 30.5, 28.0), 0.38, 0.66), 1e-12, "r0 formula at arbitrary sst")
	# f(r)
	_close(Const.organize_efficiency(0.30), 0.0, 1e-12, "f(0.30)=0")
	_close(Const.organize_efficiency(0.85), 1.0, 1e-12, "f(0.85)=1")
	_close(Const.organize_efficiency(0.575), 0.5, 1e-12, "f(0.575)=0.5")
	_close(Const.organize_efficiency(0.60), 0.545454545, 1e-9, "f(0.60) linear")
	_close(Const.organize_efficiency(0.0), 0.0, 1e-12, "f(0)=0")
	_close(Const.organize_efficiency(1.0), 1.0, 1e-12, "f(1)=1 (F_MAX=1)")
	# eye diameter (15N)
	_close(Const.eye_diameter_km(100.0, 15.0), 43.1, 0.25, "D_eye 100kt@15N ≈ 43 km")
	_close(Const.eye_diameter_km(140.0, 15.0), 31.4, 0.25, "D_eye 140kt@15N ≈ 31 km")
	# 研究 21 §3.2 的 59.3 km 是 potential D_eye=2·R_eye；beta.4 BUG2 / 研究25 D 把 eye_open 门槛定为 smoothstep(60,75,kt)
	_close(2.0 * Const.eye_radius_km(60.0, 15.0), 59.3, 0.25, "potential D_eye 60kt@15N ≈ 59.3 km")
	_close(Const.eye_diameter_km(60.0, 15.0), 0.0, 1e-12, "display D_eye 60kt = 0 (new eye_open floor 60kt)")
	_close(Const.eye_diameter_km(53.0, 15.0), 0.0, 1e-12, "53kt must NOT have an eye (BUG2)")
	_close(Const.eye_open_factor(53.0), 0.0, 1e-12, "eye_open(53kt)=0")
	_close(Const.eye_open_factor(60.0), 0.0, 1e-12, "eye_open smoothstep(60,75,60)=0")
	_close(Const.eye_open_factor(70.0), 0.7407407407, 1e-9, "eye_open smoothstep(60,75,70)=0.74074")
	_close(Const.eye_open_factor(75.0), 1.0, 1e-12, "eye_open smoothstep(60,75,75)=1")
	_close(Const.eye_diameter_km(40.0, 15.0), 0.0, 1e-12, "D_eye 40kt = 0 (eye_open=0)")
	_close(Const.eye_diameter_km(45.0, 15.0), 0.0, 1e-12, "D_eye 45kt = 0")
	_ok(Const.eye_diameter_km(65.0, 15.0) > 0.0 and Const.eye_open_factor(65.0) < 0.3, "65kt only partial opening (smoothstep 60–75)")
	_ok(Const.eye_diameter_km(75.0, 15.0) > 0.0 and Const.eye_open_factor(75.0) == 1.0, "D_eye fully open at 75kt")
	_close(Const.eye_radius_km(1000.0, 15.0), 8.0, 1e-12, "R_eye min clamp 8 km at extreme wind (RMW floor 10)")
	# warm core base
	_close(Const.warm_core_k_base(20.0), 2.0, 1e-12, "warm base 20kt=2K")
	_close(Const.warm_core_k_base(30.0), 3.0, 1e-12, "warm base 30kt=3K")
	_close(Const.warm_core_k_base(34.0), 4.0, 1e-12, "warm base 34kt=4K")
	_close(Const.warm_core_k_base(60.0), 4.0, 1e-12, "warm base 60kt=4K")
	_close(Const.warm_core_k_base(64.0), 8.0, 1e-12, "warm base 64kt=8K")
	_close(Const.warm_core_k_base(83.0), 10.0, 1e-12, "warm base 83kt=10K")
	_close(Const.warm_core_k_base(96.0), 12.0, 1e-12, "warm base 96kt=12K")
	_close(Const.warm_core_k_base(136.0), 12.0, 1e-12, "warm base 136kt=12K")
	_close(Const.warm_core_k_base(137.0), 14.0, 1e-12, "warm base 137kt=14K")
	# phase factor via Storm.warm_core_k()
	var s := _mk(100.0, 29.0, 10.0, 15.0, 0)
	_close(s.warm_core_k(), 12.0, 1e-12, "TROPICAL warm core ×1.0")
	_ok(s.warm_core_text().contains("暖心"), "TROPICAL text 暖心")
	s.phase = Storm.Phase.TRANSITIONING
	_close(s.warm_core_k(), 12.0 * 0.7, 1e-12, "TRANSITIONING warm core ×0.7")
	s.phase = Storm.Phase.SUBTROPICAL
	_close(s.warm_core_k(), 12.0 * 0.4, 1e-12, "SUBTROPICAL warm core ×0.4")
	s.phase = Storm.Phase.EXTRATROPICAL
	_close(s.warm_core_k(), 0.0, 1e-12, "EX warm core = 0")
	_ok(s.warm_core_text() == "冷心", "EX text 冷心")
	# Storm.eye_diameter helpers
	var se := _mk(100.0, 29.0, 10.0, 15.0)
	_close(se.eye_diameter_km(), 43.1, 0.25, "Storm.eye_diameter_km 100kt ≈43")
	_ok(se.eye_diameter_text() == "43 km", "Storm.eye_diameter_text 100kt = '43 km' (got %s)" % se.eye_diameter_text())
	se.wind_kt = 40.0
	_ok(se.eye_diameter_text() == "—（无眼）", "Storm.eye_diameter_text 40kt = —（无眼）")
	se.wind_kt = 53.0
	_ok(se.eye_diameter_text() == "—（无眼）", "Storm.eye_diameter_text 53kt = —（无眼） (BUG2)")
	se.wind_kt = 100.0
	se.phase = Storm.Phase.TRANSITIONING
	_close(se.eye_diameter_km(), 0.0, 1e-12, "eye diameter hidden outside TROPICAL")
	_ok(se.eye_diameter_text() == "—（无眼）", "Storm.eye_diameter_text non-TROPICAL = —（无眼）")
	se.phase = Storm.Phase.TROPICAL
	# ERC 双眼壁 text
	s = _mk(100.0, 29.0, 10.0, 15.0)
	s.erc_phase = Storm.Erc.FORMING
	_ok(s.erc_text() == "双眼壁（外眼墙生成）", "ERC FORMING 双眼壁文案")
	s.erc_phase = Storm.Erc.COLLAPSE
	_ok(s.erc_text().begins_with("双眼壁（内眼墙崩溃）"), "ERC COLLAPSE 双眼壁文案")
	s.erc_phase = Storm.Erc.RECOVERY
	_ok(s.erc_text().begins_with("双眼壁（新眼墙接管）"), "ERC RECOVERY success 双眼壁文案")
	s.erc_failed = true
	_ok(s.erc_text().contains("双眼壁（结构崩溃后勉强恢复）") and s.erc_text().contains("已失败"), "ERC recovery failed 双眼壁文案")
	# 组织摘要文本
	s = _mk(100.0, 29.0, 10.0, 15.0)
	s.organize = 0.66
	_ok(s.organize_text() == "66%", "organize_text percent")
	_close(1.0 if Const.ORGANIZE_ENABLED else 0.0, 1.0, 0.0, "organize_enabled default true")


# ============================ r ODE ============================

func _test_organize_ode() -> void:
	print("TEST organize ODE / bounds")
	# stage2b 给 r 加了 RH600 干空气项；本函数是纯 2a ODE 公式/边界回归 → 临时把 dry 系数置 0，
	# 干空气项由 test_stage2b 单独锁定。
	var prev_dry: float = Const.ORG_DRY_DECAY_PER_DAY
	Const.ORG_DRY_DECAY_PER_DAY = 0.0
	var gr: Node = await _new_game("1101")
	var sim = gr.sim
	# 方程：V=80, SST=29, shear=20, 无陆地，r=0.5
	var s := _mk(80.0, 29.0, 20.0, 15.0)
	s.organize = 0.5
	sim._update_organize(s, 1.0)
	var sv := 1.0 / (1.0 + 80.0 / 120.0)
	var fs := (20.0 - 12.0) / 28.0
	var drdt := 0.8 * (1.0 - 0.5) * 1.0 * sv - Const.ORG_SHEAR_DECAY_PER_DAY * fs
	_close(s.organize_rate_per_day, drdt, 1e-12, "dr/dt formula at V80/SST29/shear20")
	_close(s.organize, 0.5 + drdt, 1e-12, "r += dr/dt·dt (1 day)")
	# 平衡 r_eq：同条件迭代 80 天 → 0.672619...
	s = _mk(80.0, 29.0, 20.0, 15.0)
	s.organize = 0.5
	for i in 80:
		sim._update_organize(s, 1.0)
	_close(s.organize, 1.0 - (Const.ORG_SHEAR_DECAY_PER_DAY * fs) / (0.8 * sv), 1e-6, "r_eq at V80/SST29/shear20 ≈0.6429 (sink 0.30)")
	# 高界夹取
	s = _mk(0.0, 29.0, 0.0, 15.0)
	s.organize = 0.99
	sim._update_organize(s, 10.0)
	_close(s.organize, 1.0, 1e-12, "r clamps to 1.0")
	_close(s.organize_rate_per_day, 0.8 * 0.01, 1e-12, "dr/dt near upper bound")
	# 低界夹取（冷海 + 强切变）
	s = _mk(0.0, 10.0, 40.0, 15.0)
	s.organize = 0.2
	sim._update_organize(s, 1.0)
	_close(s.organize, 0.0, 1e-12, "r clamps to 0.0")
	_close(s.organize_rate_per_day, -Const.ORG_SHEAR_DECAY_PER_DAY, 1e-12, "cold SST + shear 40 → −0.30/day")
	# 陆地 / 山区（land=0.70 / 1.50；差 0.80/天）
	s = _mk(10.0, 29.0, 5.0, 15.0, 0, true, false)
	s.organize = 0.2
	sim._update_organize(s, 0.0) # dt=0 仅取 rate
	var rate_plain: float = s.organize_rate_per_day
	s = _mk(10.0, 29.0, 5.0, 15.0, 0, true, true)
	s.organize = 0.2
	sim._update_organize(s, 0.0)
	var rate_mountain: float = s.organize_rate_per_day
	_close(rate_plain, 0.8 * 0.8 * (1.0 / (1.0 + 10.0 / 120.0)) - 0.70, 1e-12, "plain land dr/dt")
	_close(rate_mountain, rate_plain - 0.80, 1e-12, "mountain extra −0.80/day vs plain")
	# 0.5→0.85 时间（V30,SST29,shear5）：约1.9天，不能瞬时满
	s = _mk(30.0, 29.0, 5.0, 15.0)
	s.organize = 0.5
	var days := 0.0
	while s.organize < 0.85 and days < 10.0:
		sim._update_organize(s, 1.0 / 120.0)
		days += 1.0 / 120.0
	_ok(days > 1.7 and days < 2.1, "r 0.5→0.85 at V30 ≈1.9 days (got %.2f)" % days)
	# 关闭开关：不演化、rate=0
	var prev := Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	s = _mk(80.0, 29.0, 20.0, 15.0)
	s.organize = 0.5
	sim._update_organize(s, 1.0)
	_close(s.organize, 0.5, 0.0, "organize disabled: r unchanged")
	_close(s.organize_rate_per_day, 0.0, 0.0, "organize disabled: rate 0")
	Const.ORGANIZE_ENABLED = prev
	Const.ORG_DRY_DECAY_PER_DAY = prev_dry
	await _free_game(gr)


# ============================ detail / A-B ============================

func _test_detail_ab() -> void:
	print("TEST _wind_delta_detail: f(r) only positive & TROPICAL; disabled=legacy")
	var gr: Node = await _new_game("1102")
	var sim = gr.sim
	# f(r)=1 at .85：trop100/shear10 基线（新切变系数在 shear10 与旧一致）
	var s := _mk(100.0, 29.0, 10.0, 15.0)
	s.organize = 0.85
	s.intensity_rng.seed = 42
	var d1: Dictionary = sim._wind_delta_detail(s)
	_close(float(d1["total"]), 20.923137, 0.0002, "organize .85 (f=1) reproduces trop100 baseline")
	var org1 := _find_step(d1, "organize")
	_ok(bool(org1.get("applied", false)) and absf(float(org1.get("factor", 0.0)) - 1.0) < 1e-12, "organize step applied factor 1 at r=.85")
	_ok(str(org1.get("kind", "")) == "mul", "organize step kind mul")
	_close(float(org1.get("after", 0.0)), float(org1.get("before", 0.0)), 1e-12, "organize f=1 doesn't change delta")
	# f(r)=0.5 at .575：正 delta 被乘半
	s.organize = 0.575
	s.intensity_rng.seed = 42
	var d2: Dictionary = sim._wind_delta_detail(s)
	var org2 := _find_step(d2, "organize")
	_ok(bool(org2.get("applied", false)), "organize applied for positive TROPICAL delta")
	_close(float(org2.get("factor", 0.0)), 0.5, 1e-12, "organize factor f(.575)=.5")
	_close(float(d2["total"]), 0.5 * float(d1["total"]), 1e-9, "total is halved by f(r)=0.5 (positive delta)")
	_close(float(org2["amount"]), float(org2["after"]) - float(org2["before"]), 1e-12, "organize step amount = after-before")
	# f=0 at .30：正 delta 归零，total=0（shelf/land 未触发）
	s.organize = 0.30
	s.intensity_rng.seed = 42
	var d3: Dictionary = sim._wind_delta_detail(s)
	var org3 := _find_step(d3, "organize")
	_ok(bool(org3.get("applied", false)) and float(org3.get("factor", 0.0)) == 0.0, "f(.30)=0 step applied")
	_close(float(d3["total"]), 0.0, 1e-12, "total=0 when f(r)=0 on positive tropical delta")
	# 负 delta：不乘（r=.85 vs .575 的 total 必须相同）
	var neg := _mk(100.0, 29.0, 60.0, 15.0)
	neg.organize = 0.85
	neg.intensity_rng.seed = 42
	var dn1: Dictionary = sim._wind_delta_detail(neg)
	_ok(float(dn1["total"]) < 0.0, "high shear case is negative (total %.2f)" % float(dn1["total"]))
	var negorg1 := _find_step(dn1, "organize")
	_ok(not bool(negorg1.get("applied", false)) and float(negorg1.get("factor", 1.0)) == 1.0, "negative delta: organize step not applied, factor=1")
	neg.organize = 0.575
	neg.intensity_rng.seed = 42
	var dn2: Dictionary = sim._wind_delta_detail(neg)
	_close(float(dn2["total"]), float(dn1["total"]), 0.0, "negative delta identical for r=.85/.575 (not multiplied)")
	# 非热带：不乘 organize
	var st := _mk(100.0, 29.0, 5.0, 15.0, 3)  # SUBTROPICAL
	st.organize = 0.85
	st.intensity_rng.seed = 42
	var dst1: Dictionary = sim._wind_delta_detail(st)
	var so1 := _find_step(dst1, "organize")
	_ok(not bool(so1.get("applied", false)) and float(so1.get("factor", 1.0)) == 1.0, "SUBTROPICAL: organize step not applied")
	st.organize = 0.575
	st.intensity_rng.seed = 42
	var dst2: Dictionary = sim._wind_delta_detail(st)
	_close(float(dst2["total"]), float(dst1["total"]), 0.0, "SUBTROPICAL total unaffected by r")
	# 输入含 organize / enabled
	_ok(d1["inputs"].has("organize") and d1["inputs"].has("organize_efficiency") and d1["inputs"].has("organize_enabled"),
		"detail inputs expose organize fields")
	_close(float(d1["inputs"]["organize"]), 0.85, 1e-12, "detail inputs organize current value")
	# 关闭开关 = 旧值（旧切变系数 1.5 + 不乘 f(r)）
	var prev := Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	var old := _mk(100.0, 29.0, 10.0, 15.0)
	old.organize = 0.30
	old.intensity_rng.seed = 42
	_close(sim._wind_delta_rate(old), 20.923137, 0.0002, "disabled: trop100 old rate 20.923137")
	var old2 := _mk(60.0, 27.5, 20.0, 10.0)
	old2.organize = 0.30
	old2.intensity_rng.seed = 42
	_close(sim._wind_delta_rate(old2), -2.134395, 0.0002, "disabled: trop60 old rate −2.134395 (旧切变系数 1.5)")
	var oldd: Dictionary = sim._wind_delta_detail(old2)
	var old_step := _find_step(oldd, "organize")
	_ok(not bool(old_step.get("applied", false)), "disabled: organize step applied=false")
	_close(float(oldd["inputs"]["shear_direct_coef"]), 1.5, 1e-12, "disabled: shear direct coef falls back 1.5")
	Const.ORGANIZE_ENABLED = prev
	# 新切变系数生效：shear20 的直接项 = −7
	var sh := _mk(100.0, 29.0, 20.0, 15.0)
	sh.intensity_rng.seed = 42
	var dsh: Dictionary = sim._wind_delta_detail(sh)
	for tv in (dsh["terms"] as Array):
		if str((tv as Dictionary).get("id", "")) == "shear":
			_close(float((tv as Dictionary).get("value", 0.0)), -7.0, 1e-12, "enabled: shear 20 term −7 kt/day (0.7 coef)")
	_ok(absf(float(dsh["inputs"]["shear_direct_coef"]) - 0.7) < 1e-12, "enabled: shear direct coef 0.7")
	# 链式总和：_wind_delta_rate == detail.total == 最后 step.after
	sh.organize = 0.6
	sh.intensity_rng.seed = 77
	var dd: Dictionary = sim._wind_delta_detail(sh)
	var chain_before := 0.0
	var chain_ok := true
	for sv in (dd["steps"] as Array):
		var step: Dictionary = sv
		if absf(float(step["before"]) - chain_before) > 1e-9:
			chain_ok = false
		chain_before = float(step["after"])
	_ok(chain_ok and absf(chain_before - float(dd["total"])) < 1e-9, "model step chain still continuous after adding organize step")
	sh.intensity_rng.seed = 77
	_close(float(sim._wind_delta_rate(sh)), float(dd["total"]), 1e-9, "_wind_delta_rate == detail.total with organize step included")
	await _free_game(gr)


# ============================ _start_storm init / UI ============================

func _test_deploy_init_and_ui() -> void:
	print("TEST organize deploy init + sidebar/debug text")
	var gr: Node = await _new_game("1101")
	var s: Storm = _deploy_path(gr)
	_ok(s.organize >= Const.ORG_GEN_MIN - 1e-9 and s.organize <= Const.ORG_GEN_MAX + 1e-9,
		"deployed organize in [0.38,0.66] (got %.3f)" % s.organize)
	var probe := Storm.new(s.waypoints, s.depression_number, s.seed)
	var noise := probe.organize_rng.randf_range(-Const.ORG_GEN_NOISE, Const.ORG_GEN_NOISE)
	_close(s.organize, Const.organize_initial_r(s.sst_here, noise), 1e-6, "deployed organize equals §2.3 formula with its organize_rng draw")
	_ok(s.organize_rng.state == probe.organize_rng.state, "organize_rng advanced exactly one draw")
	_close(s.organize_rate_per_day, 0.0, 0.0, "deployed organize_rate starts 0")
	# 真实跑一段：r 演化、detail 有 organize 步骤、Sidebar 行显示
	for i in 30:
		gr.sim._physics_process(DT30)
	_ok(s.organize > 0.0 and s.organize <= 1.0, "organize evolves within [0,1]")
	_ok(not s.last_intensity_diag.is_empty(), "last_intensity_diag cached")
	var step := _find_step(s.last_intensity_diag, "organize")
	_ok(step.has("factor") and step.has("applied"), "cached detail contains organize mul step")
	var lines: PackedStringArray = gr.sim.status_lines()
	var has_org := false
	var has_warm := false
	var has_eye := false
	for ln in lines:
		if ln.contains("环流组织度："):
			has_org = true
		if ln.contains("暖心："):
			has_warm = true
		if ln.contains("眼径："):
			has_eye = true
	_ok(has_org, "sidebar has 环流组织度 line")
	_ok(has_warm, "sidebar has 暖心 line")
	_ok(has_eye, "sidebar has 眼径 line")
	var summary: String = gr.sim.intensity_summary_text(s)
	if float(step.get("factor", 1.0)) < 0.995 and bool(step.get("applied", false)):
		_ok(summary.contains("环流组织度"), "intensity summary mentions organize factor when applied")
	# 关闭开关时部署仍初始化但演化停（不崩）；status line 仍显示
	await _free_game(gr)
	# UI 文案含「环流组织度」的 debug/diag 文本（DebugPanel 由 GameRoot 实例化）
	var g2: Node = await _new_game("1101")
	_deploy_path(g2)
	for i in 5:
		g2.sim._physics_process(DT30)
	_ok(g2.debug_panel != null and g2.debug_panel._get_val("organize").contains("%"), "DebugPanel organize value shows percent")
	_ok(g2.debug_panel._get_val("warm_core").length() > 0, "DebugPanel warm_core row has text")
	_ok(g2.debug_panel._get_val("eye_d").length() > 0, "DebugPanel eye_d row has text")
	await _free_game(g2)
