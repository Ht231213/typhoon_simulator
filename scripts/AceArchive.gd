extends Control
## 标题画面「ACE 存档」的大窗口（2026-11-22 需求 7；之后多次扩展）。
##
## 两级内容（**同一个大窗口内切换**，不叠窗口）：
##   一级：4 个标签页 = 存档分类；每页 = 每次风季模拟（session）一行 的场次表
##         右上角排序：ACE / 日期 / 台风数；双击某行 → 进入二级
##   二级：该局（session）的逐场台风明细；右上角排序：编号 / 强度 / ACE / 持续时间
##         左半表格 + 右半路径图预览（每场结束生成的小图，存在 saves/path_img/）；
##         单击左侧某行 → 右半显示该场路径图（旧存档无图 → 占位）
##         ESC / 「返回上一级」→ 回一级；一级 ESC → 关闭整个窗口
##
## 1.3.1-beta.2 用户需求：
##   · 一级排序：ACE（大→小）/ 日期（新→旧）/ 台风数（多→少）
##   · 二级排序：编号（升序）/ 强度（peak 降序；同风速→min_pressure 低者在前）/
##               ACE（大→小）/ 持续时间（长→短）
##   · 「排名」列 = 当前排序的行号（ACE 排序时就是 ACE 排名；其他排序为行号）
##   · 二级左右各一半：左表用紧凑列（COLUMNS_ARCHIVE_DETAIL），右半显示选中台风的路径图。
##
## 数据源：`<游戏目录>/saves/ace_records.json`（`Game.history()` 读文件）。
## 关闭：底部按钮 / ESC。由标题画面运行时实例化（避免 BUG-1 锚点丢失）。

## 表格构建器（preload，避免新脚本未被编辑器扫描时 class_name 未注册）
const AceTableClass := preload("res://scripts/AceTable.gd")

## 标签页顺序（用户指定：单台·手动 / 多台·手动 / 单台·自动 / 多台·自动）
const CATEGORIES: Array[String] = ["单台-手动", "多台-手动", "单台-自动", "多台-自动"]
const TAB_LABELS: Array[String] = ["单台 · 手动", "多台 · 手动", "单台 · 自动", "多台 · 自动"]

## 一级 / 二级排序（key → OptionButton 文本）
const SORT1_KEYS: Array[String] = ["ace", "date", "count"]
const SORT1_LABELS: Array[String] = ["ACE（大 → 小）", "日期（新 → 旧）", "台风数（多 → 少）"]
const SORT2_KEYS: Array[String] = ["number", "strength", "ace", "duration"]
const SORT2_LABELS: Array[String] = ["编号（升序）", "强度（风速降序）", "ACE（大 → 小）", "持续时间（长 → 短）"]

@onready var heading_label: Label = %Heading
@onready var tab_bar: TabBar = %TabBar
@onready var summary_label: Label = %Summary
@onready var sort_option: OptionButton = %SortOption
@onready var header_host: VBoxContainer = %TableHeaderHost
@onready var table_scroll: ScrollContainer = %TableScroll
@onready var rows_box: VBoxContainer = %RowsBox
@onready var preview_box: VBoxContainer = %PreviewBox
@onready var preview_image: TextureRect = %PreviewImage
@onready var preview_placeholder: Label = %PreviewPlaceholder
@onready var preview_caption: Label = %PreviewCaption
@onready var hint_label: Label = %Hint
@onready var back_button: Button = %BackButton

## 关闭时的回调（由标题画面注入，用于把焦点还给按钮）
var on_closed: Callable = Callable()
## 上次选中的标签（本次会话内记住；默认第一个）
var _current_tab := 0
## 1 = 场次表；2 = 单局台风明细
var _level := 1
## 当前标签页的 session 列表（一级排序后的结果，双击时按行号取）
var _sessions: Array = []
## 二级当前选中的 session 字典
var _session: Dictionary = {}
## 一级 / 二级当前排序 key
var _level1_sort := "ace"
var _level2_sort := "ace"
## 二级表格（排序后）的 row dict 数组与 panel 数组（下标一致）
var _detail_rows: Array[Dictionary] = []
var _detail_panels: Array = []
## 二级当前选中的风暴字典（按引用保持，切换排序后仍能找回同一场）
var _selected_storm: Dictionary = {}
var _selected_detail_index := -1


