extends Node
## [autoload: AndroidCompat] 安卓分支专用适配层（安全区 / 返回键 / 平台判断）。
##
## 只在 `android` 分支注册（project.godot 的 [autoload] 段）。
## 桌面运行同样安全：安全区 inset 全 0，返回键通知也不会触发。
##
## 安全区：
##   `DisplayServer.get_display_safe_area()` 给的是**物理像素**，
##   这里换算成「逻辑像素」inset 后叠加到注册过的 MarginContainer 四边，
##   避免刘海/挖孔/圆角挡住按钮。窗口尺寸或旋转变化时自动重算。
##
## 返回键：
##   project.godot 设 `application/config/quit_on_go_back=false`，
##   安卓返回键改由这里分发（关设置 → 取消暂停 → 暂停 → 退出）。
##   依赖节点分组：settings_overlay / pause_layer / game_root。

const GROUP_SETTINGS_OVERLAY := "settings_overlay"
const GROUP_PAUSE_LAYER := "pause_layer"
const GROUP_GAME_ROOT := "game_root"

## 测试钩子：桌面截图/验证时可手动设成想模拟的安全区 inset（逻辑像素）。
## 任一分量 < 0 = 不启用（默认），按真实 DisplayServer 计算。
static var test_insets := Vector4(-1, -1, -1, -1)

## [{node: MarginContainer, base: Vector4}] 已注册的安全区容器
var _safe_entries: Array = []


func _ready() -> void:
	# 暂停（get_tree().paused）时返回键仍要能用
	process_mode = Node.PROCESS_MODE_ALWAYS
	var vp := get_viewport()
	if vp != null and not vp.size_changed.is_connected(_on_viewport_size_changed):
		vp.size_changed.connect(_on_viewport_size_changed)
	_apply_safe_areas()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		_handle_back()


# ============================ 平台判断 ============================

func is_android() -> bool:
	return OS.has_feature("android")


func is_editor() -> bool:
	return OS.has_feature("editor")


# ============================ 安全区 ============================

## 安全区 inset（逻辑像素，顺序 left / top / right / bottom）。桌面返回全 0。
func safe_insets() -> Vector4:
	if test_insets.x >= 0.0:
		return test_insets
	if not is_android():
		return Vector4.ZERO
	var win := DisplayServer.window_get_size()
	if win.x <= 0 or win.y <= 0:
		return Vector4.ZERO
	var screen := DisplayServer.screen_get_size()
	if screen.x <= 0 or screen.y <= 0:
		return Vector4.ZERO
	# 只有窗口≈屏幕（沉浸式全屏）时，屏幕坐标才能直接换算；分屏/小窗直接不处理
	if absi(screen.x - win.x) > 4 or absi(screen.y - win.y) > 4:
		return Vector4.ZERO
	var vp := get_viewport()
	var vis := vp.get_visible_rect().size if vp != null else Vector2(win)
	if vis.x <= 0.0 or vis.y <= 0.0:
		return Vector4.ZERO
	var sx := vis.x / float(win.x)
	var sy := vis.y / float(win.y)
	var safe: Rect2i = DisplayServer.get_display_safe_area()
	var left := float(safe.position.x) * sx
	var top := float(safe.position.y) * sy
	var right := float(screen.x - safe.position.x - safe.size.x) * sx
	var bottom := float(screen.y - safe.position.y - safe.size.y) * sy
	return Vector4(maxf(left, 0.0), maxf(top, 0.0), maxf(right, 0.0), maxf(bottom, 0.0))


## 把一个 MarginContainer 注册为「安全区容器」：
## 它**第一次**注册时的四边 margin 记作 base（存在节点 meta 上），之后自动叠加安全区 inset。
## 重复注册同一节点只更新引用、不会把已经叠加过 inset 的 margin 再当基准重复叠加。
const META_SAFE_BASE := "_android_safe_base"

func register_safe_area(margin: MarginContainer) -> void:
	if margin == null:
		return
	if not margin.has_meta(META_SAFE_BASE):
		margin.set_meta(META_SAFE_BASE, Vector4(
			float(margin.get_theme_constant("margin_left")),
			float(margin.get_theme_constant("margin_top")),
			float(margin.get_theme_constant("margin_right")),
			float(margin.get_theme_constant("margin_bottom"))))
	var base: Vector4 = margin.get_meta(META_SAFE_BASE)
	for e in _safe_entries:
		if e.get("node") == margin:
			e["base"] = base
			_apply_one(e)
			return
	_safe_entries.append({"node": margin, "base": base})
	_apply_one(_safe_entries[_safe_entries.size() - 1])


func _apply_one(entry: Dictionary) -> void:
	var node: MarginContainer = entry.get("node")
	if node == null or not is_instance_valid(node):
		return
	var ins := safe_insets()
	var b: Vector4 = entry.get("base", Vector4.ZERO)
	node.add_theme_constant_override("margin_left", int(roundf(b.x + ins.x)))
	node.add_theme_constant_override("margin_top", int(roundf(b.y + ins.y)))
	node.add_theme_constant_override("margin_right", int(roundf(b.z + ins.z)))
	node.add_theme_constant_override("margin_bottom", int(roundf(b.w + ins.w)))


func _apply_safe_areas() -> void:
	var i := _safe_entries.size() - 1
	while i >= 0:
		var e: Dictionary = _safe_entries[i]
		var n = e.get("node")
		if n == null or not is_instance_valid(n) or not (n as Node).is_inside_tree():
			_safe_entries.remove_at(i)
		else:
			_apply_one(e)
		i -= 1


func _on_viewport_size_changed() -> void:
	_apply_safe_areas()


# ============================ 返回键 ============================

func _first_in_group(group: String) -> Node:
	var nodes := get_tree().get_nodes_in_group(group)
	return nodes[0] if not nodes.is_empty() else null


## 安卓返回键：关设置 → 取消暂停 → 暂停 → 退出。
func _handle_back() -> void:
	# ① 可见的设置覆盖层优先关闭（约定：组内节点实现 close()，否则隐藏）
	for n in get_tree().get_nodes_in_group(GROUP_SETTINGS_OVERLAY):
		if not is_instance_valid(n):
			continue
		if n is CanvasItem and not (n as CanvasItem).visible:
			continue
		if n.has_method("close"):
			n.close()
			return
		if n is CanvasItem:
			(n as CanvasItem).visible = false
			return
	# ② 整体暂停中 → 恢复
	if get_tree().paused:
		var pause_layer := _first_in_group(GROUP_PAUSE_LAYER)
		if pause_layer != null and pause_layer.has_method("resume"):
			pause_layer.resume()
			return
		get_tree().paused = false
		return
	# ③ 游戏中 → 弹出暂停菜单
	var scene := get_tree().current_scene
	if scene != null and scene.is_in_group(GROUP_GAME_ROOT):
		var pause_layer2 := _first_in_group(GROUP_PAUSE_LAYER)
		if pause_layer2 != null and pause_layer2.has_method("pause"):
			pause_layer2.pause()
			return
	# ④ 其余（标题画面等）→ 退出
	get_tree().quit()
