class_name Storm
extends RefCounted
const SeedStreams := preload("res://scripts/SeedStreams.gd")
## 一场台风的状态。
##
## 原 Scratch 把台风的变量全摊在「台风//台风中心」这个角色上，所以同时只能有一场台风。
## 新版要「等上一个结束才能投放下一个」，所以把一场台风封成一个对象，
## 引擎只管「当前活跃的 Storm」和「已结束的战报」。
##
## 这里不做任何碰撞/刚体物理——路径就是沿路径点做时间插值，
## 强度用原工程的数值积分公式演化。

# ------------------------- 身份 -------------------------
## 台风胚胎编号（90–99 独立循环），生成时分配，之后固定不变
var depression_number := 90
## 热带风暴编号（01–99 随洋区独立循环），达到热带风暴级时才分配，之后固定不变
var storm_number := 0
## 当前所在洋区（W/C/B/S/P）：**动态** — 每子步按当前位置由 TyphoonSim._sync_basin 更新；
## 供物理/统计等使用。跨区**不改编号**（ATCF 式，研究 26）。
var basin := "W"
## 1.3.1-beta.5 修复版（研究 26 / ATCF 式）：**领号时的洋区**。`number_text()` 的字母后缀永远用它：
##   · 出生时 = 投放点洋区（9X 胚胎号冻结，跨区也不变）；
##   · 增强为 TS 时在「当时所在洋区」领正式号，随后 id_basin = 当时 basin，终身不变（跨区不换号）。
## 快照 v2 保存；老快照（v1）没有 → 默认 = 当时的 storm.basin。
var id_basin := "W"

# ------------------------- 变性（热带气旋 → 温带气旋）-------------------------
## 变性阶段
enum Phase {
	TROPICAL,        ## 还是热带气旋
	TRANSITIONING,   ## 变性中（渐变过程）
	EXTRATROPICAL,   ## 已完全变性为温带气旋
	SUBTROPICAL,     ## 副热带气旋（稳定状态；加在末尾，旧的 0/1/2 不变）
}
var phase: Phase = Phase.TROPICAL
## 自动模式延伸路径时，路径点已经移出地图（用于终止）
var out_of_map := false
## 副热带显示标记：由 Phase.SUBTROPICAL 派生（兼容旧引用，不再单独存）
var subtype_st: bool:
	get: return phase == Phase.SUBTROPICAL
## 稳定态（SC/EC）每 6 模拟小时判定一次的计时器
var phase_eval_days := 0.0
## EC → TC 的判定次数（最多 2 次）
var ec_to_tc_attempts := 0
## 本场台风是否进入过副热带子状态（记录用，列表显示 ST）
var reached_st := false
## 变性中已经过了多少模拟天（用于渐变进度）
var transition_days := 0.0
## 本次变性目标时长（天）：随 B 缩短到 0.5~0.75
var transition_target_days := Const.EXTRATROPICAL_TRANSITION_DAYS
## 失败后的冷却（天），避免每 tick 反复摇概率
var transition_cooldown := 0.0
## 非锋面 ET / 冷心消散（失败但极端环境，仍按 EX 显示并快速消散）
var cold_core_dissipate := false
## ET burst 剩余展示天数（约 1/5 概率出现短时增强）
var et_burst_days := 0.0
## 变性方向（**可逆**，用户 2026-10-30 明确要求）：
##   false = 正在「热带 → 温带」；true = 正在「温带 → 热带」（回南、海温回升时）
var reverting := false
## 1.3.1-beta.3：进入 reverting 那一刻的正向变性进度 p0（0..1）。
## display_phase() 用它把回退期间的正向进度从 p0 线性降回 0（<50% 就恢复热带图标）。
var transition_revert_from := 0.0

## 兼容旧字段：是否已「完全」变性
var extratropical: bool:
	get: return phase == Phase.EXTRATROPICAL

# ------------------------- 眼壁置换循环（ERC）-------------------------
## 真实气象学里的眼壁置换：强台风外围生成第二圈眼墙 → 外眼墙收缩切断内眼墙水汽 →
## 内眼墙崩溃、强度**暂时下降** → 外眼墙接管成新眼墙 → **重新增强**，常超过原强度。
## 周期约 1~3 天，减弱阶段 6~24 小时，可反复发生。
enum Erc {
	NONE,        ## 没在置换
	FORMING,     ## 外眼墙生成中（强度停滞）
	COLLAPSE,    ## 内眼墙崩溃（强度下降）
	RECOVERY,    ## 新眼墙接管（快速重新增强）
}
var erc_phase: Erc = Erc.NONE
## 当前阶段已经过了多少模拟天
var erc_days := 0.0
## 距离下一次置换还差多少模拟天（倒计时，只在强度够的时候才走）
var erc_wait_days := 0.3
## 这次置换的目标跌幅（kt），在 COLLAPSE 阶段扣完
var erc_dip_kt := 0.0
## 这次置换是否**失败**（外眼墙没组织起来 → 核心结构崩溃）
var erc_failed := false
## 这一生经历过几次置换（战报/调试用）
var erc_count := 0
## 这一生失败过几次
var erc_fail_count := 0

## 眼壁置换阶段的中文名
func erc_text() -> String:
	var tail := "（已失败）" if erc_failed and erc_phase != Erc.NONE else ""
	match erc_phase:
		Erc.FORMING:  return "双眼壁（外眼墙生成）"
		Erc.COLLAPSE: return "双眼壁（内眼墙崩溃）" + tail
		Erc.RECOVERY: return ("双眼壁（结构崩溃后勉强恢复）" if erc_failed else "双眼壁（新眼墙接管）") + tail
	return "无"


## 暖心（只做显示，研究 21 §2.3）：wind_kt 分段基值 × phase 系数。
func warm_core_k() -> float:
	var base := Const.warm_core_k_base(wind_kt)
	match phase:
		Phase.TROPICAL: return base
		Phase.TRANSITIONING: return base * 0.7
		Phase.SUBTROPICAL: return base * 0.4
		_: return 0.0


func warm_core_text() -> String:
	if phase == Phase.EXTRATROPICAL:
		return "冷心"
	var wk := warm_core_k()
	if wk <= 0.001:
		return "冷心"
	return "暖心 +%.1f K" % wk


