extends Node
## 1.3.1-beta.3 stage1：可复现性/种子/预设/快照/原子写/诊断 的 headless 回归。
## 运行：tools/test.ps1（会先跑 stage0 再跑本文件）；退出码 0=全过。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const SeedStreamsClass := preload("res://scripts/SeedStreams.gd")
const AtomicJsonClass := preload("res://scripts/AtomicJson.gd")
const ExperimentPresetClass := preload("res://scripts/ExperimentPreset.gd")
const TyphoonSimClass := preload("res://scripts/TyphoonSim.gd")
const DT30 := 1.0 / 30.0
const ANCHORS: Array = [[150.0, 10.0], [140.0, 13.0], [130.0, 17.0], [126.0, 22.0]]
const SEG_COUNTS: Array = [19, 14, 12]
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	# 临时目录：工程旁的 temp/（不碰真实 saves/；OS.get_temp_dir 在本机可能不可写）
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("stage1_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	print("STAGE1 START tmp=%s" % _tmp_dir)
	_test_seed_stream_math()
	await _test_seed_reproducibility()
	await _test_preset()
	await _test_snapshot_roundtrip()
	await _test_diagnostics()
	_test_atomic_json()
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	print("STAGE1 SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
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
	GameSettings.best_track_dir = _tmp_dir.path_join("besttrack")
	GameSettings.record_disturbances = false
	EnvFieldClass.reset_cache()


## 新建 GameRoot；不再动（重置）当前 GameSettings，调用方自己设好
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
	_ok(ok and gr.sim.storms.size() == 1, "test deploy path")
	return gr.sim.storms[0]


func _canon_snapshot(sim) -> String:
	var d: Dictionary = sim.create_snapshot()
	d["saved_at"] = 0
	if d.has("game"):
		(d["game"] as Dictionary)["session_saved_at"] = 0
	return JSON.stringify(d)


## 语义归一化：JSON 读回会把整数值变成 float（10 → 10.0）；比较时统一成 int
func _norm_json(v: Variant) -> Variant:
	if typeof(v) == TYPE_FLOAT and absf(float(v) - roundf(float(v))) < 1e-9 and absf(float(v)) < 1e15:
		return int(roundf(float(v)))
	if typeof(v) == TYPE_DICTIONARY:
		var o: Dictionary = {}
		for k in (v as Dictionary).keys():
			o[k] = _norm_json(v[k])
		return o
	if typeof(v) == TYPE_ARRAY:
		var arr: Array = []
		for x in (v as Array):
			arr.append(_norm_json(x))
		return arr
	return v


func _mk_storm(wind: float, sst: float, shear: float, lat: float, phase: int = 0, land: bool = false) -> Storm:
	var s: Storm = Storm.new(PackedVector2Array([Vector2(600, 500), Vector2(610, 500)]), 1, 1)
	s.wind_kt = wind
	s.sst_here = sst
	s.shear = shear
	s.shear_display = shear
	s.latitude = lat
	s.northern = true
	s.phase = phase as Storm.Phase
	s.landfall = land
	s.mountain = false
	s.category = Const.category_from_wind(wind)
	s.peak_category = s.category
	return s


# ============================ seed streams ============================

func _test_seed_stream_math() -> void:
	print("TEST seed streams")
	var a := SeedStreamsClass.new()
	a.configure(123456)
	var b := SeedStreamsClass.new()
	b.configure(123456)
	_ok(a.env_noise_rng.seed == b.env_noise_rng.seed and a.merge_rng.seed == b.merge_rng.seed \
		and a.spawn_rng.seed == b.spawn_rng.seed, "same master → same derived seeds")
	_ok(SeedStreamsClass.derive(123456, "merge") == SeedStreamsClass.derive(123456, "merge"), "derive deterministic")
	_ok(SeedStreamsClass.derive(123456, "merge") != SeedStreamsClass.derive(123456, "spawn"), "tags independent")
	_ok(SeedStreamsClass.derive(123456, "merge") != SeedStreamsClass.derive(123457, "merge"), "master changes stream")
	# 消耗 merge 不改变其它流状态
	var env_before: int = a.env_noise_rng.state
	var spawn_before: int = a.spawn_rng.state
	for i in 10:
		a.merge_rng.randf()
	_ok(a.env_noise_rng.state == env_before and a.spawn_rng.state == spawn_before, "drawing merge doesn't shift env/spawn")
	# 每风暴子流：派生一致；只动 intensity 不影响 transition/erc
	var s1 := Storm.new(PackedVector2Array([Vector2(10, 10), Vector2(20, 10)]), 90, 98765)
	var s2 := Storm.new(PackedVector2Array([Vector2(10, 10), Vector2(20, 10)]), 90, 98765)
	_ok(s1.intensity_rng.seed == s2.intensity_rng.seed and s1.transition_rng.seed == s2.transition_rng.seed \
		and s1.erc_rng.seed == s2.erc_rng.seed, "storm substream seeds deterministic")
	var ts: int = s1.transition_rng.state
	var es: int = s1.erc_rng.state
	for i in 5:
		s1.intensity_rng.randf()
	_ok(s1.transition_rng.state == ts and s1.erc_rng.state == es, "storm intensity draw doesn't shift transition/erc")
	# dict/state 往返：64 位以字符串存（先推进若干，确保 state 不是初始态）
	for i in 7:
		a.env_noise_rng.randfn(0.0, 1.0)
		a.merge_rng.randf()
		a.spawn_rng.randi()
	var dict: Dictionary = a.to_dict()
	var c := SeedStreamsClass.new()
	_ok(c.from_dict(dict), "SeedStreams.from_dict ok")
	_ok(typeof(dict["env_noise_rng"]["state"]) == TYPE_STRING, "RNG state serialized as string")
	for i in 3:
		_ok(c.env_noise_rng.randfn(0.0, 1.0) == a.env_noise_rng.randfn(0.0, 1.0), "restored env rng same stream")
		_ok(c.merge_rng.randf() == a.merge_rng.randf() and c.spawn_rng.randi() == a.spawn_rng.randi(), "restored merge/spawn same")


# ============================ reproducibility ============================

func _run_seed_path(master: String, steps: int) -> Dictionary:
	var gr: Node = await _new_game(master)
	var s: Storm = _deploy_path(gr)
	var storm_seed: int = s.seed
	for i in steps:
		gr.sim._physics_process(DT30)
	var canon: String = _canon_snapshot(gr.sim)
	var out := {"canon": canon, "wind": s.wind_kt, "seed": storm_seed, "master": gr.sim.master_seed}
	await _free_game(gr)
	return out


func _test_seed_reproducibility() -> void:
	print("TEST seed reproducibility")
	var a: Dictionary = await _run_seed_path("1101", 400)
	var b: Dictionary = await _run_seed_path("1101", 400)
	_ok(a["canon"] == b["canon"], "same master seed + same initial path → identical full snapshot after 400 ticks")
	_close(float(a["wind"]), float(b["wind"]), 0.0, "same seed → same wind")
	_ok(int(a["seed"]) == int(b["seed"]), "same master → same storm.seed")
	var c: Dictionary = await _run_seed_path("1102", 400)
	_ok(c["canon"] != a["canon"], "different master → different trajectory")
	_ok(int(c["seed"]) != int(a["seed"]), "different master → different storm.seed")
	# 实际 seed 写进记录：造一条 StormRecord 检查 to_dict 的 seed/master
	Game.master_seed = 1101
	Game.begin_session()
	var s: Storm = _mk_storm(40.0, 29.0, 10.0, 15.0)
	s.seed = 123456789
	var rec: Game.StormRecord = s.to_record()
	_ok(str(rec.to_dict().get("seed", "")) == "123456789", "StormRecord.to_dict carries seed string")
	var rec2 := Game.StormRecord.new()
	rec2.from_dict(rec.to_dict())
	_ok(rec2.seed == 123456789 and rec2.rules_version == rec.rules_version, "StormRecord.from_dict roundtrip seed/rules")


# ============================ presets ============================

func _test_preset() -> void:
	print("TEST experiment preset")
	_reset_base_settings("777")
	GameSettings.mean_sst = 1.5
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 10
	GameSettings.start_month = 10
	GameSettings.start_day = 1
	var a: Node = await _spawn_game()
	var s: Storm = _deploy_path(a)
	# _session_start 在 _ready 时记录；这里把 start 确认为 10/1（_spawn_game 用了 GameSettings.start）
	var data: Dictionary = ExperimentPresetClass.capture(a.sim)
	_ok(bool(ExperimentPresetClass.validate(data).get("ok", false)), "captured preset validates")
	_ok(str(data.get("rules_version", "")) == Const.RULES_VERSION, "preset carries rules_version")
	_ok(str(data.get("seed", "")) == "777", "preset carries seed string")
	_ok(int((data.get("paths", []) as Array).size()) == 1, "preset carries one manual path")
	_ok(int((data.get("start", {}) as Dictionary).get("month", 0)) == 10, "preset carries start date")
	# 文件导出/导入往返（使用临时目录，不碰真实 saves/）
	var p := _tmp_dir.path_join("preset.json")
	var er := ExperimentPresetClass.export_file(p, a.sim)
	_ok(bool(er.get("ok", false)), "preset export_file ok: " + str(er.get("error", "")))
	var ir := ExperimentPresetClass.import_file(p)
	_ok(bool(ir.get("ok", false)), "preset import_file ok: " + str(ir.get("error", "")))
	var d_round_a: Dictionary = data.duplicate(true)
	d_round_a.erase("created_at")
	var d_round_b: Dictionary = (ir.get("data", {}) as Dictionary).duplicate(true)
	d_round_b.erase("created_at")
	_ok(JSON.stringify(_norm_json(d_round_b)) == JSON.stringify(_norm_json(d_round_a)),
		"preset export/import roundtrip equal (semantic, ignoring created_at)")
	# 校验拒绝
	for case in ["version", "rules", "range", "mode", "path"]:
		var bad: Dictionary = data.duplicate(true)
		match case:
			"version":
				bad["format_version"] = 99
			"rules":
				bad["rules_version"] = "0.0-old"
			"range":
				bad["mean_sst"] = 999.0
			"mode":
				bad["mode"] = "triple"
			"path":
				((bad["paths"] as Array)[0] as Array)[0] = [9999.0, 9999.0]
		_ok(not bool(ExperimentPresetClass.validate(bad).get("ok", false)), "preset rejects bad %s" % case)
	# 导入到全新局：按预设设置 + 新局自动投放路径；随后与原生 A 同种子跑 120 子步一致
	ExperimentPresetClass.apply_settings(data, false)
	Game.mode = Game.mode
	Game.multi_mode = str(data.get("mode", "single")) == "multi"
	Game.auto_mode = bool(data.get("auto", false))
	Game.season_mode = bool(data.get("season", false))
	var b: Node = await _spawn_game()
	await _frames(2)  # 让 call_deferred 的 _deploy_pending_preset_paths 执行
	_ok(b.sim.storms.size() == 1, "imported preset auto-deploys path (got %d storms)" % b.sim.storms.size())
	if b.sim.storms.size() == 1:
		var sb: Storm = b.sim.storms[0]
		_ok(sb.waypoints.size() == s.waypoints.size(), "imported path same waypoint count")
		_ok(int(sb.seed) == int(s.seed), "imported game uses same master/storm seed")
		_ok(SimClock.date_text() == "10 月 1 日", "imported preset applies start date (got %s)" % SimClock.date_text())
		_close(GameSettings.mean_sst, 1.5, 1e-12, "imported preset applies mean_sst")
		_ok(GameSettings.pause_timeline and GameSettings.season_fixed_month == 10, "imported preset applies fixed season")
		# A/B 都还在“刚投放、未推进”的初始状态：整份快照逐状态一致
		var ca := _canon_snapshot(a.sim)
		var cb := _canon_snapshot(b.sim)
		if ca != cb:
			var fa := FileAccess.open(_tmp_dir.path_join("preset_a_snap.json"), FileAccess.WRITE)
			fa.store_string(ca); fa.close()
			var fb := FileAccess.open(_tmp_dir.path_join("preset_b_snap.json"), FileAccess.WRITE)
			fb.store_string(cb); fb.close()
			print("PRESETDIFF dir=%s" % _tmp_dir)
		_ok(ca == cb, "fresh preset-import game equals original initial state")
	await _free_game(b)
	await _free_game(a)
	# 坏/截断 JSON 的 import 报错（不崩）
	var bad_path := _tmp_dir.path_join("preset_bad.json")
	var f := FileAccess.open(bad_path, FileAccess.WRITE)
	f.store_string("{ \"format\": \"typhoon-preset\", ")
	f.close()
	_ok(not bool(ExperimentPresetClass.import_file(bad_path).get("ok", false)), "truncated preset JSON rejected")
	# 还原基线设置给后续测试
	_reset_base_settings("1101")


# ============================ snapshot ============================

func _test_snapshot_roundtrip() -> void:
	print("TEST snapshot roundtrip")
	_reset_base_settings("555")
	GameSettings.best_track_enabled = true
	var a: Node = await _new_game("555")
	GameSettings.best_track_enabled = true   # _new_game 会设 false；快照测试打开 active best_track
	# best_track.recording 已在 _ready 同步；直接开记录：重新同步需走 _sync_best_track_state
	a.sim._sync_best_track_state()
	var sa: Storm = _deploy_path(a)
	for i in 420:
		a.sim._physics_process(DT30)
	var snap: Dictionary = a.sim.create_snapshot()
	_ok(bool(TyphoonSimClass.validate_snapshot(snap).get("ok", false)), "created snapshot validates")
	_close(float(snap["clock"]["day_accumulator"]), SimClock._day_accumulator, 1e-12, "snapshot has fractional day")
	_ok((snap["storms"] as Array).size() == 1, "snapshot has one storm")
	_ok(int(snap.get("format_version", 0)) == 2, "new snapshot format_version = 2 (beta.5)")
	var sd0: Dictionary = snap["storms"][0]
	_ok(sd0.has("wrong_hemi_days") and sd0.has("wrong_hemi_penalty_applied"), "v2 storm carries wrong_hemi fields")
	_ok(sd0.has("id_basin") and typeof(sd0["id_basin"]) == TYPE_STRING, "v2 storm carries id_basin (ATCF)")
	_ok((snap["storms"][0] as Dictionary).has("seed") and typeof((snap["storms"][0] as Dictionary)["seed"]) == TYPE_STRING, "snapshot storm seed string")
	_ok(typeof(snap["master_seed"]) == TYPE_STRING and str(snap["master_seed"]) == "555", "snapshot master seed")
	_ok((snap["best_track"] as Dictionary).has("active") and ((snap["best_track"]["active"] as Array).size()) == 1, "snapshot stores best_track active")
	# 原子文件保存 / 读取
	var spath := _tmp_dir.path_join("snapshot.json")
	var wr: Dictionary = a.sim.save_snapshot_file(spath)
	_ok(bool(wr.get("ok", false)), "snapshot save ok: " + str(wr.get("error", "")))
	var rr := TyphoonSimClass.read_snapshot_file(spath)
	_ok(bool(rr.get("ok", false)), "snapshot read ok: " + str(rr.get("error", "")))
	_ok(JSON.stringify(rr.get("data", {})) == JSON.stringify(snap) or bool(TyphoonSimClass.validate_snapshot(rr.get("data", {})).get("ok", false)), "snapshot file parses & validates")
	# 同状态再保存一次 → 产生 .bak（保存当前快照）；然后只让原局 A 推进 120 子步
	var wr2: Dictionary = a.sim.save_snapshot_file(spath)
	_ok(bool(wr2.get("ok", false)), "second snapshot save (makes .bak) ok")
	_ok(FileAccess.file_exists(spath + ".bak"), ".bak created on overwrite")
	var bak_before := FileAccess.get_file_as_string(spath + ".bak")
	for i in 120:
		a.sim._physics_process(DT30)
	var a_after: String = _canon_snapshot(a.sim)
	await _free_game(a)
	# 新 GameRoot 上应用 snapshot；先比初始状态，再推进同样 120 子步比对。
	# ⚠ SimClock/Game/EnvField 都是单例：两个 sim 不能同时存在（否则互抢时钟/噪声静态变量）。
	var c: Node = await _spawn_game()
	var resc: Dictionary = c.sim.apply_snapshot(snap)
	_ok(bool(resc.get("ok", false)), "apply_snapshot to second fresh sim ok: " + str(resc.get("error", "")))
	var snap_canon: Dictionary = snap.duplicate(true)
	snap_canon["saved_at"] = 0
	(snap_canon["game"] as Dictionary)["session_saved_at"] = 0
	_ok(JSON.stringify(snap_canon) == _canon_snapshot(c.sim), "snapshot roundtrip: create_snapshot after apply == original snapshot")
	_ok(c.sim.storms.size() == 1 and c.sim.storms[0].wind_kt == float((snap["storms"][0] as Dictionary)["wind_kt"]), "restored storm wind equal")
	for i in 120:
		c.sim._physics_process(DT30)
	var c_after: String = _canon_snapshot(c.sim)
	if c_after != a_after:
		var fca := FileAccess.open(_tmp_dir.path_join("cont_a.json"), FileAccess.WRITE)
		fca.store_string(a_after); fca.close()
		var fcb := FileAccess.open(_tmp_dir.path_join("cont_c.json"), FileAccess.WRITE)
		fcb.store_string(c_after); fcb.close()
		print("CONTSNAPDIFF dir=%s" % _tmp_dir)
	_ok(c_after == a_after, "continue 120 ticks: loaded sim == original sim")
	# 坏档（beta.4 BUG6）：主档损坏 → 读 .bak 并把 .bak 复制回主档（原 .bak 保留）+「加载备用档」
	var f := FileAccess.open(spath, FileAccess.WRITE)
	f.store_string("{ truncat")
	f.close()
	var rec := TyphoonSimClass.read_snapshot_file(spath)
	_ok(bool(rec.get("ok", false)) and bool(rec.get("from_backup", false)) and bool(rec.get("repaired", false)), "corrupt main → read from .bak and repaired=true")
	_ok(str(rec.get("error", "")).contains("加载备用档"), "backup load warning says 加载备用档")
	_ok(FileAccess.file_exists(spath + ".bak") and FileAccess.get_file_as_string(spath + ".bak") == bak_before, ".bak preserved after corrupt main")
	_ok(FileAccess.get_file_as_string(spath) == bak_before, "corrupt main overwritten by .bak copy (repaired)")
	# 保存时发现主档损坏：直接覆盖损坏档正常保存；不把损坏内容当备份（原 .bak 保留）
	var fbad2 := FileAccess.open(spath, FileAccess.WRITE)
	fbad2.store_string("{ broken again")
	fbad2.close()
	var wr_bad := AtomicJsonClass.write_json(spath, {"hello": 1}, Callable())
	_ok(bool(wr_bad.get("ok", false)), "save over corrupt main succeeds (直接覆盖)")
	_ok(FileAccess.get_file_as_string(spath + ".bak") == bak_before, ".bak (previous good backup) not replaced by corrupt main")
	# 全坏（截断）快照文件：报错，不静默空档
	var bad_sp := _tmp_dir.path_join("snapshot_bad.json")
	var f2 := FileAccess.open(bad_sp, FileAccess.WRITE)
	f2.store_string("{\"format\":\"typhoon-snapshot\",\"format_version\":1,")
	f2.close()
	var badr := TyphoonSimClass.read_snapshot_file(bad_sp)
	_ok(not bool(badr.get("ok", false)) and str(badr.get("error", "")) != "", "truncated snapshot JSON reports error")
	# apply 非法 snapshot：先校验、不破坏当前状态
	var before_wind: float = c.sim.storms[0].wind_kt
	var before_n: int = c.sim.storms.size()
	var bad_snap: Dictionary = c.sim.create_snapshot()
	bad_snap["rules_version"] = "0.0-wrong"
	var ar: Dictionary = c.sim.apply_snapshot(bad_snap)
	_ok(not bool(ar.get("ok", false)), "apply_snapshot rejects wrong rules_version")
	_ok(c.sim.storms.size() == before_n and c.sim.storms[0].wind_kt == before_wind, "failed apply_snapshot doesn't mutate current sim")
	var bad_snap2: Dictionary = c.sim.create_snapshot()
	(bad_snap2["storms"][0] as Dictionary).erase("wind_kt")
	var ar2: Dictionary = c.sim.apply_snapshot(bad_snap2)
	_ok(not bool(ar2.get("ok", false)), "apply_snapshot rejects missing storm field")
	_ok(c.sim.storms.size() == before_n and c.sim.storms[0].wind_kt == before_wind, "missing-field apply doesn't mutate current sim")
	await _free_game(c)
	# 快照 v1 兼容（beta.5 修复版起 format_version=2）：v1 没有 id_basin / wrong_hemi_* → 读入给默认值
	var snap_v1: Dictionary = snap.duplicate(true)
	snap_v1["format_version"] = 1
	for sv in (snap_v1["storms"] as Array):
		(sv as Dictionary).erase("wrong_hemi_days")
		(sv as Dictionary).erase("wrong_hemi_penalty_applied")
		(sv as Dictionary).erase("id_basin")
	_ok(bool(TyphoonSimClass.validate_snapshot(snap_v1).get("ok", false)), "v1 snapshot still validates")
	var bad_fv: Dictionary = snap.duplicate(true)
	bad_fv["format_version"] = 99
	_ok(not bool(TyphoonSimClass.validate_snapshot(bad_fv).get("ok", false)), "snapshot format_version 99 rejected")
	var e: Node = await _spawn_game()
	var ev1: Dictionary = e.sim.apply_snapshot(snap_v1)
	_ok(bool(ev1.get("ok", false)), "v1 snapshot applies: " + str(ev1.get("error", "")))
	if e.sim.storms.size() == 1:
		var es: Storm = e.sim.storms[0]
		_ok(es.wrong_hemi_days == 0.0 and not es.wrong_hemi_penalty_applied, "v1 snapshot → wrong_hemi defaults 0/false")
		_ok(es.id_basin == es.basin, "v1 snapshot → id_basin defaults to current basin")
	await _free_game(e)
	# 标题/暂停读取路径：Game.pending_snapshot + 重载 GameRoot，由 TyphoonSim._ready 自动应用
	Game.pending_snapshot = snap.duplicate(true)
	Game.pending_snapshot_warning = ""
	var d: Node = await _spawn_game()
	_ok(d.sim.storms.size() == 1, "pending_snapshot consumed by GameRoot._ready")
	_ok(_canon_snapshot(d.sim) == JSON.stringify(snap_canon), "pending_snapshot load equals saved initial snapshot")
	# beta.4 BUG3：pending snapshot 的 StormView 必须真的进树并完成 _ready（旧 bug：MapLayer busy → 孤儿视图无图标）
	var dv = d.sim.storm_views.get(d.sim.storms[0], null)
	_ok(dv != null and dv.is_inside_tree() and dv.is_node_ready() and dv.get_parent() != null,
		"pending_snapshot StormView is inside tree and ready")
	_ok(dv != null and dv._icon_layer != null and dv._icon_video != null and dv._icon_anchor != null,
		"pending_snapshot StormView icon nodes initialized (not orphan)")
	if dv != null and dv._icon_video != null:
		if GameSettings.is_builtin_pack(GameSettings.icon_pack) or GameSettings.icon_pack == "":
			_ok(bool(dv._procedural_icon), "pending_snapshot builtin -> procedural icon active")
		else:
			_ok(bool(dv._icon_video.visible) and dv._icon_video.stream != null,
				"pending_snapshot pack icon visible with stream")
	await _free_game(d)
	GameSettings.best_track_enabled = false


# ============================ diagnostics ============================

func _find_term(d: Dictionary, id: String) -> Dictionary:
	for tv in (d.get("terms", []) as Array):
		if str((tv as Dictionary).get("id", "")) == id:
			return tv
	return {}


func _find_step(d: Dictionary, id: String) -> Dictionary:
	for sv in (d.get("steps", []) as Array):
		if str((sv as Dictionary).get("id", "")) == id:
			return sv
	return {}


func _test_diagnostics() -> void:
	print("TEST intensity diagnostics")
	var gr: Node = await _new_game("1101")
	var sim = gr.sim
	var s: Storm = _mk_storm(100.0, 29.0, 10.0, 15.0)
	s.intensity_rng.seed = 42
	var d: Dictionary = sim._wind_delta_detail(s)
	_ok(d.has("total") and d.has("terms") and d.has("steps") and d.has("inputs"), "detail has total/terms/steps/inputs")
	s.intensity_rng.seed = 42
	var d2: Dictionary = sim._wind_delta_detail(s)
	_close(float(d["total"]), float(d2["total"]), 0.0, "same seed → deterministic detail total")
	# 重新给同一 seed：rate 包装与 detail 总速率必须完全相等（同一次 RNG 抽取序列）
	s.intensity_rng.seed = 42
	_close(float(sim._wind_delta_rate(s)), float(d["total"]), 1e-9, "detail.total == _wind_delta_rate(storm) at same seed")
	# 加法项合计 / 步骤 before-after 连续
	var sum_terms := 0.0
	for tv in (d["terms"] as Array):
		sum_terms += float((tv as Dictionary).get("value", 0.0))
	_close(sum_terms, float(d.get("raw_additive_sum", 0.0)), 1e-9, "term sum equals raw_additive_sum")
	var prev_after := 0.0
	var chain_ok := true
	for sv in (d["steps"] as Array):
		var st: Dictionary = sv
		if absf(float(st["before"]) - prev_after) > 1e-9:
			chain_ok = false
		if absf(float(st["after"]) - float(st["before"]) - float(st["amount"])) > 1e-9:
			chain_ok = false
		prev_after = float(st["after"])
	_ok(chain_ok, "step chain is continuous and after-before==amount")
	_close(prev_after, float(d["total"]), 1e-9, "last step after == total")
	# 符号/边界
	_ok(float(_find_term(d, "shear").get("value", 0.0)) == 0.0, "shear 10 → zero term")
	var sh: Storm = _mk_storm(100.0, 29.0, 20.0, 15.0)
	sh.intensity_rng.seed = 42
	var dsh: Dictionary = sim._wind_delta_detail(sh)
	_close(float(_find_term(dsh, "shear").get("value", 0.0)), -7.0, 1e-9, "shear 20 → −7 kt/day (stage2a coef 0.7)")
	var co: Storm = _mk_storm(100.0, 29.0, 10.0, 1.0)
	co.intensity_rng.seed = 42
	_ok(float(_find_term(sim._wind_delta_detail(co), "coriolis").get("value", 0.0)) < 0.0, "coriolis inside |lat|<2 negative")
	var sub: Storm = _mk_storm(40.0, 25.0, 10.0, 30.0, 3)
	sub.intensity_rng.seed = 42
	_close(float(_find_term(sim._wind_delta_detail(sub), "stc").get("value", 0.0)), -1.5, 1e-9, "STC term −1.5")
	var land: Storm = _mk_storm(80.0, 29.0, 10.0, 30.0, 0, true)
	land.intensity_rng.seed = 42
	_ok(float(_find_term(sim._wind_delta_detail(land), "land_decay").get("value", 0.0)) < 0.0, "landfall land decay negative")
	var multi: Storm = _mk_storm(100.0, 29.0, 10.0, 15.0)
	multi.intensity_rng.seed = 42
	multi.intensity_interact_per_day = -5.0
	_close(float(_find_term(sim._wind_delta_detail(multi), "multi_suppression").get("value", 0.0)), -5.0, 1e-9, "multi suppression term −5")
	# 低风正向缩放
	var low: Storm = _mk_storm(10.0, 29.0, 5.0, 15.0)
	low.intensity_rng.seed = 42
	var dl: Dictionary = sim._wind_delta_detail(low)
	var lw := _find_step(dl, "low_wind_scale")
	_ok(bool(lw.get("applied", false)) and float(lw.get("factor", 1.0)) <= 10.0 / 15.0 + 1e-9, "low-wind positive scale applied with factor 10/15")
	# MPI & super damping
	var mshare := _find_step(d, "mpi")
	_ok(bool(mshare.get("applied", false)) and float(mshare.get("factor", 1.0)) < 1.0, "MPI factor < 1")
	_ok(float(mshare.get("divisor", 0.0)) > 1.0, "MPI divisor > 1")
	var hi: Storm = _mk_storm(200.0, 30.0, 0.0, 15.0)
	hi.intensity_rng.seed = 42
	var dhi: Dictionary = sim._wind_delta_detail(hi)
	var sdh := _find_step(dhi, "super_damping")
	_ok(bool(sdh.get("applied", false)) and float(sdh.get("factor", 1.0)) < 1.0, "super damping applies to positive >170 and factor <1")
	var neg: Storm = _mk_storm(100.0, 29.0, 80.0, 15.0)
	neg.intensity_rng.seed = 42
	var sneg := _find_step(sim._wind_delta_detail(neg), "super_damping")
	_ok(not bool(sneg.get("applied", false)), "super damping does NOT apply to negative tendency")
	# ERC 乘子/崩溃
	var forming: Storm = _mk_storm(100.0, 29.0, 10.0, 15.0)
	forming.erc_phase = Storm.Erc.FORMING
	forming.intensity_rng.seed = 42
	var sf := _find_step(sim._wind_delta_detail(forming), "erc")
	_close(float(sf.get("factor", 1.0)), Const.ERC_FORMING_SUPPRESS, 1e-9, "ERC forming factor recorded")
	var col: Storm = _mk_storm(100.0, 29.0, 10.0, 15.0)
	col.erc_phase = Storm.Erc.COLLAPSE
	col.erc_dip_kt = 20.0
	col.intensity_rng.seed = 42
	var sc := _find_step(sim._wind_delta_detail(col), "erc")
	_ok(str(sc.get("kind", "")) == "collapse", "ERC collapse step kind")
	_ok(float(sc.get("dip", 0.0)) < 0.0 and absf(float(sc.get("dip", 0.0)) - (-20.0 / maxf(0.1, Const.ERC_COLLAPSE_DAYS))) < 1e-9, "ERC collapse dip rate recorded")
	_ok(absf(float(sc.get("after", 0.0)) - (minf(float(sc.get("before", 0.0)), 0.0) + float(sc.get("dip", 0.0)))) < 1e-9, "ERC collapse after = min(delta,0)+dip")
	var rec: Storm = _mk_storm(100.0, 29.0, 10.0, 15.0)
	rec.erc_phase = Storm.Erc.RECOVERY
	rec.intensity_rng.seed = 42
	var sr := _find_step(sim._wind_delta_detail(rec), "erc")
	_close(float(sr.get("factor", 1.0)), Const.ERC_SUCCESS_RECOVERY_BONUS, 1e-9, "ERC recovery factor recorded")
	# UI 只读缓存：不抽 RNG
	s.last_intensity_diag = d
	var before_i: int = s.intensity_rng.state
	var before_t: int = s.transition_rng.state
	var before_e: int = s.erc_rng.state
	var sum1: String = sim.intensity_summary_text(s)
	var sum2: String = sim.intensity_summary_text(s)
	_ok(sum1.contains("合计") and sum1.contains("kt/天"), "summary has total & unit")
	_ok(before_i == s.intensity_rng.state and before_t == s.transition_rng.state and before_e == s.erc_rng.state, "reading cached summary doesn't draw RNG")
	# 真实跑几 tick：sidebar/模型缓存有内容
	SimClock.set_date(10, 1)
	gr.sim.deploy_manual_storm(_build_waypoints())
	for i in 10:
		gr.sim._physics_process(DT30)
	var ss: Storm = gr.sim.storms[0]
	_ok(not ss.last_intensity_diag.is_empty(), "_step_storm caches last_intensity_diag")
	var lines: PackedStringArray = gr.sim.status_lines()
	var has_diag := false
	for ln in lines:
		if ln.begins_with("倾向："):
			has_diag = true
	_ok(has_diag, "sidebar status_lines includes 倾向 summary line")
	await _free_game(gr)


# ============================ atomic JSON ============================

func _test_atomic_json() -> void:
	print("TEST atomic JSON")
	var base := _tmp_dir.path_join("atomic")
	DirAccess.make_dir_recursive_absolute(base)
	var p := base.path_join("data.json")
	var v1 := {"a": 1, "text": "一"}
	var v2 := {"a": 2, "nested": [1, 2, 3]}
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)
	var w1 := AtomicJsonClass.write_json(p, v1)
	_ok(bool(w1.get("ok", false)), "atomic first write ok: " + str(w1.get("error", "")))
	var r1 := AtomicJsonClass.read_json(p)
	_ok(bool(r1.get("ok", false)) and int(r1["data"]["a"]) == 1, "atomic read first write")
	_ok(not FileAccess.file_exists(p + ".bak"), "no .bak on first write")
	var w2 := AtomicJsonClass.write_json(p, v2)
	_ok(bool(w2.get("ok", false)), "atomic second write ok: " + str(w2.get("error", "")))
	_ok(FileAccess.file_exists(p + ".bak"), ".bak exists after overwrite")
	var bak_txt := FileAccess.get_file_as_string(p + ".bak")
	_ok(bak_txt.find("\"a\": 1") >= 0, ".bak contains previous version")
	var r2 := AtomicJsonClass.read_json(p)
	_ok(bool(r2.get("ok", false)) and int(r2["data"]["a"]) == 2, "atomic read second write")
	# 截断主档 → 读合法 .bak；把 .bak 原样复制回主档（原 .bak 保留）+「加载备用档」
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string("{\"a\": 2,")
	f.close()
	var rr := AtomicJsonClass.read_json(p)
	_ok(bool(rr.get("ok", false)) and bool(rr.get("from_backup", false)) and bool(rr.get("repaired", false)), "corrupt main falls back to .bak + repaired")
	_ok(str(rr.get("error", "")).contains("加载备用档"), "read repair warning says 加载备用档")
	_ok(int(rr["data"]["a"]) == 1, "backup data loaded")
	_ok(FileAccess.get_file_as_string(p) == bak_txt, "corrupt main repaired by copying .bak to primary")
	_ok(FileAccess.file_exists(p + ".bak") and FileAccess.get_file_as_string(p + ".bak") == bak_txt, "original .bak preserved after repair")
	# 保存时发现主档损坏：直接覆盖正常保存（不把损坏主档写进 .bak）
	var fbad := FileAccess.open(p, FileAccess.WRITE)
	fbad.store_string("{ corrupt again")
	fbad.close()
	var w3 := AtomicJsonClass.write_json(p, {"a": 3})
	_ok(bool(w3.get("ok", false)), "atomic write overwrites corrupt primary successfully")
	_ok(int(AtomicJsonClass.read_json(p)["data"]["a"]) == 3, "save-over-corrupt content readable")
	_ok(FileAccess.get_file_as_string(p + ".bak") == bak_txt, "save-over-corrupt keeps previous good .bak intact")
	# 全坏：主+bak 都坏 → 报错
	for badp in [p, p + ".bak"]:
		var f2 := FileAccess.open(badp, FileAccess.WRITE)
		f2.store_string("nope")
		f2.close()
	var rr2 := AtomicJsonClass.read_json(p)
	_ok(not bool(rr2.get("ok", false)) and str(rr2.get("error", "")).contains("存档损坏"), "both main and bak corrupt → 存档损坏 error")
	# 独立截断文件
	var q := base.path_join("truncated.json")
	var f3 := FileAccess.open(q, FileAccess.WRITE)
	f3.store_string("{\"x\": [1,2")
	f3.close()
	var rq := AtomicJsonClass.read_json(q)
	_ok(not bool(rq.get("ok", false)) and str(rq.get("error", "")) != "", "truncated JSON → explicit error, not empty")
	# validator 拒绝
	var qv := base.path_join("validated.json")
	var wv := AtomicJsonClass.write_json(qv, {"x": 1}, func(x): return typeof(x) == TYPE_DICTIONARY and int(x.get("x", 0)) > 10)
	_ok(not bool(wv.get("ok", false)), "validator rejects content; write fails")
	_ok(not FileAccess.file_exists(qv), "rejected write leaves no target file")
