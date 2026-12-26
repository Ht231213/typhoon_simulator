extends RefCounted
## 1.3.1-beta.3 stage1：实验预设（分享「同一初始条件」）的显式 JSON DTO。
## 字段：seed / 起始日期 / mean_sst / 固定季节状态 / 模式 / auto / season / 规则版本 / 路径点(lonlat)。
## 只描述初始条件；局中完整状态用 TyphoonSim.create_snapshot()。
const AtomicJsonClass := preload("res://scripts/AtomicJson.gd")
const FORMAT_NAME := "typhoon-preset"
const FORMAT_VERSION := 1


static func capture(sim) -> Dictionary:
	var sd: Dictionary = sim._session_start
	var fixed := bool(sd.get("fixed_season", false))
	var fixed_month := int(sd.get("fixed_month", 1))
	if fixed_month < 1 or fixed_month > 12:
		fixed_month = 1
	var paths: Array = []
	var paths_world: Array = []
	if not bool(sd.get("auto", false)):
		for storm in sim.storms:
			var arr: Array = []
			var warr: Array = []
			for wp in storm.waypoints:
				var ll: Vector2 = Const.lonlat_from_uv(Const.uv_from_world(wp))
				arr.append([float(ll.x), float(ll.y)])
				warr.append([float(wp.x), float(wp.y)])
			if arr.size() >= 2:
				paths.append(arr)
				paths_world.append(warr)
	return {
		"format": FORMAT_NAME,
		"format_version": FORMAT_VERSION,
		"rules_version": Const.RULES_VERSION,
		"created_at": Time.get_datetime_string_from_system(),
		"seed": str(sd.get("seed", sim.master_seed)),
		"start": {"month": int(sd.get("month", 1)), "day": int(sd.get("day", 1))},
		"mean_sst": float(sd.get("mean_sst", 0.0)),
		"fixed_season": fixed,
		"fixed_month": fixed_month,
		"mode": str(sd.get("mode", "single")),
		"auto": bool(sd.get("auto", false)),
		"season": bool(sd.get("season", false)),
		"paths": paths,
		# 精确回放用：与 paths 同形的世界 px 坐标（float32 原值，避免 lonlat 往返丢最后几位）
		"paths_world": paths_world,
	}


static func _num(v: Variant) -> bool:
	return (typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT) and is_finite(float(v))


static func validate(d: Variant) -> Dictionary:
	if typeof(d) != TYPE_DICTIONARY:
		return {"ok": false, "error": "预设根节点不是 object"}
	var x: Dictionary = d
	if str(x.get("format", "")) != FORMAT_NAME:
		return {"ok": false, "error": "不是 typhoon-preset（format 不对）"}
	var fv: Variant = x.get("format_version", null)
	if not _num(fv) or int(fv) != FORMAT_VERSION:
		return {"ok": false, "error": "不支持的预设 format_version：%s（当前支持 %d）" % [str(fv), FORMAT_VERSION]}
	if str(x.get("rules_version", "")) != Const.RULES_VERSION:
		return {"ok": false, "error": "规则版本不匹配（预设 %s / 当前 %s）——拒绝加载，避免把不同物理混在一起" % [
			str(x.get("rules_version", "")), Const.RULES_VERSION]}
	# seed：十进制字符串（或整数）
	var seedv: Variant = x.get("seed", null)
	if typeof(seedv) == TYPE_STRING:
		if not str(seedv).strip_edges().is_valid_int() or str(seedv).strip_edges().to_int() < 0:
			return {"ok": false, "error": "seed 不是非负十进制整数"}
	elif typeof(seedv) == TYPE_INT or typeof(seedv) == TYPE_FLOAT:
		if not _num(seedv) or int(seedv) < 0:
			return {"ok": false, "error": "seed 非法"}
	else:
		return {"ok": false, "error": "缺少 seed"}
	var st: Variant = x.get("start", null)
	if typeof(st) != TYPE_DICTIONARY:
		return {"ok": false, "error": "缺少 start{month,day}"}
	var m := int((st as Dictionary).get("month", 0))
	var day := int((st as Dictionary).get("day", 0))
	if m < 1 or m > 12:
		return {"ok": false, "error": "start.month 必须在 1..12"}
	if day < 1 or day > Const.days_in_month(m, 1):
		return {"ok": false, "error": "start.day 超出该月天数"}
	if not _num(x.get("mean_sst", null)) or float(x.get("mean_sst")) < -10.0 or float(x.get("mean_sst")) > 70.0:
		return {"ok": false, "error": "mean_sst 必须在 −10..70℃"}
	if typeof(x.get("fixed_season", null)) != TYPE_BOOL or typeof(x.get("auto", null)) != TYPE_BOOL \
			or typeof(x.get("season", null)) != TYPE_BOOL:
		return {"ok": false, "error": "fixed_season/auto/season 必须是 bool"}
	var fm := int(x.get("fixed_month", 0))
	if fm < 1 or fm > 12:
		return {"ok": false, "error": "fixed_month 必须在 1..12"}
	if not ["single", "multi"].has(str(x.get("mode", ""))):
		return {"ok": false, "error": "mode 必须是 single / multi"}
	if typeof(x.get("paths", null)) != TYPE_ARRAY:
		return {"ok": false, "error": "paths 必须是数组"}
	for pi in (x["paths"] as Array).size():
		var path_v: Variant = (x["paths"] as Array)[pi]
		if typeof(path_v) != TYPE_ARRAY or (path_v as Array).size() < 2:
			return {"ok": false, "error": "paths[%d] 必须是至少 2 点的数组" % pi}
		for pj in (path_v as Array).size():
			var pt: Variant = (path_v as Array)[pj]
			if typeof(pt) != TYPE_ARRAY or (pt as Array).size() != 2 \
					or not _num((pt as Array)[0]) or not _num((pt as Array)[1]):
				return {"ok": false, "error": "paths[%d][%d] 不是 [lon,lat]" % [pi, pj]}
			var lon := float((pt as Array)[0])
			var lat := float((pt as Array)[1])
			if lat < -90.0 or lat > 90.0 or lon < -180.0 or lon > 360.0:
				return {"ok": false, "error": "paths[%d][%d] 经纬度越界" % [pi, pj]}
	# paths_world 可选（新导出带；精确回放）；若存在则形状必须与 paths 一致
	if x.has("paths_world"):
		if typeof(x["paths_world"]) != TYPE_ARRAY or (x["paths_world"] as Array).size() != (x["paths"] as Array).size():
			return {"ok": false, "error": "paths_world 形状不对"}
		for pi2 in (x["paths_world"] as Array).size():
			var wpv: Variant = (x["paths_world"] as Array)[pi2]
			var lpv: Variant = (x["paths"] as Array)[pi2]
			if typeof(wpv) != TYPE_ARRAY or (wpv as Array).size() != (lpv as Array).size():
				return {"ok": false, "error": "paths_world[%d] 形状不对" % pi2}
			for pj2 in (wpv as Array).size():
				var pt2: Variant = (wpv as Array)[pj2]
				if typeof(pt2) != TYPE_ARRAY or (pt2 as Array).size() != 2 \
						or not _num((pt2 as Array)[0]) or not _num((pt2 as Array)[1]):
					return {"ok": false, "error": "paths_world[%d][%d] 不是 [x,y]" % [pi2, pj2]}
	return {"ok": true, "error": ""}


