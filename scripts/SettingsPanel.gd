extends Control
## 开始模拟的设置面板（原「模拟设置」面板）。从开始菜单点「开始模拟」后打开。
##
## 2026-11-22 用户要求：
##   · 游戏模式下拉：模拟单台 / 模拟多台 / 电影模式（电影模式是占位，还没实现）
##   · 新增「自动模式」勾选框（勾 = 自动，不勾 = 手动）
##   · 「风季模式」勾选框保留
##   · 右半侧按「下拉 + 自动 + 风季」组合**实时**说明这局会怎么跑
##   · 选中电影模式：右半侧不显示说明，改成「设置」按钮（打开应用设置）；
##     点「确认」不进游戏，只在底部提示「尚未实现」
##
## ⚠ 单台/多台真正生效的是 `Game.multi_mode`（Game.max_active_storms() 决定上限 1/6），
##   本面板只负责在进游戏前把它设好。

## 电影模式下点「设置」→ 由标题画面打开应用设置
signal settings_requested

enum PlayMode { SINGLE, MULTI, CINEMATIC }

@onready var mode_option: OptionButton = %ModeOption
@onready var auto_check: CheckBox = %AutoCheck
@onready var season_check: CheckBox = %SeasonCheck
@onready var desc_label: Label = %DescLabel
@onready var cinematic_settings_button: Button = %CinematicSettingsButton
@onready var confirm_button: Button = %ConfirmButton
@onready var cancel_button: Button = %CancelButton
@onready var hint_label: Label = %HintLabel

# 1.3.1-beta.3 stage1：主种子 + 起始日期（可复现性）
var seed_edit: LineEdit = null
var seed_random_button: Button = null
var start_month_spin: SpinBox = null
var start_day_spin: SpinBox = null
var preset_import_button: Button = null
var preset_dialog: FileDialog = null
var load_snapshot_button: Button = null
const ExperimentPresetClass := preload("res://scripts/ExperimentPreset.gd")
const TyphoonSimClass := preload("res://scripts/TyphoonSim.gd")

const GAME_SCENE := "res://GameRoot.tscn"

## 取消时回调（由开始菜单传入）
var on_cancel: Callable = Callable()


func _ready() -> void:
	_setup_play_modes()
	mode_option.item_selected.connect(_on_mode_selected)
	auto_check.toggled.connect(_on_check_toggled)
	season_check.toggled.connect(_on_check_toggled)
	cinematic_settings_button.pressed.connect(func() -> void: settings_requested.emit())
	confirm_button.pressed.connect(_on_confirm)
	cancel_button.pressed.connect(_on_cancel)
	_build_repro_rows()
	visible = false
	_update_description()