func _ready() -> void:
	visible = false
	back_button.pressed.connect(_on_back_pressed)
	heading_label.text = "ACE 存档"
	# 外置 TabBar（和设置界面同款）：标题由代码填，避免手改 .tscn
	tab_bar.tab_count = TAB_LABELS.size()
	for i in TAB_LABELS.size():
		tab_bar.set_tab_title(i, TAB_LABELS[i])
	tab_bar.tab_changed.connect(_on_tab_changed)
	sort_option.item_selected.connect(_on_sort_selected)
	# TextureRect：随右半区自适应，保持 256:205 比例
	preview_image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview_image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview_image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_image.visible = false
	preview_box.visible = false


func open() -> void:
	_level = 1
	_selected_storm = {}
	_selected_detail_index = -1
	if tab_bar.tab_count > 0:
		tab_bar.current_tab = clampi(_current_tab, 0, TAB_LABELS.size() - 1)
	_rebuild_level1()
	visible = true


func close() -> void:
	visible = false
	if on_closed.is_valid():
		on_closed.call()


## ESC：二级 → 回一级；一级 → 关窗
func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		if _level == 2:
			_go_back_to_level1()
		else:
			close()


func _on_tab_changed(index: int) -> void:
	_current_tab = index
	# 切标签时若在二级，先回一级（避免串数据）
	_level = 1
	_selected_storm = {}
	_selected_detail_index = -1
	_rebuild_level1()


func _on_back_pressed() -> void:
	if _level == 2:
		_go_back_to_level1()
	else:
		close()


# ============================ 排序选项 ============================

## 按当前 level 重填 OptionButton 的选项（ACE / 日期 / 台风数 或 编号 / 强度 / ACE / 持续时间）
func _setup_sort_options(level: int) -> void:
	sort_option.clear()
	var labels: Array[String] = SORT1_LABELS if level == 1 else SORT2_LABELS
	var keys: Array[String] = SORT1_KEYS if level == 1 else SORT2_KEYS
	for lab in labels:
		sort_option.add_item(lab)
	var cur := _level1_sort if level == 1 else _level2_sort
	var idx := keys.find(cur)
	sort_option.select(idx if idx >= 0 else 0)


func _on_sort_selected(index: int) -> void:
	if _level == 1:
		if index < 0 or index >= SORT1_KEYS.size():
			return
		_level1_sort = SORT1_KEYS[index]
		_rebuild_level1()
	else:
		if index < 0 or index >= SORT2_KEYS.size():
			return
		_level2_sort = SORT2_KEYS[index]
		_rebuild_level2()


# ============================ 一级：场次表 ============================

func _rebuild_level1() -> void:
	_clear_table()
	_level = 1
	preview_box.visible = false
	preview_image.texture = null
	_detail_rows = []
	_detail_panels = []
	_selected_storm = {}
	_selected_detail_index = -1
	var cat := _category()
	_sessions = Game.history(cat)
	var save_err := Game.last_save_error
	_sort_sessions()
	_setup_sort_options(1)
	heading_label.text = "ACE 存档"
	tab_bar.visible = true
	back_button.text = "返回"
	AceTableClass.build_header(header_host, AceTableClass.COLUMNS_SESSION)
	var total_ace := 0.0
	var total_storms := 0
	var old_rule_sessions := 0
	var rows: Array[Dictionary] = []
	for i in _sessions.size():
		var e: Dictionary = _sessions[i]
		total_ace += float(e.get("total_ace", 0.0))
		var storms: Array = e.get("storms", [])
		total_storms += storms.size()
		if str(e.get("rules_version", "")) != Const.RULES_VERSION:
			old_rule_sessions += 1
		rows.append(_session_row(i + 1, e, storms))
	if rows.is_empty():
		AceTableClass.build_empty(rows_box, "暂无存档记录。跑一局「风季模式」，结束后会自动写入存档。")
	else:
		var panels: Array = AceTableClass.build_rows(rows_box, rows, AceTableClass.COLUMNS_SESSION)
		for i in panels.size():
			_make_row_clickable(panels[i], i)
	summary_label.text = "%s：共 %d 局 · %d 场台风    总 ACE %.2f" % [
		_tab_label(), _sessions.size(), total_storms, total_ace]
	if old_rule_sessions > 0:
		summary_label.text += "    · 其中旧规则 %d 局（未重算）" % old_rule_sessions
	hint_label.text = "存档文件：%s（双击某行查看该局台风明细 · 右上角可切换排序）" % Game.save_path_absolute()
	if save_err != "":
		hint_label.text = "⚠ " + save_err + "  |  " + hint_label.text
		summary_label.text += "    ⚠ 读档警告"
	table_scroll.scroll_vertical = 0


