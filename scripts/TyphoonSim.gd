class_name TyphoonSim
extends Node2D
const SeedStreams := preload("res://scripts/SeedStreams.gd")
const AtomicJsonClass := preload("res://scripts/AtomicJson.gd")
const ResourcePacksClass := preload("res://scripts/ResourcePacks.gd")
## 1.3.1：1° 环境场（SST + 风切变 12 月场，月间线性插值）静态工具模块
const EnvField := preload("res://scripts/EnvField.gd")
## 1.3.1-beta.2：每场台风结束生成低清路径小图（saves/path_img/*.png）
const StormPathImageClass := preload("res://scripts/StormPathImage.gd")
## 局中快照 format_version：
##   v1 = beta.5 及以前的旧档（没有 id_basin；beta.4 及更早也缺 wrong_hemi_*）；
##   v2 = 1.3.1-beta.5 修复版起（新增 id_basin；研究 26 / ATCF 式跨区保留编号）。
## 读档接受 1 和 2（v1 缺的字段由 Storm.from_state_dict 给默认值：id_basin = basin、wrong_hemi_* = 0/false）；
## 新写的总是 v2。
const SNAPSHOT_FORMAT_VERSION := 2
const SNAPSHOT_SUPPORTED_VERSIONS: Array[int] = [1, 2]
## 模拟引擎：驱动台风沿路径移动、增强、登陆、消散。
##
## 时间结构沿用原 Scratch 工程的「连续积分 + 离散计日」：
##   · _physics_process 按物理帧推进（帧率由 config/simulation.cfg 决定，默认 30 Hz）
##     → 对应原工程的 forever + wait(0.01)
##     这是数值稳定性的关键：原公式是开环正反馈，去掉这层节流会一路涨到几百节
##   · 每过一个模拟日（SimClock.day_advanced）做一次离散结算：气压、分级、巅峰、ACE
##
## 路径推进只是沿路径点做时间插值，不涉及任何碰撞/刚体物理。
##
## 与第一版的关系：自动模式 = 第一版的固定演示路径（起终点固定）；
## 手动模式 = 玩家自己在地图上点的路径点。两者之后的演化逻辑完全一致。

signal state_changed
signal storm_finished(record: Game.StormRecord)
## 新台风开始（投放成功）。GameRoot 用来「投放后自动勾选跟随」。
signal storm_started(storm: Storm)
## 超顶超（>=170kt）登陆：GameRoot 用全屏闪白
signal super_landfall
signal season_finished
signal notice(text: String)

@onready var field: OceanField = $"../GridOverlay"
@onready var path: PathLayer = $"../PathLayer"

# ------------------------- 模式 -------------------------
var auto_mode := false
var season_mode := false

# ------------------------- 本局状态 -------------------------
## ⑤A-1 多台风：当前所有活跃台风（顺序 = 投放顺序），上限 Const.MAX_ACTIVE_STORMS。
## 每场台风是独立 Storm 对象；显示/音效状态各自独立。
var storms: Array[Storm] = []
## 每场活跃台风的**显示视图**（Storm → PathLayer 实例，见 PathLayer.create_storm_view）。
## 本层的 path（%PathLayer）只画历史归档 + 投放点；每个台风视图画自己的图标/风圈/当前轨迹。
var storm_views: Dictionary = {}
## 侧栏「选中台风」下拉选中的那场；无效时自动回落到第一场（见 focus_storm）。
var selected_storm: Storm = null
var paused := false
## 暂停期间排队的投放路径（恢复模拟后按顺序执行；风季模式不排队）
var pending_deploys: Array[PackedVector2Array] = []
## F7：藤原效应可视化开关（默认关；仅多台模式有意义）
var show_fujiwhara := false
var season_over := false
## 本年度「正常结束」的台风场数（侧栏「本年完成 N 场」用）。
## 跨年时清零；点「停止模拟」的不算。2026-11-22 新增。
var _year_finished := 0

## 自动模式「完全出图」判定：台风中心越过地图边界这么多世界像素才算结束
##（图标世界半径约 50 px，再留余量；用户要求图标整个移出地图，2026-11-22）
const AUTO_EXIT_MARGIN := 70.0
## 自动模式路径最多铺到地图外这么远（要保证中心能越过 AUTO_EXIT_MARGIN 才结束）
const AUTO_PATH_OVERSHOOT := 180.0
## 风速显示单位：0=kt 1=m/s 2=km/h。
## 实际存在 GameSettings 里（可以在「模拟设置」里改，并且会写盘持久化），
## 这里用属性转发，保证游戏内快捷键和设置界面改的是同一份值。
var wind_unit_index: int:
	get:
		return GameSettings.wind_unit_index
	set(value):
		GameSettings.set_wind_unit_index(value)
const WIND_UNITS: Array[String] = ["kt", "m/s", "km/h"]

# ------------------------- 音效（登陆用） -------------------------
## 登陆音效：0 = TS（热带风暴），1..5 = C1..C5
const LANDFALL_FILES: Array[String] = ["TS.wav", "c1.wav", "c2.wav", "c3.wav", "c4.wav", "c5.wav"]
var _sfx_players: Array[AudioStreamPlayer] = []
## 事件音效（2026-10-30）：form 形成 / intensify 增强 / weaken 减弱 / dissipate 消散
## 素材目前没有（SMCY 库只有 landfall 音效）→ 播放器建好但没有 stream = 静音，以后放素材自动生效
## 事件音效种类 → 方案包 ID（见 event_sound_id；没有素材就静音）
## 一次性事件音效（背景循环音效单独处理：mainicon.bgs.*）
const EVENT_SFX_KINDS: Array[String] = ["ts", "suty", "disperse", "eri"]
## 背景循环音效（bgs）：**绑定到图标 ID**（方案包 index.json 的 effect.bgs 声明），
## 播放器按方案包里所有 mainicon.bgs.* 动态建立，见 _setup_sfx。
## 一次性事件音效播放器
var _event_players: Dictionary = {}
## 背景循环音效播放器（key = 完整事件 ID，如 "mainicon.bgs.c4"）
var _bg_players: Dictionary = {}
## 事件音效冷却（毫秒）：防止档位在边界来回抖导致"滴滴滴"
const EVENT_SFX_COOLDOWN_MS := 2000
var _event_sfx_last_ms: Dictionary = {}
## ⑤A-1 多台风：**每场台风独立的档位音效状态**（不能用单例字段，否则多台会互相打架）
##   key = storm.get_instance_id() → {"prev_category","prev_kt","prev_phase","cat_hist"}
var _sfx_state: Dictionary = {}
## 消散渐隐中的台风（2026-12-06 用户要求）：Storm → 已渐隐**模拟日数**（1.3.1-beta.3 起用模拟日）。
## 台风判散（走完路径 / 弱到 0.5kt / 出图）时**不立刻移除**，先让视图 alpha 1→0，
## 淡完才 _finish_storm（以前这里只有一个从没实现的占位 _pending_fadeouts）。
var _dissolving: Dictionary = {}
## 渐隐时长（模拟日）：旧 0.8 真实秒 @ 4 秒/天 = 0.2 天（30Hz 下 24 子步不变）。
## 用模拟日保证帧率/调度不影响「何时真正移除」的物理序列。
const DISSOLVE_FADE_DAYS := 0.2
## 1.3.1-beta.3：固定内部子步（Const.SIM_SUBSTEP_DAYS=1/120 天）。每帧最多消耗 8 步；
## 超出（掉帧/低帧率）直接丢掉剩余真实时间债务 → 慢放，绝不放大 dt。
## 30Hz 正常风暴 1 步/帧；30Hz 空闲加速 1/15 天/帧 = 8 步/帧，正好到上限。
const MAX_SUBSTEPS_PER_FRAME := 8
var _sim_time_debt_days := 0.0
## 已执行的固定模拟子步总数（测试/调试观测用；不影响物理）
var _sim_substeps_total := 0
## 本次子步中「被活跃热带风暴中心覆盖的海洋格」→ 该格最大的 wind_kt（全局冷水坑更新用）
var _cool_touches: Dictionary = {}



## 1.3.1-beta.3 stage1：主种子 + 独立随机子流（取代旧的单一 _rng）。
var master_seed := 0
var streams: SeedStreams = SeedStreams.new()
## 风季起点（累计天数，SimClock.total_days；改日期不影响累计量）。
var _season_start_total_day := 0
## 1.3.1-beta.3 stage1：本局开局条件（供「导出实验预设」；中途改设置/日期不污染预设）。
var _session_start: Dictionary = {}

## 最佳路径数据集记录器（1.1.0）。格式参照 CMA，见 scripts/BestTrack.gd
var best_track := BestTrackRecorder.new()


func _deploy_pending_preset_paths() -> void:
	var paths: Array = Game.pending_preset_paths.duplicate()
	Game.pending_preset_paths.clear()
	for p in paths:
		if storms.size() >= Game.max_active_storms():
			break
		if p is PackedVector2Array and (p as PackedVector2Array).size() >= 2:
			deploy_manual_storm(p)


func _resolve_master_seed() -> int:
	var t := str(GameSettings.master_seed_text).strip_edges()
	if t.is_valid_int():
		return t.to_int()
	# 留空/非法 → 本局自动随机（不写回设置；侧栏显示本次实际 seed）
	var sr := RandomNumberGenerator.new()
	sr.randomize()
	return sr.randi()


func _ready() -> void:
	master_seed = _resolve_master_seed()
	streams = SeedStreams.new()
	streams.configure(master_seed)
	Game.master_seed = master_seed
	EnvField.bind_noise_rng(streams.env_noise_rng)
	auto_mode = Game.auto_mode
	season_mode = Game.season_mode
	SimClock.day_advanced.connect(_on_day_advanced)
	SimClock.year_completed.connect(_on_year_completed)
	# 音效预设换了就重建播放器
	GameSettings.changed.connect(_on_settings_changed)
	_setup_sfx()
	_sync_best_track_state()
	# 最佳路径导出失败/目录回退时，把提示透传给游戏内 notice（1.2.0）
	if not best_track.export_notice.is_connected(_on_best_track_notice):
		best_track.export_notice.connect(_on_best_track_notice)
	Game.begin_session()
	paused = false
	_year_finished = 0
	# 风季模式下让时钟停在 12 月最后一天 不回绕，结算时才不会漏掉跨年那一拍
	SimClock.clamp_at_year_end = season_mode
	SimClock.begin()
	# 1.3.1-beta.3 stage1：开始面板/预设的起始日期（默认 1/1，保持旧行为）
	var start_m := clampi(GameSettings.start_month, 1, 12)
	var start_d := clampi(GameSettings.start_day, 1, Const.days_in_month(start_m, SimClock.year))
	SimClock.set_date(start_m, start_d)
	_season_start_total_day = SimClock.total_days
	_session_start = {
		"month": start_m,
		"day": start_d,
		"mean_sst": float(GameSettings.mean_sst),
		"fixed_season": bool(GameSettings.pause_timeline),
		"fixed_month": int(GameSettings.season_fixed_month),
		"mode": "multi" if Game.multi_mode else "single",
		"auto": bool(auto_mode),
		"season": bool(season_mode),
		"seed": master_seed,
	}
	# 读档（标题/暂停「读取进度」）：带 pending snapshot 重载 GameRoot。
	# ⚠ 不能在自己的 _ready 里立刻 apply：这时父节点 MapLayer 正在准备子节点，
	#   PathLayer.create_storm_view() 的 add_child() 会失败（"Parent node is busy setting up children"），
	#   得到孤儿 StormView（无 _ready/图标/视频 → 用户报「图标看不见但还在演算」）。
	#   所以先记下来，延后到本帧树准备完毕再 apply（视图在正常 tree 中重建）。
	var has_deferred_snapshot := not Game.pending_snapshot.is_empty()
	if has_deferred_snapshot:
		_deferred_snapshot = Game.pending_snapshot
		Game.pending_snapshot = {}
		paused = true
	if not has_deferred_snapshot:
		# 预设导入后暂存的手动路径：本局开始即依次投放（auto 模式忽略 paths）
		if auto_mode:
			Game.pending_preset_paths.clear()
		elif not Game.pending_preset_paths.is_empty():
			call_deferred("_deploy_pending_preset_paths")
		# 通知 UI 取一次初始状态（否则首帧按钮显隐和文字都不对）
		state_changed.emit()
	if auto_mode and not has_deferred_snapshot:
		call_deferred("deploy_auto_storm")
	if has_deferred_snapshot:
		call_deferred("_apply_deferred_snapshot")


## 1.3.1-beta.4 BUG3：延后应用 pending snapshot，避开 MapLayer 建立子节点的 busy 窗口。
var _deferred_snapshot: Dictionary = {}


func _apply_deferred_snapshot() -> void:
	if _deferred_snapshot.is_empty():
		return
	var snap := _deferred_snapshot
	_deferred_snapshot = {}
	var sres := apply_snapshot(snap)
	if bool(sres.get("ok", false)):
		Game.pending_preset_paths.clear()
		notice.emit("已读取进度（主种子 %d）" % master_seed)
		if Game.pending_snapshot_warning != "":
			notice.emit("读档警告：" + Game.pending_snapshot_warning)
		return
	# 失败 → 退回正常新局流程（不把玩家卡在 paused）。
	notice.emit("读取进度失败：" + str(sres.get("error", "")))
	paused = false
	if auto_mode:
		Game.pending_preset_paths.clear()
	elif not Game.pending_preset_paths.is_empty():
		call_deferred("_deploy_pending_preset_paths")
	state_changed.emit()
	if auto_mode:
		call_deferred("deploy_auto_storm")


# ============================ 主循环 ============================

func _physics_process(delta: float) -> void:
	# 空闲加速：没有任何活跃台风时按 0.5 秒/天，有台风时按 4 秒/天。
	# ⚠ 电影模式先不加速（以后电影模式会有自己的节奏）。
	SimClock.idle_boost = storms.is_empty() and Game.mode != Game.Mode.CINEMATIC

	# 暂停/风季结束：清掉时间债务（恢复不补帧）；不在暂停时推进日历或 storm。
	if paused or season_over or not SimClock.running:
		_sim_time_debt_days = 0.0
		return

	# 1.3.1-beta.3：真实秒 → 模拟日只在这一步发生；下面只按固定子步消耗。
	# seconds_per_day 改变的是「每真实秒推进多少模拟时间」，不改变每个子步的物理。
	_sim_time_debt_days += delta / maxf(0.001, SimClock.seconds_per_day())
	var steps := 0
	# 子步边界用极小容差：144Hz 连续累加 1 秒 = 30 子步，浮点尾差不应少跑一步
	while _sim_time_debt_days >= Const.SIM_SUBSTEP_DAYS - 1e-12 and steps < MAX_SUBSTEPS_PER_FRAME:
		_step_sim_substep(Const.SIM_SUBSTEP_DAYS)
		_sim_time_debt_days -= Const.SIM_SUBSTEP_DAYS
		if _sim_time_debt_days < 0.0:
			_sim_time_debt_days = 0.0
		steps += 1
		if paused or season_over:
			break
	# 掉帧/低帧率：超过本帧上限的债务直接丢弃 → 模拟慢放；不把一步放大成多步。
	if _sim_time_debt_days >= Const.SIM_SUBSTEP_DAYS - 1e-12:
		_sim_time_debt_days = fmod(_sim_time_debt_days, Const.SIM_SUBSTEP_DAYS)
	# UI 刷新每个真实物理帧一次；固定子步不再各自发 clock_ticked。
	SimClock.emit_clock_ticked()


## 洋区**动态**：每子步按当前位置（actual_lonlat）算 `Const.basin_of`，只更新 storm.basin（当前位置，
## 供物理/统计/藤原等使用）。
## 跨区编号规则（研究 26 / ATCF 式）：**跨区不换号**。
##   · TS 号在达到 TS 时「当时所在洋区」领，字母后缀写进 Storm.id_basin，终身固定（例：01W 跨到 C 仍 01W）；
##     例外 AL↔EP 不适用于本游戏洋区体系。
##   · <TS 的 9X 胚胎号在出生洋区领（id_basin），跨区也不变；到 TS 时在当时所在洋区领正式号。
##   · 这里**不再分配任何编号、不再消耗编号游标**；名字 name_committed/storm_name 跨区保留。
##   · EX / 残余(<15 kt) / 错误半球同样只更新 basin、不换号（跨赤道 hard rule 照旧由 _update_wrong_hemisphere 处理）。
func _sync_basin(storm: Storm) -> void:
	if storm == null:
		return
	var ll := storm.actual_lonlat()
	var nb := Const.basin_of(ll.y, ll.x)
	if nb == storm.basin:
		return
	storm.basin = nb
	notice.emit("%s 进入 %s 洋区（跨区不换号）" % [storm.number_text(), nb])


## 编号 / 命名（1.3.1-beta.3，抽出来便于单测）：
##   · 唯一 TS 判据 = `Const.is_tropical_storm(wind_kt)`（先 roundf：33.4 否 / 33.5 是）；
##     编号与命名同刻发生；此前只有胚胎号 9X+洋区后缀。
##   · 编号计数器按 storm.basin 各一套（Game.next_storm_number(basin)）。
##   · 名字表只有 WNP（W）：其他洋区 name_committed 保持 false、不消耗 name cursor、name_label 空。
##     （若风暴已在 W 命名后跨区：名字保留，name_committed 保持 true。）
func _update_identity(storm: Storm) -> void:
	if storm.storm_number <= 0 and Const.is_tropical_storm(storm.wind_kt):
		storm.assign_storm_number(Game.next_storm_number(storm.basin))
		# 研究 26 / ATCF 式：TS 号在「达到 TS 时所在洋区」领；字母后缀（id_basin）此后终身固定、跨区不换号。
		storm.id_basin = storm.basin
		notice.emit("增强为热带风暴，编号 %s" % storm.number_text())

	if not storm.name_committed and Const.is_tropical_storm(storm.wind_kt):
		if storm.basin == "W":
			storm.storm_name = Game.commit_storm_name()    # 到这里才真正消耗一个名字
			storm.name_committed = true
			notice.emit("%s 获得命名：%s" % [storm.number_text(), storm.storm_name])


## 一个固定模拟子步（1/120 天）：与旧 30Hz 的一次 `_physics_process` 等价。
## 日历先走（可能触发 day_advanced → 自动投放/风季结算），再走本帧所有物理。
## 无活跃风暴也要走：日历、自动投放与冷水坑恢复都要按子步推进。
func _step_sim_substep(dt_days: float) -> void:
	_sim_substeps_total += 1
	SimClock.advance_sim_days(dt_days)
	if paused or season_over:
		return
	# 暂停期间的待投放：容量/冷却释放后自动执行（恢复时也会立刻 flush 一次）
	if not pending_deploys.is_empty() and can_deploy_now():
		_flush_pending_deploys()
	_cool_touches.clear()
	# 多台半自动路径：先汇总所有台风对的路径干扰 / 强度影响
	if Game.multi_mode:
		_step_multi_interactions(dt_days * 24.0)
	# ⑤A-1 多台风：逐场推进。本 tick 判散的台风先收集，循环结束再统一收尾
	#（遍历 storms 时不能直接删元素）
	var finished: Array[Storm] = []
	for storm in storms:
		# 渐隐中的台风：不再模拟（位置/强度/路径都冻结），只等 alpha 淡完
		if _dissolving.has(storm):
			continue
		_step_storm(storm, dt_days, finished)
	# 1.3.1-beta.3：冷水坑每子步**全局更新一次**（touched=所有活跃热带风暴所在格并集；
	# 格内强度取最大 wind_kt；非热带不计 touched；无风暴也跑 → 恢复按模拟时间进行）
	field.update_cooling(_cool_touches, dt_days)
	# 合并过渡（6h）：推进衰减 / 结算结局；结束时把被吞并/崩解方塞进 finished
	if Game.multi_mode:
		_step_merge_transitions(dt_days * 24.0, finished)
	# 2026-12-06：先推进消散渐隐（淡完的会在里面 _finish_storm）；1.3.1-beta.3：按模拟日
	_step_dissolving(dt_days)
	for storm in finished:
		_finish_storm(storm)
	# 背景循环音效只跟「选中的那一场」走（多台时不会几个 bgs 叠在一起）
	if not storms.is_empty():
		_update_background_sfx()


## 冷水坑全局更新的输入：每个活跃热带风暴所在 1-based 格 → 该格最大 wind_kt。
## 只有 phase==TROPICAL 算 touched（EX/ST/TRANSITIONING 不再触发任何冷却/全图 dwell）。
func _record_cooling_touch(cell: int, storm: Storm) -> void:
	if int(storm.phase) != int(Storm.Phase.TROPICAL):
		return
	var cur: float = float(_cool_touches.get(cell, -1.0))
	if storm.wind_kt > cur:
		_cool_touches[cell] = storm.wind_kt