## 眼径（只做显示，研究 21 §3.2；beta.4 BUG2 / 研究25 D 门槛 60–75，且只在 phase==TROPICAL 显示）。
func eye_diameter_km() -> float:
	if phase != Phase.TROPICAL:
		return 0.0
	return Const.eye_diameter_km(wind_kt, latitude)


func eye_diameter_text() -> String:
	var d := eye_diameter_km()
	if d < 1.0:
		return "—（无眼）"
	return "%.0f km" % d


func organize_text() -> String:
	return "%.0f%%" % (organize * 100.0)


func organize_trend_text() -> String:
	if organize_rate_per_day > 0.02:
		return "↑"
	if organize_rate_per_day < -0.02:
		return "↓"
	return "→"

## 是否已经不属于热带气旋了（变性中 + 已变性）
func is_non_tropical() -> bool:
	return phase != Phase.TROPICAL

## 变性进度 0..1（热带=0，完全变性=1）。
## 1.3.1-beta.3：reverting 时返回「正向变性进度」——从 revert 开始时的 p0 按剩余回退时间线性降回 0，
## 这样显示层（display_phase）才能在退回 <50% 时恢复热带图标。
func transition_progress() -> float:
	match phase:
		Phase.TROPICAL:
			return 0.0
		Phase.EXTRATROPICAL, Phase.SUBTROPICAL:
			return 1.0
		_:
			if reverting:
				var p0 := clampf(transition_revert_from, 0.0, 1.0)
				var denom := (1.0 - p0) * Const.EXTRATROPICAL_REVERT_DAYS
				if denom <= 0.0001:
					return 0.0
				return clampf(p0 * transition_days / denom, 0.0, 1.0)
			return clampf(transition_days / maxf(0.1, transition_target_days), 0.0, 1.0)


## 1.3.1-beta.3 显示用相位：内部状态机不变（仍保留 TRANSITIONING 及可逆 reverting），
## 只把「玩家看到的图标/路径颜色」延后到正向变性进度 ≥50% 才切 EX。
##   · TROPICAL → TROPICAL；EXTRATROPICAL/SUBTROPICAL → 原样
##   · TRANSITIONING → progress ≥ 0.5 ? EXTRATROPICAL : TROPICAL
##   · reverting 时正向进度 <50% → 恢复 TROPICAL 显示
## ⚠ 文字 category_text() 不变（仍显示「变性中」）；只影响图标/轨迹颜色等视觉。
func display_phase() -> Phase:
	if phase == Phase.TRANSITIONING:
		return Phase.EXTRATROPICAL if transition_progress() >= 0.5 else Phase.TROPICAL
	return phase

var storm_name := ""
## 是否已「正式命名」（消耗掉命名表里的一个名字）。
## 投放时只用 peek 预看名字填进 storm_name，此标记仍为 false；
## 等增强到台风级才置 true 并真正推进名称游标。
var name_committed := false
var start_sim_day := 0.0
var end_sim_day := 0.0
## 累计存活天数（每 tick 按 sim_delta 累加；改日期 SimClock.sim_days 跳变也不受影响）。
## 1.3.1-beta.2：持续时间用这个，而不是 end_sim_day − start_sim_day。
var elapsed_days := 0.0


## 显示用编号（ATCF 式，研究 26）：字母后缀用**领号时的洋区 id_basin**；跨区不换号。
##   未达热带风暴级 → 热带扰动/胚胎编号 9XW/C/B/S/P（出生洋区领，冻结）
##   已达热带风暴级 → 热带风暴编号 0XW/C/B/S/P（达到 TS 时的所在洋区领，冻结）
func number_text() -> String:
	if storm_number > 0:
		return "%02d%s" % [storm_number, id_basin]
	return "%d%s" % [depression_number, id_basin]


## 信息栏「名称：」后面显示什么。
## 没有正式命名时返回**空字符串**（不要写占位文字，玩家要求那里就是空的）。
func name_label() -> String:
	if not name_committed:
		return ""
	return storm_name

# ------------------------- 路径（世界坐标 = 地图像素坐标） -------------------------
var waypoints: PackedVector2Array = PackedVector2Array()
var segment := 0                      ## 当前走到第几段
var segment_progress := 0.0           ## 当前段插值进度 0..1
var _entered_new_cell := false        ## 内部标志：本 tick 是否跨过格子边界
## 1.3.1-beta.3 stage1：每场自己的 seed 与独立随机子流（由 SeedStreams 派生）。
## seed 由 spawn_rng 发放；三个子流互不影响，快照保存 seed + state。
var seed := 0
var intensity_rng := RandomNumberGenerator.new()
var transition_rng := RandomNumberGenerator.new()
var erc_rng := RandomNumberGenerator.new()
## 1.3.1-beta.3 stage2a：环流组织度 r（0~1；旧显示名「环流完整度」，研究25 E1 改名）。初生在 TyphoonSim._start_storm 按 Const.organize_initial_r 设。
## 演化见 TyphoonSim._update_organize；只乘正增长且 phase==TROPICAL。organize_rate_per_day 仅用于显示趋势。
var organize := 0.5
var organize_rate_per_day := 0.0
var organize_rng := RandomNumberGenerator.new()
## 研究25 A：错误半球累计天数 / 是否已触发一次性 −30 kt（由 TyphoonSim._update_wrong_hemisphere 维护）。
## 一旦触发即永久标记：跨过赤道后旋转方向已不再正确，r 不再恢复；不翻转 northern、不重编号。
var wrong_hemi_days := 0.0
var wrong_hemi_penalty_applied := false
## 本 tick 的强度倾向诊断缓存（_step_storm 写入；UI 只读，不重算、不抽 RNG）
var last_intensity_diag: Dictionary = {}

