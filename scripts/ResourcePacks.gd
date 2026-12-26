class_name ResourcePacks
extends RefCounted
## 新版数据包加载器（2026-12-05，version=8；不兼容旧 assets/icons 格式）。
##
## resources/<包名>/
##   pack.json / effects.json / options.json
##   mainicon/icon/north/*.ogv, mainicon/sound/*.ogg, mainicon/bgs/*.ogg
##   landfall/icon/*.ogv, landfall/sound/*.ogg, particle/*.ogv
##   music/titlescreen/*.ogg, music/simulation/*.ogg
##   front/*.ttf|otf
##
## ID → 路径不写死：扫描实际文件树反推 ID，例如：
##   mainicon/icon/north/c5.ogv → mainicon.icon.north.c5
##   mainicon/sound/c4.ogg      → mainicon.sound.c4
##   landfall/icon/d.ogv        → landfall.icon.d
##   particle/eri.ogv            → particle.eri
## music 是目录级（titlescreen/simulation），随机取文件，不是 ID。

const PACK_ROOT_RES := "res://resources"
const PACK_VERSION := 9
const META_FILES := ["pack.json", "effects.json", "options.json"]


static func pack_dir() -> String:
	# 资源包不打包进 pck：导出版只读 exe 同目录 resources
	if not OS.has_feature("editor"):
		var ext := OS.get_executable_path().get_base_dir().path_join("resources")
		if DirAccess.dir_exists_absolute(ext):
			return ext
		return PACK_ROOT_RES
	return PACK_ROOT_RES


## 首次启动（导出版）：确保 exe 同目录的 resources 文件夹存在 —— 用户把资源包解压到这里。
## 编辑器里 res://resources 本来就有，不用建。
static func ensure_pack_dir() -> void:
	if OS.has_feature("editor"):
		return
	var ext := OS.get_executable_path().get_base_dir().path_join("resources")
	if not DirAccess.dir_exists_absolute(ext):
		DirAccess.make_dir_recursive_absolute(ext)


static func pack_root(pack: String) -> String:
	if pack_dir() == "":
		return PACK_ROOT_RES
	return pack_dir().path_join(pack)


## 所有含 pack.json 的包名（按名字排序）；external resources 缺失时兜底 Default
static func pack_names() -> Array[String]:
	var out: Array[String] = []
	var root := pack_dir()
	if root == "":
		return ["Default"]
	var d := DirAccess.open(root)
	if d == null:
		return ["Default"]
	for sub in d.get_directories():
		if FileAccess.file_exists(root.path_join(sub).path_join("pack.json")):
			out.append(sub)
	out.sort()
	if not out.has("Default"):
		out.insert(0, "Default")
	return out


## 解析 pack.json 里的 pack 段；失败返回容错默认
static func _load_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var text := FileAccess.get_file_as_string(path)
	return JSON.parse_string(text)


static func load_meta(pack: String) -> Dictionary:
	if _meta_cache.has(pack):
		return _meta_cache[pack]
	var root := pack_root(pack)
	var meta := {
		"name": pack, "version": PACK_VERSION,
		"title": pack, "intro": "", "image": "", "intro_right": "",
	}
	if pack == "" or root == "":
		return meta
	var raw: Variant = _load_json(root.path_join("pack.json"))
	if typeof(raw) != TYPE_DICTIONARY:
		return meta
	var rd: Dictionary = raw
	var p: Variant = rd.get("pack", {})
	if typeof(p) == TYPE_DICTIONARY:
		var pd: Dictionary = p
		meta["version"] = int(pd.get("version", PACK_VERSION))
		meta["title"] = str(pd.get("title", pack))
		meta["intro"] = str(pd.get("intro", ""))
		meta["image"] = str(pd.get("icon", ""))
		meta["intro_right"] = str(pd.get("intro_right", ""))
	_meta_cache[pack] = meta
	return meta


## effects.json：兼容数组 [{ID:{...}}] 或 {"effect":[...]} → {ID: {props}}
static func load_effects(pack: String) -> Dictionary:
	if _effects_cache.has(pack):
		return _effects_cache[pack]
	var raw: Variant = _load_json(pack_root(pack).path_join("effects.json"))
	var arr: Array = []
	if typeof(raw) == TYPE_ARRAY:
		arr = raw
	elif typeof(raw) == TYPE_DICTIONARY and typeof((raw as Dictionary).get("effect")) == TYPE_ARRAY:
		arr = (raw as Dictionary)["effect"]
	var out := {}
	for item in arr:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		for id in (item as Dictionary).keys():
			var props: Variant = (item as Dictionary)[id]
			if typeof(props) == TYPE_DICTIONARY:
				if not out.has(str(id)):
					out[str(id)] = []
				(out[str(id)] as Array).append(props)
	_effects_cache[pack] = out
	return out


