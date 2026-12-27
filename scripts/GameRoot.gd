extends Control
## 主游戏场景的装配脚本。
##
## 职责：
##   ① 按窗口大小把地图等比缩放并居中（窗口可缩放，不锁死尺寸）
##   ② 把 WPAC.png 的陆地掩膜采样给海温叠加层
##   ③ 按模式设置时间倍速（自动模式跑快一些）
##   ④ 风季结束时弹结果面板，并把成绩写进存档

const GRID_OVERLAY_PATH := "MapLayer/GridOverlay"
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const EnvLegendClass := preload("res://scripts/EnvLegend.gd")

@onready var map_area: PanelContainer = %MapArea
@onready var map_layer: Node2D = %MapLayer
@onready var fuji_overlay: Node2D = %FujiwharaOverlay
@onready var original_path_overlay: Node2D = %OriginalPathOverlay
@onready var map_sprite: Sprite2D = %MapSprite
@onready var field: OceanField = %GridOverlay
@onready var path_layer: PathLayer = %PathLayer
@onready var path_editor: Control = %PathEditor
@onready var sim: TyphoonSim = %TyphoonSim
@onready var sidebar: PanelContainer = %Sidebar
@onready var results_panel: Control = %ResultsPanel
@onready var zoom_out_button: Button = %ZoomOutButton
@onready var zoom_in_button: Button = %ZoomInButton
@onready var follow_check: CheckBox = %FollowCheck
## 170+ 登陆全屏闪白
var _flash_rect: ColorRect = null

## 调试面板（F6）。运行到 _ready 时才会被实例化出来。
var debug_panel: Node = null
## 探针：跟随鼠标显示鼠标所在点的海温/风切变。**单按 F3** 开关（2026-12-21 第二轮）。
var cell_probe: Node = null
## F3+Q 快捷键一览窗口（_ready 时实例化）
var shortcut_window: CanvasLayer = null
## F3+D 强度倾向诊断面板（1.3.1-beta.3 stage1）
var intensity_diag: CanvasLayer = null
## 屏幕坐标固定图例（F3+T 海温 / F3+W 风切变；不随地图缩放平移）
var env_legend: CanvasLayer = null
## F3 不再有「2 秒前缀」：单按 = 探针；F3+C/T/Q/W 用「同时按住」判断（Input.is_key_pressed(KEY_F3)）。
## 精细做法：F3 按下先只记 pending，keyup 时若这一按期间没触发过组合键才 toggle 探针；
## 这样 F3+T 只切海温色块，不会顺带把探针也开了。
var _f3_down_pending := false
var _f3_chord_used := false

## 地图缩放档位（2026-11-22 用户要求）：1x = 适应窗口看全图；≥2x 跟随选中台风
const ZOOM_LEVELS: Array[float] = [1.0, 2.0, 4.0, 8.0]
## 目标倍率 / 当前倍率（连续缩放 1x~8x；滚轮 0.1x/格，按钮跳整数档）
var _zoom_target := 1.0
var _zoom_current := 1.0
## 滚轮步长 / 平滑时间常数（秒，指数插值约 0.2~0.3s 稳定）
const ZOOM_WHEEL_STEP := 0.1
const ZOOM_SMOOTH_TAU := 0.09
## 平滑目标位置（map_layer.position 的最终值）
var _view_goal_pos := Vector2.ZERO
var _view_goal_valid := false
## 「适应窗口」时地图的 scale（窗口尺寸变了要重算）
var _fit_scale := 1.0
## F5 调试格子的显示状态：0=关 / 1=陆地格子 / 2=全部格子（陆地 + 192 格白框）
var _cell_view_state := 0
## 跟随插值：镜头目标也用亚 tick 插值，否则放大 8x 时地图每 tick 跳一大格
var _follow_storm: Storm = null
var _follow_prev := Vector2.ZERO
var _follow_cur := Vector2.ZERO
## 「跟随」勾选框：默认勾选（放大时跟随选中台风）；没台风时禁用
var _follow_enabled := true
## 右键拖动平移（非投放环节、放大状态）
var _panning := false
## 不跟随时的手动画面位置（map_layer.position）
var _manual_pos := Vector2.ZERO
var _manual_valid := false

# ------------------------- 跟随暂停（2026-12-06） -------------------------
## 跟的台风已经停在路径末尾、场上又没有别的在动的台风时：
## **暂时跳过每帧的跟随目标重算**（防抖），但「跟随」勾选框仍保持勾选（用户要求）。
## 恢复：投放新台风（_on_storm_started）/ 原台风又动起来 → 下一帧自动恢复。
var _follow_suspended := false
## 上一帧跟随目标（instance_id + 实际世界位置），用来算「速度≈0」
var _follow_probe_id := 0
var _follow_probe_pos := Vector2.ZERO
var _follow_probe_still := 0
## 「停住」判定：实际位置每帧位移 < EPS，且连续 STILL_FRAMES 帧（≈ 速度≈0）
const FOLLOW_STILL_EPS := 0.01
const FOLLOW_STILL_FRAMES := 2


func _on_game_save_error(message: String) -> void:
	_announce_save_error(message)