func _sort_sessions() -> void:
	match _level1_sort:
		"date":
			_sessions.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var da := int(a.get("saved_at", 0))
				var db := int(b.get("saved_at", 0))
				if da != db:
					return da > db
				return float(a.get("total_ace", 0.0)) > float(b.get("total_ace", 0.0)))
		"count":
			_sessions.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var ca := (a.get("storms", []) as Array).size()
				var cb := (b.get("storms", []) as Array).size()
				if ca != cb:
					return ca > cb
				var aa := float(a.get("total_ace", 0.0))
				var ab := float(b.get("total_ace", 0.0))
				if not is_equal_approx(aa, ab):
					return aa > ab
				return int(a.get("saved_at", 0)) > int(b.get("saved_at", 0)))
		_:
			# 默认 ACE 降序；同 ACE 时日期新的在前
			_sessions.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var aa := float(a.get("total_ace", 0.0))
				var bb := float(b.get("total_ace", 0.0))
				if not is_equal_approx(aa, bb):
					return aa > bb
				return int(a.get("saved_at", 0)) > int(b.get("saved_at", 0)))


func _session_row(rank: int, e: Dictionary, storms: Array) -> Dictionary:
	var peak := 0.0
	var end_day := -1.0
	for st in storms:
		peak = maxf(peak, float(st.get("peak_kt", 0.0)))
		end_day = maxf(end_day, float(st.get("end_day", 0.0)))
	var mode_str := str(e.get("mode", ""))
	# ⚠ "非风季" 里也含 "风季" 子串，必须先判「非风季」
	var mode_text := "非风季" if mode_str.contains("非风季") else "风季"
	# 1.3.1-beta.3：旧存档无 rules_version（或版本不同）→ 明确标「旧规则」，不改它的数值
	if str(e.get("rules_version", "")) != Const.RULES_VERSION:
		mode_text += " ·旧规则"
	return {
		"rank": "%d" % rank,
		"date": _session_date(int(e.get("saved_at", 0))),
		"mode": mode_text,
		"count": "%d" % storms.size(),
		"ace": "%.2f" % float(e.get("total_ace", 0.0)),
		"peak": "%d kt" % int(roundf(peak)),
		"end": AceTableClass.end_day_text(end_day) if end_day >= 0.0 else "—",
	}


## 场次行整行可双击 → 进二级
func _make_row_clickable(panel: Control, index: int) -> void:
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.tooltip_text = "双击查看该局台风明细"
	panel.gui_input.connect(_on_session_row_input.bind(index))


func _on_session_row_input(event: InputEvent, index: int) -> void:
	if _level != 1 or index < 0 or index >= _sessions.size():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and mb.double_click:
			_session = _sessions[index]
			_selected_storm = {}
			_selected_detail_index = -1
			_rebuild_level2()
			accept_event()


# ============================ 二级：单局台风明细 ============================

