extends Node

const AtomicJson := preload("res://scripts/AtomicJson.gd")
## [autoload: Game] 一局游戏的状态、设置、存档。
##
## 负责三件事：
##   ① 保存「玩家在开始菜单选的设置」，让场景切换后还能读到
##   ② 一局模拟里的统计数据（台风战报列表、总 ACE）
##   ③ 把 ACE 成绩写入游戏目录下的 saves/

## 存档读写错误（1.3.1-beta.3 stage1）：UI 可连接这个信号显示；也会存在 last_save_error。
signal save_error(message: String)
var last_save_error := ""
var last_save_from_backup := false
## 1.3.1-beta.3 stage1：开始面板导入的实验预设暂存（开局由 TyphoonSim 消费）
var pending_preset_paths: Array = []
## 1.3.1-beta.3 stage1：标题「读取进度」/暂停读取：重载 GameRoot 后由 TyphoonSim 消费
var pending_snapshot: Dictionary = {}
## 读档来自 .bak 时的提示（由 TyphoonSim._ready 消费并 notice）
var pending_snapshot_warning := ""

# ============================ 设置 ============================
## 模拟模式。对应设置界面的下拉框。
enum Mode { MANUAL, AUTO, CINEMATIC }
var mode: Mode = Mode.MANUAL
## 风季模式：true = 只模拟 12 个月；false = 无限模拟
var season_mode := false
## 多台模式（2026-11-22 新增，标题画面「游戏模式」下拉选）：
##   false = 单台模式：同屏最多 1 场活跃台风（1.2.0 之前的行为）
##   true  = 多台模式：同屏最多 Const.MAX_ACTIVE_STORMS 场（⑤A-1 的行为）
## 和 mode / season_mode 一样是「一局」的属性，begin_session() 不清它。
var multi_mode := false


## 当前模式允许的同屏活跃台风上限：单台 1 / 多台 6。
## ⚠ 所有上限判断都走这个函数，不要再直接读 Const.MAX_ACTIVE_STORMS。
func max_active_storms() -> int:
	return Const.MAX_ACTIVE_STORMS if multi_mode else 1


## 兼容旧调用：手动/自动
var auto_mode: bool:
	get: return mode == Mode.AUTO
	set(value): mode = Mode.AUTO if value else Mode.MANUAL


func mode_name() -> String:
	match mode:
		Mode.AUTO: return "自动模式"
		Mode.CINEMATIC: return "电影模式"
	return "手动模式"


func mode_label() -> String:
	if mode == Mode.CINEMATIC:
		return "电影模式 + %s" % ("风季" if season_mode else "非风季")
	return "%s + %s + %s" % [
		"多台" if multi_mode else "单台",
		"自动" if mode == Mode.AUTO else "手动",
		"风季" if season_mode else "非风季",
	]


## 存档分类：单台/多台 × 手动/自动（2026-11-22 加多台）。
## ⚠ 旧存档只有「单台-手动 / 单台-自动」两类，读了照样能用（按 key 取值，不枚举）。
func save_category() -> String:
	return "%s-%s" % [
		"多台" if multi_mode else "单台",
		"自动" if mode == Mode.AUTO else "手动",
	]


# ============================ 一局的数据 ============================

## 一场台风的战报
class StormRecord extends RefCounted:
	var storm_name := ""
	var number_text := ""
	var peak_wind_kt := 0.0
	var min_pressure := 1000.0
	var ace := 0.0
	var start_day := 0.0
	var end_day := 0.0
	## 1.3.1-beta.2：累计存活天数（Storm.elapsed_days），不随改日期跳变。
	var duration_days := 0.0
	## 每场结束时生成的路径小图（相对 saves/ 的路径，如 "path_img/123_01.png"）；旧存档没有该字段。
	var path_image := ""
	## 1.3.1-beta.3 stage1：本场风暴自己的种子（十进制字符串存盘，防 JSON 丢精度）。
	var seed := 0
	## 本局是否出现过副热带子状态（列表显示 ST 用）
	var reached_st := false
	## 1.3.1-beta.3：生成该记录的规则版本。旧存档没有此字段 → 视为「旧规则」（不重算）。
	var rules_version := ""

	func to_dict() -> Dictionary:
		return {
			"name": storm_name,
			"number": number_text,
			"peak_kt": snappedf(peak_wind_kt, 0.01),
			"min_pressure": snappedf(min_pressure, 0.1),
			"ace": snappedf(ace, 0.0001),
			"start_day": snappedf(start_day, 0.01),
			"end_day": snappedf(end_day, 0.01),
			"duration_days": snappedf(duration_days, 0.01),
			"path_image": path_image,
			"reached_st": reached_st,
			"rules_version": rules_version,
			"seed": str(seed),
		}

	## 1.3.1-beta.3 stage1：快照/读取存档时显式读回；缺失字段用默认值（旧档兼容）。
	func from_dict(d: Dictionary) -> void:
		storm_name = str(d.get("name", storm_name))
		number_text = str(d.get("number", number_text))
		peak_wind_kt = float(d.get("peak_kt", peak_wind_kt))
		min_pressure = float(d.get("min_pressure", min_pressure))
		ace = float(d.get("ace", ace))
		start_day = float(d.get("start_day", start_day))
		end_day = float(d.get("end_day", end_day))
		duration_days = float(d.get("duration_days", duration_days))
		path_image = str(d.get("path_image", path_image))
		reached_st = bool(d.get("reached_st", reached_st))
		rules_version = str(d.get("rules_version", rules_version))
		seed = str(d.get("seed", "0")).to_int()