func _announce_save_error(message: String) -> void:
	if sidebar != null:
		sidebar._on_notice(message)


func _ready() -> void:
	ResourcePacks.apply_pack_font(GameSettings.icon_pack, GameSettings.pack_font(GameSettings.icon_pack))
	MusicManager.play_sim()
	# ESC 全暂停（get_tree().paused）时界面仍要能操作，所以本场景常驻处理
	process_mode = Node.PROCESS_MODE_ALWAYS

	# ⚠ 子节点会**继承** ALWAYS —— 那样 ESC 全暂停对 TyphoonSim / PathEditor 就无效了
	#    （这就是「ESC 暂停菜单不暂停模拟」的根因）。把该被暂停的两项显式设回 PAUSABLE。
	sim.process_mode = Node.PROCESS_MODE_PAUSABLE
	path_editor.process_mode = Node.PROCESS_MODE_PAUSABLE
	# 2026-11-22 用户报「ESC 暂停图标动画还在播」：PathLayer 之前继承 GameRoot 的 ALWAYS，
	# 暂停时 _process 仍在跑（程序化动画/插值不断），VideoStreamPlayer 也跟着 ALWAYS 继续播。
	# 这里显式设成 PAUSABLE → ESC 全暂停时图标停住、动画停住（暂停菜单本身仍是 ALWAYS）。
	path_layer.process_mode = Node.PROCESS_MODE_PAUSABLE
	# ACE 存档读写错误 → 侧栏提示（stage1：不再静默把坏档当空档）
	if not Game.save_error.is_connected(_on_game_save_error):
		Game.save_error.connect(_on_game_save_error)
	if Game.last_save_error != "":
		call_deferred("_announce_save_error", Game.last_save_error)

	# 点地图自动进入投放环节（不用先去侧栏点「添加台风」）
	path_editor.can_auto_place = _can_auto_place

	# 调试面板：查看/修改运算输入与台风数值（F6 开关）
	debug_panel = load("res://DebugPanel.tscn").instantiate()
	add_child(debug_panel)
	debug_panel.setup(sim, field)

	# 探针：跟随鼠标显示鼠标所在点的信息（单按 F3 开关；2026-12-21 第二轮）
	cell_probe = load("res://CellInspector.tscn").instantiate()
	add_child(cell_probe)
	cell_probe.setup(map_layer, field, sim)

	# F3+Q 快捷键一览窗口（2026-12-21 用户要求；风格同现有弹窗）
	shortcut_window = load("res://ShortcutWindow.tscn").instantiate()
	add_child(shortcut_window)
	# F3+D：强度倾向诊断（只读 sim 缓存，同一模型输出）
	intensity_diag = load("res://IntensityDiagPanel.tscn").instantiate()
	add_child(intensity_diag)
	intensity_diag.setup(sim)

	# 环境场图例：固定屏幕坐标 UI（不随地图缩放/平移）—— 2026-12-21 用户要求
	env_legend = EnvLegendClass.new()
	add_child(env_legend)
	env_legend.setup(map_area, field)

	# 地图容器不吃鼠标事件，点击交给 PathEditor 处理
	# （MapLayer 是 Node2D，没有 mouse_filter 属性；能用的是它下面的 PathLayer，已在场景里设为 IGNORE）
	map_area.mouse_filter = Control.MOUSE_FILTER_IGNORE

	# 陆地掩膜。
	# ⚠ WPAC_LAND.bmp 暂时**不启用**：它的投影/裁剪与 WPAC.png 不一致，
	#   实测把菲律宾海（146.75°E, 16.95°N）这类开阔洋面也判成陆地，
	#   台风北上时会被误判登陆、吃 -70 节/天的摩擦衰减，直接停止增强。
	#   等用户按 WPAC.png 的取景重导一份（PNG 透明掩膜）再打开。
	# 现在让它走地图像素启发式那条退路（浅海会被误判，但热带洋面基本正确）。
	field.build_land_mask(map_sprite.texture)

	path_editor.path_layer = path_layer
	path_editor.map_layer = map_layer          # 用于把点击位置换算成地图世界坐标
	# 路径点输入只由「投放环节」控制：玩家必须先点「添加台风」进入环节，
	# 才能在地图上标记路径点。退出环节后点击地图无效。

	sim.season_finished.connect(_on_season_finished)
	sim.notice.connect(func(t: String) -> void: pass)

	sidebar.visible = true
	results_panel.visible = false

	# 地图缩放 / 跟随 / 平移（2026-11-22，2026-11-29 改）
	flash_init()
	fuji_overlay.sim = sim
	original_path_overlay.sim = sim
	zoom_out_button.pressed.connect(_on_zoom_step.bind(-1))
	zoom_in_button.pressed.connect(_on_zoom_step.bind(1))
	follow_check.set_pressed_no_signal(true)
	follow_check.toggled.connect(_on_follow_toggled)
	# 投放环节强制 1x（规则④）：进入锁 1x、退出恢复原倍数
	path_editor.placement_changed.connect(_on_placement_changed)
	sim.storm_started.connect(_on_storm_started)
	sim.storm_finished.connect(_on_storm_finished)
	sim.super_landfall.connect(_on_super_landfall)
	# 点击地图但当前不能投放（冷却 / 暂停 / 上限）→ 把原因显示到侧栏，不再静默吞掉
	path_editor.placement_blocked.connect(
		func(msg: String) -> void: sidebar._on_notice(msg))
	set_process(true)                 # ≥2x 时每帧把镜头对准选中的台风

	map_area.resized.connect(_relayout)
	get_viewport().size_changed.connect(_relayout)
	_relayout()

	if not sim.auto_mode:
		sidebar._on_notice("点「添加台风」进入投放环节，然后在地图上标记路径点")
	# 读快照来自 .bak 的警告（TyphoonSim._ready 里 notice 发出时 UI 还没接；这里补显示）
	if Game.pending_snapshot_warning != "":
		sidebar._on_notice("读档警告：" + Game.pending_snapshot_warning)
		Game.pending_snapshot_warning = ""


