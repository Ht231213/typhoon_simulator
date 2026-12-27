extends Node
## 1.3.1-beta.3 headless 回归矩阵（评审 §3.4 + 洋区/清理补充）
## 运行：pwsh -File tools/test.ps1
## 退出码：0=全过；1=有失败（同时打印 STAGE0 SUMMARY）。

const EnvFieldClass := preload("res://scripts/EnvField.gd")
const SimConfigPathsClass := preload("res://scripts/SimConfigPaths.gd")
const DT30 := 1.0 / 30.0
const ANCHORS: Array = [[150.0, 10.0], [140.0, 13.0], [130.0, 17.0], [126.0, 22.0]]
const SEG_COUNTS: Array = [19, 14, 12]

## 改前基线（G:/typhoon/temp/probe_stage0_baseline.log；seed42 / 30Hz）
const BASE_RATE_DAY := {
	"trop100": 20.923137,
	"trop60": -2.134395,
	"trop120": -2.816649,
	"trop_low10": 20.923137,
	"transition80": -14.083359,
	"ex90": -4.726450,
	"sub40": 0.688291,
	"land80": -151.217412,
	"trop_erc_collapse": -57.142857,
}
## 改前基线中的固定状态 rate（seed42）仍逐位保持；1000 帧 30Hz 全路径随模型演进重录
## （stage1 拆分子流 → stage2c D26 → stage2b NCEP 逐日回放/RH600）；master_seed="1101"。
const BASE_PATH_CHECKS := {
	# stage2b 逐日 NCEP 回放 + RH600 后重录（organize 仍关；固定 10 月=逐日月均值气候态）。
	120: {"wind": 55.363630, "lat": 10.631580, "lon": 147.894745, "sst": 29.414243, "shear": 9.941053},
	600: {"wind": 126.456943, "lat": 13.285713, "lon": 139.285706, "sst": 29.343578, "shear": 6.896178},
	1000: {"wind": 131.932057, "lat": 17.138885, "lon": 129.888885, "sst": 28.908062, "shear": 2.520253},
}
const BASE_SST_SUM := 3911.864864
const BASE_DWELL_TICKS_SUM := 45.0

var _fails: Array[String] = []
var _checks := 0
var _origs := {}


