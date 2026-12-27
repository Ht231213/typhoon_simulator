extends CanvasLayer
## 1.3.1-beta.3 stage1：强度倾向解释面板（F3+D）。
## 只读 sim.focus_storm().last_intensity_diag（模型唯一实现写入的缓存）；绝不重算公式、不抽 RNG。

var sim: TyphoonSim = null
var _summary: Label
var _detail: Label
var _scroll: ScrollContainer
var _toggle: Button
var _expanded := false
var _refresh_t := 0.0


func _ready() -> void:
	layer = 80
	visible = false
	process_mode = Node.PROCESS_MODE_ALWAYS
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	var cc := CenterContainer.new()
	cc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(cc)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(820, 600)
	cc.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	panel.add_child(margin)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	margin.add_child(vb)
	var title := Label.new()
	title.text = "强度倾向 · 为什么增强/减弱      （F3+D 关闭）"
	title.add_theme_font_size_override("font_size", 22)
	vb.add_child(title)
	_summary = Label.new()
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary.custom_minimum_size = Vector2(780, 54)
	# 研究25 E1：r 是组织度（结构效率），0% 不等于消散；Label 默认 IGNORE 鼠标 → 显式 STOP 才能弹 tooltip。
	_summary.tooltip_text = "环流组织度 r 只影响正增长（f(r) 乘子）；0% 不代表已经消散。非热带阶段 r 缓慢衰减。"
	_summary.mouse_filter = Control.MOUSE_FILTER_STOP
	vb.add_child(_summary)
	_toggle = Button.new()
	_toggle.text = "展开全部数字 ▼"
	_toggle.pressed.connect(_on_toggle_expanded)
	vb.add_child(_toggle)
	_scroll = ScrollContainer.new()
	_scroll.custom_minimum_size = Vector2(780, 420)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.visible = false
	vb.add_child(_scroll)
	_detail = Label.new()
	_detail.autowrap_mode = TextServer.AUTOWRAP_OFF
	_detail.custom_minimum_size = Vector2(760, 400)
	_detail.add_theme_font_size_override("font_size", 14)
	_scroll.add_child(_detail)


func setup(p_sim: TyphoonSim) -> void:
	sim = p_sim


func toggle() -> void:
	visible = not visible
	if visible:
		_refresh_t = 0.0
		_refresh()


## 1.3.1-beta.5：ESC 关闭 F3+D 窗口（之前没有 _unhandled_input → ESC 关不掉）。
## 本节点 process_mode=ALWAYS，即使 get_tree().paused 也能收到并关闭。
func close() -> void:
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_cancel"):
		close()
		get_viewport().set_input_as_handled()


func _on_toggle_expanded() -> void:
	_expanded = not _expanded
	_scroll.visible = _expanded
	_toggle.text = "收起全部数字 ▲" if _expanded else "展开全部数字 ▼"


func _process(delta: float) -> void:
	if not visible:
		return
	_refresh_t += delta
	if _refresh_t >= 0.25:
		_refresh_t = 0.0
		_refresh()


func _refresh() -> void:
	if sim == null:
		_summary.text = "（无模拟）"
		_detail.text = ""
		return
	var s: Storm = sim.focus_storm()
	if s == null:
		_summary.text = "当前没有活跃台风。"
		_detail.text = ""
		return
	if s.last_intensity_diag.is_empty():
		_summary.text = "等待下一个模拟子步的强度倾向…"
		_detail.text = ""
		return
	var org_txt := "环流组织度 %.0f%%（f(r)=%.2f）" % [
		s.organize * 100.0, Const.organize_efficiency(s.organize)]
	if not Const.ORGANIZE_ENABLED:
		org_txt += " [机制关闭]"
	_summary.text = org_txt + "\n" + sim.intensity_summary_text(s)
	_detail.text = _diag_text(s, s.last_intensity_diag)