## 右键拖动平移：必须放在 _input（GUI 之前），否则地图区控件会先把鼠标事件吃掉，
## 导致 _unhandled_input 收不到右键（2026-11-29 新包 bug）。
## 是否有文本输入控件持有焦点（Ctrl+Z/Y 等快捷键要跳过）。
func _has_text_focus() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit or f is SpinBox or f is OptionButton


## 单按 F3：开关「探针」（海温探针已改名，2026-12-21）。
func _toggle_probe() -> void:
	if cell_probe == null:
		return
	cell_probe.toggle()
	sidebar._on_notice("探针：%s" % ("开" if cell_probe._want_visible else "关"))


## F3+T：海温色块（1° EnvField.sst + 偏移 + 冷水坑）。
## 2026-12-21 第二轮：不再顺带开关探针（探针改单按 F3）。
func _toggle_sst_view() -> void:
	var sst_view_on: bool = not field.show_field
	field.show_field = sst_view_on
	field.queue_redraw()
	sidebar._on_notice("海温色块：%s（1° 环境场 + 偏移 − 冷水坑）" % ("开" if sst_view_on else "关"))


## F3+W：全图风切变强度叠层（1° EnvField.shear 当前月采样；再按一次关）
func _toggle_wind_shear_view() -> void:
	if not field.show_wind_shear:
		if not EnvFieldClass.has_variable("shear"):
			sidebar._on_notice("风切变数据缺失：assets/env/shear/*.png")
			return
		field.show_wind_shear = true
	else:
		field.show_wind_shear = false
	field.queue_redraw()
	sidebar._on_notice("风切变强度显示：%s（F3+W %s）" % [
		"开" if field.show_wind_shear else "关",
		"关闭" if field.show_wind_shear else "开启"])


func _open_shortcut_window() -> void:
	if shortcut_window != null:
		shortcut_window.open()


func _input(event: InputEvent) -> void:
	# 风季结算画面是模态：停住地图滚轮/拖动；GUI（结算面板自己的按钮）仍正常收事件。
	if results_panel != null and results_panel.visible:
		return
	if _handle_wheel_zoom(event):
		return
	_handle_pan_input(event)


