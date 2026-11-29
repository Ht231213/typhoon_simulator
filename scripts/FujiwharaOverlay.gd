class_name FujiwharaOverlay
extends Node2D
## 藤原效应可视化（F7 开关；仅多台模式、默认关闭）。
## 画每场台风的藤原影响半径圈（选中高亮），并在选中台风与相交台风之间连线。
## 分层：z_index=1 —— 在路径线（z0）之上、图标（z2）之下。

var sim: TyphoonSim = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE


func _process(_delta: float) -> void:
	if sim != null:
		queue_redraw()


func _draw() -> void:
	if sim == null or not Game.multi_mode or not sim.show_fujiwhara:
		return
	if sim.storms.is_empty():
		return
	var focus := sim.focus_storm()
	# 每场自己一个颜色（统一淡色系，避免抢视线）；选中台风加重
	var palette := [
		Color(0.45, 0.78, 1.0), Color(0.55, 0.90, 0.75),
		Color(0.85, 0.78, 0.45), Color(0.80, 0.60, 0.95),
		Color(0.95, 0.65, 0.55), Color(0.60, 0.85, 0.90),
	]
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
		var c: Color = palette[idx % palette.size()]
		var selected := storm == focus
		draw_circle(centers[idx], radius_px, Color(c.r, c.g, c.b, 0.08 if selected else 0.04))
		draw_arc(centers[idx], radius_px, 0.0, TAU, 96,
			Color(c.r, c.g, c.b, 0.55 if selected else 0.24), 2.0 if selected else 1.0, true)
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
			var oi := sim.storms.find(other)
			if oi < 0:
				continue
			draw_line(centers[fi], centers[oi], Color(0.50, 0.85, 1.0, 0.32), 1.0, true)
			draw_circle(centers[oi], 3.0, Color(0.50, 0.85, 1.0, 0.55))
