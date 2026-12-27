extends Node
## 1.3.1-beta.4/5 BUG 批次回归：探针文案 / 结算模态 / 滚轮+快捷键守卫 / F3+D ESC / Music pack 切换。
## 眼径阈值与读档图标在 stage2a / stage1 测试里覆盖。
const EnvFieldClass := preload("res://scripts/EnvField.gd")
const ResourcePacksClass := preload("res://scripts/ResourcePacks.gd")
var _fails: Array[String] = []
var _checks := 0
var _tmp_dir := ""
var _orig_master := ""
var _orig_best := false
var _orig_pause := false
var _orig_fixed_month := 10
var _orig_icon_pack := ""
var _orig_game_dir_override := ""


func _ready() -> void:
	_orig_master = str(GameSettings.master_seed_text)
	_orig_best = bool(GameSettings.best_track_enabled)
	_orig_pause = bool(GameSettings.pause_timeline)
	_orig_fixed_month = int(GameSettings.season_fixed_month)
	_orig_icon_pack = str(GameSettings.icon_pack)
	_orig_game_dir_override = GameSettings.game_dir_override
	var base_dir := ProjectSettings.globalize_path("res://").path_join("..").path_join("temp").simplify_path()
	_tmp_dir = base_dir.path_join("bugfix_tests_%d" % int(Time.get_unix_time_from_system()))
	DirAccess.make_dir_recursive_absolute(_tmp_dir)
	DirAccess.make_dir_recursive_absolute(_tmp_dir.path_join("game"))
	GameSettings.game_dir_override = _tmp_dir.path_join("game")
	print("BUGFIX START tmp=%s" % _tmp_dir)
	await _test_probe_text()
	await _test_results_modal()
	await _test_intensity_diag_esc()
	await _test_wheel_guards()
	_test_music_pack_switch()
	GameSettings.master_seed_text = _orig_master
	GameSettings.best_track_enabled = _orig_best
	GameSettings.pause_timeline = _orig_pause
	GameSettings.season_fixed_month = _orig_fixed_month
	GameSettings.icon_pack = _orig_icon_pack
	GameSettings.game_dir_override = _orig_game_dir_override
	print("BUGFIX SUMMARY checks=%d failures=%d" % [_checks, _fails.size()])
	for m in _fails:
		print("FAILED: " + m)
	get_tree().quit(0 if _fails.is_empty() else 1)


func _ok(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(msg)
		print("FAIL: " + msg)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _new_game(master: String) -> Node:
	GameSettings.master_seed_text = master
	GameSettings.best_track_enabled = false
	GameSettings.best_track_dir = _tmp_dir.path_join("besttrack")
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	GameSettings.mean_sst = 0.0
	Game.mode = Game.Mode.MANUAL
	Game.season_mode = false
	Game.multi_mode = false
	Game.pending_preset_paths.clear()
	Game.pending_snapshot = {}
	EnvFieldClass.reset_cache()
	var gr: Node = load("res://GameRoot.tscn").instantiate()
	add_child(gr)
	gr.sim.set_physics_process(false)
	await _frames(3)
	return gr


func _free_game(gr: Node) -> void:
	gr.queue_free()
	await _frames(2)


func _test_probe_text() -> void:
	print("TEST BUG1 probe text")
	var gr: Node = await _new_game("1301")
	GameSettings.pause_timeline = true
	GameSettings.season_fixed_month = 1
	# 40N 100E is land in the SST mask; 15N 135E is ocean.
	var wland: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(100.0, 40.0))
	var txt: String = gr.cell_probe._describe(wland)
	_ok(txt.contains("陆面温度 %.1f ℃" % EnvFieldClass.land_t(40.0, 100.0, 0.0)),
		"land probe temp line is exactly 陆面温度 xx ℃")
	_ok(not txt.contains("LAND_SST") and not txt.contains("陆地海温"),
		"land probe no longer shows LAND_SST sentinel temperature line")
	_ok(not txt.contains("回放") and not txt.contains("air.sig995") and not txt.contains("仅显示"),
		"land probe temp line no longer has 回放/air.sig995/仅显示 wording")
	_ok(not txt.contains("（NCEP") and not txt.contains("u/v 重建"),
		"wind shear line no longer has parenthetical replay wording")
	var wline := ""
	for ln in txt.split("\n"):
		if ln.begins_with("风切变"):
			wline = ln
	var sh: float = maxf(0.0, EnvFieldClass.shear(40.0, 100.0, 0.0))
	_ok(wline == "风切变 %.1f kt" % sh, "wind shear line is exactly 风切变 xx kt (got %s)" % wline)
	var wsea: Vector2 = Const.world_from_uv(Const.uv_from_lonlat(135.0, 15.0))
	var txt2: String = gr.cell_probe._describe(wsea)
	_ok(not txt2.contains("陆面温度"), "ocean probe has no 陆面温度 line")
	_ok(not txt2.contains("回放"), "ocean probe has no 回放 wording")
	await _free_game(gr)