func _unhandled_input(event: InputEvent) -> void:
	# 风季结算画面显示时，后面的快捷键全部不可用（F3/F6/F7/缩放/掩膜等）。
	if results_panel != null and results_panel.visible:
		return
	# F3+Q 快捷键窗口开着时：按键交给窗口自己（ESC 只关窗口）
	if shortcut_window != null and shortcut_window.visible:
		return
	if not (event is InputEventKey):
		return
	var fkey := event as InputEventKey

	# 1.3.1-beta.5（beta.5 D2 回归）：模态面板/菜单开着时，F3 前缀与组合键、F4~F7、R、+/− 缩放键等一律不处理。
	#   · 各面板自己的 ESC/关闭键由它们自己的 _unhandled_input 处理（子节点先于 GameRoot 收到；即使顺序反过来，
	#     这里只 return、不 set_input_as_handled，也不会吞掉它们的 ESC）。
	#   · F3 海温探针不算模态（_is_map_modal_open 已不含 cell_probe）：探针开着时滚轮缩放与快捷键照常，
	#     单按 F3 仍可把探针关掉。
	if _is_map_modal_open():
		return

	# 2026-12-21 第二轮：单按 F3 = 探针；F3+C/T/Q/W = 同时按住判断（Input.is_key_pressed(KEY_F3)）。
	# 精细做法：F3 按下先只记 pending，等 F3 松开时若这一按期间没触发过组合键才 toggle 探针
	# → F3+T 只切海温色块，不会顺带把探针也打开。
	if fkey.keycode == KEY_F3:
		if fkey.echo:
			return
		if not fkey.pressed:
			if _f3_down_pending and not _f3_chord_used and not _has_text_focus():
				_toggle_probe()
			_f3_down_pending = false
			_f3_chord_used = false
			get_viewport().set_input_as_handled()
			return
		if _has_text_focus():
			return
		_f3_down_pending = true
		_f3_chord_used = false
		get_viewport().set_input_as_handled()
		return

	# 路径撤销 / 重做：Ctrl+Z / Ctrl+Y（仅手动模式、投放环节、无输入框焦点、日期弹窗未开、非 ESC 暂停）
	if fkey.pressed and not fkey.echo:
		var key := fkey
		if key.ctrl_pressed and not key.alt_pressed and not key.shift_pressed \
				and not Game.auto_mode and path_editor.in_placement \
				and not get_tree().paused and not sidebar.date_dialog.visible \
				and not _has_text_focus():
			if key.keycode == KEY_Z:
				path_editor.undo()
				get_viewport().set_input_as_handled()
				return
			elif key.keycode == KEY_Y:
				path_editor.redo()
				get_viewport().set_input_as_handled()
				return
	if not fkey.pressed or fkey.echo:
		return

	# 2026-12-21 第二轮：组合键 = 按 C/T/Q/W 时 F3 正按着（同时按住即可，没有 2 秒限制）。
	# 没按 F3 时这些键照常走自己的行为（不触发组合）。
	if not _has_text_focus() and Input.is_key_pressed(KEY_F3):
		var pk := fkey.keycode
		if pk == KEY_C:
			_f3_chord_used = true
			print(sim.debug_text())
			sidebar._on_notice("已输出调试信息到控制台（F3+C）")
			get_viewport().set_input_as_handled()
			return
		elif pk == KEY_T:
			_f3_chord_used = true
			_toggle_sst_view()
			get_viewport().set_input_as_handled()
			return
		elif pk == KEY_Q:
			_f3_chord_used = true
			_open_shortcut_window()
			get_viewport().set_input_as_handled()
			return
		elif pk == KEY_W:
			_f3_chord_used = true
			_toggle_wind_shear_view()
			get_viewport().set_input_as_handled()
			return
		elif pk == KEY_D:
			_f3_chord_used = true
			if intensity_diag != null:
				intensity_diag.toggle()
			get_viewport().set_input_as_handled()
			return

	# ① 键盘 +/− 缩放跳档（2026-12-06 用户要求）：和侧栏 ＋/− 按钮**完全同一逻辑**
	#   （跳到「当前目标」的下一个/上一个整数档）。标题画面没有本场景，自然不生效；
	#   游戏内任意界面（含 ESC 暂停菜单 / 结果面板）都能用，输入框有焦点时不抢键。
	#   · 主键盘：不按 Shift 时 = / -；按 Shift 时 Godot 给 KEY_PLUS / KEY_UNDERSCORE
	#   · 小键盘：KEY_KP_ADD / KEY_KP_SUBTRACT（另用 physical_keycode 兜底布局差异）
	var zk := event as InputEventKey
	if not _has_text_focus():
		var kc := zk.keycode
		var pkc := zk.physical_keycode
		if kc == KEY_PLUS or kc == KEY_EQUAL or kc == KEY_KP_ADD \
				or pkc == KEY_EQUAL or pkc == KEY_KP_ADD:
			_on_zoom_step(1)
			get_viewport().set_input_as_handled()
			return
		if kc == KEY_MINUS or kc == KEY_UNDERSCORE or kc == KEY_KP_SUBTRACT \
				or pkc == KEY_MINUS or pkc == KEY_KP_SUBTRACT:
			_on_zoom_step(-1)
			get_viewport().set_input_as_handled()
			return
	# 输入框有焦点时不抢 F 键 / R 等快捷键（+/- 缩放上面已单独守卫）
	if _has_text_focus():
		return
	match (event as InputEventKey).keycode:
		KEY_R:
			# 重新采样陆地掩膜。⚠ 掩膜信息是 12 行 ASCII 图，
			# 绝对不能塞进侧边栏的提示标签（会把整个侧栏挤出窗口），只打到控制台。
			field.build_land_mask(map_sprite.texture)
			print(field.land_mask_info())
			sidebar._on_notice("已重新采样陆地掩膜（详细结果见控制台日志）")
			get_viewport().set_input_as_handled()
		KEY_F4:
			# 调试：循环切换掩膜可视化，用来人工比对掩膜到底贴不贴地图
			field.cycle_mask_view()
			sidebar._on_notice("掩膜显示：%s（再按 F4 切换）" % field.mask_view_name())
			get_viewport().set_input_as_handled()
		KEY_F5:
			# 调试格子显示（2026-11-22 合并原 G 键）：**3 态循环**
			#   ① 陆地格子（橙框）→ ② 全部格子（陆地 + 192 格白框）→ ③ 关
			_cell_view_state = (_cell_view_state + 1) % 3
			field.show_land_cells = _cell_view_state >= 1
			field.show_grid_lines = _cell_view_state == 2
			field.queue_redraw()
			if _cell_view_state == 1:
				var n := 0
				for i in Const.CELL_COUNT:
					if field.land_mask[i] == 1:
						n += 1
				sidebar._on_notice("格子：陆地（橙框 %d / %d 格）" % [n, Const.CELL_COUNT])
			elif _cell_view_state == 2:
				sidebar._on_notice("格子：全部（陆地 + 海温 %d 格白框）" % Const.CELL_COUNT)
			else:
				sidebar._on_notice("格子：关")
			get_viewport().set_input_as_handled()
		KEY_F6:
			# 调试**作弊**面板：只看 config/simulation.cfg 的 [debug] allow_debug_cheats（默认 false）
			if not Const.ALLOW_DEBUG_CHEATS:
				print("[F6] 调试作弊面板已在 config 关闭（[debug] allow_debug_cheats=false）")
				get_viewport().set_input_as_handled()
				return
			if debug_panel != null:
				debug_panel.toggle()
			get_viewport().set_input_as_handled()
		KEY_F7:
			# 2026-12-05：任意情况（单台/1 场/0 场）都能开关 F7；0 场时只是无内容
			sim.show_fujiwhara = not sim.show_fujiwhara
			sidebar._on_notice("藤原/影响圈显示：%s（F7 %s）" % [
				"开" if sim.show_fujiwhara else "关",
				"关闭" if sim.show_fujiwhara else "开启"])
			sim.state_changed.emit()
			fuji_overlay.queue_redraw()
			get_viewport().set_input_as_handled()


