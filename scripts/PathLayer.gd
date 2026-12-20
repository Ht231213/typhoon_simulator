class_name PathLayer
extends Node2D
## 台风路径、路径点、风圈与**台风图标**的绘制层。
##
## 1.2.2 起图标改成「方案包（zip）」系统（用户 2026-11-05 定）：
##   · 方案包 = `<游戏目录>/assets/icons/<方案名>.zip`，内含 index.json + mainicon/ landfall/ particle/
##   · 事件 ID 查表拿到包内相对路径 → 直接读文件播放（`IconPacks` 负责）
##   · 查不到的 ID → **程序化渲染**（画圆 + 等级文字；170+ 扩展档就是这么来的）
##   · 换档：0.25 s 叠化 + 相位对齐（同一视频 5.0 s 周期，seek 到相同进度）
##
## 风圈（R34 两圈）画在图标的**下层**（本层 `_draw()` 永远在子节点下面）。
##
## 坐标：世界坐标（地图像素，原点在左上角）。

const IconPacksLoader := preload("res://scripts/ResourcePacks.gd")
const TrackArchiveClass := preload("res://scripts/TrackArchive.gd")
const VIDEO_SHADER := preload("res://assets/shaders/video_unpremultiply.gdshader")

## 图标世界直径的**兜底值**（像素）。用户会手动改这个数。
## 单个方案可以在 index.json 里写 `icon_size` 覆盖它（见 _apply_pack_icon_size）。
const ICON_DIAMETER_FALLBACK := 100.0
## 登陆特效视频的显示直径（世界像素）
const LANDFALL_VIDEO_DIAMETER := 150.0
## 登陆状态条（2026-12-07 用户要求多实例）：
##   · 每次登陆独立一条，互不覆盖；从屏幕底部移入 → 登陆点下方 20px；2.0x → 1.0x 缩放；
##   · 之后随生命周期逐渐上移/淡出；只显示登陆风速 + 气压（不再显示等级文字）。
const LANDFALL_TEXT_TTL := 3.0        # 存活秒数
const LANDFALL_TEXT_INTRO := 0.5      # 从屏幕底部移入 + 缩放归位的时长
const LANDFALL_TEXT_BELOW := 20.0     # 最终位置：登陆点下方像素
const LANDFALL_TEXT_DRIFT := 20.0     # 生命周期内逐渐上移的像素
const LANDFALL_TEXT_FADE := 0.7       # 末尾淡出时长
const LANDFALL_TEXT_MAX := 8          # 同屏最多保留条数
## 粒子 / 瞬间特效的显示直径
const FX_ERI_SIZE := 170.0
const FX_NOTE_TS_SIZE := 140.0
## 换档叠化时长
## ⚠ 用户 2026-11-08：升级特效/音效在 34 kt 那一 tick 立刻触发（实测图标 ID 也是同 tick 切换），
## 但 0.25 s 叠化让旧图标还明显可见 → 感觉「图标晚到」。缩到 0.10 s 与特效同步。
const VIDEO_FADE_SECONDS := 0.10
## 视频图标的相位周期：素材实测 5.0 秒一圈，换档时按这个取模对齐
const VIDEO_PHASE_SECONDS := 5.0
## 消散淡出时长
const ICON_FADE_SECONDS := 1.0

# ------------------------- 当前这场台风的轨迹 -------------------------
## 用 Packed 数组（1.3 ④）：归档/导出要和 TrackArchive.Track 同一套类型，复制零成本。
var points := PackedVector2Array()
var intensities := PackedFloat32Array()
## 每个路径点对应的变性阶段（Storm.Phase 的整数值），用来把变性后的那一段画成白色虚线
var phases := PackedInt32Array()

# ------------------------- 历史路径（1.3 ④，本局保留、不落盘）-------------------------
## 本局所有已结束/已停止台风的轨迹（旧 → 新）。
## 1.3 起每场台风结束**一定保留**，下一场开始时只清「当前轨迹」，不碰这里。
var archive := TrackArchiveClass.new()
## ⑤A-1 多台风：**每场活跃台风一个独立视图实例**。
## 本层（场景里那个 %PathLayer）只负责「历史归档 + 投放点」；
## 每个活跃台风的图标/风圈/当前轨迹由它自己的视图实例画（见 create_storm_view）。
var live_views: Array = []
## 导出专用：忽略「显示台风路径」开关（导出和显示是两回事，用户 2026-11-22 定）
var ignore_show_tracks := false
## 上次生效的「显示台风路径」开关（变了要重绘）
var _show_tracks_cache := true
## 当前轨迹的绘制命令缓存（2026-11-22 性能修复 C）：
## 只有轨迹长出新点（points/phases/intensities 尺寸变化）才重建命令；
## 图标位置每 tick（30 Hz）都会 queue_redraw，但轨迹点只在移动 >6 px（≈4 Hz）时才追加，
## 所以绝大多数重绘直接用缓存，不再每帧跑一遍平滑+取色。
var _cur_cmds: Array = []
var _cur_cmd_sig := -1

# ------------------------- 台风当前位置 -------------------------
var live_position := Vector2.ZERO
## 北/南半球：决定图标使用 north/ 还是 south/ 系列
var live_northern := true
## 2026-11-22 平滑：世界坐标每个物理 tick 才更新一次（30Hz），放大到 2x~8x 后
## 每 tick 的屏幕位移会被放大 2~8 倍 → 图标/文字一动不动就跳一下（用户报「抽风」）。
## 这里保存上一 tick 的位置，在 _process 里按 Engine.get_physics_interpolation_fraction()
## 做亚 tick 插值，渲染用 _render_position（60fps 平滑），数据仍用 live_position。
var _prev_live_position := Vector2.ZERO
var _render_position := Vector2.ZERO
## 新台风缩放进入（<0.5s；手写插值；只作用于视频图标）
const SPAWN_SCALE_SECONDS := 0.10
var _spawn_time := SPAWN_SCALE_SECONDS
var _spawn_scale := 1.0
var _spawn_ease := 1.0
## 名称入场：首次出现 / 编号或名称变化时触发
var _name_intro_time := 0.1
var _name_intro_ease := 1.0
var _name_old_text := ""
var _name_out_time := 0.1
var _name_out_ease := 1.0
var _name_delay := 0.0
var _frozen := false
## 2026-12-20：暂停时视频也要停。_frozen = 模拟「暂停」按钮（TyphoonSim.toggle_pause → set_frozen）；
## _videos_paused_external = ESC 全暂停（PauseLayer → set_videos_paused / NOTIFICATION_PAUSED）。
## 两者取 OR 应用：恢复其中一个时，另一个仍然暂停；全部解除才恢复播放。
var _videos_paused_external := false


func play_spawn_scale() -> void:
	_spawn_time = 0.0
	_spawn_scale = 1.4
	_spawn_ease = 0.0
	_apply_spawn_scale()


func _apply_spawn_scale() -> void:
	for v in [_icon_video, _icon_video_prev]:
		if v != null:
			v.pivot_offset = v.size * 0.5
			v.scale = Vector2(_spawn_scale, _spawn_scale)
	if _single_sprite != null:
		_single_sprite.scale = Vector2(_spawn_scale, _spawn_scale)
	_redraw_icon()


var _has_render_pos := false
## 视频图标是 Control：会被 gui/common/snap_controls_to_pixels 吸附到整数像素。
## 套一个 Node2D 锚点做亚像素移动（视频自身 position 恒为 0），避免放大后按整数格跳动。
var _icon_anchor: Node2D = null
## 图标绘制层（程序化图标/风圈/等级文字；z=2）
var _icon_layer: Node2D = null
## 「禁用圆滑路径线」开关的缓存值（变了要清轨迹命令缓存 / 归档缓存）
var _smooth_disabled_cache := false
## 父层 _draw 次数（调试/性能探针用：路径线应只在新增点等变化时重绘）
var _draw_count := 0
var live_intensity := 0.0
var live_phase := 0                   ## Storm.Phase：0 热带 / 1 变性中 / 2 温带
## 当前台风所在海温（℃）与纬度（给程序化渲染/未来配色用）
var live_sst := -1.0
## 变性中途的副热带子状态（显示 ST）
var live_subtype_st := false
var live_lat := 999.0
## 隐藏时同步收掉图标（`TyphoonSim` 里有两处直接 `path.live_visible = false`）
var live_visible := false:
	set(value):
		live_visible = value
		if not value:
			_begin_icon_fade()

## 当前方案名（GameSettings.icon_pack；"" = 没有方案 → 全程序化）
var icon_pack := ""

## 图标世界直径（世界像素）
var icon_diameter := ICON_DIAMETER_FALLBACK

# ------------------------- 图标视频 -------------------------
var _icon_video: VideoStreamPlayer = null
var _icon_video_prev: VideoStreamPlayer = null
## 当前正在播的事件 ID（换档判断用）
var _icon_video_id := ""
var _video_fade := 0.0
## 当前图标是否走「程序化渲染」兜底（决定 _draw() 画不画那个圆）
var _procedural_icon := false
## type=single 方案用的单张图片（png/jpg）
var _single_sprite: Sprite2D = null
## 内置方案模式：0 = 用方案包；1 = Default（1.1.1 两圈+小点）；2 = Advanced default（彩色盘+文字）
var _builtin_mode := 1
var _icon_tier := ""                  ## 当前档位/事件 ID 的短名（调试/测试用）
## 当前图标是否用了「玩家自定义扩展档位」（用了就不再做 170+ 渲染变色）
var _icon_uses_extension := false
## 上次生效的「等级扩展图标」开关（变了要重建图标）
var _tier_variants_cache := true
## 视频图标的原始宽高比（高/宽）：EX 素材是 400×600（比例 1.5），
## 不能强制拉成正方形，否则画面内容会变小（用户 2026-11-08 报 EX 比其他图标小）。
var _icon_ratio_cache: Dictionary = {}
var _icon_ratio := 1.0
## _smooth_polyline 每个采样点对应的「原始路径参数」（0 = 起点，n-1 = 终点）
var _smooth_params: PackedFloat32Array = []

# ------------------------- 其它特效播放器 -------------------------
var _landfall_video: VideoStreamPlayer = null
var _fx_eri: VideoStreamPlayer = null
var _fx_note_ts: VideoStreamPlayer = null

# ------------------------- 消散淡出 -------------------------
var _icon_fade := 1.0
var _icon_fading := false
## 消散渐隐总 alpha（2026-12-06）：1=正常，0=全透明。由 TyphoonSim 在台风
## 「走到最后一段 / 判散」时每物理帧驱动 1→0（0.8s），图标/风圈/名称/登陆文字
## 全部乘这个系数一起淡出，淡完才 _finish_storm。见 set_dissolve_alpha()。
var _dissolve := 1.0

# ------------------------- 手动模式待投放点 -------------------------
var pending_waypoints: Array[Vector2] = []
## 程序化登陆特效（视频缺失时的兜底）：[{pos, kt, age, ttl}]
var landfall_effects: Array[Dictionary] = []
## 名称/登陆文字：当前台风显示名、历史峰值、是否已正式命名
var storm_display_name := ""
var storm_peak_kt := 0.0
var storm_named := false
var landfall_texts: Array[Dictionary] = []
## 名称/登陆文字独立绘制层（z=25）
var _text_layer: Node2D = null