## 本局所有已结束的台风
var records: Array[StormRecord] = []
## 本局累计 ACE（每场台风「正常结束」时累加；点「停止模拟」的不计入）
var total_ace := 0.0
## 1.3.1-beta.3 stage1：本局主种子（由 TyphoonSim._ready 设置；旧 session 无此字段）。
var master_seed := 0
## 台风总计数：只统计「正常结束」的台风，与编号系统分开管理。
## 对应原工程的「台风名累计」，是命名/统计用的总场次。
## 它跨局累计（不随 begin_session 清零），点「停止模拟」的也不增加。
var storm_total := 0
## 台风名游标（对应原工程的「台风名累计」）
var name_cursor := Const.NAME_CURSOR_START
## 本局是否已经开始过
var session_active := false

## 本局存档条目的唯一时间戳（每场台风结束时原地更新这一条，不重复追加）
var _session_saved_at := 0

# ---- 编号计数器（两套独立计数，各自循环；1.3.1-beta.3 起**按洋区分开**）----
## 台风胚胎编号：90 → 99 → 90（每个洋区各一套，如 90W / 90C）
var depression_cursors: Dictionary = {}
## 热带风暴编号：1 → 99 → 1（每个洋区各一套；01W 与 01C 互不影响）
var storm_cursors: Dictionary = {}


## 每个洋区各自的编号游标重置到起点
func _reset_basin_cursors() -> void:
	depression_cursors.clear()
	storm_cursors.clear()
	for b in Const.BASIN_IDS:
		depression_cursors[b] = Const.DEPRESSION_NUMBER_START
		storm_cursors[b] = Const.STORM_NUMBER_START


func begin_session() -> void:
	records.clear()
	total_ace = 0.0
	name_cursor = Const.NAME_CURSOR_START
	_reset_basin_cursors()
	session_active = true
	# 每局有自己的存档条目时间戳；避免和旧存档里同秒条目撞车
	_session_saved_at = int(Time.get_unix_time_from_system())
	var used := {}
	var data := load_save()
	for list in (data.get("categories", {}) as Dictionary).values():
		for e in list:
			used[int(e.get("saved_at", -1))] = true
	while used.has(_session_saved_at):
		_session_saved_at += 1


## 取下一个台风胚胎编号（90–99 循环；按洋区各一套）
func next_depression_number(basin: String = "W") -> int:
	if not depression_cursors.has(basin):
		depression_cursors[basin] = Const.DEPRESSION_NUMBER_START
	var value := int(depression_cursors[basin])
	depression_cursors[basin] = value + 1
	if int(depression_cursors[basin]) > Const.DEPRESSION_NUMBER_END:
		depression_cursors[basin] = Const.DEPRESSION_NUMBER_START
	return value


## 取下一个热带风暴编号（1–99 循环；按洋区各一套）
func next_storm_number(basin: String = "W") -> int:
	if not storm_cursors.has(basin):
		storm_cursors[basin] = Const.STORM_NUMBER_START
	var value := int(storm_cursors[basin])
	storm_cursors[basin] = value + 1
	if int(storm_cursors[basin]) > Const.STORM_NUMBER_END:
		storm_cursors[basin] = Const.STORM_NUMBER_START
	return value


## 记录一场「正常结束」的台风：累计 ACE + 存入战报列表。
## 台风总计数由 TyphoonSim 在结束时 +1（与编号系统分开管理）。
## 本次要显示的台风列表。
## 默认只列「热带风暴级及以上」（1.3.1-beta.3 起用统一 TS 判据 `Const.is_tropical_storm`，
## 先 roundf 再比：33.4 / 33.5 是分界，不再用旧的 >=30kt 口径）；
## 打开「记录热带扰动和低压」（GameSettings.record_disturbances）后，
## 连未达 TS 的热带扰动/热带低压也一并列出。
## ⚠ 只影响列表显示，不影响 ACE 排行榜（ACE 现在只在当前 phase==TROPICAL 且 TS+ 时累计）。
func visible_records() -> Array[StormRecord]:
	if GameSettings.record_disturbances:
		return records
	var out: Array[StormRecord] = []
	for r in records:
		if Const.is_tropical_storm(r.peak_wind_kt):
			out.append(r)
	return out

func add_record(rec: StormRecord) -> void:
	records.append(rec)
	total_ace += rec.ace


## 预看下一个台风名（不消耗游标）
func peek_next_storm_name() -> String:
	return Const.STORM_NAMES[(name_cursor - 1) % Const.STORM_NAMES.size()]