## 现在能不能直接在地图上开始标路径点（点地图自动进入投放环节用）。
## 条件与侧栏「添加台风」按钮保持一致，避免两边判定不一致。
## ⑤A-1 多台风：已有台风时**也能继续添加**（只受上限/风季/冷却限制）。
func _can_auto_place() -> bool:
	if sim == null:
		return false
	if sim.season_over:
		print("[auto-place] 拒绝第一下：风季已结束")
		return false
	if sim.paused and sim.season_mode:
		print("[auto-place] 拒绝第一下：风季中暂停不能投放")
		return false
	var ok := sim.can_deploy_now()
	if not ok:
		print("[auto-place] 拒绝第一下：storms=%d/%d cooldown=%.2f 天" % [
			sim.storms.size(), Game.max_active_storms(), sim.days_until_deploy()])
	return ok


# ============================ 地图缩放 / 跟随 / 平移（2026-11-22；2026-11-29 连续缩放+平滑） ============================
# 1x = 适应窗口看全图；1x~8x 连续缩放（滚轮 0.1x/格），按钮跳 ZOOM_LEVELS 档。
# 滚轮以鼠标位置为锚点，按钮以画面中心为锚点；缩放用指数插值平滑（约 0.2~0.3s）。
# 「跟随」勾选时按选中台风；未勾选时保持手动位置/可右键拖动。

## 窗口/地图区尺寸变了：重算「适应窗口」scale；以当前画面中心为锚点重算
func _relayout() -> void:
	var avail := map_area.size
	if avail.x <= 1.0 or avail.y <= 1.0:
		return
	var world_center := _view_center_world()
	_fit_scale = minf(avail.x / Const.MAP_W, avail.y / Const.MAP_H)
	if not (_follow_enabled and sim.focus_storm() != null):
		var s := _fit_scale * _zoom_target
		_manual_pos = _clamp_view(avail * 0.5 - world_center * s,
			Vector2(Const.MAP_W, Const.MAP_H) * s, avail)
		_manual_valid = true
	_apply_view(true)


## 当前画面中心对应的世界坐标（用**实际** scale，平滑中也能正确取锚点）
func _view_center_world() -> Vector2:
	var s := map_layer.scale.x
	if s <= 0.001:
		s = _fit_scale * _zoom_current
	if s <= 0.001:
		return Vector2(Const.MAP_W, Const.MAP_H) * 0.5
	return (map_area.size * 0.5 - map_layer.position) / s


## 计算目标画面位置；immediate=true 时立即套用（重排窗口用）
func _apply_view(immediate := false) -> void:
	var avail := map_area.size
	if avail.x <= 1.0 or avail.y <= 1.0:
		return
	var target_scale := _fit_scale * _zoom_target
	var map_size := Vector2(Const.MAP_W, Const.MAP_H) * target_scale
	var pos: Vector2
	var focus := sim.focus_storm()
	if _follow_enabled and focus != null:
		pos = avail * 0.5 - _follow_position(focus) * target_scale
	elif _manual_valid:
		pos = _manual_pos
	else:
		pos = (avail - map_size) * 0.5
	pos = _clamp_view(pos, map_size, avail)
	_view_goal_pos = pos
	_view_goal_valid = true
	if immediate:
		_zoom_current = _zoom_target
		var s := _fit_scale * _zoom_current
		map_layer.scale = Vector2(s, s)
		map_layer.position = pos
		_manual_pos = pos
		_manual_valid = true


## 跟随目标的亚 tick 插值（8x 下每 tick 跳 8 倍像素，插值到 60fps 才平滑）
func _follow_position(storm: Storm) -> Vector2:
	var w := storm.actual_world_position()
	if storm != _follow_storm:
		_follow_storm = storm
		_follow_prev = w
		_follow_cur = w
	elif w != _follow_cur:
		_follow_prev = _follow_cur
		_follow_cur = w
	return _follow_prev.lerp(_follow_cur, Engine.get_physics_interpolation_fraction())


## 放大时夹紧镜头：地图比可视区大的轴，保证地图边缘不进入 MapArea
func _clamp_view(pos: Vector2, map_size: Vector2, avail: Vector2) -> Vector2:
	if map_size.x >= avail.x:
		pos.x = clampf(pos.x, avail.x - map_size.x, 0.0)
	else:
		pos.x = (avail.x - map_size.x) * 0.5
	if map_size.y >= avail.y:
		pos.y = clampf(pos.y, avail.y - map_size.y, 0.0)
	else:
		pos.y = (avail.y - map_size.y) * 0.5
	return pos