## options.json 容错解析：标准 JSON 失败时用正则救回 title/objects
static func load_options(pack: String) -> Array[Dictionary]:
	if _options_cache.has(pack):
		return _options_cache[pack]
	var text := ""
	var path := pack_root(pack).path_join("options.json")
	if FileAccess.file_exists(path):
		text = FileAccess.get_file_as_string(path)
	var opts := parse_options_text(text)
	_options_cache[pack] = opts
	return opts


static func parse_options_text(text: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	# 1.3.2-stage0：空 options.json（或纯空白）直接当没有选项，不喂给 JSON.parse_string
	# （否则每次启动都报 JSON ERROR: Unexpected EOF）。
	if text.strip_edges() == "":
		return out
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) == TYPE_DICTIONARY:
		var raw: Variant = (parsed as Dictionary).get("options", [])
		if typeof(raw) == TYPE_ARRAY:
			for item in raw:
				if typeof(item) == TYPE_DICTIONARY:
					var d: Dictionary = item
					if d.has("title"):
						out.append({
							"title": str(d.get("title", "")),
							"objects": _to_string_array(d.get("objects", [])),
							# 2026-12-20：可选 default（没存过时用）；缺省 true（旧行为）
							"default": bool(d.get("default", true)),
						})
			if not out.is_empty():
				return out
	# 容错：从原文里抓每个 "title" ... "objects" 列表（附带可选 default）
	var re := RegEx.new()
	re.compile('"title"\\s*:\\s*"([^"]*)"[\\s\\S]*?"objects"\\s*:\\s*\\[([\\s\\S]*?)\\](?:\\s*,\\s*"default"\\s*:\\s*(true|false))?')
	for m in re.search_all(text):
		var objs: Array[String] = []
		var obj_text := m.get_string(2)
		var re2 := RegEx.new()
		re2.compile('"([^"]+)"')
		for mm in re2.search_all(obj_text):
			objs.append(mm.get_string(1))
		var def_val := true
		var ds := m.get_string(3)
		if ds != "":
			def_val = ds == "true"
		out.append({"title": m.get_string(1), "objects": objs, "default": def_val})
	return out


static func _to_string_array(v: Variant) -> Array[String]:
	var out: Array[String] = []
	if typeof(v) == TYPE_STRING:
		out.append(str(v))
	elif typeof(v) == TYPE_ARRAY:
		for x in v:
			out.append(str(x))
	return out


# ------------------------- 文件树 → ID 索引 -------------------------

static func _ext_for_token(tokens: PackedStringArray) -> String:
	# 只在路径规则无法判断时使用；实际扫描优先用真实扩展名
	if tokens.size() >= 2 and tokens[1] == "icon":
		return ".ogv"
	if tokens.size() >= 2 and (tokens[1] == "sound" or tokens[1] == "bgs"):
		return ".ogg"
	if tokens.size() >= 1 and tokens[0] == "particle":
		return ".ogv"
	return ".ogv"


## 递归扫描包内文件，反推 ID → 绝对路径
static func build_id_index(pack: String) -> Dictionary:
	var index := {}
	var root := pack_root(pack)
	_scan_dir(root, root, index)
	return index


static func _scan_dir(root: String, dir: String, index: Dictionary) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		if f.ends_with(".import") or f in META_FILES:
			continue
		var abs := dir.path_join(f)
		var rel := abs.replace(root.path_join(""), "")
		if rel.begins_with("music/") or rel.begins_with("front/") or rel.begins_with("resources/"):
			continue
		var id := _path_to_id(rel)
		if id != "":
			index[id] = abs
	for sub in d.get_directories():
		_scan_dir(root, dir.path_join(sub), index)


