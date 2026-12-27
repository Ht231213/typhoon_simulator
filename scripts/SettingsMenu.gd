extends Control
## 设置界面：选项卡式（预设 / 视频 / 音频 / 模拟 / 导出），比窗口略小的半透明框，
## 顶部选项卡、底部「返回」。
##
## 改动是「即时生效 + 立即落盘」，没有确定/取消（只有「返回」）。
##
## 两种用法都支持：
##   ① 场景里放一个实例（主菜单用），调用 open()
##   ② 运行时 load(...).instantiate() 再加进树（ESC 菜单用）
## 本节点 process_mode = ALWAYS，所以 ESC 全暂停（get_tree().paused）时也能操作。
##
## ⚠ 2026-10-30 用户要求（A4）：
##   · 新增「预设」页 = 方案（图标+特效+音效，A3 一起换）+「170kt+ 亮蓝扩展」勾选 + 风速单位
##   · 「视频」页只留全屏；「模拟设置」只留模拟参数（单位已挪到预设页）

@onready var tab_bar: TabBar = %TabBar
@onready var pages: TabContainer = %Pages

## 视频页附加控件：禁用圆滑路径线（性能优化）
func _build_video_page() -> void:
	var video_page: Control = pages.get_node_or_null("视频")
	if video_page == null:
		return
	disable_smooth_check = CheckBox.new()
	disable_smooth_check.text = "禁用圆滑路径线（性能优化）"
	disable_smooth_check.custom_minimum_size = Vector2(200, 44)
	disable_smooth_check.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	disable_smooth_check.add_theme_font_size_override("font_size", 19)
	disable_smooth_check.tooltip_text = "路径超过 30 段后如果卡顿，勾选此项改为折线显示（也更快）"
	# 全局统一勾选框图标（与主界面「跟随」等一致）
	disable_smooth_check.add_theme_constant_override("h_separation", 8)
	disable_smooth_check.toggled.connect(_on_disable_smooth_toggled)
	video_page.add_child(disable_smooth_check)


## 视频页：禁用圆滑路径线 → 立即生效 + 落盘（2026-11-22 性能选项）
func _on_disable_smooth_toggled(pressed: bool) -> void:
	GameSettings.set_disable_smooth_track(pressed)


## 视频页：窗口大小下拉（2026-11-22 用户要求；替代原来的「全屏显示」勾选框）
@onready var window_size_option: OptionButton = %WindowSizeOption
@onready var window_size_hint: Label = %WindowSizeHint
## 视频页：禁用圆滑路径线（性能优化，2026-11-22；代码建，和模拟/导出页勾选框同主题）
var disable_smooth_check: CheckBox = null

@onready var music_slider: HSlider = %MusicSlider
@onready var music_value: Label = %MusicValue
@onready var sfx_slider: HSlider = %SfxSlider
@onready var sfx_value: Label = %SfxValue

@onready var back_button: Button = %BackButton
@onready var hint_label: Label = %HintLabel

## 「预设」页的控件（用代码建，避免手改 .tscn）
## 2026-11-05 起：三个下拉合成一个「方案」（= 一个 zip 方案包）
## 2026-11-10 用户要求：改回**原生 OptionButton 下拉框**（之前是折叠行内列表）
var pack_option: OptionButton = null
## 方案下拉框右侧的「数据包版本不兼容」提示（只在当前包版本不兼容时显示）
var pack_warn: Label = null
## 扫描到的方案包名（下拉项顺序 = 这个数组，item id = 下标）
var _pack_names: Array[String] = []
var unit_option: OptionButton = null
## 「启用等级扩展图标」勾选框（用户 2026-11-07）
var tier_variants_check: CheckBox = null

## 数据包版本不兼容时：整个下拉框 + 右侧提示都用**半透明黄**（用户 2026-11-10）
const PACK_WARN_TEXT := "资源包版本不兼容"
const PACK_WARN_COLOR := Color(1.0, 0.85, 0.2, 0.55)

## 「导出」页的图片导出器（1.3 ④，2026-11-22 从侧栏搬进设置）
const TrackExporterClass := preload("res://scripts/TrackExporter.gd")
## 分组蓝框统一样式（恢复 1.2.0 dd215c9 的 StyleBoxFlat_best；5 个分组共用）
const SettingsStyleClass := preload("res://scripts/SettingsStyle.gd")
const ResourcePacksClass := preload("res://scripts/ResourcePacks.gd")
## 最佳路径默认导出目录名（游戏根目录下）
const BEST_TRACK_DIR_NAME := "BestTrack"
## 「导出方式」下拉的显示文字。值由 `GameSettings.BEST_TRACK_FORMATS` 决定，
## 顺序必须一致（`_setup_best_track_format_options` 按格式值遍历）。
const FORMAT_LABELS := {
	"noaa": "NOAA（IBTrACS）",
	"cma": "CMA（中国气象局）",
}

## 关闭时的回调（由打开方注入）
var on_closed: Callable = Callable()

## 「模拟」页组件实例（1.1.0）。只放**可调参数**，不含模式选项。
var sim_settings: Node = null

## ── 「导出」页控件（2026-11-22）──
## 路径图片导出按钮 + 状态文字
var export_button: Button = null
var export_status: Label = null
## 最佳路径数据集（从 SimSettings 搬来）
var best_track_check: CheckBox = null
var best_track_format_option: OptionButton = null
var best_track_format_label: Label = null
var best_track_dir_label: Label = null
## 模拟参数重置（只重置 config/simulation.cfg，不动 GameSettings）
var reset_config_button: Button = null
var reset_config_confirm: ConfirmationDialog = null
var export_reset_hint: Label = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false

	_build_data_page()
	_build_sim_page()
	_build_export_page()
	_build_video_page()
	# 页序：数据包、模拟、视频、音频、导出
	for title in ["资源包", "模拟", "视频", "音频", "导出"]:
		var node := pages.get_node_or_null(title)
		if node != null:
			pages.move_child(node, pages.get_child_count() - 1)
	# 再按顺序逐个移到前面对应位置
	for i in 5:
		var title2: String = ["资源包", "模拟", "视频", "音频", "导出"][i]
		var node2 := pages.get_node_or_null(title2)
		if node2 != null:
			pages.move_child(node2, i)

	# 用外置 TabBar 控制 TabContainer：同步标签数量 + 标题，再藏掉 TabContainer 自带的标签条
	pages.tabs_visible = false
	tab_bar.tab_count = pages.get_tab_count()
	for i in pages.get_tab_count():
		tab_bar.set_tab_title(i, pages.get_tab_title(i))
	tab_bar.tab_changed.connect(_on_tab_changed)
	pages.current_tab = 0
	tab_bar.current_tab = 0

	_setup_window_sizes()
	music_slider.value_changed.connect(_on_music_changed)
	sfx_slider.value_changed.connect(_on_sfx_changed)
	back_button.pressed.connect(close)


