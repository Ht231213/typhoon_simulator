class_name FujiwharaOverlay
extends Node2D
## 藤原效应可视化（F7 开关；仅多台模式、默认关闭）。
## 画每场台风的藤原影响半径圈（选中高亮），并在选中台风与相交台风之间连线。
## 分层：z_index=1 —— 在路径线（z0）之上、图标（z2）之下。
##
## 2026-12-06 用户要求：**圈/连线按半球区分颜色**——
##   北半球气旋（逆时针）→ 红色；南半球气旋（顺时针）→ 蓝色。
## 跨半球（异号涡度）的台风对：异号涡度不互旋（物理上不走经典藤原效应），
## 所以**不画藤原连线**（只有各自的半球色圈；TyphoonSim 里改走弱排斥）。

## 北半球：红色圈
const HEMI_NORTH_COLOR := Color(1.0, 0.30, 0.30)
## 南半球：蓝色圈
const HEMI_SOUTH_COLOR := Color(0.30, 0.60, 1.0)

var sim: TyphoonSim = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE


## 某场台风对应的半球色（alpha 由调用方给：圈填充/圈线/连线不同透明度）
func hemi_color(storm: Storm, alpha: float) -> Color:
	var base := HEMI_NORTH_COLOR if storm.northern else HEMI_SOUTH_COLOR
	return Color(base.r, base.g, base.b, alpha)


func _process(_delta: float) -> void:
	if sim != null:
		queue_redraw()


func _draw() -> void:
	if sim == null or not sim.show_fujiwhara:
		return
	if sim.storms.is_empty():
		return
	var focus := sim.focus_storm()
	var centers: Array[Vector2] = []
	for storm in sim.storms:
		centers.append(storm.actual_world_position())
	var idx := 0
	for storm in sim.storms:
		var rf: float = 600.0 + storm.r34_km()
		var radius_px: float = rf * Const.KM_TO_WORLD_PX
		if radius_px <= 1.0:
			idx += 1
			continue
		var selected := storm == focus
		# 圈颜色按这颗台风自己的半球：北红 / 南蓝（2026-12-06 用户要求）
		draw_circle(centers[idx], radius_px,
			hemi_color(storm, 0.08 if selected else 0.04))
		draw_arc(centers[idx], radius_px, 0.0, TAU, 96,
			hemi_color(storm, 0.55 if selected else 0.24), 2.0 if selected else 1.0, true)
		idx += 1
	# 选中台风与「影响圈相交」的其它台风连线
	if focus == null:
		return
	var fi := sim.storms.find(focus)
	if fi < 0:
		return
	for other in sim.storms:
		if other == focus:
			continue
		var geo: Dictionary = sim._pair_geometry(focus, other)
		if float(geo["d_km"]) <= float(geo["r_f_a"]) + float(geo["r_f_b"]):
			# 跨半球（异号涡度）：不互旋 → 不画藤原力连线（2026-12-06）
			if focus.northern != other.northern:
				continue
			var oi := sim.storms.find(other)
			if oi < 0:
				continue
			# 连线/端点也用选中台风所在半球的颜色
			draw_line(centers[fi], centers[oi], hemi_color(focus, 0.32), 1.0, true)
			draw_circle(centers[oi], 3.0, hemi_color(focus, 0.55))