func _ready() -> void:
	_origs["best_track"] = GameSettings.best_track_enabled
	_origs["record_disturbances"] = GameSettings.record_disturbances
	_origs["pause_timeline"] = GameSettings.pause_timeline
	_origs["fixed_month"] = GameSettings.season_fixed_month
	GameSettings.best_track_enabled = false
	GameSettings.record_disturbances = false
	print("STAGE0 START")
	await _test_wind_rates_match_legacy_baseline()
	await _test_coriolis_symmetry()
	await _test_thresholds_and_ace()
	await _test_rules_version_and_records()
	await _test_number_cursors_and_name_gate()
	await _test_basins()
	await _test_basin_crossing_inside_step_storm()
	await _test_clock_frame_invariance()
	await _test_seconds_per_day_and_pause()
	await _test_dropframe_debt()
	await _test_30hz_legacy_path()
	await _test_cooling()
	_test_resourcepacks_empty()
	_test_config_single_source_and_cleanup()
	_test_config_override_paths()
	await _test_frame_rate_dispatch_with_repeating_ticks()
	GameSettings.best_track_enabled = bool(_origs["best_track"])
	GameSettings.record_disturbances = bool(_origs["record_disturbances"])
	GameSettings.pause_timeline = bool(_origs["pause_timeline"])
	GameSettings.season_fixed_month = int(_origs["fixed_month"])
	Const.SECONDS_PER_DAY = 4.0
	print("STAGE0 SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
	for m in _fails:
		print("FAILED: " + m)
	get_tree().quit(0 if _fails.is_empty() else 1)


# ============================ helpers ============================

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


## 新建 GameRoot 并立刻停掉自动物理（本测试自己手动调 _physics_process）
func _new_game() -> Node:
	Game.mode = Game.Mode.MANUAL
	Game.season_mode = false
	Game.multi_mode = false
	var gr: Node = load("res://GameRoot.tscn").instantiate()
	add_child(gr)
	gr.sim.set_physics_process(false)
	await _frames(2)
	return gr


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


func _setup_seeded_path_env() -> void:
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 10
	# stage1：主种子固定 → TyphoonSim 派生各子流；EnvField 会绑定 env_noise_rng 并重置噪声
	GameSettings.master_seed_text = "1101"
	EnvFieldClass.reset_cache()


func _deploy_controlled(gr: Node) -> Storm:
	SimClock.set_date(10, 1)
	var ok: bool = gr.sim.deploy_manual_storm(_build_waypoints())
	_ok(ok and gr.sim.storms.size() == 1, "controlled path deploy")
	return gr.sim.storms[0]


func _new_storm_case(wind: float, sst: float, shear: float, lat: float, phase: int,
		landfall: bool, erc: int, dip: float, northern: bool = true) -> Storm:
	var s: Storm = Storm.new(PackedVector2Array([Vector2(600, 500), Vector2(610, 500)]), 1, 1)
	s.wind_kt = wind
	s.sst_here = sst
	s.shear = shear
	s.shear_display = shear
	s.latitude = lat
	s.northern = northern
	s.phase = phase as Storm.Phase
	s.landfall = landfall
	s.mountain = false
	s.erc_phase = erc as Storm.Erc
	s.erc_dip_kt = dip
	s.category = Const.category_from_wind(s.wind_kt)
	s.peak_category = s.category
	s.merge_recover_h = 0.0
	s.intensity_interact_per_day = 0.0
	return s


func _sst_sum(field) -> float:
	var sum := 0.0
	for v in field.sst:
		sum += v
	return sum


# ============================ ① baseline rate / clock ============================

func _test_wind_rates_match_legacy_baseline() -> void:
	# stage2a：旧固定速率基线属于 stage1 模型 → 关闭 organize 开关（旧切变系数+不乘 f(r)）做完整 A/B
	var prev_organize_enabled: bool = Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	var gr: Node = await _new_game()
	var sim = gr.sim
	var cases: Array = [
		["trop100", 100.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0],
		["trop60", 60.0, 27.5, 20.0, 10.0, 0, false, 0, 0.0],
		["trop120", 120.0, 28.5, 30.0, 25.0, 0, false, 0, 0.0],
		["trop_low10", 10.0, 29.0, 5.0, 15.0, 0, false, 0, 0.0],
		["transition80", 80.0, 26.0, 25.0, 35.0, 1, false, 0, 0.0],
		["ex90", 90.0, 20.0, 20.0, 40.0, 2, false, 0, 0.0],
		["sub40", 40.0, 25.0, 10.0, 30.0, 3, false, 0, 0.0],
		["land80", 80.0, 29.0, 10.0, 30.0, 0, true, 0, 0.0],
		["trop_erc_collapse", 95.0, 29.0, 10.0, 15.0, 0, false, 2, 20.0],
	]
	for c in cases:
		var s: Storm = _new_storm_case(float(c[1]), float(c[2]), float(c[3]), float(c[4]),
			int(c[5]), bool(c[6]), int(c[7]), float(c[8]))
		s.intensity_rng.seed = 42
		var r: float = sim._wind_delta_rate(s)
		var want: float = float(BASE_RATE_DAY[str(c[0])])
		_close(r, want, 0.0002, "legacy per-tick ×120 → kt/day: %s" % str(c[0]))
		_ok(s.intensity_rng.state == -7241164485835012184, "RNG draw order/state matches baseline: %s" % str(c[0]))
	await _free_game(gr)
	Const.ORGANIZE_ENABLED = prev_organize_enabled


func _test_coriolis_symmetry() -> void:
	var gr: Node = await _new_game()
	var sim = gr.sim
	for wind in [20.0, 100.0]:
		var n: Storm = _new_storm_case(wind, 29.0, 10.0, 1.0, 0, false, 0, 0.0, true)
		var s: Storm = _new_storm_case(wind, 29.0, 10.0, -1.0, 0, false, 0, 0.0, false)
		n.intensity_rng.seed = 7
		var rn: float = sim._wind_delta_rate(n)
		s.intensity_rng.seed = 7
		var rs: float = sim._wind_delta_rate(s)
		_close(rn, rs, 0.000001, "coriolis north/south symmetric at |lat|=1 wind=%.0f" % wind)
		var n3: Storm = _new_storm_case(wind, 29.0, 10.0, 3.0, 0, false, 0, 0.0, true)
		var s3: Storm = _new_storm_case(wind, 29.0, 10.0, -3.0, 0, false, 0, 0.0, false)
		n3.intensity_rng.seed = 7
		var rn3: float = sim._wind_delta_rate(n3)
		s3.intensity_rng.seed = 7
		var rs3: float = sim._wind_delta_rate(s3)
		_close(rn3, rs3, 0.000001, "coriolis north/south symmetric at |lat|=3 wind=%.0f" % wind)
		# 在 |lat|<2 的科氏项必须是负的（削弱）：与同时刻无科氏（lat=3）比较应更小
		_ok(rn < rn3, "coriolis term active inside |lat|<2 (wind=%.0f)" % wind)
	await _free_game(gr)


func _test_thresholds_and_ace() -> void:
	print("TEST thresholds")
	_ok(Const.category_from_wind(33.4) == Const.CAT_DEPRESSION, "category 33.4 = TD")
	_ok(Const.category_from_wind(33.5) == Const.CAT_TROPICAL_STORM, "category 33.5 = TS")
	_ok(Const.category_from_wind(63.4) == Const.CAT_TROPICAL_STORM, "category 63.4 = TS")
	_ok(Const.category_from_wind(63.5) == Const.CAT_C1, "category 63.5 = C1")
	_ok(Const.category_from_wind(136.4) == Const.CAT_C4, "category 136.4 = C4")
	_ok(Const.category_from_wind(136.5) == Const.CAT_C5, "category 136.5 = C5")
	_ok(not Const.is_tropical_storm(33.4), "is_tropical_storm(33.4)=false")
	_ok(Const.is_tropical_storm(33.5), "is_tropical_storm(33.5)=true")
	_ok(not Const.is_tropical_storm(30.0), "is_tropical_storm(30.0)=false")
	_ok(not Const.is_tropical_storm(24.5), "is_tropical_storm(24.5)=false (24.5 rounds 25 → TD)")
	_ok(Const.is_tropical_storm(63.4) and Const.is_tropical_storm(136.4), "TS/C4 still tropical storm")

	var s: Storm = _new_storm_case(20.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	# 模拟「曾达 C5、现在 20kt TD」：旧 peak_category 判据会误加；新判据不加
	s.peak_category = Const.CAT_C5
	s.ace = 0.0
	s._update_ace()
	_close(s.ace, 0.0, 0.0, "ACE: 20kt TD adds nothing even if peak was C5")

	# 100kt EX：旧版会每段 +1.00；新版不加
	s = _new_storm_case(100.0, 29.0, 10.0, 40.0, 2, false, 0, 0.0)
	s.ace = 0.0
	s._update_ace()
	_close(s.ace, 0.0, 0.0, "ACE: 100kt EX adds nothing")

	# tropical TS 的未取整累加：33.5²×1e-4 = 0.112225
	s = _new_storm_case(33.5, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	s.ace = 0.0
	s._update_ace()
	_close(s.ace, 33.5 * 33.5 * 1e-4, 1e-12, "ACE: wind²×1e-4 unrounded at 33.5")
	_close(s.ace, 0.112225, 1e-12, "ACE: 33.5 raw expected 0.112225")

	# 连续两次不 round：64kt → 0.4096×2 = 0.8192（旧版 round 会 0.82）
	s = _new_storm_case(64.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	s.ace = 0.0
	s._update_ace()
	s._update_ace()
	_close(s.ace, 2.0 * 64.0 * 64.0 * 1e-4, 1e-12, "ACE: two unrounded samples at 64kt")

	# 33.4 热带也不加
	s = _new_storm_case(33.4, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	s.ace = 0.0
	s._update_ace()
	_close(s.ace, 0.0, 0.0, "ACE: 33.4 tropical adds nothing")


func _test_rules_version_and_records() -> void:
	print("TEST rules_version")
	_ok(Const.RULES_VERSION == "1.3.1-beta.5", "RULES_VERSION exact")
	var s: Storm = _new_storm_case(64.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	s.ace = 0.4096
	s.peak_wind_kt = 64.0
	s.start_sim_day = 1.0
	s.end_sim_day = 2.0
	s.elapsed_days = 1.0
	var rec: Game.StormRecord = s.to_record()
	_ok(rec.rules_version == Const.RULES_VERSION, "StormRecord.rules_version set")
	var d: Dictionary = rec.to_dict()
	_ok(str(d.get("rules_version", "")) == Const.RULES_VERSION, "StormRecord.to_dict has rules_version")
	_close(float(d.get("ace", 0.0)), 0.4096, 0.00001, "StormRecord saves ACE to 4 decimals")

	# visible_records：改前 >=30 会把 33.4 的 TD 也列出来；改成统一 TS 判据
	Game.records.clear()
	for kt in [30.0, 33.4, 33.5, 63.4, 136.4]:
		var r := Game.StormRecord.new()
		r.peak_wind_kt = kt
		r.ace = 0.0
		Game.records.append(r)
	GameSettings.record_disturbances = false
	var vis: Array = Game.visible_records()
	_ok(vis.size() == 3, "visible_records lists 33.5/63.4/136.4 only (got %d)" % vis.size())
	GameSettings.record_disturbances = true
	_ok(Game.visible_records().size() == 5, "record_disturbances=true lists all")
	GameSettings.record_disturbances = false
	Game.records.clear()


func _test_number_cursors_and_name_gate() -> void:
	print("TEST cursors / naming")
	var gr: Node = await _new_game()
	var sim = gr.sim
	_ok(Game.next_depression_number("W") == 90, "W depression starts 90")
	_ok(Game.next_depression_number("W") == 91, "W depression increments")
	_ok(Game.next_depression_number("C") == 90, "C depression independent 90")
	_ok(Game.next_storm_number("W") == 1, "W storm starts 01")
	_ok(Game.next_storm_number("W") == 2, "W storm increments")
	_ok(Game.next_storm_number("C") == 1, "C storm independent 01")
	_ok(Game.next_storm_number("B") == 1, "B storm independent 01")
	_ok(Game.next_storm_number("S") == 1 and Game.next_storm_number("P") == 1, "S/P storm independent 01")

	# 重开一局，让游标回到起点；用 _update_identity 做阈值/洋区命名边界测试
	Game.begin_session()
	_ok(int(Game.storm_cursors["W"]) == 1 and int(Game.storm_cursors["C"]) == 1, "begin_session resets per-basin cursors")
	var w: Storm = Storm.new(PackedVector2Array([Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0)), Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))]), 90, 1)
	var cursor0: int = Game.name_cursor
	w.wind_kt = 33.4
	sim._update_identity(w)
	_ok(w.storm_number == 0 and not w.name_committed and w.number_text() == "90W", "33.4 → no TS number/name (still 90W)")
	w.wind_kt = 33.5
	sim._update_identity(w)
	_ok(w.storm_number == 1 and w.number_text() == "01W", "33.5 → TS number 01W")
	_ok(w.name_committed and w.storm_name == Const.STORM_NAMES[0], "33.5 → W named + cursor consumed")
	_ok(Game.name_cursor == cursor0 + 1, "name cursor +1 for W TS")
	# 同一场后续再次调用不重复消耗
	sim._update_identity(w)
	_ok(Game.name_cursor == cursor0 + 1 and w.storm_number == 1, "repeat identity no double consume")

	# 非 W：达到 TS 也只编号、不命名、不消耗 name cursor
	var b: Storm = Storm.new(PackedVector2Array([Const.world_from_uv(Const.uv_from_lonlat(95.0, 20.0)), Const.world_from_uv(Const.uv_from_lonlat(96.0, 20.0))]), 90, 2)
	_ok(b.basin == "B", "constructor basin B at 95E20N")
	var nc: int = Game.name_cursor
	b.wind_kt = 40.0
	sim._update_identity(b)
	_ok(b.storm_number == 1 and b.number_text() == "01B", "B TS gets 01B")
	_ok(not b.name_committed and b.name_label() == "" and not b.storm_name, "B not named")
	_ok(Game.name_cursor == nc, "B does not consume name cursor")

	# W 下一场继续 02W / 第二名字
	var w2: Storm = Storm.new(PackedVector2Array([Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0)), Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))]), 91, 3)
	w2.wind_kt = 40.0
	sim._update_identity(w2)
	_ok(w2.storm_number == 2 and w2.number_text() == "02W", "second W TS = 02W")
	_ok(w2.name_committed and w2.storm_name == Const.STORM_NAMES[1], "second W TS second name")
	await _free_game(gr)