func _ready() -> void:
	# ESC 全暂停时停住本层（程序化动画/插值/视频都不再前进）
	process_mode = Node.PROCESS_MODE_PAUSABLE
	icon_pack = GameSettings.icon_pack
	_tier_variants_cache = GameSettings.tier_variants
	_show_tracks_cache = GameSettings.show_tracks
	icon_diameter = ICON_DIAMETER_FALLBACK
	# 播放器都在图标之前创建：z 相同（1）时按树序绘制 → 特效在图标下面、底图上面
	_landfall_video = _make_video("LandfallEffectVideo")
	_fx_eri = _make_video("FxEri")
	_fx_note_ts = _make_video("FxNoteTs")
	_icon_video = _make_video("StormIconVideo")
	_icon_video.loop = true
	_icon_video_prev = _make_video("StormIconVideoPrev")
	_icon_video_prev.loop = true
	# 2026-11-22：视频图标挂到 Node2D 锚点下（锚点做亚像素移动，避免 Control 整数吸附）
	_icon_anchor = Node2D.new()
	_icon_anchor.name = "StormIconAnchor"
	_icon_anchor.z_as_relative = false
	_icon_anchor.z_index = 2          # 图标层（特效 z=1 之上、ERI z=20 之下）
	add_child(_icon_anchor)
	for p in [_icon_video, _icon_video_prev]:
		p.get_parent().remove_child(p)
		_icon_anchor.add_child(p)
		p.position = Vector2.ZERO
	# 图标绘制层（程序化图标/风圈/等级文字；内置方案用）
	# 2026-11-22 层级修正：路径线（本层 z=0）→ 登陆特效（z=1）→ 图标（z=2）→ ERI(z=20)
	_icon_layer = preload("res://scripts/PathIconLayer.gd").new()
	_icon_layer.name = "IconLayer"
	_icon_layer.owner_layer = self
	_icon_layer.z_as_relative = false
	_icon_layer.z_index = 2
	# 名称/登陆文字独立层：z=25，跟随地图缩放，但高于图标/ERI
	_text_layer = preload("res://scripts/OverlayTextLayer.gd").new()
	_text_layer.name = "OverlayTextLayer"
	_text_layer.owner_layer = self
	_text_layer.z_as_relative = false
	_text_layer.z_index = 25
	add_child(_text_layer)
	add_child(_icon_layer)
	# type=single（单一图标）用：一张 png/jpg，不旋转不变色
	_single_sprite = Sprite2D.new()
	_single_sprite.name = "StormIconSingle"
	_single_sprite.z_as_relative = false
	_single_sprite.z_index = 2
	_single_sprite.visible = false
	add_child(_single_sprite)
	# 2026-11-22 层级修正（用户要求：路径线最下面，登陆特效在路径线上面、图标下面）：
	#   路径线 = 本层 _draw（z=0）→ 登陆特效 z=1 → 台风图标 z=2 → ERI/note_ts z=20。
	#   ⚠ 去掉之前的 show_behind_parent：它会把特效画到本层 _draw 之前（即路径线下面）。
	_landfall_video.z_as_relative = false
	_landfall_video.z_index = 1
	_landfall_video.show_behind_parent = false
	# ERI / note_ts 粒子：用户只要求改登陆特效，这两个保持原样（最上层 z=20）
	for p in [_fx_eri, _fx_note_ts]:
		p.z_as_relative = false
		p.z_index = 20
	# 一次性特效：播完自己收掉
	for p in [_landfall_video, _fx_eri, _fx_note_ts]:
		p.finished.connect(func() -> void:
			p.stop()
			p.visible = false)
	_smooth_disabled_cache = GameSettings.disable_smooth_track
	GameSettings.changed.connect(_on_settings_changed)


## ESC 全暂停（get_tree().paused）时：本节点是 PAUSABLE，_process 会停；
## 但 VideoStreamPlayer 的播放由引擎内部时钟驱动，**不会**随节点暂停而停 → 显式 paused。
## 2026-11-22 用户报「ESC 暂停了图标动画还在播」就是这里。
func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		set_videos_paused(true)
	elif what == NOTIFICATION_UNPAUSED:
		set_videos_paused(false)


## 对外：ESC 暂停菜单直接调用（不依赖 NOTIFICATION，双保险）。
## 2026-12-20：同时要顾及「暂停」按钮的 _frozen —— 两者取 OR 应用。
func set_videos_paused(p: bool) -> void:
	_videos_paused_external = p
	_apply_video_paused()


## 把「_frozen（模拟暂停）or _videos_paused_external（ESC 全暂停）」应用到所有视频播放器。
func _apply_video_paused() -> void:
	var want := _frozen or _videos_paused_external
	for v in [_icon_video, _icon_video_prev, _landfall_video, _fx_eri, _fx_note_ts]:
		if v != null and is_instance_valid(v):
			v.paused = want


func _make_video(node_name: String) -> VideoStreamPlayer:
	var p := VideoStreamPlayer.new()
	p.name = node_name
	p.z_index = 1
	p.expand = true
	p.visible = false
	# 2026-12-20：视频节点显式 LINEAR 过滤（不再靠继承项目默认；放大时消除最近邻像素块）
	p.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	var m := ShaderMaterial.new()
	m.shader = VIDEO_SHADER
	p.material = m
	add_child(p)
	return p


## 把视频图标（Control）的锚点放到世界坐标 pos（锚点做亚像素移动，视频自身 position 恒 0）
func _place_icon_at(world_pos: Vector2) -> void:
	if _icon_anchor == null or _icon_video == null:
		return
	_icon_anchor.position = world_pos - _icon_video.size * 0.5


## 设置里换了方案 → 停掉旧的、按新方案重建
func _on_settings_changed() -> void:
	var variants_changed := GameSettings.tier_variants != _tier_variants_cache
	_tier_variants_cache = GameSettings.tier_variants
	# 「显示台风路径」开关：只影响重绘，不需要重建图标（1.3 ④）
	if GameSettings.show_tracks != _show_tracks_cache:
		_show_tracks_cache = GameSettings.show_tracks
		_request_redraw()
	# 「禁用圆滑路径线」开关（2026-11-22 性能选项）：清掉当前/归档的绘制命令缓存
	if GameSettings.disable_smooth_track != _smooth_disabled_cache:
		_smooth_disabled_cache = GameSettings.disable_smooth_track
		_cur_cmd_sig = -1
		_cur_cmds = []
		for t in archive.tracks:
			t.render_cache = []
		_request_redraw()
	if GameSettings.icon_pack == icon_pack and not variants_changed:
		return
	icon_pack = GameSettings.icon_pack
	_apply_pack_icon_size()
	_stop_icon_videos()
	_icon_video_id = ""
	_procedural_icon = false
	_icon_fade = 1.0
	_icon_fading = false
	_request_redraw()
	if live_visible:
		_update_icon()


func _stop_icon_videos() -> void:
	for p in [_icon_video, _icon_video_prev]:
		if p != null:
			p.stop()
			p.visible = false
	_video_fade = 0.0


## 彻底清空（当前轨迹 + 历史归档 + 所有活跃图标视图）。
## ⚠ 只给自检/标定脚本用；游戏里**不要**用它——1.3 起历史路径要一直保留。
func clear_track() -> void:
	points.clear()
	intensities.clear()
	phases.clear()
	live_visible = false
	landfall_effects.clear()
	archive.clear()
	for v in live_views:
		if is_instance_valid(v):
			v.queue_free()
	live_views.clear()
	_request_redraw()


# ------------------------- ⑤A-1 多台风：视图管理 -------------------------

## 新建一场台风的显示视图（独立 PathLayer 实例：自己的图标/风圈/当前轨迹）。
## 挂到本层的同一父节点（MapLayer）下；树序在本层之后 → 画在历史路径上面。
func create_storm_view() -> PathLayer:
	var view := PathLayer.new()
	view.name = "StormView"
	view.process_mode = Node.PROCESS_MODE_PAUSABLE
	get_parent().add_child(view)
	live_views.append(view)
	return view


## 把某场台风的视图收进历史归档（复制轨迹 → archive），然后释放视图。
func absorb_view(view: PathLayer, meta: Dictionary = {}) -> void:
	if view == null or not is_instance_valid(view):
		return
	archive.add_track(view.points, view.intensities, view.phases, meta)
	live_views.erase(view)
	view.queue_free()
	_request_redraw()


## 本局有没有任何可导出的路径（历史归档 / 本层当前 / 活跃台风视图）。
## 暂停时「导出图片」按钮的显示条件（④ 的旧条件只查归档，多台后要连活跃轨迹一起查）。
func has_visible_tracks() -> bool:
	if not archive.is_empty():
		return true
	if points.size() >= 2:
		return true
	for v in live_views:
		if is_instance_valid(v) and v.points.size() >= 2:
			return true
	return false


## 本局有没有保留的历史路径
func has_archived_tracks() -> bool:
	return not archive.is_empty()


## 导出用：**只取「已结束台风」的归档路径**（用户 2026-11-22 要求）。
## ⚠ 正在跑的台风（活跃视图 / 本层当前轨迹）**不导出**；
##   归档里 completed=true（正常结束）和 false（中途点停止）都算"已结束"，都导出。
## 返回 TrackArchive.Track 列表。
func export_tracks() -> Array:
	return archive.tracks.duplicate()


## 导出专用：把外部轨迹灌进来画。
## ⚠ 不能调 set_live_position()（那会生成台风图标/风圈，把图弄脏），只填数据。
func set_export_data(tracks: Array) -> void:
	archive.tracks = tracks
	points.clear()
	intensities.clear()
	phases.clear()
	pending_waypoints.clear()
	landfall_effects.clear()
	live_visible = false
	ignore_show_tracks = true
	_request_redraw()


func set_live_position(world_pos: Vector2, kt: float, phase := 0, sst := -1.0, lat := 999.0, st := false, northern := true) -> void:
	# 上一 tick 位置留给 _process 做亚 tick 插值（放大后画面才平滑）
	_prev_live_position = live_position
	live_position = world_pos
	if not _has_render_pos:
		_render_position = world_pos
		_has_render_pos = true
	live_intensity = kt
	live_phase = phase
	live_sst = sst
	live_lat = lat
	live_subtype_st = st
	live_northern = northern
	live_visible = true
	_update_icon()
	# 拉开足够距离才记录，避免高频调用堆出上万个点。
	# 阶段变化时要强制记一个点，否则虚线段起点会不准。
	var phase_changed := not phases.is_empty() and phases[phases.size() - 1] != phase
	if points.is_empty() or phase_changed or points[points.size() - 1].distance_to(world_pos) > 6.0:
		points.append(world_pos)
		intensities.append(kt)
		phases.append(phase)
		_request_redraw()


# ------------------------- 手动模式待投放点 -------------------------