# ============================ 视频页：窗口大小（2026-11-22） ============================

## 下拉项 = GameSettings.WINDOW_PRESETS + 末尾「全屏」；当前屏幕放不下的档置灰
func _setup_window_sizes() -> void:
	window_size_option.clear()
	for i in GameSettings.WINDOW_PRESETS.size():
		window_size_option.add_item(GameSettings.window_size_label(i), i)
	window_size_option.add_item(GameSettings.window_size_label(GameSettings.WINDOW_FULLSCREEN_INDEX),
		GameSettings.WINDOW_FULLSCREEN_INDEX)
	window_size_option.item_selected.connect(_on_window_size_selected)


## 打开设置时：按当前档位选中；放不下的档置灰并写 tooltip
func _refresh_window_size_option() -> void:
	for i in window_size_option.item_count:
		var idx: int = int(window_size_option.get_item_id(i))
		var fits: bool = GameSettings.window_size_fits(idx)
		window_size_option.set_item_disabled(i, not fits)
		window_size_option.set_item_tooltip(i,
			"" if fits else "当前屏幕放不下（可用区高度需 ≥ 窗口高 + 标题栏）")
	var cur := GameSettings.window_size_index
	if cur < 0:
		cur = GameSettings.best_window_size_index()
	# 玩家可能自己拖拽窗口改了大小：按**实际窗口尺寸**优先匹配档位，避免下拉显示过期
	if DisplayServer.window_get_mode() != DisplayServer.WINDOW_MODE_FULLSCREEN:
		var win := DisplayServer.window_get_size()
		for i in GameSettings.WINDOW_PRESETS.size():
			var p: Dictionary = GameSettings.WINDOW_PRESETS[i]
			if int(p["w"]) == win.x and int(p["h"]) == win.y:
				cur = i
				break
	for i in window_size_option.item_count:
		if int(window_size_option.get_item_id(i)) == cur:
			window_size_option.select(i)
			break
	window_size_hint.text = "当前窗口：%d × %d px（选「全屏」可全屏；更大的档位需要更大的显示器）" % [
		DisplayServer.window_get_size().x, DisplayServer.window_get_size().y]


## 选中窗口大小：立刻生效 + 落盘（GameSettings 会处理屏幕放不下时退回最大可放档）
func _on_window_size_selected(index: int) -> void:
	if index < 0 or index >= window_size_option.item_count:
		return
	var idx: int = int(window_size_option.get_item_id(index))
	GameSettings.set_window_size_index(idx)
	_refresh_window_size_option()


# ============================ 构建各页 ============================