## 改变缩放目标。anchor_local：锚点在本控件内的坐标（滚轮=鼠标，按钮=画面中心）
func _set_zoom_target(new_target: float, anchor_local: Vector2) -> void:
	new_target = clampf(new_target, 1.0, ZOOM_LEVELS[ZOOM_LEVELS.size() - 1])
	if absf(new_target - _zoom_target) < 0.0001:
		return
	var follow_now := _follow_enabled and sim.focus_storm() != null
	if not follow_now:
		var cur_s := map_layer.scale.x
		if cur_s <= 0.001:
			cur_s = _fit_scale * _zoom_current
		cur_s = maxf(cur_s, 0.001)
		# 鼠标/中心下的世界点，在目标倍率下仍保持在原屏幕位置
		var anchor_world := (anchor_local - map_layer.position) / cur_s
		var new_s := _fit_scale * new_target
		_manual_pos = _clamp_view(anchor_local - anchor_world * new_s,
			Vector2(Const.MAP_W, Const.MAP_H) * new_s, map_area.size)
		_manual_valid = true
		_view_goal_pos = _manual_pos
		_view_goal_valid = true
	_zoom_target = new_target
	_apply_view(false)


## ＋/− 按钮：跳到「当前目标」的下一个/上一个整数档（滚轮 1.3x 时 + → 2x）
func _on_zoom_step(dir: int) -> void:
	var new_target := _zoom_target
	if dir > 0:
		for lv in ZOOM_LEVELS:
			if lv > _zoom_target + 0.001:
				new_target = lv
				break
	else:
		for i in range(ZOOM_LEVELS.size() - 1, -1, -1):
			if ZOOM_LEVELS[i] < _zoom_target - 0.001:
				new_target = ZOOM_LEVELS[i]
				break
	_set_zoom_target(new_target, map_area.size * 0.5)
	var zoom := _zoom_target
	if zoom <= 1.0001:
		sidebar._on_notice("地图缩放：1x（适应窗口看全图）")
	elif _follow_enabled and sim.focus_storm() != null:
		sidebar._on_notice("地图缩放：%.1fx（跟随 %s）" % [zoom, sim.focus_storm().number_text()])
	else:
		sidebar._on_notice("地图缩放：%.1fx（自由平移：右键拖动 / 滚轮连续缩放）" % zoom)


## 鼠标滚轮：每次 ±0.1x，以鼠标位置为锚点（1x~8x）
func _handle_wheel_zoom(event: InputEvent) -> bool:
	if not (event is InputEventMouseButton):
		return false
	var mb := event as InputEventMouseButton
	if not mb.pressed:
		return false
	if mb.button_index != MOUSE_BUTTON_WHEEL_UP and mb.button_index != MOUSE_BUTTON_WHEEL_DOWN:
		return false
	# 1.3.1-beta.4 BUG5：任何菜单/面板开着都不要缩放地图（也不吞事件，让下面的面板自己处理）。
	if _is_map_modal_open():
		return false
	if not map_area.get_global_rect().has_point(mb.position):
		return false
	var dir := 1.0 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0
	var new_target := clampf(_zoom_target + dir * ZOOM_WHEEL_STEP, 1.0, ZOOM_LEVELS[ZOOM_LEVELS.size() - 1])
	_set_zoom_target(new_target, mb.position - map_area.global_position)
	get_viewport().set_input_as_handled()
	return true


## 地图滚轮 / 快捷键守卫——以下任一「菜单/面板开」即不缩放、不处理快捷键：
##  ① get_tree().paused（ESC 暂停菜单 / 风季结算已暂停）；
##  ② ResultsPanel.visible（风季结算）；③ Sidebar.DateDialog.visible（日期框）；
##  ④ F6 DebugPanel.visible；⑤ F3+D 强度诊断.visible；
##  ⑥ F3+Q 快捷键一览.visible；⑦ PauseLayer.root.visible（ESC 暂停根面板）或 PauseLayer._settings.visible
##     （游戏内设置/它的文件框，通常同时 get_tree().paused=true，这里再兜底）。
## ⚠ 1.3.1-beta.5（beta.5 D2 回归）：**F3 海温探针（CellInspector）不算模态**——它是跟随鼠标的悬浮提示，
##   mouse_filter=IGNORE，开探针时仍可用滚轮缩放、用快捷键；所以这里故意不包含 cell_probe。
func _is_map_modal_open() -> bool:
	if get_tree().paused:
		return true
	if results_panel != null and results_panel.visible:
		return true
	if sidebar != null and sidebar.date_dialog != null and sidebar.date_dialog.visible:
		return true
	for layer in [debug_panel, shortcut_window, intensity_diag]:
		if layer != null and layer is CanvasLayer and (layer as CanvasLayer).visible:
			return true
	var pause_layer := get_node_or_null("PauseLayer")
	if pause_layer != null:
		var root_panel: Variant = pause_layer.get("root")
		if root_panel != null and root_panel is Control and (root_panel as Control).visible:
			return true
		var inline_settings: Variant = pause_layer.get("_settings")
		if inline_settings != null and inline_settings is Control and (inline_settings as Control).visible:
			return true
	return false