# ------------------------- 多台「半自动路径」（2026-11-29 B 模型 / 研究员文档 13 号）-------------------------
## 路径时钟**不冻结**；藤原给 drift_vel（泄漏积分），方向回正、偏移保留；
## 交互结束 12h 后按法向 6 km/h 慢回拉（0 = 纯 A 真实向）。
## 仅 Game.multi_mode 使用；单台模式恒为 PATH、drift 恒 0。
enum DriftMode { PATH, DRIFTING }
var drift_mode: DriftMode = DriftMode.PATH
## 实际位置 = 意图路径插值位置（current_world_position） + drift_offset
var drift_offset := Vector2.ZERO
## 漂移速度（世界 px / 模拟小时，相对路径速度）：藤原目标速度的泄漏积分
var drift_vel := Vector2.ZERO
## 干扰结束后经过的「平静小时数」（用于 12h 后横向回拉）
var drift_calm_h := 0.0
## 本 tick 累加的路径干扰加速度（px/h²，由其它台风叠加）
var interference := Vector2.ZERO
## 干扰平滑强度 0..1（0.75h 淡入淡出）
var interference_level := 0.0
## 其它台风造成的强度影响（kt/天，负=削弱）
var intensity_interact_per_day := 0.0
## R34 系数（合并后 1.10~1.20；默认 1.0）
var r34_scale := 1.0
## 合并/吞并状态机（2026-11-29 用户补充：不一定增强，也可能双弱/双崩）
enum MergeState { NONE, MERGING, CRASHING }
## 合并结局（2026-11-29 用户：不再保留「被吞并」状态，只用强度表达）：
##   WEAKEN_BOTH 多数：双方减弱（大小悬殊时小者快速衰减到 0，走正常消散）
##   ENHANCE     少数：一方因水汽等获得增强
##   COLLAPSE    两败俱伤
enum MergeOutcome { NONE, WEAKEN_BOTH, ENHANCE, COLLAPSE, EJECTION }
var merge_state: MergeState = MergeState.NONE
var merge_outcome: MergeOutcome = MergeOutcome.NONE
var merge_partner: Storm = null
var merge_survivor: Storm = null
var merge_elapsed_h := 0.0
## 过渡期初始强度 / 每小时的强度衰减（合并过渡用）
var merge_initial_wind := 0.0
var merge_decay_per_h := 0.0
## 合并结算时幸存者的最终强度变化（kt；由成熟度概率表 roll 出）
var merge_final_delta := 0.0
## WEAKEN_BOTH 后的「结构重新组织」延迟（小时；>0 时强度恢复受限）
var merge_recover_h := 0.0

# ------------------------- 气象状态 -------------------------
var wind_kt := Const.INITIAL_WIND_KT
var central_pressure := 1011.0
var category := Const.CAT_DISTURBANCE
var sst_here := 26.5
var latitude := 0.0
var landfall := false
## 是否压在山区（1000m 以上）。参考里「touching 基础系统//山区?」
## 会在陆地 −0.5 之外再扣 −1。
var mountain := false

## 环境垂直风切变（kt）。1.3.1 起直接读 1° 环境场：EnvField.shear(lat,lon,month_frac) + 每格 AR(1)。
## 旧的 0~500 内部刻度 / 随机游走 / 西风带分档已在 1.3.1 全部删除。
var shear := 0.0
## 1.3.1：二者旧字段已删除（旧 0~500 内部刻度 / 随机游走 / 西风带分档随 EnvField 切换一并移除）
## 显示用的风切（1.3.1 起 == shear，单位 kt）
var shear_display := 0.0

## 南/北半球。**投放时按起始纬度定一次，之后整场不变**（用户 2026-12-06 确认物理：
##   台风的旋转方向由诞生时的地转偏向力决定，一旦形成不会改变 —— 跨赤道不会让
##   已存在的台风反向，除非它消散）。
##   图标 north/south、F7 藤原圈颜色、跨半球判定都跟这个「诞生半球」走；
##   地转偏向力项读**当前纬度绝对值**（abs(lat)<2，两半球对称；1.3.1-beta.3 修）；northern 只给图标/旋转方向用。
var northern := true
## 投放时记录下来的起始纬度（调试面板用来核对半球判得对不对）
var start_latitude := 0.0

# ------------------------- 统计 -------------------------
var ace := 0.0
var peak_wind_kt := 0.0
var peak_category := Const.CAT_UNKNOWN
var min_pressure := 9999.0


func _init(p_waypoints: PackedVector2Array, p_depression_number: int, seed_value: int = 0) -> void:
	waypoints = p_waypoints
	depression_number = p_depression_number
	# 出生洋区：按第一路径点（投放位置）定一次
	var ll0 := current_lonlat()
	basin = Const.basin_of(ll0.y, ll0.x)
	id_basin = basin
	if seed_value != 0:
		seed = seed_value
	else:
		var sr := RandomNumberGenerator.new()
		sr.randomize()
		seed = sr.randi()
	var streams := SeedStreams.storm_stream_seeds(seed)
	intensity_rng = RandomNumberGenerator.new()
	transition_rng = RandomNumberGenerator.new()
	erc_rng = RandomNumberGenerator.new()
	organize_rng = RandomNumberGenerator.new()
	intensity_rng.seed = int(streams["intensity"])
	transition_rng.seed = int(streams["transition"])
	erc_rng.seed = int(streams["erc"])
	if streams.has("organize"):
		organize_rng.seed = int(streams["organize"])


## 达到热带风暴级时调用，分配热带风暴编号
func assign_storm_number(p_number: int) -> void:
	if storm_number <= 0:
		storm_number = p_number

# ------------------------- 位置 -------------------------

func current_world_position() -> Vector2:
	if waypoints.is_empty():
		return Vector2.ZERO
	if waypoints.size() == 1:
		return waypoints[0]
	var i: int = clampi(segment, 0, waypoints.size() - 1)
	var j: int = mini(i + 1, waypoints.size() - 1)
	return waypoints[i].lerp(waypoints[j], segment_progress)


func current_lonlat() -> Vector2:
	return Const.lonlat_from_uv(Const.uv_from_world(current_world_position()))


## 意图路径位置（= current_world_position 的语义别名）
func path_position() -> Vector2:
	return current_world_position()


## 实际位置：意图路径位置 + 藤原扰动偏移（多台半自动路径；单台 drift 恒 0）
func actual_world_position() -> Vector2:
	return current_world_position() + drift_offset


## 实际位置对应的经纬度（SST / 陆地 / 显示都用实际位置）
func actual_lonlat() -> Vector2:
	return Const.lonlat_from_uv(Const.uv_from_world(actual_world_position()))


## R34（km）：基准公式 × 合并后的尺度系数
func r34_km() -> float:
	return Const.r34_km_from_kt(wind_kt) * r34_scale


func track_done() -> bool:
	if waypoints.size() < 2:
		return true
	return segment >= waypoints.size() - 1 and segment_progress >= 1.0