## 新建一个可滚动页（TabContainer 用直接子节点的名字当标签标题，所以 scroll 必须叫标题名）
func _new_scroll_page(title: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = title
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.clip_contents = true        # 内容超长时别画到相邻 UI 上
	scroll.follow_focus = true         # Tab 键跳到看不见的控件时自动滚过去
	pages.add_child(scroll)
	var page := VBoxContainer.new()
	page.name = "Page"
	page.add_theme_constant_override("separation", 8)
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(page)
	return page


## 一行「标签 + 下拉」
func _add_option_row(page: VBoxContainer, label_text: String, tooltip: String) -> OptionButton:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	page.add_child(row)
	var lbl := Label.new()
	lbl.custom_minimum_size = Vector2(130, 0)
	lbl.add_theme_font_size_override("font_size", 19)
	lbl.text = label_text
	row.add_child(lbl)
	var opt := OptionButton.new()
	# 用户 2026-10-31：控件不用占满横向，200 px 足够（和最佳路径的选择框一致）
	opt.custom_minimum_size = Vector2(200, 44)
	opt.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	opt.add_theme_font_size_override("font_size", 19)
	opt.tooltip_text = tooltip
	row.add_child(opt)
	return opt


## 预设页：**方案**（一个 zip = 图标 + 登陆特效 + 登陆音效）+ 单位
## ⚠ 用户 2026-11-05：三个下拉合成一个；白色阶段勾选删除；版面不要介绍性文字。
func _build_preset_page() -> void:
	var page := _new_scroll_page("预设")

	# 方案选择：**原生下拉框**（用户 2026-11-10 要求改回 OptionButton）
	var pack_row := HBoxContainer.new()
	pack_row.add_theme_constant_override("separation", 14)
	page.add_child(pack_row)
	var pack_label := Label.new()
	pack_label.custom_minimum_size = Vector2(130, 0)
	pack_label.add_theme_font_size_override("font_size", 19)
	pack_label.text = "方案"
	pack_row.add_child(pack_label)
	pack_option = OptionButton.new()
	# 用户 2026-10-31：控件不用占满横向，200 px 足够（和最佳路径的选择框一致）
	pack_option.custom_minimum_size = Vector2(200, 44)
	pack_option.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	pack_option.add_theme_font_size_override("font_size", 19)
	pack_option.tooltip_text = "方案包（assets/icons/<名字>/）：图标、登陆特效、音效都从里面取"
	pack_option.item_selected.connect(_on_pack_selected)
	pack_row.add_child(pack_option)
	# ⚠ 用户 2026-11-10：版本不兼容时，在下拉框**正右方**（间距 14 px，远小于 150 px）显示提示
	pack_warn = Label.new()
	pack_warn.text = PACK_WARN_TEXT
	pack_warn.visible = false
	pack_warn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	pack_warn.add_theme_font_size_override("font_size", 17)
	pack_warn.add_theme_color_override("font_color", PACK_WARN_COLOR)
	pack_row.add_child(pack_warn)
	_refresh_pack_options()

	tier_variants_check = CheckBox.new()
	tier_variants_check.text = "启用等级扩展图标"
	tier_variants_check.custom_minimum_size = Vector2(200, 44)
	tier_variants_check.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	tier_variants_check.add_theme_font_size_override("font_size", 19)
	tier_variants_check.tooltip_text = "使用素材里的 +/- 变体图标（方案包里有扩展档位变体时可用）"
	tier_variants_check.toggled.connect(_on_tier_variants_toggled)
	page.add_child(tier_variants_check)

	# 分组蓝框：方案（含扩展图标）——恢复 1.2.0 样式
	page.add_child(SettingsStyleClass.group_box("方案", [pack_row, tier_variants_check]))

	unit_option = _add_option_row(page, "单位", "风速显示单位")
	for unit in TyphoonSim.WIND_UNITS:
		unit_option.add_item(unit)
	unit_option.item_selected.connect(_on_unit_selected)

	# 预设页放第一个（TabContainer 里第 0 个）
	pages.move_child(pages.get_child(pages.get_child_count() - 1), 0)


## 重新扫描方案包并重建下拉项（用户新放文件夹立刻可见）。
## 版本不兼容的方案：下拉项文字后加 ⚠；**当前选中的**不兼容包 → 下拉框整体半透明黄 + 右侧提示。
func _refresh_pack_options() -> void:
	if pack_option == null:
		return
	_pack_names = GameSettings.pack_options()
	pack_option.clear()
	for i in _pack_names.size():
		var item_name := _pack_names[i]
		pack_option.add_item(item_name + (" ⚠" if _pack_mismatch(item_name) else ""), i)
	if pack_option != null:
		pack_option.select(_current_pack_index())
	pack_option.disabled = _pack_names.is_empty()
	_apply_pack_warning(_selected_pack_mismatch())


## 某个方案包是否「版本不兼容」（内置方案永远兼容）
static func _pack_mismatch(pack_name: String) -> bool:
	return not GameSettings.is_builtin_pack(pack_name) and not ResourcePacksClass.version_ok(pack_name)


## 当前加载中的方案是否版本不兼容（不在列表里 → 当兼容处理）
func _selected_pack_mismatch() -> bool:
	var current := GameSettings.icon_pack
	if not _pack_names.has(current):
		return false
	return _pack_mismatch(current)


## 版本不兼容提示：整个下拉框染半透明黄（字色 + 各状态底框/边框），右侧提示文字可见。
## 兼容时移除所有覆盖，恢复主题默认外观（用户 2026-11-10）
func _apply_pack_warning(on: bool) -> void:
	if pack_option == null:
		return
	const COLOR_SLOTS: Array[String] = [
		"font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]
	const STYLE_SLOTS: Array[String] = ["normal", "hover", "pressed", "focus"]
	if on:
		for slot in COLOR_SLOTS:
			pack_option.add_theme_color_override(slot, PACK_WARN_COLOR)
		var box := StyleBoxFlat.new()
		box.bg_color = Color(1.0, 0.85, 0.2, 0.18)     # 半透明黄底
		box.border_color = PACK_WARN_COLOR
		box.set_border_width_all(2)
		box.set_corner_radius_all(4)
		for slot in STYLE_SLOTS:
			pack_option.add_theme_stylebox_override(slot, box)
	else:
		for slot in COLOR_SLOTS:
			pack_option.remove_theme_color_override(slot)
		for slot in STYLE_SLOTS:
			pack_option.remove_theme_stylebox_override(slot)
	if pack_warn != null:
		pack_warn.visible = on


## 当前选中的方案索引（找不到 = 0）
func _current_pack_index() -> int:
	var i := _pack_names.find(GameSettings.icon_pack)
	return maxi(i, 0)


## 模拟页（2026-11-22 原「模拟设置」页改名为「模拟」）：只放可调参数，不含模式选项
func _build_sim_page() -> void:
	# ⚠ 外面包一层 ScrollContainer（2026-10-17，用户报「内容被裁掉」）：
	#   TabContainer 的高度是场景里定死的，而它的**最小高度**取自「当前页的最小高度」。
	#   模拟页内容较多，直接当 Pages 的子节点会把 Pages 的最小高度顶高，
	#   于是矮窗口时 VBox 只能按最小值排 → 整页把「返回」按钮顶出屏幕。
	var page := _new_scroll_page("模拟")
	sim_settings = load("res://SimSettings.tscn").instantiate()
	page.add_child(sim_settings)
	sim_settings.setup(true, Game.season_mode)
	sim_settings.settings_changed.connect(_on_sim_settings_changed)


# ============================ 「导出」页（2026-11-22） ============================
# 用户要求：把「路径图片导出」和「最佳路径数据集」两组从「模拟」页挪到新的「导出」页。
# 路径图片导出：和 ESC 暂停菜单的「导出图片」是同一个功能，两个入口。

## 一行的分区小标题（「── 路径图片导出 ──」这种）
func _section_label(text_value: String) -> Label:
	var lbl := Label.new()
	lbl.text = text_value
	lbl.add_theme_font_size_override("font_size", 17)
	lbl.add_theme_color_override("font_color", Color(0.72, 0.74, 0.78))
	return lbl


## 一行灰色小字（说明 / 路径）
func _hint_text(text_value: String) -> Label:
	var lbl := Label.new()
	lbl.text = text_value
	lbl.add_theme_font_size_override("font_size", 14)
	lbl.add_theme_color_override("font_color", Color(0.62, 0.65, 0.70))
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return lbl


func _build_export_page() -> void:
	var page := _new_scroll_page("导出")

	# ── ① 路径图片导出（蓝框分组，恢复 1.2.0 样式） ──
	var export_row := HBoxContainer.new()
	export_row.add_theme_constant_override("separation", 14)
	export_button = Button.new()
	export_button.custom_minimum_size = Vector2(240, 48)
	export_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	export_button.add_theme_font_size_override("font_size", 20)
	export_button.text = "导出图片"
	export_button.tooltip_text = "把地图 + 本局已结束台风的路径合并导出成一张 PNG 图片"
	export_button.pressed.connect(_on_export_pressed)
	export_row.add_child(export_button)
	export_status = Label.new()
	export_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	export_status.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	export_status.add_theme_font_size_override("font_size", 15)
	export_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	export_row.add_child(export_status)
	var export_hint := _hint_text("导出目录：%s" % _export_image_dir())
	page.add_child(SettingsStyleClass.group_box("路径图片导出", [export_row, export_hint]))

	# ── ② 最佳路径数据集（从「模拟」页搬来；蓝框分组） ──
	best_track_check = CheckBox.new()
	best_track_check.text = "最佳路径数据集"
	best_track_check.custom_minimum_size = Vector2(200, 44)
	best_track_check.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	best_track_check.add_theme_font_size_override("font_size", 19)
	best_track_check.tooltip_text = "把每场台风的路径点、强度、时间记录成数据集，用来和真实最佳路径做对比。"
	best_track_check.toggled.connect(_on_best_track_toggled)

	var fmt_row := HBoxContainer.new()
	fmt_row.add_theme_constant_override("separation", 14)
	best_track_format_label = Label.new()
	best_track_format_label.custom_minimum_size = Vector2(130, 0)
	best_track_format_label.add_theme_font_size_override("font_size", 19)
	best_track_format_label.text = "导出方式"
	fmt_row.add_child(best_track_format_label)
	best_track_format_option = OptionButton.new()
	best_track_format_option.custom_minimum_size = Vector2(200, 44)
	best_track_format_option.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	best_track_format_option.add_theme_font_size_override("font_size", 19)
	best_track_format_option.tooltip_text = "导出的文件格式：NOAA 是 IBTrACS（国际通用），CMA 是中国气象局格式。两种格式共用同一份轨迹数据。"
	best_track_format_option.item_selected.connect(_on_best_track_format_selected)
	fmt_row.add_child(best_track_format_option)
	best_track_dir_label = _hint_text("导出目录：%s" % _default_best_track_dir())
	page.add_child(SettingsStyleClass.group_box("最佳路径数据集",
		[best_track_check, fmt_row, best_track_dir_label]))

	# ── ③ 模拟参数重置（只重置 simulation.cfg，重启游戏后生效；不碰 GameSettings）──
	reset_config_button = Button.new()
	reset_config_button.custom_minimum_size = Vector2(320, 44)
	reset_config_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	reset_config_button.add_theme_font_size_override("font_size", 18)
	reset_config_button.text = "重新导出设置文件（重置模拟参数）"
	reset_config_button.tooltip_text = "把 config/simulation.cfg 恢复为默认值；窗口/音量/图标方案不受影响。物理参数重启游戏后生效。"
	reset_config_button.pressed.connect(_on_reset_config_pressed)
	export_reset_hint = _hint_text("模拟参数修改重启游戏后生效；重置不会改动窗口/音量/图标方案")
	page.add_child(SettingsStyleClass.group_box("模拟参数", [reset_config_button, export_reset_hint]))
	reset_config_confirm = ConfirmationDialog.new()
	reset_config_confirm.title = "重置模拟参数"
	reset_config_confirm.dialog_text = "将把 config/simulation.cfg 恢复为默认值。\n物理/藤原/合并参数会在重启游戏后生效，当前这次运行继续使用旧值。\n窗口、音量、图标方案不会被改动。"
	reset_config_confirm.ok_button_text = "确认重置"
	reset_config_confirm.cancel_button_text = "取消"
	reset_config_confirm.confirmed.connect(_on_reset_config_confirmed)
	add_child(reset_config_confirm)

	_setup_best_track_format_options()


## 「导出方式」下拉：顺序/允许值以 `GameSettings.BEST_TRACK_FORMATS` 为唯一真源，
## item 的 id 就是数组下标（选中后按 `BEST_TRACK_FORMATS[index]` 换回字符串）。
func _setup_best_track_format_options() -> void:
	if best_track_format_option == null:
		return
	best_track_format_option.clear()
	var idx := 0
	for fmt in GameSettings.BEST_TRACK_FORMATS:
		best_track_format_option.add_item(FORMAT_LABELS.get(fmt, fmt), idx)
		idx += 1


## 打开设置 / 改动后同步「导出」页：按钮可用性、勾选值、下拉值、目录文字
func _refresh_export_page() -> void:
	if export_button == null:
		return
	best_track_check.set_pressed_no_signal(GameSettings.best_track_enabled)
	_update_best_track_controls()

	var pl := _game_path_layer()
	var can: bool = pl != null and pl.has_archived_tracks()
	export_button.disabled = not can
	export_button.text = "导出图片"
	if can:
		export_button.tooltip_text = "把地图 + 本局已结束台风的路径合并导出成一张 PNG 图片"
		if export_status != null and export_status.text == "":
			export_status.text = "可导出：本局已有已结束的台风"
	else:
		export_button.tooltip_text = "还没有可导出的路径"
		if export_status != null:
			export_status.text = ("进游戏后才可用" if pl == null else "还没有已结束的台风")


## 勾选「最佳路径数据集」才允许改导出方式；风季模式下也保持可改（非作弊项）
func _update_best_track_controls() -> void:
	if best_track_check == null:
		return
	var on := best_track_check.button_pressed
	best_track_format_option.disabled = not on
	best_track_format_label.modulate = Color(1, 1, 1, 1) if on else Color(1, 1, 1, 0.45)
	var fmt_idx: int = GameSettings.BEST_TRACK_FORMATS.find(GameSettings.best_track_format)
	best_track_format_option.select(maxi(fmt_idx, 0))


## 当前场景里的路径层（进游戏后才存在；标题画面 = null → 导出按钮禁用）
func _game_path_layer() -> PathLayer:
	var scene := get_tree().current_scene
	var pl := _path_layer_in(scene)
	if pl != null:
		return pl
	# 兜底：从自己往上找最近一个含 PathLayer 的祖先
	# （ESC 菜单/测试探针里当前场景可能不是 GameRoot）
	var n := get_parent()
	while n != null:
		pl = _path_layer_in(n)
		if pl != null:
			return pl
		n = n.get_parent()
	return null


func _path_layer_in(root: Node) -> PathLayer:
	if root == null:
		return null
	return root.get_node_or_null("View/TopRow/MapArea/MapLayer/PathLayer") as PathLayer


## 路径图片导出目录：<游戏根>/导出图片（和 TrackExporter 保持一致）
func _export_image_dir() -> String:
	if OS.has_feature("template"):
		return OS.get_executable_path().get_base_dir().path_join("导出图片")
	return ProjectSettings.globalize_path("res://").path_join("导出图片")


## 最佳路径默认导出目录 = <游戏根>/BestTrack。
## ⚠ 「游戏根」在两种运行方式下不是同一个地方：
##   · 编辑器 / 直接跑工程：`res://` 就是工程根，可写
##   · 导出成 exe：`res://` 在 PCK 里**只读**，必须写到 exe 所在目录
func _default_best_track_dir() -> String:
	var base := ""
	if OS.has_feature("template"):
		base = OS.get_executable_path().get_base_dir()
	else:
		base = ProjectSettings.globalize_path("res://")
	return base.path_join(BEST_TRACK_DIR_NAME)


## 「导出图片」按钮：导出后把结果写在本页状态行 + 底部 Hint（与 ESC 菜单同功能）
func _on_export_pressed() -> void:
	if export_button == null or export_button.disabled:
		return
	var pl := _game_path_layer()
	if pl == null:
		export_status.text = "导出失败：进游戏后才可用"
		return
	export_button.disabled = true
	export_button.text = "导出中…"
	export_status.text = "正在导出…"
	var exporter: RefCounted = TrackExporterClass.new()
	var msg: String = await exporter.export_png(self, pl)
	export_button.text = "导出图片"
	_refresh_export_page()
	export_status.text = msg if msg != "" else "导出失败：本局还没有已结束的台风"
	hint_label.text = export_status.text


## 最佳路径数据集：立即生效 + 落盘（与「模拟」页的其它设置同一套持久化）
func _on_best_track_toggled(pressed: bool) -> void:
	GameSettings.best_track_enabled = pressed
	_update_best_track_controls()
	_on_sim_settings_changed()


## 导出方式：切格式**不清空已有轨迹**（采样与格式无关，一年只在年底写一次文件，
## 所以整份文件必然用切换后的格式；跨年延后写的那种边角也用新格式，可接受）。
func _on_best_track_format_selected(index: int) -> void:
	var formats: Array[String] = GameSettings.BEST_TRACK_FORMATS
	if index < 0 or index >= formats.size():
		return
	if GameSettings.best_track_format == formats[index]:
		return
	GameSettings.best_track_format = formats[index]
	_on_sim_settings_changed()


func _on_tab_changed(index: int) -> void:
	pages.current_tab = index


## 「模拟设置」改动：落盘 + 广播，让 TyphoonSim 等重同步（如最佳路径开关）
func _on_sim_settings_changed() -> void:
	GameSettings.commit()
	GameSettings.changed.emit()


# ============================ 打开 / 同步 ============================

## 打开设置界面：先把控件同步到当前设置值
func open() -> void:
	# 视频页：窗口大小下拉（每次打开按当前窗口重新判断哪些档位放得下）
	_refresh_window_size_option()
	if disable_smooth_check != null:
		disable_smooth_check.set_pressed_no_signal(GameSettings.disable_smooth_track)
	music_slider.set_value_no_signal(GameSettings.music_volume * 100.0)
	sfx_slider.set_value_no_signal(GameSettings.sfx_volume * 100.0)
	_refresh_volume_labels()

	# 音乐滑块：方案包里有任何 music.* ID 才显示（用户 2026-11-06）
	var music_row := music_slider.get_parent() as Control
	if music_row != null:
		music_row.visible = MusicManager.has_music()

	# 预设页：方案包（每次打开重新扫，能看到用户新放的文件夹）
	_refresh_pack_options()
	# 每次打开都从已保存状态重建资源包页，丢弃上次未应用的 pending
	_data_pending_options.clear()
	_data_pending_fonts.clear()
	_data_dirty = false
	_data_selected_pack = str(GameSettings.icon_pack)
	_data_selection_active = true
	_update_apply_button()
	_refresh_data_page()
	# Legacy tier_variants checkbox is gone (preset tab removed).
	if tier_variants_check != null:
		tier_variants_check.visible = _tier_variants_available()
	if unit_option != null:
		unit_option.select(clampi(int(GameSettings.wind_unit_index), 0, TyphoonSim.WIND_UNITS.size() - 1))

	# 导出页：按钮可用性 / 最佳路径选项（每次打开重算）
	_refresh_export_page()

	# 回到第一个选项卡。用 tab_count 判断，避免标签还没同步时报越界
	if tab_bar.tab_count > 0:
		tab_bar.current_tab = 0
	if pages.get_tab_count() > 0:
		pages.current_tab = 0
	# ⚠ 这里**不再**写任何「已保存到 …」之类的样板提示文字（用户要求去掉）。
	hint_label.text = ""
	visible = true


func _refresh_volume_labels() -> void:
	music_value.text = "%d%%" % int(roundf(music_slider.value))
	sfx_value.text = "%d%%" % int(roundf(sfx_slider.value))


# ============================ 各控件回调 ============================
# 全部都「即时生效 + 立即保存」，所以没有确定/取消按钮，只有一个「返回」。

func _on_music_changed(value: float) -> void:
	GameSettings.set_music_volume(value / 100.0)
	_refresh_volume_labels()


func _on_sfx_changed(value: float) -> void:
	GameSettings.set_sfx_volume(value / 100.0)
	_refresh_volume_labels()


## 当前方案是否支持 +/− 变体（内置 Default 方案不显示勾选框）
func _tier_variants_available() -> bool:
	# 只在作者于 index.json 声明 tier_variants=true、且包里真有变体 ID 时显示
	return ResourcePacksClass.has_tier_variants(GameSettings.icon_pack)


func _on_tier_variants_toggled(pressed: bool) -> void:
	GameSettings.set_tier_variants(pressed)


## 方案包：立即生效 + 落盘；版本不兼容的包 → 下拉框变半透明黄 + 右侧提示
func _on_pack_selected(index: int) -> void:
	if index < 0 or index >= _pack_names.size():
		return
	GameSettings.set_icon_pack(_pack_names[index])
	_apply_pack_warning(_selected_pack_mismatch())
	if tier_variants_check != null:
		tier_variants_check.visible = _tier_variants_available()


## 风速单位：只影响显示，立即落盘
func _on_unit_selected(index: int) -> void:
	GameSettings.set_wind_unit_index(index)
	GameSettings.changed.emit()


# ============================ 关闭 ============================

## 「返回」按钮：改动早就保存了，这里只关掉界面
func close() -> void:
	# 关闭即丢弃所有未应用的 pending
	_data_pending_options.clear()
	_data_pending_fonts.clear()
	_data_dirty = false
	_update_apply_button()
	visible = false
	if on_closed.is_valid():
		on_closed.call()


## ESC 等同于点「返回」
func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_cancel"):
		close()
		get_viewport().set_input_as_handled()


## 重置模拟参数：只写 config/simulation.cfg，不 reload 当前局（需重启游戏生效）
func _on_reset_config_pressed() -> void:
	if reset_config_confirm != null:
		reset_config_confirm.popup_centered(Vector2i(460, 220))


func _on_reset_config_confirmed() -> void:
	var ok := GameConfig.reset_to_defaults()
	if export_reset_hint != null:
		export_reset_hint.text = "模拟参数已重置（默认模板 config/simulation_defaults.cfg）：重启游戏后生效" if ok \
			else "重置失败：无法写入 config/simulation.cfg"
	if hint_label != null:
		hint_label.text = "模拟参数已重置，重启游戏后生效（窗口/音量/图标方案未改动）"

# ------------------------- 数据包页（新格式） -------------------------
var _data_selected_pack := ""
var _data_selection_active := false
var _data_pack_list: VBoxContainer = null
var _data_preview: VBoxContainer = null
var _data_options: VBoxContainer = null
var _data_status: Label = null
var _data_hover_pack := ""
var _data_options_title: Label = null
var _data_applied_box: VBoxContainer = null
var _data_options_sep: HSeparator = null
var _data_options_scroll: ScrollContainer = null


var _data_apply_button: Button = null
var _data_version_label: Label = null
var _data_dirty := false
var _data_pending_options: Dictionary = {}
var _data_pending_fonts: Dictionary = {}


func _build_data_page() -> void:
	var page := VBoxContainer.new()
	page.name = "资源包"
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pages.add_child(page)
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 18)
	page.add_child(row)

	# 左栏：已应用固定区 + 可滚动列表 + 固定底部按钮
	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(380, 0)
	left.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	left.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_theme_constant_override("separation", 6)
	var applied_hdr := Label.new()
	applied_hdr.text = "已应用资源包"
	applied_hdr.add_theme_font_size_override("font_size", 18)
	left.add_child(applied_hdr)
	_data_applied_box = VBoxContainer.new()
	_data_applied_box.custom_minimum_size = Vector2(0, 104)
	_data_applied_box.add_theme_constant_override("separation", 4)
	left.add_child(_data_applied_box)
	left.add_child(HSeparator.new())
	var title_l := Label.new()
	title_l.text = "资源包列表"
	title_l.add_theme_font_size_override("font_size", 20)
	left.add_child(title_l)
	var left_scroll := ScrollContainer.new()
	left_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	left.add_child(left_scroll)
	_data_pack_list = VBoxContainer.new()
	_data_pack_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_pack_list.add_theme_constant_override("separation", 6)
	left_scroll.add_child(_data_pack_list)
	var open_btn := Button.new()
	open_btn.text = "打开资源包文件夹"
	open_btn.custom_minimum_size = Vector2(0, 42)
	open_btn.pressed.connect(func(): OS.shell_open(ProjectSettings.globalize_path("res://resources")))
	var open_row := HBoxContainer.new()
	open_row.add_theme_constant_override("separation", 8)
	open_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	open_btn.size_flags_stretch_ratio = 0.7
	open_row.add_child(open_btn)
	var refresh_btn := Button.new()
	refresh_btn.text = "刷新"
	refresh_btn.custom_minimum_size = Vector2(0, 42)
	refresh_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	refresh_btn.size_flags_stretch_ratio = 0.3
	refresh_btn.pressed.connect(_on_data_refresh)
	open_row.add_child(refresh_btn)
	left.add_child(open_row)
	row.add_child(left)

	# 右栏：可滚动内容 + 固定底部状态/按钮
	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(760, 0)
	right.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	var title_r := Label.new()
	title_r.text = "资源包设置"
	title_r.add_theme_font_size_override("font_size", 20)
	right.add_child(title_r)
	# 介绍区：独立 ScrollContainer
	var intro_scroll := ScrollContainer.new()
	intro_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	intro_scroll.size_flags_stretch_ratio = 1.3
	intro_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(intro_scroll)
	_data_preview = VBoxContainer.new()
	_data_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_preview.add_theme_constant_override("separation", 6)
	intro_scroll.add_child(_data_preview)
	right.add_child(HSeparator.new())
	# 选项区：独立 ScrollContainer
	_data_options_sep = HSeparator.new()
	right.add_child(_data_options_sep)
	_data_options_title = Label.new()
	_data_options_title.text = "选项"
	_data_options_title.add_theme_font_size_override("font_size", 18)
	right.add_child(_data_options_title)
	_data_options_scroll = ScrollContainer.new()
	_data_options_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_data_options_scroll.size_flags_stretch_ratio = 1.0
	_data_options_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(_data_options_scroll)
	_data_options = VBoxContainer.new()
	_data_options.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_options.add_theme_constant_override("separation", 6)
	_data_options_scroll.add_child(_data_options)
	_data_version_label = _hint_text("")
	right.add_child(_data_version_label)
	_data_status = _hint_text("")
	right.add_child(_data_status)
	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 10)
	_data_apply_button = Button.new()
	_data_apply_button.text = "应用"
	_data_apply_button.custom_minimum_size = Vector2(130, 42)
	_data_apply_button.pressed.connect(_on_data_apply)
	btn_row.add_child(_data_apply_button)
	var reset_btn := Button.new()
	reset_btn.text = "重置"
	reset_btn.custom_minimum_size = Vector2(130, 42)
	reset_btn.pressed.connect(_on_data_reset)
	btn_row.add_child(reset_btn)
	right.add_child(btn_row)
	row.add_child(right)

	_data_selected_pack = str(GameSettings.icon_pack)
	_data_selection_active = true
	_refresh_data_page()


