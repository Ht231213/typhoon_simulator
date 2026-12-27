extends Node
## 1.3.1-beta.3 stage2b：NCEP/NCAR R1 2018 逐日回放 + RH600→organize r + 陆面温度显示；AR(1) 退役。
## 运行：tools/test.ps1（stage0 → stage1 → stage2a → stage2c → stage2b）。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const MANIFEST := "res://assets/env/daily_2018/manifest.json"
const DAILY_DIR := "res://assets/env/daily_2018/"
const NCELLS := 41 * 33
const DAYS := 365
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false
var _orig_pause := false
var _orig_fixed_month := 10
var _orig_game_dir_override := ""
var _md: Dictionary = {}
var _raw: Dictionary = {}


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	_orig_pause = bool(GameSettings.pause_timeline)
	_orig_fixed_month = int(GameSettings.season_fixed_month)
	_orig_game_dir_override = GameSettings.game_dir_override
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("stage2b_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	var fake_game_dir := _tmp_dir.path_join("game")
	DirAccess.make_dir_recursive_absolute(fake_game_dir)
	GameSettings.game_dir_override = fake_game_dir
	print("STAGE2B START tmp=%s" % _tmp_dir)
	_test_manifest_and_data()
	_test_daily_shear_and_clim()
	await _test_rh_organize_and_landtemp()
	await _test_ui_and_ar1()
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	GameSettings.pause_timeline = _orig_pause
	GameSettings.season_fixed_month = _orig_fixed_month
	GameSettings.game_dir_override = _orig_game_dir_override
	print("STAGE2B SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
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


func _manifest() -> Dictionary:
	if _md.is_empty():
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST))
		if typeof(parsed) == TYPE_DICTIONARY:
			_md = parsed
	return _md


func _field(name: String) -> PackedFloat32Array:
	if _raw.has(name):
		return _raw[name]
	var md: Dictionary = _manifest()
	var spec: Dictionary = (md.get("vars", {}) as Dictionary).get(name, {})
	var raw: PackedByteArray = FileAccess.get_file_as_bytes(DAILY_DIR + str(spec.get("file", "")))
	var scale := float(spec.get("scale", 1.0))
	var offset := float(spec.get("offset", 0.0))
	var arr := PackedFloat32Array()
	arr.resize(DAYS * NCELLS)
	for i in arr.size():
		arr[i] = float(raw.decode_s16(i * 2)) * scale + offset
	_raw[name] = arr
	return arr


## 独立双线性（测试自己的实现，刻意不复用 EnvField 的 helper）
func _bil(arr: PackedFloat32Array, day: int, lat: float, lon: float) -> float:
	var x := clampf((lon - 90.0) / 2.5, 0.0, 40.0)
	var y := clampf((70.0 - lat) / 2.5, 0.0, 32.0)
	var x0 := int(floor(x)); var y0 := int(floor(y))
	var x1 := mini(x0 + 1, 40); var y1 := mini(y0 + 1, 32)
	var fx := x - x0; var fy := y - y0
	var b := day * NCELLS
	return lerpf(lerpf(arr[b + y0 * 41 + x0], arr[b + y0 * 41 + x1], fx),
		lerpf(arr[b + y1 * 41 + x0], arr[b + y1 * 41 + x1], fx), fy)


func _expected_shear_day(lat: float, lon: float, doy_f: float) -> float:
	var d := fposmod(doy_f, 365.0)
	var i0 := int(floor(d)) % DAYS
	var i1 := (i0 + 1) % DAYS
	var fr: float = d - floorf(d)
	var u200 := lerpf(_bil(_field("u200"), i0, lat, lon), _bil(_field("u200"), i1, lat, lon), fr)
	var u850 := lerpf(_bil(_field("u850"), i0, lat, lon), _bil(_field("u850"), i1, lat, lon), fr)
	var v200 := lerpf(_bil(_field("v200"), i0, lat, lon), _bil(_field("v200"), i1, lat, lon), fr)
	var v850 := lerpf(_bil(_field("v850"), i0, lat, lon), _bil(_field("v850"), i1, lat, lon), fr)
	return sqrt((u200 - u850) * (u200 - u850) + (v200 - v850) * (v200 - v850)) * 1.94384