## 相对路径 → ID；不认识的返回 ""
static func _path_to_id(rel: String) -> String:
	var parts := rel.replace("\\", "/").split("/", false)
	if parts.size() < 2:
		return PACK_ROOT_RES
	var filename: String = parts[parts.size() - 1]
	var dot := filename.rfind(".")
	var base := filename if dot < 0 else filename.substr(0, dot)
	var ext := "" if dot < 0 else filename.substr(dot)
	parts.remove_at(parts.size() - 1)
	if parts[0] == "mainicon":
		# mainicon/icon/north/c5.ogv / mainicon/sound/c5.ogg / mainicon/bgs/c4.ogg
		if parts.size() >= 3 and parts[1] == "icon":
			return ".".join([parts[0], parts[1], parts[2], base])
		if parts.size() >= 2 and (parts[1] == "sound" or parts[1] == "bgs"):
			return ".".join([parts[0], parts[1], base])
		return _join_id(parts, base)
	if parts[0] == "landfall":
		if parts.size() >= 2:
			return ".".join([parts[0], parts[1], base])
		return _join_id(parts, base)
	if parts[0] == "particle":
		return "particle." + base
	return _join_id(parts, base)


static func _join_id(parts: PackedStringArray, base: String) -> String:
	var arr: Array[String] = []
	for p in parts:
		arr.append(p)
	arr.append(base)
	return ".".join(arr)


# ------------------------- ID → 路径 -------------------------

static var _index_cache: Dictionary = {}
static var _meta_cache: Dictionary = {}
static var _effects_cache: Dictionary = {}
static var _options_cache: Dictionary = {}
static var _colors_cache: Dictionary = {}


static func id_index(pack: String) -> Dictionary:
	if _index_cache.has(pack):
		return _index_cache[pack]
	var idx := build_id_index(pack)
	_index_cache[pack] = idx
	return idx


static func clear_cache() -> void:
	_index_cache.clear()
	_meta_cache.clear()
	_effects_cache.clear()
	_options_cache.clear()
	_colors_cache.clear()


## 解析 ID → 绝对/res 路径；**找不到返回 ""**。
## ⚠ 这是「资源到底在不在」的唯一判定入口：has()/video()/image()/audio() 都必须用它。
## 2026-12-06 修复：以前失败也返回 PACK_ROOT_RES（"res://resources"），导致
##   has() 恒为 true → 资源包在 155~300 kt 会选中**根本不存在的**扩展图标 ID
##   （如 mainicon.icon.north.c5_170），effect_for() 查不到该 ID → 170+ kt 的
##   hue_shift=-50 蓝白色相特效整条链路断掉（current_icon_id 回不到 c5）。
static func _resolve_id(pack: String, id: String) -> String:
	if pack == "" or id == "":
		return ""
	var cached: Dictionary = id_index(pack)
	if cached.has(id):
		return str(cached[id])
	# 回退：按规则拼路径（扫描索引未命中时）
	var parts := id.split(".", false)
	if parts.is_empty():
		return ""
	var root := pack_root(pack)
	var base := parts[parts.size() - 1]
	var dirs := parts.slice(0, parts.size() - 1)
	var ext := _ext_for_token(parts)
	var candidate := root.path_join("/".join(dirs)).path_join(base + ext)
	if FileAccess.file_exists(candidate):
		return candidate
	return ""


## 解析 ID → 路径；找不到时返回 PACK_ROOT_RES（历史兜底语义，调用方若需判断存在性用 has()）
static func resolve(pack: String, id: String) -> String:
	var p := _resolve_id(pack, id)
	return p if p != "" else PACK_ROOT_RES


# ------------------------- 区域检测 -------------------------

static func has_icons(pack: String) -> bool:
	return DirAccess.dir_exists_absolute(pack_root(pack).path_join("mainicon").path_join("icon"))


static func has_music(pack: String) -> bool:
	return not music_files(pack, "titlescreen").is_empty() \
		or not music_files(pack, "simulation").is_empty()


## 目录下所有音频文件（随机曲目用）
static func music_files(pack: String, kind: String) -> Array[String]:
	var out: Array[String] = []
	var dir := pack_root(pack).path_join("music").path_join(kind)
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.ends_with(".ogg") or f.ends_with(".wav") or f.ends_with(".mp3"):
			out.append(dir.path_join(f))
	out.sort()
	return out


static func font_files(pack: String) -> Array[String]:
	var out: Array[String] = []
	var dir := pack_root(pack).path_join("front")
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		var lf := f.to_lower()
		if lf.ends_with(".ttf") or lf.ends_with(".otf") or lf.ends_with(".woff") or lf.ends_with(".woff2") or lf.ends_with(".ttc"):
			out.append(dir.path_join(f))
	out.sort_custom(func(a: String, b: String) -> bool:
		return a.get_file().to_lower() < b.get_file().to_lower())
	return out