func _refresh_applied_card() -> void:
	if _data_applied_box == null:
		return
	for c in _data_applied_box.get_children():
		c.queue_free()
	var pack := str(GameSettings.icon_pack)
	var meta := ResourcePacksClass.load_meta(pack)
	var card := Button.new()
	card.custom_minimum_size = Vector2(0, 112)
	var bg := Color(0.12, 0.14, 0.18, 0.92)
	var border := Color(0.28, 0.32, 0.38, 0.7)
	# 2026-12-20 用户要求：版本不匹配的包**不管是否选中都常亮黄色**；正常包选中才蓝
	if not bool(_pack_version_status(pack).get("ok", true)):
		bg = Color(0.38, 0.30, 0.05, 0.95)
		border = Color(1.0, 0.82, 0.20, 0.95)
	elif _data_selection_active and pack == _data_selected_pack:
		bg = Color(0.10, 0.28, 0.55, 0.95)
		border = Color(0.35, 0.65, 1.0, 0.95)
	card.add_theme_stylebox_override("normal", _card_style(bg, border))
	card.add_theme_stylebox_override("hover", _card_style(bg.lightened(0.22), border.lightened(0.25)))
	card.add_theme_stylebox_override("pressed", _card_style(bg.darkened(0.10), border))
	card.pressed.connect(func(): _select_data_pack(pack))
	var h := HBoxContainer.new()
	h.mouse_filter = Control.MOUSE_FILTER_IGNORE
	h.add_theme_constant_override("separation", 10)
	card.add_child(h)
	h.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	h.offset_left = 10
	h.offset_top = 6
	h.offset_right = -10
	h.offset_bottom = -6
	var icon := TextureRect.new()
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.custom_minimum_size = Vector2(64, 64)
	icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	icon.clip_contents = true
	icon.texture = _pack_cover(pack)
	h.add_child(icon)
	var texts := VBoxContainer.new()
	texts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	texts.alignment = BoxContainer.ALIGNMENT_CENTER
	h.add_child(texts)
	var title := Label.new()
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.text = str(meta.get("title", pack))
	title.add_theme_font_size_override("font_size", 24)
	texts.add_child(title)
	var intro := Label.new()
	intro.mouse_filter = Control.MOUSE_FILTER_IGNORE
	intro.text = str(meta.get("intro", ""))
	intro.add_theme_font_size_override("font_size", 18)
	intro.add_theme_color_override("font_color", Color(0.78, 0.82, 0.88))
	intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	intro.max_lines_visible = 2
	intro.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	texts.add_child(intro)
	_data_applied_box.add_child(card)