func _expected_clim_shear(lat: float, lon: float, month_index: int) -> float:
	var lens: Array = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	var d0 := 0
	for m in month_index:
		d0 += int(lens[m])
	var cnt := int(lens[month_index])
	var u200 := 0.0; var u850 := 0.0; var v200 := 0.0; var v850 := 0.0
	for dd in cnt:
		u200 += _bil(_field("u200"), d0 + dd, lat, lon)
		u850 += _bil(_field("u850"), d0 + dd, lat, lon)
		v200 += _bil(_field("v200"), d0 + dd, lat, lon)
		v850 += _bil(_field("v850"), d0 + dd, lat, lon)
	u200 /= cnt; u850 /= cnt; v200 /= cnt; v850 /= cnt
	return sqrt((u200 - u850) * (u200 - u850) + (v200 - v850) * (v200 - v850)) * 1.94384


func _test_manifest_and_data() -> void:
	print("TEST stage2b manifest / 6 int16 bins")
	var md: Dictionary = _manifest()
	_ok(not md.is_empty(), "daily_2018 manifest exists and parses")
	_ok(int(md.get("year", 0)) == 2018, "manifest year=2018")
	_ok(int(md.get("days", 0)) == 365, "manifest days=365")
	var g: Dictionary = md.get("grid", {})
	_ok(int(g.get("nlon", 0)) == 41 and int(g.get("nlat", 0)) == 33, "grid 41×33 (1353 points incl endpoints)")
	_close(float(g.get("lon0", 0.0)), 90.0, 1e-12, "grid lon0=90E")
	_close(float(g.get("lat0", 0.0)), 70.0, 1e-12, "grid lat0=70N")
	_close(float(g.get("dlon", 0.0)), 2.5, 1e-12, "dlon=2.5")
	_close(float(g.get("dlat", 0.0)), -2.5, 1e-12, "dlat=-2.5")
	var time: Dictionary = md.get("time", {})
	_ok(str(time.get("structure", "")) == "[day][lat][lon]", "time structure [day][lat][lon]")
	_ok(str(time.get("endian", "")) == "little", "endian little")
	var vm: Dictionary = md.get("vars", {})
	var names := ["u200", "u850", "v200", "v850", "rh600", "tland"]
	_ok(vm.size() == 6, "manifest has 6 vars (got %d)" % vm.size())
	var total := 0
	for name in names:
		_ok(vm.has(name), "manifest var %s exists" % name)
		if not vm.has(name):
			continue
		var sp: Dictionary = vm[name]
		_ok(str(sp.get("dtype", "")) == "int16", "%s dtype int16" % name)
		_ok(sp.has("scale") and sp.has("offset") and sp.has("vmin") and sp.has("vmax"), "%s has scale/offset/vmin/vmax" % name)
		var p := DAILY_DIR + str(sp.get("file", ""))
		_ok(FileAccess.file_exists(p), "%s file exists" % name)
		var sz := FileAccess.get_file_as_bytes(p).size()
		_ok(sz == DAYS * NCELLS * 2, "%s size = 365×33×41×2 = 987690 (got %d)" % [name, sz])
		total += sz
		_ok(float(sp.get("vmin", 0.0)) < float(sp.get("vmax", 0.0)), "%s vmin<vmax" % name)
	_ok(total == 5926140, "6 fields total = 5.93 MB (got %d bytes)" % total)
	_ok(str((md.get("method", "") as String)).contains("clim_month"), "manifest records clim_month + anomaly method")
	_ok(EnvFieldClass.has_daily(), "EnvField.has_daily() true (all 6 loaded)")
	# 数据量级 sanity（来自 manifest；不把 0/missing 当值）
	_ok(float((vm["rh600"] as Dictionary)["vmin"]) >= -40.0 and float((vm["rh600"] as Dictionary)["vmax"]) <= 125.0, "RH600 range plausible after 2018 anomalies")
	_ok(float((vm["tland"] as Dictionary)["vmin"]) >= 150.0 and float((vm["tland"] as Dictionary)["vmax"]) <= 400.0, "tland K range plausible")
	_ok(absf(float((vm["u200"] as Dictionary)["vmax"])) < 200.0 and absf(float((vm["u200"] as Dictionary)["vmin"])) < 200.0, "u200 m/s range plausible")
	_ok(not EnvFieldClass.get_noise_state()["noise"].size(), "AR(1) noise state is empty (never advanced)")