func _wheel_event(pos: Vector2) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_WHEEL_UP
	ev.pressed = true
	ev.position = pos
	return ev


func _check_wheel_blocked(gr: Node, pos: Vector2, tag: String) -> void:
	var before: float = gr._zoom_target
	var handled: bool = gr._handle_wheel_zoom(_wheel_event(pos))
	_ok(not handled and gr._zoom_target == before, tag + " blocks wheel zoom")


func _key_event(kc: Key, pressed := true) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = kc
	ev.pressed = pressed
	return ev


func _check_shortcuts_blocked(gr: Node, tag: String) -> void:
	var before: float = gr._zoom_target
	gr._unhandled_input(_key_event(KEY_EQUAL))
	_ok(gr._zoom_target == before, tag + " blocks _unhandled_input shortcuts (zoom key)")


func _test_results_modal() -> void:
	print("TEST BUG4 results modal blocks behind UI")
	var gr: Node = await _new_game("1302")
	gr.debug_panel.open()
	gr.cell_probe.open()
	gr.intensity_diag.toggle()
	gr.shortcut_window.open()
	gr._on_season_finished()
	_ok(gr.results_panel.visible, "season results panel visible")
	_ok(get_tree().paused, "results panel pauses tree (modal)")
	_ok(gr.results_panel.process_mode == Node.PROCESS_MODE_ALWAYS, "results panel remains interactive while paused")
	_ok(not gr.debug_panel.visible and not gr.cell_probe.visible and not gr.intensity_diag.visible and not gr.shortcut_window.visible,
		"results modal closes floating debug/probe/diag/shortcut panels")
	_ok(gr._is_map_modal_open(), "results visible counts as map modal open")
	var pos: Vector2 = gr.map_area.get_global_rect().get_center()
	_check_wheel_blocked(gr, pos, "results panel")
	# ESC handler of PauseLayer must not open the pause menu behind ResultsPanel.
	var pl = gr.get_node("PauseLayer")
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	pl._unhandled_input(esc)
	var plroot: Control = pl.root
	_ok(not plroot.visible, "PauseLayer ESC guard doesn't open pause menu over results")
	# Result panel itself can leave modal -> unpause.
	gr.results_panel._leave_modal()
	_ok(not get_tree().paused and not gr.results_panel.visible, "results _leave_modal restores tree")
	_ok(not MusicManager._want_paused, "results _leave_modal clears MusicManager pause")
	await _free_game(gr)