func _test_basins() -> void:
	print("TEST basins (dynamic)")
	var cases: Array = [
		[15.0, 150.0, "W"], [20.0, 95.0, "B"], [15.0, 185.0, "C"],
		[-8.0, 120.0, "S"], [-8.0, 150.0, "P"],
	]
	for c in cases:
		var wp := PackedVector2Array([
			Const.world_from_uv(Const.uv_from_lonlat(float(c[1]), float(c[0]))),
			Const.world_from_uv(Const.uv_from_lonlat(float(c[1]) + 1.0, float(c[0]) + 0.2))])
		var s: Storm = Storm.new(wp, 90, 1)
		_ok(s.basin == str(c[2]), "basin_of(%s,%s)=%s (got %s)" % [str(c[0]), str(c[1]), str(c[2]), s.basin])
		_ok(s.number_text() == "90" + str(c[2]), "embryo suffix %s" % str(c[2]))
		s.assign_storm_number(7)
		_ok(s.number_text() == "07" + str(c[2]), "TS suffix %s" % str(c[2]))
	_ok(Const.basin_of(0.0, 100.0) == "W", "equator counts north: lon100=W")
	_ok(Const.basin_of(0.0, 99.9) == "B", "equator lon99.9=B")
	_ok(Const.basin_of(-0.1, 134.9) == "S" and Const.basin_of(-0.1, 135.0) == "P", "south boundary 135")
	_ok(Const.basin_of(15.0, 180.0) == "C", "lon 180 boundary → C")

	# 动态洋区（研究 26 / ATCF 式）：跨区只更新 basin、**编号不换**（TS 号终身固定）；名字保留；
	# 不消耗新洋区的编号游标；9X 胚胎号冻结在出生洋区，到 TS 时在「当时所在洋区」领正式号。
	var gr: Node = await _new_game()
	var sim = gr.sim
	Game.begin_session()
	var wp_w := PackedVector2Array([
		Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0)),
		Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))])
	var w: Storm = Storm.new(wp_w, Game.next_depression_number("W"), 5)
	w.wind_kt = 40.0
	sim._sync_basin(w)          # 同区不动号
	_ok(w.basin == "W" and w.number_text() == "90W", "same-basin sync keeps 90W")
	sim._update_identity(w)     # W TS: 01W + first name
	var first_num: int = w.storm_number
	var first_name: String = w.storm_name
	var name_cursor_before: int = Game.name_cursor
	var w_cursor_after_ts: int = int(Game.storm_cursors.get("W", 0))
	var c_cursor_before: int = int(Game.storm_cursors.get("C", 0))
	_ok(w.number_text() == "01W" and w.name_committed, "W named TS 01W")

	# 移到 185E（C）
	w.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(185.0, 15.0))
	w.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(186.0, 15.0))
	sim._sync_basin(w)
	_ok(w.basin == "C", "moved to 185E → basin C")
	_ok(w.storm_number == 1 and w.number_text() == "01W", "W→C keeps 01W (ATCF: cross-basin keeps number)")
	_ok(w.id_basin == "W", "id_basin stays W after crossing")
	_ok(w.storm_name == first_name and w.name_committed, "name preserved across W→C")
	_ok(Game.name_cursor == name_cursor_before, "crossing does not consume name cursor")
	_ok(int(Game.storm_cursors.get("C", 0)) == c_cursor_before, "crossing does not consume C storm-number cursor")
	# 同区再次 sync 不变
	sim._sync_basin(w)
	_ok(w.number_text() == "01W" and w.basin == "C", "same-basin resync keeps C / 01W")
	# 移回 W → 仍 01W（不领新号；W 游标保持）
	w.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0))
	w.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))
	sim._sync_basin(w)
	_ok(w.basin == "W" and w.storm_number == 1 and w.number_text() == "01W", "C→W still 01W (no new number)")
	_ok(w.storm_name == first_name and w.name_committed, "name preserved across C→W")
	_ok(Game.name_cursor == name_cursor_before, "C→W does not rename")
	_ok(int(Game.storm_cursors.get("W", 0)) == w_cursor_after_ts, "C→W does not advance W storm-number cursor")
	_ok(int(Game.storm_cursors.get("C", 0)) == c_cursor_before, "C→W does not advance C storm-number cursor")
	# 180° 来回多次：编号始终 01W，游标不动
	for round_i in 3:
		w.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(185.0, 15.0))
		w.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(186.0, 15.0))
		sim._sync_basin(w)
		_ok(w.basin == "C" and w.number_text() == "01W", "round trip #%d W→C keeps 01W" % round_i)
		w.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0))
		w.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))
		sim._sync_basin(w)
		_ok(w.basin == "W" and w.number_text() == "01W", "round trip #%d C→W keeps 01W" % round_i)
	_ok(w.storm_number == first_num and w.id_basin == "W", "storm number / id_basin frozen after repeat crossings")
	_ok(int(Game.storm_cursors.get("W", 0)) == w_cursor_after_ts and int(Game.storm_cursors.get("C", 0)) == c_cursor_before,
		"repeated 180° crossings never consume W/C storm-number cursors")

	# 胚胎（未 TS）跨区不换号：9X 冻结在出生洋区（90W 跨到 C 仍 90W）；到 TS 才在当时所在洋区领正式号
	var e: Storm = Storm.new(PackedVector2Array([
		Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0)),
		Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))]), Game.next_depression_number("W"), 6)
	var e_num: String = e.number_text()
	_ok(e.basin == "W" and e_num.ends_with("W") and not e.name_committed, "embryo W (%s)" % e_num)
	e.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(185.0, 15.0))
	e.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(186.0, 15.0))
	sim._sync_basin(e)
	_ok(e.basin == "C" and e.storm_number == 0 and e.number_text() == e_num, "embryo W→C keeps 9XW number (%s)" % e_num)
	_ok(e.id_basin == "W" and e.depression_number == int(e_num.trim_suffix("W")), "embryo id_basin/number frozen in W")
	_ok(not e.name_committed and e.name_label() == "", "embryo in C remains unnamed")
	# 在 C 增强为 TS → 在「当时所在洋区 C」领正式号（后缀 C），之后跨回 W 仍保持 C 号
	e.wind_kt = 40.0
	sim._update_identity(e)
	_ok(e.storm_number > 0 and e.number_text().ends_with("C") and e.id_basin == "C",
		"embryo becomes TS in C → gets C storm number (%s)" % e.number_text())
	var e_ts_num: String = e.number_text()
	e.waypoints[0] = Const.world_from_uv(Const.uv_from_lonlat(150.0, 15.0))
	e.waypoints[1] = Const.world_from_uv(Const.uv_from_lonlat(151.0, 15.0))
	sim._sync_basin(e)
	_ok(e.basin == "W" and e.number_text() == e_ts_num and e.id_basin == "C",
		"TS with C number crosses to W: stays %s" % e_ts_num)
	await _free_game(gr)