## 确认消耗一个名字（台风增强到台风级正式命名时调用）
func commit_storm_name() -> String:
	var value := peek_next_storm_name()
	name_cursor += 1
	if name_cursor > Const.STORM_NAMES.size():
		name_cursor = 1
	return value


## 退还刚消耗的名字（「停止模拟」时调用，让这个名字等于没被用过）
func rollback_storm_name() -> void:
	name_cursor -= 1
	if name_cursor < 1:
		name_cursor = Const.STORM_NAMES.size()


## 兼容旧调用
func next_storm_name() -> String:
	return peek_next_storm_name()


# ============================ 存档读写 ============================

const SAVE_FILE_NAME := "ace_records.json"

## 存档放游戏目录下的 saves/（用户 2026-11-06）
static func save_path() -> String:
	var dir := GameSettings.game_dir().path_join("saves")
	DirAccess.make_dir_recursive_absolute(dir)
	return dir.path_join(SAVE_FILE_NAME)


func save_path_absolute() -> String:
	return save_path()


func _validate_save_data(data: Variant) -> bool:
	if typeof(data) != TYPE_DICTIONARY:
		return false
	var d: Dictionary = data
	if d.has("categories") and typeof(d["categories"]) != TYPE_DICTIONARY:
		return false
	return true


func load_save() -> Dictionary:
	var path := save_path()
	var res := AtomicJson.read_json(path, Callable(self, "_validate_save_data"))
	last_save_error = str(res.get("error", ""))
	last_save_from_backup = bool(res.get("from_backup", false))
	if bool(res.get("ok", false)):
		var data: Dictionary = res.get("data", {})
		if not data.has("categories"):
			data["categories"] = {}
		if last_save_error != "":
			push_warning("ACE " + last_save_error)
			save_error.emit("ACE " + last_save_error)
		return data
	if bool(res.get("missing", false)):
		last_save_error = ""
		return {"version": 1, "categories": {}}
	last_save_error = "ACE " + str(res.get("error", "存档读取失败"))
	push_warning(last_save_error)
	save_error.emit(last_save_error)
	return {"version": 1, "categories": {}}


## 把本局成绩追加进存档，返回是否成功
func commit_session_to_save() -> bool:
	return persist_session_progress()


## 立即把「本局目前已完成的所有台风」写进存档（每场结束调用 / 风季结束汇总也用它）。
## 同一局只占一条 session 记录，反复调用是**原地更新**，不会重复追加。
func persist_session_progress() -> bool:
	if records.is_empty():
		return false
	if _session_saved_at <= 0:
		_session_saved_at = int(Time.get_unix_time_from_system())
	var data := load_save()
	var categories: Dictionary = data["categories"]
	var category := save_category()
	var list: Array = categories.get(category, [])
	var storms: Array = []
	for rec in records:
		storms.append(rec.to_dict())
	var entry := {
		"saved_at": _session_saved_at,
		"mode": mode_label(),
		"rules_version": Const.RULES_VERSION,
		"master_seed": str(master_seed),
		"total_ace": snappedf(total_ace, 0.0001),
		"storm_count": records.size(),
		"storms": storms,
	}
	var found := -1
	for i in list.size():
		if int((list[i] as Dictionary).get("saved_at", -1)) == _session_saved_at:
			found = i
			break
	if found >= 0:
		list[found] = entry
	else:
		list.append(entry)
	categories[category] = list
	data["categories"] = categories

	var wres := AtomicJson.write_json(save_path(), data, Callable(self, "_validate_save_data"))
	if not bool(wres.get("ok", false)):
		last_save_error = "ACE 存档写入失败：" + str(wres.get("error", ""))
		push_error(last_save_error)
		save_error.emit(last_save_error)
		return false
	last_save_error = ""
	last_save_from_backup = false
	return true


## 取某个分类下的历史记录（给以后做排行榜用）
func history(category: String) -> Array:
	var data := load_save()
	var categories: Dictionary = data.get("categories", {})
	return categories.get(category, [])





# ============================ 格式化 ============================

## 按**显示宽度**补空格（中文/全角算 2 列，用户 2026-11-06 要求列表对齐）
static func _pad_display(s: String, width: int) -> String:
	var w := 0
	for i in s.length():
		w += 2 if s.unicode_at(i) > 0x2E80 else 1
	return s + " ".repeat(maxi(0, width - w))


## 台风列表的一行，例如 "C5  03W  Haiyan       170Kt  895mB  ACE19.70"
static func format_record(rec: StormRecord) -> String:
	var cat := Const.CAT_SUBTROPICAL if rec.reached_st else Const.category_from_wind(rec.peak_wind_kt)
	var name_part := rec.storm_name if rec.storm_name != "" else "（实际为空）"
	# ⑰ 用户 2026-11-06：固定列宽对齐（等宽显示）
	return "%-2s  %-4s  %s %4dKt  %5dmB  ACE %6.2f" % [
		Const.category_short(cat),
		rec.number_text if rec.number_text != "" else "----",
		_pad_display(name_part, 14),
		int(roundf(rec.peak_wind_kt)),
		int(roundf(rec.min_pressure)),
		rec.ace,
	]