func _test_daily_shear_and_clim() -> void:
	print("TEST daily shear: u/v separate anomalies → vector shear; doy mapping/climate")
	# Formula helper
	_close(EnvFieldClass.shear_from_uv(10.0, 0.0, 0.0, 0.0), 19.4384, 1e-9, "shear_from_uv(10,0,0,0)=19.4384 kt")
	_close(EnvFieldClass.shear_from_uv(10.0, 4.0, 2.0, 2.0), 6.0 * 1.94384, 1e-9, "shear_from_uv vector difference (u 6,v 0)")
	GameSettings.pause_timeline = false
	# Explicit daily interpolation at 15N,135E, month_frac=6.0 → doy_f=182.5 (Jul 2.5 in 2018)
	var want := _expected_shear_day(15.0, 135.0, 6.0 / 12.0 * 365.0)
	var got: float = EnvFieldClass.shear(15.0, 135.0, 6.0)
	_close(got, want, 1e-4, "shear = vector difference of u/v daily fields (no scalar anomaly)")
	_close(EnvFieldClass.shear(15.0, 135.0, 6.0), got, 0.0, "same date twice → exactly same (no randomness)")
	var got_other: float = EnvFieldClass.shear(15.0, 135.0, 6.02)
	_ok(absf(got_other - got) > 1e-9, "next day differs (daily replay, not static month)")
	_close(EnvFieldClass.shear(15.0, 135.0, 12.0), EnvFieldClass.shear(15.0, 135.0, 0.0), 1e-9, "month_frac 12 wraps to 0")
	# More independent points / times
	for gv in [[10.0, 140.0, 1.0], [30.0, 120.0, 9.0], [20.0, 160.0, 6.0]]:
		var gg: Array = gv
		_close(EnvFieldClass.shear(float(gg[0]), float(gg[1]), float(gg[2])),
			_expected_shear_day(float(gg[0]), float(gg[1]), float(gg[2]) / 12.0 * 365.0), 1e-4,
			"daily shear matches independent bin read at %s" % str(gv))
	# Fixed month (pause_timeline) → monthly climate, no interpolation
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 7
	_ok(absf(EnvFieldClass.current_month_frac() - 6.0) < 1e-12, "fixed month 7 → month_frac 6")
	var fix_want := _expected_clim_shear(15.0, 135.0, 6)
	var fix_got: float = EnvFieldClass.shear(15.0, 135.0, 6.0)
	_close(fix_got, fix_want, 1e-4, "fixed month uses 2018 mean of F = clim_month (calendar Jul)")
	_ok(absf(fix_got - got) > 1e-6, "fixed-month climate differs from instant daily value")
	GameSettings.season_fixed_month = 10
	var oct_want := _expected_clim_shear(15.0, 135.0, 9)
	_close(EnvFieldClass.shear(15.0, 135.0, 9.0), oct_want, 1e-4, "fixed October climate = calendar Oct mean")
	# RH600 / land_t daily values finite and in physical ranges; fixed month too
	for pt in [[15.0, 135.0], [35.0, 110.0], [50.0, 120.0]]:
		var pp: Array = pt
		var rh_d: float = EnvFieldClass.rh600(float(pp[0]), float(pp[1]), 6.0)
		_ok(rh_d >= 0.0 and rh_d <= 105.0, "RH600 daily 0..105 at %s (got %.1f)" % [str(pt), rh_d])
		_ok(not is_nan(EnvFieldClass.land_t(float(pp[0]), float(pp[1]), 6.0)), "land_t daily finite at %s" % str(pt))
	# AR(1) retired: static noise never drawn by daily shear
	_ok(EnvFieldClass.get_noise_state()["noise"].size() == 0, "shear calls did not create/advance AR(1) noise")
	GameSettings.pause_timeline = _orig_pause
	GameSettings.season_fixed_month = _orig_fixed_month


func _mk_at(lon: float, lat: float, wind: float = 80.0, sst: float = 29.0, shear: float = 20.0) -> Storm:
	var p := Const.world_from_uv(Const.uv_from_lonlat(lon, lat))
	var s: Storm = Storm.new(PackedVector2Array([p, p + Vector2(10.0, 0.0)]), 1, 1)
	s.wind_kt = wind
	s.sst_here = sst
	s.shear = shear
	s.shear_display = shear
	s.latitude = lat
	s.northern = true
	s.phase = Storm.Phase.TROPICAL
	s.landfall = false
	s.mountain = false
	s.organize = 0.5
	s.organize_rate_per_day = 0.0
	s.merge_recover_h = 0.0
	s.intensity_interact_per_day = 0.0
	s.category = Const.category_from_wind(wind)
	return s