# ------------------------- 兼容旧 IconPacks API（调用点迁移用） -------------------------

static func objects(pack: String) -> Dictionary:
	var out := {}
	for id in id_index(pack).keys():
		out[id] = {"path": id_index(pack)[id]}
	return out


static func has(pack: String, id: String) -> bool:
	return _resolve_id(pack, id) != ""


static func entry(pack: String, id: String) -> Dictionary:
	var p := _resolve_id(pack, id)
	return {} if p == "" else {"path": p}


static func path_of(pack: String, id: String) -> String:
	return _resolve_id(pack, id)


static func first_id(pack: String) -> String:
	for k in id_index(pack).keys():
		return str(k)
	return ""


static func icon_size(pack: String) -> float:
	var raw: Variant = _load_json(pack_root(pack).path_join("pack.json"))
	if typeof(raw) == TYPE_DICTIONARY:
		return float((raw as Dictionary).get("icon_size", 0.0))
	return 0.0


static func version_ok(pack: String) -> bool:
	return int(load_meta(pack).get("version", PACK_VERSION)) <= PACK_VERSION


static func has_tier_variants(pack: String) -> bool:
	for id in ["mainicon.icon.north.ts_plus", "mainicon.icon.north.c2_minus",
			"mainicon.icon.north.c3_minus", "mainicon.icon.north.c4_plus"]:
		if has(pack, id):
			return true
	return false


static func effect_for(pack: String, id: String, kt: float) -> Dictionary:
	if not effects_enabled(pack):
		return {}
	var effs := load_effects(pack)
	if not effs.has(id):
		return {}
	var best := {}
	var fallback := {}
	for e in effs[id]:
		var ed: Dictionary = e
		var speed := float(ed.get("speed", -1.0))
		if speed < 0.0:
			if fallback.is_empty():
				fallback = ed
			continue
		if kt >= speed and (best.is_empty() or speed > float(best.get("speed", -1.0))):
			best = ed
	return best if not best.is_empty() else fallback


static func _load_video(path: String) -> VideoStream:
	if path.begins_with("res://"):
		return load(path) as VideoStream
	var v := VideoStreamTheora.new()
	v.file = path
	return v


static func _load_texture(path: String) -> Texture2D:
	if path.begins_with("res://"):
		var t := load(path) as Texture2D
		if t != null:
			return t
		# 未经过 import 的 res 文件（开发期直接拷入 resources/ 的 png，如 1D LUT 图）
		# → 按磁盘文件读，保证数据包新增图片无需重启编辑器导入
		var gp := ProjectSettings.globalize_path(path)
		var gimg := Image.new()
		if gimg.load(gp) == OK:
			return ImageTexture.create_from_image(gimg)
		return null
	var img := Image.new()
	if img.load(path) != OK:
		return null
	return ImageTexture.create_from_image(img)


static func _load_audio(path: String) -> AudioStream:
	if path.begins_with("res://"):
		if ResourceLoader.exists(path):
			var st := load(path) as AudioStream
			if st != null:
				return st
		# 未经过 import 的 res 文件（开发期直接拷入 resources/）→ 按磁盘文件读
		path = ProjectSettings.globalize_path(path)
	var ext := path.get_extension().to_lower()
	if ext == "ogg":
		return AudioStreamOggVorbis.load_from_file(path)
	if ext == "wav":
		return AudioStreamWAV.load_from_file(path)
	return null


static func video(pack: String, id: String) -> VideoStream:
	var abs := _resolve_id(pack, id)
	return null if abs == "" else _load_video(abs)


static func image(pack: String, id: String) -> Texture2D:
	var abs := _resolve_id(pack, id)
	return null if abs == "" else _load_texture(abs)


static func audio(pack: String, id: String) -> AudioStream:
	var abs := _resolve_id(pack, id)
	return null if abs == "" else _load_audio(abs)

## 按绝对路径加载音频（music 目录随机取曲用）
static func load_audio_file(path: String) -> AudioStream:
	if path == "":
		return null
	return _load_audio(path)


## 加载 pack 的 front/ 字体（先只返回 Font，不自动应用）
static func load_fonts(pack: String) -> Array[Font]:
	var out: Array[Font] = []
	for path in font_files(pack):
		var f := FontFile.new()
		var err := f.load_dynamic_font(path)
		if err == OK:
			out.append(f)
	return out