## 真实 `_step_storm` 每 tick 调用 _sync_basin 的集成验证：
## 179E→182E 的 W 风暴跨 180 后 basin 变 C，但编号仍 01W（ATCF：跨区不换号）、名字不变。
func _test_basin_crossing_inside_step_storm() -> void:
	print("TEST basin crossing inside _step_storm")
	_setup_seeded_path_env()
	var gr: Node = await _new_game()
	var sim = gr.sim
	var a := Const.world_from_uv(Const.uv_from_lonlat(179.0, 15.0))
	var b := Const.world_from_uv(Const.uv_from_lonlat(182.0, 15.0))
	# 只画 2 点（1 段 = 6h）：约 1/3 段就跨 180E，40 子步内能测到
	var pts := PackedVector2Array([a, b])
	_ok(sim.deploy_manual_storm(pts), "deploy cross-180 path")
	var s: Storm = sim.storms[0]
	s.wind_kt = 40.0
	var fin: Array[Storm] = []
	var name_before := ""
	var w_number := ""
	var crossed := false
	for i in 40:
		sim._step_storm(s, Const.SIM_SUBSTEP_DAYS, fin)
		if w_number == "" and s.storm_number > 0:
			w_number = s.number_text()
			name_before = s.storm_name
		if s.basin == "C":
			crossed = true
			_ok(s.name_committed and s.storm_name == name_before, "name kept after crossing W→C inside _step_storm")
			_ok(s.number_text() == w_number and s.number_text().ends_with("W"),
				"number stays 01W after crossing inside _step_storm (got %s)" % s.number_text())
			_ok(w_number.ends_with("W"), "had W number before crossing (%s)" % w_number)
			break
	_ok(crossed, "storm actually crossed 180E during _step_storm loop")
	await _free_game(gr)


func _test_clock_frame_invariance() -> void:
	print("TEST 30/60/100/144Hz invariance")
	var target_days := 1.0
	var target_steps := int(round(target_days / Const.SIM_SUBSTEP_DAYS))
	var states: Dictionary = {}
	for hz in [30, 60, 100, 144]:
		_setup_seeded_path_env()
		var gr: Node = await _new_game()
		var s: Storm = _deploy_controlled(gr)
		var total_frames: int = int(round(target_days * SimClock.seconds_per_day() * float(hz)))
		var delta: float = 1.0 / float(hz)
		for i in total_frames:
			gr.sim._physics_process(delta)
		states[hz] = _state_of(gr, s)
		_ok(int(states[hz]["substeps"]) == target_steps, "Hz=%d substeps exactly %d (got %d)" % [hz, target_steps, int(states[hz]["substeps"])])
		await _free_game(gr)
	var base: Dictionary = states[30]
	for hz in [60, 100, 144]:
		_compare_state(base, states[hz], "Hz=%d vs 30" % hz)
	# seconds_per_day 只改真实时间换算：2 秒/天 + 60Hz + 2 秒 = 同样 1 模拟日 → 同状态
	Const.SECONDS_PER_DAY = 2.0
	_setup_seeded_path_env()
	var gr2: Node = await _new_game()
	var s2: Storm = _deploy_controlled(gr2)
	for i in int(round(target_days * SimClock.seconds_per_day() * 60.0)):  # 120 frames *1/60 =2s
		gr2.sim._physics_process(1.0 / 60.0)
	var st2: Dictionary = _state_of(gr2, s2)
	_ok(int(st2["substeps"]) == target_steps, "seconds_per_day=2 @60Hz gives same %d substeps (got %d)" % [target_steps, int(st2["substeps"])])
	_compare_state(base, st2, "seconds_per_day=2 vs 4 (same 1 sim day)")
	await _free_game(gr2)
	Const.SECONDS_PER_DAY = 4.0