func _refresh_zoom_buttons() -> void:
	zoom_out_button.disabled = _zoom_target <= 1.0001
	zoom_in_button.disabled = _zoom_target >= ZOOM_LEVELS[ZOOM_LEVELS.size() - 1] - 0.0001


## 「跟随」勾选框：没台风时禁用（保持勾选状态，台风回来自动恢复）
func _refresh_follow_checkbox() -> void:
	if follow_check == null:
		return
	follow_check.disabled = sim.focus_storm() == null
	follow_check.set_pressed_no_signal(_follow_enabled)


func _set_follow_enabled(on: bool) -> void:
	_follow_enabled = on
	if follow_check != null:
		follow_check.set_pressed_no_signal(on)


func _on_follow_toggled(pressed: bool) -> void:
	_follow_enabled = pressed
	# 重新勾上「跟随」→ 清掉「停住挂起」（2026-12-06）
	_follow_suspended = false
	_follow_probe_id = 0
	_follow_probe_still = 0
	if pressed:
		if sim.focus_storm() == null and not sim.storms.is_empty():
			sim.select_storm_index(0)
		_view_goal_valid = false
		_apply_view(false)
	else:
		_manual_pos = map_layer.position
		_manual_valid = _zoom_target > 1.0001
		_view_goal_pos = _manual_pos
		_view_goal_valid = true


## 投放环节：**不再强制 1x**，可以正常缩放 / 右键拖动（2026-11-29 用户改）
func _on_placement_changed(in_placement: bool) -> void:
	if in_placement:
		sidebar._on_notice("投放阶段：可缩放地图 / 右键拖动，标点后点「投放台风」")
	_refresh_zoom_buttons()
	_refresh_follow_checkbox()


## 投放成功：自动勾选「跟随」并选中/跟随新台风（1x 时只勾选，放大后才跟镜头）
## 台风消散：有剩余台风则切换跟随，没有则镜头保持原位
func _on_storm_finished(_record: Game.StormRecord) -> void:
	if sim.storms.is_empty():
		_manual_pos = map_layer.position
		_manual_valid = true
		_view_goal_pos = _manual_pos
		_view_goal_valid = true
		_follow_storm = null
		_follow_prev = Vector2.ZERO
		_follow_cur = Vector2.ZERO
		return
	var next := sim.focus_storm()
	if next != null:
		_follow_storm = null
		_follow_prev = next.actual_world_position()
		_follow_cur = _follow_prev
		_view_goal_valid = false
		if _zoom_target > 1.0001:
			_apply_view(false)


func _on_storm_started(storm: Storm) -> void:
	if storm == null:
		return
	sim.select_storm(storm)
	_follow_enabled = true
	# 新台风投放 → 立刻解除「停住挂起」（2026-12-06）
	_follow_suspended = false
	_follow_probe_id = 0
	_follow_probe_still = 0
	if follow_check != null:
		follow_check.set_pressed_no_signal(true)
	if _zoom_target > 1.0001:
		_view_goal_valid = false
		_apply_view(false)


## 右键拖动平移：仅「放大（目标>1）+ 非日期弹窗」生效；拖动即取消「跟随」
func _handle_pan_input(event: InputEvent) -> bool:
	if get_tree().paused:
		return false
	if sidebar != null and sidebar.date_dialog.visible:
		return false
	if _zoom_target <= 1.0001:
		return false
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				if not map_area.get_global_rect().has_point(mb.position):
					return false
				_panning = true
				_manual_pos = map_layer.position
				_manual_valid = true
				_view_goal_pos = _manual_pos
				_view_goal_valid = true
				_set_follow_enabled(false)
				sidebar._on_notice("拖动画面中（已取消跟随；可在侧栏重新勾选「跟随」）")
			else:
				_panning = false
			get_viewport().set_input_as_handled()
			return true
	elif event is InputEventMouseMotion and _panning:
		var mm := event as InputEventMouseMotion
		var s := map_layer.scale.x
		var map_size := Vector2(Const.MAP_W, Const.MAP_H) * s
		_manual_pos = _clamp_view(_manual_pos + mm.relative, map_size, map_area.size)
		_manual_valid = true
		_view_goal_pos = _manual_pos
		_view_goal_valid = true
		map_layer.position = _manual_pos        # 拖动立即跟手，不走缩放平滑
		get_viewport().set_input_as_handled()
		return true
	return false