## 按经过的模拟天数推进路径。
## 相邻两个路径点之间代表 6 小时的移动（原工程：1 秒走完一段）。
func advance_track(days: float) -> void:
	if waypoints.size() < 2:
		return
	# 一段 = Const.HOURS_PER_SEGMENT 小时 → 折算成天
	var seg_days: float = Const.HOURS_PER_SEGMENT / 24.0
	segment_progress += days / seg_days
	while segment_progress >= 1.0 and segment < waypoints.size() - 1:
		segment_progress -= 1.0
		segment += 1
		_entered_new_cell = true
	if segment >= waypoints.size() - 1:
		# ⚠ 2026-12-06 修「台风到终点停一下才消散」：
		#   以前这里只 `minf(segment_progress, 1.0)`，跨过终点时减法的**剩余进度**
		#   （0~1，通常 0.03~0.97）会留在最后一个点上继续累加 —— 位置已到终点不再移动，
		#   要再空转 6 模拟小时（≈1 秒真实时间）把剩余进度填到 1.0，track_done() 才为真。
		#   现在到最后一个路径点 = **立刻算走完**（track_done 当 tick 为真），
		#   后续由 TyphoonSim 的消散渐隐接管。
		segment_progress = 1.0


func consume_cell_change() -> bool:
	var v := _entered_new_cell
	_entered_new_cell = false
	return v

# ------------------------- 段结算 -------------------------

## 每走完一个路径段结算一次。
## ⚠ 参考是在 glide 循环里、每段结束后调一次 `更新ACE`
##（`glide 1s` → `change 路径点数运算用计数 by 1` → `CALL 更新ACE`），
## 所以 ACE 既不是每 tick 也不是每天，而是**每段一次**。
func settle_segment() -> void:
	_update_ace()


## 每个物理 tick 调用。原工程的「计算风速增量」每轮循环都要读类别，
## 气压/类别/巅峰值在循环里也是连续算的——所以这三项连续更新，
## 否则遇到较短的路径（总时长不到 4 秒一"天"）会一次结算都跑不到，
## 战报就会是 0Kt / 9999mB。
func tick_live() -> void:
	_update_pressure()
	_update_category()
	_record_peak()


## 2026-12-20 用户选 B：极端风速（≥接点）改用 Atkinson–Holliday (1977) 经验式延续。
##   AH: Vmax(kt) = 6.7 (P_env − Pc)^0.644  →  Pc = P_env − (Vmax/6.7)^(1/0.644)
## 接点 kt0 = 三段式计算到旧下限 871 的 kt：1013 − 0.0042·kt0² = 871 → kt0 = sqrt(142/0.0042)（≈183.87，公式解出）。
## 接点处用「871 − [(V/6.7)^1.5528 − (kt0/6.7)^1.5528]」保证 C0 连续（kt0 处 = 871，不跳变）；
## < kt0 仍走原三段式（不改正常行为）；上限仍 1010；下限不再夹 871（算术上不会到 0）。
const PRESSURE_AH_FLOOR := 871.0
const PRESSURE_AH_COEFF := 6.7
const PRESSURE_AH_EXP := 0.644


## AH 延续的接点风速（kt）：由三段式 1013 − 0.0042·kt² = 871 解出（别写死）。
static func ah_join_wind_kt() -> float:
	return sqrt((1013.0 - PRESSURE_AH_FLOOR) / 0.0042)


## 原「计算海区与气压」。
## 严格照参考：三段式（< 接点），且下限是「小于 0 才归零」，不是夹到某个最小值。
## 极端段（≥ 接点）：Atkinson–Holliday 反解延续（见上）。
func _update_pressure() -> void:
	var kt0 := ah_join_wind_kt()
	var p := 0.0
	if wind_kt < kt0:
		var kt_sq := wind_kt * wind_kt
		if wind_kt < 65.0:
			p = 1013.0 - 0.006 * kt_sq
		elif wind_kt < 120.0:
			p = 1013.0 - 0.005 * kt_sq
		else:
			p = 1013.0 - 0.0042 * kt_sq
		p = roundf(p)
		# 用户 2026-11-06：气压公式保持参考三段式（风速本身也不合理，就不单独改了）；
		# 仅保留边界防 0/负数。
		p = clampf(p, PRESSURE_AH_FLOOR, 1010.0)
	else:
		# Atkinson–Holliday 反解，接点处归一到 871：P = 871 − [(V/6.7)^e − (kt0/6.7)^e], e = 1/0.644
		var e := 1.0 / PRESSURE_AH_EXP
		var term := pow(wind_kt / PRESSURE_AH_COEFF, e) - pow(kt0 / PRESSURE_AH_COEFF, e)
		p = roundf(PRESSURE_AH_FLOOR - term)
		# 只夹上限；下限去掉（算术上不会到 0）
		p = minf(p, 1010.0)
	central_pressure = p


## 更新 ACE（1.3.1-beta.3）。
## 旧版用 `peak_category >= CAT_NAMED`：20kt 的热带低压只要曾达到过 TS 仍会累加、100kt 的温带气旋
## 也继续累加。现在只计「**当前 phase == TROPICAL 且当前是热带风暴及以上**」（用唯一阈值
## `Const.is_tropical_storm(wind_kt)`，先 roundf 再比，33.4 不算 / 33.5 算）。
## 累加用未取整的 `wind_kt² × 1e-4`（显示时再 `%.2f`），不再每段 roundf 到 0.01。
## 仍在旧参考的「每个路径段 settle 时」调用（不是每 tick/每天）。
func _update_ace() -> void:
	if phase == Phase.TROPICAL and Const.is_tropical_storm(wind_kt):
		ace += wind_kt * wind_kt * 1e-4


## 原「检测类型」。
## 温带变性连续指数 B（研究文档 10 号 §6.1）：
##   B = 0.50·clamp((lat−28)/14) + 0.30·clamp((26.5−SST)/3.5) + 0.20·clamp((shear−10)/20)
## 等效「30~42°N 动态触发」：夏天偏北、秋冬偏南（SST/切变随季节变化）。
func transition_index() -> float:
	return 0.50 * clampf((latitude - 28.0) / 14.0, 0.0, 1.0) \
		+ 0.30 * clampf((26.5 - sst_here) / 3.5, 0.0, 1.0) \
		+ 0.20 * clampf((shear_display - 10.0) / 20.0, 0.0, 1.0)


