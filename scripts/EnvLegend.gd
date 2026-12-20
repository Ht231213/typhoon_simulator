extends CanvasLayer
## F3+T 海温图例 + F3+W 风切变图例：**固定屏幕 UI**（2026-12-21 用户要求：图例别跟着地图动）。
## 之前画在 OceanField._draw()（世界坐标，随 map_layer 缩放/平移）→ 现在改成本 CanvasLayer 的
## 两个 PanelContainer，位置固定在地图区左上角（每次 _process 对齐 map_area 的屏幕矩形）。
## 图例自身 mouse_filter = IGNORE，不挡地图点击；色块叠层本身、探针浮窗仍按原逻辑跟随地图/鼠标。

const PANEL_W := 372.0
const POS_OFFSET := Vector2(12, 12)
const BORDER_COLOR := Color(0.55, 0.65, 0.82, 0.8)
const BG_COLOR := Color(0.05, 0.07, 0.12, 0.86)

var map_area: Control = null
var field: OceanField = null

var _anchor: Control = null
var _vbox: VBoxContainer = null
var _sst_panel: PanelContainer = null
var _shear_panel: PanelContainer = null
var _sst_info: Label = null
var _sst_land_info: Label = null
var _shear_info: Label = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 12
	_build()


func setup(p_map_area: Control, p_field: OceanField) -> void:
	map_area = p_map_area
	field = p_field
	_reposition()


func _panel_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = BG_COLOR
	sb.border_color = BORDER_COLOR
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 10.0
	sb.content_margin_right = 10.0
	sb.content_margin_top = 8.0
	sb.content_margin_bottom = 8.0
	return sb


func _make_title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 17)
	l.add_theme_color_override("font_color", Color(1, 1, 1, 0.96))
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _make_small(text: String, col := Color(0.82, 0.86, 0.92, 1.0)) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _make_gradient(colors: Array) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for c in colors:
		var cr := ColorRect.new()
		cr.color = c
		cr.custom_minimum_size = Vector2(10, 12)
		cr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(cr)
	return row


func _build() -> void:
	_anchor = Control.new()
	_anchor.name = "LegendAnchor"
	_anchor.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_anchor)
	_vbox = VBoxContainer.new()
	_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vbox.add_theme_constant_override("separation", 8)
	_anchor.add_child(_vbox)

	# ---------------- 海温图例 ----------------
	_sst_panel = PanelContainer.new()
	_sst_panel.custom_minimum_size = Vector2(PANEL_W, 0)
	_sst_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sst_panel.add_theme_stylebox_override("panel", _panel_style())
	_vbox.add_child(_sst_panel)
	var sv := VBoxContainer.new()
	sv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sv.add_theme_constant_override("separation", 4)
	_sst_panel.add_child(sv)
	sv.add_child(_make_title("海温 (°C) · 1° 环境场 + 偏移"))
	var sst_cols: Array = []
	for i in range(24):
		sst_cols.append(Const.sst_color(lerpf(2.0, 31.0, float(i) / 23.0)))
	sv.add_child(_make_gradient(sst_cols))
	sv.add_child(_make_small("2          16          31", Color(0.85, 0.88, 0.92)))
	_sst_info = _make_small("偏移 +0.0℃ · 月采样：1 月（按日插值）", Color(0.9, 0.9, 0.95))
	sv.add_child(_sst_info)
	_sst_land_info = _make_small("蓝块 = 冷水坑降温 · 陆地无海温(透明)")
	sv.add_child(_sst_land_info)

	# ---------------- 风切变图例 ----------------
	_shear_panel = PanelContainer.new()
	_shear_panel.custom_minimum_size = Vector2(PANEL_W, 0)
	_shear_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_shear_panel.add_theme_stylebox_override("panel", _panel_style())
	_vbox.add_child(_shear_panel)
	var wv := VBoxContainer.new()
	wv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	wv.add_theme_constant_override("separation", 4)
	_shear_panel.add_child(wv)
	wv.add_child(_make_title("风切变强度 (kt) · 12 月气候态"))
	var sh_cols: Array = []
	for i in range(24):
		sh_cols.append(OceanField.shear_color(float(i) / 23.0 * 80.0))
	wv.add_child(_make_gradient(sh_cols))
	wv.add_child(_make_small("0         20         40         60         80", Color(0.85, 0.88, 0.92)))
	_shear_info = _make_small("月采样：1 月（按日插值）", Color(0.9, 0.9, 0.95))
	wv.add_child(_shear_info)
	wv.add_child(_make_small("越深越强（0→80 kt） · F3+W 关闭"))

	_sst_panel.visible = false
	_shear_panel.visible = false
	_anchor.visible = false


func _month_label() -> String:
	if GameSettings.pause_timeline:
		return "固定 %d 月" % clampi(GameSettings.season_fixed_month, 1, 12)
	return "%d 月（按日插值）" % SimClock.month


func _reposition() -> void:
	if map_area == null or _anchor == null:
		return
	var r: Rect2 = map_area.get_global_rect()
	_anchor.position = r.position + POS_OFFSET


func _process(_delta: float) -> void:
	if field == null or map_area == null:
		return
	_reposition()
	var show_sst: bool = field.show_field and not field.show_pressure
	var show_shear: bool = field.show_wind_shear
	# 2026-12-21 用户：ESC 暂停菜单（PauseLayer layer=10）在 EnvLegend layer=12 下面 →
	# 暂停菜单显示时隐藏图例（F3+T / F3+W 的开关状态 field.show_* 不动，恢复后自动回来）。
	_anchor.visible = (show_sst or show_shear) and not get_tree().paused
	_sst_panel.visible = show_sst
	_shear_panel.visible = show_shear
	if show_sst:
		_sst_info.text = "偏移 %+.1f℃ · 月采样：%s" % [GameSettings.mean_sst, _month_label()]
	if show_shear:
		_shear_info.text = "月采样：%s" % _month_label()