func _test_rh_organize_and_landtemp() -> void:
	print("TEST RH600 dry → organize r; land temperature display-only")
	# pure dry factor
	_close(Const.organize_dry_factor(60.0), 0.0, 1e-12, "dry(RH60)=0")
	_close(Const.organize_dry_factor(40.0), 1.0, 1e-12, "dry(RH40)=1")
	_close(Const.organize_dry_factor(20.0), 1.0, 1e-12, "dry(RH20)=1 cap")
	_close(Const.organize_dry_factor(80.0), 0.0, 1e-12, "dry(RH80)=0")
	_close(Const.organize_dry_factor(50.0), 0.5, 1e-12, "dry(RH50)=0.5")
	_close(Const.ORG_DRY_DECAY_PER_DAY, 0.10, 1e-12, "ORG_DRY_DECAY_PER_DAY=0.10 (研究24 重标)")
	_close(Const.ORG_SHEAR_DECAY_PER_DAY, 0.30, 1e-12, "ORG_SHEAR_DECAY_PER_DAY=0.30 (研究24 重标)")
	var gr: Node = await _new_game("1201")
	var sim = gr.sim
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	var dry_pt := Vector2(-999.0, -999.0)
	var best_dry := 0.0
	for lat in range(0, 61, 5):
		for lon in range(90, 191, 10):
			var rh: float = EnvFieldClass.rh600(float(lat), float(lon), 0.0)
			var dr := Const.organize_dry_factor(rh)
			if dr > best_dry:
				best_dry = dr
				dry_pt = Vector2(float(lon), float(lat))
	_ok(best_dry > 0.2, "found a dry RH600 point for Jan (best dry %.2f at %s)" % [best_dry, str(dry_pt)])
	var rh_at: float = EnvFieldClass.rh600(dry_pt.y, dry_pt.x, 0.0)
	var dry_at := Const.organize_dry_factor(rh_at)
	var s: Storm = _mk_at(dry_pt.x, dry_pt.y, 80.0, 29.0, 20.0)
	sim._update_organize(s, 1.0)
	var sv := 1.0 / (1.0 + 80.0 / 120.0)
	var fs := (20.0 - 12.0) / 28.0
	var base: float = 0.8 * (1.0 - 0.5) * 1.0 * sv - Const.ORG_SHEAR_DECAY_PER_DAY * fs
	var want_rate: float = base - Const.ORG_DRY_DECAY_PER_DAY * dry_at
	_close(s.organize_rate_per_day, want_rate, 1e-9, "dr/dt includes −0.10×dry(RH600) (RH=%.2f dry=%.3f)" % [rh_at, dry_at])
	_close(s.organize, 0.5 + want_rate, 1e-9, "r evolves with dry term")
	# dry=0 normal tropical point: no subtraction
	GameSettings.season_fixed_month = 7
	var wet: Storm = _mk_at(135.0, 15.0, 80.0, 29.0, 20.0)
	var rh_wet: float = EnvFieldClass.rh600(15.0, 135.0, 6.0)
	sim._update_organize(wet, 1.0)
	var want_wet: float = base - Const.ORG_DRY_DECAY_PER_DAY * Const.organize_dry_factor(rh_wet)
	_close(wet.organize_rate_per_day, want_wet, 1e-9, "Jul warm pool RH600=%.1f dry=%.3f" % [rh_wet, Const.organize_dry_factor(rh_wet)])
	# organize_enabled=false → complete old model, no dry either
	var prev_enabled: bool = Const.ORGANIZE_ENABLED
	Const.ORGANIZE_ENABLED = false
	var off: Storm = _mk_at(dry_pt.x, dry_pt.y, 80.0, 29.0, 20.0)
	sim._update_organize(off, 1.0)
	_close(off.organize, 0.5, 0.0, "organize disabled: r unchanged (dry doesn't apply)")
	_close(off.organize_rate_per_day, 0.0, 0.0, "organize disabled: rate0")
	Const.ORGANIZE_ENABLED = prev_enabled
	# 陆面温度：只显示；LAND_SST=10 哨兵与 sst_effect 不改
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	var land_pt := Vector2(100.0, 40.0)
	if not EnvFieldClass.sst_is_land(40.0, 100.0, 0.0):
		land_pt = Vector2(-999.0, -999.0)
		for lat in range(25, 71, 5):
			for lon in range(90, 191, 10):
				if EnvFieldClass.sst_is_land(float(lat), float(lon), 0.0):
					land_pt = Vector2(float(lon), float(lat))
					break
			if land_pt.x > 0.0:
				break
	_ok(land_pt.x > 0.0, "found a Jan land point for land T (got %s)" % str(land_pt))
	var t_jan: float = EnvFieldClass.land_t(land_pt.y, land_pt.x, 0.0)
	_ok(not is_nan(t_jan) and t_jan > -70.0 and t_jan < 50.0, "land_t Jan at %s in Celsius plausible (got %.1f)" % [str(land_pt), t_jan])
	var t_jul: float = EnvFieldClass.land_t(land_pt.y, land_pt.x, 6.0)
	_ok(t_jul > t_jan + 3.0, "land_t seasonal cycle (Jan %.1f → Jul %.1f) at %s" % [t_jan, t_jul, str(land_pt)])
	# high-latitude land should have a strong seasonal difference
	var hi_land := Vector2(-999.0, -999.0)
	for lat in range(45, 71, 5):
		for lon in range(90, 191, 10):
			if EnvFieldClass.sst_is_land(float(lat), float(lon), 0.0):
				hi_land = Vector2(float(lon), float(lat)); break
		if hi_land.x > 0.0:
			break
	if hi_land.x > 0.0:
		var h1: float = EnvFieldClass.land_t(hi_land.y, hi_land.x, 0.0)
		var h7: float = EnvFieldClass.land_t(hi_land.y, hi_land.x, 6.0)
		_ok(absf(h7 - h1) > 10.0, "high-lat land T strong seasonality (Jan %.1f Jul %.1f)" % [h1, h7])
	_close(Const.LAND_SST, 10.0, 1e-12, "LAND_SST=10 sentinel unchanged")
	_ok(not EnvFieldClass.sst_is_land(15.0, 135.0, 6.0), "ocean mask still ocean at 15N135E")
	await _free_game(gr)