func _rebuild_level2() -> void:
	_clear_table()
	_level = 2
	heading_label.text = "%s · %s" % [_tab_label(), _session_date(int(_session.get("saved_at", 0)))]
	if str(_session.get("rules_version", "")) != Const.RULES_VERSION:
		heading_label.text += "（旧规则·未重算）"
	tab_bar.visible = false
	back_button.text = "返回上一级"
	preview_box.visible = true
	var storms: Array = _session.get("storms", [])
	_setup_sort_options(2)
	AceTableClass.build_header(header_host, AceTableClass.COLUMNS_ARCHIVE_DETAIL)
	var rows: Array[Dictionary] = []
	var peak := 0.0
	for i in storms.size():
		var st: Dictionary = storms[i]
		peak = maxf(peak, float(st.get("peak_kt", 0.0)))
		var row := _row_of(st)
		row["_idx"] = i
		rows.append(row)
	_sort_detail_rows(rows)
	_detail_rows = rows
	_detail_panels = []
	if rows.is_empty():
		AceTableClass.build_empty(rows_box, "该局没有生成台风。")
		_selected_storm = {}
		_selected_detail_index = -1
	else:
		_detail_panels = AceTableClass.build_rows(rows_box, rows, AceTableClass.COLUMNS_ARCHIVE_DETAIL)
		for i in _detail_panels.size():
			_make_detail_row_clickable(_detail_panels[i], i)
		# 切排序后：尽量保持原来选中的那一场；找不到（或第一次进入）默认选第一行
		var sel := -1
		for i in rows.size():
			if is_same(rows[i].get("_st"), _selected_storm):
				sel = i
				break
		if sel < 0:
			sel = 0
		_selected_detail_index = sel
		_selected_storm = rows[sel].get("_st", {})
		_apply_detail_selection()
	summary_label.text = "%d 场台风    总 ACE %.2f    最高峰值 %d kt" % [
		storms.size(), float(_session.get("total_ace", 0.0)), int(roundf(peak))]
	hint_label.text = "单击左侧某行查看该场路径图 · ESC / 「返回上一级」回到场次列表 · 右上角可切换排序"
	table_scroll.scroll_vertical = 0


func _sort_detail_rows(rows: Array[Dictionary]) -> void:
	match _level2_sort:
		"number":
			rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var na := _number_sort_key(str(a.get("_number", "")))
				var nb := _number_sort_key(str(b.get("_number", "")))
				if na != nb:
					return na < nb
				var ea := float(a.get("_end", 0.0))
				var eb := float(b.get("_end", 0.0))
				if not is_equal_approx(ea, eb):
					return ea < eb
				return int(a.get("_idx", 0)) < int(b.get("_idx", 0)))
		"strength":
			# 峰值风速降序；同风速 → 最低气压更低者在前；再同 → ACE 高者先
			rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var pa := float(a.get("_peak", 0.0))
				var pb := float(b.get("_peak", 0.0))
				if not is_equal_approx(pa, pb):
					return pa > pb
				var qa := float(a.get("_pressure", 0.0))
				var qb := float(b.get("_pressure", 0.0))
				if not is_equal_approx(qa, qb):
					return qa < qb
				var aa := float(a.get("_ace", 0.0))
				var ab := float(b.get("_ace", 0.0))
				if not is_equal_approx(aa, ab):
					return aa > ab
				return int(a.get("_idx", 0)) < int(b.get("_idx", 0)))
		"duration":
			rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var da := float(a.get("_duration", 0.0))
				var db := float(b.get("_duration", 0.0))
				if not is_equal_approx(da, db):
					return da > db
				var aa := float(a.get("_ace", 0.0))
				var ab := float(b.get("_ace", 0.0))
				if not is_equal_approx(aa, ab):
					return aa > ab
				return int(a.get("_idx", 0)) < int(b.get("_idx", 0)))
		_:
			# 默认 ACE 降序；同 ACE → 结束日期新者在前
			rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var aa := float(a.get("_ace", 0.0))
				var ab := float(b.get("_ace", 0.0))
				if not is_equal_approx(aa, ab):
					return aa > ab
				var ea := float(a.get("_end", 0.0))
				var eb := float(b.get("_end", 0.0))
				if not is_equal_approx(ea, eb):
					return ea > eb
				return int(a.get("_idx", 0)) < int(b.get("_idx", 0)))


## 编号字符串（如 "01W"）的自然排序 key = 前导数字；没有数字的放最后。
func _number_sort_key(txt: String) -> int:
	var digits := ""
	for i in txt.length():
		var ch := txt.substr(i, 1)
		if ch >= "0" and ch <= "9":
			digits += ch
		else:
			break
	return int(digits) if digits != "" else 999999


func _make_detail_row_clickable(panel: Control, index: int) -> void:
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.tooltip_text = "单击查看该场路径图"
	panel.gui_input.connect(_on_detail_row_input.bind(index))


func _on_detail_row_input(event: InputEvent, index: int) -> void:
	if _level != 2 or index < 0 or index >= _detail_rows.size():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_select_detail(index)
			accept_event()


func _select_detail(index: int) -> void:
	if index < 0 or index >= _detail_rows.size():
		return
	_selected_detail_index = index
	_selected_storm = _detail_rows[index].get("_st", {})
	_apply_detail_selection()