## 1.3.1：1° 环境场 SST（月间线性/固定季节取固定月）+ mean_sst 全局偏移 − 冷水坑降温。
## lonlat = (经度, 纬度)；mean_sst 默认 0，范围 −10~70℃。
## 2026-12-21 紧急修：sst 的 code==0 是「陆地 / 无数据」（不是 0℃！）→ 陆地直接用 Const.LAND_SST
##   （config ocean/land_sst=10；**不 + mean_sst、不扣冷水坑**，和旧 `storm.landfall → LAND_SST` 一致）。
## （冷水坑仍跑在 192 格 OceanField 上：`field.sst` 比 sst_base 下降的 ℃ 直接减到海上 SST 上；
##   单位一致（℃），旧的阈值/逻辑照旧。Cold pool 的 192 格数据仅作降温量用，不再作风暴 SST 来源。）
func _env_sst_at(lonlat: Vector2, cell_index: int) -> float:
	var mf := EnvField.current_month_frac()
	if EnvField.sst_is_land(lonlat.y, lonlat.x, mf):
		return Const.LAND_SST
	var base := EnvField.sst(lonlat.y, lonlat.x, mf)
	if is_nan(base):
		return Const.LAND_SST
	return clampf(base + GameSettings.mean_sst - field.cooling_drop_at(cell_index), -10.0, Const.SST_READ_CAP)


## 推进单场台风一个物理 tick（原来的整段 _physics_process 逻辑，参数化到每场）。
## finished：本 tick 判散了就把自己塞进去，由 _physics_process 循环后统一 _finish_storm。
func _step_storm(storm: Storm, sim_delta: float, finished: Array[Storm]) -> void:
	if storm == null:
		return
	# 1.3.1-beta.2：持续时间用累计量（每 tick 按 sim_delta 天累加），
	# 不再用 end_sim_day−start_sim_day —— 玩家中途改 SimClock 日期不会让 duration 跳变。
	storm.elapsed_days += sim_delta
	var view := _view_of(storm)
	# ① 多台「半自动路径」：先推进漂移速度/偏移（B 模型；单台模式为空操作，drift 恒 0）
	if Game.multi_mode:
		_step_drift(storm, sim_delta * 24.0)
	# ①.1 推进路径（B 模型：**路径时钟不冻结**，始终正常前进）
	#    参考在每走完一段之后才 CALL 更新ACE，所以这里也要按段结算。
	var seg_before := storm.segment
	storm.advance_track(sim_delta)
	# ③ 自动模式：路径快用完就向前延伸（用户 2026-11-07）——每场独立判断
	_extend_auto_track(storm)
	for _i in range(storm.segment - seg_before):
		storm.settle_segment()

	# ② 位置：物理/海温/陆地/显示都用**实际位置**（路径位置 + 藤原偏移）
	var pos := storm.actual_world_position()
	var cell := Const.cell_index_from_world(pos)
	# 1.3.1：SST 来自 1° 环境场（月间插值，固定季节取固定月）+ mean_sst 全局偏移（默认 0）
	var ll := storm.actual_lonlat()
	storm.sst_here = _env_sst_at(ll, cell)
	storm.latitude = ll.y
	# ⚠ 2026-12-06 用户确认（物理）：台风的旋转方向由**诞生时**的地转偏向力决定，
	#   一旦形成就不会改变（除非消散）——**跨赤道不会让已存在的台风反向**。
	#   所以 `northern` 保持「投放时按起始纬度定一次、整场不变」（见 _start_storm），
	#   这里**不要再按当前纬度更新**：图标 / F7 圈色都跟诞生半球走。
	#   （地转偏向力项 1.3.1-beta.3 起按 abs(latitude)<2 两半球对称；northern 只用于旋转方向/图标/半圈。）
	# ③.0 自动模式「移出地图」判定的兜底：只看台风**本体**是否真的出图。
	#    ⚠ 2026-11-22 修 BUG：以前 _extend_auto_track 把「前瞻路径点越界」直接当成台风出图，
	#      导致台风在 50~55°N（离北界 70°N 还差 15~20°）就被当 tick 杀掉，
	#      ET/ST/EC 只活 0.1~0.8 天（prober 250 年统计被系统性截断）。
	#      现在前瞻越界只表示"没法再往前铺路"，真正出图要等本体位置越界或走到最后有效点。
	# ⚠ 出图判定：**中心越过边界 AUTO_EXIT_MARGIN 才算完全出图**（2026-11-22 用户要求：
	#   图标要整个移出地图，而不是卡在图内）。原来用 0..MAP 的「中心一越界就结束」，
	#   配合自动路径在边界内截断 → 台风停在与边界差一点点的地方。
	if auto_mode and (pos.x < -AUTO_EXIT_MARGIN or pos.x > Const.MAP_W + AUTO_EXIT_MARGIN \
			or pos.y < -AUTO_EXIT_MARGIN or pos.y > Const.MAP_H + AUTO_EXIT_MARGIN):
		storm.out_of_map = true

	# ③ 登陆判定（用户 2026-11-06：**变性中/变性后不算登陆** —— 温带气旋没有"登陆"概念）
	var was_landfall := storm.landfall
	var phase_now := int(storm.phase)
	storm.landfall = field.is_land_at_world(pos) and phase_now == int(Storm.Phase.TROPICAL)
	if storm.landfall and not was_landfall:
		_on_landfall(storm)
	# ③.1 山区判定。参考里「陆地」和「山区」是分开两个判断，
	#      山区在陆地的 −0.5 之外再扣 −1。
	storm.mountain = field.is_mountain_at_world(pos)

	# ④ 变性判定（纬度 + 海温双条件，触发后进入渐变过程）
	var was_phase := storm.phase
	storm.update_transition(sim_delta)
	if storm.phase != was_phase:
		_on_phase_changed(storm, was_phase)

	# ⑤ 风切变演进（参考里的西风带脚本）
	_update_shear(storm)

	# ⑤.0 跨半球硬规则（研究25 A）：错误半球 → 一次性 −30 kt、累计错误半球天数；r 清零在 _update_organize。
	_update_wrong_hemisphere(storm, sim_delta)

	# ⑤.0 环流组织度 r（stage2a，研究 14 §2）：在风切变之后、强度积分之前每子步推进。
	_update_organize(storm, sim_delta)

	# ⑤.1 眼壁置换状态机。必须排在强度积分**之前**，
	#      因为积分时要用到本 tick 的 erc_phase。
	_update_erc(storm, sim_delta)

	# ⑥ 强度积分：1.3.1-beta.3 起 `_wind_delta_rate()` 统一返回 **kt/天**，这里乘 dt_days。
	#    （旧 30Hz 每 tick ×120 的数值 = rate/120，完全等价）
	# 1.3.1-beta.3 stage1：本 tick 的倾向 detail 同时写进 storm.last_intensity_diag（UI 只读缓存）
	var diag_now := _wind_delta_detail(storm)
	storm.last_intensity_diag = diag_now
	storm.wind_kt = maxf(0.0, storm.wind_kt + float(diag_now["total"]) * sim_delta)

	# 研究25 A：错误半球累计 ≥0.5 天 或 |lat|≥1° → 直接消散（wind 清零 → 下方现有消散/残涡流程；
	# 不重编号、northern 不翻转）。
	if storm.wrong_hemi_penalty_applied \
			and (storm.wrong_hemi_days >= Const.WRONG_HEMI_DISSOLVE_DAYS \
				or absf(storm.latitude) >= Const.WRONG_HEMI_DISSOLVE_ABS_LAT):
		storm.wind_kt = 0.0

	# ⑦ 洋区按当前位置动态判定（ATCF 式：basin 更新、编号不换、名字保留）；随后按 TS 判据处理编号/命名
	_sync_basin(storm)
	_update_identity(storm)

	# ⑧ 反馈与显示（画到**这场台风自己的视图**里）
	# 1.3.1-beta.3：冷水坑不再由单场风暴各自 update（会清掉别的风暴格的 dwell）；
	# 这里只登记「本子步活跃热带风暴覆盖的格 → 最大 wind_kt」，所有风暴走完后全局更新一次。
	_record_cooling_touch(cell, storm)
	# 把当前中心气压写进所在格，气压图层才有东西显示。
	field.set_pressure_at(cell, storm.central_pressure)
	view.set_live_position(pos, storm.wind_kt, storm.display_phase() as int, storm.sst_here, storm.latitude, storm.subtype_st, storm.northern)
	_refresh_view_meta(view, storm)
	# 类别与巅峰值连续更新（参考就是在每轮循环里调的）
	storm.tick_live()
	_check_category_sfx(storm)
	# ⑨ 最佳路径采样（每场独立）
	best_track.sample(storm)

	# 消散判定：路径走完，或者**已经弱到残涡**（<15 kt），或者自动模式真的出图。
	#   ⚠ 阈值 15 kt（1.2.1 由 0.5 改来）：热带低压下限是 17 kt，<15 kt 已经不是
	#     热带气旋而是残余环流了，没必要继续挂在地图上。
	var auto_end := auto_mode and (storm.wind_kt <= 0.5 or storm.out_of_map)
	var track_end := storm.track_done() and (not auto_mode or storm.waypoints.size() >= 600)
	if track_end and int(storm.phase) == 1:
		# 研究文档 10 号 §6.3：路径走完时若还在变性中 → 先置 EX 再结束
		storm.phase = Storm.Phase.EXTRATROPICAL
		storm.transition_days = 0.0
		storm.tick_live()
		view.set_live_position(pos, storm.wind_kt, storm.display_phase() as int, storm.sst_here, storm.latitude, storm.subtype_st, storm.northern)
		_refresh_view_meta(view, storm)
		_on_phase_changed(storm, Storm.Phase.TRANSITIONING)
	# 合并过渡后的重组期：强度增长受限（B 结局）
	if storm.merge_recover_h > 0.0:
		storm.merge_recover_h = maxf(0.0, storm.merge_recover_h - sim_delta * 24.0)
	if storm.wind_kt <= 0.5 or auto_end or track_end:
		# 2026-12-06：不再立刻移除 → 先渐隐（0.8s）再 _finish_storm，
		# 且「走到最后一段」时 track_done 会当 tick 为真（Storm.advance_track 已修），
		# 所以是「到终点立刻开始淡出」，不再先停一段再消失。
		_begin_dissolve(storm)


## ==================== 多台「半自动路径」：B 模型（2026-11-29，研究员文档 13 号） ====================
## 路径时钟**不冻结**；藤原给 drift 目标速度（泄漏积分 τ=6h），方向回正、偏移保留；
## 交互结束 12h 后按法向 6 km/h 慢回拉；强度压制/合并按研究员公式。
## 三个交互函数保留 overrides 测试钩子（探针注入假力用）。
var interference_override: Callable = Callable()   # func(a,b)->Vector2（额外加速度 px/h²）
var intensity_override: Callable = Callable()      # func(a,b)->float（额外 kt/天）
var merge_override: Callable = Callable()          # func(a,b,dt_h,geo)->bool（强制合并结局测试）
## 每对台风的捕获状态：中心距持续减小的小时数 / 上次距离 / 是否已 roll 甩飞
var _pair_approach: Dictionary = {}
## 每对台风的甩飞冷却（小时）
var _pair_eject_cd: Dictionary = {}
## 跨半球（异号涡度）排斥强度：同距/同强度下藤原切向速度的这个比例。
## 物理依据（2026-12-06 用户确认）：北半球气旋逆时针、南半球顺时针 → 异号涡度；
## 跨赤道两颗气旋不满足「同号涡度」条件，经典藤原互旋基本不会发生，只剩弱排斥，
## 也不会合并 / 不会互相压制强度（这些都不走同号涡度那套公式）。
const CROSS_HEMI_REPEL_SCALE := 0.35


## phase 交互系数（2026-11-29 研究员）：
## TC=1.0 / TRANSITIONING=0.5 / SUBTROPICAL=0.25 / EX=0（冷心系统完全不参与）
func _phase_interaction_factor(s: Storm) -> float:
	match int(s.phase):
		Storm.Phase.TROPICAL:
			return 1.0
		Storm.Phase.TRANSITIONING:
			return 0.5
		Storm.Phase.SUBTROPICAL:
			return 0.25
		Storm.Phase.EXTRATROPICAL:
			return 0.0
	return 1.0


## 每 tick 汇总所有台风之间的交互（仅多台模式）：先清空累加，再两两计算并矢量叠加。
func _step_multi_interactions(dt_h: float) -> void:
	if not Game.multi_mode:
		return
	for s in storms:
		s.interference = Vector2.ZERO
		s.intensity_interact_per_day = 0.0
	for i in storms.size():
		for j in range(i + 1, storms.size()):
			var a: Storm = storms[i]
			var b: Storm = storms[j]
			var pf_a := _phase_interaction_factor(a)
			var pf_b := _phase_interaction_factor(b)
			if pf_a <= 0.0 or pf_b <= 0.0:
				continue
			if a.merge_state != Storm.MergeState.NONE or b.merge_state != Storm.MergeState.NONE:
				continue
			var geo := _pair_geometry(a, b)
			# 2026-12-06 用户规则（物理）：北半球逆时针、南半球顺时针 → **异号涡度**。
			#   跨赤道的两颗气旋不满足「同号涡度」条件，经典藤原互旋基本不会发生，
			#   只保留**弱排斥**（且不捕获/不合并不做强度压制）。
			if a.northern != b.northern:
				if float(geo["d_km"]) < float(geo["d_int"]):
					var pf_c := pf_a * pf_b
					a.interference += _step_cross_hemi_repel(a, b, geo) * pf_c
					b.interference += _step_cross_hemi_repel(b, a, geo) * pf_c
					# 研究员 2026-12-06：「强者压制弱者」同一套强度压制公式跨半球也适用
					#（2015 Bavi + Pam 案例）——弱的会被压得更狠，强的几乎不受影响。
					a.intensity_interact_per_day += _step_intensity_interaction(a, b, dt_h, geo) * pf_c
					b.intensity_interact_per_day += _step_intensity_interaction(b, a, dt_h, geo) * pf_c
				continue
			var key := _pair_key(a, b)
			var d_km := float(geo["d_km"])
			var d_cap := float(geo["d_cap"])
			var cap: Dictionary = _pair_approach.get(key, {"hours": 0.0, "last_d": 1e20, "rolled": false})
			var cd: float = float(_pair_eject_cd.get(key, 0.0))
			if cd > 0.0:
				_pair_eject_cd[key] = maxf(0.0, cd - dt_h)
			# 1.3.1-beta.3 藤原重做（研究 20 号 §3.3）：d<d_cap 圈内**累计** >= MERGE_APPROACH_H 小时
			# （不再要求中心距连续减小——互旋时距离会周期性变大，旧条件会永远清零 → 贴脸）
			if d_km < d_cap:
				cap["hours"] = float(cap.get("hours", 0.0)) + dt_h
			else:
				cap["hours"] = 0.0
				cap["rolled"] = false
			cap["last_d"] = d_km
			_pair_approach[key] = cap
			if pf_a >= 0.999 and pf_b >= 0.999 and _step_merge(a, b, dt_h, geo):
				continue
			if geo["d_km"] >= geo["d_int"]:
				continue
			var pf := pf_a * pf_b
			a.interference += _step_fujiwhara(a, b, dt_h, geo) * pf
			b.interference += _step_fujiwhara(b, a, dt_h, geo) * pf
			a.intensity_interact_per_day += _step_intensity_interaction(a, b, dt_h, geo) * pf
			b.intensity_interact_per_day += _step_intensity_interaction(b, a, dt_h, geo) * pf
	# N 体矢量叠加后的 clamp
	for s in storms:
		if s.interference.length() > Const.MAX_INTERFERENCE_ACCEL:
			s.interference = s.interference.normalized() * Const.MAX_INTERFERENCE_ACCEL
		# 强度压制只有负值，且单台上限 -8 kt/天
		s.intensity_interact_per_day = maxf(s.intensity_interact_per_day,
			-GameConfig.f("fujiwhara", "suppress_cap_kt_day", Const.SUPPRESS_TOTAL_CAP_KT_PER_DAY))


## 单对几何：距离 / R34 / d_int / d_moist / d_core / d_cap / g / T / 权重（路径和强度共用）
## 1.3.1-beta.3 藤原重做（研究 20 号 §3/§4/§5/§6）：
##   w = wind_kt × (0.85 + 0.15·clamp(r34/250, 0.6, 1.5))      风主 + 尺度小加权（±8%）
##   d_core = clamp(0.25·(R34a+R34b) + 0.30·max(wind_a,wind_b), 80, 300)   必死范围
##   d_moist = 0.8·d_int                                       抢水汽（压制）范围
##   d_cap 保留 0.9·sum（350–650）；d_merge 已退休（仅留 d_merge=d_core 兼容旧外部读取）
func _pair_geometry(a: Storm, b: Storm) -> Dictionary:
	var d_px := a.actual_world_position().distance_to(b.actual_world_position())
	var d_km := d_px * Const.WORLD_PX_TO_KM
	var r34a := a.r34_km()
	var r34b := b.r34_km()
	# 每颗台风的藤原影响半径 R_f(kt) = 600 + R34(kt)；圈相交即 d < R_fa+R_fb
	var rf_a := 600.0 + r34a
	var rf_b := 600.0 + r34b
	var d_int := maxf(rf_a + rf_b, 1400.0)
	# 抢水汽距离：d_moist = 0.8·d_int（不再用旧的 30–100px d_strength 式）
	var d_moist := 0.8 * d_int
	# 核心必死范围：R34 用 r34_km_from_kt（不含 r34_scale，按研究取样口径）
	var r34_core_a := Const.r34_km_from_kt(a.wind_kt)
	var r34_core_b := Const.r34_km_from_kt(b.wind_kt)
	var d_core := clampf(
		GameConfig.f("merge", "core_r34_coef", Const.CORE_R34_COEF) * (r34_core_a + r34_core_b)
			+ GameConfig.f("merge", "core_wind_coef", Const.CORE_WIND_COEF) * maxf(a.wind_kt, b.wind_kt),
		GameConfig.f("merge", "core_km_min", Const.CORE_KM_MIN),
		GameConfig.f("merge", "core_km_max", Const.CORE_KM_MAX))
	var d_cap := clampf(0.9 * (r34a + r34b), Const.MERGE_CAP_KM_MIN, Const.MERGE_CAP_KM_MAX)
	var g := clampf(1.0 - d_km / maxf(d_int, 1.0), 0.0, 1.0)
	var t_raw := clampf((d_int - d_km) / (0.30 * d_int), 0.0, 1.0)
	var T := smoothstep(0.0, 1.0, t_raw)
	# 新 w：风主 + 尺度小加权（±8%）；甩飞/幸存者/压制都用它
	var wa := a.wind_kt * (0.85 + 0.15 * clampf(r34a / 250.0, 0.6, 1.5))
	var wb := b.wind_kt * (0.85 + 0.15 * clampf(r34b / 250.0, 0.6, 1.5))
	return {
		"d_km": d_km, "r34_a": r34a, "r34_b": r34b,
		"d_int": d_int, "d_moist": d_moist, "d_core": d_core, "d_cap": d_cap,
		# d_merge 已退休；保留别名 = d_core 仅防旧外部脚本读 key 出错（逻辑只用 d_core）
		"d_merge": d_core,
		"r_f_a": rf_a, "r_f_b": rf_b,
		"g": g, "T": T, "w_a": wa, "w_b": wb,
		"storm_a": a, "storm_b": b,
	}


## 跨半球（异号涡度）：**不互旋**，只给径向**排斥**加速度（px/h²，对称等大反向）。
## 与 `_step_fujiwhara` 共用速度公式（K × 游戏系数 × (Kt_a+Kt_b)/d × 近距增强 × 权重），
## 但去掉切向项（不互旋）和「朝对方」的吸引项，只留「背离对方」的径向分量，
## 再乘 CROSS_HEMI_REPEL_SCALE（比同半球藤原弱）。
func _step_cross_hemi_repel(a: Storm, b: Storm, geo: Dictionary) -> Vector2:
	if interference_override.is_valid():
		return interference_override.call(a, b)
	var d_km: float = maxf(float(geo["d_km"]), 1.0)
	var near_boost := 1.0 + GameConfig.f("fujiwhara", "near_boost", Const.FUJIWHARA_NEAR_BOOST) \
		* clampf(1.0 - d_km / maxf(float(geo["d_int"]), 1.0), 0.0, 1.0)
	var v_rel := GameConfig.f("fujiwhara", "k", Const.FUJIWHARA_K) \
		* GameConfig.f("fujiwhara", "game_scale", Const.FUJIWHARA_GAME_SCALE) \
		* (a.wind_kt + b.wind_kt) / d_km * near_boost
	var self_w: float = float(geo["w_a"]) if a == geo.get("storm_a") else float(geo["w_b"])
	var other_w: float = float(geo["w_b"]) if a == geo.get("storm_a") else float(geo["w_a"])
	if self_w + other_w <= 0.0:
		return Vector2.ZERO
	var v_self := minf(GameConfig.f("fujiwhara", "max_v_kmh", Const.FUJIWHARA_MAX_V_KMH),
		v_rel * other_w / (self_w + other_w) * float(geo["T"])) * CROSS_HEMI_REPEL_SCALE
	var r := a.actual_world_position() - b.actual_world_position()
	var dir := r.normalized()
	if dir == Vector2.ZERO:
		return Vector2.ZERO
	var v_target_px_h := dir * v_self * Const.KM_TO_WORLD_PX
	var accel := v_target_px_h / GameConfig.f("fujiwhara", "drag_tau_h", Const.DRAG_TAU_H)
	var max_accel := GameConfig.f("fujiwhara", "max_accel", Const.FUJIWHARA_MAX_ACCEL)
	if accel.length() > max_accel:
		accel = accel.normalized() * max_accel
	return accel