## 1.3.1-beta.5：F3+D 强度倾向窗口 ESC 关闭；PauseLayer 不抢 ESC；关完后守卫解除。
func _test_intensity_diag_esc() -> void:
	print("TEST beta.5 F3+D ESC close + modal guards")
	var gr: Node = await _new_game("1304")
	var pos: Vector2 = gr.map_area.get_global_rect().get_center()
	gr.intensity_diag.toggle()
	_ok(gr.intensity_diag.visible, "F3+D window opens")
	_ok(gr._is_map_modal_open(), "F3+D open counts as modal")
	_check_shortcuts_blocked(gr, "F3+D")
	_check_wheel_blocked(gr, pos, "F3+D")
	# PauseLayer 的 ESC 守卫：F3+D 开着时 ESC 只归 F3+D 管，不弹暂停菜单
	var pl = gr.get_node("PauseLayer")
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	pl._unhandled_input(esc)
	_ok(not pl.root.visible, "PauseLayer ESC guard leaves F3+D in charge (no pause menu)")
	_ok(gr.intensity_diag.visible, "F3+D still visible until its own ESC handler runs")
	# F3+D 自己的 _unhandled_input：ESC → 关闭 + set_input_as_handled
	gr.intensity_diag._unhandled_input(esc)
	_ok(not gr.intensity_diag.visible, "ESC closes F3+D window")
	_ok(not gr._is_map_modal_open(), "after ESC closes F3+D: no modal")
	var before: float = gr._zoom_target
	var handled: bool = gr._handle_wheel_zoom(_wheel_event(pos))
	_ok(handled and gr._zoom_target > before, "wheel zoom restored after ESC closes F3+D")
	gr._zoom_target = before
	gr._unhandled_input(_key_event(KEY_EQUAL))
	_ok(gr._zoom_target > before, "keyboard shortcut restored after ESC closes F3+D")
	# 重新打开：GameRoot 的快捷键（含缩放键）必须被模态守卫挡住，窗口不被误关
	gr._zoom_target = before
	gr.intensity_diag.toggle()
	gr._unhandled_input(_key_event(KEY_EQUAL))
	_ok(gr._zoom_target == before and gr.intensity_diag.visible, "F3+D open: zoom-key shortcut blocked")
	gr.intensity_diag.close()
	# 端到端：真实 Input 分发（不直接调处理函数）验证 ESC 先到 F3+D、不被 GameRoot 吞掉、不误开暂停菜单
	gr.intensity_diag.toggle()
	_ok(gr.intensity_diag.visible and gr._is_map_modal_open(), "F3+D reopened for real-input ESC test")
	var esc_key := InputEventKey.new()
	esc_key.keycode = KEY_ESCAPE
	esc_key.physical_keycode = KEY_ESCAPE
	esc_key.pressed = true
	Input.parse_input_event(esc_key)
	await _frames(2)
	_ok(not gr.intensity_diag.visible, "injected ESC closes F3+D via real input dispatch")
	_ok(not pl.root.visible and not get_tree().paused, "injected ESC does not open pause menu while F3+D was open")
	_ok(not gr._is_map_modal_open(), "after injected ESC closes F3+D: modal cleared")
	await _free_game(gr)