func _pack_version_status(pack: String) -> Dictionary:
	var need := ResourcePacksClass.PACK_VERSION
	var meta := ResourcePacksClass.load_meta(pack)
	var v := int(meta.get("version", need))
	if v > need:
		return {"ok": false, "text": "版本过高（需要 %d，当前 %d）" % [need, v]}
	if v < need:
		return {"ok": false, "text": "版本过低（需要 %d，当前 %d）" % [need, v]}
	return {"ok": true, "text": ""}


func _card_style(bg: Color, border: Color) -> StyleBoxFlat:
	var st := StyleBoxFlat.new()
	st.bg_color = bg
	st.border_color = border
	st.set_border_width_all(2)
	st.set_corner_radius_all(4)
	st.content_margin_left = 10
	st.content_margin_right = 10
	st.content_margin_top = 8
	st.content_margin_bottom = 8
	return st


func _refresh_card_styles() -> void:
	if _data_pack_list == null:
		return
	for b in _data_pack_list.get_children():
		if not (b is Button):
			continue
		var pack := str(b.get_meta("pack", ""))
		var bg := Color(0.12, 0.14, 0.18, 0.92)
		var border := Color(0.28, 0.32, 0.38, 0.7)
		# 版本不匹配 → 一律黄色（不管是否选中；选中时也仍黄，不再蓝）
		if not bool(_pack_version_status(pack).get("ok", true)):
			bg = Color(0.38, 0.30, 0.05, 0.95)
			border = Color(1.0, 0.82, 0.20, 0.95)
		elif _data_selection_active and pack == _data_selected_pack:
			bg = Color(0.10, 0.28, 0.55, 0.95)
			border = Color(0.35, 0.65, 1.0, 0.95)
		var normal := _card_style(bg, border)
		var hover := _card_style(bg.lightened(0.22), border.lightened(0.25))
		var pressed := _card_style(bg.darkened(0.10), border)
		b.add_theme_stylebox_override("normal", normal)
		b.add_theme_stylebox_override("hover", hover)
		b.add_theme_stylebox_override("pressed", pressed)
		b.add_theme_stylebox_override("focus", normal)


