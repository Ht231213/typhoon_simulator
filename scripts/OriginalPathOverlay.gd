class_name OriginalPathOverlay
extends Node2D
## F7 开启时显示「原路径」（玩家画的 waypoints 意图线；不圆滑、直接折线）。
## 放在 PathLayer 之前 / z=-1：最底层，不盖住实际走过的轨迹。

var sim: TyphoonSim = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE


func _process(_delta: float) -> void:
	if sim != null:
		queue_redraw()


func _draw() -> void:
	if sim == null or not Game.multi_mode or not sim.show_fujiwhara:
		return
	if sim.storms.size() < 2:
		return
	var focus := sim.focus_storm()
	for storm in sim.storms:
		if storm.waypoints.size() < 2:
			continue
		var selected := storm == focus
		var col := Color(0.72, 0.84, 1.0, 0.22 if selected else 0.12)
		draw_polyline(storm.waypoints, col, 1.0 if not selected else 1.5, true)