## 两次点击的最小间距（世界像素）。小于它视为重复 / 手抖，不新增点。
const WAYPOINT_MIN_DIST := 1.5


## 加一个路径点。返回 false 表示这次点击被忽略（重复点 / A→B→A 回勾）。
func add_waypoint(world_pos: Vector2) -> bool:
	# ① 双击 / 手抖：和最后一个点几乎重合 → 不重复加
	if not pending_waypoints.is_empty():
		var last: Vector2 = pending_waypoints[pending_waypoints.size() - 1]
		if last.distance_to(world_pos) < WAYPOINT_MIN_DIST:
			print("[path] ignore waypoint (dup last) world=(%.1f,%.1f)" % [world_pos.x, world_pos.y])
			return false

	# ② A→B→A 回勾：新点回到倒数第二个点 → 视为重复事件，忽略。
	#    否则预览会画出 1→2→1→3，台风也会真的原地折返。
	if pending_waypoints.size() >= 2:
		var prev2: Vector2 = pending_waypoints[pending_waypoints.size() - 2]
		if prev2.distance_to(world_pos) < WAYPOINT_MIN_DIST:
			print("[path] ignore waypoint (A-B-A) world=(%.1f,%.1f)" % [world_pos.x, world_pos.y])
			return false

	pending_waypoints.append(world_pos)
	_request_redraw()
	return true


func undo_waypoint() -> bool:
	if pending_waypoints.is_empty():
		return false
	pending_waypoints.remove_at(pending_waypoints.size() - 1)
	_request_redraw()
	return true


func clear_waypoints() -> void:
	pending_waypoints.clear()
	_request_redraw()


## 用快照恢复待投放路径点（撤销/重做用；不走去重逻辑，原样恢复）
func set_pending_waypoints(pts: Array[Vector2]) -> void:
	pending_waypoints = pts.duplicate()
	_request_redraw()


func waypoint_count() -> int:
	return pending_waypoints.size()


# ------------------------- 事件 ID（方案包查表用）-------------------------

## 当前应显示的事件 ID。
## ⚠ 用户 2026-11-05 规则：
##   · 南半球**一律用 .north.**（游戏端不写南半球触发条件；zip 里可以放 .south. 供玩家自定义）
##   · 扩展 ID（c5_155/170/200/250/300）是**给玩家自定义**的：zip 里有才用；
##     zip 里没有时默认「C5 图标 + 渲染变色（≥170 kt 变蓝）」，不是查扩展 ID
func current_icon_id() -> String:
	return "mainicon.icon.%s.%s" % [_hemi(), _icon_kind()]


## 当前图标应循环播放的**背景音效事件 ID**（"" = 静音）。
## 用户 2026-11-08：音效像 effect 标签一样**绑到图标 ID 上**，游戏端不再判断 phase。
##   方案包 index.json 的 effect 条目里，图标 ID 可以带可选字段 "bgs": "<事件 ID>"，
##   例如 {"mainicon.icon.north.c4": {"speed": 113, "bgs": "mainicon.bgs.c4"}}。
##   · 变体图标（c4_plus / c3_minus…）通常没有单独声明 → 落回**基础档位 ID** 再查一次
##   · EX / ST 等非档位图标：基础档位与当前图标不同档 → 查不到 → 静音
##     （这正是「温带气旋不播 C4 背景音」的实现方式：EX 图标没有 bgs 声明）
func current_bgs_id() -> String:
	if icon_pack == "" or _detect_builtin() > 0:
		return ""
	var kind := _icon_kind()
	var base := _base_icon_kind()
	var e := IconPacksLoader.effect_for(icon_pack, "mainicon.icon." + _hemi() + "." + kind, live_intensity)
	var id := str(e.get("bgs", ""))
	if id != "":
		return id
	# 变体图标落回基础档位（"c4_plus" → "c4"）；"ex"/"ss" 不会命中这个前缀条件
	if kind != base and kind.begins_with(base):
		e = IconPacksLoader.effect_for(icon_pack, "mainicon.icon." + _hemi() + "." + base, live_intensity)
		return str(e.get("bgs", ""))
	return ""


## 扩展档位（从高到低）：只有 zip 里确实存在该 ID 时才采用
const EXT_BANDS: Array = [
	["c5_300", 300.0], ["c5_250", 250.0], ["c5_200", 200.0], ["c5_170", 170.0], ["c5_155", 155.0],
]


func _icon_kind() -> String:
	# 副热带稳定态（Phase.SUBTROPICAL=3）：按官方风速分档选图标
	#   22~33 kt 副热带低压 → sd；34+ 副热带风暴 → ss（SMCY1.3 两个素材都有，2026-11-09）
	if int(live_phase) == 3:
		return "sd" if live_intensity < 34.0 else "ss"
	# 用户 2026-11-06：**一开始变性（phase>=1）就切 EX 图标**，不要还按热带等级换
	if int(live_phase) >= 1:
		return "ex"
	# 用户 2026-11-07（Beta.5 恢复）：档内进度用素材里的 +/- 变体
	var base_kind := _base_icon_kind()
	if not GameSettings.tier_variants:
		return base_kind
	var prog := Const.tier_progress(live_intensity)
	match base_kind:
		"ts":
			if prog >= 0.5 and IconPacksLoader.has(icon_pack, "mainicon.icon.north.ts_plus"):
				return "ts_plus"
		"c2":
			if prog < 0.5 and IconPacksLoader.has(icon_pack, "mainicon.icon.north.c2_minus"):
				return "c2_minus"
		"c3":
			if prog < 0.5 and IconPacksLoader.has(icon_pack, "mainicon.icon.north.c3_minus"):
				return "c3_minus"
		"c4":
			if prog >= 0.5 and IconPacksLoader.has(icon_pack, "mainicon.icon.north.c4_plus"):
				return "c4_plus"
	return base_kind




## 基础档位（不含 ST / EX / 变体）
func _hemi() -> String:
	return "north" if live_northern else "south"


func _base_icon_kind() -> String:
		var kt := live_intensity
		if IconPacksLoader.type_of(icon_pack) == "adv_extend":
			for band in EXT_BANDS:
				if kt >= float(band[1]) and IconPacksLoader.has(icon_pack, "mainicon.icon." + _hemi() + "." + str(band[0])):
					_icon_uses_extension = true
					return str(band[0])
		_icon_uses_extension = false
		if kt >= 137.0:
			return "c5"
		if kt >= 113.0:
			return "c4"
		if kt >= 97.0:
			return "c3"
		if kt >= 83.0:
			return "c2"
		if kt >= 64.0:
			return "c1"
		if kt >= 34.0:
			return "ts"
		if kt >= 22.0:
			return "d"
		if kt >= 15.0:
			return "l"
		return "x"


## 图标 ID 对应的等级是否 **低于 TS**（x/l/d/sd）→ 不记录旋转相位
## ID 形如 "mainicon.icon.north.<kind>"；内置方案不走这里。
func _icon_id_below_ts(id: String) -> bool:
	if id == "":
		return true
	var parts := id.split(".")
	var kind := str(parts[parts.size() - 1]) if not parts.is_empty() else ""
	return kind in ["x", "l", "d", "sd"]


## 登陆特效 ID（TD 以下没有）
func _landfall_id(kt: float) -> String:
	if kt >= 137.0:
		return "landfall.icon.c5"
	if kt >= 113.0:
		return "landfall.icon.c4"
	if kt >= 97.0:
		return "landfall.icon.c3"
	if kt >= 83.0:
		return "landfall.icon.c2"
	if kt >= 64.0:
		return "landfall.icon.c1"
	if kt >= 34.0:
		return "landfall.icon.ts"
	if kt >= 22.0:
		return "landfall.icon.d"
	return ""


# ------------------------- 台风图标 -------------------------

## 按当前方案决定图标基准直径：内置方案用常量；文件夹方案优先用 index.json 的 icon_size
func _apply_pack_icon_size() -> void:
	if GameSettings.is_builtin_pack(icon_pack) or icon_pack == "":
		icon_diameter = ICON_DIAMETER_FALLBACK
		return
	var s := IconPacksLoader.icon_size(icon_pack)
	icon_diameter = s if s > 0.0 else ICON_DIAMETER_FALLBACK


func _update_icon() -> void:
	if not live_visible:
		return
	_apply_pack_icon_size()
	# 内置方案（不读 zip、不走 type）：Default / Advanced default
	_builtin_mode = _detect_builtin()
	if _builtin_mode > 0:
		_stop_icon_videos()
		_procedural_icon = true
		_icon_fade = 1.0
		_icon_fading = false
		if _single_sprite != null:
			_single_sprite.visible = false
		_redraw_icon()
		return

	# type=single：整局只用一张图（type=single 支持 png/ogv，不旋转不变色）
	if IconPacksLoader.type_of(icon_pack) == "single":
		_show_single_icon()
		return
	if _single_sprite != null:
		_single_sprite.visible = false
	# 档内 +/- 变体：计算基础图标、变体图标与权重（连续交叉淡化，不再 0.5 硬切）
	var target_id := current_icon_id()
	var id := target_id
	# 用户 2026-12-05：目标等级图标缺失时保留上一级，不回落默认
	var stream: VideoStream = IconPacksLoader.video(icon_pack, id)
	if stream == null and _icon_video_id != "" and _icon_video != null \
			and _icon_video.stream != null:
		id = _icon_video_id
		stream = _icon_video.stream
	_icon_tier = id.get_slice(".", 3) if id.count(".") >= 3 else id
	# ⚠ 2026-11-10 性能修复（④ 卡顿）：_update_icon() 是每个物理 tick 都被调用的，
	#   同档时没必要每次都做资源查找；只更新「尺寸/位置」和「强度变化时的调色」。
	if id == _icon_video_id and _icon_video != null and _icon_video.stream != null \
			and not _procedural_icon and _icon_video.visible:
		var d_same := icon_diameter_for(icon_diameter, live_intensity)
		_icon_video.size = Vector2(d_same, d_same * _icon_ratio)
		_place_icon_at(live_position)
		if absf(live_intensity - _channels_kt_cache) > 0.01:
			_channels_kt_cache = live_intensity
			_reset_channels_target()
			_update_tier_bright_target()
			_apply_channel_tint()
		return
	if stream == null:
		# 方案包没有这个 ID（且没有上一级可保留）→ 程序化渲染
		_stop_icon_videos()
		_procedural_icon = true
		_icon_fade = 1.0
		_icon_fading = false
		_redraw_icon()
		return
	_procedural_icon = false
	if id != _icon_video_id or _icon_video.stream == null:
		var phase := 0.0
		# 2026-11-29 用户规则：等级 < TS（x/l/d/sd）**不记录旋转相位**；
		# 升到 TS 时新图标 **从第 0 帧开始播**（不再接着低档素材的相位）。
		# TS 及以上之间保持相位对齐（旋转连续）。
		if _icon_video_id != "" and _icon_video.visible \
				and not _icon_id_below_ts(_icon_video_id):
			phase = fmod(maxf(_icon_video.stream_position, 0.0), VIDEO_PHASE_SECONDS)
		# 旧视频留到 prev 里继续播 → 0.25 s 叠化
		if _icon_video.visible and _icon_video.stream != null:
			_icon_video_prev.stream = _icon_video.stream
			_icon_video_prev.size = _icon_video.size
			_icon_video_prev.visible = true
			_icon_video_prev.play()
			_icon_video_prev.stream_position = phase
			_video_fade = 1.0
		_icon_video_id = id
		_icon_video.stream = stream
		_icon_video.play()
		_icon_video.stream_position = phase
		# 从 <TS 升到 TS+：强制从 0 开始（play() 本身从 0，再显式归零防边界）
		if _icon_id_below_ts(_icon_video_id) == false and phase == 0.0:
			_icon_video.stream_position = 0.0
	_icon_fade = 1.0
	_icon_fading = false
	var d := icon_diameter_for(icon_diameter, live_intensity)
	_icon_ratio = float(_icon_ratio_cache.get(id, 1.0))
	_icon_video.size = Vector2(d, d * _icon_ratio)
	# 以台风中心为中心（变高也不偏移）
	_place_icon_at(live_position)
	_icon_video.visible = true
	_reset_channels_target()
	_update_tier_bright_target()
	_apply_channel_tint()
	_apply_video_alpha()
	_channels_kt_cache = live_intensity
	_redraw_icon()


