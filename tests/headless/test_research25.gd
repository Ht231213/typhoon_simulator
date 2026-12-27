extends Node
## 1.3.1-beta.4 研究25 回归（第二批 bug/规则）：
##   A 跨半球硬规则：r→0、一次性 −30 kt、≥0.5 天或 |lat|≥1° 消散、不重编号（ATCF）、northern 不翻
##   B 副热带 SC gate（SST≥21 / 10≤shear≤30 / 0.20≤r≤0.75 / |lat|≤45）+ SC 12% / EC→SC 2% / SC→TC r≥0.5
##   C 洋区编号（研究 26 / ATCF 式）：跨区**不换号**（TS 号终身固定；9X 冻结在出生洋区）；basin 随当前位置更新
##   E1 UI 改名「环流组织度」；非 TROPICAL 时 r 不再增长（−0.15/天慢衰减）
## 眼径 60–75 / 仅 TROPICAL 在 test_stage2a；读档图标在 test_stage1。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false
var _orig_pause := false
var _orig_fixed_month := 10
var _orig_game_dir_override := ""
var _orig_organize := true


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	_orig_pause = bool(GameSettings.pause_timeline)
	_orig_fixed_month = int(GameSettings.season_fixed_month)
	_orig_game_dir_override = GameSettings.game_dir_override
	_orig_organize = Const.ORGANIZE_ENABLED
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("research25_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	var fake_game_dir := _tmp_dir.path_join("game")
	DirAccess.make_dir_recursive_absolute(fake_game_dir)
	GameSettings.game_dir_override = fake_game_dir
	print("RESEARCH25 START tmp=%s" % _tmp_dir)
	var gr: Node = await _new_game("1101")
	var sim = gr.sim
	_test_storm_helpers(sim)
	_test_wrong_hemi_units(sim)
	_test_non_tropical_r(sim)
	_test_sc_gate_helper()
	_test_transition_end(sim)
	_test_stable_phase(sim)
	_test_snapshot_fields()
	_test_basin_rules(sim)
	await _test_cross_hemisphere_step(sim)
	await _free_game(gr)
	Const.ORGANIZE_ENABLED = _orig_organize
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	GameSettings.pause_timeline = _orig_pause
	GameSettings.season_fixed_month = _orig_fixed_month
	GameSettings.game_dir_override = _orig_game_dir_override
	print("RESEARCH25 SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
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


func _new_game(master: String) -> Node:
	_reset_base_settings(master)
	var gr: Node = load("res://GameRoot.tscn").instantiate()
	add_child(gr)
	gr.sim.set_physics_process(false)
	await _frames(3)
	return gr


func _free_game(gr: Node) -> void:
	gr.queue_free()
	await _frames(2)


## 合成风暴（同 stage2a._mk）：默认 TROPICAL、northern=true、organize=0.5。
func _mk(wind: float, sst: float, shear: float, lat: float, phase: int = 0) -> Storm:
	var s: Storm = Storm.new(PackedVector2Array([Vector2(600, 500), Vector2(610, 500)]), 1, 1)
	s.wind_kt = wind
	s.sst_here = sst
	s.shear = shear
	s.shear_display = shear
	s.latitude = lat
	s.northern = true
	s.phase = phase as Storm.Phase
	s.organize = 0.5
	s.erc_phase = Storm.Erc.NONE
	s.erc_dip_kt = 0.0
	s.category = Const.category_from_wind(wind)
	s.peak_category = s.category
	s.merge_recover_h = 0.0
	s.intensity_interact_per_day = 0.0
	return s


func _storm_at(lon: float, lat: float, wind: float, seed_val: int) -> Storm:
	var wp := PackedVector2Array([
		Const.world_from_uv(Const.uv_from_lonlat(lon, lat)),
		Const.world_from_uv(Const.uv_from_lonlat(lon + 1.0, lat + 0.1))])
	var s: Storm = Storm.new(wp, 90, seed_val)
	s.wind_kt = wind
	return s


func _move_to(s: Storm, lon: float, lat: float) -> void:
	s.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(lon, lat))
	s.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(lon + 1.0, lat + 0.1))


## 找一个 seed，使以其为 seed 的 RNG 第一次 randf() 落在 [lo, hi)（确定性驱动 _eval_stable_phase/update_transition）。
func _seed_with_roll(lo: float, hi: float) -> int:
	for k in range(1, 200000):
		var rng := RandomNumberGenerator.new()
		rng.seed = k
		var r := rng.randf()
		if r >= lo and r < hi:
			return k
	return -1