## 研究员公式：a 受到 b 的路径干扰（返回加速度 px/h²；v_target = K·(V1+V2)/d，按 w 分配）
func _step_fujiwhara(a: Storm, b: Storm, dt_h: float, geo: Dictionary) -> Vector2:
	if interference_override.is_valid():
		return interference_override.call(a, b)
	var d_km: float = maxf(float(geo["d_km"]), 1.0)
	var near_boost := 1.0 + GameConfig.f("fujiwhara", "near_boost", Const.FUJIWHARA_NEAR_BOOST) \
		* clampf(1.0 - d_km / maxf(float(geo["d_int"]), 1.0), 0.0, 1.0)
	var v_rel := GameConfig.f("fujiwhara", "k", Const.FUJIWHARA_K) * GameConfig.f("fujiwhara", "game_scale", Const.FUJIWHARA_GAME_SCALE) \
		* (a.wind_kt + b.wind_kt) / d_km * near_boost     # km/h（K × 游戏系数 × 近距增强）
	var self_w: float = float(geo["w_a"]) if a == geo.get("storm_a") else float(geo["w_b"])
	var other_w: float = float(geo["w_b"]) if a == geo.get("storm_a") else float(geo["w_a"])
	var v_self := minf(GameConfig.f("fujiwhara", "max_v_kmh", Const.FUJIWHARA_MAX_V_KMH),
		v_rel * other_w / (self_w + other_w) * float(geo["T"]))
	var r := a.actual_world_position() - b.actual_world_position()
	var tang := Vector2(r.y, -r.x).normalized()      # 北半球气旋式；屏幕 y 向下
	if not a.northern:
		tang = -tang
	var radial := Vector2.ZERO
	if d_km < 0.8 * float(geo["d_int"]):
		radial = -r.normalized() * (0.15 * v_rel * float(geo["T"]))  # 朝对方
	var v_target_px_h := (tang * v_self + radial) * Const.KM_TO_WORLD_PX
	var accel := v_target_px_h / GameConfig.f("fujiwhara", "drag_tau_h", Const.DRAG_TAU_H)
	if accel.length() > GameConfig.f("fujiwhara", "max_accel", Const.FUJIWHARA_MAX_ACCEL):
		accel = accel.normalized() * GameConfig.f("fujiwhara", "max_accel", Const.FUJIWHARA_MAX_ACCEL)
	return accel


## 研究员公式：a 受到 b 的强度压制（kt/天，负=削弱）：
##   −12 · smoothstep(1 − d/d_moist) · 2w_b/(w_a+w_b)   （1.3.1-beta.3：d_moist=0.8·d_int，−12，w 新式）
## 只对 d_core < d < d_int 施加；d<d_core 交给核心规则（_core_collision），不再叠加强度压制。
func _step_intensity_interaction(a: Storm, b: Storm, dt_h: float, geo: Dictionary) -> float:
	if intensity_override.is_valid():
		return float(intensity_override.call(a, b))
	var self_w: float = float(geo["w_a"]) if a == geo.get("storm_a") else float(geo["w_b"])
	var other_w: float = float(geo["w_b"]) if a == geo.get("storm_a") else float(geo["w_a"])
	if self_w + other_w <= 0.0:
		return 0.0
	var d_km: float = float(geo["d_km"])
	var d_core: float = float(geo.get("d_core", 0.0))
	var d_int: float = float(geo["d_int"])
	if d_km <= d_core or d_km >= d_int:
		return 0.0
	var d_moist: float = float(geo.get("d_moist", 0.8 * d_int))
	# d=d_core → 满额；d=d_moist → 0（smoothstep，无硬切）
	var t := clampf(1.0 - d_km / maxf(d_moist, 1.0), 0.0, 1.0)
	var strength_scale := smoothstep(0.0, 1.0, t)
	return -GameConfig.f("fujiwhara", "suppress_max_kt_day", Const.SUPPRESS_MAX_KT_PER_DAY) * strength_scale \
		* (2.0 * other_w / (self_w + other_w))


## 1.3.1-beta.3 藤原重做（研究 20 号 §3/§6）：
##   · d<d_core → 核心必死结算 _core_collision()（不掷旧概率表、不 eject）
##   · 否则 d<d_cap 且圈内累计 ≥ MERGE_APPROACH_H 时，未 roll 过就 30% 甩飞 w 小者
##   · 没被甩飞 → 继续互旋/抢水汽，等 d<d_core 再 core；旧 d_merge / 12h / 随机表全部退役
func _step_merge(a: Storm, b: Storm, dt_h: float, geo: Dictionary) -> bool:
	if merge_override.is_valid():
		return bool(merge_override.call(a, b, dt_h, geo))
	if a.merge_state != Storm.MergeState.NONE or b.merge_state != Storm.MergeState.NONE:
		return false
	var d_km := float(geo["d_km"])
	# ★ 必死范围先判：d<d_core 直接核心结算（无随机表、无甩飞），优先于 capture/eject
	if d_km < float(geo["d_core"]):
		return _core_collision(a, b, dt_h, geo)
	var key := _pair_key(a, b)
	var cap: Dictionary = _pair_approach.get(key, {})
	var hours := float(cap.get("hours", 0.0))
	# 未完成捕获（d_cap 圈内累计不足 6h）或不在 d_cap 圈内 → 不甩飞
	if hours < Const.MERGE_APPROACH_H or d_km >= float(geo["d_cap"]):
		return false
	# 捕获后先 roll 甩飞（30%）；已 rolled 或冷却期内不再甩
	if not bool(cap.get("rolled", false)):
		cap["rolled"] = true
		_pair_approach[key] = cap
		var cd: float = float(_pair_eject_cd.get(key, 0.0))
		if cd <= 0.0 and streams.merge_rng.randf() < GameConfig.f("merge", "eject_prob", Const.EJECT_PROB):
			_eject_pair(a, b, geo, key)
			return true
	return false


## 核心必死结算（d<d_core；研究 20 号 §3.2）：
##   · 强弱分明 dom=max(w)/min(w) ≥ 1.25 → 弱者 6h 线性衰到 0，强者不动、无 bonus；
##   · 势均力敌 dom<1.25 → 双方先各 −15%，再由 w 小者 6h 内衰到 0（幸存者保留 85%）；
##   · 特例 COLLAPSE：双方<40kt 且 d<0.5·d_core 且环境差 → 双方一起衰到 0；
##   · 进现有 MERGING 状态（merge_survivor 等）；结束时 vic=0（不再掷 merge_final_delta）。
func _core_collision(a: Storm, b: Storm, dt_h: float, geo: Dictionary) -> bool:
	if a.merge_state != Storm.MergeState.NONE or b.merge_state != Storm.MergeState.NONE:
		return false
	var wa: float = float(geo["w_a"])
	var wb: float = float(geo["w_b"])
	# 同 w 时按研究建议：wind 大者留 → R34 大者留 → 随机
	var survivor: Storm = a
	if is_equal_approx(wa, wb):
		if not is_equal_approx(a.wind_kt, b.wind_kt):
			survivor = a if a.wind_kt > b.wind_kt else b
		elif not is_equal_approx(float(geo["r34_a"]), float(geo["r34_b"])):
			survivor = a if float(geo["r34_a"]) > float(geo["r34_b"]) else b
		else:
			survivor = a if streams.merge_rng.randf() < 0.5 else b
	else:
		survivor = a if wa > wb else b
	var victim: Storm = b if survivor == a else a

	var d_km: float = float(geo["d_km"])
	var d_core: float = float(geo["d_core"])
	var collapse: bool = a.wind_kt < Const.MERGE_COLLAPSE_KT and b.wind_kt < Const.MERGE_COLLAPSE_KT \
		and d_km < d_core * GameConfig.f("merge", "collapse_dist_factor", Const.MERGE_COLLAPSE_DIST_FACTOR) \
		and (a.sst_here < Const.MERGE_COLLAPSE_SST or b.sst_here < Const.MERGE_COLLAPSE_SST \
			or a.shear > Const.MERGE_COLLAPSE_SHEAR or b.shear > Const.MERGE_COLLAPSE_SHEAR)
	var dom_ratio: float = maxf(wa, wb) / maxf(1.0, minf(wa, wb))
	var hours: float = maxf(0.1, GameConfig.f("merge", "hours", Const.MERGE_HOURS))
	var even_dip: float = clampf(GameConfig.f("merge", "core_even_dip_fraction", Const.CORE_EVEN_DIP_FRACTION), 0.0, 0.9)

	var outcome: int = Storm.MergeOutcome.COLLAPSE if collapse else Storm.MergeOutcome.WEAKEN_BOTH
	a.merge_state = Storm.MergeState.CRASHING if collapse else Storm.MergeState.MERGING
	b.merge_state = a.merge_state
	a.merge_outcome = outcome
	b.merge_outcome = outcome
	a.merge_partner = b
	b.merge_partner = a
	a.merge_survivor = survivor
	b.merge_survivor = survivor
	a.merge_elapsed_h = 0.0
	b.merge_elapsed_h = 0.0
	a.merge_decay_per_h = 0.0
	b.merge_decay_per_h = 0.0
	a.merge_final_delta = 0.0
	b.merge_final_delta = 0.0
	# 进合并/溃散状态时清掉漂移速度（防 6h 内继续沿用旧 drift 贴脸）
	a.drift_vel = Vector2.ZERO
	b.drift_vel = Vector2.ZERO

	if collapse:
		a.merge_decay_per_h = maxf(0.0, a.wind_kt) / hours
		b.merge_decay_per_h = maxf(0.0, b.wind_kt) / hours
	elif dom_ratio >= GameConfig.f("merge", "core_dominance_ratio", Const.CORE_DOMINANCE_RATIO):
		# 强弱分明：弱者 6h 内溃散到 0；强者不动、无 bonus
		victim.merge_decay_per_h = maxf(0.0, victim.wind_kt) / hours
	else:
		# 势均力敌：双方先各 −15%，再由 w 小者 6h 内衰到 0（幸存者剩 85%）
		a.wind_kt = maxf(0.0, a.wind_kt * (1.0 - even_dip))
		b.wind_kt = maxf(0.0, b.wind_kt * (1.0 - even_dip))
		victim = b if survivor == a else a
		victim.merge_decay_per_h = maxf(0.0, victim.wind_kt) / hours
	a.merge_initial_wind = a.wind_kt
	b.merge_initial_wind = b.wind_kt
	return true


## 同一对台风的稳定 key（实例 id 排序）
func _pair_key(a: Storm, b: Storm) -> String:
	var ia := a.get_instance_id()
	var ib := b.get_instance_id()
	return "%d_%d" % [mini(ia, ib), maxi(ia, ib)]


## 甩飞：小者被弹开、大者轻微反冲；不扣强度、不进 MERGING
func _eject_pair(a: Storm, b: Storm, geo: Dictionary, key: String) -> void:
	var wa: float = float(geo["w_a"])
	var wb: float = float(geo["w_b"])
	var ej: Storm = a if wa <= wb else b
	var other: Storm = b if ej == a else a
	var dir := (ej.actual_world_position() - other.actual_world_position())
	if dir.length() < 0.001:
		dir = Vector2(1.0, 0.0)
	dir = dir.normalized()
	var speed_px := Const.EJECT_SPEED_KMH * Const.KM_TO_WORLD_PX
	ej.drift_vel += dir * speed_px
	other.drift_vel -= dir * speed_px * Const.EJECT_RECOIL
	ej.drift_calm_h = 0.0
	other.drift_calm_h = 0.0
	_pair_eject_cd[key] = Const.EJECT_COOLDOWN_H
	notice.emit("%s 被藤原效应甩飞（+%d km/h）" % [ej.number_text(), int(Const.EJECT_SPEED_KMH)])
	state_changed.emit()


## 幸存者成熟度：0=成熟/近峰值，1=发展期（环境好、仍有增强空间），2=一般/未知
func _merge_survivor_profile(s: Storm) -> int:
	var mpi := Const.mpi_for_sst(s.sst_here)
	var remaining := mpi - s.wind_kt
	var near_peak := s.wind_kt >= s.peak_wind_kt - 3.0
	var env_good := s.sst_here >= Const.MERGE_ENV_SST_MIN and s.shear <= Const.MERGE_ENV_SHEAR_MAX
	# 成熟超强（近峰值且已 C3+）无论 MPI 余量都算成熟
	if (near_peak and s.wind_kt >= 96.0) or remaining < Const.MERGE_REMAINING_MATURE_KT:
		return 0
	if remaining > Const.MERGE_REMAINING_DEVELOP_KT and env_good:
		return 1
	return 2


## 按研究员概率表 roll 幸存者最终强度变化（减弱80/12/8；发展40/22/38；未知65/18/17）
func _roll_merge_delta(surv: Storm) -> float:
	var prof := _merge_survivor_profile(surv)
	var r := streams.merge_rng.randf()
	var p_weaken := 0.80
	var p_neutral := 0.12
	# 2026-11-29 用户：达到 C2(83kt) 后不再增强，只减弱或不变
	# （必须在 profile 表之后覆盖，否则会被 80/12/8 等表重新盖掉）
	if surv.wind_kt >= 83.0:
		p_weaken = 0.88
		p_neutral = 0.12
	match prof:
		1:
			p_weaken = 0.40
			p_neutral = 0.22
		2:
			p_weaken = 0.65
			p_neutral = 0.18
	if surv.wind_kt >= 83.0:
		p_weaken = 0.88
		p_neutral = 0.12
	var delta := 0.0
	if r < p_weaken:
		delta = Const.MERGE_WEAKEN_MEDIAN_KT + streams.merge_rng.randf_range(-5.0, 5.0)
		if streams.merge_rng.randf() < 0.15:
			delta = streams.merge_rng.randf_range(Const.MERGE_WEAKEN_MIN_KT, -15.0)
		delta = clampf(delta, Const.MERGE_WEAKEN_MIN_KT, -3.0)
	elif r < p_weaken + p_neutral:
		delta = streams.merge_rng.randf_range(-3.0, 3.0)
	else:
		delta = Const.MERGE_ENHANCE_MEDIAN_KT + streams.merge_rng.randf_range(-2.0, 10.0)
		delta = clampf(delta, Const.MERGE_ENHANCE_MIN_KT, Const.MERGE_ENHANCE_MAX_KT)
	return delta


## 合并影响判定（2026-11-29 用户：不再有「被吞并」结局，只用强度表达）
func _classify_merge(a: Storm, b: Storm, geo: Dictionary) -> int:
	var d_km: float = float(geo["d_km"])
	var d_merge: float = float(geo["d_merge"])
	if a.wind_kt < Const.MERGE_COLLAPSE_KT and b.wind_kt < Const.MERGE_COLLAPSE_KT \
			and d_km < d_merge * Const.MERGE_COLLAPSE_DIST_FACTOR \
			and (a.sst_here < Const.MERGE_COLLAPSE_SST or b.sst_here < Const.MERGE_COLLAPSE_SST \
				or a.shear > Const.MERGE_COLLAPSE_SHEAR or b.shear > Const.MERGE_COLLAPSE_SHEAR):
		return Storm.MergeOutcome.COLLAPSE
	var wa: float = float(geo["w_a"])
	var wb: float = float(geo["w_b"])
	var surv: Storm = a if wa >= wb else b
	var delta := _roll_merge_delta(surv)
	surv.merge_final_delta = delta
	return Storm.MergeOutcome.ENHANCE if delta > 3.0 else Storm.MergeOutcome.WEAKEN_BOTH


## 推进合并过渡（12h）；结束后结算结局。只由「对象 id 较小的一方」处理一次。
func _step_merge_transitions(dt_h: float, finished: Array[Storm]) -> void:
	if not Game.multi_mode:
		return
	for s in storms.duplicate():
		if s.merge_state == Storm.MergeState.NONE:
			continue
		var p: Storm = s.merge_partner
		if p == null or not is_instance_valid(p) or not storms.has(p):
			s.merge_state = Storm.MergeState.NONE
			s.merge_partner = null
			continue
		if s.get_instance_id() > p.get_instance_id():
			continue
		for st in [s, p]:
			if st.merge_decay_per_h > 0.0:
				st.wind_kt = maxf(0.0, st.wind_kt - st.merge_decay_per_h * dt_h)
		s.merge_elapsed_h += dt_h
		p.merge_elapsed_h = s.merge_elapsed_h
		var merge_hours: float = maxf(0.1, GameConfig.f("merge", "hours", Const.MERGE_HOURS))
		if s.merge_elapsed_h < merge_hours:
			continue
		var outcome: int = int(s.merge_outcome)
		var surv: Storm = s.merge_survivor
		if surv == null:
			surv = s
		match outcome:
			Storm.MergeOutcome.ENHANCE, Storm.MergeOutcome.WEAKEN_BOTH:
				# 1.3.1-beta.3：核心规则无 bonus（merge_final_delta=0）；6h 结束败者必须为 0
				surv.wind_kt = maxf(0.0, surv.wind_kt + surv.merge_final_delta)
				var other_vic: Storm = p if surv == s else s
				if other_vic != surv:
					other_vic.wind_kt = 0.0
			Storm.MergeOutcome.COLLAPSE:
				s.wind_kt = 0.0
				p.wind_kt = 0.0
			_:
				pass
		for st in [s, p]:
			st.merge_state = Storm.MergeState.NONE
			st.merge_outcome = Storm.MergeOutcome.NONE
			st.merge_partner = null
			st.merge_survivor = null
			st.merge_elapsed_h = 0.0
			st.merge_decay_per_h = 0.0
			st.merge_final_delta = 0.0


## 当前段路径切线方向（横向回拉只拉法向，不拉沿路径方向）
func _path_tangent_dir(storm: Storm) -> Vector2:
	if storm.waypoints.size() < 2:
		return Vector2(1.0, 0.0)
	var i := clampi(storm.segment, 0, storm.waypoints.size() - 2)
	var d := storm.waypoints[i + 1] - storm.waypoints[i]
	if d.length() < 0.001:
		return Vector2(1.0, 0.0)
	return d.normalized()


## 每 tick 更新漂移速度/偏移（B 模型：泄漏积分逼近藤原目标速度；不冻结路径时钟）
func _step_drift(storm: Storm, dt_h: float) -> void:
	var force := storm.interference
	var have_force := force.length() > 0.0001
	var want := 1.0 if have_force else 0.0
	storm.interference_level = move_toward(storm.interference_level, want,
		dt_h / Const.INTERFERENCE_SMOOTH_H)
	var target_v := force * GameConfig.f("fujiwhara", "drag_tau_h", Const.DRAG_TAU_H) * storm.interference_level
	var k := 1.0 - exp(-dt_h / GameConfig.f("fujiwhara", "drag_tau_h", Const.DRAG_TAU_H))
	storm.drift_vel = storm.drift_vel.lerp(target_v, k)
	var max_v := GameConfig.f("fujiwhara", "max_drift_kmh", Const.MAX_DRIFT_V_KMH) * Const.KM_TO_WORLD_PX
	if storm.drift_vel.length() > max_v:
		storm.drift_vel = storm.drift_vel.normalized() * max_v
	storm.drift_offset += storm.drift_vel * dt_h
	storm.drift_mode = Storm.DriftMode.DRIFTING if storm.interference_level > Const.INTERFERENCE_EPS \
		else Storm.DriftMode.PATH
	if storm.interference_level > Const.INTERFERENCE_EPS:
		storm.drift_calm_h = 0.0
	else:
		storm.drift_calm_h += dt_h
	var offset_len := storm.drift_offset.length()
	if storm.drift_calm_h >= GameConfig.f("fujiwhara", "lateral_pull_start_h", Const.LATERAL_PULL_START_H) \
			and offset_len > GameConfig.f("fujiwhara", "lateral_pull_min_km", Const.LATERAL_PULL_MIN_KM) * Const.KM_TO_WORLD_PX:
		var dir := _path_tangent_dir(storm)
		var lateral := storm.drift_offset - dir * storm.drift_offset.dot(dir)
		var pull_px_h := minf(GameConfig.f("fujiwhara", "lateral_pull_kmh", Const.LATERAL_PULL_KMH), GameConfig.f("fujiwhara", "lateral_pull_max_kmh", Const.LATERAL_PULL_MAX_KMH)) * Const.KM_TO_WORLD_PX
		var step := pull_px_h * dt_h
		if lateral.length() <= step:
			storm.drift_offset -= lateral
		else:
			storm.drift_offset -= lateral.normalized() * step
	storm.interference = Vector2.ZERO