func _pack_cover(pack: String) -> Texture2D:
	var meta := ResourcePacksClass.load_meta(pack)
	var rel := str(meta.get("image", ""))
	if rel == "":
		return null
	var p := ResourcePacksClass.pack_root(pack).path_join(rel)
	if p == "" or not FileAccess.file_exists(p):
		return null
	var img := Image.new()
	if img.load(ProjectSettings.globalize_path(p)) != OK:
		return null
	return ImageTexture.create_from_image(img)


func _refresh_data_page() -> void:
	if _data_pack_list == null:
		return
	for c in _data_pack_list.get_children():
		c.queue_free()
	var all_names := ResourcePacksClass.pack_names()
	var names: Array[String] = []
	for p in all_names:
		if p != str(GameSettings.icon_pack):
			names.append(p)
	for pack in names:
		var meta := ResourcePacksClass.load_meta(pack)
		var card := Button.new()
		card.custom_minimum_size = Vector2(0, 112)
		card.set_meta("pack", pack)
		card.tooltip_text = str(meta.get("intro", ""))
		card.pressed.connect(func(): _select_data_pack(pack))
		var h := HBoxContainer.new()
		h.mouse_filter = Control.MOUSE_FILTER_IGNORE
		h.add_theme_constant_override("separation", 12)
		card.add_child(h)
		h.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		h.offset_left = 10
		h.offset_top = 6
		h.offset_right = -10
		h.offset_bottom = -6
		var icon := TextureRect.new()
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		icon.custom_minimum_size = Vector2(64, 64)
		icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		icon.clip_contents = true
		icon.texture = _pack_cover(pack)
		h.add_child(icon)
		var texts := VBoxContainer.new()
		texts.mouse_filter = Control.MOUSE_FILTER_IGNORE
		texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		texts.alignment = BoxContainer.ALIGNMENT_CENTER
		h.add_child(texts)
		var title := Label.new()
		title.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title.text = str(meta.get("title", pack))
		title.add_theme_font_size_override("font_size", 24)
		texts.add_child(title)
		var intro := Label.new()
		intro.mouse_filter = Control.MOUSE_FILTER_IGNORE
		intro.text = str(meta.get("intro", ""))
		intro.add_theme_font_size_override("font_size", 18)
		intro.add_theme_color_override("font_color", Color(0.78, 0.82, 0.88))
		intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		intro.max_lines_visible = 2
		intro.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		texts.add_child(intro)
		_data_pack_list.add_child(card)
	if names.is_empty():
		_data_selected_pack = str(GameSettings.icon_pack)
		_data_selection_active = true
		_refresh_applied_card()
		_refresh_card_styles()
		_select_data_pack(_data_selected_pack, false)
		return
	if not names.has(_data_selected_pack):
		_data_selected_pack = str(GameSettings.icon_pack)
		_data_selection_active = true
	_refresh_applied_card()
	_refresh_card_styles()
	_select_data_pack(_data_selected_pack, false)