# ============================ A / E1：字段与 helper ============================

func _test_storm_helpers(_sim) -> void:
	print("TEST research25 A/E1 storm helpers")
	var s := _mk(80.0, 29.0, 20.0, -0.4)
	s.northern = true
	_ok(not s.is_wrong_hemisphere(), "northern storm at -0.4°: within ±0.5° hysteresis band → not wrong")
	s.latitude = -0.51
	_ok(s.is_wrong_hemisphere(), "northern storm at -0.51°: wrong hemisphere")
	s.latitude = -8.0
	s.northern = false
	_ok(not s.is_wrong_hemisphere(), "southern-born storm at -8°: correct hemisphere → not wrong")
	s.latitude = 0.51
	_ok(s.is_wrong_hemisphere(), "southern-born storm at +0.51°: wrong hemisphere")
	s.latitude = 0.4
	_ok(not s.is_wrong_hemisphere(), "southern-born storm at +0.4°: within hysteresis band → not wrong")
	# 正常同半球风暴不受影响
	s = _mk(80.0, 29.0, 20.0, 15.0)
	s.northern = true
	_ok(not s.is_wrong_hemisphere(), "normal northern storm at 15N unaffected")


func _test_wrong_hemi_units(sim) -> void:
	print("TEST research25 A wrong hemisphere: -30 once / r=0 / no growth")
	var s := _mk(80.0, 29.0, 20.0, -8.0)
	s.northern = true
	s.organize = 0.6
	sim._update_wrong_hemisphere(s, 0.1)
	_close(s.wind_kt, 50.0, 1e-9, "first wrong-hemi tick: one-time -30 kt")
	_ok(s.wrong_hemi_penalty_applied, "penalty flag set")
	_close(s.wrong_hemi_days, 0.1, 1e-12, "wrong_hemi_days accumulates dt")
	sim._update_wrong_hemisphere(s, 0.1)
	_close(s.wind_kt, 50.0, 1e-9, "second wrong-hemi tick: -30 NOT applied again")
	_close(s.wrong_hemi_days, 0.2, 1e-12, "wrong_hemi_days keeps accumulating")
	# r → 0，禁止正增长（即便 SST/shear 很有利）
	sim._update_organize(s, 1.0 / 120.0)
	_close(s.organize, 0.0, 1e-12, "wrong hemisphere: r forced to 0")
	_close(s.organize_rate_per_day, 0.0, 1e-12, "wrong hemisphere: positive growth forbidden (rate 0)")
	# 关闭 organize 机制也照样清零
	var prev := Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	s.organize = 0.5
	sim._update_organize(s, 1.0)
	_close(s.organize, 0.0, 1e-12, "wrong hemisphere: r=0 even with [organize] disabled")
	Const.ORGANIZE_ENABLED = prev
	# 同条件但正确半球：r 正常增长（不是所有风暴都被压）
	s = _mk(30.0, 29.0, 5.0, 15.0)
	s.organize = 0.5
	sim._update_organize(s, 1.0 / 120.0)
	_ok(s.organize > 0.5, "correct hemisphere: r still grows at V30/SST29/shear5")


func _test_non_tropical_r(sim) -> void:
	print("TEST research25 B/E1 non-tropical r slow decay")
	for ph in [1, 2, 3]:
		var s := _mk(80.0, 29.0, 20.0, 15.0, ph)
		s.organize = 0.6
		sim._update_organize(s, 1.0)
		_close(s.organize, 0.6 - Const.ORG_NON_TROPICAL_DECAY_PER_DAY, 1e-12,
			"phase=%d: r decays -0.15/day, no SST/shear growth" % ph)
		_close(s.organize_rate_per_day, -Const.ORG_NON_TROPICAL_DECAY_PER_DAY, 1e-12,
			"phase=%d: rate = -0.15/day" % ph)
		_ok(s.organize < 0.6, "phase=%d: r does not grow outside TROPICAL" % ph)
	var s2 := _mk(80.0, 29.0, 20.0, 15.0, 2)
	s2.organize = 0.10
	sim._update_organize(s2, 1.0)
	_close(s2.organize, 0.0, 1e-12, "non-tropical r clamps at 0")


# ============================ B：SC gate ============================

