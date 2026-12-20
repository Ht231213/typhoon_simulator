extends Node
## [autoload: SimClock] 模拟时钟。对应原 Scratch 角色「基础系统//时间轴」。
##
## 设计（照原项目那样，只有「天」和「月」两个变量）：
##   · 正常速度：4 真实秒 → 天 +1
##   · 空闲加速：1 真实秒 → 天 +1
##   · 天满 30 进月，月满 12 回 1 月
##
## `sim_days` 不再是独立累加的变量，而是**从 month/day 派生**出来的
## 「年内第几天」。这样它永远不会和界面上显示的日期对不上。

signal day_advanced
signal month_changed(month: int)
## 走完一整年（12月30日 → 下一年）
signal year_completed
## 每帧都发一次，让 UI 能连续刷新（台风信息、日期）
signal clock_ticked

# ------------------------- 日历常量 -------------------------
const DAYS_PER_MONTH := Const.DAYS_PER_MONTH
const MONTHS_PER_YEAR := Const.MONTHS_PER_YEAR
const DAYS_PER_YEAR := DAYS_PER_MONTH * MONTHS_PER_YEAR      # 360

# ⚠ 日长**不在这里写死** —— 统一从 `Const` 拿，而 `Const` 又是从
#   `config/simulation.cfg` 读的。以前这里另写了一份 4.0 / 1.0，
#   和 `Const.SECONDS_PER_DAY` 是两份，改一个不改另一个就会错位。

# ------------------------- 状态 -------------------------
var month := Const.START_MONTH
var day := Const.START_DAY
var running := false
## 第几年（1 起步）。非风季模式跨年时 +1，reset() 回 1。
## 侧栏「模拟状态」的「本年完成 N 场」用它区分年度（2026-11-22 新增）。
var year := 1
## 本局已运行的总模拟日（从开局累计，跨年不清零；「暂停季节」也不停日历）。
## 侧栏「运行时长」用它；reset() 回 0。
var total_days := 0

## true = 空闲加速（1 秒/天）；false = 正常（4 秒/天）。
## 由 TyphoonSim 根据「有没有活跃台风」设置。
var idle_boost := false
## 到 12月30日 之后是否停在原地不回到 1 月（风季模式用，避免跨年回绕把结算漏掉）
var clamp_at_year_end := false

var _day_accumulator := 0.0


## 当前速度：每「天」需要多少真实秒。值来自 `config/simulation.cfg`
func seconds_per_day() -> float:
	return Const.SECONDS_PER_DAY_IDLE if idle_boost else Const.SECONDS_PER_DAY


## 从 month/day 派生的「年内第几天」，1月1日 = 0，12月30日 = 359
func sim_days() -> float:
	return float((month - 1) * DAYS_PER_MONTH + (day - 1))


## ⚠ 必须跑在**物理帧**（`_physics_process`）上，不能跑渲染帧（`_process`）。
##
## 为什么：台风本体在 `TyphoonSim._physics_process` 里推进，用的是物理帧的 delta；
## 日期时钟如果跑渲染帧，两者就是**两个不同的时基**。正常情况两边都累计真实时间、
## 看不出差别，但**渲染卡顿时会分家**——Godot 每帧最多跑
## `max_physics_steps_per_frame`（默认 8）次物理步，超了就丢时间，
## 于是物理那边慢了、渲染这边照常走，**日期会跑到台风前面**。
## 放在同一个时基上就永远是自洽的。
func _physics_process(delta: float) -> void:
	if not running:
		return

	# 2026-12-20 用户：「暂停时间轴」实际只想暂停季节 → **日历照常推进**（不再早退）。
	# 季节冻结见 seasonal_sst_amplitude() / set_season_paused()。
	_day_accumulator += delta
	var spd := seconds_per_day()
	var guard := 0
	while _day_accumulator >= spd and guard < 256:
		_day_accumulator -= spd
		guard += 1
		_advance_day()

	clock_ticked.emit()