## type=single：一张图所有强度通用（找 generic，找不到就用第一条）
func _show_single_icon() -> void:
	_stop_icon_videos()
	# type=single 只认 single.typhoon（一个点，可有简单动效；不分等级、不旋转、不变色）
	var id := "single.typhoon"
	if not IconPacksLoader.has(icon_pack, id):
		id = ""
	var tex: Texture2D = IconPacksLoader.image(icon_pack, id) if id != "" else null
	if tex == null and id != "":
		# 也可能是 ogv：当普通视频一直播
		var stream: VideoStream = IconPacksLoader.video(icon_pack, id)
		if stream != null:
			if _icon_video.stream != stream:
				_icon_video.stream = stream
				_icon_video.play()
			var d0 := icon_diameter_for(icon_diameter, live_intensity)
			_icon_video.size = Vector2(d0, d0)
			_place_icon_at(live_position)
			_icon_video.visible = true
			_icon_video_id = id
			_procedural_icon = false
			if _single_sprite != null:
				_single_sprite.visible = false
			_apply_channel_tint()
			_apply_video_alpha()
			_redraw_icon()
			return
	if tex == null:
		_procedural_icon = true
		if _single_sprite != null:
			_single_sprite.visible = false
		_redraw_icon()
		return
	_procedural_icon = false
	if _single_sprite != null:
		_single_sprite.texture = tex
		var d := icon_diameter_for(icon_diameter, live_intensity)
		var side := float(tex.get_width())
		var k := d / side if side > 0.0 else 1.0
		_single_sprite.position = _render_position
		_single_sprite.scale = Vector2(k, k)
		_single_sprite.visible = true
	_icon_video_id = id
	_redraw_icon()


## 当前是不是内置方案：1 = Default，2 = Advanced default，0 = 用方案包
func _detect_builtin() -> int:
	if icon_pack == GameSettings.DEFAULT_PACK:
		return 1
	if icon_pack == "Advanced default":
		return 2
	return 0


## 视频图标随强度微调大小（>200 kt 放大，最多 1.8×）——用户手动改 icon_diameter 是基准
static func icon_diameter_for(base: float, kt: float) -> float:
	if kt <= 200.0:
		return base
	var k := clampf((kt - 200.0) / 100.0, 0.0, 0.8)
	return base * (1.0 + k)


## 调色：**只来自方案包的 effect**（2026-12-06 定案：RGB 三条通道曲线）
## effect 规则见 ResourcePacks.effect_for：图标命中后，speed ≤ 当前风速才生效。
## 每个通道支持两种写法：
##   ① 常量：`r_curve: 0.0` → 整体渐变到该值（mix 权重控制进度）
##   ② **色调曲线**：`r_curve: [[0,0],[26,127],[255,255]]`（0~255 控制点，最多 8 个，x 升序）
##      → g_out = curve(g_in)，逐通道逐点采样，保留原通道明暗层次（不会变纯色）
## 每个通道的 mix 权重可由 `*_range: [a,b]` 按强度线性决定（用户 2026-12-07 方案）；不写则按 gradient 时间淡入。
var _r_curve_shown := -1.0
var _r_curve_target := -1.0
var _g_curve_shown := -1.0
var _g_curve_target := -1.0
var _b_curve_shown := -1.0
var _b_curve_target := -1.0
var _r_pts_shown := PackedVector2Array()
var _r_pts_target := PackedVector2Array()
var _g_pts_shown := PackedVector2Array()
var _g_pts_target := PackedVector2Array()
var _b_pts_shown := PackedVector2Array()
var _b_pts_target := PackedVector2Array()
## 1D LUT 图片（2026-12-07 用户要求）：写了 `*_lut` 时优先于同通道控制点/常量
var _r_lut_shown: Texture2D = null
var _r_lut_target: Texture2D = null
var _g_lut_shown: Texture2D = null
var _g_lut_target: Texture2D = null
var _b_lut_shown: Texture2D = null
var _b_lut_target: Texture2D = null
var _lut_cache: Dictionary = {}
var _r_mix_shown := 0.0
var _r_mix_target := 0.0
var _g_mix_shown := 0.0
var _g_mix_target := 0.0
var _b_mix_shown := 0.0
var _b_mix_target := 0.0
var _channel_gradient := 0.0
## 档内颜色渐变（1.2.0 行为，保留）
var _tier_hue_target := 0.0
var _tier_hue_shown := 0.0
## 上次做过调色目标计算的强度（同档每 tick 调用时避免重复查 effect；见 _update_icon 快速路径）
var _channels_kt_cache := -999.0


## 曲线字段是否有效（数组 >=2 点，或常量 >=0）
static func _is_channel_spec(v: Variant) -> bool:
	if typeof(v) == TYPE_ARRAY:
		return (v as Array).size() >= 2
	if typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT:
		return float(v) >= 0.0
	return false


## 把 0~255 控制点数组归一化成 shader 用的 0~1 PackedVector2Array（最多 8 点、按 x 升序）
static func _parse_curve(v: Variant) -> PackedVector2Array:
	var tmp: Array[Vector2] = []
	if typeof(v) != TYPE_ARRAY:
		return PackedVector2Array()
	for it in (v as Array):
		if typeof(it) == TYPE_ARRAY and (it as Array).size() >= 2:
			var arr := it as Array
			var x := clampf(float(arr[0]) / 255.0, 0.0, 1.0)
			var y := clampf(float(arr[1]) / 255.0, 0.0, 1.0)
			tmp.append(Vector2(x, y))
	tmp.sort_custom(func(a: Vector2, b: Vector2): return a.x < b.x)
	if tmp.size() > 8:
		tmp = tmp.slice(0, 8)
	return PackedVector2Array(tmp)


func _target_channels() -> Dictionary:
	var id := current_icon_id()
	var e := IconPacksLoader.effect_for(icon_pack, id, live_intensity)
	if e.is_empty():
		return {}
	var r_val: Variant = e.get("r_curve", -1.0)
	var g_val: Variant = e.get("g_curve", -1.0)
	var b_val: Variant = e.get("b_curve", -1.0)
	var r_pts := _parse_curve(r_val)
	var g_pts := _parse_curve(g_val)
	var b_pts := _parse_curve(b_val)
	var r_curve := float(r_val) if typeof(r_val) == TYPE_FLOAT else -1.0
	var g_curve := float(g_val) if typeof(g_val) == TYPE_FLOAT else -1.0
	var b_curve := float(b_val) if typeof(b_val) == TYPE_FLOAT else -1.0
	var r_lut := _channel_lut_tex(e, "r_lut")
	var g_lut := _channel_lut_tex(e, "g_lut")
	var b_lut := _channel_lut_tex(e, "b_lut")
	return {
		"r_curve": r_curve,
		"g_curve": g_curve,
		"b_curve": b_curve,
		"r_pts": r_pts,
		"g_pts": g_pts,
		"b_pts": b_pts,
		"r_lut": r_lut,
		"g_lut": g_lut,
		"b_lut": b_lut,
		"r_mix": _channel_mix(e, "r_range", r_lut != null or _is_channel_spec(r_val)),
		"g_mix": _channel_mix(e, "g_range", g_lut != null or _is_channel_spec(g_val)),
		"b_mix": _channel_mix(e, "b_range", b_lut != null or _is_channel_spec(b_val)),
		"gradient": maxf(0.0, float(e.get("gradient", 0.0))),
	}


## 取该通道的 1D LUT 图片（字段如 `g_lut: "lut.green_RGB"`）；按 pack+id 缓存 Texture2D。
func _channel_lut_tex(e: Dictionary, key: String) -> Texture2D:
	var lid := str(e.get(key, "")).strip_edges()
	if lid == "":
		return null
	var ck := icon_pack + "|" + lid
	if _lut_cache.has(ck):
		return _lut_cache[ck]
	var tex: Texture2D = IconPacksLoader.image(icon_pack, lid)
	_lut_cache[ck] = tex
	return tex


## 通道渐变权重（用户 2026-12-07 方案）：
##   写了 `*_range: [a, b]` → 按当前强度线性：kt ≤ a 时 0（原值），kt ≥ b 时 1（完全套用曲线/常量）；
##   没写 range → 只要该通道有定义就 1（跨档时由 gradient 时间渐变淡入，旧行为）。
func _channel_mix(e: Dictionary, range_key: String, active: bool) -> float:
	if not active:
		return 0.0
	var rv: Variant = e.get(range_key, null)
	if typeof(rv) == TYPE_ARRAY and (rv as Array).size() >= 2:
		var arr := rv as Array
		var a := float(arr[0])
		var b := float(arr[1])
		if is_equal_approx(a, b):
			return 1.0 if live_intensity >= b else 0.0
		return clampf((live_intensity - a) / (b - a), 0.0, 1.0)
	return 1.0


## 重新计算目标通道（图标切换/强度变化时调用）
func _reset_channels_target() -> void:
	var t := _target_channels()
	_r_curve_target = float(t.get("r_curve", -1.0))
	_g_curve_target = float(t.get("g_curve", -1.0))
	_b_curve_target = float(t.get("b_curve", -1.0))
	_r_pts_target = t.get("r_pts", PackedVector2Array())
	_g_pts_target = t.get("g_pts", PackedVector2Array())
	_b_pts_target = t.get("b_pts", PackedVector2Array())
	_r_lut_target = t.get("r_lut", null)
	_g_lut_target = t.get("g_lut", null)
	_b_lut_target = t.get("b_lut", null)
	_r_mix_target = float(t.get("r_mix", 0.0))
	_g_mix_target = float(t.get("g_mix", 0.0))
	_b_mix_target = float(t.get("b_mix", 0.0))
	_channel_gradient = float(t.get("gradient", 0.0))
	if _channel_gradient <= 0.0:
		_r_curve_shown = _r_curve_target
		_g_curve_shown = _g_curve_target
		_b_curve_shown = _b_curve_target
		_r_pts_shown = _r_pts_target
		_g_pts_shown = _g_pts_target
		_b_pts_shown = _b_pts_target
		_r_lut_shown = _r_lut_target
		_g_lut_shown = _g_lut_target
		_b_lut_shown = _b_lut_target
		_r_mix_shown = _r_mix_target
		_g_mix_shown = _g_mix_target
		_b_mix_shown = _b_mix_target