func _test_sc_gate_helper() -> void:
	print("TEST research25 B SC gate")
	var cases: Array = [
		[25.0, 20.0, 0.50, 30.0, true, "SST25/shear20/r.5/lat30"],
		[20.99, 20.0, 0.50, 30.0, false, "SST<21"],
		[21.0, 20.0, 0.50, 30.0, true, "SST=21"],
		[25.0, 9.99, 0.50, 30.0, false, "shear<10"],
		[25.0, 10.0, 0.50, 30.0, true, "shear=10"],
		[25.0, 30.0, 0.50, 30.0, true, "shear=30"],
		[25.0, 30.01, 0.50, 30.0, false, "shear>30"],
		[25.0, 20.0, 0.19, 30.0, false, "r<0.20"],
		[25.0, 20.0, 0.20, 30.0, true, "r=0.20"],
		[25.0, 20.0, 0.75, 30.0, true, "r=0.75"],
		[25.0, 20.0, 0.76, 30.0, false, "r>0.75"],
		[25.0, 20.0, 0.50, 45.0, true, "lat=45"],
		[25.0, 20.0, 0.50, 45.01, false, "lat>45"],
		[25.0, 20.0, 0.50, -45.0, true, "lat=-45"],
		[25.0, 20.0, 0.50, -46.0, false, "lat<-45"],
	]
	for c in cases:
		var s := _mk(50.0, float(c[0]), float(c[1]), float(c[3]))
		s.organize = float(c[2])
		_ok(s.sc_gate_ok() == bool(c[4]), "SC gate %s → %s" % [str(c[5]), str(c[4])])


func _test_transition_end(sim) -> void:
	print("TEST research25 B TRANSITIONING end: gate→12% SC else EC")
	# gate 不过（SST<21）→ 直接 EC（不需要看 roll）
	var s := _mk(50.0, 20.0, 20.0, 30.0, 1)
	s.organize = 0.5
	s.transition_target_days = 0.3
	s.transition_days = 0.29
	s.reverting = false
	s.transition_rng.seed = _seed_with_roll(0.0, 0.05)
	s.update_transition(0.02)
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "gate fail (SST<21) at transition end → EC, never SC")
	# gate 不过（r<0.20）→ EC
	s = _mk(50.0, 25.0, 20.0, 30.0, 1)
	s.organize = 0.10
	s.transition_target_days = 0.3
	s.transition_days = 0.29
	s.reverting = false
	s.transition_rng.seed = _seed_with_roll(0.0, 0.05)
	s.update_transition(0.02)
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "gate fail (r<0.20) at transition end → EC")
	# gate 通过 + roll<0.12 → SC
	s = _mk(50.0, 25.0, 20.0, 30.0, 1)
	s.organize = 0.5
	s.transition_target_days = 0.3
	s.transition_days = 0.29
	s.reverting = false
	var k_sc := _seed_with_roll(0.0, 0.12)
	s.transition_rng.seed = k_sc
	s.update_transition(0.02)
	_ok(s.phase == Storm.Phase.SUBTROPICAL, "gate pass + roll<12%% at transition end → SC (seed %d)" % k_sc)
	# gate 通过 + roll≥0.12 → EC
	s = _mk(50.0, 25.0, 20.0, 30.0, 1)
	s.organize = 0.5
	s.transition_target_days = 0.3
	s.transition_days = 0.29
	s.reverting = false
	var k_ec := _seed_with_roll(0.2, 0.5)
	s.transition_rng.seed = k_ec
	s.update_transition(0.02)
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "gate pass + roll>=12%% at transition end → EC (seed %d)" % k_ec)