## 更新「跟随挂起」状态，返回本帧是否挂起（2026-12-06 用户要求）。
##
## 「停住」判据（两条件同时成立）：
##   ① 目标台风已到路径末尾：`Storm.track_done()`（最后一段 segment_progress 已夹到 1.0，不再沿路径前进）
##   ② 速度 ≈ 0：连续 FOLLOW_STILL_FRAMES 帧 `actual_world_position()` 位移 < FOLLOW_STILL_EPS
##      （0.01 世界像素；正常移动的台风每帧约 0.5~1 px，不会误判）
## 再加一个前提：**场上没有其他「还能跟」的台风**（其余台风也都 track_done）。
## 满足 → 本帧不重算跟随目标（相机停在原处，防抖）；勾选框不动、_follow_enabled 不变。
func _update_follow_suspension() -> bool:
	if sim == null or not _follow_enabled:
		_follow_probe_id = 0
		_follow_probe_still = 0
		_follow_suspended = false
		return false
	var focus := sim.focus_storm()
	if focus == null:
		# 没有可跟的台风：交给 _apply_view 的手动位置/居中分支（本来就不会抖）
		_follow_probe_id = 0
		_follow_probe_still = 0
		_follow_suspended = false
		return false
	var pos := focus.actual_world_position()
	var id := focus.get_instance_id()
	if id != _follow_probe_id:
		# 刚换跟随目标 → 重新开始测速
		_follow_probe_id = id
		_follow_probe_pos = pos
		_follow_probe_still = 0
	elif pos.distance_to(_follow_probe_pos) < FOLLOW_STILL_EPS:
		_follow_probe_still += 1
	else:
		_follow_probe_still = 0
	_follow_probe_pos = pos
	var stopped := focus.track_done() and _follow_probe_still >= FOLLOW_STILL_FRAMES
	if not stopped:
		_follow_suspended = false
		return false
	# 还有别的台风在走 → 不算「没有其他台风可跟」，继续正常跟随
	for s in sim.storms:
		if s == focus:
			continue
		if not s.track_done():
			_follow_suspended = false
			return false
	_follow_suspended = true
	return true


## 当前是否因「跟的台风停住」而暂时挂起跟随（勾选框仍是勾选状态；调试/探针用）
func follow_suspended() -> bool:
	return _follow_suspended


## 每帧：刷新按钮/勾选框；缩放按指数插值逼近目标；跟随/手动位置都走同一个 goal
func _process(delta: float) -> void:
	if get_tree().paused:
		return
	_refresh_zoom_buttons()
	_refresh_follow_checkbox()
	# 2026-12-06：目标台风停住且没有其他台风可跟 → **跳过跟随目标重算**（防抖）。
	# 注意只跳过 goal 重算；下面的缩放/平滑照常跑，所以挂起期间滚轮/＋− 缩放仍然可用。
	# 2026-12-20 用户修：sim.paused（模拟暂停）时**不再整段 return** → 否则缩放 lerp 也停掉、
	# 缩放操作没反应。暂停时跳过「每帧重算跟随 goal」（防抖），但下面缩放平滑照常跑；
	# 用户点＋−/滚轮时 _set_zoom_target() 已先 _apply_view(false) 算好新 goal（暂停时也可用）。
	if not sim.paused:
		if not _update_follow_suspension():
			_apply_view(false)
	if not _view_goal_valid:
		return
	var t := 1.0 - exp(-delta / ZOOM_SMOOTH_TAU)
	_zoom_current = lerpf(_zoom_current, _zoom_target, t)
	var s := _fit_scale * _zoom_current
	map_layer.scale = Vector2(s, s)
	map_layer.position = map_layer.position.lerp(_view_goal_pos, t)
	if absf(_zoom_current - _zoom_target) < 0.001:
		_zoom_current = _zoom_target
		map_layer.scale = Vector2(_fit_scale * _zoom_current, _fit_scale * _zoom_current)
		map_layer.position = _view_goal_pos
func _on_season_finished() -> void:
	var saved := Game.commit_session_to_save()
	# 1.3.1-beta.4 BUG4：结算画面是模态。先收掉可能浮在结算上方的调试/探针面板，
	# 再 show_results（内部 get_tree().paused=true），并暂停音频/视频——与 ESC 暂停菜单一致。
	if debug_panel != null and debug_panel is CanvasLayer and (debug_panel as CanvasLayer).visible:
		debug_panel.close()
	if cell_probe != null and cell_probe is CanvasLayer:
		cell_probe.close()
	if intensity_diag != null:
		intensity_diag.visible = false
	if shortcut_window != null:
		shortcut_window.close()
	if sidebar != null and sidebar.date_dialog != null and sidebar.date_dialog.visible:
		sidebar.date_dialog.hide()
	results_panel.show_results(saved)
	MusicManager.set_paused(true)
	sim.set_background_audio_paused(true)
	path_layer.set_videos_paused(true)
	sidebar._on_notice("风季结束，成绩已写入 %s" % Game.save_path_absolute())



func _exit_tree() -> void:
	# 离开模拟场景 → 停模拟音乐（标题画面会自己播 music.titlescreen）
	MusicManager.stop_sim()

## 全屏闪白：170+ 超顶超登陆时触发
func flash_init() -> void:
	_flash_rect = ColorRect.new()
	_flash_rect.color = Color(1, 1, 1, 0)
	_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flash_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_flash_rect.z_index = 30
	add_child(_flash_rect)


func _on_super_landfall() -> void:
	if _flash_rect == null:
		return
	_flash_rect.visible = true
	_flash_rect.color = Color(1, 1, 1, 0.85)
	var tw := create_tween()
	tw.tween_property(_flash_rect, "color:a", 0.0, 1.0)
	tw.finished.connect(_on_flash_finished)


func _on_flash_finished() -> void:
	if _flash_rect != null:
		_flash_rect.visible = false
