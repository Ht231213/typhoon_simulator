extends CanvasLayer
## 探针（原「海温探针」，2026-12-21 第二轮改名；不再按 192 格区块读）。
## 跟随鼠标显示**鼠标所在点**（连续，不取整格）的海温/风切变读数，**单按 F3** 开关（原 F3+T）。
##
## 读数：
##   · 经纬度（鼠标位置）
##   · 海温 = 1° EnvField.sst(lat, lon, current_month_frac()) 双线性 + mean_sst 偏移
##           − 鼠标所在 192 格的冷水坑降温量（只借用 OceanField 的 drop 数值；冷水坑机制本身不改）
##   · 海温偏移 / 冷水坑降温量（0 也显示）
##   · 地形：pixel 级 is_land_at_world / is_mountain_at_world（和物理一致）
## 不再显示：行/列/海区编号、整格掩膜、192 格基准海温等区块读数。
##
## ⚠ 浮窗的 mouse_filter 必须是 IGNORE —— 它贴在鼠标底下，
##   要是吃掉鼠标事件，就没法在地图上点路径点了。

var map_layer: Node2D = null
const EnvField := preload("res://scripts/EnvField.gd")
var field: OceanField = null
var sim: Node = null

var _panel: PanelContainer
var _label: Label
var _hint: Label
var _last_world := Vector2(-1e9, -1e9)
var _last_inside := false


func setup(p_map_layer: Node2D, p_field: OceanField, p_sim: Node) -> void:
	map_layer = p_map_layer
	field = p_field
	sim = p_sim


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 15
	_build_ui()
	visible = false


func _build_ui() -> void:
	_panel = PanelContainer.new()
	# ⚠ 绝对不能让浮窗吃鼠标事件，否则地图点不动
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_theme_stylebox_override("panel", _make_style())
	add_child(_panel)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 4)
	_panel.add_child(box)

	_hint = Label.new()
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.add_theme_font_size_override("font_size", 16)
	_hint.add_theme_color_override("font_color", Color(0.65, 0.9, 1.0))
	_hint.text = "探针"
	box.add_child(_hint)

	_label = Label.new()
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", 14)
	box.add_child(_label)


func _make_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.08, 0.12, 0.88)
	sb.border_color = Color(0.4, 0.7, 0.9, 0.8)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 10.0
	sb.content_margin_right = 10.0
	sb.content_margin_top = 8.0
	sb.content_margin_bottom = 8.0
	return sb


## 用户想开关的状态（单按 F3）。实际 `visible` = _want_visible and not get_tree().paused ——
## ESC 暂停菜单（CanvasLayer layer=10）在探针 layer=15 下面，靠 visible 隐藏，别挡暂停菜单。
var _want_visible := false


func _apply_visibility() -> void:
	visible = _want_visible and not get_tree().paused


func open() -> void:
	_want_visible = true
	_apply_visibility()
	if visible:
		_update()


func close() -> void:
	_want_visible = false
	_apply_visibility()


func toggle() -> void:
	if _want_visible:
		close()
	else:
		open()


func _process(_delta: float) -> void:
	_apply_visibility()            # ESC 暂停 → 隐藏；恢复 → 按 _want_visible 原状态回来
	if visible:
		_update()


func _update() -> void:
	if map_layer == null or field == null:
		return
	var world: Vector2 = map_layer.get_local_mouse_position()
	var inside: bool = world.x >= 0.0 and world.y >= 0.0 \
		and world.x < Const.MAP_W and world.y < Const.MAP_H

	if inside:
		# 连续读数：鼠标每移动一点（不是只有换 192 格时）就重算
		if not _last_inside or world.distance_squared_to(_last_world) > 0.000001:
			_last_world = world
			_last_inside = true
			_label.text = _describe(world)
			# 文字变了要重新量一遍尺寸，否则浮窗大小不跟着变
			_panel.reset_size()
	else:
		if _last_inside or _label.text != "鼠标不在图幅内":
			_last_world = Vector2(-1e9, -1e9)
			_last_inside = false
			_label.text = "鼠标不在图幅内"
			_panel.reset_size()

	# 跟随鼠标；靠近右/下边缘时翻到另一侧，别跑出窗口
	var vp := get_viewport().get_visible_rect().size
	var mp := get_viewport().get_mouse_position()
	var size := _panel.size
	var pos := mp + Vector2(20.0, 20.0)
	if pos.x + size.x > vp.x:
		pos.x = mp.x - size.x - 20.0
	if pos.y + size.y > vp.y:
		pos.y = mp.y - size.y - 20.0
	_panel.position = pos