## 变回热带（TT）的苛刻条件（研究 §4：现实极罕见）
func _tt_conditions_met() -> bool:
	return sst_here >= Const.TT_SST_MIN and latitude < Const.TT_LAT_MAX \
		and shear_display < Const.TT_SHEAR_MAX


## 研究25 A：当前是否「旋转方向与所在半球相反」的错误半球（±0.5° 滞回带；用 northern 定原旋转、当前纬度定所在半球）。
func is_wrong_hemisphere() -> bool:
	return (northern and latitude < -Const.WRONG_HEMI_LAT_BAND) \
		or (not northern and latitude > Const.WRONG_HEMI_LAT_BAND)


## 研究25 B：副热带（SC）独立 gate：SST≥21 且 10≤shear≤30 且 0.20≤r≤0.75 且 |lat|≤45。
## 只是「有无资格当 SC」；B 指数仍只负责 TC→TRANSITIONING 的触发（ET 指数）。
func sc_gate_ok() -> bool:
	return sst_here >= Const.SC_GATE_SST_MIN \
		and shear_display >= Const.SC_GATE_SHEAR_MIN and shear_display <= Const.SC_GATE_SHEAR_MAX \
		and organize >= Const.SC_GATE_R_MIN and organize <= Const.SC_GATE_R_MAX \
		and absf(latitude) <= Const.SC_GATE_LAT_MAX


## 变性推进（用户 2026-11-06 按真实气象重做）：
##   触发 = 连续指数 B ≥ 0.65（不再是纬度 AND 海温硬门槛）
##   成功率 = clamp(0.30+0.70·B_norm, 0.15, 0.95) × gate(kt)
##   时长   = 0.5~0.75 天（B 越高越快），回退 = ×2.5
##   失败   = 继续热带减弱；B≥0.85 时走「非锋面 ET / 冷心消散」（仍显示 EX）
## 走向（用户 2026-11-08 状态机）：
##   TC --B 指数--> TRANSITIONING（0.75 天短过渡）-- 结束 --> 通过 SC gate → 12% SC / 否则 EC
##   SC 每 6h：按 _sc_transition_probs（冷/中/暖三档）；SST<21 或 r<0.15 → 直接 EC；转 TC 另需 r≥0.50
##   EC 每 6h：gate 通过才 2%×min(乘数,2.5) → SC / 0.5%×乘数 → TC（最多 2 次）/ 其余维持
## 乘数：SST / 切变（见 _transition_multiplier）；SC gate 见 sc_gate_ok()（研究25 B）。
func update_transition(days: float) -> void:
	var b := transition_index()
	var gate := 0.0
	if wind_kt >= 34.0:
		gate = 1.0
	elif wind_kt >= Const.TRANSITION_MIN_KT:
		gate = 0.5
	if transition_cooldown > 0.0:
		transition_cooldown = maxf(0.0, transition_cooldown - days)
	var rev: float = Const.EXTRATROPICAL_REVERT_DAYS
	match phase:
		Phase.TROPICAL:
			if b >= Const.TRANSITION_B_START and gate > 0.0 and transition_cooldown <= 0.0:
				var bnorm := clampf((b - 0.5) / 0.5, 0.0, 1.0)
				var p := clampf(0.30 + 0.70 * bnorm, 0.15, 0.95) * gate
				if transition_rng.randf() <= p:
					phase = Phase.TRANSITIONING
					reverting = false
					transition_days = 0.0
					transition_revert_from = 0.0
					transition_target_days = clampf(Const.EXTRATROPICAL_TRANSITION_DAYS - 0.08 * bnorm, 0.15, Const.EXTRATROPICAL_TRANSITION_DAYS)
				elif b >= Const.TRANSITION_STRONG_B:
					phase = Phase.EXTRATROPICAL
					cold_core_dissipate = true
					transition_days = 0.0
				else:
					transition_cooldown = 0.5
		Phase.TRANSITIONING:
			var fwd := maxf(0.1, transition_target_days)
			if _tt_conditions_met():
				if not reverting:
					var progress := clampf(transition_days / fwd, 0.0, 1.0)
					transition_revert_from = progress
					reverting = true
					transition_days = (1.0 - progress) * rev
				transition_days -= days
				if transition_days <= 0.0:
					phase = Phase.TROPICAL
					transition_days = 0.0
					transition_revert_from = 0.0
					reverting = false
			else:
				if reverting:
					var progress2 := 1.0 - clampf(transition_days / rev, 0.0, 1.0)
					transition_revert_from = 0.0
					reverting = false
					transition_days = progress2 * fwd
				if b >= Const.TRANSITION_B_KEEP or transition_days > 0.0:
					transition_days += days
				if transition_days >= fwd:
					transition_days = 0.0
					reverting = false
					phase_eval_days = 0.0
					ec_to_tc_attempts = 0
					# 用户 2026-11-08：变性结束 → SC / EC。研究25 B：SC 必须先过独立 gate
					# （SST≥21 且 10≤shear≤30 且 0.20≤r≤0.75 且 |lat|≤45）；通过 → 12%，不过 → EC
					# （SST<21 必然不过 gate → 直接 EC）。
					if sc_gate_ok() and transition_rng.randf() < Const.SC_TRANSITION_END_SC_CHANCE:
						phase = Phase.SUBTROPICAL
					else:
						phase = Phase.EXTRATROPICAL
						_maybe_et_burst()
		Phase.SUBTROPICAL, Phase.EXTRATROPICAL:
			# 稳定态：每 6 模拟小时（= 0.25 天）判定一次
			phase_eval_days += days
			while phase_eval_days >= 0.25:
				phase_eval_days -= 0.25
				_eval_stable_phase()