func _select_data_pack(pack: String, activate := true) -> void:
	if pack == "" or _data_preview == null or _data_options == null:
		return
	_data_selected_pack = pack
	if activate:
		_data_selection_active = true
	var meta := ResourcePacksClass.load_meta(pack)
	var status := _pack_version_status(pack)
	for c in _data_preview.get_children():
		c.queue_free()
	var t := Label.new()
	t.text = "名称：%s" % str(meta.get("title", pack))
	t.add_theme_font_size_override("font_size", 18)
	_data_preview.add_child(t)
	var intro := Label.new()
	intro.text = str(meta.get("intro", ""))
	intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_data_preview.add_child(intro)
	var right_file := str(meta.get("intro_right", ""))
	if right_file != "":
		var rp := ResourcePacksClass.pack_root(pack).path_join(right_file)
		if FileAccess.file_exists(rp):
			var detail := Label.new()
			detail.text = FileAccess.get_file_as_string(rp)
			detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_data_preview.add_child(detail)
	for c in _data_options.get_children():
		c.queue_free()
	_build_font_selector(pack)
	var opts := ResourcePacksClass.load_options(pack)
	for opt in opts:
		var cb := CheckBox.new()
		cb.text = str(opt.get("title", ""))
		cb.button_pressed = _pending_option_value(pack, cb.text)
		var title := cb.text
		cb.toggled.connect(func(pressed: bool):
			_pending_options_for(pack)[title] = pressed
			_mark_dirty())
		_data_options.add_child(cb)
	if opts.is_empty():
		var empty_hint := Label.new()
		empty_hint.text = "资源包中没有定义选项"
		empty_hint.add_theme_font_size_override("font_size", 15)
		empty_hint.add_theme_color_override("font_color", Color(0.55, 0.58, 0.64, 0.9))
		_data_options.add_child(empty_hint)
	_data_version_label.text = str(status.get("text", ""))
	_data_apply_button.disabled = not bool(status.get("ok", true))
	_refresh_applied_card()
	_refresh_card_styles()