func _test_stable_phase(sim) -> void:
	print("TEST research25 B stable SC/EC gate + SC→TC r floor + deterministic EC")
	# SC：SST<21 → 确定性 EC（即使 roll 在维持区）
	var s := _mk(60.0, 20.0, 20.0, 30.0, 3)
	s.organize = 0.6
	s.transition_rng.seed = _seed_with_roll(0.3, 0.6)
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "SC with SST<21 → deterministic EC")
	# SC：r<0.15 → 确定性 EC
	s = _mk(60.0, 25.0, 20.0, 30.0, 3)
	s.organize = 0.10
	s.transition_rng.seed = _seed_with_roll(0.3, 0.6)
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "SC with r<0.15 → deterministic EC")
	# 暖/低纬档 probs = (EC 0.06, TC 0.10)：roll 0.10 落在 TC 区间
	var k_tc := _seed_with_roll(0.06, 0.16)
	s = _mk(60.0, 28.0, 12.0, 25.0, 3)
	s.organize = 0.60
	s.transition_rng.seed = k_tc
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.TROPICAL, "SC→TC allowed with r>=0.50 at warm/low-lat (seed %d)" % k_tc)
	# 同样的 roll，但 r<0.50 → 不得回热带（维持 SC）
	s = _mk(60.0, 28.0, 12.0, 25.0, 3)
	s.organize = 0.45
	s.transition_rng.seed = k_tc
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.SUBTROPICAL, "SC→TC blocked when r<0.50 (stays SC)")
	# SC→EC 原有概率仍生效：roll<0.06 → EC
	s = _mk(60.0, 28.0, 12.0, 25.0, 3)
	s.organize = 0.60
	s.transition_rng.seed = _seed_with_roll(0.0, 0.06)
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "SC→EC stochastic path still works (roll<0.06)")
	# EC→SC：gate 通过才 2%/6h × min(mult,2.5)；此处 SST28/shear12 → mult=2.5 → p=0.05
	var k_ecsc := _seed_with_roll(0.0, 0.05)
	s = _mk(40.0, 28.0, 12.0, 25.0, 2)
	s.organize = 0.50
	s.ec_to_tc_attempts = 2
	s.transition_rng.seed = k_ecsc
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.SUBTROPICAL, "EC→SC allowed when gate passes (p=0.05 at SST28/shear12; seed %d)" % k_ecsc)
	# gate 不过：shear<10（虽然乘数更高）→ 0，不转 SC
	s = _mk(40.0, 28.0, 8.0, 25.0, 2)
	s.organize = 0.50
	s.ec_to_tc_attempts = 2
	s.transition_rng.seed = k_ecsc
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "EC→SC blocked when gate fails (shear<10)")
	# gate 不过：r 过低（gate 要求 r≥0.20）→ 不转 SC
	s = _mk(40.0, 28.0, 12.0, 25.0, 2)
	s.organize = 0.10
	s.ec_to_tc_attempts = 2
	s.transition_rng.seed = k_ecsc
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "EC→SC blocked when gate fails (r<0.20)")
	# 上限验证：gate 通过下 mult 最大 2.5 → p≤0.05（用 roll=0.052 应维持 EC；旧版 31% 会翻）
	s = _mk(40.0, 28.0, 12.0, 25.0, 2)
	s.organize = 0.50
	s.ec_to_tc_attempts = 2
	s.transition_rng.seed = _seed_with_roll(0.052, 0.08)
	s._eval_stable_phase()
	_ok(s.phase == Storm.Phase.EXTRATROPICAL, "EC→SC probability capped (roll≈0.055 stays EC, not old 31%)")


# ============================ A：快照字段 ============================

func _test_snapshot_fields() -> void:
	print("TEST research25 A snapshot fields roundtrip / old defaults")
	var a := _mk(50.0, 25.0, 20.0, -8.0)
	a.northern = true
	a.wrong_hemi_days = 0.23
	a.wrong_hemi_penalty_applied = true
	a.organize = 0.0
	a.basin = "C"
	a.id_basin = "W"
	var d: Dictionary = a.to_state_dict()
	var b := Storm.new(a.waypoints, 90, 3)
	_ok(b.from_state_dict(d), "snapshot with wrong_hemi fields loads")
	_close(b.wrong_hemi_days, 0.23, 1e-12, "wrong_hemi_days roundtrip")
	_ok(b.wrong_hemi_penalty_applied, "wrong_hemi_penalty_applied roundtrip")
	# 老快照（没有这两个键）→ 默认 0.0 / false
	var d2: Dictionary = d.duplicate(true)
	d2.erase("wrong_hemi_days")
	d2.erase("wrong_hemi_penalty_applied")
	var c := Storm.new(a.waypoints, 90, 3)
	_ok(c.from_state_dict(d2), "old snapshot without wrong_hemi fields still loads")
	_close(c.wrong_hemi_days, 0.0, 0.0, "old snapshot: wrong_hemi_days defaults 0")
	_ok(not c.wrong_hemi_penalty_applied, "old snapshot: penalty not applied by default")
	_ok(b.id_basin == "W" and b.basin == "C", "id_basin roundtrip (W) while current basin C")
	# v1 快照没有 id_basin → 默认 = 当时的 basin（研究 26）
	var d5: Dictionary = d.duplicate(true)
	d5.erase("id_basin")
	var c5 := Storm.new(a.waypoints, 90, 3)
	_ok(c5.from_state_dict(d5), "v1 snapshot without id_basin still loads")
	_ok(c5.id_basin == c5.basin and c5.basin == "C", "v1 snapshot: id_basin defaults to basin (C)")
	# 坏 id_basin → 拒绝
	var d6: Dictionary = d.duplicate(true)
	d6["id_basin"] = 123
	var c6 := Storm.new(a.waypoints, 90, 3)
	_ok(not c6.from_state_dict(d6), "malformed id_basin rejected")