static func is_valid(d: Variant) -> bool:
	return bool(validate(d).get("ok", false))


static func _dict_validator(d: Variant) -> bool:
	return typeof(d) == TYPE_DICTIONARY


static func export_file(path: String, sim) -> Dictionary:
	var d := capture(sim)
	var v := validate(d)
	if not bool(v.get("ok", false)):
		return v
	var w := AtomicJsonClass.write_json(path, d, Callable(load("res://scripts/ExperimentPreset.gd"), "is_valid"))
	if not bool(w.get("ok", false)):
		return {"ok": false, "error": "预设写入失败：" + str(w.get("error", ""))}
	return {"ok": true, "error": "", "data": d}


static func import_file(path: String) -> Dictionary:
	var r := AtomicJsonClass.read_json(path, Callable(load("res://scripts/ExperimentPreset.gd"), "_dict_validator"))
	if not bool(r.get("ok", false)):
		return {"ok": false, "error": str(r.get("error", "预设读取失败")), "from_backup": false}
	var v := validate(r.get("data", {}))
	if not bool(v.get("ok", false)):
		return {"ok": false, "error": str(v.get("error", "预设校验失败")), "from_backup": bool(r.get("from_backup", false))}
	return {
		"ok": true, "error": str(r.get("error", "")), "data": r.get("data", {}),
		"from_backup": bool(r.get("from_backup", false)),
	}


## 把预设里的 lonlat 路径转成世界坐标 PackedVector2Array（供 Game.pending_preset_paths）
static func to_world_paths(d: Dictionary) -> Array:
	var out: Array = []
	var has_world: bool = d.has("paths_world") and typeof(d["paths_world"]) == TYPE_ARRAY \
		and (d["paths_world"] as Array).size() == (d.get("paths", []) as Array).size()
	var src: Array = (d.get("paths_world", []) as Array) if has_world else (d.get("paths", []) as Array)
	for pi in src.size():
		var pw := PackedVector2Array()
		var path_v: Array = src[pi] as Array
		for pi2 in path_v.size():
			var pt: Array = path_v[pi2] as Array
			if has_world:
				pw.append(Vector2(float(pt[0]), float(pt[1])))
			else:
				pw.append(Const.world_from_uv(Const.uv_from_lonlat(float(pt[0]), float(pt[1]))))
		if pw.size() >= 2:
			out.append(pw)
	return out


## 应用预设中影响 GameSettings 的初始条件（模式/auto/season 由开始面板控件决定，确认时写 Game）。
static func apply_settings(d: Dictionary, persist_master_seed: bool = true) -> void:
	GameSettings.set_sim_sst(float(d.get("mean_sst", 0.0)))
	GameSettings.set_season_fixed(bool(d.get("fixed_season", false)))
	GameSettings.set_season_fixed_month(clampi(int(d.get("fixed_month", 1)), 1, 12))
	var st: Dictionary = d.get("start", {})
	GameSettings.start_month = clampi(int(st.get("month", 1)), 1, 12)
	GameSettings.start_day = clampi(int(st.get("day", 1)), 1, Const.days_in_month(GameSettings.start_month, 1))
	if persist_master_seed:
		GameSettings.set_master_seed_text(str(d.get("seed", "")))
	else:
		GameSettings.master_seed_text = str(d.get("seed", ""))
	Game.pending_preset_paths = to_world_paths(d)