func _apply_channel_tint() -> void:
	for p in [_icon_video, _icon_video_prev]:
		if p != null and p.material is ShaderMaterial:
			var m := p.material as ShaderMaterial
			m.set_shader_parameter("r_curve", _r_curve_shown)
			m.set_shader_parameter("g_curve", _g_curve_shown)
			m.set_shader_parameter("b_curve", _b_curve_shown)
			m.set_shader_parameter("r_curve_pts", _r_pts_shown)
			m.set_shader_parameter("g_curve_pts", _g_pts_shown)
			m.set_shader_parameter("b_curve_pts", _b_pts_shown)
			m.set_shader_parameter("r_curve_n", _r_pts_shown.size())
			m.set_shader_parameter("g_curve_n", _g_pts_shown.size())
			m.set_shader_parameter("b_curve_n", _b_pts_shown.size())
			m.set_shader_parameter("r_lut_tex", _r_lut_shown)
			m.set_shader_parameter("g_lut_tex", _g_lut_shown)
			m.set_shader_parameter("b_lut_tex", _b_lut_shown)
			m.set_shader_parameter("r_lut_on", 1 if _r_lut_shown != null else 0)
			m.set_shader_parameter("g_lut_on", 1 if _g_lut_shown != null else 0)
			m.set_shader_parameter("b_lut_on", 1 if _b_lut_shown != null else 0)
			m.set_shader_parameter("r_mix", _r_mix_shown)
			m.set_shader_parameter("g_mix", _g_mix_shown)
			m.set_shader_parameter("b_mix", _b_mix_shown)
			m.set_shader_parameter("tier_hue_deg", _tier_hue_shown)


func _apply_video_alpha() -> void:
	if _icon_video != null:
		var a := (1.0 - _video_fade) * _icon_fade * _dissolve
		_icon_video.modulate = Color(1, 1, 1, clampf(a, 0.0, 1.0))
	if _icon_video_prev != null:
		_icon_video_prev.modulate = Color(1, 1, 1, clampf(_video_fade * _icon_fade * _dissolve, 0.0, 1.0))


## 消散渐隐总 alpha（2026-12-06）：TyphoonSim 逐物理帧调，1→0 淡出。
## 图标视频 / 风圈 / 名称 / 登陆文字 / 程序化兜底图标都乘 `_dissolve`。
func set_dissolve_alpha(a: float) -> void:
	_dissolve = clampf(a, 0.0, 1.0)
	_apply_video_alpha()
	_redraw_icon()


## 当前消散渐隐 alpha（调试/探针用）
func dissolve_alpha() -> float:
	return _dissolve


## 档内颜色渐变（只对 advanced/adv_extend 的视频图标；single/内置不生效）
func _update_tier_bright_target() -> void:
	# Beta.5 档内染色（用户 2026-11-08 选择回退到这版）
	var tn := IconPacksLoader.type_of(icon_pack)
	if tn != "advanced" and tn != "adv_extend":
		_tier_hue_target = 0.0
		return
	_tier_hue_target = Const.tier_hue_shift(live_intensity)


func _advance_video_fade(delta: float) -> void:
	if _video_fade <= 0.0:
		return
	_video_fade = maxf(0.0, _video_fade - delta / VIDEO_FADE_SECONDS)
	_apply_video_alpha()
	if _video_fade <= 0.0 and _icon_video_prev != null:
		_icon_video_prev.stop()
		_icon_video_prev.visible = false
		_icon_video_prev.stream = null


func _begin_icon_fade() -> void:
	var any_on := (_icon_video != null and _icon_video.visible) or _procedural_icon
	if not any_on:
		return
	_icon_fading = true


func _hide_icon() -> void:
	if _icon_video != null:
		_icon_video.stop()
		_icon_video.visible = false
	if _icon_video_prev != null:
		_icon_video_prev.stop()
		_icon_video_prev.visible = false
	_icon_video_prev.stream = null
	_video_fade = 0.0
	_icon_fade = 0.0
	_icon_fading = false
	_procedural_icon = false
	_redraw_icon()


func set_frozen(p: bool) -> void:
	_frozen = p
	if not p:
		_prev_live_position = live_position
		_render_position = live_position
	# 2026-12-20 用户报：点「暂停」按钮时 _process return 了，但 VideoStreamPlayer 播放由引擎
	# 内部时钟驱动 → 视频还在播。这里同步暂停/恢复（ESC 的 external 标记仍生效）。
	_apply_video_paused()


func _process(delta: float) -> void:
	if _frozen:
		return
	_advance_video_fade(delta)
	# 亚 tick 插值（2026-11-22）：数据位置每物理 tick（30Hz）才更新，放大 2x~8x 后
	# 每 tick 的屏幕位移被放大 → 图标/文字「一卡一卡」。这里按物理帧内进度插值到 60fps。
	var t := Engine.get_physics_interpolation_fraction()
	_render_position = _prev_live_position.lerp(live_position, t)
	# 新台风缩放进入：0.35s；暂停时 process 停止自然冻结
	if _spawn_time < SPAWN_SCALE_SECONDS:
		_spawn_time = minf(SPAWN_SCALE_SECONDS, _spawn_time + delta)
		var st := _spawn_time / SPAWN_SCALE_SECONDS
		# 缓出曲线：从放大 2.5 倍缩回正常 1.0
		_spawn_ease = pow(st, 0.65)
		_spawn_scale = maxf(0.0, 1.4 + (1.0 - 1.4) * _spawn_ease)
		_apply_spawn_scale()
	elif _spawn_ease < 1.0:
		_spawn_ease = 1.0
		_spawn_scale = 1.0
		_apply_spawn_scale()
	# 名称入场/出场推进
	if _name_delay > 0.0:
		_name_delay = maxf(0.0, _name_delay - delta)
	if _name_intro_time < 0.1 and _name_delay <= 0.0:
		_name_intro_time = minf(0.1, _name_intro_time + delta)
		_name_intro_ease = pow(_name_intro_time / 0.1, 0.65)
	if _name_out_time < 0.1:
		_name_out_time = minf(0.1, _name_out_time + delta)
		_name_out_ease = pow(_name_out_time / 0.1, 0.65)
	elif _name_old_text != "" and _name_delay <= 0.0:
		_name_old_text = ""
	if _icon_anchor != null and _icon_video != null and _icon_video.visible:
		_icon_anchor.position = _render_position - _icon_video.size * 0.5
	if _single_sprite != null and _single_sprite.visible:
		_single_sprite.position = _render_position
	if live_visible:
		_redraw_icon()            # 只有图标层要跟着插值位置重绘（路径线不用）
	# 视频尺寸纠正：VideoStream 没有宽高 API，只能等第一帧纹理出来再读。
	# EX 素材 400×600 → 比例 1.5；其它 400×400 → 1.0（用户 2026-11-08）。
	if _icon_video != null and _icon_video.visible and _icon_video.stream != null and _icon_video_id != "":
		var tex := _icon_video.get_video_texture()
		if tex != null:
			var sz := tex.get_size()
			if sz.x > 0.0:
				var ratio := sz.y / sz.x
				if absf(ratio - float(_icon_ratio_cache.get(_icon_video_id, -1.0))) > 0.01:
					_icon_ratio_cache[_icon_video_id] = ratio
					var d2 := icon_diameter_for(icon_diameter, live_intensity)
					_icon_ratio = ratio
					_icon_video.size = Vector2(d2, d2 * ratio)
					_place_icon_at(_render_position)

	# 档内颜色平滑（0.25 s，避免跨档时闪一下）
	if absf(_tier_hue_shown - _tier_hue_target) > 0.05:
		_tier_hue_shown = lerpf(_tier_hue_shown, _tier_hue_target, minf(1.0, delta / 0.25))
		if absf(_tier_hue_shown - _tier_hue_target) <= 0.05:
			_tier_hue_shown = _tier_hue_target
		_apply_channel_tint()

	# effect 的 RGB 曲线渐变（2026-12-06 定稿）：曲线值 + mix 权重都按 gradient 平滑过渡。
	#   · 曲线 -1 ↔ 0/1 切换直接跳（避免从 -1 渐变出负数/半开通道）
	#   · mix 权重做渐变：r_mix 0→1 就是「跨 170 后约 1 秒渐变成红色为 0」；
	#     b_mix 由强度 170→190 连续变化，同样按 gradient 平滑。
	var r_mode_diff := (_r_curve_shown < 0.0) != (_r_curve_target < 0.0)
	var g_mode_diff := (_g_curve_shown < 0.0) != (_g_curve_target < 0.0)
	var b_mode_diff := (_b_curve_shown < 0.0) != (_b_curve_target < 0.0)
	# 曲线点/ LUT 图片变化不做插值（整组切，mix 权重负责渐显）
	var r_pts_diff := _r_pts_shown != _r_pts_target
	var g_pts_diff := _g_pts_shown != _g_pts_target
	var b_pts_diff := _b_pts_shown != _b_pts_target
	var r_lut_diff := _r_lut_shown != _r_lut_target
	var g_lut_diff := _g_lut_shown != _g_lut_target
	var b_lut_diff := _b_lut_shown != _b_lut_target
	var chan_diff := r_mode_diff or g_mode_diff or b_mode_diff \
		or r_pts_diff or g_pts_diff or b_pts_diff \
		or r_lut_diff or g_lut_diff or b_lut_diff \
		or absf(_r_curve_shown - _r_curve_target) > 0.001 \
		or absf(_g_curve_shown - _g_curve_target) > 0.001 \
		or absf(_b_curve_shown - _b_curve_target) > 0.001 \
		or absf(_r_mix_shown - _r_mix_target) > 0.001 \
		or absf(_g_mix_shown - _g_mix_target) > 0.001 \
		or absf(_b_mix_shown - _b_mix_target) > 0.001
	if chan_diff:
		if _channel_gradient > 0.0:
			var k := minf(1.0, delta / _channel_gradient)
			_r_curve_shown = _r_curve_target if r_mode_diff else lerpf(_r_curve_shown, _r_curve_target, k)
			_g_curve_shown = _g_curve_target if g_mode_diff else lerpf(_g_curve_shown, _g_curve_target, k)
			_b_curve_shown = _b_curve_target if b_mode_diff else lerpf(_b_curve_shown, _b_curve_target, k)
			_r_pts_shown = _r_pts_target
			_g_pts_shown = _g_pts_target
			_b_pts_shown = _b_pts_target
			_r_lut_shown = _r_lut_target
			_g_lut_shown = _g_lut_target
			_b_lut_shown = _b_lut_target
			_r_mix_shown = lerpf(_r_mix_shown, _r_mix_target, k)
			_g_mix_shown = lerpf(_g_mix_shown, _g_mix_target, k)
			_b_mix_shown = lerpf(_b_mix_shown, _b_mix_target, k)
			if absf(_r_mix_shown - _r_mix_target) <= 0.001:
				_r_mix_shown = _r_mix_target
			if absf(_g_mix_shown - _g_mix_target) <= 0.001:
				_g_mix_shown = _g_mix_target
			if absf(_b_mix_shown - _b_mix_target) <= 0.001:
				_b_mix_shown = _b_mix_target
			if absf(_r_curve_shown - _r_curve_target) <= 0.001:
				_r_curve_shown = _r_curve_target
			if absf(_g_curve_shown - _g_curve_target) <= 0.001:
				_g_curve_shown = _g_curve_target
			if absf(_b_curve_shown - _b_curve_target) <= 0.001:
				_b_curve_shown = _b_curve_target
		else:
			_r_curve_shown = _r_curve_target
			_g_curve_shown = _g_curve_target
			_b_curve_shown = _b_curve_target
			_r_pts_shown = _r_pts_target
			_g_pts_shown = _g_pts_target
			_b_pts_shown = _b_pts_target
			_r_lut_shown = _r_lut_target
			_g_lut_shown = _g_lut_target
			_b_lut_shown = _b_lut_target
			_r_mix_shown = _r_mix_target
			_g_mix_shown = _g_mix_target
			_b_mix_shown = _b_mix_target
		_apply_channel_tint()
	if _icon_fading:
		_icon_fade = maxf(0.0, _icon_fade - delta / ICON_FADE_SECONDS)
		_apply_video_alpha()
		_redraw_icon()
		if _icon_fade <= 0.0:
			_hide_icon()
	# 程序化登陆特效（兜底）计时
	if landfall_effects.is_empty() and landfall_texts.is_empty():
		return
	for fx in landfall_effects:
		fx["age"] = float(fx["age"]) + delta
	for tx in landfall_texts:
		tx["age"] = float(tx["age"]) + delta
	landfall_effects = landfall_effects.filter(func(fx): return float(fx["age"]) < float(fx["ttl"]))
	landfall_texts = landfall_texts.filter(func(tx): return float(tx["age"]) < float(tx["ttl"]))
	_redraw_icon()