# ============================ C：洋区编号 ============================

func _test_basin_rules(sim) -> void:
	print("TEST research26 ATCF basin numbering: cross-basin keeps number")
	Game.begin_session()
	# TS 从 W 跨到 C：basin 变 C；编号仍 01W（id_basin 仍 W），名字保留，不消耗 C 的编号游标
	var ex := _storm_at(150.0, 15.0, 40.0, 11)
	sim._update_identity(ex)
	var ex_num := ex.number_text()
	var ex_name := ex.storm_name
	var c_cursor0: int = int(Game.storm_cursors.get("C", 0))
	_ok(ex.storm_number > 0 and ex_num.ends_with("W") and ex.id_basin == "W", "TS setup W number (%s)" % ex_num)
	_move_to(ex, 185.0, 15.0)
	sim._sync_basin(ex)
	_ok(ex.basin == "C", "TS crossing 180°: basin updates to current position C")
	_ok(ex.number_text() == ex_num and ex.id_basin == "W", "TS W→C keeps %s (ATCF: no renumber)" % ex_num)
	_ok(int(Game.storm_cursors.get("C", 0)) == c_cursor0, "TS W→C does not consume C storm-number cursor")
	_ok(ex.storm_name == ex_name and ex.name_committed, "TS W→C keeps name")
	# 180° 来回多次：编号始终不变，游标也不动
	for round_i in 3:
		_move_to(ex, 150.0, 15.0)
		sim._sync_basin(ex)
		_ok(ex.basin == "W" and ex.number_text() == ex_num, "round trip #%d back to W keeps %s" % [round_i, ex_num])
		_move_to(ex, 185.0, 15.0)
		sim._sync_basin(ex)
		_ok(ex.basin == "C" and ex.number_text() == ex_num, "round trip #%d to C keeps %s" % [round_i, ex_num])
	_ok(ex.id_basin == "W" and ex.storm_number == 1, "id_basin / storm_number frozen after repeated crossings")
	# 胚胎 90W 跨到 C：9X 号冻结在出生洋区（仍 90W）；到 TS 才在「当时所在洋区」领正式号
	var td := _storm_at(150.0, 15.0, 25.0, 12)
	var td_num := td.number_text()
	_ok(td.storm_number == 0 and td.depression_number == 90 and td_num == "90W", "embryo setup 90W")
	_move_to(td, 185.0, 15.0)
	sim._sync_basin(td)
	_ok(td.basin == "C" and td.number_text() == td_num and td.id_basin == "W", "embryo W→C keeps 90W (9X frozen in birth basin)")
	td.wind_kt = 40.0
	sim._update_identity(td)
	_ok(td.storm_number > 0 and td.number_text().ends_with("C") and td.id_basin == "C",
		"embryo becomes TS in C → gets C storm number (%s)" % td.number_text())
	var td_c_num := td.number_text()
	_ok(td.depression_number == 90, "depression number field kept for history (unused after TS)")
	_move_to(td, 150.0, 15.0)
	sim._sync_basin(td)
	_ok(td.basin == "W" and td.number_text() == td_c_num and td.id_basin == "C",
		"TS holding C number crosses to W: stays %s" % td_c_num)
	# EX / 残余(<15 kt) / 错误半球 / SC / 变性中：只更新 basin，编号一律不变
	var ex2 := _storm_at(150.0, 15.0, 40.0, 13)
	sim._update_identity(ex2)
	var ex2_num := ex2.number_text()
	ex2.phase = Storm.Phase.EXTRATROPICAL
	_move_to(ex2, 185.0, 15.0)
	sim._sync_basin(ex2)
	_ok(ex2.basin == "C" and ex2.number_text() == ex2_num, "EX cross basin: basin updates, number unchanged")
	var wk := _storm_at(150.0, 15.0, 10.0, 14)
	var wk_num := wk.number_text()
	_move_to(wk, 185.0, 15.0)
	sim._sync_basin(wk)
	_ok(wk.basin == "C" and wk.number_text() == wk_num and wk_num == "90W", "residual cross basin: basin updates, 90W kept")
	var wh := _storm_at(150.0, -8.0, 60.0, 15)
	wh.northern = true
	sim._update_identity(wh)
	var wh_num := wh.number_text()
	_ok(wh.basin == "P" and wh.storm_number > 0 and wh_num.ends_with("P"), "cross-hemi setup in P basin with storm number (%s)" % wh_num)
	# 南半球跨洋区：P(≥135E) → S(<135E)（南半球以 135E 分界）
	_move_to(wh, 130.0, -8.0)
	sim._sync_basin(wh)
	_ok(wh.basin == "S" and wh.number_text() == wh_num, "wrong hemisphere cross basin: basin updates (P→S), number unchanged")
	var st := _storm_at(150.0, 15.0, 40.0, 16)
	sim._update_identity(st)
	var st_num := st.number_text()
	st.phase = Storm.Phase.SUBTROPICAL
	_move_to(st, 185.0, 15.0)
	sim._sync_basin(st)
	_ok(st.basin == "C" and st.number_text() == st_num, "SUBTROPICAL cross basin: number unchanged")
	var tr := _storm_at(150.0, 15.0, 40.0, 17)
	sim._update_identity(tr)
	var tr_num := tr.number_text()
	tr.phase = Storm.Phase.TRANSITIONING
	_move_to(tr, 185.0, 15.0)
	sim._sync_basin(tr)
	_ok(tr.basin == "C" and tr.number_text() == tr_num, "TRANSITIONING cross basin: number unchanged")