func _build_font_selector(pack: String) -> void:
	var files := ResourcePacksClass.font_files(pack)
	if files.is_empty():
		return
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var lbl := Label.new()
	lbl.text = "字体"
	lbl.add_theme_font_size_override("font_size", 16)
	row.add_child(lbl)
	var opt := OptionButton.new()
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.add_theme_font_size_override("font_size", 16)
	var current := str(_data_pending_fonts.get(pack, GameSettings.pack_font(pack)))
	if current == "":
		current = ResourcePacksClass.default_font_file(pack)
	for i in files.size():
		var name := files[i].get_file()
		opt.add_item(name)
		if name == current:
			opt.select(i)
	opt.item_selected.connect(func(idx: int) -> void:
		_data_pending_fonts[pack] = opt.get_item_text(idx)
		_mark_dirty())
	row.add_child(opt)
	_data_options.add_child(row)
	_data_options.move_child(row, 0)


func _pending_options_for(pack: String) -> Dictionary:
	if not _data_pending_options.has(pack):
		_data_pending_options[pack] = {}
	return _data_pending_options[pack]


func _pending_option_value(pack: String, title: String) -> bool:
	if _data_pending_options.has(pack) and (_data_pending_options[pack] as Dictionary).has(title):
		return bool((_data_pending_options[pack] as Dictionary)[title])
	return GameSettings.pack_option_enabled(pack, title)


func _mark_dirty() -> void:
	_data_dirty = true
	_update_apply_button()


func _update_apply_button() -> void:
	if _data_apply_button == null:
		return
	_data_apply_button.text = ("* 应用" if _data_dirty else "应用")
	if _data_dirty:
		# 只改颜色：复制原 StyleBox（保留 border/content margin），避免撑大布局
		for slot in ["normal", "hover", "pressed"]:
			var base := _data_apply_button.get_theme_stylebox(slot)
			if base is StyleBoxFlat:
				var s := (base as StyleBoxFlat).duplicate()
				s.bg_color = Color(0.12, 0.38, 0.68, 1.0) if slot == "normal" else (
					Color(0.16, 0.46, 0.78, 1.0) if slot == "hover" else Color(0.08, 0.30, 0.55, 1.0))
				s.border_color = Color(0.45, 0.82, 1.0, 1.0)
				_data_apply_button.add_theme_stylebox_override(slot, s)
		_data_apply_button.remove_theme_font_override("font")
	else:
		_data_apply_button.remove_theme_stylebox_override("normal")
		_data_apply_button.remove_theme_stylebox_override("hover")
		_data_apply_button.remove_theme_stylebox_override("pressed")
		_data_apply_button.remove_theme_font_override("font")


func _on_data_refresh() -> void:
	# 先显示遮罩，再清缓存/重扫
	var layer := CanvasLayer.new()
	layer.layer = 300
	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 0.45)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(shade)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(center)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(360, 110)
	center.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)
	var lt := Label.new()
	lt.text = "正在加载资源包…"
	lt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(lt)
	var bar := ProgressBar.new()
	bar.max_value = 100.0
	bar.value = 0.0
	bar.show_percentage = false
	vb.add_child(bar)
	get_tree().current_scene.add_child(layer)
	await get_tree().process_frame
	bar.value = 30.0
	await get_tree().process_frame
	ResourcePacksClass.clear_cache()
	var packs := ResourcePacksClass.pack_names()
	bar.value = 70.0
	if not packs.has(str(GameSettings.icon_pack)):
		GameSettings.set_icon_pack("Default")
	_data_pending_options.clear()
	_data_pending_fonts.clear()
	_data_dirty = false
	_data_selected_pack = str(GameSettings.icon_pack)
	_data_selection_active = true
	_update_apply_button()
	_refresh_data_page()
	bar.value = 100.0
	await get_tree().process_frame
	layer.queue_free()


func _on_data_apply() -> void:
	if _data_selected_pack == "":
		return
	if not bool(_pack_version_status(_data_selected_pack).get("ok", true)):
		return
	# 先判断是否需要整包/字体重载，仅此情况显示加载条
	var pack_changed := _data_selected_pack != str(GameSettings.icon_pack)
	var current_font := GameSettings.pack_font(_data_selected_pack)
	var pending_font := str(_data_pending_fonts.get(_data_selected_pack, ""))
	var font_changed := pending_font != "" and pending_font != current_font
	var need_loading := pack_changed or font_changed
	# 小加载窗口：设置页保持可见
	var load_layer := CanvasLayer.new()
	load_layer.layer = 300
	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 0.45)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	load_layer.add_child(shade)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	load_layer.add_child(center)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(360, 110)
	center.add_child(card)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)
	var lt := Label.new()
	lt.text = "正在加载资源包…"
	lt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vb.add_child(lt)
	var lb := ProgressBar.new()
	lb.max_value = 100.0
	lb.value = 0.0
	lb.show_percentage = false
	vb.add_child(lb)
	if need_loading:
		get_tree().current_scene.add_child(load_layer)
		await get_tree().process_frame
	# 只应用真正变化的勾选项
	var changed := false
	if _data_pending_options.has(_data_selected_pack):
		for title in (_data_pending_options[_data_selected_pack] as Dictionary):
			var key := str(title)
			var want := bool(_data_pending_options[_data_selected_pack][title])
			if want != GameSettings.pack_option_enabled(_data_selected_pack, key):
				GameSettings.set_pack_option(_data_selected_pack, key, want)
				changed = true
	# 字体：只有改了才重载
	if font_changed:
		GameSettings.set_pack_font(_data_selected_pack, pending_font)
		current_font = pending_font
		changed = true
	# 资源包：只有换了才切换/重载
	if pack_changed:
		GameSettings.set_icon_pack(_data_selected_pack)
		changed = true
	# 字体/资源包有变化才重载字体；仅勾选项变化不碰字体
	if font_changed or pack_changed:
		ResourcePacksClass.apply_pack_font(_data_selected_pack, current_font)
	_data_pending_options.erase(_data_selected_pack)
	_data_pending_fonts.erase(_data_selected_pack)
	_data_dirty = false
	_update_apply_button()
	if changed:
		_refresh_data_page()
	_data_status.text = "已应用：%s" % _data_selected_pack
	if need_loading:
		await get_tree().process_frame
		load_layer.queue_free()


func _on_data_reset() -> void:
	GameSettings.clear_pack_options(_data_selected_pack)
	GameSettings.clear_pack_font(_data_selected_pack)
	_data_pending_options.erase(_data_selected_pack)
	_data_pending_fonts.erase(_data_selected_pack)
	_data_dirty = false
	_select_data_pack(_data_selected_pack)
	_data_status.text = "已恢复资源包默认勾选"
