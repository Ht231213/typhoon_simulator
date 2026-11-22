extends RefCounted
## 设置界面「分组蓝框」统一样式（2026-11-22 用户要求恢复 1.2.0 样式）。
##
## 1.2.0（dd215c9）`SimSettings.tscn` 里的 `StyleBoxFlat_best`：
##   content_margin 左16/上10/右12/下10
##   bg_color = Color(0.42, 0.62, 1, 0.10)
##   左边框 4 px，border_color = Color(0.45, 0.72, 1, 0.75)
##   右上/右下圆角 6（左边贴边不圆角）
##
## 现在用于 5 个分组：导出（路径图片导出 / 最佳路径数据集）、
## 模拟（模拟选项 / 环境参数）、预设（方案，含扩展图标）。

const BG_COLOR := Color(0.42, 0.62, 1.0, 0.10)
const BORDER_COLOR := Color(0.45, 0.72, 1.0, 0.75)
const TITLE_FONT_SIZE := 18


## 新建一个分组蓝框：标题 + 按顺序收进 nodes（自动从原父节点摘下来）
static func group_box(title: String, nodes: Array) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", group_style())
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 6)
	panel.add_child(rows)
	var heading := Label.new()
	heading.text = title
	heading.add_theme_font_size_override("font_size", TITLE_FONT_SIZE)
	rows.add_child(heading)
	for n in nodes:
		if n == null:
			continue
		if not is_instance_valid(n):
			continue
		if n.get_parent() != null:
			n.get_parent().remove_child(n)
		rows.add_child(n)
	return panel


## 1.2.0 蓝色框的 StyleBoxFlat（参数逐项对齐 dd215c9）
static func group_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.content_margin_left = 16.0
	s.content_margin_top = 10.0
	s.content_margin_right = 12.0
	s.content_margin_bottom = 10.0
	s.bg_color = BG_COLOR
	s.border_width_left = 4
	s.border_color = BORDER_COLOR
	s.corner_radius_top_right = 6
	s.corner_radius_bottom_right = 6
	return s
