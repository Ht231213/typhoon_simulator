extends RefCounted
## 1.3.1-beta.2：每场台风结束生成一张小路径图（256×205，低清、只画这一场的路径）。
## 存 `saves/path_img/<session>_<idx>.png`；记录里的 `path_image` 是相对 saves/ 的路径。
## 纯 Image 像素绘制（不依赖 SubViewport/Texture），可在结算瞬间同步完成；无需底图。
##
## 画面：深色底 + 按风速分级的路径线（Const.track_color）+ 绿点起点 / 红点终点。
## 路径按自身 bbox 自适应放大（留 14px 边距），所以小台风也看得清；固定 256×205。

const IMG_W := 256
const IMG_H := 205
const PAD := 14.0
const BG_COLOR := Color(0.035, 0.052, 0.075, 1.0)
const LINE_HALF := 1.55
const START_COLOR := Color(0.55, 1.0, 0.62, 1.0)
const END_COLOR := Color(1.0, 0.42, 0.42, 1.0)


## 生成 Image（不落盘）。points 为世界坐标（0..1080 / 0..864），intensities=kt，phases=Storm.Phase。
static func render(points: PackedVector2Array, intensities: PackedFloat32Array, phases: PackedInt32Array) -> Image:
	var img := Image.create(IMG_W, IMG_H, false, Image.FORMAT_RGBA8)
	img.fill(BG_COLOR)
	var n: int = points.size()
	if n < 2:
		return img
	var minp := Vector2(1e18, 1e18)
	var maxp := Vector2(-1e18, -1e18)
	for p in points:
		minp.x = minf(minp.x, p.x)
		minp.y = minf(minp.y, p.y)
		maxp.x = maxf(maxp.x, p.x)
		maxp.y = maxf(maxp.y, p.y)
	var bw: float = maxf(maxp.x - minp.x, 1.0)
	var bh: float = maxf(maxp.y - minp.y, 1.0)
	var scale: float = minf((float(IMG_W) - 2.0 * PAD) / bw, (float(IMG_H) - 2.0 * PAD) / bh)
	var off := Vector2(
		(float(IMG_W) - bw * scale) * 0.5 - minp.x * scale,
		(float(IMG_H) - bh * scale) * 0.5 - minp.y * scale)

	var prev := Vector2(points[0].x * scale + off.x, points[0].y * scale + off.y)
	for i in range(1, n):
		var cur := Vector2(points[i].x * scale + off.x, points[i].y * scale + off.y)
		var kt: float = float(intensities[i]) if i < intensities.size() else 0.0
		var ph: int = int(phases[i]) if i < phases.size() else int(Storm.Phase.TROPICAL)
		_stamp_line(img, prev, cur, _color_for(kt, ph), LINE_HALF)
		prev = cur
	_stamp_disc(img, Vector2(points[0].x * scale + off.x, points[0].y * scale + off.y), 3.2, START_COLOR)
	_stamp_disc(img, Vector2(points[n - 1].x * scale + off.x, points[n - 1].y * scale + off.y), 3.2, END_COLOR)
	return img


## 生成并写到 abs_path；目录不存在会自动建。成功返回 true。
static func save_png(points: PackedVector2Array, intensities: PackedFloat32Array, phases: PackedInt32Array, abs_path: String) -> bool:
	var dir := abs_path.get_base_dir()
	if dir != "":
		DirAccess.make_dir_recursive_absolute(dir)
	var img := render(points, intensities, phases)
	var err := img.save_png(abs_path)
	return err == OK


static func _color_for(kt: float, phase: int) -> Color:
	if phase == int(Storm.Phase.SUBTROPICAL):
		return Color8(64, 191, 255) if kt < 34.0 else Color8(64, 255, 207)
	if phase != int(Storm.Phase.TROPICAL):
		return Color8(240, 240, 240) if kt <= 64.0 else Color8(239, 239, 0)
	return Const.track_color(kt)


static func _stamp_line(img: Image, a: Vector2, b: Vector2, col: Color, half: float) -> void:
	var d := b - a
	var length := d.length()
	if length < 0.01:
		_stamp_disc(img, a, half, col)
		return
	var steps := maxi(1, int(ceil(length / 0.45)))
	for s in range(steps + 1):
		var p := a + d * (float(s) / float(steps))
		_stamp_disc(img, p, half, col)


static func _stamp_disc(img: Image, center: Vector2, radius: float, col: Color) -> void:
	var x0 := int(floor(center.x - radius))
	var x1 := int(ceil(center.x + radius))
	var y0 := int(floor(center.y - radius))
	var y1 := int(ceil(center.y + radius))
	var r2 := radius * radius
	for y in range(y0, y1 + 1):
		if y < 0 or y >= IMG_H:
			continue
		for x in range(x0, x1 + 1):
			if x < 0 or x >= IMG_W:
				continue
			var dx := float(x) + 0.5 - center.x
			var dy := float(y) + 0.5 - center.y
			if dx * dx + dy * dy <= r2:
				img.set_pixel(x, y, col)