## 原「计算风速增量」。返回值单位：节/天。
##
## 原「计算风速增量」。
##
## ⚠ 返回的是**每个物理 tick 直接加到 Kt 上的增量**（参考里是 `change Kt by ΔKt`），
##   不是「节/天」的速率。所以调用处**不要**再乘任何时间量，也不要再乘系数。
##   帧率由 `config/simulation.cfg` 决定（默认 30 Hz），对应参考的 `wait(0.01)` 每轮一次。
##
## 逐条照抄参考，数值与运算均未改动 —— **唯一的例外是「效应-海温」**（见下和
## `Const.sst_effect()`）：参考的三段分支在 27.5℃ / 30.0℃ 处有断崖，
## 会让「近岸比外海更适合增强」，已按 Lead 的规格换成平滑门限。
##
##   海温差 = 当前海温 - 26.5
##   效应-海温：ΔT × (0.3 + 0.5 × smoothstep(26.5, 30.5, 海温))
##              （参考是三段分支，数值与理由见 Const.sst_effect()）
##   效应-风切变：垂直风切变>10 → (垂直风切变−10)×−0.002，否则 0
##   效应-地转偏向力：北半球且纬度<2 → −1；南半球且纬度>−2 → −1；否则 0
##   随机扰动 = random(−0.05, 1.5)
##   类型=−4（温带气旋）：ΔKt = ((切变 + 海温×0.1 + 扰动)×0.05) + random(−0.01, 0.03)
##   其余：               ΔKt = ((切变 + (海温×2 + 0.5) + 扰动)×0.05) + random(−0.01, 0.03)
##   ΔKt += e^(−1.2·ln(月份−8.4))/12 − random(0.085, 0.09)
##   陆地（参考还有山区）：ΔKt −= 0.5
##   ΔKt += 效应-地转偏向力 × (Kt/20)
##
## 已按你的决定删掉的两项（都是我自创的，参考里没有）：
##   · `WIND_RATE_SCALE = 140` 整体标定系数
##   · MPI（海温允许的最大强度）硬上限
## 所以台风可以一路涨到几百节——参考工程自己的存档里 `巅峰风速 = 503.54`。
##
## ⚠ 山区（参考里额外 −1）暂缺：没有山区掩膜，你决定先不做。
## 强度倾向的唯一实现（1.3.1-beta.3 stage1）：返回 kt/天 总速率 + 分项/顺序步骤。
## `_wind_delta_rate()` 只是 `return detail.total()` 的包装；UI 只读 `storm.last_intensity_diag`，
## 不重算公式、不再抽第二次 RNG。
func _wind_delta_detail(storm: Storm) -> Dictionary:
	var terms: Array = []
	var steps: Array = []
	# ① 海温效应（平滑 sst_effect，见 Const.sst_effect）。
	var sst_for_effect := storm.sst_here
	if storm.landfall:
		sst_for_effect = Const.LAND_SST
	var sst_effect := Const.sst_effect(sst_for_effect)
	var tropical := storm.phase == Storm.Phase.TROPICAL
	var ll_diag := storm.actual_lonlat()
	var rh_diag := EnvField.rh600(ll_diag.y, ll_diag.x, EnvField.current_month_frac())
	var dry_diag := Const.organize_dry_factor(rh_diag)
	var coef_sst := 2.4 if tropical else 0.1
	var body_base := 0.5 if tropical else 0.0
	var subday := float(Const.SIM_SUBSTEPS_PER_DAY)
	var noise := storm.intensity_rng.randf_range(-0.05, 1.5)
	var jitter := storm.intensity_rng.randf_range(-0.01, 0.03)
	var delta := 0.0
	var before := 0.0

	# ④ 主体增量（SST 主体 / 常数 / 随机 noise / 随机抖动 拆开记录；加法顺序不改变总和）
	var t_sst := sst_effect * coef_sst * 0.05 * subday
	before = delta
	delta += t_sst
	_diag_term(terms, "sst_body", "SST 主体", t_sst, true)
	_diag_step(steps, "sst_body", "SST 主体", "add", before, delta)
	var t_base := body_base * 0.05 * subday
	before = delta
	delta += t_base
	_diag_term(terms, "body_baseline", "主体常数", t_base, t_base != 0.0)
	_diag_step(steps, "body_baseline", "主体常数 +0.5", "add", before, delta, {"applied": t_base != 0.0})
	var t_noise := noise * 0.05 * subday
	before = delta
	delta += t_noise
	_diag_term(terms, "noise", "随机 noise（强度子流）", t_noise, true)
	_diag_step(steps, "noise", "随机 noise", "add", before, delta)
	var t_jitter := jitter * subday
	before = delta
	delta += t_jitter
	_diag_term(terms, "jitter", "随机抖动（强度子流）", t_jitter, true)
	_diag_step(steps, "jitter", "随机抖动", "add", before, delta)

	# ② 风切变效应：新 −0.7 × max(0, shear−10) kt/天（stage2a §2.7 去重；旧 −1.5 用于 enabled=false A/B）
	var shear_direct_coef := Const.SHEAR_DIRECT_KT_DAY_PER_KT if Const.ORGANIZE_ENABLED \
		else Const.LEGACY_SHEAR_DIRECT_KT_DAY_PER_KT
	var shear_effect := 0.0
	if storm.shear > 10.0:
		shear_effect = -shear_direct_coef * (storm.shear - 10.0)
	before = delta
	delta += shear_effect
	_diag_term(terms, "shear", "风切变", shear_effect, shear_effect != 0.0)
	_diag_step(steps, "shear", "风切变", "add", before, delta, {"applied": shear_effect != 0.0})

	# 用户 2026-11-07：残余环流（<15 kt）只缩放正向环境增量
	var low_wind_factor := 1.0
	var low_wind_applied := storm.wind_kt < 15.0 and delta > 0.0
	if low_wind_applied:
		low_wind_factor = clampf(storm.wind_kt / 15.0, 0.0, 1.0)
		before = delta
		delta *= low_wind_factor
		_diag_step(steps, "low_wind_scale", "低风(<15kt)正向缩放", "mul", before, delta,
			{"factor": low_wind_factor, "applied": true})
	else:
		_diag_step(steps, "low_wind_scale", "低风(<15kt)正向缩放", "mul", delta, delta,
			{"factor": 1.0, "applied": false})

	# ③ 地转偏向力（两半球同规则：abs(latitude)<2）
	var coriolis_effect := 0.0
	if absf(storm.latitude) < 2.0:
		coriolis_effect = -1.0
	var t_coriolis := coriolis_effect * (storm.wind_kt / 20.0) * subday
	before = delta
	delta += t_coriolis
	_diag_term(terms, "coriolis", "科氏力", t_coriolis, t_coriolis != 0.0)
	_diag_step(steps, "coriolis", "科氏力", "add", before, delta, {"applied": t_coriolis != 0.0})

	# ⑥.5 STC（副热带）−1.5 kt/天
	var t_stc := -1.5 if storm.phase == Storm.Phase.SUBTROPICAL else 0.0
	before = delta
	delta += t_stc
	_diag_term(terms, "stc", "副热带(STC)", t_stc, t_stc != 0.0)
	_diag_step(steps, "stc", "副热带(STC) −1.5", "add", before, delta, {"applied": t_stc != 0.0})

	# ⑦.1 多台风强度压制（kt/天，已有符号）
	var t_multi := float(storm.intensity_interact_per_day)
	before = delta
	delta += t_multi
	_diag_term(terms, "multi_suppression", "多台风压制", t_multi, t_multi != 0.0)
	_diag_step(steps, "multi_suppression", "多台风压制", "add", before, delta, {"applied": t_multi != 0.0})

	# 合并结局后的「结构重组期」：正增长速率减半
	var recover_applied := storm.merge_recover_h > 0.0 and delta > 0.0
	var recover_factor := 0.5 if recover_applied else 1.0
	before = delta
	delta *= recover_factor
	_diag_step(steps, "merge_recover", "合并后恢复期（正向×0.5）", "mul", before, delta,
		{"factor": recover_factor, "applied": recover_applied})

	# ⑧ 变性附加衰减（kt/天）
	var t_transition := 0.0
	match storm.phase:
		Storm.Phase.TRANSITIONING:
			t_transition = -Const.EXTRATROPICAL_WEAKENING
		Storm.Phase.EXTRATROPICAL:
			t_transition = -Const.EXTRATROPICAL_WEAKENING_DONE
		_:
			t_transition = 0.0
	before = delta
	delta += t_transition
	_diag_term(terms, "transition", "变性附加衰减", t_transition, t_transition != 0.0)
	_diag_step(steps, "transition", "变性附加衰减", "add", before, delta, {"applied": t_transition != 0.0})

	# ⑨ MPI 软自限：ΔKt /= 1 + Kt/MPI
	var mpi_val := Const.mpi_for_sst(storm.sst_here)
	var mpi_divisor := 1.0 + storm.wind_kt / mpi_val
	var mpi_factor := 1.0 / mpi_divisor
	before = delta
	delta /= mpi_divisor
	_diag_step(steps, "mpi", "MPI 软自限", "mul", before, delta,
		{"factor": mpi_factor, "divisor": mpi_divisor, "mpi": mpi_val, "applied": true})

	# ⑨.5 超顶超增长抑制（只压正增长）
	var damp := Const.super_typhoon_damping(storm.wind_kt)
	var super_applied := delta > 0.0 and damp > 0.0
	var super_factor := 1.0
	if delta > 0.0:
		before = delta
		delta /= damp
		super_factor = 1.0 / damp
		_diag_step(steps, "super_damping", "超顶超增长抑制", "mul", before, delta,
			{"factor": super_factor, "divisor": damp, "applied": true})
	else:
		_diag_step(steps, "super_damping", "超顶超增长抑制", "mul", delta, delta,
			{"factor": 1.0, "divisor": damp, "applied": false})

	# ⑩ 眼壁置换调制（用 detail 版本，保留 ERC 乘子/崩溃跌幅的中间值）
	var erc_res := _erc_modifier_detail(storm, delta)
	delta = float(erc_res["value"])
	steps.append(erc_res["step"])
	var erc_step: Dictionary = erc_res["step"]
	if erc_step.get("kind", "") == "collapse":
		_diag_term(terms, "erc_dip", "ERC 内眼墙崩溃跌幅", float(erc_step.get("dip", 0.0)), true)
	else:
		_diag_term(terms, "erc_dip", "ERC 内眼墙崩溃跌幅", 0.0, false)

	# ⑩.5 环流组织度 r：只乘 delta>0 且 phase==TROPICAL；负项/非热带不乘。
	# 关闭 ORGANIZE_ENABLED 时 applied=false/factor=1 → 完整旧模型（同时切变直接项回退旧系数）。
	var organize_factor := 1.0
	var organize_applied := Const.ORGANIZE_ENABLED and tropical and delta > 0.0
	if organize_applied:
		organize_factor = Const.organize_efficiency(storm.organize)
	before = delta
	delta *= organize_factor
	_diag_step(steps, "organize", "环流组织度 f(r)（只乘正增长）", "mul", before, delta,
		{"factor": organize_factor, "applied": organize_applied,
			"organize": storm.organize, "enabled": Const.ORGANIZE_ENABLED})

	# ⑪ 浅海热库上限（超过上限禁止增强 + 按超出量往下拽）
	var band: int = field.shelf_band_at_world(storm.actual_world_position())
	var shelf_cap := 0.0
	var shelf_applied := false
	var shelf_amount := 0.0
	if band > 0:
		shelf_cap = Const.shelf_cap_kt(band)
		if storm.wind_kt > shelf_cap:
			shelf_applied = true
			shelf_amount = -(storm.wind_kt - shelf_cap) * Const.SHELF_EXCESS_PULL * subday
			before = delta
			delta = minf(delta, 0.0) + shelf_amount
			_diag_step(steps, "shelf", "浅海热库上限", "shelf", before, delta,
				{"factor": 0.0, "band": band, "cap": shelf_cap, "amount": shelf_amount, "applied": true,
					"limit_nonpositive": true})
		else:
			_diag_step(steps, "shelf", "浅海热库上限", "shelf", delta, delta,
				{"factor": 1.0, "band": band, "cap": shelf_cap, "amount": 0.0, "applied": false})
	else:
		_diag_step(steps, "shelf", "浅海热库上限", "shelf", delta, delta,
			{"factor": 1.0, "band": 0, "amount": 0.0, "applied": false})
	_diag_term(terms, "shelf_pull", "浅海超限回拉", shelf_amount, shelf_applied)

	# ⑫ 陆地指数衰减（放在 MPI 之后）
	var on_land: bool = storm.landfall or storm.mountain
	var t_land := 0.0
	var tau := Const.LAND_DECAY_TAU_PLAIN
	if on_land:
		var pos_now: Vector2 = storm.actual_world_position()
		if field.is_mountain2500_at_world(pos_now):
			tau = Const.LAND_DECAY_TAU_MOUNTAIN2500
		elif storm.mountain:
			tau = Const.LAND_DECAY_TAU_MOUNTAIN
		t_land = Const.land_decay_delta(storm.wind_kt, tau)
		before = delta
		delta += t_land
		_diag_step(steps, "land_decay", "陆地指数衰减", "add", before, delta,
			{"applied": true, "tau_hours": tau})
	else:
		_diag_step(steps, "land_decay", "陆地指数衰减", "add", delta, delta,
			{"applied": false, "tau_hours": 0.0})
	_diag_term(terms, "land_decay", "陆地指数衰减", t_land, on_land and t_land != 0.0)

	var raw_sum := 0.0
	for item in terms:
		raw_sum += float(item["value"])
	return {
		"total": delta,
		"terms": terms,
		"steps": steps,
		"raw_additive_sum": raw_sum,
		"inputs": {
			"wind_kt": storm.wind_kt,
			"sst_here": storm.sst_here,
			"sst_for_effect": sst_for_effect,
			"sst_effect": sst_effect,
			"shear": storm.shear,
			"latitude": storm.latitude,
			"phase": int(storm.phase),
			"erc_phase": int(storm.erc_phase),
			"erc_failed": storm.erc_failed,
			"organize": storm.organize,
			"organize_efficiency": Const.organize_efficiency(storm.organize),
			"organize_rate_per_day": storm.organize_rate_per_day,
			"organize_enabled": Const.ORGANIZE_ENABLED,
			"rh600": rh_diag, "organize_dry": dry_diag,
			"shear_direct_coef": shear_direct_coef,
			"mpi": mpi_val,
			"mpi_divisor": mpi_divisor,
			"shelf_band": band,
			"shelf_cap": shelf_cap,
			"landfall": storm.landfall,
			"mountain": storm.mountain,
			"tau_hours": tau,
		},
	}


## `_wind_delta_rate()` 只返回唯一 detail 的 total（同一次 RNG 抽取，无第二份公式）。
func _wind_delta_rate(storm: Storm) -> float:
	return float(_wind_delta_detail(storm)["total"])


func _diag_term(terms: Array, id: String, label: String, value: float, applied: bool) -> void:
	terms.append({"id": id, "label": label, "value": value, "applied": applied})


func _diag_step(steps: Array, id: String, label: String, kind: String, before: float, after: float,
		extra: Dictionary = {}) -> void:
	var e := {"id": id, "label": label, "kind": kind, "before": before, "after": after,
		"amount": after - before}
	if not extra.has("applied"):
		e["applied"] = true
	for k in extra.keys():
		e[k] = extra[k]
	steps.append(e)