## 天 +1；满 30 进月；满 12 月则回到 1 月（或按 clamp_at_year_end 停住）
func _advance_day() -> void:
	if day >= DAYS_PER_MONTH:
		if month >= MONTHS_PER_YEAR:
			# 已经是 12月30日，再走一天就是新的一年
			year_completed.emit()
			if clamp_at_year_end:
				return                       # 停在 12月30日，等结算（不涨天数）
			month = 1
			year += 1
			month_changed.emit(month)
		else:
			month += 1
			month_changed.emit(month)
		day = 1
	else:
		day += 1
	total_days += 1
	day_advanced.emit()


## 开局 / 重开：重置日历并开始走表
func begin() -> void:
	reset()
	# 2026-12-20：若设置里「暂停季节」已开（settings 里 pause_timeline=true），开局就冻结季节值
	set_season_paused(GameSettings.pause_timeline)
	running = true


## 暂停模拟（sim.paused）用的停表：只停表，**不重置日期**
## （之前这里误用了会 reset 的 start()，导致每次「继续」都跳回 1月1日）
func pause() -> void:
	running = false


## 暂停后继续：接着走，不重置
func resume() -> void:
	running = true


func reset() -> void:
	month = Const.START_MONTH
	day = Const.START_DAY
	year = 1
	total_days = 0
	_day_accumulator = 0.0
	idle_boost = false


## 手动改日期（右侧栏的「调整日期」，风季模式下会被禁用）
func set_date(month_value: int, day_value: int) -> void:
	month = clampi(month_value, 1, MONTHS_PER_YEAR)
	day = clampi(day_value, 1, DAYS_PER_MONTH)


## 物理层用：真实秒 → 模拟天。
## ⚠ 这里目前仍按「当前速度」换算。因为 idle_boost 只在没有活跃台风时为真，
##   实际运行时物理永远走 4 秒/天这一档，不会和日历打架。
##   将来若要加「全局加速」按钮（有台风时也加速），必须把这行改成恒定档，
##   否则台风会在几秒内从 20kt 冲到 170kt。
func days_from_seconds(seconds: float) -> float:
	return seconds / seconds_per_day()


func date_text() -> String:
	return "%d 月 %d 日" % [month, day]


func is_idle_speed() -> bool:
	return idle_boost


## 海温的季节变化幅度。对应原角色「基础系统//海温季节变化」：
## 海温增幅（最终）= sin((月份 - 5) * 30) * 季节海温变化幅度 + (平均海温 - 30)
##
## ⚠ 幅度和平均海温**不再是常量**：玩家可以在「模拟设置」里调
##   （GameSettings.seasonal_amplitude / mean_sst，出厂默认值来自 Const）。
##   每次现取，所以改设置后立刻生效，不用重启。
##
## 2026-12-20 用户：「暂停时间轴」实际只是想暂停季节 → 只冻结本函数的季节海温值，
## 日历/日期照常推进（SimClock._physics_process 不再早退），记录（BestTrack）照常采样。
## 2026-11-10 的旧结论（不缓存、按当前 month 现算）只在未暂停季节时适用；
## 暂停季节时返回 set_season_paused(true) 那一刻记下的 _season_paused_amp。
var _season_paused := false
var _season_paused_amp := 0.0


## 冻结/恢复季节海温增幅：p=true 时把当前 seasonal_sst_amplitude() 的值记下来，
## 之后不管月份怎么走都返回这个冻结值；p=false 恢复按月份实时计算。
func set_season_paused(p: bool) -> void:
	if p:
		_season_paused_amp = sin(deg_to_rad((month - 5) * 30.0)) * GameSettings.seasonal_amplitude \
			+ (GameSettings.mean_sst - 30.0)
	_season_paused = p


func seasonal_sst_amplitude() -> float:
	if _season_paused:
		return _season_paused_amp
	return sin(deg_to_rad((month - 5) * 30.0)) * GameSettings.seasonal_amplitude \
		+ (GameSettings.mean_sst - 30.0)