## 开始面板的「可复现性」行：主种子 LineEdit + 随机按钮；起始日期 月/日。
func _build_repro_rows() -> void:
	var left := mode_option.get_parent().get_parent() as VBoxContainer
	if left == null:
		return
	var seed_row := HBoxContainer.new()
	seed_row.name = "SeedRow"
	seed_row.add_theme_constant_override("separation", 8)
	var seed_label := Label.new()
	seed_label.text = "主种子"
	seed_row.add_child(seed_label)
	seed_edit = LineEdit.new()
	seed_edit.name = "SeedEdit"
	seed_edit.placeholder_text = "留空 = 每局随机"
	seed_edit.custom_minimum_size = Vector2(185, 0)
	seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seed_edit.text = str(GameSettings.master_seed_text)
	seed_edit.tooltip_text = "十进制整数；留空 = 每次新开局随机。此局实际主种子会显示在侧栏。"
	seed_edit.text_submitted.connect(func(_t: String) -> void: _update_description())
	seed_row.add_child(seed_edit)
	seed_random_button = Button.new()
	seed_random_button.text = "随机"
	seed_random_button.tooltip_text = "填入一个随机主种子"
	seed_random_button.pressed.connect(_on_seed_random_pressed)
	seed_row.add_child(seed_random_button)
	left.add_child(seed_row)
	# 起始日期
	var date_row := HBoxContainer.new()
	date_row.name = "StartDateRow"
	date_row.add_theme_constant_override("separation", 8)
	var date_label := Label.new()
	date_label.text = "起始日期"
	date_row.add_child(date_label)
	start_month_spin = SpinBox.new()
	start_month_spin.min_value = 1
	start_month_spin.max_value = 12
	start_month_spin.step = 1
	start_month_spin.value = clampi(GameSettings.start_month, 1, 12)
	start_month_spin.custom_minimum_size = Vector2(70, 0)
	start_month_spin.tooltip_text = "新一局开始的月份"
	start_month_spin.value_changed.connect(_on_start_date_changed)
	date_row.add_child(start_month_spin)
	date_row.add_child(_mini_label("月"))
	start_day_spin = SpinBox.new()
	start_day_spin.min_value = 1
	start_day_spin.max_value = Const.days_in_month(clampi(GameSettings.start_month, 1, 12), 1)
	start_day_spin.step = 1
	start_day_spin.value = clampi(GameSettings.start_day, 1, int(start_day_spin.max_value))
	start_day_spin.custom_minimum_size = Vector2(70, 0)
	start_day_spin.tooltip_text = "新一局开始的日（按公历当月天数）"
	start_day_spin.value_changed.connect(_on_start_date_changed)
	date_row.add_child(start_day_spin)
	date_row.add_child(_mini_label("日（公历）"))
	left.add_child(date_row)
	var preset_row := HBoxContainer.new()
	preset_row.name = "PresetRow"
	preset_row.add_theme_constant_override("separation", 8)
	preset_import_button = Button.new()
	preset_import_button.text = "导入预设…"
	preset_import_button.tooltip_text = "导入 .json 实验预设：恢复起始日期 / 海温偏移 / 固定季节 / 模式 / 主种子 / 路径点"
	preset_import_button.pressed.connect(_on_preset_import_pressed)
	preset_row.add_child(preset_import_button)
	left.add_child(preset_row)

	# 1.3.1-beta.5：读取进度 —— 从标题画面挪到「开始模拟」面板（用户要求）
	var load_row := HBoxContainer.new()
	load_row.name = "LoadSnapshotRow"
	load_row.add_theme_constant_override("separation", 8)
	load_snapshot_button = Button.new()
	load_snapshot_button.name = "LoadSnapshotButton"
	load_snapshot_button.text = "读取进度"
	load_snapshot_button.tooltip_text = "读取 saves/snapshot.json（主档损坏时会尝试 .bak 并提示）"
	load_snapshot_button.pressed.connect(_on_load_snapshot_pressed)
	load_row.add_child(load_snapshot_button)
	left.add_child(load_row)

func _on_preset_import_pressed() -> void:
	if preset_dialog == null:
		preset_dialog = FileDialog.new()
		preset_dialog.title = "导入实验预设 (.json)"
		preset_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		preset_dialog.access = FileDialog.ACCESS_FILESYSTEM
		preset_dialog.filters = PackedStringArray(["*.json ; 实验预设"])
		preset_dialog.current_dir = OS.get_executable_path().get_base_dir().path_join("saves").path_join("presets")
		preset_dialog.file_selected.connect(_on_preset_file_selected)
		add_child(preset_dialog)
	preset_dialog.popup_centered(Vector2i(760, 520))


func _on_preset_file_selected(path: String) -> void:
	var r := ExperimentPresetClass.import_file(path)
	if not bool(r.get("ok", false)):
		hint_label.text = "导入预设失败：" + str(r.get("error", ""))
		return
	var d: Dictionary = r["data"]
	ExperimentPresetClass.apply_settings(d)
	if seed_edit != null:
		seed_edit.text = str(d.get("seed", ""))
	if start_month_spin != null and start_day_spin != null:
		start_month_spin.value = int((d.get("start", {}) as Dictionary).get("month", 1))
		start_day_spin.value = int((d.get("start", {}) as Dictionary).get("day", 1))
	mode_option.select(1 if str(d.get("mode", "single")) == "multi" else 0)
	auto_check.set_pressed_no_signal(bool(d.get("auto", false)))
	season_check.set_pressed_no_signal(bool(d.get("season", false)))
	_update_description()
	hint_label.text = "已导入预设：%s" % path.get_file()
	if bool(r.get("from_backup", false)):
		hint_label.text += "（主文件损坏，使用了 .bak；请留意）"


func _mini_label(text_value: String) -> Label:
	var l := Label.new()
	l.text = text_value
	return l