## 稳定态（SC/EC）的 6h 判定
func _eval_stable_phase() -> void:
	var mult := _transition_multiplier()
	var roll := transition_rng.randf()
	if phase == Phase.SUBTROPICAL:
		# 研究25 B：SST<21 或 r<0.15 → 确定性转 EC（不再维持 SC）。
		if sst_here < Const.SC_TO_EC_SST_FLOOR or organize < Const.SC_TO_EC_R_FLOOR:
			phase = Phase.EXTRATROPICAL
			phase_eval_days = 0.0
			return
		# 用户 2026-11-09（met-researcher 结论，见 _sc_transition_probs）：
		#   真实里「稳定存在的 SC」偏冷/高纬时**更常转温带**（EC:TC ≈2:1~3:1），
		#   只有暖水/低纬/弱切变时才可能回热带（概率可反转为 TC 略大）。
		#   每 6 模拟小时一次；量级参照真实 TC→ET（多数完成温带化，退回热带是少数）。
		# 研究25 B：SC→TC 另需 r≥0.50（r 不够时落在 TC 区间的 roll 仍维持 SC）。
		var probs := _sc_transition_probs()
		var p_ec: float = probs.x          # SC → 温带
		var p_tc: float = probs.y          # SC → 热带（TT）
		if roll < p_ec:
			phase = Phase.EXTRATROPICAL                # 转温带
			phase_eval_days = 0.0
		elif roll < p_ec + p_tc and organize >= Const.SC_TO_TC_R_MIN:
			phase = Phase.TROPICAL                     # 翻盘回热带
			transition_days = 0.0
			reverting = false
		# 其余 → 维持
	else:
		# 研究25 B：EC→SC 只在 gate 通过时发生：2%/6h × multiplier（封顶 ×2.5；旧版 5%×mult 最高 31%/6h）；
		# gate 不过 → 0（西风带里不会轻易翻回 SC）。
		var p_ec_to_sc := 0.0
		if sc_gate_ok():
			p_ec_to_sc = Const.EC_TO_SC_BASE_PER_6H * minf(mult, Const.EC_TO_SC_MULT_CAP)
		if roll < p_ec_to_sc:
			phase = Phase.SUBTROPICAL                  # 逆转第一步
			phase_eval_days = 0.0
		elif roll < p_ec_to_sc + 0.005 * mult and ec_to_tc_attempts < 2:
			ec_to_tc_attempts += 1
			phase = Phase.TROPICAL                     # 极罕见直接回热带
			transition_days = 0.0
			reverting = false


## SC（副热带气旋）每 6 模拟小时的去向概率 `(SC→EC, SC→TC)`。
## 依据（met-researcher 2026-11-09，详见 docs/研究/11-副热带气旋与ET中间态.md）：
##   · SC 定义本身带「显著斜压成分 / 上层冷心」，相态介于 TC 与 EX 之间；
##     稳定 SC 在**冷/高纬**更常走温带（EC:TC ≈2:1~3:1），**暖水低纬**才偏回热带。
##   · 参照真实 TC→ET：西太约 **40%** 台风最终完成 ET、平均过渡 ~18h
##     （Kitabatake 2011）→「完成温带化是大概率、退回热带是少数」。
##   · 每 6h 总转换率取 12~18%；因为 `_transition_multiplier()` 最大 12×，
##     旧算法 `0.08×12=0.96` 会让 SC 在暖水低纬「一判定就回热带」，
##     现在改为按环境三档显式取值，并**夹到 ≤0.35**（每 6h 最多 35%）。
## 三档（每 6h）：
##   冷/高纬（SST<25 / lat>35 / 切变>25 命中≥2）：EC 0.15、TC 0.03
##   中间（其余）：                                  EC 0.10、TC 0.06
##   暖/低纬（SST>26.5 / lat<30 / 切变<15 命中≥2）：EC 0.06、TC 0.10
func _sc_transition_probs() -> Vector2:
	var cold := 0
	if sst_here < 25.0:
		cold += 1
	if latitude > 35.0:
		cold += 1
	if shear_display > 25.0:
		cold += 1
	var warm := 0
	if sst_here > 26.5:
		warm += 1
	if latitude < 30.0:
		warm += 1
	if shear_display < 15.0:
		warm += 1
	var p := Vector2(0.10, 0.06)              # 中间档：EC 0.10 / TC 0.06（≈2:1）
	if cold >= 2:
		p = Vector2(0.15, 0.03)               # 冷/高纬：EC:TC = 5:1
	elif warm >= 2:
		p = Vector2(0.06, 0.10)               # 暖/低纬：可反转
	return Vector2(minf(p.x, 0.35), minf(p.y, 0.35))


## SC ↔ TC/EC 的条件乘数：暖水 / 低切变对「回到热带」更有利
func _transition_multiplier() -> float:
	var m := 1.0
	if sst_here > 26.5:
		m *= 2.5
	elif sst_here >= 24.0:
		m *= 1.0
	else:
		m *= 0.2
	if shear_display < 10.0:
		m *= 2.5
	elif shear_display <= 15.0:
		m *= 1.0
	else:
		m *= 0.2
	return clampf(m, 0.0, 12.0)


## ET burst（研究 §5）：约 1/5 变性后出现 6~12 小时 +5~15% 短时增强
func _maybe_et_burst() -> void:
	if transition_rng.randf() < 0.20:
		wind_kt *= transition_rng.randf_range(1.05, 1.15)
		et_burst_days = transition_rng.randf_range(0.05, 0.1)
		transition_days = 0.0


func _update_category() -> void:
	if phase == Phase.SUBTROPICAL:
		category = Const.CAT_SUBTROPICAL
		reached_st = true
		return
	if phase != Phase.TROPICAL:
		category = Const.CAT_EXTRATROPICAL
		return
	category = Const.category_from_wind(wind_kt)


## 原「记录巅峰状态」
func _record_peak() -> void:
	peak_wind_kt = maxf(peak_wind_kt, wind_kt)
	peak_category = maxi(peak_category, category)
	min_pressure = minf(min_pressure, central_pressure)

# ------------------------- 输出 -------------------------

