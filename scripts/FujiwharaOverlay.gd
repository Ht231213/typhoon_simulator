class_name FujiwharaOverlay
extends Node2D
## 藤原效应可视化（F7 开关；仅多台模式、默认关闭）。
## 在选中台风周围画 d_int 影响范围圈，并给范围内其它台风画连线。
## 分层：z_index=1 —— 在路径线（z0）之上、图标（z2）之下。

var sim: TyphoonSim = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE


func _process(_delta: float) -> void:
	# 开关/选中/距离变化都反映到重绘；每帧重绘成本很低（最多 5 个圆）
	if sim != null:
		queue_redraw()


func _draw() -> void:
	if sim == null or not Game.multi_mode or not sim.show_fujiwhara:
		return
	var focus := sim.focus_storm()
	if focus == null or sim.storms.size() < 2:
		return
	var center := focus.actual_world_position()
	for other in sim.storms:
		if other == focus:
			continue
		var geo: Dictionary = sim._pair_geometry(focus, other)
		var radius_px: float = float(geo["d_int"]) * Const.KM_TO_WORLD_PX
		if radius_px <= 1.0:
			continue
		# 柔和填充 + 细描边，避免遮挡地图
		draw_circle(center, radius_px, Color(0.35, 0.70, 1.0, 0.07))
		draw_arc(center, radius_px, 0.0, TAU, 96, Color(0.45, 0.78, 1.0, 0.30), 1.0, true)
		# 只有进入范围（中心距 ≤ d_int）的台风才画连线
		if float(geo["d_km"]) <= float(geo["d_int"]):
			var p := other.actual_world_position()
			draw_line(center, p, Color(0.45, 0.85, 1.0, 0.35), 1.0, true)
			draw_circle(p, 3.0, Color(0.45, 0.85, 1.0, 0.55))