func _state_of(gr: Node, s: Storm) -> Dictionary:
	return {
		"substeps": gr.sim._sim_substeps_total,
		"wind": s.wind_kt,
		"lat": s.latitude,
		"lon": s.actual_lonlat().x,
		"sst": s.sst_here,
		"shear": s.shear,
		"ace": s.ace,
		"storm_intensity_rng": s.intensity_rng.state,
		"storm_transition_rng": s.transition_rng.state,
		"storm_erc_rng": s.erc_rng.state,
		"organize_rng": s.organize_rng.state,
		"organize": s.organize,
		"organize_rate_per_day": s.organize_rate_per_day,
		"env_noise_rng": gr.sim.streams.env_noise_rng.state,
		"merge_rng": gr.sim.streams.merge_rng.state,
		"spawn_rng": gr.sim.streams.spawn_rng.state,
		"total_days": SimClock.total_days,
		"day_accum": SimClock._day_accumulator,
		"sst_sum": _sst_sum(gr.field),
		"segment": s.segment,
		"seg_progress": s.segment_progress,
		"storm_number": s.storm_number,
		"name_committed": s.name_committed,
		"name_cursor": Game.name_cursor,
	}


func _compare_state(a: Dictionary, b: Dictionary, tag: String) -> void:
	_ok(int(a["substeps"]) == int(b["substeps"]), tag + " substeps equal")
	_ok(int(a["total_days"]) == int(b["total_days"]), tag + " total_days equal")
	for k in ["wind", "lat", "lon", "sst", "shear", "ace", "day_accum", "sst_sum", "seg_progress"]:
		_close(float(a[k]), float(b[k]), 1e-8, tag + " " + str(k))
	for k in ["storm_intensity_rng", "storm_transition_rng", "storm_erc_rng", "organize_rng", "env_noise_rng",
			"merge_rng", "spawn_rng", "segment", "storm_number", "name_cursor"]:
		_ok(str(a[k]) == str(b[k]), tag + " %s equal (got %s vs %s)" % [k, str(a[k]), str(b[k])])
	_close(float(a["organize"]), float(b["organize"]), 1e-9, tag + " organize")
	_close(float(a["organize_rate_per_day"]), float(b["organize_rate_per_day"]), 1e-9, tag + " organize_rate_per_day")
	_ok(bool(a["name_committed"]) == bool(b["name_committed"]), tag + " name_committed equal")


func _test_seconds_per_day_and_pause() -> void:
	print("TEST pause clears debt")
	var gr: Node = await _new_game()
	gr.sim.paused = false
	gr.sim._physics_process(1.0 / 30.0)
	var before: int = gr.sim._sim_substeps_total
	gr.sim.paused = true
	SimClock.pause()
	gr.sim._physics_process(5.0)
	_ok(gr.sim._sim_substeps_total == before, "paused frame doesn't advance substeps")
	_close(gr.sim._sim_time_debt_days, 0.0, 0.0, "paused frame clears debt")
	gr.sim.paused = false
	SimClock.resume()
	gr.sim._physics_process(0.0001 / 4.0)
	_ok(gr.sim._sim_substeps_total == before, "resume small frame doesn't catch up cleared debt")
	await _free_game(gr)


func _test_dropframe_debt() -> void:
	print("TEST drop-frame → slow down")
	_setup_seeded_path_env()
	var gr: Node = await _new_game()
	var s: Storm = _deploy_controlled(gr)
	gr.sim._physics_process(1.0)  # 正常速度 1s = 0.25 天 = 30 步，但一帧上限 8 步
	_ok(gr.sim._sim_substeps_total == gr.sim.MAX_SUBSTEPS_PER_FRAME, "huge frame capped at %d substeps (got %d)" % [gr.sim.MAX_SUBSTEPS_PER_FRAME, gr.sim._sim_substeps_total])
	_ok(gr.sim._sim_time_debt_days < Const.SIM_SUBSTEP_DAYS + 1e-12, "excess debt dropped, debt < one substep")
	_ok(s.elapsed_days <= 8.0 * Const.SIM_SUBSTEP_DAYS + 1e-9, "huge frame did NOT integrate a large dt")
	await _free_game(gr)


func _test_30hz_legacy_path() -> void:
	print("TEST 30Hz legacy path baseline")
	# stage2a：该基线是 stage1 模型（organize 关 + 旧切变系数 1.5）的整段回放
	var prev_organize_enabled: bool = Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	_setup_seeded_path_env()
	var gr: Node = await _new_game()
	var s: Storm = _deploy_controlled(gr)
	for t in range(1, 1001):
		gr.sim._physics_process(DT30)
		if BASE_PATH_CHECKS.has(t):
			var b: Dictionary = BASE_PATH_CHECKS[t]
			_close(s.wind_kt, float(b["wind"]), 0.0005, "30Hz baseline wind @t%d" % t)
			_close(s.actual_lonlat().y, float(b["lat"]), 0.00002, "30Hz baseline lat @t%d" % t)
			_close(s.actual_lonlat().x, float(b["lon"]), 0.00002, "30Hz baseline lon @t%d" % t)
			_close(s.sst_here, float(b["sst"]), 0.0001, "30Hz baseline sst_here @t%d" % t)
			_close(s.shear, float(b["shear"]), 0.0001, "30Hz baseline shear @t%d" % t)
	_close(_sst_sum(gr.field), BASE_SST_SUM, 0.01, "30Hz baseline sst_sum")
	var dwell_days_sum := 0.0
	for v in gr.field.dwell_days:
		dwell_days_sum += v
	_close(dwell_days_sum * 120.0, BASE_DWELL_TICKS_SUM, 0.05, "30Hz baseline dwell (days×120 vs old ticks)")
	await _free_game(gr)
	Const.ORGANIZE_ENABLED = prev_organize_enabled


# ============================ ③ cooling ============================