## 鼠标所在点（连续）的海温读数。world 为地图世界坐标（非整格中心）。
func _describe(world: Vector2) -> String:
	var ll := Const.lonlat_from_uv(Const.uv_from_world(world))

	# 冷水坑降温量仍用鼠标所在 192 格的 drop（机制本身不动；只作为扣减量显示）
	var cell := Const.cell_index_from_world(world)
	var drop: float = field.cooling_drop_at(cell)
	var offset: float = GameSettings.mean_sst
	var mf: float = EnvField.current_month_frac()
	var is_land: bool = EnvField.sst_is_land(ll.y, ll.x, mf)
	var env_sst := 0.0
	if not is_land:
		env_sst = EnvField.sst(ll.y, ll.x, mf)
		if is_nan(env_sst):
			is_land = true        # 1° 海格但四角全是陆地 → 视为无海温数据

	var L := PackedStringArray()
	L.append("经度 %s   纬度 %.2f°%s" % [
		Const.lon_text(ll.x, 2),
		absf(ll.y), ("N" if ll.y >= 0.0 else "S")])
	var used_sst := NAN
	if is_land:
		# 2026-12-21 紧急修：sst 的 code==0 是陆地/无数据，不是 0℃
		L.append("海温：陆地（无海温数据）")
		L.append("陆地海温按 LAND_SST = %.1f ℃" % Const.LAND_SST)
	else:
		used_sst = clampf(env_sst + offset - drop, -10.0, Const.SST_READ_CAP)
		L.append("海温 %.2f ℃（1° 环境场 + 偏移 − 冷水坑）" % used_sst)
		L.append("海温偏移 %+.2f ℃ · 冷水坑 %s" % [
			offset, ("−%.2f ℃" % drop) if drop > 0.005 else "0.00 ℃"])

	# stage2c：1° D26 + TCHP 估算（只作显示，研究 23 §3.5；不改 MPI/增长/r）
	var d26_m: float = EnvField.d26(ll.y, ll.x, mf)
	if d26_m <= 0.0:
		L.append("1° D26：—（%s，无 26℃ 等温线）" % ("陆地" if is_land else "该月无定义"))
	else:
		var tchp: float = Const.tchp_estimate_kj(used_sst if not is_land else env_sst, d26_m)
		L.append("1° D26 %.0f m · TCHP≈%.0f kJ/cm²（%s）" % [
			d26_m, tchp, Const.tchp_text_label(tchp)])

	# stage2b：风切变 = NCEP 2018 逐日回放 u200/u850/v200/v850 重建（固定月=月气候态），无 AR(1)、无随机。
	var sh_used: float = maxf(0.0, EnvField.shear(ll.y, ll.x, mf))
	L.append("风切变 %.1f kt（NCEP 2018 逐日回放 u/v 重建）" % sh_used)

	# stage2b：陆面温度（air.sig995）只做显示；绝不喂 sst_effect / MPI，LAND_SST=10 哨兵与 land_decay 不动。
	if is_land:
		var tland: float = EnvField.land_t(ll.y, ll.x, mf)
		L.append("陆面温度 %.1f ℃（air.sig995 2018 回放；仅显示，不参与海温/强度）" % tland)
	else:
		L.append("陆面温度：—（海面；只显示陆地）")

	# ---- 地形标记（像素级判定，和物理一致；不用整格掩膜）----
	var tags := PackedStringArray()
	if field.is_land_at_world(world):
		tags.append("陆地")
	if field.is_mountain_at_world(world):
		tags.append("山区（1000m 以上）")
	if tags.is_empty():
		tags.append("开阔海面")
	L.append("地形：" + "、".join(tags))

	return "\n".join(L)
