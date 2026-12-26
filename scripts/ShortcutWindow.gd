extends CanvasLayer
## F3+Q：快捷键一览窗口（2026-12-21 用户要求）。
##   居中面板 + 标题「快捷键」+ 键/说明两列表 + 底部「确认」按钮；
##   ESC 先关本窗口（PauseLayer 会因本窗口 visible 而跳过暂停菜单），再按才走暂停菜单。

signal closed

## [键, 说明] —— 与 GameRoot._unhandled_input / 其它按键处保持一致
const ROWS: Array = [
	["F3", "探针：海温 / 风切变悬浮窗 开 / 关（单按）"],
	["F3 + C", "把模拟调试信息输出到控制台"],
	["F3 + T", "海温色块查看：1° 环境场 + 偏移 − 冷水坑（不开关探针）"],
	["F3 + Q", "打开 / 关闭本「快捷键」窗口"],
	["F3 + W", "全图风切变强度叠层（1° 场，再按一次关闭）"],
	["F3 + D", "强度倾向诊断：为什么增强/减弱（同一模型分项，可展开全部数字）"],
	["F4", "循环切换掩膜可视化（陆地 / 山区 / 水深）"],
	["F5", "循环：陆地格子 → 全部格子 → 关"],
	["F6", "调试作弊面板（需 config 允许 allow_debug_cheats）"],
	["F7", "藤原 / 影响圈显示 开 / 关"],
	["R", "重新采样陆地掩膜（结果见控制台）"],
	["Ctrl + Z", "撤销上一个路径点（手动投放路径时）"],
	["Ctrl + Y", "重做路径点"],
	["+", "放大地图一档（主键盘 = / 小键盘 + 均可）"],
	["−", "缩小地图一档（主键盘 - / 小键盘 − 均可）"],
	["Esc", "关闭本窗口；没有窗口时打开 / 关闭暂停菜单"],
	["鼠标滚轮", "以鼠标位置为中心缩放地图"],
	["右键拖动", "平移地图（放大时）"],
	["左键", "投放环节：在地图上添加路径点"],
]

const COLORS_BG := Color(0.075, 0.09, 0.13, 0.985)
const COLORS_BORDER := Color(0.45, 0.72, 1.0, 0.75)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 40
	visible = false
	_build()


func _build() -> void:
	var root := Control.new()
	root.name = "Root"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(root)

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.0, 0.0, 0.0, 0.62)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(760, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = COLORS_BG
	sb.border_color = COLORS_BORDER
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(8)
	sb.content_margin_left = 24
	sb.content_margin_right = 24
	sb.content_margin_top = 12
	sb.content_margin_bottom = 12
	panel.add_theme_stylebox_override("panel", sb)
	center.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "快捷键"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color(1, 1, 1, 1))
	vbox.add_child(title)

	var hint := Label.new()
	hint.text = "F3 单按 = 探针；F3 + C/T/Q/W/D = 同时按住（无等待时间）。F3+T 只切海温色块；F3+D 看强度倾向。"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 14)
	hint.add_theme_color_override("font_color", Color(0.66, 0.74, 0.85, 1))
	vbox.add_child(hint)

	vbox.add_child(HSeparator.new())

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 20)
	grid.add_theme_constant_override("v_separation", 3)
	vbox.add_child(grid)
	for row in ROWS:
		var key_lbl := Label.new()
		key_lbl.text = str(row[0])
		key_lbl.custom_minimum_size = Vector2(144, 0)
		key_lbl.add_theme_font_size_override("font_size", 16)
		key_lbl.add_theme_color_override("font_color", Color(0.55, 0.78, 1.0, 1))
		grid.add_child(key_lbl)
		var desc_lbl := Label.new()
		desc_lbl.text = str(row[1])
		desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc_lbl.add_theme_font_size_override("font_size", 16)
		desc_lbl.add_theme_color_override("font_color", Color(0.94, 0.95, 0.97, 1))
		grid.add_child(desc_lbl)

	vbox.add_child(HSeparator.new())

	var confirm := Button.new()
	confirm.name = "ConfirmButton"
	confirm.text = "确认"
	confirm.custom_minimum_size = Vector2(160, 40)
	confirm.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	confirm.add_theme_font_size_override("font_size", 19)
	confirm.pressed.connect(close)
	vbox.add_child(confirm)


func open() -> void:
	visible = true
	var btn := find_child("ConfirmButton", true, false) as Button
	if btn != null:
		btn.grab_focus()


func close() -> void:
	if not visible:
		return
	visible = false
	closed.emit()


func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_cancel"):
		close()
		get_viewport().set_input_as_handled()
		return
	# 窗口开着时吞掉其它按键，避免误触地图快捷键
	if event is InputEventKey and (event as InputEventKey).pressed:
		get_viewport().set_input_as_handled()