func _on_seed_random_pressed() -> void:
	if seed_edit == null:
		return
	var r := RandomNumberGenerator.new()
	r.randomize()
	seed_edit.text = str(r.randi())
	hint_label.text = "已随机填一个主种子（未确认前不会生效）"


func _on_start_date_changed(_v: float) -> void:
	if start_month_spin == null or start_day_spin == null:
		return
	var m := clampi(int(round(start_month_spin.value)), 1, 12)
	start_day_spin.max_value = Const.days_in_month(m, 1)
	start_day_spin.value = clampf(start_day_spin.value, 1.0, start_day_spin.max_value)


## 下拉框三项：单台 / 多台 / 电影（item id 用本面板的 PlayMode 枚举，不复用 Game.Mode）
func _setup_play_modes() -> void:
	mode_option.clear()
	mode_option.add_item("模拟单台", PlayMode.SINGLE)
	mode_option.add_item("模拟多台", PlayMode.MULTI)
	mode_option.add_item("电影模式", PlayMode.CINEMATIC)


func open() -> void:
	# 每次打开回到默认（模拟单台 + 手动 + 非风季）
	mode_option.select(0)
	auto_check.set_pressed_no_signal(false)
	season_check.set_pressed_no_signal(false)
	hint_label.text = ""
	if seed_edit != null:
		seed_edit.text = str(GameSettings.master_seed_text)
	if start_month_spin != null:
		start_month_spin.value = clampi(GameSettings.start_month, 1, 12)
	if start_day_spin != null:
		start_day_spin.max_value = Const.days_in_month(clampi(GameSettings.start_month, 1, 12), 1)
		start_day_spin.value = clampf(float(GameSettings.start_day), 1.0, start_day_spin.max_value)
	_update_description()
	visible = true


func _selected_play_mode() -> int:
	var idx := mode_option.selected
	if idx < 0:
		return PlayMode.SINGLE
	return int(mode_option.get_item_id(idx))


func _on_mode_selected(_index: int) -> void:
	hint_label.text = ""
	_update_description()


func _on_check_toggled(_pressed: bool) -> void:
	hint_label.text = ""
	_update_description()


## 右半侧说明：按组合实时更新；电影模式换成「设置」按钮
func _update_description() -> void:
	var pm := _selected_play_mode()
	var cinematic := pm == PlayMode.CINEMATIC
	cinematic_settings_button.visible = cinematic
	desc_label.visible = not cinematic
	# 电影模式下两个勾选没有意义（模式还没实现），禁用
	auto_check.disabled = cinematic
	season_check.disabled = cinematic
	if cinematic:
		desc_label.text = ""
		return

	var auto := auto_check.button_pressed
	var season := season_check.button_pressed
	var lines := PackedStringArray()
	if pm == PlayMode.MULTI:
		lines.append("· 游戏模式：模拟多台 —— 同屏最多 %d 场台风；它们共用同一片海洋，先经过的台风会削弱后方的海温。" \
			% Const.MAX_ACTIVE_STORMS)
	else:
		lines.append("· 游戏模式：模拟单台 —— 同屏只模拟 1 场台风，这场结束（或点「停止模拟」）后才能投放下一场。")
	if auto:
		lines.append("· 自动模式：台风沿自动生成的路径移动并连续投放，不用手动画线。")
	else:
		lines.append("· 手动模式：点「添加台风」进入投放环节，在地图上左键标记路径点，再点「投放台风」。")
	if season:
		lines.append("· 风季模式：只模拟 12 个月（1月1日 → 12月31日），结束后结算并写入 ACE 存档；风季下「调整日期」被禁用。")
	else:
		lines.append("· 非风季：从 1月1日 起无限模拟，一年结束后回到 1月1日继续。")
	desc_label.text = "\n\n".join(lines)