## 1.3.1-beta.3 stage1：局中快照的显式 DTO（不直接序列化对象；不存 last_intensity_diag 缓存）。
## merge_partner/survivor 存成 storm 数组 index（-1=null）；由 TyphoonSim 读档后重连指针。
func to_state_dict(idx_map: Dictionary = {}) -> Dictionary:
	var wps: Array = []
	for p in waypoints:
		wps.append([float(p.x), float(p.y)])
	var mp := -1
	if merge_partner != null and is_instance_valid(merge_partner):
		mp = int(idx_map.get(merge_partner.get_instance_id(), -1))
	var ms := -1
	if merge_survivor != null and is_instance_valid(merge_survivor):
		ms = int(idx_map.get(merge_survivor.get_instance_id(), -1))
	return {
		"depression_number": depression_number, "storm_number": storm_number, "basin": basin, "id_basin": id_basin,
		"phase": int(phase), "out_of_map": out_of_map,
		"phase_eval_days": phase_eval_days, "ec_to_tc_attempts": ec_to_tc_attempts,
		"reached_st": reached_st, "transition_days": transition_days,
		"transition_target_days": transition_target_days, "transition_cooldown": transition_cooldown,
		"cold_core_dissipate": cold_core_dissipate, "et_burst_days": et_burst_days,
		"reverting": reverting, "transition_revert_from": transition_revert_from,
		"erc_phase": int(erc_phase), "erc_days": erc_days, "erc_wait_days": erc_wait_days,
		"erc_dip_kt": erc_dip_kt, "erc_failed": erc_failed, "erc_count": erc_count,
		"erc_fail_count": erc_fail_count,
		"organize": organize, "organize_rate_per_day": organize_rate_per_day,
		"wrong_hemi_days": wrong_hemi_days, "wrong_hemi_penalty_applied": wrong_hemi_penalty_applied,
		"storm_name": storm_name, "name_committed": name_committed,
		"start_sim_day": start_sim_day, "end_sim_day": end_sim_day, "elapsed_days": elapsed_days,
		"waypoints": wps, "segment": segment, "segment_progress": segment_progress,
		"_entered_new_cell": _entered_new_cell,
		"seed": str(seed), "intensity_rng": SeedStreams.rng_to_dict(intensity_rng),
		"transition_rng": SeedStreams.rng_to_dict(transition_rng),
		"erc_rng": SeedStreams.rng_to_dict(erc_rng),
		"organize_rng": SeedStreams.rng_to_dict(organize_rng),
		"drift_mode": int(drift_mode), "drift_offset": [drift_offset.x, drift_offset.y],
		"drift_vel": [drift_vel.x, drift_vel.y], "drift_calm_h": drift_calm_h,
		"interference": [interference.x, interference.y],
		"interference_level": interference_level,
		"intensity_interact_per_day": intensity_interact_per_day, "r34_scale": r34_scale,
		"merge_state": int(merge_state), "merge_outcome": int(merge_outcome),
		"merge_partner_idx": mp, "merge_survivor_idx": ms,
		"merge_elapsed_h": merge_elapsed_h, "merge_initial_wind": merge_initial_wind,
		"merge_decay_per_h": merge_decay_per_h, "merge_final_delta": merge_final_delta,
		"merge_recover_h": merge_recover_h,
		"wind_kt": wind_kt, "central_pressure": central_pressure, "category": category,
		"sst_here": sst_here, "latitude": latitude, "landfall": landfall, "mountain": mountain,
		"shear": shear, "shear_display": shear_display, "northern": northern,
		"start_latitude": start_latitude, "ace": ace, "peak_wind_kt": peak_wind_kt,
		"peak_category": peak_category, "min_pressure": min_pressure,
	}


static func _state_num(d: Dictionary, key: String) -> bool:
	if not d.has(key):
		return false
	var v: Variant = d[key]
	return (typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT) and is_finite(float(v))


static func _state_vec(v: Variant) -> Variant:
	if typeof(v) != TYPE_ARRAY or (v as Array).size() != 2:
		return null
	if typeof(v[0]) != TYPE_INT and typeof(v[0]) != TYPE_FLOAT:
		return null
	if typeof(v[1]) != TYPE_INT and typeof(v[1]) != TYPE_FLOAT:
		return null
	return Vector2(float(v[0]), float(v[1]))