func _test_ui_and_ar1() -> void:
	print("TEST CellInspector land T + RH/diag + no AR1 advance during ticks")
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	var gr: Node = await _new_game("1202")
	# land point
	var land_pt := Vector2(-999.0, -999.0)
	for lat in range(0, 71, 5):
		for lon in range(90, 191, 10):
			if EnvFieldClass.sst_is_land(float(lat), float(lon), 0.0):
				land_pt = Vector2(float(lon), float(lat)); break
		if land_pt.x > 0.0:
			break
	if land_pt.x > 0.0:
		var wland: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(land_pt.x, land_pt.y))
		var txt: String = gr.cell_probe._describe(wland)
		_ok(txt.contains("陆面温度"), "CellInspector land point has 陆面温度 line")
		_ok(txt.contains("℃"), "CellInspector land temperature has ℃")
		_ok(not txt.contains("LAND_SST") and not txt.contains("陆地海温"), "CellInspector no longer shows LAND_SST sentinel as temperature")
		_ok(not txt.contains("回放") and not txt.contains("air.sig995"), "CellInspector probe text has no 回放/air.sig995 wording")
		var wsea: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(135.0, 15.0))
		var txt_sea: String = gr.cell_probe._describe(wsea)
		_ok(not txt_sea.contains("陆面温度"), "CellInspector ocean point hides land temperature line")
		_ok(txt_sea.contains("风切变") and not txt_sea.contains("天气扰动"), "CellInspector shear text has no AR(1) '天气扰动'")
		_ok(not txt_sea.contains("回放"), "CellInspector ocean probe text has no 回放 wording")
	# deploy + ticks: shear daily; RH in diag inputs; env noise not advanced
	GameSettings.pause_timeline = false
	SimClock.set_date(7, 15)
	var wp := PackedVector2Array([
		Const.world_from_uv(Const.uv_from_lonlat(145.0, 15.0)),
		Const.world_from_uv(Const.uv_from_lonlat(140.0, 17.0)),
		Const.world_from_uv(Const.uv_from_lonlat(135.0, 20.0))])
	var ok: bool = gr.sim.deploy_manual_storm(wp)
	_ok(ok and gr.sim.storms.size() == 1, "stage2b deploy path")
	var st: Storm = gr.sim.storms[0]
	var env_before: int = gr.sim.streams.env_noise_rng.state
	for i in 20:
		gr.sim._physics_process(1.0 / 30.0)
	_ok(gr.sim.streams.env_noise_rng.state == env_before, "env_noise_rng not advanced during simulation (AR1 retired)")
	_ok(EnvFieldClass.get_noise_state()["noise"].size() == 0, "no AR1 noise generated during simulation")
	_ok(not st.last_intensity_diag.is_empty(), "intensity diag cached")
	var inp: Dictionary = st.last_intensity_diag.get("inputs", {})
	_ok(inp.has("rh600") and inp.has("organize_dry"), "intensity diag inputs include rh600/organize_dry")
	_ok(float(inp["rh600"]) >= 0.0 and float(inp["rh600"]) <= 105.0, "diag rh600 in range (%.1f)" % float(inp["rh600"]))
	# shear changes from day to day, deterministic
	var sh1: float = EnvFieldClass.shear(15.0, 135.0, 6.0)
	_close(EnvFieldClass.shear(15.0, 135.0, 6.0), sh1, 0.0, "shear deterministic after load")
	_ok(absf(EnvFieldClass.shear(15.0, 135.0, 6.05) - sh1) > 1e-9, "shear changes across days")
	await _free_game(gr)