# ------------------------- 登陆特效 -------------------------

func spawn_landfall_effect(world_pos: Vector2, kt: float) -> void:
	# type=single 的登陆特效固定用 single.landfall
	var id := "single.landfall" if IconPacksLoader.type_of(icon_pack) == "single" else _landfall_id(kt)
	var stream: VideoStream = IconPacksLoader.video(icon_pack, id) if id != "" else null
	if stream != null and _landfall_video != null:
		_landfall_video.stream = stream
		_landfall_video.size = Vector2(LANDFALL_VIDEO_DIAMETER, LANDFALL_VIDEO_DIAMETER)
		_landfall_video.position = world_pos - _landfall_video.size * 0.5
		_landfall_video.visible = true
		_landfall_video.play()
		return
	# 兜底：程序化两圈扩散弧
	landfall_effects.append({"pos": world_pos, "kt": kt, "age": 0.0, "ttl": 1.4})
	_redraw_icon()


# ------------------------- 粒子 / 瞬间特效 -------------------------

## 每 tick 由 TyphoonSim 注入名称信息（边框按历史峰值取色）
func set_storm_meta(display_name: String, peak_kt: float, named: bool) -> void:
	if display_name != storm_display_name and display_name != "":
		if storm_display_name == "":
			_name_delay = 1.2
		else:
			_name_old_text = storm_display_name
			_name_out_time = 0.0
			_name_out_ease = 0.0
		_name_intro_time = 0.0
		_name_intro_ease = 0.0
	storm_display_name = display_name
	storm_peak_kt = peak_kt
	storm_named = named
	_redraw_icon()


## 登陆时显示「145 kt 910 mb」：每次登陆**独立一条**，可多条同时存在（用户 2026-12-07）。
## 字体（上段色）与外圈（下段色）都按**登陆时的等级 kt** 取色。
func spawn_landfall_text(world_pos: Vector2, kt: float, peak_kt: float, pressure_hpa: float) -> void:
	landfall_texts.append({"pos": world_pos, "kt": kt, "peak": peak_kt,
		"mb": pressure_hpa, "age": 0.0, "ttl": LANDFALL_TEXT_TTL})
	# 只保留最新 N 条，避免极端连击时无限增长
	while landfall_texts.size() > LANDFALL_TEXT_MAX:
		landfall_texts.pop_front()
	_redraw_icon()


## 播放粒子特效：kind = "eri" / "note_ts"（事件 ID = particle.<kind>）
## ⚠ note_ts 不需要相位对齐（TD/L 图标没有悬臂，本来就不用对齐）
func play_effect_video(kind: String, world_pos: Vector2) -> void:
	var id := "particle." + kind
	var stream: VideoStream = IconPacksLoader.video(icon_pack, id)
	if stream == null:
		return
	var player: VideoStreamPlayer = null
	var size := 0.0
	match kind:
		"eri":
			player = _fx_eri
			size = FX_ERI_SIZE
		"note_ts":
			player = _fx_note_ts
			size = FX_NOTE_TS_SIZE
		_:
			return
	if player == null:
		return
	player.stream = stream
	player.size = Vector2(size, size)
	player.position = world_pos - Vector2(size, size) * 0.5
	# ② 南半球 note_ts 增强粒子要**左右反向**（用户 2026-12-06）：
	#   VideoStreamPlayer 是 Control，没有 flip_h → 以控件中心为 pivot 设 scale.x = -1。
	#   pivot_offset = size/2 保证镜像后画面仍正好居中在 world_pos（否则会整体偏半个宽）。
	#   （eri 粒子不在本次需求内，保持原方向；但每次播放都重置 pivot/scale，避免串台）
	if kind == "note_ts" and not live_northern:
		player.pivot_offset = Vector2(size, size) * 0.5
		player.scale = Vector2(-1.0, 1.0)
	else:
		player.pivot_offset = Vector2.ZERO
		player.scale = Vector2.ONE
	player.visible = true
	player.play()


# ------------------------- 绘制 -------------------------

## 路径点圆点半径（世界像素）。
## 1.3 ④ 用户 2026-11-22：7 → 3.5（原直径 14 px 太大，嫌「雷霆大路径点」）。
const POINT_RADIUS := 3.5
const POINT_COLOR := Color(1.0, 0.85, 0.1)
const POINT_OUTLINE := Color(0.15, 0.10, 0.0, 0.9)
## 路径线宽
const TRACK_WIDTH := 2.5
## 副热带气旋（ST）的轨迹颜色：官方 Subtropical Storm 色 #40FFCF（用户 2026-11-08）
const ST_TRACK_COLOR := Color8(64, 255, 207)
## 变性中 / 已变性的路径线：白色虚线
const EXTRA_COLOR := Color(1.0, 1.0, 1.0, 0.95)
const EXTRA_DASH := 9.0
const EXTRA_GAP := 7.0
## 变性中：偏白的浅蓝
const TRANSITION_COLOR := Color(0.82, 0.88, 1.0, 0.95)


## 同时刷新「路径线层」和「图标层」（路径点/归档/设置变化时用；频率低）
func _request_redraw() -> void:
	queue_redraw()
	_redraw_icon()


## 只刷新「图标层」（亚 tick 插值 / 渐变 / 风圈 / 登陆特效用；每帧调用）
## 2026-11-22 深度优化：路径线只在新增点/设置变化时重绘（≈4 Hz），
## 不再跟着图标 60 Hz 重绘 → 27-37 段时省掉 15 倍路径绘制。
func _redraw_icon() -> void:
	if _icon_layer != null and is_instance_valid(_icon_layer):
		_icon_layer.queue_redraw()
	# 名称/登陆文字每帧跟着图标插值位置重绘（否则文字停在创建时位置）
	if _text_layer != null and is_instance_valid(_text_layer):
		_text_layer.queue_redraw()


func _draw() -> void:
	_draw_count += 1
	# ① 路径折线：「显示台风路径」关掉时**当前 + 历史一起隐藏**（用户 2026-11-22 定）。
	#    投放环节的待投放路径点不算「台风路径」，照旧画（不然没法标点）。
	#    ignore_show_tracks：导出用的离屏实例永远画（导出和显示是两回事）。
	if ignore_show_tracks or GameSettings.show_tracks:
		_draw_archive()
		_draw_track()

	# ② 手动模式：待投放的路径点
	if not pending_waypoints.is_empty():
		for i in pending_waypoints.size():
			if i > 0:
				draw_dashed_line(pending_waypoints[i - 1], pending_waypoints[i],
					Color(1.0, 0.95, 0.4, 0.7), 2.0, 8.0)
		for p in pending_waypoints:
			draw_circle(p, POINT_RADIUS + 1.0, POINT_OUTLINE)
			draw_circle(p, POINT_RADIUS, POINT_COLOR)

	# ③ 登陆特效 / ④ 图标 + 风圈都**不在本层画**：
	#   2026-11-22 层级修正后，本层只画路径线（z=0）；效果与图标由子节点绘制：
	#     登陆特效（video z=1）→ 图标层/视频图标（z=2）→ ERI(z=20)。
	#   程序化图标/风圈见 draw_icon_layer()（由 PathIconLayer 调用）。


## 图标层绘制（由树里的 PathIconLayer 在 z=2 调用）：登陆特效(程序化兜底) → 图标 → 风圈
func draw_icon_layer(ci: CanvasItem) -> void:
	# 2026-12-06：消散渐隐系数（1=正常，0=透明）
	var fa := _icon_fade * _dissolve
	# 程序化登陆特效（视频缺失时的兜底）：在图标下面、路径线上面（本层 z=2 > 特效层 z=1）
	for fx in landfall_effects:
		var t := float(fx["age"]) / float(fx["ttl"])
		var pos: Vector2 = fx["pos"]
		var kt := float(fx["kt"])
		var col := Const.track_color(kt)
		ci.draw_arc(pos, 12.0 + 70.0 * t, 0.0, TAU, 48,
			Color(col.r, col.g, col.b, (1.0 - t) * 0.9 * _dissolve), 4.0, true)
		ci.draw_arc(pos, 6.0 + 34.0 * t, 0.0, TAU, 32,
			Color(1, 1, 1, (1.0 - t) * 0.7 * _dissolve), 2.0, true)

	# 风圈 + 程序化兜底图标（在登陆特效上面）
	if not live_visible:
		return
	var c := _track_color_at(live_intensity, live_phase)
	if _builtin_mode > 0:
		# 先画圆盘，再画风圈 → 风圈在圆盘上面，不会被盖住（用户 2026-11-06）
		_draw_procedural_icon_on(ci, c)
		var ring_r := wind_ring_diameter(live_intensity) * 0.5 * (_spawn_scale if (_icon_video != null and _icon_video.visible) else 1.0)
		ci.draw_arc(_render_position, ring_r * 0.45, 0.0, TAU, 48,
			Color(c, 0.5 * fa), 1.5, true)
		ci.draw_arc(_render_position, ring_r, 0.0, TAU, 72,
			Color(c, 0.28 * fa), 1.5, true)
	elif _procedural_icon or (_icon_video != null and not _icon_video.visible and not _icon_fading):
		_draw_procedural_icon_on(ci, c)