func _apply_detail_selection() -> void:
	for i in _detail_panels.size():
		var p = _detail_panels[i]
		if p is PanelContainer:
			AceTableClass.highlight_row(p as PanelContainer, i == _selected_detail_index, i % 2 == 1)
	_update_preview()


func _update_preview() -> void:
	preview_image.texture = null
	preview_image.visible = false
	if _selected_detail_index < 0 or _selected_detail_index >= _detail_rows.size():
		preview_placeholder.visible = true
		preview_placeholder.text = "点选左侧一行查看该场路径图"
		preview_caption.text = ""
		return
	var row: Dictionary = _detail_rows[_selected_detail_index]
	var st: Dictionary = row.get("_st", {})
	var name_part := str(st.get("name", ""))
	preview_caption.text = "%s %s · 峰值 %d kt · ACE %.2f · 持续 %s\n绿点 = 起点 · 红点 = 终点 · 颜色按该点风速分级" % [
		str(st.get("number", "")), name_part, int(roundf(float(st.get("peak_kt", 0.0)))),
		float(st.get("ace", 0.0)), str(row.get("duration", ""))]
	var rel := str(st.get("path_image", ""))
	if rel == "":
		preview_placeholder.visible = true
		preview_placeholder.text = "暂无路径图\n（旧存档没有保存路径图）"
		return
	var abs_path := Game.save_path_absolute().get_base_dir().path_join(rel)
	if not FileAccess.file_exists(abs_path):
		preview_placeholder.visible = true
		preview_placeholder.text = "暂无路径图\n（图片文件不存在）"
		return
	var img := Image.load_from_file(abs_path)
	if img == null:
		preview_placeholder.visible = true
		preview_placeholder.text = "暂无路径图\n（图片加载失败）"
		return
	preview_image.texture = ImageTexture.create_from_image(img)
	preview_image.visible = true
	preview_placeholder.visible = false


func _go_back_to_level1() -> void:
	_session = {}
	_selected_storm = {}
	_selected_detail_index = -1
	_rebuild_level1()


# ============================ 数据 ============================

## 当前标签对应的存档分类 key
func _category() -> String:
	return CATEGORIES[clampi(_current_tab, 0, CATEGORIES.size() - 1)]


func _tab_label() -> String:
	return TAB_LABELS[clampi(_current_tab, 0, TAB_LABELS.size() - 1)]


## 真实存档时间 YYYY-MM-DD HH:MM（按**本地时区**显示；unix 时间是 UTC）
func _session_date(unix: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var d := Time.get_datetime_dict_from_unix_time(unix + bias)
	return "%04d-%02d-%02d %02d:%02d" % [
		int(d["year"]), int(d["month"]), int(d["day"]), int(d["hour"]), int(d["minute"])]


func _row_of(st: Dictionary) -> Dictionary:
	var peak := float(st.get("peak_kt", 0.0))
	var start := float(st.get("start_day", 0.0))
	var end := float(st.get("end_day", 0.0))
	# 1.3.1-beta.2：新存档 duration_days = Storm.elapsed_days（改日期不坏）；
	# 旧存档没有 duration_days → 退回旧的 end−start，不崩。
	var has_dur: bool = st.has("duration_days")
	var dur_days: float = float(st.get("duration_days", maxf(0.0, end - start)))
	var dur_text: String = AceTableClass.duration_days_text(dur_days) if has_dur else AceTableClass.duration_text(start, end)
	return {
		"number": str(st.get("number", "")),
		"name": str(st.get("name", "")),
		"cat": AceTableClass.category_text(bool(st.get("reached_st", false)), peak),
		"peak": "%d kt" % int(roundf(peak)),
		"pressure": "%d hPa" % int(roundf(float(st.get("min_pressure", 0.0)))),
		"ace": "%.2f" % float(st.get("ace", 0.0)),
		"duration": dur_text,
		"end": AceTableClass.end_day_text(end),
		"_st": st,
		"_number": str(st.get("number", "")),
		"_peak": peak,
		"_pressure": float(st.get("min_pressure", 0.0)),
		"_ace": float(st.get("ace", 0.0)),
		"_duration": dur_days,
		"_end": end,
	}


func _clear_table() -> void:
	for c in header_host.get_children():
		c.queue_free()
	for c in rows_box.get_children():
		c.queue_free()