## 玩家摘要（Sidebar / F3+D 顶部）。只读 last_intensity_diag；不重算、不抽 RNG。
func intensity_summary_text(storm: Storm) -> String:
	var d: Dictionary = storm.last_intensity_diag
	if d.is_empty():
		return ""
	var terms: Array = d.get("terms", [])
	var neg_label := ""
	var neg_val := 0.0
	var pos_label := ""
	var pos_val := 0.0
	for tv in terms:
		var t: Dictionary = tv
		if not bool(t.get("applied", false)):
			continue
		var id := str(t.get("id", ""))
		if id == "noise" or id == "jitter":
			continue
		var val := float(t.get("value", 0.0))
		if val < neg_val:
			neg_val = val
			neg_label = str(t.get("label", id))
		if val > pos_val:
			pos_val = val
			pos_label = str(t.get("label", id))
	var parts := PackedStringArray()
	parts.append("合计 %+.1f kt/天" % float(d.get("total", 0.0)))
	if neg_label != "":
		parts.append("主要抑制：%s %+.1f" % [neg_label, neg_val])
	if pos_label != "":
		parts.append("主要增强：%s %+.1f" % [pos_label, pos_val])
	for sv in (d.get("steps", []) as Array):
		var st: Dictionary = sv
		if not bool(st.get("applied", false)):
			continue
		var sid := str(st.get("id", ""))
		if sid == "mpi" and float(st.get("factor", 1.0)) < 0.995:
			parts.append("MPI ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "super_damping" and float(st.get("factor", 1.0)) < 0.995:
			parts.append("超顶超 ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "low_wind_scale" and float(st.get("factor", 1.0)) < 0.995:
			parts.append("低风缩放 ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "merge_recover":
			parts.append("合并恢复期 ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "organize" and float(st.get("factor", 1.0)) < 0.995:
			parts.append("环流组织度 ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "erc":
			if str(st.get("kind", "")) == "collapse":
				parts.append("ERC 崩溃 %.1f" % float(st.get("dip", 0.0)))
			elif float(st.get("factor", 1.0)) != 1.0:
				parts.append("ERC ×%.2f" % float(st.get("factor", 1.0)))
		elif sid == "shelf":
			parts.append("浅海回拉 %+.1f" % float(st.get("amount", 0.0)))
	return " · ".join(parts)


## 眼壁置换对 ΔKt 的调制（1.3.1-beta.3 stage1：返回 value + 带 before/after/factor 的 step）。
## FORMING 乘子 / COLLAPSE（正向压 0 + 叠加 dip，非纯乘法）/ RECOVERY 乘子。
func _erc_modifier_detail(storm: Storm, delta: float) -> Dictionary:
	var before := delta
	match storm.erc_phase:
		Storm.Erc.FORMING:
			var factor: float = Const.ERC_FORMING_SUPPRESS
			var after := delta * factor
			return {"value": after, "step": {
				"id": "erc", "label": "ERC 外眼墙生成 ×%.2f" % factor, "kind": "mul",
				"before": before, "after": after, "amount": after - before,
				"factor": factor, "applied": true, "erc_phase": int(storm.erc_phase)}}
		Storm.Erc.COLLAPSE:
			# 负的照样负（登陆/变性/被切变削），正的先压成 0，再叠加崩溃跌幅。
			var days: float = maxf(0.1, Const.ERC_COLLAPSE_DAYS)
			var dip_rate: float = -storm.erc_dip_kt / days
			var capped := minf(delta, 0.0)
			var after2 := capped + dip_rate
			return {"value": after2, "step": {
				"id": "erc", "label": "ERC 内眼墙崩溃（正向压0 + 跌幅）", "kind": "collapse",
				"before": before, "after": after2, "amount": after2 - before,
				"cap_nonpositive": true, "capped_before": capped, "dip": dip_rate,
				"erc_dip_kt": storm.erc_dip_kt, "applied": true,
				"erc_phase": int(storm.erc_phase)}}
		Storm.Erc.RECOVERY:
			var bonus: float = Const.ERC_FAIL_RECOVERY_BONUS if storm.erc_failed \
				else Const.ERC_SUCCESS_RECOVERY_BONUS
			var after3 := delta * bonus
			return {"value": after3, "step": {
				"id": "erc", "label": "ERC 新眼墙接管 ×%.2f" % bonus, "kind": "mul",
				"before": before, "after": after3, "amount": after3 - before,
				"factor": bonus, "applied": true, "erc_phase": int(storm.erc_phase)}}
	var after4 := delta
	return {"value": after4, "step": {
		"id": "erc", "label": "ERC（未处于置换阶段）", "kind": "mul",
		"before": before, "after": after4, "amount": 0.0, "factor": 1.0, "applied": false,
		"erc_phase": int(storm.erc_phase)}}


## 兼容旧调用（只返回 detail 的 value）
func _apply_erc_modifier(storm: Storm, delta: float) -> float:
	return float(_erc_modifier_detail(storm, delta)["value"])


## 这次眼壁置换失败的概率。风切变太大 或 海温太低 → 外眼墙组织不起来。
## 两个因素各贡献一部分，相加后夹在 [0, ERC_FAIL_MAX_P]。
func _erc_fail_chance(storm: Storm) -> float:
	var by_shear: float = clampf(
		(storm.shear - Const.ERC_FAIL_SHEAR_START)
			/ maxf(1.0, Const.ERC_FAIL_SHEAR_FULL - Const.ERC_FAIL_SHEAR_START),
		0.0, 1.0) * 0.75
	var by_sst: float = clampf(
		(Const.ERC_FAIL_SST_START - storm.sst_here)
			/ maxf(0.01, Const.ERC_FAIL_SST_START - Const.ERC_FAIL_SST_FULL),
		0.0, 1.0) * 0.70
	return clampf(by_shear + by_sst, 0.0, Const.ERC_FAIL_MAX_P)


## 眼壁置换状态机。每 tick 推进一步。
##
## 触发用**倒计时**而不是「每 tick 掷骰子」：
##   以前每 tick 概率 = sim_delta / 3天，平均等 3 天，可台风 3 天就从 100 kt 涨到 170 kt，
##   于是表现成「170 kt 才置换」。现在改成强度第一次够上 ERC_MIN_KT 后只等 0.08~0.30 天。
func _update_erc(storm: Storm, sim_delta: float) -> void:
	match storm.erc_phase:
		Storm.Erc.NONE:
			# 不满足条件时倒计时**暂停**（强度掉下去就等着，涨回来再接着数）
			if storm.wind_kt < Const.ERC_MIN_KT:
				return
			if storm.phase != Storm.Phase.TROPICAL or storm.landfall:
				return
			storm.erc_wait_days -= sim_delta
			if storm.erc_wait_days > 0.0:
				return
			storm.erc_phase = Storm.Erc.FORMING
			storm.erc_days = 0.0
			storm.erc_failed = false
			storm.erc_dip_kt = 0.0
			storm.erc_count += 1
			notice.emit("%s 出现双眼墙，开始眼壁置换（第 %d 次）" % [
				storm.number_text(), storm.erc_count])

		Storm.Erc.FORMING:
			storm.erc_days += sim_delta
			if storm.erc_days >= Const.ERC_FORMING_DAYS:
				# 外眼墙生成期结束 → 判定这次能不能组织起来。
				# 风切变太大 / 海温太低 → 失败，核心结构崩溃，掉一大截。
				var chance := _erc_fail_chance(storm)
				storm.erc_failed = storm.erc_rng.randf() < chance
				var frac: float = Const.ERC_FAIL_DIP_FRACTION if storm.erc_failed \
					else Const.ERC_SUCCESS_DIP_FRACTION
				storm.erc_dip_kt = storm.wind_kt * frac
				storm.erc_days = 0.0
				storm.erc_phase = Storm.Erc.COLLAPSE
				if storm.erc_failed:
					storm.erc_fail_count += 1
					notice.emit("%s 外眼墙没能组织起来，核心结构崩溃！（失败概率 %.0f%%，风切 %.0f 海温 %.1f）" % [
						storm.number_text(), chance * 100.0, storm.shear, storm.sst_here])
				else:
					notice.emit("%s 内眼墙崩溃，强度短暂下降" % storm.number_text())

		Storm.Erc.COLLAPSE:
			storm.erc_days += sim_delta
			if storm.erc_days >= Const.ERC_COLLAPSE_DAYS:
				storm.erc_phase = Storm.Erc.RECOVERY
				storm.erc_days = 0.0
				if storm.erc_failed:
					notice.emit("%s 只剩一圈残缺眼墙，恢复缓慢" % storm.number_text())
				else:
					notice.emit("%s 外眼墙接管，重新增强" % storm.number_text())

		Storm.Erc.RECOVERY:
			storm.erc_days += sim_delta
			var need: float = Const.ERC_FAIL_RECOVERY_DAYS if storm.erc_failed \
				else Const.ERC_RECOVERY_DAYS
			if storm.erc_days >= need:
				storm.erc_phase = Storm.Erc.NONE
				storm.erc_days = 0.0
				storm.erc_wait_days = storm.erc_rng.randf_range(
					Const.ERC_INTERVAL_MIN, Const.ERC_INTERVAL_MAX)
				if storm.erc_failed:
					notice.emit("%s 眼壁置换失败收场（累计失败 %d 次）" % [
						storm.number_text(), storm.erc_fail_count])
				else:
					notice.emit("%s 眼壁置换完成（新眼墙更大）" % storm.number_text())


## 风切变：stage2b 起来自 NCEP/NCAR R1 2018 逐日回放的 u200/u850/v200/v850 分量重建（kt，无 AR(1)、无随机）。
## 固定月（pause_timeline）→ 月气候态；month_frac/12×365 映射到 365 天并线性插值。旧版 AR(1) 已退役。
## shear 现在直接是 kt（= shear_display）；相关阈值（10/15/25/30 kt 等）按研究员 kt 尺度对齐。
func _update_shear(storm: Storm) -> void:
	var ll := storm.actual_lonlat()
	var mf := EnvField.current_month_frac()
	storm.shear = maxf(0.0, EnvField.shear(ll.y, ll.x, mf))
	storm.shear_display = storm.shear


## 研究25 A：跨半球硬规则（旋转方向与所在半球相反）。
##   wrong_hemi = (northern and lat < −0.5) or (not northern and lat > 0.5)
##   一旦成立：一次性 −30 kt（只一次）；wrong_hemi_days 累计（只在实际处于错误半球时累加）。
##   r→0/禁止正增长在 _update_organize；≥0.5 天 或 |lat|≥1° 的消散在 _step_storm 强度积分之后。
##   northern 不翻（它是诞生时的旋转方向，图标/圈色/藤原都跟它走）；不重编号（_sync_basin 先跳过）。
func _update_wrong_hemisphere(storm: Storm, sim_delta: float) -> void:
	if storm == null:
		return
	if not storm.is_wrong_hemisphere():
		return
	if not storm.wrong_hemi_penalty_applied:
		storm.wrong_hemi_penalty_applied = true
		storm.wind_kt = maxf(0.0, storm.wind_kt - Const.WRONG_HEMI_PENALTY_KT)
		notice.emit("%s 越过赤道进入错误半球（旋转方向不符），强度 −%d kt" % [
			storm.number_text(), int(Const.WRONG_HEMI_PENALTY_KT)])
	storm.wrong_hemi_days += sim_delta


## 环流组织度 r（stage2a，设计文档《模拟核心设计-环流完整度r与后续》§2.4；研究25 E1 改名）。
## dr/dt = 0.80·(1−r)·S_sst·S_v − 0.30·f_shear − land − 0.10·dry；r = clamp(r + dr/dt·dt_days, 0, 1)
## 放在 _update_shear / _update_wrong_hemisphere 之后、强度积分之前。
## 研究25：错误半球 → r 清零且禁止正增长；离开 TROPICAL 后不再按 S_sst/S_v 增长，改为慢衰减 −0.15/天。
## organize_enabled=false 时不演化（旧模型 A/B；错误半球仍清零）。
func _update_organize(storm: Storm, dt_days: float) -> void:
	if storm.wrong_hemi_penalty_applied or storm.is_wrong_hemisphere():
		storm.organize = 0.0
		storm.organize_rate_per_day = 0.0
		return
	if not Const.ORGANIZE_ENABLED:
		storm.organize_rate_per_day = 0.0
		return
	if storm.phase != Storm.Phase.TROPICAL:
		# 研究25 B / E1：EC / SC / 变性中 → r 冻结正增长，改为慢衰减（−0.15/天）。
		storm.organize = clampf(storm.organize - Const.ORG_NON_TROPICAL_DECAY_PER_DAY * dt_days, 0.0, 1.0)
		storm.organize_rate_per_day = -Const.ORG_NON_TROPICAL_DECAY_PER_DAY
		return
	var s_sst := smoothstep(Const.ORG_SST_MIN, Const.ORG_SST_FULL, storm.sst_here)
	var s_v := 1.0 / (1.0 + minf(storm.wind_kt, Const.ORG_V_CAP) / Const.ORG_V_HALF)
	var f_shear := clampf((storm.shear - Const.ORG_SHEAR_START) / (Const.ORG_SHEAR_FULL - Const.ORG_SHEAR_START), 0.0, 1.0)
	var land := 0.0
	if storm.mountain:
		land = Const.ORG_MOUNTAIN_DECAY_PER_DAY
	elif storm.landfall:
		land = Const.ORG_LAND_DECAY_PER_DAY
	var ll_now := storm.actual_lonlat()
	var rh_now := EnvField.rh600(ll_now.y, ll_now.x, EnvField.current_month_frac())
	var dry_now := Const.organize_dry_factor(rh_now)
	var drdt := Const.ORG_GROW_PER_DAY * (1.0 - storm.organize) * s_sst * s_v \
		- Const.ORG_SHEAR_DECAY_PER_DAY * f_shear - land \
		- Const.ORG_DRY_DECAY_PER_DAY * dry_now
	storm.organize = clampf(storm.organize + drdt * dt_days, 0.0, 1.0)
	storm.organize_rate_per_day = drdt


## 变性阶段变化时给一句提示
func _on_phase_changed(storm: Storm, _was: Storm.Phase) -> void:
	match storm.phase:
		Storm.Phase.TRANSITIONING:
			notice.emit("%s 开始变性为温带气旋" % storm.number_text())
		Storm.Phase.EXTRATROPICAL:
			notice.emit("%s 已完全变性为温带气旋" % storm.number_text())
		Storm.Phase.SUBTROPICAL:
			notice.emit("%s 变性为副热带气旋（ST）" % storm.number_text())
		_:
			pass
	state_changed.emit()


func _on_day_advanced() -> void:
	if season_over:
		return
	# ⚠ ACE 不在这里结算——参考是「每走完一个路径段调一次 更新ACE」，
	#    见 _physics_process 里的段推进处。
	_check_season_end()
	# 自动模式下利用每日期结算检查冷却是否结束；不用 _process 轮询，避免占用运行时间
	if not season_over and not paused:
		_maybe_auto_deploy()
	state_changed.emit()


# ============================ 投放 ============================

## 下一场台风允许投放的「累计天数」（SimClock.total_days；改日期不会跳变）。
## 名字保留 next_deploy_day 兼容旧探针，但语义已是累计天数。上场结束后随机冷却 5–15 天。
var next_deploy_day := 0.0


## 还要等多少天才能投放下一个台风（0 表示现在就可以）
func days_until_deploy() -> float:
	return maxf(0.0, next_deploy_day - float(SimClock.total_days))


func on_deploy_cooldown() -> bool:
	return days_until_deploy() > 0.0


## 设置「下一次可投放日」（2026-11-22 用户要求：起算点分单台/多台）
##   · 多台模式：**投放时**立即起算（同时多场，等结束再算会乱节奏）
##   · 单台模式：**台风结束时**才起算（1.2.0 的老行为）
## 天数不变：风季 5~15 天；非风季自动 2~6 天；其余模式不设冷却。
func _schedule_deploy_cooldown() -> void:
	if season_mode:
		next_deploy_day = float(SimClock.total_days) + streams.spawn_rng.randf_range(
			Const.DEPLOY_COOLDOWN_MIN, Const.DEPLOY_COOLDOWN_MAX)
	elif auto_mode:
		next_deploy_day = float(SimClock.total_days) + streams.spawn_rng.randf_range(
			Const.AUTO_DEPLOY_GAP_MIN, Const.AUTO_DEPLOY_GAP_MAX)


## 是否允许投放：同屏未达上限（单台 1 / 多台 6）、风季未结束、且不在冷却期。
## ⑤A-1：不再要求"没有活跃台风"；上限统一走 Game.max_active_storms()（2026-11-22）。
func can_deploy_now() -> bool:
	return storms.size() < Game.max_active_storms() and not season_over and not on_deploy_cooldown()


## 取当前该用的路径点：自动模式用内置固定路径，手动模式用玩家标好的
func _current_deploy_waypoints() -> PackedVector2Array:
	if auto_mode:
		return _build_auto_waypoints()
	return _pending_manual_waypoints


func _build_auto_waypoints() -> PackedVector2Array:
	# 与第一版一致的固定演示路径，只做整体小偏移，形状不变
	var offset := Vector2(streams.spawn_rng.randf_range(-30.0, 30.0), streams.spawn_rng.randf_range(-30.0, 30.0))
	var pts := PackedVector2Array()
	for ll in Const.DEFAULT_TRACK_LONLAT:
		var world := Const.world_from_uv(Const.uv_from_lonlat(ll.x, ll.y)) + offset
		pts.append(Vector2(
			clampf(world.x, 4.0, Const.MAP_W - 4.0),
			clampf(world.y, 4.0, Const.MAP_H - 4.0)
		))
	return pts


## 统一的投放入口。带冷却/上限检查，成功返回 true。
## ⑤A-1 多台风：已有台风时**也可以继续投放**（只要还没到 6 场上限）。
func try_deploy() -> bool:
	var pts := _current_deploy_waypoints()
	return _deploy_waypoints_now(pts)


## 用指定路径点立即投放（普通投放与「暂停队列恢复」共用）
func _deploy_waypoints_now(pts_in: PackedVector2Array) -> bool:
	var limit := Game.max_active_storms()
	if storms.size() >= limit:
		notice.emit(("单台模式只能有一场，切换多台模式请重新开始" if not Game.multi_mode \
			else "最多同时 %d 场台风，先停掉一场再投放" % limit))
		return false
	if season_over:
		notice.emit("风季已结束")
		return false
	if on_deploy_cooldown():
		notice.emit("还需等待 %.1f 天才能投放下一场" % days_until_deploy())
		return false
	var pts := _sanitize_waypoints(pts_in)
	if pts.size() < 2:
		notice.emit("至少需要 2 个路径点")
		return false
	_start_storm(pts)
	return true



## 自动模式且路径还在延伸时，`track_done` 不应结束台风
func auto_mode_or_extended() -> bool:
	return auto_mode


## ③ 自动模式：路径点快用完时向前续生成（用户 2026-11-07）
## ⚠ 2026-11-22 修正：路径要**铺到地图外**（AUTO_PATH_OVERSHOOT），不能再在边界内截断，
##   否则台风会停在离地图边还差一点的位置（用户报「图标卡在地图内」）。
func _extend_auto_track(storm: Storm) -> void:
	if not auto_mode or storm == null:
		return
	var w := storm.waypoints
	if w.size() < 2 or w.size() >= 600:
		return
	if storm.segment < w.size() - 3:
		return
	var last := w[w.size() - 1]
	var prev := w[w.size() - 2]
	var dir := last - prev
	if dir.length() < 0.001:
		dir = Vector2(0.6, -0.8)
	dir = dir.normalized()
	# 纬度越高越向东北偏（西风带引导）
	var lat := storm.current_lonlat().y
	var turn := clampf((lat - 25.0) / 25.0, 0.0, 0.6)
	dir = dir.lerp(Vector2(0.55, -0.83).normalized(), turn).normalized()
	var step := maxf(last.distance_to(prev), 1.0)
	var p := last
	# 允许铺到「地图边界外 AUTO_PATH_OVERSHOOT」：台风中心越过 AUTO_EXIT_MARGIN 才算结束，
	# 所以路径必须铺得比这个边界更远，台风才走得出去
	for i in 12:
		p += dir * step
		if p.x < -AUTO_PATH_OVERSHOOT or p.x > Const.MAP_W + AUTO_PATH_OVERSHOOT \
				or p.y < -AUTO_PATH_OVERSHOOT or p.y > Const.MAP_H + AUTO_PATH_OVERSHOOT:
			break
		w.append(p)
	storm.waypoints = w
	# 兜底：路径真的走完（极端情况）且已经越界，按出图处理
	if storm.track_done() and (p.x < 0.0 or p.x > Const.MAP_W or p.y < 0.0 or p.y > Const.MAP_H):
		storm.out_of_map = true

## 自动模式：直接投放下一个（内部仍走 try_deploy 的冷却/上限检查）
func deploy_auto_storm() -> void:
	if auto_mode:
		try_deploy()


# ============================ ⑤A-1 多台风：选中 / 视图 ============================

func active_storm_count() -> int:
	return storms.size()


func has_active_storms() -> bool:
	return not storms.is_empty()


## 当前「选中」的台风（UI 用）：选中项失效时自动回落到第一场
func focus_storm() -> Storm:
	if selected_storm != null and storms.has(selected_storm):
		return selected_storm
	return storms[0] if not storms.is_empty() else null


## 切换选中的台风（侧栏下拉用）
func select_storm(storm: Storm) -> void:
	selected_storm = storm if storms.has(storm) else focus_storm()
	state_changed.emit()


func select_storm_index(index: int) -> void:
	if index >= 0 and index < storms.size():
		select_storm(storms[index])


## 取（必要时创建）某场台风的显示视图
func _view_of(storm: Storm) -> PathLayer:
	var view: PathLayer = storm_views.get(storm, null)
	if view == null or not is_instance_valid(view):
		view = path.create_storm_view()
		storm_views[storm] = view
		if paused:
			view.set_frozen(true)
	return view


## 清空所有活跃台风（只给自检/标定脚本用；玩家用 stop_simulation / stop_all_storms）
func discard_storm_for_test() -> void:
	_dissolving.clear()
	for storm in storms.duplicate():
		var view: PathLayer = storm_views.get(storm, null)
		if view != null and is_instance_valid(view):
			path.live_views.erase(view)
			view.queue_free()
		best_track.discard_track(storm)
	storm_views.clear()
	_sfx_state.clear()
	storms.clear()
	selected_storm = null
	path.clear_track()
	_stop_background_sfx()


## 手动模式：玩家点完路径点后调用
func deploy_manual_storm(waypoints: PackedVector2Array) -> bool:
	set_pending_waypoints(_sanitize_waypoints(waypoints))
	return try_deploy()


## 投放前清理「连续重复点」和「A→B→A 回勾」：
## 预览里可能因双击 / 重复事件留下回勾，台风照走会原地折返（2026-11-22 双保险）。
static func _sanitize_waypoints(pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		if not out.is_empty() and out[out.size() - 1].distance_to(p) < 1.5:
			continue
		if out.size() >= 2 and out[out.size() - 2].distance_to(p) < 1.5:
			continue
		out.append(p)
	return out


func set_pending_waypoints(waypoints: PackedVector2Array) -> void:
	_pending_manual_waypoints = waypoints


var _pending_manual_waypoints := PackedVector2Array()


func _start_storm(waypoints: PackedVector2Array) -> void:
	# 生成时先拿「胚胎编号」（90–99，按洋区独立循环）；到 TS（round≥34）才分配风暴编号。
	var ll0 := Const.lonlat_from_uv(Const.uv_from_world(waypoints[0]))
	var basin0 := Const.basin_of(ll0.y, ll0.x)
	var storm := Storm.new(waypoints, Game.next_depression_number(basin0), streams.spawn_rng.randi())
	storm.basin = basin0
	storm.id_basin = basin0
	# 名字**先留空**。只有 W 洋区增强到 TS（round≥34）才从 WNP 命名表取名；
	# 其他洋区不命名、不消耗 name cursor；信息栏名称保持空。
	storm.start_sim_day = SimClock.sim_days()
	# 1.3.1：投放时的 SST 也来自 1° 环境场（+ mean_sst 全局偏移 − 冷水坑降温）
	storm.sst_here = _env_sst_at(storm.current_lonlat(), Const.cell_index_from_world(waypoints[0]))
	storm.latitude = storm.current_lonlat().y
	# stage2a：初生环流组织度 r0（§2.3）；噪声抽该风暴自己的 organize_rng 子流。
	storm.organize = Const.organize_initial_r(storm.sst_here,
		storm.organize_rng.randf_range(-Const.ORG_GEN_NOISE, Const.ORG_GEN_NOISE))
	storm.organize_rate_per_day = 0.0
	# 半球：**投放时按起始纬度定一次，之后整场不变**（用户 2026-12-06 确认：
	# 台风的旋转方向诞生时就由地转偏向力决定了，跨赤道不会反向，除非消散）。
	# 图标 north/south、F7 圈色都跟这个诞生半球走；地转偏向力另按 1.2.0 规则读它 + 当前纬度。
	storm.start_latitude = storm.latitude
	storm.northern = storm.latitude > 0.0
	# ⑤A-1 多台风：加入活跃列表 + 建立本场独立的显示视图（图标/风圈/当前轨迹）
	storms.append(storm)
	# 2026-11-22 用户要求：多台放大时**不要**因为新生成台风就把视角跳过去 → 保留原选中
	if selected_storm == null or not storms.has(selected_storm):
		selected_storm = storm
	var view := path.create_storm_view()
	storm_views[storm] = view
	view.set_live_position(waypoints[0], storm.wind_kt, storm.display_phase() as int,
		storm.sst_here, storm.latitude, storm.subtype_st)
	view.play_spawn_scale()
	_sfx_of(storm)          # 初始化本场的音效跟踪状态
	# 部署冷却（2026-11-22）：**多台模式从投放时立即起算**；单台模式不在这里设，
	# 等台风结束（_finish_storm / cancel_storm）再设。
	if Game.multi_mode:
		_schedule_deploy_cooldown()
	# 最佳路径：记录这个新诞生的台风（记录关闭时 begin_track 内部会直接返回）
	best_track.begin_track(storm)
	storm_started.emit(storm)
	notice.emit("已生成台风胚胎 %s" % storm.number_text())
	state_changed.emit()


## 档位变化 → 方案包事件音效（ID 见 docs/图标方案-ZIP格式规范.md §六）
##   mainicon.sound.ts      强度达到热带风暴
##   mainicon.sound.c4      达到四级台风（背景音效）
##   mainicon.sound.suty    达到超强台风（本工程按 C5 = 137 kt 起算）
##   mainicon.sound.c5      达到 170 kt（ID 已改名，见规范）
##   mainicon.sound.eri     1 秒内连跳两级且 ≥C1（在粒子事件里）
##   mainicon.sound.disperse 消散 / 转成温带
## ⑤A-1 多台风：每场台风独立的档位音效状态（单例字段会在多台下互相打架）
func _sfx_of(storm: Storm) -> Dictionary:
	var key := storm.get_instance_id()
	var d: Dictionary = _sfx_state.get(key, {})
	if d.is_empty():
		d = {
			"prev_category": 999,
			"prev_kt": float(storm.wind_kt),
			"prev_display_phase": int(storm.display_phase()),
			"disperse_fired": false,
			"cat_hist": [],
		}
		_sfx_state[key] = d
	return d


func _check_category_sfx(storm: Storm) -> void:
	var st := _sfx_of(storm)
	var cat := int(storm.category)
	var kt := storm.wind_kt
	# 1.3.1-beta.3：disperse 一场只播一次，绑定「显示切 EX」那一刻（变性正向进度 ≥50%），
	#   或普通台风减弱为残余环流（kt 跌破 15）。原「开始变性 0→1 就播」已删除。
	#   · 已播过 disperse_fired 的台风，之后 kt<15 / 再次切 EX 都不再播；
	#   · reverting 回热带（显示 <50%）不播（display 从 EX 变 TROPICAL 不触发）。
	var disp_phase := int(storm.display_phase())
	var disperse_fired := bool(st.get("disperse_fired", false))
	if not disperse_fired and disp_phase == int(Storm.Phase.EXTRATROPICAL) \
			and int(st.get("prev_display_phase", 0)) != int(Storm.Phase.EXTRATROPICAL):
		st["disperse_fired"] = true
		disperse_fired = true
		_play_event_sfx("disperse")
	if not disperse_fired and float(st["prev_kt"]) >= 15.0 and kt < 15.0:
		st["disperse_fired"] = true
		_play_event_sfx("disperse")
	st["prev_display_phase"] = disp_phase
	# TS 升级：按风速穿越 34kt 判定（多台模式每场独立）
	var crossed_ts := float(st["prev_kt"]) < 34.0 and kt >= 34.0 and not bool(st.get("ts_fired", false))
	if crossed_ts:
		st["ts_fired"] = true
		_play_event_sfx("ts")
		_view_of(storm).play_effect_video("note_ts", storm.actual_world_position())
	# ST 段屏蔽档位音效（避免 CAT -4→-5→-4 误触发强化/减弱）；disperse 已在上面处理
	if storm.subtype_st or cat == Const.CAT_SUBTROPICAL:
		st["prev_category"] = cat
		st["prev_kt"] = kt
		return
	if cat == int(st["prev_category"]):
		st["prev_kt"] = kt
		return
	var prev := int(st["prev_category"])
	st["prev_category"] = cat
	st["prev_kt"] = kt
	if prev == 999:
		return                          # 第一个 tick 只记状态
	# 跨档时按「跨过了哪些门槛」放对应的声音
	if prev < Const.CAT_TROPICAL_STORM and cat >= Const.CAT_TROPICAL_STORM and not crossed_ts:
		_play_event_sfx("ts")
	if prev < Const.CAT_C5 and cat >= Const.CAT_C5:
		_play_event_sfx("suty")           # 一次性（不循环）
	_check_particle_events(storm, prev, cat, st)


## E 组（2026-10-31）：档位瞬间特效
##   note_ts → TD(-1) 增强为 TS(0) 的那一下（**不做相位对齐**）
##   eri     → 1 秒内累计升 ≥2 级，且跳完 ≥ C1
func _check_particle_events(storm: Storm, prev: int, cat: int, st: Dictionary) -> void:
	var now := Time.get_ticks_msec()
	var hist: Array = st["cat_hist"]
	hist.append({"ms": now, "from": prev, "to": cat})
	while not hist.is_empty() and now - int(hist[0]["ms"]) > 1000:
		hist.pop_front()
	var view := _view_of(storm)
	# note_ts：增强为 TS 的瞬间（任何 <TS 档 → TS+）。
	# ⚠ 只放粒子不动音效：声音由 _check_category_sfx 里的 ts 分支统一处理，避免重复播。
	if prev < Const.CAT_TROPICAL_STORM and cat >= Const.CAT_TROPICAL_STORM:
		view.play_effect_video("note_ts", storm.actual_world_position())
	# ERI：统计 1 秒内的累计升幅
	var gain := 0
	for e in hist:
		gain += int(e["to"]) - int(e["from"])
	if gain >= 2 and cat >= Const.CAT_C1:
		view.play_effect_video("eri", storm.actual_world_position())
		_play_event_sfx("eri")
		hist.clear()               # 同一波只放一次


## 一次性事件音效 kind → 方案包内事件 ID（docs/图标方案-ZIP格式规范.md §六）
## ⚠ 背景循环音效（bgs）不在这里：它按「图标 ID 的 effect.bgs 声明」动态解析，
##    见 PathLayer.current_bgs_id() / _update_background_sfx()。
static func event_sound_id(kind: String) -> String:
	match kind:
		"eri":
			return "mainicon.sound.eri"
		"ts":
			return "mainicon.sound.ts"
		"suty":
			return "mainicon.sound.suty"
		"disperse":
			return "mainicon.sound.disperse"
	return ""


## 停掉所有背景循环音效（台风结束/取消/新台风开始时）
## ESC 全暂停：暂停所有背景循环音效（bgs）。一次性事件音效不管（播完就完）
func set_background_audio_paused(p: bool) -> void:
	for k in _bg_players:
		var pl: AudioStreamPlayer = _bg_players[k]
		if pl != null and pl.playing:
			pl.stream_paused = p


func _stop_background_sfx() -> void:
	for kind in _bg_players.keys():
		var p := _bg_players[kind] as AudioStreamPlayer
		if p != null and p.playing:
			p.stop()


## 背景循环音效（用户 2026-11-08 最终规则）：**音效绑到图标 ID**。
##   · 播哪个 = 方案包 index.json 里「当前图标 ID」的 effect.bgs 声明
##     （见 PathLayer.current_bgs_id；SMCY1.3 里 c4 图标→bgs.c4、c5 图标 137~169→bgs.c4、≥170→bgs.c5_170）
##   · 当前显示 EX / ST / 其它非档位图标 → 没有 bgs 声明 → 完全静音（清单 C11）
##   · ⑤A-1 多台风：bgs **只跟选中的那一场**（否则几场同时播会叠成噪音）
func _update_background_sfx() -> void:
	var want_id := ""
	var s := focus_storm()
	if s != null:
		var view: PathLayer = storm_views.get(s, null)
		if view != null and is_instance_valid(view):
			want_id = view.current_bgs_id()
	for kind in _bg_players.keys():
		var p := _bg_players[kind] as AudioStreamPlayer
		if p == null or p.stream == null:
			continue
		var want: bool = want_id != "" and str(kind) == want_id
		var grad := _bgs_gradient(str(kind))
		if want and not p.playing:
			_fade_in(p, grad)
		elif not want and p.playing:
			_fade_out_stop(p, grad)


## ⑫ 音效淡入淡出（用户 2026-11-06）：所有播放 0.5 s 淡入；循环停止 0.5 s 淡出
const SFX_FADE_SECONDS := 1.0
const SFX_FADE_LOW_DB := -40.0


## bgs 的淡入淡出时长（effect.gradient；按**完整事件 ID** 查，默认 1 秒）
func _bgs_gradient(id: String) -> float:
	if id == "":
		return 1.0
	var e := ResourcePacksClass.effect_for(GameSettings.icon_pack, id, 1e9)   # bgs 的 effect 不带 speed
	var g := float(e.get("gradient", 1.0))
	return g if g > 0.0 else 1.0


func _fade_in(player: AudioStreamPlayer, gradient := SFX_FADE_SECONDS) -> void:
	if player == null:
		return
	player.volume_db = SFX_FADE_LOW_DB
	if not player.playing:
		player.play()
	var tw := player.create_tween()
	tw.tween_property(player, "volume_db", 0.0, maxf(0.01, gradient))


func _fade_out_stop(player: AudioStreamPlayer, gradient := SFX_FADE_SECONDS) -> void:
	if player == null or not player.playing:
		return
	var tw := player.create_tween()
	tw.tween_property(player, "volume_db", SFX_FADE_LOW_DB, maxf(0.01, gradient))
	tw.tween_callback(func() -> void:
		player.stop()
		player.volume_db = 0.0)


## 播放事件音效。没有素材（stream == null）就静音，不报错。'
func _play_event_sfx(kind: String) -> void:
	var player: AudioStreamPlayer = _event_players.get(kind)
	if player == null or player.stream == null:
		return
	var now := Time.get_ticks_msec()
	if now - int(_event_sfx_last_ms.get(kind, -100000)) < EVENT_SFX_COOLDOWN_MS:
		return
	_event_sfx_last_ms[kind] = now
	player.play()


## 交给 PathLayer 归档用的轨迹元数据（1.3 ④）。
## rec = 自然结束时的战报；点「停止模拟」没有 rec，用 storm 现场值 + completed=false。
func _track_meta(storm: Storm, rec: Game.StormRecord = null, completed := true) -> Dictionary:
	var label := storm.number_text()
	var name_text := storm.name_label()
	if name_text != "":
		label += " " + name_text
	var meta := {
		"label": label,
		"peak_kt": storm.peak_wind_kt,
		"ace": storm.ace,
		"start_day": storm.start_sim_day,
		"end_day": SimClock.sim_days(),
		"completed": completed,
	}
	if rec != null:
		meta["peak_kt"] = rec.peak_wind_kt
		meta["ace"] = rec.ace
		meta["start_day"] = rec.start_day
		meta["end_day"] = rec.end_day
	return meta


## ============================ 消散渐隐（2026-12-06）============================
## 用户要求：台风走到最后一段要**渐变消失**（图标/文字/风圈 alpha 1→0，0.5~1s），
## 渐隐完才真正 _finish_storm（记 ACE / 归档路径 / 移除）。
## 渐隐期间这场台风不再被 `_step_storm` 推进（位置、强度、路径全冻结）。

## 开始消散渐隐（重复调用无副作用）
func _begin_dissolve(storm: Storm) -> void:
	if storm == null or _dissolving.has(storm):
		return
	_dissolving[storm] = 0.0
	var view: PathLayer = storm_views.get(storm, null)
	if view != null and is_instance_valid(view):
		view.set_dissolve_alpha(1.0)


## 本场台风是否正在渐隐
func is_dissolving(storm: Storm) -> bool:
	return _dissolving.has(storm)


## 推进渐隐：每固定模拟子步 alpha 1→0；淡完的这一刻才 _finish_storm。
## 1.3.1-beta.3：改按**模拟日**计时（DISSOLVE_FADE_DAYS=0.2，旧 0.8s@4s/day 的等价），
## 使「何时从 storms 移除」的序列不受帧率调度影响。
func _step_dissolving(dt_days: float) -> void:
	if _dissolving.is_empty():
		return
	var done: Array[Storm] = []
	for storm in _dissolving.keys():
		var t: float = float(_dissolving[storm]) + dt_days
		_dissolving[storm] = t
		var a := clampf(1.0 - t / DISSOLVE_FADE_DAYS, 0.0, 1.0)
		var view: PathLayer = storm_views.get(storm, null)
		if view != null and is_instance_valid(view):
			view.set_dissolve_alpha(a)
		if t >= DISSOLVE_FADE_DAYS:
			done.append(storm)
	for storm in done:
		_dissolving.erase(storm)
		_finish_storm(storm)


## 一场台风「正常结束」（走完路径 / 减弱消散 / 出图）。按 {1} 的规定：
##   ① 台风总计数 +1（与编号系统分开管理）
##   ② 它的 ACE 计入全年总 ACE
##   ③ 它的数据存入台风列表
## ⑤A-1：带 storm 参数（多台模式下逐个结束）；点「停止模拟」不走这里，走 cancel_storm()。
func _finish_storm(storm: Storm) -> void:
	if storm == null or not storms.has(storm):
		return
	_dissolving.erase(storm)             # 正常/作弊结束都清掉渐隐状态
	storm.end_sim_day = SimClock.sim_days()
	var rec := storm.to_record()
	# 1.3.1-beta.2：每场台风结束 → 生成一张只含它路径的低清小图（saves/path_img/<…>.png），
	# 记录里的 path_image 指向它；旧存档没有这个字段 → 详情页显示占位。
	var view: PathLayer = storm_views.get(storm, null)
	if view != null and is_instance_valid(view) and view.points.size() >= 2:
		rec.path_image = _save_storm_path_image(view)
	Game.add_record(rec)                 # ② 累加 total_ace + ③ 存入列表（add_record 内部做）
	Game.storm_total += 1                # ① 台风总计数
	_year_finished += 1                  # 本年度完成场数（侧栏用）
	best_track.end_track(storm)          # 最佳路径：归档这条轨迹
	# 用户 2026-11-29：每场结束立即落盘（ACE + 最佳路径），不必等风季结束
	Game.persist_session_progress()
	best_track.flush_finished_now(Const.EXPORT_BEST_TRACK_DIR)
	# 1.3 ④：本局路径**一定保留** —— 把这场的视图轨迹收进主层历史归档，再释放视图
	if view != null and is_instance_valid(view):
		path.absorb_view(view, _track_meta(storm, rec))
	storm_views.erase(storm)
	_sfx_state.erase(storm.get_instance_id())
	# 台风最终消散 / 路径结束这里**不播** disperse；残余环流（kt<15）和变性开始
	# 由 _check_category_sfx() 负责播放（2026-11-29 用户要求）。
	storms.erase(storm)
	if selected_storm == storm:
		selected_storm = storms[0] if not storms.is_empty() else null
	if storms.is_empty():
		_stop_background_sfx()
	# 单台模式：**台风结束才开始冷却**（1.2.0 行为）；多台模式在投放时已起算
	if not Game.multi_mode:
		_schedule_deploy_cooldown()
	storm_finished.emit(rec)
	state_changed.emit()


## 1.3.1-beta.2：保存这一场台风的路径小图 → 返回相对 saves/ 的路径（失败返回 ""）。
func _save_storm_path_image(view: PathLayer) -> String:
	var idx: int = Game.records.size() + 1
	var rel := "path_img/%d_%02d.png" % [Game._session_saved_at, idx]
	var abs_path: String = Game.save_path_absolute().get_base_dir().path_join(rel)
	var ok: bool = StormPathImageClass.save_png(view.points, view.intensities, view.phases, abs_path)
	if not ok:
		push_warning("[path image] 保存失败：%s" % abs_path)
		return ""
	return rel


## 自动模式：冷却一过就自动投放下一场（由每日结算驱动，不占用游戏运行期）
func _maybe_auto_deploy() -> void:
	if auto_mode and not season_over and not paused and can_deploy_now():
		try_deploy()


# ============================ 海温反馈 ============================
# 冷却现在由 OceanField.update_cooling() 连续推进（参照工程「海区.json」的算法），
# 每 tick 调一次。这里不再保留「跨越格子时降一次温」的旧实现，避免双重降温。


# ============================ 登陆 ============================

## 把名称/峰值注入显示层（名称颜色按历史峰值取色）
func _refresh_view_meta(view: PathLayer, storm: Storm) -> void:
	if view == null:
		return
	var display := storm.name_label() if storm.name_committed else storm.number_text()
	view.set_storm_meta(display, storm.peak_wind_kt, storm.name_committed)


func _on_landfall(storm: Storm) -> void:
	# ⚠ 双保险：变性中/变性后**一律不判登陆**（含变性刚完成那一刻，不能补触发）
	if int(storm.phase) != int(Storm.Phase.TROPICAL):
		return
	# 用户 2026-10-31：登陆特效/音效的**最低档是 TD（热带低压）**，L/扰动 不播
	# （之前按"只要有音效就放"实现得太早，低档扰动登陆也会炸个特效）
	# ⚠ 用户 2026-11-06：TD（22~33 kt）登陆**要有视觉特效**（无音效）。
	#   内部 category 对 22~30 kt 仍算扰动，用 category 判会漏 → 直接按风速 ≥22 kt 判。
	if storm.wind_kt >= 22.0:
		var view := _view_of(storm)
		view.spawn_landfall_effect(storm.actual_world_position(), storm.wind_kt)
		view.spawn_landfall_text(storm.actual_world_position(), storm.wind_kt, storm.peak_wind_kt, storm.central_pressure)
		if storm.wind_kt >= 170.0:
			super_landfall.emit()
		_play_landfall_sfx(storm)
	notice.emit("%s 登陆！" % storm.number_text())
	state_changed.emit()


## 建立 6 个音效播放器（TS + C1..C5）。切换音效预设时调用 rebuild_sfx()。
func _setup_sfx() -> void:
	for player in _sfx_players:
		player.queue_free()
	_sfx_players.clear()
	for kind in _event_players.keys():
		(_event_players[kind] as AudioStreamPlayer).queue_free()
	_event_players.clear()
	for kind in _bg_players.keys():
		(_bg_players[kind] as AudioStreamPlayer).queue_free()
	_bg_players.clear()
	# 事件音效：从方案包的 mainicon.sound.* 取（没有就静音，不报错）
	for kind in EVENT_SFX_KINDS:
		var ep := AudioStreamPlayer.new()
		ep.bus = GameSettings.BUS_SFX
		add_child(ep)
		ep.stream = ResourcePacksClass.audio(GameSettings.icon_pack, event_sound_id(kind))
		_event_players[kind] = ep
	# 登陆音效：landfall.sound.{ts,c1..c5}
	for i in LANDFALL_FILES.size():
		var player := AudioStreamPlayer.new()
		player.bus = GameSettings.BUS_SFX
		player.volume_db = 0.0
		add_child(player)
		_sfx_players.append(player)
		player.stream = ResourcePacksClass.audio(GameSettings.icon_pack, GameSettings.landfall_sound_id(i))
	# 背景循环音效：**方案包里所有 mainicon.bgs.* 都建一个循环播放器**，
	# 播哪个由「当前图标 ID 的 effect.bgs 声明」决定（用户 2026-11-08）。
	# 这样音效跟图标走：EX/ST 图标没有 bgs 声明 → 自动静音，不需要 phase 判断。
	for obj_id in ResourcePacksClass.objects(GameSettings.icon_pack).keys():
		var bgs_id := str(obj_id)
		if not bgs_id.begins_with("mainicon.bgs."):
			continue
		var bp := AudioStreamPlayer.new()
		bp.bus = GameSettings.BUS_SFX
		add_child(bp)
		var st := ResourcePacksClass.audio(GameSettings.icon_pack, bgs_id)
		if st is AudioStreamOggVorbis:
			(st as AudioStreamOggVorbis).loop = true
		bp.stream = st
		_bg_players[bgs_id] = bp


## 切换到方案包后重建播放器。由 GameSettings.changed 信号触发。
func rebuild_sfx() -> void:
	_setup_sfx()


## 最佳路径记录开关：跟随玩家设置（用户 2026-11-10：风季模式不再强制开启）。
## 「勾选后开始记录此后新诞生的台风」——已经跑着的那个不补记，
## 因为 begin_track 只在 _start_storm 里调。
func _sync_best_track_state() -> void:
	best_track.recording = GameSettings.best_track_enabled
	# 导出格式跟着设置走（中途切格式不清空已有轨迹：采样与格式无关，一年只写一次文件）
	best_track.format_id = GameSettings.best_track_format

## 方案包变了才重建音效播放器 —— 「模拟设置」页里改个海温也会触发 changed，
## 不该因此把播放器推倒重来。
var _pack_last := ""

func _on_settings_changed() -> void:
	_sync_best_track_state()
	if GameSettings.icon_pack != _pack_last:
		_pack_last = GameSettings.icon_pack
		rebuild_sfx()


## 按强度选音效。参考「台风//登陆」的分支是：
##   类型 0 → ts，类型 1 → c1，类型 2 → c2 … 类型 5 → c5；类型 < 0 不播。
## 本工程的音效数组下标就是：0 = TS.wav，1..5 = c1..c5 —— 正好等于「类型」。
## 所以这里返回的就是类型本身，小于 0 表示不放。
static func Storm_category_index(kt: float) -> int:
	var cat := Const.category_from_wind(kt)
	return cat if cat >= 0 else -1


func _play_landfall_sfx(storm: Storm) -> void:
	# 用户 2026-10-31：登陆音效要和**登陆特效动画同时**开始（就在 _on_landfall 里紧接着
	# spawn_landfall_effect 调用，同一 tick）。
	# 用户 2026-11-07：**TD（热带低压）登陆必须静音**，不允许 fallback 到 TS 音效。
	# 素材里没有 landfall.sound.d → 就是没有，直接不播（视觉特效照旧）。
	var idx := Storm_category_index(storm.wind_kt)
	if idx < 0:
		return
	idx = clampi(idx, 0, LANDFALL_FILES.size() - 1)
	var player := _sfx_players[idx]
	if player.stream != null:
		player.play()
	# 没有素材 → 静音（不打扰玩家）


# ============================ 风季模式 ============================

## 时钟走完整年时触发（12月31日 → 下一年）。风季模式就靠这一拍结算。
func _on_year_completed() -> void:
	# 最佳路径：这一年结束就把这一年的台风写盘（跨年台风会延后，见 BestTrack.gd）
	# ⚠ 1.2.0：游戏内 UI 不提供路径选择（用户 2026-10-30 决定删掉），
	#   目录来自 `config/simulation.cfg` 的 `[export] best_track_dir`（空 = 游戏根 BestTrack/）。
	best_track.flush_year(Const.EXPORT_BEST_TRACK_DIR)
	# 新年开始：本年完成场数清零（侧栏「本年完成 N 场」）
	_year_finished = 0
	if season_mode:
		_end_season()


## 最佳路径记录器发来的提示（目录不可写时回退默认目录等）→ 转成游戏内 notice
func _on_best_track_notice(message: String) -> void:
	notice.emit("[最佳路径] " + message)


## 保底检查：用「已过去的天数」判断，避免任何情况下漏掉结算。
func _check_season_end() -> void:
	if not season_mode or season_over:
		return
	if _elapsed_season_days() >= float(Const.days_in_year(SimClock.year)):
		_end_season()


func _end_season() -> void:
	if season_over:
		return
	season_over = true
	paused = true
	SimClock.clamp_at_year_end = true
	SimClock.pause()
	SimClock.idle_boost = false
	season_finished.emit()


## 本季已经过去多少天（用 SimClock.total_days 累计量；改日期不影响）
func _elapsed_season_days() -> float:
	return float(SimClock.total_days - _season_start_total_day)


func season_progress_text() -> String:
	if not season_mode:
		return "无限"
	# 1.3.1：公历大小月/闰年 → 风季固定从 1月1日 起，直接报当前月份
	return "第 %d / %d 月" % [clampi(SimClock.month, 1, Const.SEASON_MONTHS), Const.SEASON_MONTHS]


func season_progress_ratio() -> float:
	if not season_mode:
		return 0.0
	return clampf(_elapsed_season_days() / float(Const.days_in_year(SimClock.year)), 0.0, 1.0)


# ============================ 操作 ============================

## 暂停 / 继续时间轴。
## 「暂停」只停表，不重置日期——之前这里用了会 reset 的 start()，
## 导致每次「继续」都跳回 1月1日，表现就是「日期不增加」。
func toggle_pause() -> void:
	paused = not paused
	for v in storm_views.values():
		if v != null and is_instance_valid(v):
			(v as PathLayer).set_frozen(paused)
	if paused:
		SimClock.pause()
	else:
		SimClock.resume()
		# 恢复模拟：立刻把暂停期间排队的投放放出来
		_flush_pending_deploys()
	state_changed.emit()


## 暂停时点「投放台风」：入队（风季模式不排队，返回 false）
func queue_deploy(waypoints: PackedVector2Array) -> bool:
	if season_mode or waypoints.size() < 2:
		return false
	pending_deploys.append(_sanitize_waypoints(waypoints))
	notice.emit("已加入待投放（%d 条路径），恢复模拟后生效" % pending_deploys.size())
	state_changed.emit()
	return true


func pending_deploy_count() -> int:
	return pending_deploys.size()


## 把队列里的投放按顺序执行；受容量/冷却限制，执行不了的留在队列里
func _flush_pending_deploys() -> void:
	if paused or season_mode or pending_deploys.is_empty():
		return
	while not pending_deploys.is_empty() and can_deploy_now():
		var pts: PackedVector2Array = pending_deploys[0]
		if pts.size() < 2:
			pending_deploys.pop_front()
			continue
		if not _deploy_waypoints_now(pts):
			break
		pending_deploys.pop_front()
		notice.emit("待投放已生效（剩余 %d 条）" % pending_deploys.size())
	state_changed.emit()


## 「停止模拟」：消除**选中的那一场**台风，且不消耗编号、名称与 ACE。
## 与 _finish_storm()（正常结束、会计入战报与 ACE）的区别就在这里。
## ⑤A-1 多台风：带参数；不传则停选中的那场。多台下**不回退编号/名称游标**
##（否则可能撞到另一场正在用的编号/名字；只有"全场只剩它一场"时才保留旧行为）。
func cancel_storm(storm: Storm = null) -> void:
	if storm == null:
		storm = focus_storm()
	if storm == null or not storms.has(storm):
		return
	_dissolving.erase(storm)             # 点「停止模拟」立即移除，不走渐隐
	var was_only := storms.size() <= 1
	# 只有单场时才回退游标：这次不消耗编号 / 名称（多台下回退会撞号，用户 2026-11-22 定）
	if was_only:
		if storm.storm_number > 0:
			# 研究 26：编号是从领号时的洋区（id_basin）游标领的 → 回退也要回退那个洋区的游标
			Game.storm_cursors[storm.id_basin] = storm.storm_number
		if storm.name_committed:
			Game.rollback_storm_name()
	# 1.3 ④：点「停止模拟」也**保留半截路径**（路径一定保留、不自动清空），
	# 只把 completed 标成 false（这场没有计入编号/名称/ACE）。
	var view: PathLayer = storm_views.get(storm, null)
	if view != null and is_instance_valid(view):
		path.absorb_view(view, _track_meta(storm, null, false))
	storm_views.erase(storm)
	_sfx_state.erase(storm.get_instance_id())
	best_track.discard_track(storm)     # 停止的台风不进最佳路径数据集（也不留悬挂记录）
	storms.erase(storm)
	if selected_storm == storm:
		selected_storm = storms[0] if not storms.is_empty() else null
	if storms.is_empty():
		_stop_background_sfx()
	# 单台模式：台风结束（含点「停止模拟」移除）才开始冷却；多台模式投放时已起算
	if not Game.multi_mode:
		_schedule_deploy_cooldown()
	# 2026-11-29：停止模拟也把「本局已完成」的 ACE 记录立即落盘（被停止的这场仍不计入）
	Game.persist_session_progress()
	notice.emit("已停止 %s（不计入编号 / 名称 / ACE）" % storm.number_text())
	state_changed.emit()


## 「停止模拟」：只消除选中的那场台风（不计编号/名称/ACE），
## **不暂停时间轴**——它和「暂停时间轴」是两件事。
func stop_simulation() -> void:
	cancel_storm(focus_storm())
	state_changed.emit()


## 「全部停止」：把当前所有活跃台风都按「停止模拟」处理（⑤A-1 多台模式新增）
func stop_all_storms() -> void:
	if storms.is_empty():
		return
	for s in storms.duplicate():
		cancel_storm(s)
	state_changed.emit()


## 调整游戏内日期（右侧控制栏的「调整日期」）
func set_date(month: int, day: int) -> void:
	SimClock.set_date(month, day)
	state_changed.emit()


func can_deploy() -> bool:
	return storms.size() < Game.max_active_storms() and not season_over


func cycle_wind_unit() -> void:
	wind_unit_index = (wind_unit_index + 1) % WIND_UNITS.size()
	state_changed.emit()


func wind_unit() -> String:
	return WIND_UNITS[wind_unit_index]


# ============================ 给 UI 用的文本 ============================

func status_title() -> String:
	if season_over:
		return "风季结束"
	if paused:
		return "已暂停"
	var n := storms.size()
	if n == 0:
		return "待投放"
	var s := focus_storm()
	if n > 1:
		return "%d 场台风 · 选中 %s" % [n, s.number_text()]
	return "%s  %s" % [s.number_text(), s.name_label()]


## 侧栏「模拟状态」区（2026-11-22 新增）。
## 和 status_lines() 分开：状态 / 日期 / 流速 / 时长 / 场次 / ACE / 海温在这里，
## status_lines() 只留「台风参数」（选中那场）。
func status_state_lines() -> PackedStringArray:
	var out := PackedStringArray()
	out.append("模式：%s" % Game.mode_label())
	out.append("主种子：%d" % master_seed)
	out.append("日期：%s" % SimClock.date_text())
	out.append("流速：%s（%.1f 秒/天）" % [
		"空闲加速" if SimClock.is_idle_speed() else "正常", SimClock.seconds_per_day()])
	var state := "运行中"
	if season_over:
		state = "风季结束"
	elif paused:
		state = "已暂停"
	if GameSettings.pause_timeline:
		state += " · 固定季节 %d 月" % clampi(GameSettings.season_fixed_month, 1, 12)
	out.append("状态：%s" % state)
	out.append("运行时长：%d 模拟日（第 %d 年）" % [SimClock.total_days, SimClock.year])
	out.append("台风：本年完成 %d 场 · 进行中 %d 场（上限 %d）" % [
		_year_finished, storms.size(), Game.max_active_storms()])
	out.append("ACE：%.2f（本局）" % Game.total_ace)
	out.append("风季：%s" % (("风季 · " + season_progress_text()) if season_mode else "非风季（无限）"))
	out.append("海温：1° 环境场月采样 · 全局偏移 %+.1f℃" % GameSettings.mean_sst)
	if _show_cooldown() and storms.is_empty() and not season_over:
		var cool_text := "还需 %.1f 天" % days_until_deploy() if on_deploy_cooldown() else "✓ 可投放"
		out.append("投放冷却：%s" % cool_text)
	# 暂停期间排队投放（③）
	if not pending_deploys.is_empty():
		out.append("待投放：%d 条路径（恢复模拟后生效）" % pending_deploys.size())
	return out


## 台风参数（选中那场）。没有活跃台风时返回空数组（侧栏显示占位文字）。
func status_lines() -> PackedStringArray:
	var s := focus_storm()
	if s == null:
		return PackedStringArray()
	var out := PackedStringArray()
	out.append("── 选中台风 ──")
	out.append("编号：%s" % s.number_text())
	out.append("名称：%s" % s.name_label())        # 未命名时这里是空的
	out.append("中心：%s" % s.latlon_text())
	# F7：藤原可视化开启时，列出选中台风与其它台风的作用关系
	if show_fujiwhara and s == focus_storm():
		var any := false
		var nearest_d := 1e20
		var nearest_range := 0.0
		for other in storms:
			if other == s:
				continue
			var geo: Dictionary = _pair_geometry(s, other)
			var d_km: float = float(geo["d_km"])
			var rf_sum: float = float(geo["r_f_a"]) + float(geo["r_f_b"])
			var d_moist: float = float(geo["d_moist"])
			if d_km < nearest_d:
				nearest_d = d_km
				nearest_range = rf_sum
			if d_km <= rf_sum:
				any = true
				out.append("藤原：受 %s 影响（距离 %.0f km / 影响半径 %.0f+%.0f km / 抢水汽阈值 %.0f km）" % [
					other.number_text(), d_km, float(geo["r_f_a"]), float(geo["r_f_b"]), d_moist])
		if not any:
			out.append("藤原：无（最近 %.0f km / 影响半径和 %.0f km）" % [nearest_d, nearest_range])
	out.append("强度：%s" % s.wind_text(wind_unit()))
	out.append("类别：%s" % s.category_text())
	out.append("气压：%d hPa" % int(roundf(s.central_pressure)))
	# 参考里没有「海温决定的强度上限」，所以这里也不显示「上限」了
	# （没有再夹任何上限，台风可以一路涨上去）
	out.append("海温：%.1f ℃    风切：%.1f" % [s.sst_here, s.shear_display])
	out.append("环流组织度：%s %s    暖心：%s    眼径：%s" % [
		s.organize_text(), s.organize_trend_text(), s.warm_core_text(), s.eye_diameter_text()])
	var diag_sum := intensity_summary_text(s)
	if diag_sum != "":
		out.append("倾向：" + diag_sum)
	out.append("巅峰：%d kt    ACE：%.2f" % [int(roundf(s.peak_wind_kt)), s.ace])
	out.append("路径：%d / %d 段" % [s.segment, s.waypoints.size() - 1])
	# 多台「半自动路径」状态（2026-11-29 B 模型 / 研究员参数）
	if s.merge_state != Storm.MergeState.NONE:
		match s.merge_outcome:
			Storm.MergeOutcome.ENHANCE:
				out.append("状态：藤原合并影响中（一方可能增强）")
			Storm.MergeOutcome.WEAKEN_BOTH:
				out.append("状态：藤原合并影响中（强度减弱）")
			Storm.MergeOutcome.COLLAPSE:
				out.append("状态：藤原合并影响中（两败俱伤）")
			_:
				out.append("状态：藤原合并影响中")
	else:
		var off_km := s.drift_offset.length() * Const.WORLD_PX_TO_KM
		if s.drift_mode == Storm.DriftMode.DRIFTING:
			out.append("偏离：藤原干扰中（偏移 %.0f km）" % off_km)
		elif off_km >= 1.0:
			var warn := " · 预报失效" if s.drift_offset.length() > Const.FORECAST_INVALID_PX else ""
			out.append("偏离：预报偏差 %.0f km%s" % [off_km, warn])
	match s.phase:
		Storm.Phase.TRANSITIONING:
			out.append("状态：变性中 %.0f%%" % (s.transition_progress() * 100.0))
		Storm.Phase.EXTRATROPICAL:
			out.append("状态：温带气旋（路径已变白虚线）")
		Storm.Phase.SUBTROPICAL:
			out.append("状态：副热带气旋 ST（路径已变白虚线）")
		_:
			if s.landfall:
				out.append("状态：已登陆")
	return out


## 冷却只在风季模式生效。非风季模式不显示、也不需要等。
func _show_cooldown() -> bool:
	return season_mode


## F3+C 调试模式的输出：把所有关键数值摊开，方便定位「日期不动」这类问题。
func debug_text() -> String:
	var out := PackedStringArray()
	out.append("===== 调试 (F3+C) =====")
	out.append("日历：%s   年内第 %.0f 天   running=%s" % [
		SimClock.date_text(), SimClock.sim_days(), SimClock.running])
	out.append("速度：%.1f 秒/天（%s）   日累加器=%.4f 天   子步债务=%.4f 天" % [
		SimClock.seconds_per_day(),
		"空闲加速" if SimClock.idle_boost else "正常",
		SimClock._day_accumulator, _sim_time_debt_days])
	out.append("风季：%s  已过 %.0f 天  上限 %d 天  结束=%s  停在年末=%s" % [
		"开" if season_mode else "关",
		_elapsed_season_days(),
		Const.days_in_year(SimClock.year),
		season_over, SimClock.clamp_at_year_end])
	out.append("模式：%s   暂停=%s" % [Game.mode_label(), paused])
	out.append("")
	out.append("-- 编号与计数 --")
	out.append("胚胎游标=%s  风暴游标=%s  名称游标=%d  台风总计数=%d" % [
		str(Game.depression_cursors), str(Game.storm_cursors), Game.name_cursor, Game.storm_total])
	out.append("本局场次=%d  本局总ACE=%.2f" % [Game.records.size(), Game.total_ace])
	out.append("冷却：剩余 %.1f 天（可投累计日=%.1f）  显示冷却=%s" % [
		days_until_deploy(), next_deploy_day, _show_cooldown()])
	out.append("活跃台风=%d / 上限 %d   选中=%s" % [
		storms.size(), Game.max_active_storms(),
		(focus_storm().number_text() if focus_storm() != null else "无")])
	if storms.size() > 1:
		var labels := PackedStringArray()
		for st in storms:
			labels.append(st.number_text())
		out.append("全部活跃：%s" % " ".join(labels))

	var s := focus_storm()
	out.append("")
	if s == null:
		out.append("-- 当前台风：无 --")
		out.append("可投放=%s  待用路径点=%d" % [can_deploy_now(), _pending_manual_waypoints.size()])
	else:
		out.append("-- 当前台风（选中）--")
		out.append("编号=%s  名称=%s  已命名=%s" % [s.number_text(), s.name_label(), s.name_committed])
		out.append("Kt=%.2f  气压=%.1f  类型=%d(%s)" % [
			s.wind_kt, s.central_pressure, s.category, s.category_text()])
		out.append("海温=%.2f  风切=%.1f（内部刻度 %.0f）  纬度=%.2f  半球=%s" % [
			s.sst_here, s.shear_display, s.shear, s.latitude,
			"N" if s.northern else "S"])
		out.append("环流组织度=%.1f%%（dr/dt=%+.2f/天，开关=%s）  暖心=%s  眼径=%s" % [
			s.organize * 100.0, s.organize_rate_per_day, str(Const.ORGANIZE_ENABLED),
			s.warm_core_text(), s.eye_diameter_text()])
		out.append("眼壁置换=%s  已进行 %.2f 天  本次目标跌 %.0f kt  累计 %d 次  下次还需 %.2f 天" % [
			s.erc_text(), s.erc_days, s.erc_dip_kt, s.erc_count, s.erc_wait_days])
		out.append("MPI(B′软限)=%.0f kt  当前自限倍数=1/%.2f" % [
			Const.mpi_for_sst(s.sst_here), 1.0 + s.wind_kt / Const.mpi_for_sst(s.sst_here)])
		out.append("段=%d/%d  段内进度=%.3f  登陆=%s  变性=%s" % [
			s.segment, s.waypoints.size() - 1, s.segment_progress, s.landfall, s.category_text()])
		out.append("ACE=%.2f  巅峰=%.1f  最低气压=%.0f" % [s.ace, s.peak_wind_kt, s.min_pressure])
	out.append("======================")
	return "\n".join(out)


# ============================ 局中快照（1.3.1-beta.3 stage1） ============================
## 显式 DTO；不直接序列化 Storm 对象。所有 64 位 seed/state 用十进制字符串。
## 引用关系（merge_partner/survivor、pair key、dissolving、best_track storm_id）都用 storm 数组 index。


func _packed_vec_to_json(a: PackedVector2Array) -> Array:
	var out: Array = []
	for p in a:
		out.append([float(p.x), float(p.y)])
	return out


func _packed_float_to_json(a: PackedFloat32Array) -> Array:
	var out: Array = []
	for v in a:
		out.append(float(v))
	return out


func _packed_int_to_json(a: PackedInt32Array) -> Array:
	var out: Array = []
	for v in a:
		out.append(int(v))
	return out


func _json_vecs_ok(v: Variant, min_len: int = 0) -> bool:
	if typeof(v) != TYPE_ARRAY or (v as Array).size() < min_len:
		return false
	for p in (v as Array):
		if typeof(p) != TYPE_ARRAY or (p as Array).size() != 2:
			return false
		if typeof(p[0]) != TYPE_INT and typeof(p[0]) != TYPE_FLOAT:
			return false
		if typeof(p[1]) != TYPE_INT and typeof(p[1]) != TYPE_FLOAT:
			return false
		if not is_finite(float(p[0])) or not is_finite(float(p[1])):
			return false
	return true


func _json_to_vecs(v: Variant) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in (v as Array):
		out.append(Vector2(float(p[0]), float(p[1])))
	return out


func _json_floats_ok(v: Variant, expected_len: int = -1) -> bool:
	if typeof(v) != TYPE_ARRAY:
		return false
	if expected_len >= 0 and (v as Array).size() != expected_len:
		return false
	for x in (v as Array):
		if typeof(x) != TYPE_INT and typeof(x) != TYPE_FLOAT:
			return false
		if not is_finite(float(x)):
			return false
	return true


func _json_to_floats(v: Variant) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize((v as Array).size())
	for i in (v as Array).size():
		out[i] = float(v[i])
	return out


func _json_to_ints(v: Variant) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize((v as Array).size())
	for i in (v as Array).size():
		out[i] = int(v[i])
	return out


func create_snapshot() -> Dictionary:
	var idx_by_id: Dictionary = {}
	for i in storms.size():
		idx_by_id[storms[i].get_instance_id()] = i
	var storm_data: Array = []
	var trails: Array = []
	for s in storms:
		storm_data.append(s.to_state_dict(idx_by_id))
		var v = storm_views.get(s, null)
		if v != null and is_instance_valid(v):
			trails.append({
				"points": _packed_vec_to_json(v.points),
				"intensities": _packed_float_to_json(v.intensities),
				"phases": _packed_int_to_json(v.phases),
			})
		else:
			trails.append(null)
	var pair_approach: Array = []
	for key in _pair_approach.keys():
		var ids := str(key).split("_")
		if ids.size() != 2:
			continue
		var ia := int(idx_by_id.get(int(ids[0]), -1))
		var ib := int(idx_by_id.get(int(ids[1]), -1))
		if ia < 0 or ib < 0:
			continue
		var cap: Dictionary = _pair_approach[key]
		pair_approach.append({
			"a": ia, "b": ib, "hours": float(cap.get("hours", 0.0)),
			"last_d": float(cap.get("last_d", 1e20)), "rolled": bool(cap.get("rolled", false)),
		})
	var pair_cd: Array = []
	for key in _pair_eject_cd.keys():
		var ids2 := str(key).split("_")
		if ids2.size() != 2:
			continue
		var ia2 := int(idx_by_id.get(int(ids2[0]), -1))
		var ib2 := int(idx_by_id.get(int(ids2[1]), -1))
		if ia2 < 0 or ib2 < 0:
			continue
		pair_cd.append({"a": ia2, "b": ib2, "cd": float(_pair_eject_cd[key])})
	var dissolving: Array = []
	for st_key in _dissolving.keys():
		var di := int(idx_by_id.get((st_key as Storm).get_instance_id(), -1))
		if di >= 0:
			dissolving.append({"idx": di, "t": float(_dissolving[st_key])})
	var pending: Array = []
	for p in pending_deploys:
		pending.append(_packed_vec_to_json(p))
	var sel_idx := -1
	if selected_storm != null:
		sel_idx = int(idx_by_id.get(selected_storm.get_instance_id(), -1))
	var recs: Array = []
	for rec in Game.records:
		recs.append(rec.to_dict())
	var sess_start: Dictionary = _session_start.duplicate(true)
	if sess_start.has("seed"):
		sess_start["seed"] = str(sess_start["seed"])
	var env_state: Dictionary = EnvField.get_noise_state()
	return {
		"format": "typhoon-snapshot",
		"format_version": SNAPSHOT_FORMAT_VERSION,
		"rules_version": Const.RULES_VERSION,
		"saved_at": int(Time.get_unix_time_from_system()),
		"master_seed": str(master_seed),
		"streams": streams.to_dict(),
		"clock": {
			"month": SimClock.month, "day": SimClock.day, "year": SimClock.year,
			"total_days": SimClock.total_days, "day_accumulator": SimClock._day_accumulator,
			"idle_boost": SimClock.idle_boost, "clamp_at_year_end": SimClock.clamp_at_year_end,
		},
		"flags": {
			"multi_mode": Game.multi_mode, "auto_mode": auto_mode, "season_mode": season_mode,
			"season_over": season_over, "year_finished": _year_finished,
		},
		"settings": {
			"mean_sst": float(GameSettings.mean_sst), "pause_timeline": bool(GameSettings.pause_timeline),
			"season_fixed_month": int(GameSettings.season_fixed_month),
			"start_month": int(GameSettings.start_month), "start_day": int(GameSettings.start_day),
		},
		"session_start": sess_start,
		"environment": env_state,
		"ocean": {
			"sst": _packed_float_to_json(field.sst),
			"sst_base": _packed_float_to_json(field.sst_base),
			"dwell_days": _packed_float_to_json(field.dwell_days),
			"pressure": _packed_float_to_json(field.pressure),
			"apply_accum_days": float(field._apply_accum_days),
		},
		"game": {
			"records": recs, "total_ace": float(Game.total_ace), "storm_total": Game.storm_total,
			"name_cursor": Game.name_cursor,
			"storm_cursors": Game.storm_cursors.duplicate(true),
			"depression_cursors": Game.depression_cursors.duplicate(true),
			"session_saved_at": Game._session_saved_at,
			"session_active": Game.session_active, "category": Game.save_category(),
		},
		"sim": {
			"next_deploy_day": float(next_deploy_day),
			"pending_deploys": pending,
			"pair_approach": pair_approach,
			"pair_eject_cd": pair_cd,
			"dissolving": dissolving,
			"selected_idx": sel_idx,
			"sim_time_debt_days": float(_sim_time_debt_days),
			"sim_substeps_total": _sim_substeps_total,
			"season_start_total_day": _season_start_total_day,
		},
		"storms": storm_data,
		"display_trails": trails,
		"best_track": best_track.to_snapshot_dict(idx_by_id),
	}


static func validate_snapshot(d: Variant) -> Dictionary:
	if typeof(d) != TYPE_DICTIONARY:
		return {"ok": false, "error": "快照根节点不是 object"}
	var x: Dictionary = d
	if str(x.get("format", "")) != "typhoon-snapshot":
		return {"ok": false, "error": "不是 typhoon-snapshot"}
	var snap_fv := int(x.get("format_version", 0))
	if not SNAPSHOT_SUPPORTED_VERSIONS.has(snap_fv):
		return {"ok": false, "error": "不支持的快照 format_version：%s（支持 1、2）" % str(x.get("format_version", ""))}
	if str(x.get("rules_version", "")) != Const.RULES_VERSION:
		return {"ok": false, "error": "规则版本不匹配（快照 %s / 当前 %s）——拒绝加载" % [
			str(x.get("rules_version", "")), Const.RULES_VERSION]}
	for k in ["master_seed", "streams", "clock", "flags", "settings", "environment", "ocean",
			"game", "sim", "storms", "best_track", "session_start"]:
		if not x.has(k):
			return {"ok": false, "error": "快照缺少字段：" + k}
	if typeof(x["storms"]) != TYPE_ARRAY or typeof(x["streams"]) != TYPE_DICTIONARY \
			or typeof(x["environment"]) != TYPE_DICTIONARY or typeof(x["ocean"]) != TYPE_DICTIONARY \
			or typeof(x["game"]) != TYPE_DICTIONARY or typeof(x["sim"]) != TYPE_DICTIONARY \
			or typeof(x["best_track"]) != TYPE_DICTIONARY or typeof(x["session_start"]) != TYPE_DICTIONARY:
		return {"ok": false, "error": "快照字段类型不对"}
	if SeedStreams.text_to_seed(x.get("master_seed", ""), -1) < 0:
		return {"ok": false, "error": "快照 master_seed 非法"}
	return {"ok": true, "error": ""}


## 读档：**全部解析/校验通过后才提交到当前 sim**；任何失败当前局保持原样。
static func _snapshot_valid_bool(d: Variant) -> bool:
	return bool(validate_snapshot(d).get("ok", false))


## 固定单槽 `saves/snapshot.json` 的保存/读取（原子写；读主档失败会尝试 .bak 并带 warning）。
func save_snapshot_file(path: String) -> Dictionary:
	var d := create_snapshot()
	var w := AtomicJsonClass.write_json(path, d, Callable(load("res://scripts/TyphoonSim.gd"), "_snapshot_valid_bool"))
	if not bool(w.get("ok", false)):
		return {"ok": false, "error": "快照写入失败：" + str(w.get("error", ""))}
	return {"ok": true, "error": ""}


static func read_snapshot_file(path: String) -> Dictionary:
	var r := AtomicJsonClass.read_json(path, Callable(load("res://scripts/TyphoonSim.gd"), "_snapshot_valid_bool"))
	return r


func apply_snapshot(d: Variant) -> Dictionary:
	var v := validate_snapshot(d)
	if not bool(v.get("ok", false)):
		return v
	var x: Dictionary = d
	var new_streams := SeedStreams.new()
	if not new_streams.from_dict(x["streams"]):
		return {"ok": false, "error": "streams 校验失败"}
	var new_seed := SeedStreams.text_to_seed(x["master_seed"], -1)
	if new_seed < 0:
		return {"ok": false, "error": "master_seed 非法"}

	# --- storms：先建临时对象，全部成功才提交 ---
	var storm_arr: Array = x["storms"]
	var new_storms: Array[Storm] = []
	for i in storm_arr.size():
		if typeof(storm_arr[i]) != TYPE_DICTIONARY:
			return {"ok": false, "error": "storms[%d] 不是 object" % i}
		var sd: Dictionary = storm_arr[i]
		var st := Storm.new(PackedVector2Array([Vector2.ZERO, Vector2.ONE]), 90, 1)
		if not st.from_state_dict(sd):
			return {"ok": false, "error": "storms[%d] 字段缺失/类型错误" % i}
		var mp := int(sd.get("merge_partner_idx", -1))
		var ms := int(sd.get("merge_survivor_idx", -1))
		if mp >= storm_arr.size() or ms >= storm_arr.size():
			return {"ok": false, "error": "storms[%d] merge 引用越界" % i}
		new_storms.append(st)
	for i in new_storms.size():
		var sd2: Dictionary = storm_arr[i]
		var mp2 := int(sd2.get("merge_partner_idx", -1))
		var ms2 := int(sd2.get("merge_survivor_idx", -1))
		new_storms[i].merge_partner = new_storms[mp2] if mp2 >= 0 else null
		new_storms[i].merge_survivor = new_storms[ms2] if ms2 >= 0 else null

	# --- environment ---
	var env_d: Dictionary = x["environment"]
	if not _json_floats_ok(env_d.get("noise", null)):
		return {"ok": false, "error": "environment.noise 不是数字数组"}
	if typeof(env_d.get("day_key", null)) != TYPE_INT and typeof(env_d.get("day_key", null)) != TYPE_FLOAT:
		return {"ok": false, "error": "environment.day_key 非数字"}
	var env_rng_test := RandomNumberGenerator.new()
	if not SeedStreams.rng_from_dict(env_rng_test, env_d.get("rng", {})):
		return {"ok": false, "error": "environment.rng 校验失败"}

	# --- ocean ---
	var oc: Dictionary = x["ocean"]
	for k in ["sst", "sst_base", "dwell_days", "pressure"]:
		if not _json_floats_ok(oc.get(k, null), Const.CELL_COUNT):
			return {"ok": false, "error": "ocean.%s 长度/类型不对" % k}
	if typeof(oc.get("apply_accum_days", null)) != TYPE_INT and typeof(oc.get("apply_accum_days", null)) != TYPE_FLOAT:
		return {"ok": false, "error": "ocean.apply_accum_days 非数字"}
	var new_sst := _json_to_floats(oc["sst"])
	var new_sst_base := _json_to_floats(oc["sst_base"])
	var new_dwell := _json_to_floats(oc["dwell_days"])
	var new_pressure := _json_to_floats(oc["pressure"])

	# --- clock / flags / settings ---
	var ck: Dictionary = x["clock"]
	for k in ["month", "day", "year", "total_days", "day_accumulator"]:
		if not ck.has(k) or (typeof(ck[k]) != TYPE_INT and typeof(ck[k]) != TYPE_FLOAT):
			return {"ok": false, "error": "clock.%s 缺失/类型错误" % k}
	var cm := int(ck["month"])
	if cm < 1 or cm > 12 or int(ck["day"]) < 1 or int(ck["day"]) > Const.days_in_month(cm, int(ck.get("year", 1))):
		return {"ok": false, "error": "clock 日期越界"}
	var fl: Dictionary = x["flags"]
	for k in ["multi_mode", "auto_mode", "season_mode", "season_over"]:
		if typeof(fl.get(k, null)) != TYPE_BOOL:
			return {"ok": false, "error": "flags.%s 必须是 bool" % k}
	var stng: Dictionary = x["settings"]
	if not (typeof(stng.get("mean_sst", null)) in [TYPE_INT, TYPE_FLOAT]) \
			or typeof(stng.get("pause_timeline", null)) != TYPE_BOOL \
			or not (typeof(stng.get("season_fixed_month", null)) in [TYPE_INT, TYPE_FLOAT]):
		return {"ok": false, "error": "settings 字段不对"}

	# --- game records/cursors ---
	var gd: Dictionary = x["game"]
	if typeof(gd.get("records", null)) != TYPE_ARRAY:
		return {"ok": false, "error": "game.records 不是数组"}
	var new_records: Array[Game.StormRecord] = []
	for rv in (gd.get("records", []) as Array):
		if typeof(rv) != TYPE_DICTIONARY:
			return {"ok": false, "error": "game.records 元素不是 object"}
		var rec := Game.StormRecord.new()
		rec.from_dict(rv as Dictionary)
		new_records.append(rec)
	if typeof(gd.get("storm_cursors", null)) != TYPE_DICTIONARY \
			or typeof(gd.get("depression_cursors", null)) != TYPE_DICTIONARY:
		return {"ok": false, "error": "game 游标不是对象"}
	for k in ["total_ace", "storm_total", "name_cursor", "session_saved_at"]:
		if not gd.has(k) or (typeof(gd[k]) != TYPE_INT and typeof(gd[k]) != TYPE_FLOAT):
			return {"ok": false, "error": "game.%s 缺失/非数字" % k}

	# --- sim references (用新风暴对象临时构建) ---
	var sm: Dictionary = x["sim"]
	if typeof(sm.get("pending_deploys", null)) != TYPE_ARRAY \
			or typeof(sm.get("pair_approach", null)) != TYPE_ARRAY \
			or typeof(sm.get("pair_eject_cd", null)) != TYPE_ARRAY \
			or typeof(sm.get("dissolving", null)) != TYPE_ARRAY:
		return {"ok": false, "error": "sim 引用列表类型不对"}
	var new_pending: Array[PackedVector2Array] = []
	for pv in (sm["pending_deploys"] as Array):
		if not _json_vecs_ok(pv, 2):
			return {"ok": false, "error": "sim.pending_deploys 路径非法"}
		new_pending.append(_json_to_vecs(pv))
	var new_pair_approach: Dictionary = {}
	for ev in (sm["pair_approach"] as Array):
		if typeof(ev) != TYPE_DICTIONARY:
			return {"ok": false, "error": "sim.pair_approach 元素非法"}
		var ea := int(ev.get("a", -1))
		var eb := int(ev.get("b", -1))
		if ea < 0 or eb < 0 or ea >= new_storms.size() or eb >= new_storms.size() or ea == eb:
			return {"ok": false, "error": "sim.pair_approach 风暴 index 越界"}
		new_pair_approach[_pair_key(new_storms[ea], new_storms[eb])] = {
			"hours": float(ev.get("hours", 0.0)), "last_d": float(ev.get("last_d", 1e20)),
			"rolled": bool(ev.get("rolled", false)),
		}
	var new_pair_cd: Dictionary = {}
	for ev2 in (sm["pair_eject_cd"] as Array):
		if typeof(ev2) != TYPE_DICTIONARY:
			return {"ok": false, "error": "sim.pair_eject_cd 元素非法"}
		var ea2 := int(ev2.get("a", -1))
		var eb2 := int(ev2.get("b", -1))
		if ea2 < 0 or eb2 < 0 or ea2 >= new_storms.size() or eb2 >= new_storms.size() or ea2 == eb2:
			return {"ok": false, "error": "sim.pair_eject_cd 风暴 index 越界"}
		new_pair_cd[_pair_key(new_storms[ea2], new_storms[eb2])] = float(ev2.get("cd", 0.0))
	var new_dissolving: Dictionary = {}
	for dv in (sm["dissolving"] as Array):
		if typeof(dv) != TYPE_DICTIONARY:
			return {"ok": false, "error": "sim.dissolving 元素非法"}
		var di := int(dv.get("idx", -1))
		if di < 0 or di >= new_storms.size():
			return {"ok": false, "error": "sim.dissolving 风暴 index 越界"}
		new_dissolving[new_storms[di]] = float(dv.get("t", 0.0))
	var sel_i := int(sm.get("selected_idx", -1))
	if sel_i >= new_storms.size():
		sel_i = -1
	var new_trails: Array = x.get("display_trails", []) if typeof(x.get("display_trails", [])) == TYPE_ARRAY else []
	for i in new_storms.size():
		if i < new_trails.size() and new_trails[i] != null:
			var tr: Variant = new_trails[i]
			if typeof(tr) != TYPE_DICTIONARY or not _json_vecs_ok(tr.get("points", null)) \
					or not _json_floats_ok(tr.get("intensities", null)) \
					or typeof(tr.get("phases", null)) != TYPE_ARRAY:
				return {"ok": false, "error": "display_trails[%d] 非法" % i}

	# --- best_track 校验（临时对象）---
	var test_bt := BestTrackRecorder.new()
	if not test_bt.from_snapshot_dict(x["best_track"], new_storms):
		return {"ok": false, "error": "best_track 字段非法"}
	var bt_format := str((x["best_track"] as Dictionary).get("format_id", test_bt.format_id))
	test_bt.format_id = bt_format

	# ======== 全部校验通过 → 提交 ========
	master_seed = new_seed
	streams = new_streams
	Game.master_seed = new_seed
	EnvField.bind_noise_rng(streams.env_noise_rng)
	if not EnvField.set_noise_state(env_d):
		return {"ok": false, "error": "environment 应用失败"}
	# settings（直接写字段，避免读档时反复落 settings.cfg；再发 changed 让 UI 同步）
	GameSettings.mean_sst = clampf(float(stng.get("mean_sst", 0.0)), -10.0, 70.0)
	GameSettings.pause_timeline = bool(stng.get("pause_timeline", false))
	GameSettings.season_fixed_month = clampi(int(stng.get("season_fixed_month", 1)), 1, 12)
	GameSettings.start_month = clampi(int(stng.get("start_month", 1)), 1, 12)
	GameSettings.start_day = clampi(int(stng.get("start_day", 1)), 1, Const.days_in_month(GameSettings.start_month, 1))
	GameSettings.master_seed_text = str(new_seed)
	GameSettings.changed.emit()
	# clock
	SimClock.month = cm
	SimClock.day = int(ck["day"])
	SimClock.year = int(ck.get("year", 1))
	SimClock.total_days = int(ck["total_days"])
	SimClock._day_accumulator = float(ck.get("day_accumulator", 0.0))
	SimClock.idle_boost = bool(ck.get("idle_boost", false))
	SimClock.clamp_at_year_end = bool(ck.get("clamp_at_year_end", false))
	SimClock.running = true
	# flags
	Game.multi_mode = bool(fl["multi_mode"])
	Game.auto_mode = bool(fl["auto_mode"])
	Game.season_mode = bool(fl["season_mode"])
	auto_mode = bool(fl["auto_mode"])
	season_mode = bool(fl["season_mode"])
	season_over = bool(fl["season_over"])
	_year_finished = int(fl.get("year_finished", 0))
	paused = false
	# game
	Game.records.clear()
	for rec2 in new_records:
		Game.records.append(rec2)
	Game.total_ace = float(gd["total_ace"])
	Game.storm_total = int(gd["storm_total"])
	Game.name_cursor = int(gd["name_cursor"])
	Game.storm_cursors = (gd["storm_cursors"] as Dictionary).duplicate(true)
	Game.depression_cursors = (gd["depression_cursors"] as Dictionary).duplicate(true)
	Game._session_saved_at = int(gd["session_saved_at"])
	Game.session_active = bool(gd.get("session_active", true))
	# sim scalar
	next_deploy_day = float(sm.get("next_deploy_day", 0.0))
	_season_start_total_day = int(sm.get("season_start_total_day", 0))
	_sim_time_debt_days = float(sm.get("sim_time_debt_days", 0.0))
	_sim_substeps_total = int(sm.get("sim_substeps_total", 0))
	_session_start = (x["session_start"] as Dictionary).duplicate(true)
	# ocean
	field.sst = new_sst
	field.sst_base = new_sst_base
	field.dwell_days = new_dwell
	field.pressure = new_pressure
	field._apply_accum_days = float(oc.get("apply_accum_days", 0.0))
	field.cooling_rates.fill(0.0)
	field.queue_redraw()
	# storms + views
	storms.clear()
	for st2 in new_storms:
		storms.append(st2)
	storm_views.clear()
	path.clear_track()
	_cool_touches.clear()
	_dissolving = new_dissolving
	_pair_approach = new_pair_approach
	_pair_eject_cd = new_pair_cd
	pending_deploys = new_pending
	selected_storm = new_storms[sel_i] if sel_i >= 0 else null
	_sfx_state.clear()
	for i in new_storms.size():
		var st3: Storm = new_storms[i]
		var view := path.create_storm_view()
		storm_views[st3] = view
		if i < new_trails.size() and new_trails[i] != null:
			var tr2: Dictionary = new_trails[i]
			if _json_vecs_ok(tr2["points"]):
				view.points = _json_to_vecs(tr2["points"])
			view.intensities = _json_to_floats(tr2["intensities"])
			view.phases = _json_to_ints(tr2["phases"])
		view.set_live_position(st3.actual_world_position(), st3.wind_kt,
			st3.display_phase() as int, st3.sst_here, st3.latitude, st3.subtype_st, st3.northern)
		_refresh_view_meta(view, st3)
		var sf := _sfx_of(st3)
		sf["prev_category"] = int(st3.category)
		sf["prev_kt"] = float(st3.wind_kt)
		sf["prev_display_phase"] = int(st3.display_phase())
		sf["disperse_fired"] = int(st3.display_phase()) == int(Storm.Phase.EXTRATROPICAL)
		sf["cat_hist"] = []
	# best track
	best_track.from_snapshot_dict(x["best_track"], storms)
	best_track.format_id = bt_format
	state_changed.emit()
	return {"ok": true, "error": ""}