## 名称/登陆文字层（z=25）：跟随地图缩放，位于图标右上角并部分重叠
func draw_overlay_text(ci: CanvasItem) -> void:
	if not live_visible:
		return
	# 2026-12-06：消散渐隐（名称/登陆文字也一起淡出）
	var da := _dissolve
	var d_icon := icon_diameter_for(icon_diameter, live_intensity)
	var disc_r := 25
	if GameSettings.show_storm_names:
		var fnt := ThemeDB.fallback_font
		# 单台：按当前强度实时取色；多台：按历史峰值取色
		var color_kt := storm_peak_kt if Game.multi_mode else live_intensity
		var border_col := Color(0.25, 0.25, 0.25) if not storm_named \
			else _name_color("bottom", color_kt)
		var border_col_d := Color(border_col, border_col.a * da)
		# 旧名称：1.0→1.4 + 右下 + 淡出
		if _name_old_text != "" and _name_delay <= 0.0:
			var os := 1.0 + (1.4 - 1.0) * _name_out_ease
			var ofs := maxi(6, int(roundf(14.0 * os)))
			var ow := fnt.get_string_size(_name_old_text, HORIZONTAL_ALIGNMENT_LEFT, -1, ofs).x
			var ooff := Vector2(12.0, 8.0) * _name_out_ease
			var op := _render_position + Vector2(disc_r + 6.0, -6.0) + ooff
			var oa := clampf(1.0 - _name_out_ease, 0.0, 1.0)
			ci.draw_string_outline(fnt, op, _name_old_text, HORIZONTAL_ALIGNMENT_LEFT,
				-1, ofs, 3, Color(border_col, oa * da))
			ci.draw_string(fnt, op, _name_old_text, HORIZONTAL_ALIGNMENT_LEFT, -1, ofs,
				Color(1, 1, 1, 0.95 * oa * da))
		# 新名称：1.4→1.0 从右下归位
		if storm_display_name != "":
			var ns := 1.4 + (1.0 - 1.4) * _name_intro_ease
			var fs := maxi(6, int(roundf(20.0 * ns)))
			var noff := Vector2(40.0, (Const.MAP_H + 80.0) - _render_position.y) * (1.0 - _name_intro_ease)
			var nw := fnt.get_string_size(storm_display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			var np := _render_position + Vector2(disc_r, -3.0) + noff
			ci.draw_string_outline(fnt, np, storm_display_name, HORIZONTAL_ALIGNMENT_LEFT,
				-1, fs, 3, border_col_d)
			ci.draw_string(fnt, np, storm_display_name, HORIZONTAL_ALIGNMENT_LEFT,
				-1, fs, Color(1, 1, 1, 0.95 * da))
	for tx in (landfall_texts if GameSettings.show_landfall_info else []):
		# 每条独立动画（2026-12-07 用户要求多实例）：
		#   · 0~INTRO：从屏幕最下方移入登陆点下方 20px，同时字号 2.0x → 1.0x
		#   · 之后：随寿命逐渐上移（DRIFT px）+ 末尾淡出
		var age := float(tx["age"])
		var ttl := float(tx["ttl"])
		var intro := clampf(age / LANDFALL_TEXT_INTRO, 0.0, 1.0)
		var ie := 1.0 - pow(1.0 - intro, 3.0)          # ease-out cubic
		var scale := 1.0 + (2.0 - 1.0) * (1.0 - ie)    # 2.0x → 1.0x
		var fnt3 := ThemeDB.fallback_font
		var fs3 := maxi(8, int(roundf(20.0 * scale)))
		var kt2 := float(tx["kt"])
		# 只显示登陆风速 + 气压（用户 2026-12-07：不再显示等级文字）
		var label3 := "%d kt  %d mb" % [int(roundf(kt2)), int(roundf(float(tx["mb"])))]
		var w3 := fnt3.get_string_size(label3, HORIZONTAL_ALIGNMENT_LEFT, -1, fs3).x
		var target_p := Vector2(float(tx["pos"].x) - w3 * 0.5,
			float(tx["pos"].y) + LANDFALL_TEXT_BELOW - LANDFALL_TEXT_DRIFT * (age / ttl))
		var bottom_p := Vector2(target_p.x, Const.MAP_H + 80.0)   # 屏幕最下方
		var p3 := bottom_p.lerp(target_p, ie)
		var fade3 := minf(1.0, age / 0.12) \
			* clampf((ttl - age) / LANDFALL_TEXT_FADE, 0.0, 1.0)
		# 外圈 = 下段色（暗），按**登陆时等级**取色
		ci.draw_string_outline(fnt3, p3, label3, HORIZONTAL_ALIGNMENT_LEFT, -1, fs3, 4,
			Color(_name_color("bottom", kt2), fade3 * 0.9 * da))
		ci.draw_string(fnt3, p3, label3, HORIZONTAL_ALIGNMENT_LEFT, -1, fs3,
			Color(_name_color("top", kt2), fade3 * da))


## 名称/登陆文字颜色：数据包 colors.json 优先，缺失回落内置表
func _name_color(kind: String, kt: float) -> Color:
	if icon_pack != "" and not IconPacksLoader.colors_enabled(icon_pack):
		return Color(1, 1, 1, 1)
	var c: Color = IconPacksLoader.name_color(icon_pack, kind, kt)
	if c.a > 0.0:
		return c
	return Const.name_color_top(kt) if kind == "top" else Const.name_color_bottom(kt)


## 程序化图标：
##   mode 1（Default）= 1.1.1 观感：**12 px 小点**（draw_circle 半径 6），无圆盘无文字
##   mode 2（Advanced default）= 彩色大圆盘 + 白环 + 等级文字（连续变色）
##   mode 0 = 方案包查不到该 ID 时的兜底（用 Advanced 那套）
func _draw_procedural_icon_on(ci: CanvasItem, c: Color) -> void:
	# 2026-12-06：消散渐隐（1=正常，0=透明）
	var fa := _icon_fade * _dissolve
	if _builtin_mode == 1:
		# 1.1.1 原版：`draw_circle(_render_position, 6.0, c)`
		ci.draw_circle(_render_position, 6.0, Color(c, fa))
		return
	var d := icon_diameter_for(icon_diameter, live_intensity)
	# 用户 2026-11-06：Advanced default 的圆盘缩小（0.5→0.41 直径），别盖住最内层风圈
	var r := d * 0.27
	ci.draw_circle(_render_position, r, Color(c, 0.85 * fa))
	ci.draw_arc(_render_position, r, 0.0, TAU, 48, Color(1, 1, 1, 0.9 * fa), 2.0, true)
	var label := _procedural_label()
	if label == "":
		return
	var font := ThemeDB.fallback_font
	var fs := maxi(12, int(r * 0.9))
	var w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_CENTER, -1, fs).x
	var pos := _render_position + Vector2(-w * 0.5, fs * 0.35)
	ci.draw_string(font, pos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
		Color(1, 1, 1, _icon_fade))


func _procedural_label() -> String:
	if int(live_phase) == 3:
		return "ST"
	if live_intensity >= 155.0:
		return "%d" % int(roundf(live_intensity))
	return Const.category_short(Const.category_from_wind(live_intensity))


## 历史路径（旧 → 新）：每条都用和当前轨迹**完全一样**的画法/配色。
## ⚠ 性能：归档轨迹的平滑曲线/取色结果缓存在 Track.render_cache 里，这里只画缓存。
##   （否则当前轨迹每 tick 重绘时，会把所有历史轨迹重新平滑+取色一遍；
##     几十场之后每帧都在做 O(点数²) 的最近点搜索，会明显掉帧。）
func _draw_archive() -> void:
	for t in archive.tracks:
		if t.render_cache.is_empty() and t.points.size() >= 2:
			t.render_cache = _build_track_commands(t.points, t.intensities, t.phases)
		_draw_track_commands(t.render_cache)


## 当前轨迹（每 tick 都在长）：**命令缓存**（性能修复 C）。
## 签名只由三个数组的尺寸决定：轨迹只会在末尾追加，旧点的颜色/相位不会变。
func _draw_track() -> void:
	var sig := points.size() * 1009 + phases.size() * 31 + intensities.size()
	if sig != _cur_cmd_sig:
		_cur_cmd_sig = sig
		_cur_cmds = _build_track_commands(points, intensities, phases)
	_draw_track_commands(_cur_cmds)


## 构建一条轨迹的绘制指令：
##   按变性阶段/线型分段 → 二次贝塞尔平滑 → 离散取色 → **每段合成 1 条绘制指令**。
## 返回 Array[Dictionary]：{pts: PackedVector2Array, cols: PackedColorArray, dashed: bool}
## pts/kts/phs 既可以是当前轨迹，也可以是归档轨迹（TrackArchive.Track）。
##
## ⚠ 2026-11-22 性能修复（用户实测「路径段数 >5 就卡」）：
##   A：取色从 O(smooth×run) 的「最近点搜索」改成用 `_smooth_params` 直接映射（O(n)）。
##      550 点轨迹原来这一处就要 365 ms/帧，改后整段 build 只剩 ~6 ms。
##   B：同「相位+线型」的整段只发 1 次 draw_polyline，换色处重复一个边界顶点保持
##      「纯色分段、无渐变」外观。原来按颜色切成 137 条小折线，每条都有 0.1~0.2 ms
##      固定调用开销；现在 550 点只要 3 段。
func _build_track_commands(pts: PackedVector2Array, kts: PackedFloat32Array,
		phs: PackedInt32Array) -> Array:
	var cmds: Array = []
	if pts.size() < 2:
		return cmds
	var i := 1
	while i < pts.size():
		var phase: int = phs[i] if i < phs.size() else 0
		var kt_i: float = kts[i] if i < kts.size() else 0.0
		var dashed_i := _is_dashed(phase, kt_i)
		var j := i
		while j + 1 < pts.size():
			var ph2: int = phs[j + 1] if j + 1 < phs.size() else 0
			var kt2: float = kts[j + 1] if j + 1 < kts.size() else 0.0
			if ph2 != phase or _is_dashed(ph2, kt2) != dashed_i:
				break
			j += 1
		# 相邻点去重 + 跳过零长度段（用户 2026-11-08 的「尖刺」问题）
		var run := PackedVector2Array()
		var run_cols := PackedColorArray()
		var prev := pts[i - 1]
		run.append(prev)
		run_cols.append(_track_color_at(kts[i - 1] if i - 1 < kts.size() else 0.0, phase))
		for k in range(i, j + 1):
			var pt: Vector2 = pts[k]
			if pt.distance_to(prev) < 0.5:
				continue
			run.append(pt)
			run_cols.append(_track_color_at(kts[k] if k < kts.size() else 0.0, phase))
			prev = pt
		if run.size() < 2:
			i = j + 1
			continue
		# 平滑曲线（二次贝塞尔穿中点，过原始点且不过冲）
		# ⚠ 2026-11-22 性能选项「禁用圆滑路径线」：直接画原始折线。
		#   平滑会把每个原始点细分成 CURVE_SUBDIV(12) 段 → 900 点会变成 ~10800 个绘制
		#   顶点，每帧 draw_polyline_colors 很重；关闭后顶点数回到原始点数（~12 倍减少）。
		var smooth: PackedVector2Array
		if GameSettings.disable_smooth_track:
			smooth = run
			_smooth_params = PackedFloat32Array()
			for k in run.size():
				_smooth_params.append(float(k))
		else:
			smooth = _smooth_polyline(run)
		# 颜色：**离散**取色，不做任何 lerp（用户 2026-11-08）。
		# 用 _smooth_params（采样点 → 原始点参数）直接换算下标，
		# 不要再对每个采样点遍历原始点找最近（那是 O(n²)，就是卡顿根因）。
		var params := _smooth_params.duplicate()
		# 换色处重复边界顶点：同位置写「旧色 + 新色」，下一段从新色开始 → 视觉上纯色硬边
		var out_pts := PackedVector2Array()
		var out_cols := PackedColorArray()
		var last_col := Color(0, 0, 0, 0)
		var have_last := false
		for k in smooth.size():
			var idx := clampi(int(roundf(params[k])), 0, run_cols.size() - 1)
			var col: Color = run_cols[idx]
			if have_last and col != last_col:
				out_pts.append(smooth[k])
				out_cols.append(last_col)
			out_pts.append(smooth[k])
			out_cols.append(col)
			last_col = col
			have_last = true
		cmds.append({"pts": out_pts, "cols": out_cols, "dashed": dashed_i})
		i = j + 1
	return cmds