# ------------------------- line.json -------------------------

## colors.json：{"line":[{id,color,style}], "name":{top,bottom,kt}}
static func load_colors(pack: String) -> Dictionary:
	if _colors_cache.has(pack):
		return _colors_cache[pack]
	var raw: Variant = _load_json(pack_root(pack).path_join("colors.json"))
	var out: Dictionary = raw if typeof(raw) == TYPE_DICTIONARY else {}
	_colors_cache[pack] = out
	return out


## 轨迹线：{icon_id: [ {color, dashed, min_kt, max_kt}, ... ]}
## 2026-12-06：同一图标 ID 可以有多条「分档」条目（1.3 配色表 15 类里 C5 有
##   137~154 / 155~169 / 170+ 三档、EX 有 34~64 / 64+ 两档，但图标 ID 只有 c5 / ex）。
##   · min_kt：生效风速下限（含）；省略 = 无下限
##   · max_kt：生效风速上限（不含）；省略 = 无上限
##   取色/线型时按当前 kt 选「min_kt 最大且命中区间」的那条（见 line_for）。
static func load_lines(pack: String) -> Dictionary:
	var raw := load_colors(pack)
	var arr: Array = []
	if typeof(raw.get("line")) == TYPE_ARRAY:
		arr = raw["line"]
	var out := {}
	for item in arr:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = item
		var style := str(d.get("style", "")).strip_edges()
		var dashed := style == "虚线" or style.to_lower() == "dashed"
		var min_kt := float(d.get("min_kt", -1.0))
		var max_kt := float(d.get("max_kt", -1.0))
		if d.has("id"):
			var id := str(d.get("id", ""))
			var col := _parse_color(str(d.get("color", "")))
			if id != "" and col.a > 0.0:
				_append_line_band(out, id, col, dashed, min_kt, max_kt)
			continue
		# 兼容旧写法：{ "<id>": "<color>", "style": "..." }
		for k in d.keys():
			var key := str(k)
			if key == "style" or key == "min_kt" or key == "max_kt":
				continue
			var col2 := _parse_color(str(d[k]))
			if col2.a > 0.0:
				_append_line_band(out, key, col2, dashed, min_kt, max_kt)
	return out


static func _append_line_band(out: Dictionary, id: String, col: Color,
		dashed: bool, min_kt: float, max_kt: float) -> void:
	if not out.has(id):
		out[id] = []
	(out[id] as Array).append({
		"color": col, "dashed": dashed, "min_kt": min_kt, "max_kt": max_kt,
	})


## 取某图标 ID 在当前 kt 下的线条规格：{color, dashed}（找不到返回 {}）。
## kt < 0 表示不按风速分档（旧调用/未知风速）→ 取该 ID 的第一条。
static func line_for(pack: String, icon_id: String, kt := -1.0) -> Dictionary:
	if pack == "" or pack == "Default":
		return {}
	var bands: Variant = load_lines(pack).get(icon_id, [])
	if typeof(bands) != TYPE_ARRAY or (bands as Array).is_empty():
		return {}
	if kt < 0.0:
		return bands[0]
	var best: Dictionary = {}
	var best_min := -1.0e20
	var best_has_max := false
	for b in bands:
		var bd: Dictionary = b
		var lo := float(bd.get("min_kt", -1.0))
		var hi := float(bd.get("max_kt", -1.0))
		if lo >= 0.0 and kt < lo:
			continue
		if hi >= 0.0 and kt >= hi:
			continue
		var lo_key := lo if lo >= 0.0 else -1.0e19
		var has_max := hi >= 0.0
		if best.is_empty() or lo_key > best_min \
				or (lo_key == best_min and has_max and not best_has_max):
			best = bd
			best_min = lo_key
			best_has_max = has_max
	if best.is_empty():
		return {}
	return {"color": best.get("color"), "dashed": bool(best.get("dashed", false))}


static func _hex_array(v: Variant) -> Array[Color]:
	var out: Array[Color] = []
	if typeof(v) == TYPE_ARRAY:
		for x in v:
			var c := _parse_color(str(x))
			if c.a > 0.0:
				out.append(c)
	return out