func _test_cooling() -> void:
	print("TEST cooling")
	_ok(absf(Const.COOLING_APPLY_INTERVAL_DAYS - 0.125) < 1e-12, "COOLING_APPLY_INTERVAL_DAYS=0.125")
	var gr: Node = await _new_game()
	var field = gr.field
	var sim = gr.sim
	field.reset_sst()
	# 找两个不同的非陆、暖水（sst_base>25℃）格；冷水坑只在 >20℃ 时降温
	var c1 := -1
	var c2 := -1
	for i in Const.CELL_COUNT:
		if field.land_mask[i] == 0 and field.sst_base[i] > 25.0:
			if c1 < 0:
				c1 = i
			elif i != c1:
				c2 = i
				break
	_ok(c1 >= 0 and c2 >= 0, "found two warm ocean cells")
	var key1 := c1 + 1
	var key2 := c2 + 1

	# 1) 只有非热带风暴（不进入 touches）→ 全图不冷却、sst 保持 base
	field.reset_sst()
	sim._cool_touches.clear()
	var ex: Storm = _new_storm_case(100.0, 29.0, 10.0, 40.0, 2, false, 0, 0.0)
	sim._record_cooling_touch(key1, ex)
	sim._record_cooling_touch(key1, _new_storm_case(100.0, 29.0, 10.0, 40.0, 1, false, 0, 0.0))
	sim._record_cooling_touch(key1, _new_storm_case(100.0, 29.0, 10.0, 40.0, 3, false, 0, 0.0))
	_ok(sim._cool_touches.is_empty(), "non-tropical storms never touch cooling")
	for i in 1200:  # 10 模拟日
		field.update_cooling(sim._cool_touches, Const.SIM_SUBSTEP_DAYS)
	var any_cooled := false
	for i in Const.CELL_COUNT:
		if field.sst[i] < field.sst_base[i] - 1e-6:
			any_cooled = true
	_ok(not any_cooled, "non-tropical / no storms: no global cooling")
	var dwell_nonzero := false
	for i in Const.CELL_COUNT:
		if field.dwell_days[i] > 0.0:
			dwell_nonzero = true
	_ok(not dwell_nonzero, "non-tropical / no storms: dwell stays 0")
	# 2) 单台：touched 格 dwell 累计、阈值→降温；离开 → dwell归零 + 恢复封顶
	field.reset_sst()
	var touch := {key1: 100.0}
	var before_sst: float = field.sst[c1]
	for i in 1200:
		field.update_cooling(touch, Const.SIM_SUBSTEP_DAYS)
	_ok(field.sst[c1] < before_sst - 0.01, "touched tropical cell cools")
	_ok(field.dwell_days[c1] > 0.0, "touched cell accumulates dwell_days")
	_close(field.sst[c2], field.sst_base[c2], 1e-7, "untouched cell remains base")
	# 3) A/B 顺序无关 + 远处 B 不清 A 的 dwell
	field.reset_sst()
	var t_a := {key1: 100.0}
	var t_b := {key2: 60.0}
	var t_ab := {key1: 100.0, key2: 60.0}
	var t_ba := {key2: 60.0, key1: 100.0}
	for i in 700:
		field.update_cooling(t_a, Const.SIM_SUBSTEP_DAYS)
	var a_only_sst: float = field.sst[c1]
	var a_only_dwell: float = field.dwell_days[c1]
	field.reset_sst()
	for i in 700:
		field.update_cooling(t_ab, Const.SIM_SUBSTEP_DAYS)
	_close(field.sst[c1], a_only_sst, 1e-7, "B in other cell doesn't change A cooling")
	_close(field.dwell_days[c1], a_only_dwell, 1e-7, "B doesn't reset A dwell")
	var ab_sst: Array = []
	var ab_dwell: Array = []
	for i in Const.CELL_COUNT:
		ab_sst.append(field.sst[i])
		ab_dwell.append(field.dwell_days[i])
	field.reset_sst()
	for i in 700:
		field.update_cooling(t_ba, Const.SIM_SUBSTEP_DAYS)
	var same := true
	for i in Const.CELL_COUNT:
		if absf(field.sst[i] - float(ab_sst[i])) > 1e-7 or absf(field.dwell_days[i] - float(ab_dwell[i])) > 1e-7:
			same = false
			break
	_ok(same, "storm array/dict order independent (A,B vs B,A)")

	# 4) 冷却强度取格内最大 wind_kt（_record_cooling_touch）
	sim._cool_touches.clear()
	var s60: Storm = _new_storm_case(60.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	var s100: Storm = _new_storm_case(100.0, 29.0, 10.0, 15.0, 0, false, 0, 0.0)
	sim._record_cooling_touch(key1, s60)
	sim._record_cooling_touch(key1, s100)
	_close(float(sim._cool_touches[key1]), 100.0, 0.0, "cell cooling takes max wind_kt")
	# 5) 恢复按模拟时间：15 子步才 +0.05、封顶 base
	field.reset_sst()
	field.sst[c1] = field.sst_base[c1] - 0.30
	for i in 14:
		field.update_cooling({}, Const.SIM_SUBSTEP_DAYS)
	_close(field.sst[c1], field.sst_base[c1] - 0.30, 1e-6, "recovery not before 15 substeps")
	for i in 1:
		field.update_cooling({}, Const.SIM_SUBSTEP_DAYS)
	_close(field.sst[c1], field.sst_base[c1] - 0.25, 1e-5, "recovery +0.05 after 15 substeps")
	for i in 3000:
		field.update_cooling({}, Const.SIM_SUBSTEP_DAYS)
	_close(field.sst[c1], field.sst_base[c1], 1e-6, "recovery caps at sst_base")
	_ok(field.sst[c1] <= field.sst_base[c1] + 1e-6, "recovery never overshoots base")
	_close(field.dwell_days[c1], 0.0, 0.0, "untouched dwell reset 0")
	# 6) 无风暴也走恢复（不要求任何 storm）：上面已用空 dict 验证；另看 dwell 需求换算
	_close(OceanField.dwell_required_days(100.0), roundf(Const.COOLING_DWELL_NUMERATOR / 100.0) / 120.0, 1e-12, "dwell_required_days = ticks/120")
	await _free_game(gr)


# ============================ ⑥ parse / config ============================

func _test_resourcepacks_empty() -> void:
	print("TEST ResourcePacks.parse_options_text")
	var r0: Array = ResourcePacks.parse_options_text("")
	_ok(r0.is_empty(), "parse_options_text(\"\") returns []")
	_ok(ResourcePacks.parse_options_text("   \n\t").is_empty(), "whitespace returns []")
	var r1: Array = ResourcePacks.parse_options_text('{"options":[{"title":"A","objects":["x","y"],"default":false}]}')
	_ok(r1.size() == 1 and str(r1[0].get("title", "")) == "A", "normal options JSON still works")


func _test_config_single_source_and_cleanup() -> void:
	print("TEST config single source / cleanup")
	var cfg := ConfigFile.new()
	var err := cfg.load("res://config/simulation.cfg")
	_ok(err == OK, "load simulation.cfg")
	_ok(not cfg.has_section_key("ocean", "land_decay_tau_plain"), "no stale [ocean] tau plain")
	_ok(not cfg.has_section_key("ocean", "land_decay_tau_mountain"), "no stale [ocean] tau mountain")
	_ok(not cfg.has_section_key("ocean", "land_decay_tau_mountain2500"), "no stale [ocean] tau mountain2500")
	_ok(absf(float(cfg.get_value("physics", "land_decay_tau_plain", -1.0)) - 18.0) < 1e-9, "cfg tau plain=18")
	_ok(absf(float(cfg.get_value("physics", "land_decay_tau_mountain", -1.0)) - 16.0) < 1e-9, "cfg tau mountain=16")
	_ok(absf(float(cfg.get_value("physics", "land_decay_tau_mountain2500", -1.0)) - 9.0) < 1e-9, "cfg tau mountain2500=9")
	_ok(absf(Const.LAND_DECAY_TAU_PLAIN - 18.0) < 1e-9 and absf(Const.LAND_DECAY_TAU_MOUNTAIN - 16.0) < 1e-9 and absf(Const.LAND_DECAY_TAU_MOUNTAIN2500 - 9.0) < 1e-9, "code defaults match effective cfg taus")
	_ok(absf(Const.LAND_DECAY_BG_KT - 0.0) < 1e-9, "land decay bg=0")
	_ok(absf(Const.SHELF_EXCESS_PULL - 0.004) < 1e-9, "shelf excess pull .004")
	var dcfg := ConfigFile.new()
	var derr := dcfg.load("res://config/simulation_defaults.cfg")
	_ok(derr == OK, "load simulation_defaults.cfg")
	_ok(FileAccess.get_file_as_string("res://config/simulation.cfg") == FileAccess.get_file_as_string("res://config/simulation_defaults.cfg"),
		"simulation.cfg and simulation_defaults.cfg stay identical")
	_ok(not dcfg.has_section_key("ocean", "land_decay_tau_plain"), "defaults: no stale [ocean] tau")
	_ok(not FileAccess.file_exists("res://debug.log"), "debug.log removed from project")
	var gi := FileAccess.get_file_as_string("res://.gitignore")
	_ok(gi.find("debug.log") >= 0, ".gitignore includes debug.log")
	_ok(gi.find("tests/headless") >= 0, ".gitignore explicitly allows tests/headless")


func _write_text_file_abs(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(text)
	f.close()


## 2026-12-27：config 覆盖路径统一（Constants 与 GameConfig 共用 SimConfigPaths）：
##   exe/config/simulation.cfg（首选）→ exe/simulation.cfg（旧版兼容）→ 打包内置；逐键覆盖、各段生效。
func _test_config_override_paths() -> void:
	print("TEST config override paths (external > legacy > builtin)")
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	var root := base_dir.path_join("config_path_tests_%d" % int(Time.get_unix_time_from_system()))
	var ext_path := root.path_join("config").path_join("simulation.cfg")
	var leg_path := root.path_join("simulation.cfg")
	DirAccess.make_dir_recursive_absolute(root.path_join("config"))
	if FileAccess.file_exists(ext_path):
		DirAccess.remove_absolute(ext_path)
	if FileAccess.file_exists(leg_path):
		DirAccess.remove_absolute(leg_path)
	var orig_override: String = SimConfigPathsClass.exe_dir_override
	SimConfigPathsClass.exe_dir_override = root

	# (a) 无外部文件 → 用打包内置
	_ok(SimConfigPathsClass.primary_path() == SimConfigPathsClass.BUILTIN_PATH, "no external files → primary path is builtin")
	_ok(SimConfigPathsClass.merged_overrides().get_sections().is_empty(), "no external files → no override layer")
	Const._load_sim_config()
	GameConfig.reload()
	_ok(absf(Const.SECONDS_PER_DAY - 4.0) < 1e-9 and absf(Const.LAND_SST - 10.0) < 1e-9,
		"no external: builtin values used (seconds_per_day=4, land_sst=10)")
	_ok(str(Const.sim_config_source) == SimConfigPathsClass.BUILTIN_PATH, "no external: Const source = builtin")
	_ok(str(GameConfig.load_source) == SimConfigPathsClass.BUILTIN_PATH, "no external: GameConfig source = builtin")
	_ok(absf(GameConfig.f("fujiwhara", "k", -1.0) - 50.0) < 1e-9 and absf(GameConfig.f("merge", "hours", -1.0) - 6.0) < 1e-9,
		"no external: builtin fuji/merge values used")

	# (b) 只有旧版 exe 根目录 simulation.cfg → 兼容回退生效（未覆盖的键回退内置）
	_write_text_file_abs(leg_path, "[timing]\nseconds_per_day=5.0\nseconds_per_day_idle=0.75\n[fujiwhara]\nk=44.0\n[merge]\nhours=5.0\n[physics]\nsst_effect_ramp_high=28.5\n")
	_ok(SimConfigPathsClass.primary_path() == SimConfigPathsClass.legacy_path(), "legacy only → primary path is legacy exe-root file")
	Const._load_sim_config()
	GameConfig.reload()
	_ok(absf(Const.SECONDS_PER_DAY - 5.0) < 1e-9 and absf(Const.SECONDS_PER_DAY_IDLE - 0.75) < 1e-9, "legacy [timing] applied")
	_ok(absf(Const.LAND_SST - 10.0) < 1e-9 and absf(Const.SST_EFFECT_BASE - 26.5) < 1e-9,
		"legacy file: non-overridden [ocean]/[physics] fall back to builtin (10 / 26.5)")
	_ok(absf(GameConfig.f("fujiwhara", "k", -1.0) - 44.0) < 1e-9 and absf(GameConfig.f("merge", "hours", -1.0) - 5.0) < 1e-9,
		"legacy [fujiwhara]/[merge] applied")
	_ok(str(Const.sim_config_source) == SimConfigPathsClass.legacy_path() and str(GameConfig.load_source) == SimConfigPathsClass.legacy_path(),
		"legacy only: both sources report legacy path")

	# (c) 旧版 + 外部都在 → 外部为准；外部缺的键回退旧版，再回退内置；各段都生效
	_write_text_file_abs(ext_path, "[timing]\nphysics_ticks_per_second=45\nseconds_per_day=6.0\n[ocean]\nland_sst=12.5\nshelf_excess_pull=0.003\n[physics]\nsst_effect_base=25.5\nland_decay_tau_plain=20.0\n[export]\ninitial_year=2\nmax_wind_kt=250\n[debug]\nallow_debug_cheats=true\n[organize]\nenabled=false\norganize_enabled=false\nshear_direct_kt_day_per_kt=1.1\n[fujiwhara]\nk=41.0\n[merge]\neject_prob=0.44\n")
	_ok(SimConfigPathsClass.primary_path() == SimConfigPathsClass.external_path(), "external + legacy → primary path is exe/config/simulation.cfg")
	Const._load_sim_config()
	GameConfig.reload()
	# [timing]
	_ok(Const.physics_ticks_per_second == 45 and absf(Const.SECONDS_PER_DAY - 6.0) < 1e-9, "external [timing] applied (fps=45, seconds_per_day=6)")
	_ok(absf(Const.SECONDS_PER_DAY_IDLE - 0.75) < 1e-9, "external lacks seconds_per_day_idle → legacy 0.75 fills in")
	# [ocean]
	_ok(absf(Const.LAND_SST - 12.5) < 1e-9 and absf(Const.SHELF_EXCESS_PULL - 0.003) < 1e-9,
		"external [ocean] applied (land_sst=12.5, shelf_excess_pull=0.003)")
	_ok(absf(Const.SHELF_CAP_100 - 140.0) < 1e-9 and absf(Const.LAND_DECAY_BG_KT) < 1e-9,
		"external lacks shelf cap / land bg → builtin values stay")
	# [physics]
	_ok(absf(Const.SST_EFFECT_BASE - 25.5) < 1e-9 and absf(Const.LAND_DECAY_TAU_PLAIN - 20.0) < 1e-9,
		"external [physics] applied (sst_effect_base=25.5, tau_plain=20)")
	_ok(absf(Const.SST_EFFECT_RAMP_HIGH - 28.5) < 1e-9, "external lacks ramp_high → legacy 28.5 fills in (not builtin 29.5)")
	# [export] / [debug] / [organize]
	_ok(Const.EXPORT_INITIAL_YEAR == 2 and absf(Const.EXPORT_MAX_WIND_KT - 250.0) < 1e-9,
		"external [export] applied (initial_year=2, max_wind_kt=250)")
	_ok(Const.ALLOW_DEBUG_CHEATS, "external [debug] allow_debug_cheats=true applied")
	_ok(not Const.ORGANIZE_ENABLED and absf(Const.SHEAR_DIRECT_KT_DAY_PER_KT - 1.1) < 1e-9,
		"external [organize] applied (enabled=false, shear_direct=1.1)")
	# [fujiwhara] / [merge]（GameConfig）
	_ok(absf(GameConfig.f("fujiwhara", "k", -1.0) - 41.0) < 1e-9, "external [fujiwhara] k=41 overrides legacy 44")
	_ok(absf(GameConfig.f("merge", "hours", -1.0) - 5.0) < 1e-9, "external lacks [merge] hours → legacy 5.0 fills in")
	_ok(absf(GameConfig.f("merge", "eject_prob", -1.0) - 0.44) < 1e-9, "external [merge] eject_prob=0.44 applied")
	_ok(absf(GameConfig.f("merge", "collapse_dist_factor", -1.0) - 0.5) < 1e-9
		and absf(GameConfig.f("fujiwhara", "near_boost", -1.0) - 0.8) < 1e-9,
		"external/legacy lack other keys → builtin values stay")
	_ok(str(Const.sim_config_source) == SimConfigPathsClass.external_path() and str(GameConfig.load_source) == SimConfigPathsClass.external_path(),
		"both sources report exe/config/simulation.cfg")

	# (d) 部分覆盖文件里没有 [timing] 段也要按段生效（旧实现用 has_section("timing") 当总开关会漏掉）
	if FileAccess.file_exists(leg_path):
		DirAccess.remove_absolute(leg_path)
	_write_text_file_abs(ext_path, "[ocean]\nland_sst=11.5\n")
	Const._load_sim_config()
	GameConfig.reload()
	_ok(absf(Const.LAND_SST - 11.5) < 1e-9 and absf(Const.SECONDS_PER_DAY - 4.0) < 1e-9,
		"partial external (only [ocean], no [timing]): [ocean] applies, [timing] falls back to builtin")
	_ok(absf(GameConfig.f("fujiwhara", "k", -1.0) - 50.0) < 1e-9, "partial external: GameConfig falls back to builtin")

	# 恢复：清掉 override、重新加载内置，确认回到内置基线（不影响后续测试）
	SimConfigPathsClass.exe_dir_override = orig_override
	Const._load_sim_config()
	GameConfig.reload()
	_ok(absf(Const.SECONDS_PER_DAY - 4.0) < 1e-9 and absf(Const.LAND_SST - 10.0) < 1e-9
		and Const.ORGANIZE_ENABLED and not Const.ALLOW_DEBUG_CHEATS,
		"restored builtin values after override test")
	_ok(absf(GameConfig.f("fujiwhara", "k", -1.0) - 50.0) < 1e-9 and absf(GameConfig.f("merge", "hours", -1.0) - 6.0) < 1e-9,
		"restored builtin GameConfig values after override test")
	if FileAccess.file_exists(ext_path):
		DirAccess.remove_absolute(ext_path)
	if FileAccess.file_exists(leg_path):
		DirAccess.remove_absolute(leg_path)


## 在一个引擎帧里多次调用 _physics_process 的模拟（掉帧/异常调度）不应产生大 dt 或额外物理：
func _test_frame_rate_dispatch_with_repeating_ticks() -> void:
	print("TEST scheduling equivalence (extra empty frames)")
	_setup_seeded_path_env()
	var gr: Node = await _new_game()
	var s: Storm = _deploy_controlled(gr)
	# 正常 30Hz：1 秒=30 帧=30 子步
	for i in 30:
		gr.sim._physics_process(1.0 / 30.0)
	var ref: Dictionary = _state_of(gr, s)
	await _free_game(gr)
	# 高帧率下夹入几个零增量/小增量帧：同样的 1 秒总 Δ，总子步应仍为 30
	_setup_seeded_path_env()
	gr = await _new_game()
	s = _deploy_controlled(gr)
	for i in 144:
		gr.sim._physics_process(1.0 / 144.0)
	var st: Dictionary = _state_of(gr, s)
	_ok(int(st["substeps"]) == 30, "144Hz 1s → 30 substeps (got %d)" % int(st["substeps"]))
	_compare_state(ref, st, "144Hz 1s vs 30Hz 1s")
	await _free_game(gr)