func _diag_text(s: Storm, d: Dictionary) -> String:
	var lines := PackedStringArray()
	var inp: Dictionary = d.get("inputs", {})
	var phase_names := ["热带气旋", "变性中", "温带气旋", "副热带气旋"]
	var erc_names := ["无", "外眼墙生成", "内眼墙崩溃", "新眼墙接管"]
	lines.append("【输入】V=%.1f kt   SST=%.2f℃   切变=%.1f kt   MPI=%.1f kt   sst_effect=%.3f" % [
		float(inp.get("wind_kt", s.wind_kt)), float(inp.get("sst_here", s.sst_here)),
		float(inp.get("shear", s.shear)), float(inp.get("mpi", 0.0)),
		float(inp.get("sst_effect", 0.0))])
	lines.append("相态=%s   ERC=%s   浅海档=%d (上限 %.0f kt)   陆地=%s  地形=%s   τ=%.0f h" % [
		phase_names[clampi(int(inp.get("phase", 0)), 0, 3)],
		erc_names[clampi(int(inp.get("erc_phase", 0)), 0, 3)],
		int(inp.get("shelf_band", 0)), float(inp.get("shelf_cap", 0.0)),
		str(inp.get("landfall", false)), str(inp.get("mountain", false)),
		float(inp.get("tau_hours", 0.0))])
	var org_r := float(inp.get("organize", s.organize))
	lines.append("环流组织度 r=%.1f%%   f(r)=%.3f   dr/dt=%+.3f/天   开关=%s   暖心=%s   眼径=%s（RMW %.1f km）" % [
		org_r * 100.0, float(inp.get("organize_efficiency", Const.organize_efficiency(org_r))),
		float(inp.get("organize_rate_per_day", s.organize_rate_per_day)),
		"开" if bool(inp.get("organize_enabled", Const.ORGANIZE_ENABLED)) else "关",
		s.warm_core_text(), s.eye_diameter_text(), Const.rmw_km_from_kt(s.wind_kt, s.latitude)])
	lines.append("RH600=%.0f%%   dry=%.3f   干空气对 r 的贡献=%+.3f/天（−0.20×dry；开关关时不生效）" % [
		float(inp.get("rh600", 100.0)), float(inp.get("organize_dry", 0.0)),
		-Const.ORG_DRY_DECAY_PER_DAY * float(inp.get("organize_dry", 0.0))])
	lines.append("")
	lines.append("── 原始加法项（kt/天；带符号；按模型实际顺序）──")
	for tv in (d.get("terms", []) as Array):
		var t: Dictionary = tv
		var mark := "" if bool(t.get("applied", false)) else "  （未触发）"
		lines.append("  %-22s %+9.3f%s" % [str(t.get("label", t.get("id", ""))), float(t.get("value", 0.0)), mark])
	lines.append("  原始加法项合计：%+.3f kt/天" % float(d.get("raw_additive_sum", 0.0)))
	lines.append("")
	lines.append("── 顺序步骤（乘法/条件不混成百分比；每步 before → after）──")
	var idx := 0
	for sv in (d.get("steps", []) as Array):
		idx += 1
		var st: Dictionary = sv
		var extra := ""
		if bool(st.get("applied", true)):
			if st.get("kind", "add") == "mul":
				extra = "  factor=%.4f (divisor=%.4f)" % [float(st.get("factor", 1.0)), float(st.get("divisor", 1.0))]
			elif st.get("kind", "add") == "collapse":
				extra = "  cap_nonpositive: %.3f → %.3f, +dip %.3f" % [
					float(st.get("before", 0.0)), float(st.get("capped_before", 0.0)), float(st.get("dip", 0.0))]
			elif st.get("kind", "add") == "shelf":
				extra = "  band=%d cap=%.0f，min(正向,0) + 回拉 %+.3f" % [
					int(st.get("band", 0)), float(st.get("cap", 0.0)), float(st.get("amount", 0.0))]
			elif st.get("id", "") == "land_decay":
				extra = "  τ=%.0f h" % float(st.get("tau_hours", 0.0))
		else:
			extra = "  （未触发）"
		lines.append("  %2d. %-26s %+9.3f → %+9.3f  (%+.3f)%s" % [
			idx, str(st.get("label", st.get("id", ""))), float(st.get("before", 0.0)),
			float(st.get("after", 0.0)), float(st.get("amount", 0.0)), extra])
	lines.append("")
	lines.append("  ── 合计：%+.3f kt/天（积分 += 此值 × dt_days）" % float(d.get("total", 0.0)))
	lines.append("  提示：随机 noise/jitter 来自该风暴自己的强度子流，不是物理规律；乘子项不能与加法项混算百分比。")
	return "\n".join(lines)