## 画一条轨迹的全部绘制指令（每条命令 = 一整段「同相位+同线型」的平滑折线）
func _draw_track_commands(cmds: Array) -> void:
	for c in cmds:
		var sub: PackedVector2Array = c["pts"]
		var sub_cols: PackedColorArray = c["cols"]
		if bool(c["dashed"]):
			_draw_dashed_polyline(sub, sub_cols)
		else:
			draw_polyline_colors(sub, sub_cols, TRACK_WIDTH, false)


## 曲线细分数（每两个原始点之间采样的段数）
const CURVE_SUBDIV := 12
## 自适应 LOD（2026-11-22 深度优化）：段数越多细分越少，避免 900 点 → 1 万+ 顶点的重绘。
## 视觉上几乎无差（曲线只是稍微"硬"一点），但顶点数从 12 倍降到 4 倍。
var _curve_subdiv := CURVE_SUBDIV
func _lod_subdiv(n: int) -> int:
	if n < 300:
		return 12
	if n < 600:
		return 8
	if n < 900:
		return 6
	return 4


## 曲线：**二次贝塞尔穿中点（切角）**（用户 2026-11-08 要求，绝不外凸）
##   · 相邻两点的中点作为曲线经过点
##   · 原始路径点作为控制点
##   · 曲线完全落在控制多边形内 → 拐角被"削掉"，绝不会鼓出原始折线
func _smooth_polyline(pts: PackedVector2Array) -> PackedVector2Array:
	var n := pts.size()
	_curve_subdiv = _lod_subdiv(n)
	if n < 2:
		return pts
	var out := PackedVector2Array()
	_smooth_params = PackedFloat32Array()
	# 段 1：pts[0] → mid0，控制点 pts[0]（参数 0 → 0.5）
	out.append(pts[0])
	_smooth_params.append(0.0)
	var mid0 := (pts[0] + pts[1]) * 0.5
	_append_quad(out, pts[0], pts[0], mid0, 0.0, 0.5)
	# 中间段：mid(i-1) → mid(i)，控制点 pts[i]（参数 i-0.5 → i+0.5）
	for i in range(1, n - 1):
		var a := (pts[i - 1] + pts[i]) * 0.5
		var c := (pts[i] + pts[i + 1]) * 0.5
		_append_quad(out, a, pts[i], c, float(i) - 0.5, float(i) + 0.5)
	# 末段：mid(n-2) → pts[n-1]，控制点 pts[n-1]（参数 n-1.5 → n-1）
	var last_mid := (pts[n - 2] + pts[n - 1]) * 0.5
	_append_quad(out, last_mid, pts[n - 1], pts[n - 1], float(n) - 1.5, float(n) - 1.0)
	if out[out.size() - 1] != pts[n - 1]:
		out.append(pts[n - 1])
		_smooth_params.append(float(n - 1))
	return out


## 追加一段二次贝塞尔（不含起点）
func _append_quad(out: PackedVector2Array, a: Vector2, b: Vector2, c: Vector2,
		param0 := 0.0, param1 := 1.0) -> void:
	for k in range(1, _curve_subdiv + 1):
		var t := float(k) / float(_curve_subdiv)
		var p := a.lerp(b, t).lerp(b.lerp(c, t), t)
		out.append(p)
		_smooth_params.append(lerpf(param0, param1, t))


## 沿平滑折线画虚线（按弧长切段；draw_dashed_line 只能画直线）
func _draw_dashed_polyline(smooth: PackedVector2Array, cols: PackedColorArray) -> void:
	var dash := EXTRA_DASH
	var gap := EXTRA_GAP
	var on_dash := true
	var remain := dash
	var ci := 0
	for k in range(1, smooth.size()):
		var a := smooth[k - 1]
		var b := smooth[k]
		var seg_len := a.distance_to(b)
		if seg_len < 0.001:
			continue
		var dir := (b - a) / seg_len
		var color: Color = cols[clampi(k, 0, cols.size() - 1)] if not cols.is_empty() else Color.WHITE
		var pos := 0.0
		while pos < seg_len:
			var step := minf(remain, seg_len - pos)
			if on_dash:
				draw_line(a + dir * pos, a + dir * (pos + step), color, TRACK_WIDTH)
			pos += step
			remain -= step
			if remain <= 0.0001:
				on_dash = not on_dash
				remain = dash if on_dash else gap
		ci += 1



## 当前位置的颜色：变性后用白/浅蓝，否则按强度
func _track_color_at(kt: float, phase: int) -> Color:
	if icon_pack != "" and not IconPacksLoader.colors_enabled(icon_pack):
		return Color(1, 1, 1, 1)
	# 数据包 colors.json 优先（可按 kt 分档：C5 三档 / EX 两档）；没有则走下面的内置默认表
	var spec := IconPacksLoader.line_for(icon_pack, _line_icon_id(kt, phase), kt)
	if not spec.is_empty() and spec.has("color"):
		return spec["color"]
	# 用户 2026-11-08 官方表分 3 组；2026-11-10 修正「变性中」：
	#   A 热带（**仅 phase=TROPICAL**）：按风速 10 段（Const.track_color）
	#   B 副热带 ST：≤33 #40BFFF 浅蓝 / ≥34 #40FFCF 青绿
	#   C 温带 EX **与变性中 TRANSITIONING**：≤64 #F0F0F0 灰白 / >64 #EFEF00 黄
	#     （用户 2026-11-10：已经在变性了，不应再显示热带气旋配色）
	if phase == int(Storm.Phase.SUBTROPICAL):
		# 用户 2026-11-08 官方表 B 组：副热带低压 #40BFFF 浅蓝 / 副热带风暴 #40FFCF 青绿
		# 官方分档 22~33 kt → SD、34+ → SS（与图标 sd/ss 同一阈值：kt < 34 为 SD）
		# （2026-11-09 补了 SD 图标后恢复两档；之前因「副热带低压未加入」临时固定青绿）
		return Color8(64, 191, 255) if kt < 34.0 else Color8(64, 255, 207)
	if phase != int(Storm.Phase.TROPICAL):
		# 温带 / 变性中：两档灰白 ↔ 黄
		return Color8(240, 240, 240) if kt <= 64.0 else Color8(239, 239, 0)
	return Const.track_color(kt)


## 线型：实线 = 热带（含 ≤21 kt 的 L）+ 副热带 ST；
##       虚线 = 残余环流（热带且 <15 kt）+ 变性中 + 温带。
func _is_dashed(phase: int, kt: float) -> bool:
	if icon_pack != "" and not IconPacksLoader.colors_enabled(icon_pack):
		return false
	# 数据包 colors.json 优先（可按 kt 分档）
	var spec := IconPacksLoader.line_for(icon_pack, _line_icon_id(kt, phase), kt)
	if not spec.is_empty() and spec.has("dashed"):
		return bool(spec["dashed"])
	if phase == int(Storm.Phase.SUBTROPICAL):
		# 1.2.0 规则（2026-12-06 用户配色表恢复）：ST 有组织环流 → **实线**
		return false
	if phase != int(Storm.Phase.TROPICAL):
		return true           # 变性中 / 温带 → 虚线
	return kt < 15.0          # 热带：<15 kt 残余环流 → 虚线


## 轨迹线取色/线型用的“游戏图标 ID”（不含 +/- 变体）
func _line_icon_id(kt: float, phase: int) -> String:
	if phase == int(Storm.Phase.SUBTROPICAL):
		return "mainicon.icon." + _hemi() + (".sd" if kt < 34.0 else ".ss")
	if phase != int(Storm.Phase.TROPICAL):
		return "mainicon.icon." + _hemi() + ".ex"
	if kt >= 137.0:
		return "mainicon.icon." + _hemi() + ".c5"
	if kt >= 113.0:
		return "mainicon.icon." + _hemi() + ".c4"
	if kt >= 97.0:
		return "mainicon.icon." + _hemi() + ".c3"
	if kt >= 83.0:
		return "mainicon.icon." + _hemi() + ".c2"
	if kt >= 64.0:
		return "mainicon.icon." + _hemi() + ".c1"
	if kt >= 34.0:
		return "mainicon.icon." + _hemi() + ".ts"
	if kt >= 22.0:
		return "mainicon.icon." + _hemi() + ".d"
	return "mainicon.icon." + _hemi() + ".l"


## 34 kt 风圈的**物理半径**（km）—— 研究员 §4.2：峰值 103kt≈278km（原来是反的）
static func r34_radius_km(kt: float) -> float:
	return Const.r34_km_from_kt(kt)


## 1 世界像素 = 多少 km
const KM_TO_WORLD_PX := 0.0973
## 视觉放大系数
const WIND_RING_VISUAL_SCALE := 3.0
## 视觉直径下限（世界像素）
const WIND_RING_MIN_DIAMETER := 90.0


## 风圈在屏幕上的视觉直径（世界像素）
static func wind_ring_diameter(kt: float) -> float:
	return maxf(
		r34_radius_km(kt) * 2.0 * KM_TO_WORLD_PX * WIND_RING_VISUAL_SCALE,
		WIND_RING_MIN_DIAMETER)