## 集成：真实 `_step_storm` 中错误半球风暴 → -30、r=0、累计/|lat| 触发消散；编号/半球不翻。
func _test_cross_hemisphere_step(sim) -> void:
	print("TEST research25 A cross-hemisphere inside _step_storm")
	Game.begin_session()
	SimClock.set_date(10, 1)
	var a := Const.world_from_uv(Const.uv_from_lonlat(130.0, -0.3))
	var b := Const.world_from_uv(Const.uv_from_lonlat(142.0, -1.6))
	var ok: bool = sim.deploy_manual_storm(PackedVector2Array([a, b]))
	_ok(ok and sim.storms.size() >= 1, "deploy cross-equator path in southern hemisphere")
	var s: Storm = sim.storms[sim.storms.size() - 1]
	# 模拟「诞生在北半球、随后越过赤道」：northern 永远是诞生时的旋转方向
	s.northern = true
	s.wind_kt = 80.0
	sim._update_identity(s)
	var num_before := s.number_text()
	var basin_before := s.basin
	_ok(s.storm_number > 0 and basin_before == "S", "cross-hemi setup gets S storm number (%s)" % num_before)
	sim.select_storm_index(sim.storms.size() - 1)
	var lines: PackedStringArray = sim.status_lines()
	var has_new_name := false
	for ln in lines:
		if str(ln).contains("环流组织度："):
			has_new_name = true
	_ok(has_new_name, "status_lines uses 环流组织度")
	_ok(not "\n".join(lines).contains("环流完整度"), "status_lines has no old 环流完整度")
	var dbt: String = sim.debug_text()
	_ok(dbt.contains("环流组织度="), "debug_text uses 环流组织度")
	_ok(not dbt.contains("环流完整度"), "debug_text has no old 环流完整度")
	var fin: Array[Storm] = []
	var triggered := false
	for i in 80:
		if sim.is_dissolving(s):
			break
		sim._step_storm(s, Const.SIM_SUBSTEP_DAYS, fin)
		if s.wrong_hemi_penalty_applied and not triggered:
			triggered = true
			_ok(s.organize == 0.0, "wrong hemisphere inside step: r zeroed")
			_ok(s.northern, "wrong hemisphere inside step: northern not flipped")
			_ok(s.number_text() == num_before, "wrong hemisphere inside step: no renumber at crossing")
	_ok(triggered, "storm actually entered wrong hemisphere during _step_storm loop")
	_ok(s.wind_kt <= 0.5, "wrong hemisphere: wind zeroed once >=0.5 day or |lat|>=1°")
	_ok(s.wrong_hemi_penalty_applied and s.wrong_hemi_days > 0.0, "wrong_hemi_days accumulated")
	_ok(sim.is_dissolving(s), "wrong hemisphere: existing dissolve/residual flow started")
	_ok(s.northern, "northern not flipped at dissolve")
	_ok(s.basin == "P" and s.id_basin == "S" and s.number_text() == num_before,
		"wrong hemisphere: basin follows position (S→P), id_basin/number frozen (%s)" % s.number_text())