## 名称色表：kind = "top"/"bottom"；kt 查 8 档
static func name_color(pack: String, kind: String, kt: float) -> Color:
	var raw := load_colors(pack)
	var nm: Variant = raw.get("name", {})
	if typeof(nm) != TYPE_DICTIONARY:
		return Color(0, 0, 0, 0)
	var nd: Dictionary = nm
	var cols := _hex_array(nd.get(kind, []))
	if cols.is_empty():
		return Color(0, 0, 0, 0)
	var kts: Array = nd.get("kt", [])
	var idx := 0
	if kts is Array:
		for i in kts.size():
			if kt >= float(kts[i]):
				idx = i
	return cols[clampi(idx, 0, cols.size() - 1)]


static func _parse_color(text: String) -> Color:
	var t := text.strip_edges()
	if t == "":
		return Color(0, 0, 0, 0)
	if t.begins_with("#"):
		return Color.html(t)
	if t.to_upper().begins_with("RGB"):
		var nums := t.replace("RGB", "").replace("(", "").replace(")", "").split(",", false)
		if nums.size() >= 3:
			return Color8(clampi(int(nums[0]), 0, 255), clampi(int(nums[1]), 0, 255),
				clampi(int(nums[2]), 0, 255))
	return Color(0, 0, 0, 0)

## options.json 是否允许某个 token（如 colors 用 "color.*"、effects 用 "effect.*"）
## 未定义该 option → 允许；定义了但用户取消勾选 → 禁止。
static func option_allows(pack: String, token: String) -> bool:
	if pack == "":
		return true
	for opt in load_options(pack):
		var objects: Array = opt.get("objects", [])
		var matched := false
		for obj in objects:
			var s := str(obj)
			if s == token:
				matched = true
			elif s.ends_with("*") and token.begins_with(s.substr(0, s.length() - 1)):
				matched = true
		if matched and not GameSettings.pack_option_enabled(pack, str(opt.get("title", ""))):
			return false
	return true


static func colors_enabled(pack: String) -> bool:
	return option_allows(pack, "color")


static func effects_enabled(pack: String) -> bool:
	return option_allows(pack, "effect")

## 应用资源包字体到全局 ThemeDB（带默认字体 fallback，避免中文缺字方块）
static var _base_theme_font: Font = null
static var _pack_font: Font = null
static var _font_hook_installed := false
## 默认主字体：优先选非 Noto 的资源包字体（Noto 只作 fallback）
static func default_font_file(pack: String) -> String:
	var files := font_files(pack)
	for f in files:
		if not f.get_file().to_lower().begins_with("noto"):
			return f.get_file()
	return files[0].get_file() if not files.is_empty() else ""


static func apply_pack_font(pack: String, preferred := "") -> void:
	var fonts := load_fonts(pack)
	if fonts.is_empty():
		if _base_theme_font != null:
			ThemeDB.fallback_font = _base_theme_font
		return
	if _base_theme_font == null:
		_base_theme_font = ThemeDB.fallback_font
	var f := fonts[0]
	if preferred == "":
		preferred = default_font_file(pack)
	if preferred != "":
		var files := font_files(pack)
		for i in mini(files.size(), fonts.size()):
			if files[i].get_file() == preferred:
				f = fonts[i]
				break
	var fallbacks: Array[Font] = []
	for i in range(0, fonts.size()):
		if fonts[i] == f:
			continue
		fallbacks.append(fonts[i])
	if _base_theme_font != null and _base_theme_font != f:
		fallbacks.append(_base_theme_font)
	f.fallbacks = fallbacks
	ThemeDB.fallback_font = f
	_pack_font = f
	f.multichannel_signed_distance_field = true
	f.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	f.msdf_pixel_range = 8
	f.msdf_size = 48
	f.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	var th: Theme = load("res://assets/theme/main_theme.tres").duplicate(true)
	th.default_font = f
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.root.theme = th
		var cs := tree.current_scene
		if cs is Control:
			(cs as Control).theme = th
		_apply_font_to_controls(tree.root, f)
		if not _font_hook_installed:
			_font_hook_installed = true
			tree.node_added.connect(_on_ui_node_added_font)


static func _apply_font_to_controls(node: Node, f: Font) -> void:
	if node is Control and not (node is Window):
		(node as Control).add_theme_font_override("font", f)
		(node as Control).queue_redraw()
	for c in node.get_children():
		_apply_font_to_controls(c, f)


static func _on_ui_node_added_font(node: Node) -> void:
	if _pack_font != null:
		_apply_font_to_controls(node, _pack_font)