func _test_wheel_guards() -> void:
	print("TEST BUG5 wheel zoom guards")
	var gr: Node = await _new_game("1303")
	var rect: Rect2 = gr.map_area.get_global_rect()
	_ok(rect.size.x > 1.0 and rect.size.y > 1.0, "map area laid out for wheel test (%s)" % str(rect.size))
	var pos: Vector2 = rect.get_center()
	# baseline: no modal → wheel zooms
	var base: float = gr._zoom_target
	_ok(not gr._is_map_modal_open(), "initially no modal")
	var handled0: bool = gr._handle_wheel_zoom(_wheel_event(pos))
	_ok(handled0 and gr._zoom_target > base, "wheel zoom works when no menu/panel open")
	gr._zoom_target = base
	# F6 DebugPanel
	gr.debug_panel.open()
	_ok(gr._is_map_modal_open(), "F6 DebugPanel open → modal")
	_check_wheel_blocked(gr, pos, "F6 DebugPanel")
	_check_shortcuts_blocked(gr, "F6 DebugPanel")
	gr.debug_panel.close()
	# F3 CellInspector 探针（beta.5 D2 回归）：**不是模态**，滚轮与快捷键照常；F3 仍可关探针
	gr.cell_probe.open()
	_ok(not gr._is_map_modal_open(), "F3 probe open is NOT modal (mouse tooltip only)")
	var probe_base: float = gr._zoom_target
	var handled_probe: bool = gr._handle_wheel_zoom(_wheel_event(pos))
	_ok(handled_probe and gr._zoom_target > probe_base, "F3 probe open: wheel zoom still works")
	gr._zoom_target = probe_base
	gr._unhandled_input(_key_event(KEY_EQUAL))
	_ok(gr._zoom_target > probe_base, "F3 probe open: keyboard + zoom shortcut still works")
	gr._zoom_target = probe_base
	gr._unhandled_input(_key_event(KEY_F3, true))
	gr._unhandled_input(_key_event(KEY_F3, false))
	_ok(not gr.cell_probe._want_visible and not gr.cell_probe.visible, "F3 key still closes probe while probe is open")
	# F3+D intensity diag
	gr.intensity_diag.toggle()
	_ok(gr._is_map_modal_open(), "F3+D intensity diag open → modal")
	_check_wheel_blocked(gr, pos, "F3+D diag")
	_check_shortcuts_blocked(gr, "F3+D diag")
	gr.intensity_diag.toggle()
	# F3+Q shortcut window
	gr.shortcut_window.open()
	_ok(gr._is_map_modal_open(), "F3+Q shortcut window open → modal")
	_check_wheel_blocked(gr, pos, "F3+Q shortcut window")
	_check_shortcuts_blocked(gr, "F3+Q shortcut window")
	gr.shortcut_window.close()
	# Date dialog
	gr.sidebar.date_dialog.visible = true
	_ok(gr._is_map_modal_open(), "date dialog visible → modal")
	_check_wheel_blocked(gr, pos, "date dialog")
	_check_shortcuts_blocked(gr, "date dialog")
	gr.sidebar.date_dialog.visible = false
	# Results panel visible
	gr.results_panel.visible = true
	_ok(gr._is_map_modal_open(), "results visible → modal")
	_check_wheel_blocked(gr, pos, "results")
	_check_shortcuts_blocked(gr, "results")
	gr.results_panel.visible = false
	# PauseLayer root visible (even if paused flag not yet set)
	var pl = gr.get_node("PauseLayer")
	var plroot: Control = pl.root
	plroot.visible = true
	_ok(gr._is_map_modal_open(), "PauseLayer root visible → modal")
	_check_wheel_blocked(gr, pos, "PauseLayer root")
	_check_shortcuts_blocked(gr, "PauseLayer root")
	plroot.visible = false
	# get_tree().paused covers ESC pause / results / settings file dialogs
	get_tree().paused = true
	_ok(gr._is_map_modal_open(), "get_tree().paused → modal")
	_check_wheel_blocked(gr, pos, "paused tree")
	_check_shortcuts_blocked(gr, "paused tree")
	get_tree().paused = false
	# In result-visible state, _unhandled_input is also blocked (keyboard +− zoom should not fire).
	gr.results_panel.visible = true
	var z0: float = gr._zoom_target
	var key := InputEventKey.new()
	key.keycode = KEY_EQUAL
	key.pressed = true
	gr._unhandled_input(key)
	_ok(gr._zoom_target == z0, "results visible blocks _unhandled_input shortcuts (zoom key)")
	gr.results_panel.visible = false
	await _free_game(gr)


func _test_music_pack_switch() -> void:
	print("TEST BUG7 music follows icon_pack switch")
	var with_music := ""
	var no_music := ""
	for p in ResourcePacksClass.pack_names():
		if ResourcePacksClass.has_music(p):
			if with_music == "":
				with_music = p
		else:
			if no_music == "":
				no_music = p
	_ok(with_music != "" and no_music != "", "found packs with and without music for test (%s / %s)" % [with_music, no_music])
	if with_music == "" or no_music == "":
		return
	var orig := str(GameSettings.icon_pack)
	MusicManager.set_paused(false)
	# select a pack with simulation music; start simulation music
	GameSettings.icon_pack = with_music
	GameSettings.changed.emit()
	MusicManager.play_sim()
	var stream_a = MusicManager._sim.stream
	_ok(stream_a != null and MusicManager._active_kind == "sim", "sim music starts from pack with music")
	# switch to pack without music → old track must stop, silent
	GameSettings.icon_pack = no_music
	GameSettings.changed.emit()
	_ok(MusicManager._sim.stream == null and not MusicManager._sim.playing, "switch to no-music pack → old track stopped (silent)")
	# switch back → new pack's track chosen automatically
	GameSettings.icon_pack = with_music
	GameSettings.changed.emit()
	_ok(MusicManager._sim.stream != null and MusicManager._active_kind == "sim", "switch back → new sim track selected")
	# while paused (ESC/settings), pack switch must not resume old music paused state lost
	MusicManager.set_paused(true)
	GameSettings.icon_pack = no_music
	GameSettings.changed.emit()
	GameSettings.icon_pack = with_music
	GameSettings.changed.emit()
	_ok(MusicManager._sim.stream != null and MusicManager._sim.stream_paused, "pack switch while paused keeps new track paused")
	MusicManager.set_paused(false)
	MusicManager.stop_sim()
	GameSettings.icon_pack = orig
	GameSettings.changed.emit()
	MusicManager.set_paused(false)
