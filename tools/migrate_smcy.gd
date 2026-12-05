class_name PackMigrator
extends RefCounted
## 一次性迁移：assets/icons/SMCY1.3（旧 index.json，v7）→ resources/SMCY1.3（v8 新格式）。
## 不删除旧包；迁移后用 ResourcePacks 验证每个旧 ID 都能解析。

const ResourcePacksClass := preload("res://scripts/ResourcePacks.gd")
const OLD_ROOT := "res://assets/icons/SMCY1.3"
const NEW_ROOT := "res://resources/SMCY1.3"


static func run() -> Dictionary:
	var result := {"copied": 0, "failed": 0, "missing": [], "pack": "SMCY1.3"}
	var old_index_text := FileAccess.get_file_as_string(OLD_ROOT.path_join("index.json"))
	var parsed: Variant = JSON.parse_string(old_index_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		result["error"] = "旧 index.json 解析失败"
		return result
	var rootd: Dictionary = parsed
	var objects: Array = []
	var raw_obj: Variant = rootd.get("object", rootd.get("objects", []))
	if typeof(raw_obj) == TYPE_ARRAY:
		objects = raw_obj
	elif typeof(raw_obj) == TYPE_DICTIONARY:
		for k in (raw_obj as Dictionary).keys():
			objects.append({str(k): (raw_obj as Dictionary)[k]})
	_make_dirs()
	for item in objects:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		for id in (item as Dictionary).keys():
			var old_rel := str((item as Dictionary)[id]).replace("\\", "/")
			var old_abs := OLD_ROOT.path_join(old_rel)
			if not FileAccess.file_exists(old_abs):
				result["failed"] = int(result["failed"]) + 1
				result["missing"].append(str(id))
				continue
			var new_rel := _new_rel(str(id), old_rel)
			if new_rel == "":
				result["failed"] = int(result["failed"]) + 1
				result["missing"].append(str(id))
				continue
			var new_abs := NEW_ROOT.path_join(new_rel)
			DirAccess.make_dir_recursive_absolute(new_abs.get_base_dir())
			var data := FileAccess.get_file_as_bytes(old_abs)
			var out := FileAccess.open(new_abs, FileAccess.WRITE)
			if out == null:
				result["failed"] = int(result["failed"]) + 1
				result["missing"].append(str(id))
				continue
			out.store_buffer(data)
			out.close()
			result["copied"] = int(result["copied"]) + 1
	_write_meta(rootd)
	ResourcePacksClass.clear_cache()
	# 验证：旧 ID 在新树里的解析结果
	var failed_ids: Array = []
	for item in objects:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		for id in (item as Dictionary).keys():
			if ResourcePacksClass.resolve("SMCY1.3", str(id)) == "":
				failed_ids.append(str(id))
	result["resolve_failed"] = failed_ids
	return result


static func _make_dirs() -> void:
	for sub in ["mainicon/icon/north", "mainicon/icon/south", "mainicon/sound",
			"mainicon/bgs", "landfall/icon", "landfall/sound", "particle",
			"music/titlescreen", "music/simulation", "front"]:
		DirAccess.make_dir_recursive_absolute(NEW_ROOT.path_join(sub))
	# 占位，保证空目录/字体区被保留
	var ph := FileAccess.open(NEW_ROOT.path_join("front/README.txt"), FileAccess.WRITE)
	if ph != null:
		ph.store_string("把 .ttf/.otf/.woff 字体放这里；没有则使用默认字体。\n")
		ph.close()
	# 封面占位图
	if not FileAccess.file_exists(NEW_ROOT.path_join("icon.png")):
		var img := Image.create(640, 360, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.09, 0.13, 0.2, 1.0))
		img.save_png(NEW_ROOT.path_join("icon.png"))


static func _new_rel(id: String, old_rel: String) -> String:
	var parts := id.split(".", false)
	if parts.size() < 2:
		return ""
	var base: String = parts[parts.size() - 1]
	var ext := old_rel.get_extension()
	var ext_s := "." + ext if ext != "" else ".ogv"
	if parts[0] == "mainicon" and parts.size() >= 3 and parts[1] == "icon":
		return "mainicon/icon/%s/%s%s" % [parts[2], base, ext_s]
	if parts[0] == "mainicon" and parts.size() >= 2:
		return "mainicon/%s/%s%s" % [parts[1], base, ext_s]
	if parts[0] == "landfall" and parts.size() >= 2:
		return "landfall/%s/%s%s" % [parts[1], base, ext_s]
	if parts[0] == "particle":
		return "particle/%s%s" % [base, ext_s]
	return ""


static func _write_meta(old_root: Dictionary) -> void:
	var pack := {
		"pack": {
			"version": 8,
			"icon": "icon.png",
			"title": "SMCY 1.3",
			"intro": "SMCY 1.3 数据包（由旧 index.json 迁移）。",
			"intro_right": "intro_right.txt",
		},
		"icon_type": str(old_root.get("type", "adv_extend")),
	}
	_write_text(NEW_ROOT.path_join("pack.json"), JSON.stringify(pack, "  "))
	var effects: Variant = old_root.get("effect", [])
	_write_text(NEW_ROOT.path_join("effects.json"), JSON.stringify(effects, "  "))
	var options := {"options": [
		{"title": "启用扩展图标", "objects": [
			"mainicon.icon.north.ts_plus", "mainicon.icon.north.c2_minus",
			"mainicon.icon.north.c3_minus", "mainicon.icon.north.c4_plus"]},
		{"title": "启用音乐", "objects": ["music.*"]},
		{"title": "启用视频特效", "objects": ["effect.*"]},
	]}
	_write_text(NEW_ROOT.path_join("options.json"), JSON.stringify(options, "  "))
	_write_text(NEW_ROOT.path_join("intro_right.txt"),
		"## SMCY 1.3\n\n这是迁移后的数据包说明文件，可自行修改。\n")


static func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()