## 读回显式 DTO（静态字段；merge_partner/survivor 指针由 TyphoonSim 解引用）。
## 任何必需键缺失/类型不对/RNG state 缺失 → false（调用方应在动当前状态之前调用）。
func from_state_dict(d: Dictionary) -> bool:
	if typeof(d) != TYPE_DICTIONARY:
		return false
	var nums: Array[String] = [
		"depression_number", "storm_number", "phase", "phase_eval_days", "ec_to_tc_attempts",
		"transition_days", "transition_target_days", "transition_cooldown", "et_burst_days",
		"transition_revert_from", "erc_phase", "erc_days", "erc_wait_days", "erc_dip_kt",
		"erc_count", "erc_fail_count", "start_sim_day", "end_sim_day", "elapsed_days",
		"segment", "segment_progress", "drift_mode", "drift_calm_h", "interference_level",
		"intensity_interact_per_day", "r34_scale", "merge_state", "merge_outcome",
		"merge_elapsed_h", "merge_initial_wind", "merge_decay_per_h", "merge_final_delta",
		"merge_recover_h", "wind_kt", "central_pressure", "category", "sst_here", "latitude",
		"shear", "shear_display", "start_latitude", "ace", "peak_wind_kt", "peak_category",
		"min_pressure",
	]
	for k in nums:
		if not _state_num(d, k):
			return false
	# 2a 新增字段：老快照（stage1）没有 → 用默认 r=0.5、趋势 0，organize_rng 由 seed 重派生
	var has_organize := d.has("organize")
	if has_organize and not _state_num(d, "organize"):
		return false
	if d.has("organize_rate_per_day") and not _state_num(d, "organize_rate_per_day"):
		return false
	# 研究25 A 新增字段：老快照没有 → 默认 0.0 / false
	if d.has("wrong_hemi_days") and not _state_num(d, "wrong_hemi_days"):
		return false
	if d.has("wrong_hemi_penalty_applied") and typeof(d.get("wrong_hemi_penalty_applied", null)) != TYPE_BOOL:
		return false
	var has_organize_rng := d.has("organize_rng")
	for k in ["out_of_map", "reached_st", "cold_core_dissipate", "reverting", "erc_failed",
			"name_committed", "landfall", "mountain", "northern", "_entered_new_cell"]:
		if typeof(d.get(k, null)) != TYPE_BOOL:
			return false
	for k in ["basin", "storm_name"]:
		if typeof(d.get(k, null)) != TYPE_STRING:
			return false
	# 1.3.1-beta.5 修复版（快照 v2）：领号时的洋区；老快照（v1）没有 → 默认 = basin（见下方 commit）。
	if d.has("id_basin") and typeof(d.get("id_basin", null)) != TYPE_STRING:
		return false
	var wps_raw: Variant = d.get("waypoints", null)
	if typeof(wps_raw) != TYPE_ARRAY or (wps_raw as Array).size() < 2:
		return false
	var wps := PackedVector2Array()
	for pv in (wps_raw as Array):
		var v: Variant = _state_vec(pv)
		if v == null:
			return false
		wps.append(v as Vector2)
	var off: Variant = _state_vec(d.get("drift_offset", null))
	var vel: Variant = _state_vec(d.get("drift_vel", null))
	var inter: Variant = _state_vec(d.get("interference", null))
	if off == null or vel == null or inter == null:
		return false
	var sd := SeedStreams.text_to_seed(d.get("seed", ""), -1)
	if sd < 0:
		return false
	if not SeedStreams.rng_from_dict(intensity_rng, d.get("intensity_rng")) \
			or not SeedStreams.rng_from_dict(transition_rng, d.get("transition_rng")) \
			or not SeedStreams.rng_from_dict(erc_rng, d.get("erc_rng")):
		return false
	if has_organize_rng:
		if not SeedStreams.rng_from_dict(organize_rng, d.get("organize_rng")):
			return false
	if not (typeof(d.get("merge_partner_idx", null)) in [TYPE_INT, TYPE_FLOAT]) \
			or not (typeof(d.get("merge_survivor_idx", null)) in [TYPE_INT, TYPE_FLOAT]):
		return false
	# --- commit（上面全部通过后才改字段）---
	waypoints = wps
	seed = sd
	if not has_organize_rng:
		organize_rng.seed = SeedStreams.derive(sd, "organize", 0)
	depression_number = int(d["depression_number"])
	storm_number = int(d["storm_number"])
	basin = str(d["basin"])
	id_basin = str(d.get("id_basin", basin))
	phase = int(d["phase"]) as Phase
	out_of_map = bool(d["out_of_map"])
	phase_eval_days = float(d["phase_eval_days"])
	ec_to_tc_attempts = int(d["ec_to_tc_attempts"])
	reached_st = bool(d["reached_st"])
	transition_days = float(d["transition_days"])
	transition_target_days = float(d["transition_target_days"])
	transition_cooldown = float(d["transition_cooldown"])
	cold_core_dissipate = bool(d["cold_core_dissipate"])
	et_burst_days = float(d["et_burst_days"])
	reverting = bool(d["reverting"])
	transition_revert_from = float(d["transition_revert_from"])
	erc_phase = int(d["erc_phase"]) as Erc
	erc_days = float(d["erc_days"])
	erc_wait_days = float(d["erc_wait_days"])
	erc_dip_kt = float(d["erc_dip_kt"])
	erc_failed = bool(d["erc_failed"])
	erc_count = int(d["erc_count"])
	erc_fail_count = int(d["erc_fail_count"])
	organize = clampf(float(d.get("organize", 0.5)), 0.0, 1.0)
	organize_rate_per_day = float(d.get("organize_rate_per_day", 0.0))
	wrong_hemi_days = float(d.get("wrong_hemi_days", 0.0))
	wrong_hemi_penalty_applied = bool(d.get("wrong_hemi_penalty_applied", false))
	storm_name = str(d["storm_name"])
	name_committed = bool(d["name_committed"])
	start_sim_day = float(d["start_sim_day"])
	end_sim_day = float(d["end_sim_day"])
	elapsed_days = float(d["elapsed_days"])
	segment = int(d["segment"])
	segment_progress = float(d["segment_progress"])
	_entered_new_cell = bool(d["_entered_new_cell"])
	drift_mode = int(d["drift_mode"]) as DriftMode
	drift_offset = off as Vector2
	drift_vel = vel as Vector2
	drift_calm_h = float(d["drift_calm_h"])
	interference = inter as Vector2
	interference_level = float(d["interference_level"])
	intensity_interact_per_day = float(d["intensity_interact_per_day"])
	r34_scale = float(d["r34_scale"])
	merge_state = int(d["merge_state"]) as MergeState
	merge_outcome = int(d["merge_outcome"]) as MergeOutcome
	merge_partner = null
	merge_survivor = null
	merge_elapsed_h = float(d["merge_elapsed_h"])
	merge_initial_wind = float(d["merge_initial_wind"])
	merge_decay_per_h = float(d["merge_decay_per_h"])
	merge_final_delta = float(d["merge_final_delta"])
	merge_recover_h = float(d["merge_recover_h"])
	wind_kt = float(d["wind_kt"])
	central_pressure = float(d["central_pressure"])
	category = int(d["category"])
	sst_here = float(d["sst_here"])
	latitude = float(d["latitude"])
	landfall = bool(d["landfall"])
	mountain = bool(d["mountain"])
	shear = float(d["shear"])
	shear_display = float(d["shear_display"])
	northern = bool(d["northern"])
	start_latitude = float(d["start_latitude"])
	ace = float(d["ace"])
	peak_wind_kt = float(d["peak_wind_kt"])
	peak_category = int(d["peak_category"])
	min_pressure = float(d["min_pressure"])
	last_intensity_diag = {}
	return true


func to_record() -> Game.StormRecord:
	var rec := Game.StormRecord.new()
	rec.storm_name = storm_name
	rec.number_text = number_text()
	rec.peak_wind_kt = peak_wind_kt
	rec.min_pressure = min_pressure
	rec.ace = ace
	rec.start_day = start_sim_day
	rec.end_day = end_sim_day
	rec.duration_days = elapsed_days
	rec.reached_st = reached_st
	rec.rules_version = Const.RULES_VERSION
	rec.seed = seed
	return rec


func wind_text(unit := "kt") -> String:
	match unit:
		"m/s":
			return "%d m/s" % int(roundf(wind_kt * 0.514))
		"km/h":
			return "%d km/h" % int(roundf(wind_kt * 0.514 * 3.6))
		_:
			return "%d kt" % int(roundf(wind_kt))


## 经纬度文本，南半球用 S
func latlon_text() -> String:
	var ll := current_lonlat()
	var ns := "N" if ll.y >= 0.0 else "S"
	# 2026-12-21：经度显示 >180 转西经（Const.lon_text；数据本身仍是 0~360 东经）
	return "%.1f°%s  %s" % [absf(ll.y), ns, Const.lon_text(ll.x, 1)]


## 类别文本。变性中 / 已变性会替换掉热带气旋分级。
func category_text() -> String:
	match phase:
		Phase.TRANSITIONING:
			return "变性中"
		Phase.EXTRATROPICAL:
			return "温带气旋"
		Phase.SUBTROPICAL:
			return "副热带气旋"
	return Const.category_label(category)