func _on_confirm() -> void:
	if _selected_play_mode() == PlayMode.CINEMATIC:
		hint_label.text = "电影模式尚未实现，敬请期待（右半侧的「设置」已可用）"
		return
	var seed_text := ""
	if seed_edit != null:
		seed_text = seed_edit.text.strip_edges()
	if seed_text != "" and not seed_text.is_valid_int():
		hint_label.text = "主种子必须是十进制整数，或留空（每局自动随机）"
		return
	if seed_text != "" and seed_text.to_int() < 0:
		hint_label.text = "主种子请填非负整数（或留空随机）"
		return
	GameSettings.set_master_seed_text(seed_text)
	if start_month_spin != null and start_day_spin != null:
		var m := clampi(int(round(start_month_spin.value)), 1, 12)
		var d := clampi(int(round(start_day_spin.value)), 1, Const.days_in_month(m, 1))
		GameSettings.start_month = m
		GameSettings.start_day = d
	Game.multi_mode = (_selected_play_mode() == PlayMode.MULTI)
	Game.auto_mode = auto_check.button_pressed
	Game.season_mode = season_check.button_pressed
	visible = false
	_start_game_with_loading()


## 加载遮罩 + 分帧预加载，避免点确认后窗口卡住
func _start_game_with_loading() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 200
	var shade := ColorRect.new()
	shade.color = Color(0.0, 0.0, 0.0, 0.65)
	# 隐藏标题画面 UI，保留背景 Sprite2D
	for ch in get_tree().current_scene.get_children():
		if ch is Control:
			ch.visible = false
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(shade)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(center)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(460, 150)
	center.add_child(card)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 14)
	card.add_child(v)
	var title := Label.new()
	title.text = "正在加载资源包…"
	title.add_theme_font_size_override("font_size", 22)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	var bar := ProgressBar.new()
	bar.custom_minimum_size = Vector2(400, 24)
	bar.max_value = 100.0
	bar.show_percentage = false
	bar.value = 0.0
	v.add_child(bar)
	var pct := Label.new()
	pct.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pct.text = "0%"
	v.add_child(pct)
	get_tree().current_scene.add_child(layer)
	await get_tree().process_frame

	# 预加载步骤（分帧跑，进度条按步推进）。
	# ⚠ 2026-12-06 用户要求：**模拟音乐必须等资源包真正加载完再播**。
	#   以前这里第 5 步就 MusicManager.play_sim()（进度才 83%、遮罩还没消失，
	#   后面的 GameRoot.tscn 加载还在跑）→ 听着像「进度条刚开始就放歌」。
	#   现在删掉这一步，统一由切场景后的 GameRoot._ready() 播（见 GameRoot.gd 第 64 行）：
	#   遮罩随旧场景销毁、新场景 _ready 即开始播 → 正好是「加载完成后」。
	var steps: Array[Callable] = [
		func(): ResourcePacks.load_meta(GameSettings.icon_pack),
		func(): ResourcePacks.load_fonts(GameSettings.icon_pack),
		func(): ResourcePacks.load_effects(GameSettings.icon_pack),
		func(): ResourcePacks.load_options(GameSettings.icon_pack),
		func(): load("res://GameRoot.tscn"),
	]
	var scene: PackedScene = null
	for i in steps.size():
		await get_tree().process_frame
		var val: Variant = steps[i].call()
		if val is PackedScene:
			scene = val
		bar.value = float(i + 1) / float(steps.size()) * 100.0
		pct.text = "%d%%" % int(bar.value)
		await get_tree().process_frame
	await get_tree().process_frame
	# 音乐不在这里播：下拉场景后由 GameRoot._ready() 调 MusicManager.play_sim()（= 加载完成之后）
	if scene != null:
		get_tree().change_scene_to_packed(scene)
	else:
		get_tree().change_scene_to_file(GAME_SCENE)


func _on_cancel() -> void:
	visible = false
	Game.pending_preset_paths.clear()
	if on_cancel.is_valid():
		on_cancel.call()


## 1.3.1-beta.5：读取进度（原标题画面按钮 → 开始模拟面板）
func _on_load_snapshot_pressed() -> void:
	var path := Game.save_path_absolute().get_base_dir().path_join("snapshot.json")
	var r := TyphoonSimClass.read_snapshot_file(path)
	if not bool(r.get("ok", false)):
		hint_label.text = "读取进度失败：" + str(r.get("error", ""))
		return
	Game.pending_snapshot = r.get("data", {})
	Game.pending_snapshot_warning = str(r.get("error", "")) if bool(r.get("from_backup", false)) else ""
	get_tree().change_scene_to_file("res://GameRoot.tscn")
