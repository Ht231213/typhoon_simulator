extends RefCounted
const SeedStreams := preload("res://scripts/SeedStreams.gd")
## 1.3.1 环境场：1° 月场（SST / D26；旧 shear 月场仅作缺数据退路）+ stage2b NCEP 2018 逐日回放（shear / RH600 / landT）。
##
## 数据：`res://assets/env/manifest.json` + 12 帧 PNG/变量（100×80，row0=最北，col0=最西）。
##   · 1.3.1 打包修复：优先用 `load("res://...png")` 读**已导入的 Texture2D** → `get_image()`
##     （导出 pck 里只有 imported .ctex，没有原 PNG；直接用 Image.load_from_file 会读不到）；
##     若资源不可用再回落 `Image.load_from_file()` 读原图。两条路最终都得到 100×80 的 Image；
##   · 灰度码 → 物理值：value = code/255 × (vmax−vmin) + vmin；
##   · 月合成为**月间线性**：month_frac = (month−1) + (day−1)/days_in_month(month, year)，12→1 wrap；
##   · 固定季节（GameSettings.pause_timeline）：直接取 season_fixed_month 那一月、不插值；
##   · 空间：按格中心（90.5, 69.5）1° 间距做双线性；边界夹紧（不 wrap）。
##   · stage2b（研究 22）：风切变改为 NCEP/NCAR R1 2018 逐日回放 u200/u850/v200/v850 重建；
##     RH600→organize r；air.sig995→陆面温度（只显示）。**AR(1) 已退役、无随机。**
##
## SST 用法（TyphoonSim）：`storm.sst_here = clamp(EnvField.sst(lat, lon, mf) + GameSettings.mean_sst, …)`
##   mean_sst 是**全局偏移**（默认 0），不是旧的「平均海温 30℃」。
## 风切变用法：`storm.shear = max(0, EnvField.shear(lat, lon, mf))`，单位 kt；固定月=月气候态，逐日=365 天线性插值。

const BASE_DIR := "res://assets/env/"
const NLON := 100
const NLAT := 80
const LON_CENTER0 := 90.5
const LAT_CENTER0 := 69.5
const NCELLS := NLON * NLAT

## 每个变量的编码范围 + 12 张图的相对路径模板（按 manifest.json 的变量条目）
const VARS := {
	"sst": {"vmin": 0.0, "vmax": 32.0, "file": "sst/sst_m%02d.png"},
	"shear": {"vmin": 0.0, "vmax": 80.0, "file": "shear/shear_m%02d.png"},
	# 1.3.1-beta.3 stage2c：D26（26℃ 等温线深度，m）WOA 月气候态；code 0 = 陆地/无 26℃ 等温线
	"d26": {"vmin": 0.0, "vmax": 200.0, "file": "d26/d26_m%02d.png"},
}

## 1.3.1-beta.3 stage2b：NCEP/NCAR R1 Daily Averages 2018 逐日回放（研究 22 号）。
## assets/env/daily_2018/{u200,u850,v200,v850,rh600,tland}.bin + manifest.json
## [day][lat][lon]，2.5°，90..190E / -10..70N → 41×33；F=clim_month+(D_2018−mean_month_2018)。
const DAILY_DIR := "res://assets/env/daily_2018/"
const DAILY_NLON := 41
const DAILY_NLAT := 33
const DAILY_NCELLS := DAILY_NLON * DAILY_NLAT
const DAILY_DAYS := 365
const DAILY_LON0 := 90.0
const DAILY_LAT0 := 70.0
const DAILY_DLON := 2.5
const DAILY_DLAT := 2.5
const DAILY_YEAR := 2018
## 2018 非闰年各月天数；day index 0=Jan 1 … 364=Dec 31。
const DAILY_MONTH_LENS: Array[int] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
static var _daily_loaded := false
static var _daily_ok := false
static var _daily_fields: Dictionary = {}
static var _daily_clim: Dictionary = {}

static var _months: Dictionary = {}            # var_name → Array[PackedFloat32Array]（12）
## 2026-12-21：SST 的陆地/无数据掩膜 —— sst 每月每格 code==0 即陆地/无数据（1=land，0=ocean）。
## 陆地判定按「1° 格」判断（格心 code==0 → 该格 range 全算陆地）；不能用双线性混出来的 0℃。
static var _land_masks: Dictionary = {}       # "sst" → Array[PackedByteArray]（12）
## stage2c：192 格面积平均的 D26 月场缓存（12 × PackedFloat32Array(192)；0=无定义）
static var _d26_cell_months: Array = []
static var _noise := PackedFloat32Array()       # 8000 格 AR(1) 当前值（kt）
static var _noise_day_key := -99999999
static var _noise_rng := RandomNumberGenerator.new()
static var _noise_rng_ready := false


# ============================ 月场加载 ============================

## 数据是否齐全（12 个月份 PNG 都在）。F3+W 等显示开关用它判断能否开图。
static func has_variable(var_name: String) -> bool:
	if not VARS.has(var_name):
		return false
	var template: String = str((VARS[var_name] as Dictionary).get("file", ""))
	if template == "":
		return false
	for m in range(1, 13):
		var p := BASE_DIR + (template % m)
		# 编辑器里原 PNG 存在（FileAccess 为真）；导出包里只有 imported .ctex（ResourceLoader 为真）
		if not (ResourceLoader.exists(p) or FileAccess.file_exists(p)):
			return false
	return true


## 读一个月份的图：优先已导入的 Texture2D（导出包只有 .ctex），不行再读原始 PNG。
static func _load_month_image(res_path: String) -> Image:
	if ResourceLoader.exists(res_path):
		var tex_res: Resource = load(res_path)
		if tex_res is Texture2D:
			var tex_img: Image = (tex_res as Texture2D).get_image()
			if tex_img != null:
				if tex_img.is_compressed():
					tex_img.decompress()
				return tex_img
	var abs_path := ProjectSettings.globalize_path(res_path)
	return Image.load_from_file(abs_path)


static func _ensure_loaded(var_name: String) -> Array:
	if _months.has(var_name):
		return _months[var_name]
	var out: Array = []
	var spec: Dictionary = VARS.get(var_name, {})
	if spec.is_empty():
		push_warning("[EnvField] 未知变量：%s" % var_name)
		_months[var_name] = out
		return out
	var vmin: float = float(spec.get("vmin", 0.0))
	var vmax: float = float(spec.get("vmax", 1.0))
	var template: String = str(spec.get("file", ""))
	var masks: Array = []                       # sst: 每月一份 PackedByteArray（1=陆地/无数据）
	for m in range(1, 13):
		var rel := template % m
		var img: Image = _load_month_image(BASE_DIR + rel)
		var arr := PackedFloat32Array()
		arr.resize(NCELLS)
		var mask := PackedByteArray()
		mask.resize(NCELLS)
		if img == null:
			push_warning("[EnvField] 读不到环境场图：%s（按 0 处理）" % (BASE_DIR + rel))
		else:
			if img.get_width() != NLON or img.get_height() != NLAT:
				push_warning("[EnvField] %s 尺寸 %dx%d ≠ 100x80" % [rel, img.get_width(), img.get_height()])
			for r in range(mini(img.get_height(), NLAT)):
				for c in range(mini(img.get_width(), NLON)):
					var code: float = roundf(img.get_pixel(c, r).r * 255.0)
					# sst 的 code==0 = 陆地/无数据 → 掩膜标记；数值本身仍填 0（双线性时按掩膜忽略）
					if var_name == "sst" and code <= 0.0:
						mask[r * NLON + c] = 1
					arr[r * NLON + c] = code / 255.0 * (vmax - vmin) + vmin
		out.append(arr)
		if var_name == "sst":
			masks.append(mask)
	_months[var_name] = out
	if var_name == "sst":
		_land_masks[var_name] = masks
	return out


# ============================ 月分数 / 采样 ============================

## 某日期 → 月分数（0=1月，... 11=12月；12 月 31 日在闰年可为 11.999…，wrap 在采样里做）。
static func month_frac_for(month: int, day: int, year: int) -> float:
	var m := clampi(month, 1, 12)
	return float(m - 1) + float(day - 1) / float(maxi(1, Const.days_in_month(m, year)))


## 当前日期（或固定季节）对应的采样月分数。固定季节：取固定月**不插值** → 整数下标。
static func current_month_frac() -> float:
	if GameSettings.pause_timeline:
		return float(clampi(GameSettings.season_fixed_month, 1, 12) - 1)
	return month_frac_for(SimClock.month, SimClock.day, SimClock.year)


static func _bilinear(arr: PackedFloat32Array, x: float, y: float) -> float:
	if arr.size() < NCELLS:
		return 0.0
	var xc := clampf(x, 0.0, float(NLON - 1))
	var yc := clampf(y, 0.0, float(NLAT - 1))
	var x0 := int(floor(xc))
	var y0 := int(floor(yc))
	var x1 := mini(x0 + 1, NLON - 1)
	var y1 := mini(y0 + 1, NLAT - 1)
	var fx := xc - float(x0)
	var fy := yc - float(y0)
	var v00 := arr[y0 * NLON + x0]
	var v10 := arr[y0 * NLON + x1]
	var v01 := arr[y1 * NLON + x0]
	var v11 := arr[y1 * NLON + x1]
	return lerpf(lerpf(v00, v10, fx), lerpf(v01, v11, fx), fy)


## ============================ SST 陆地 / 无数据（2026-12-21 紧急修） ============================
## sst 的 code==0 是陆地/无数据 → 绝不能当 0℃ 参与双线性/显示。
## 陆地判定按「1° 格」：格心 code==0 → 该格整个范围（lon∈[90+col,91+col)、lat∈(69−row,70−row]）算陆地。
static func _cell_index_from_latlon(lat: float, lon: float) -> int:
	var col := clampi(int(floor(lon - 90.0)), 0, NLON - 1)
	var row := clampi(int(floor(70.0 - lat)), 0, NLAT - 1)
	return row * NLON + col


static func _sst_land_mask_for(month_frac: float) -> PackedByteArray:
	_ensure_loaded("sst")
	var masks: Array = _land_masks.get("sst", [])
	if masks.is_empty():
		return PackedByteArray()
	var mi := int(floor(fposmod(month_frac, 12.0))) % 12
	return masks[mi]


## 该点所在的 1° SST 格是否「陆地 / 无数据」（格心 code==0）。
static func sst_is_land(lat: float, lon: float, month_frac: float) -> bool:
	var mask := _sst_land_mask_for(month_frac)
	if mask.size() < NCELLS:
		return false
	return mask[_cell_index_from_latlon(lat, lon)] != 0


## SST 专用双线性：忽略陆地/无数据角点并重新归一化权重
## （不然 0℃ 的陆地把近岸海温拉低）。四角全陆地 → NAN。
static func _bilinear_sst(arr: PackedFloat32Array, mask: PackedByteArray, x: float, y: float) -> float:
	if arr.size() < NCELLS or mask.size() < NCELLS:
		return NAN
	var xc := clampf(x, 0.0, float(NLON - 1))
	var yc := clampf(y, 0.0, float(NLAT - 1))
	var x0 := int(floor(xc))
	var y0 := int(floor(yc))
	var x1 := mini(x0 + 1, NLON - 1)
	var y1 := mini(y0 + 1, NLAT - 1)
	var fx := xc - float(x0)
	var fy := yc - float(y0)
	var w00 := (1.0 - fx) * (1.0 - fy)
	var w10 := fx * (1.0 - fy)
	var w01 := (1.0 - fx) * fy
	var w11 := fx * fy
	var acc := 0.0
	var sumw := 0.0
	var i00 := y0 * NLON + x0
	var i10 := y0 * NLON + x1
	var i01 := y1 * NLON + x0
	var i11 := y1 * NLON + x1
	if mask[i00] == 0:
		acc += arr[i00] * w00
		sumw += w00
	if mask[i10] == 0:
		acc += arr[i10] * w10
		sumw += w10
	if mask[i01] == 0:
		acc += arr[i01] * w01
		sumw += w01
	if mask[i11] == 0:
		acc += arr[i11] * w11
		sumw += w11
	if sumw <= 0.000001:
		return NAN
	return acc / sumw


## 通用采样：空间双线性 + 月间线性（12→1 wrap）。lat 纬度（北正），lon 经度（0–360 制）。
## ⚠ 1.3.1：sst 遇到陆地/无数据 → 返回 NAN（调用方必须先用 sst_is_land() 判陆地；
##   或像 TyphoonSim 一样陆地直接用 Const.LAND_SST）。shear 无此问题。
static func sample(var_name: String, lat: float, lon: float, month_frac: float) -> float:
	var months := _ensure_loaded(var_name)
	if months.is_empty():
		return 0.0
	var x := (lon - LON_CENTER0)        # dlon = 1.0°
	var y := (LAT_CENTER0 - lat)        # dlat = −1.0°
	var m := fposmod(month_frac, 12.0)
	var m0 := int(floor(m))
	if m0 >= 12:
		m0 = 0
	var m1 := (m0 + 1) % 12
	var t := m - float(m0)
	if months.size() < 12:
		m0 = 0
		m1 = 0
		t = 0.0
	if var_name == "sst":
		if sst_is_land(lat, lon, month_frac):
			return NAN
		var masks: Array = _land_masks.get("sst", [])
		if masks.size() < 12:
			return NAN
		var a := _bilinear_sst(months[m0], masks[m0], x, y)
		var b := _bilinear_sst(months[m1], masks[m1], x, y)
		if is_nan(a) and is_nan(b):
			return NAN
		if is_nan(a):
			return b
		if is_nan(b):
			return a
		return lerpf(a, b, t)
	var a2 := _bilinear(months[m0], x, y)
	var b2 := _bilinear(months[m1], x, y)
	return lerpf(a2, b2, t)


static func sst(lat: float, lon: float, month_frac: float) -> float:
	return sample("sst", lat, lon, month_frac)


static func shear(lat: float, lon: float, month_frac: float) -> float:
	# stage2b：风切变 = NCEP 2018 逐日回放的 u200/u850/v200/v850 分量重建（无 AR(1)、无随机）。
	# F = clim_month + (D_2018 − mean_month_2018)，u/v 各自加距平后再取向量差；固定月为月气候态。
	_ensure_daily_loaded()
	if not _daily_ok:
		return sample("shear", lat, lon, month_frac)  # 资产缺失时仅作退路，不参与正常模型
	var u200 := _daily_value("u200", lat, lon, month_frac)
	var u850 := _daily_value("u850", lat, lon, month_frac)
	var v200 := _daily_value("v200", lat, lon, month_frac)
	var v850 := _daily_value("v850", lat, lon, month_frac)
	return shear_from_uv(u200, u850, v200, v850)


# ============================ D26（stage2c，研究 23 号）============================
## 1° D26 双线性：把 0（陆地/无 26℃ 等温线）当无数据，忽略该角并重新归一化权重，
## 四角全无 → 0。避免把「无定义」混成很浅的暖层而触发最大冷池缩放。
static func _bilinear_positive(arr: PackedFloat32Array, x: float, y: float) -> float:
	if arr.size() < NCELLS:
		return 0.0
	var xc := clampf(x, 0.0, float(NLON - 1))
	var yc := clampf(y, 0.0, float(NLAT - 1))
	var x0 := int(floor(xc))
	var y0 := int(floor(yc))
	var x1 := mini(x0 + 1, NLON - 1)
	var y1 := mini(y0 + 1, NLAT - 1)
	var fx := xc - float(x0)
	var fy := yc - float(y0)
	var w00 := (1.0 - fx) * (1.0 - fy)
	var w10 := fx * (1.0 - fy)
	var w01 := (1.0 - fx) * fy
	var w11 := fx * fy
	var acc := 0.0
	var sumw := 0.0
	var i00 := y0 * NLON + x0
	var i10 := y0 * NLON + x1
	var i01 := y1 * NLON + x0
	var i11 := y1 * NLON + x1
	if arr[i00] > 0.0:
		acc += arr[i00] * w00
		sumw += w00
	if arr[i10] > 0.0:
		acc += arr[i10] * w10
		sumw += w10
	if arr[i01] > 0.0:
		acc += arr[i01] * w01
		sumw += w01
	if arr[i11] > 0.0:
		acc += arr[i11] * w11
		sumw += w11
	if sumw <= 0.000001:
		return 0.0
	return acc / sumw


## 点采样：1° D26 双线性 + 月间线性（同 sst 的掩膜思路：0=无定义，不当 0m）。
## 全月无定义 → 0；若仅一侧月份无定义，用有定义的那一侧（和 sst 的月缺测处理一致）。
static func d26(lat: float, lon: float, month_frac: float) -> float:
	var months := _ensure_loaded("d26")
	if months.is_empty():
		return 0.0
	var x := lon - LON_CENTER0
	var y := LAT_CENTER0 - lat
	var m := fposmod(month_frac, 12.0)
	var m0 := int(floor(m))
	if m0 >= 12:
		m0 = 0
	var m1 := (m0 + 1) % 12
	var t := m - float(m0)
	if months.size() < 12:
		m0 = 0
		m1 = 0
		t = 0.0
	var a := _bilinear_positive(months[m0], x, y)
	var b := _bilinear_positive(months[m1], x, y)
	if a <= 0.0:
		return b
	if b <= 0.0:
		return a
	return lerpf(a, b, t)


## 192 格面积平均 D26 月场（1° 格心在格内，按 cos(lat) 面积权重；正值才计入平均）。
## 若该 192 格覆盖的 1° 点全部无定义 → 0（调用方 warm_layer_factor 必须 fallback 1.0）。
static func _ensure_d26_cell_months() -> void:
	if not _d26_cell_months.is_empty():
		return
	var months := _ensure_loaded("d26")
	if months.size() < 12:
		return
	var cover: Array = []
	var wsum := PackedFloat32Array()
	wsum.resize(Const.CELL_COUNT)
	for rr in NLAT:
		var lat := LAT_CENTER0 - float(rr)
		var w := cos(deg_to_rad(lat))
		for cc in NLON:
			var lon := LON_CENTER0 + float(cc)
			var cell0 := Const.cell_index_from_world(
				Const.world_from_uv(Const.uv_from_lonlat(lon, lat))) - 1
			cover.append([rr * NLON + cc, cell0, w])
			wsum[cell0] += w
	var built: Array = []
	for m in 12:
		var arr := PackedFloat32Array()
		arr.resize(Const.CELL_COUNT)
		var src: PackedFloat32Array = months[m]
		for item in cover:
			var val := src[int(item[0])]
			if val > 0.0:
				arr[int(item[1])] += val * float(item[2])
		for i in Const.CELL_COUNT:
			if wsum[i] > 0.0:
				arr[i] = arr[i] / wsum[i]
		built.append(arr)
	_d26_cell_months = built


## 取 1-based 192 格的海温层面积平均 D26（m，月间线性；0=全格无定义）。
static func d26_cell(cell_index: int, month_frac: float) -> float:
	if cell_index < 1 or cell_index > Const.CELL_COUNT:
		return 0.0
	_ensure_d26_cell_months()
	if _d26_cell_months.size() < 12:
		return 0.0
	var m := fposmod(month_frac, 12.0)
	var m0 := int(floor(m)) % 12
	var m1 := (m0 + 1) % 12
	var t := m - float(floor(m))
	var a: PackedFloat32Array = _d26_cell_months[m0]
	var b: PackedFloat32Array = _d26_cell_months[m1]
	return lerpf(a[cell_index - 1], b[cell_index - 1], t)


# ============================ NCEP 2018 逐日回放（stage2b）============================
static func has_daily() -> bool:
	_ensure_daily_loaded()
	return _daily_ok


## 首次需要 shear / rh600 / land_t 时载入 6 个 int16 全场到 float32（~12 MB）。数据缺 → _daily_ok=false，
## shear 可回退旧月场（保证不崩）；正常资源完整时总是逐日回放，无随机数。
static func _ensure_daily_loaded() -> void:
	if _daily_loaded:
		return
	_daily_loaded = true
	_daily_ok = false
	var mpath := DAILY_DIR + "manifest.json"
	if not FileAccess.file_exists(mpath):
		push_warning("[EnvField] 找不到逐日回放 manifest：%s" % mpath)
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(mpath))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("[EnvField] 逐日回放 manifest 解析失败")
		return
	var md: Dictionary = parsed
	if int(md.get("days", 0)) != DAILY_DAYS:
		push_warning("[EnvField] 逐日回放 days=%s ≠ %d" % [str(md.get("days", "?")), DAILY_DAYS])
		return
	var varm: Variant = md.get("vars", null)
	if typeof(varm) != TYPE_DICTIONARY:
		return
	var need := ["u200", "u850", "v200", "v850", "rh600", "tland"]
	var loaded: Dictionary = {}
	for name in need:
		var specv: Variant = (varm as Dictionary).get(name, null)
		if typeof(specv) != TYPE_DICTIONARY:
			push_warning("[EnvField] 逐日回放 manifest 缺变量 %s" % name)
			return
		var spec: Dictionary = specv
		var fpath := DAILY_DIR + str(spec.get("file", name + ".bin"))
		if not FileAccess.file_exists(fpath):
			push_warning("[EnvField] 找不到逐日回放文件：%s" % fpath)
			return
		var raw: PackedByteArray = FileAccess.get_file_as_bytes(fpath)
		if raw.size() != DAILY_DAYS * DAILY_NCELLS * 2:
			push_warning("[EnvField] %s 字节数 %d ≠ %d" % [fpath, raw.size(), DAILY_DAYS * DAILY_NCELLS * 2])
			return
		var scale := float(spec.get("scale", 0.01))
		var offset := float(spec.get("offset", 0.0))
		var arr := PackedFloat32Array()
		arr.resize(DAILY_DAYS * DAILY_NCELLS)
		for i in arr.size():
			arr[i] = float(raw.decode_s16(i * 2)) * scale + offset
		loaded[name] = arr
	if loaded.size() != need.size():
		return
	_daily_fields = loaded
	# 固定月（pause_timeline）→ 该月气候态。由 F 的月内均值得到（F 的距平月均=0，等价 clim_month）。
	var clims: Dictionary = {}
	for name in need:
		var blob: PackedFloat32Array = loaded[name]
		var months: Array = []
		var day0 := 0
		for m in 12:
			var cnt: int = int(DAILY_MONTH_LENS[m])
			var acc := PackedFloat32Array()
			acc.resize(DAILY_NCELLS)
			for dd in cnt:
				var base_i: int = (day0 + dd) * DAILY_NCELLS
				for i in DAILY_NCELLS:
					acc[i] += blob[base_i + i]
			var inv := 1.0 / float(cnt)
			for i in DAILY_NCELLS:
				acc[i] *= inv
			months.append(acc)
			day0 += cnt
		clims[name] = months
	_daily_clim = clims
	_daily_ok = true


## 在 41×33 的 2.5° 网格上双线性（x/y 是格点单位，边界夹紧）；base 为当天切片起点或 0（气候月）。
static func _daily_grid_sample(arr: PackedFloat32Array, base: int, lat: float, lon: float) -> float:
	var x := clampf((lon - DAILY_LON0) / DAILY_DLON, 0.0, float(DAILY_NLON - 1))
	var y := clampf((DAILY_LAT0 - lat) / DAILY_DLAT, 0.0, float(DAILY_NLAT - 1))
	var x0 := int(floor(x))
	var y0 := int(floor(y))
	var x1 := mini(x0 + 1, DAILY_NLON - 1)
	var y1 := mini(y0 + 1, DAILY_NLAT - 1)
	var fx := x - float(x0)
	var fy := y - float(y0)
	var i00: int = base + y0 * DAILY_NLON + x0
	var i10: int = base + y0 * DAILY_NLON + x1
	var i01: int = base + y1 * DAILY_NLON + x0
	var i11: int = base + y1 * DAILY_NLON + x1
	return lerpf(lerpf(arr[i00], arr[i10], fx), lerpf(arr[i01], arr[i11], fx), fy)


## 逐日回放取值：pause_timeline=true → 固定月气候态（不插值）；否则 doy_f=month_frac/12×365 线性插值。
static func _daily_value(name: String, lat: float, lon: float, month_frac: float) -> float:
	_ensure_daily_loaded()
	if not _daily_ok:
		return NAN
	if GameSettings.pause_timeline:
		var mi: int = int(floorf(fposmod(month_frac, 12.0) + 1e-7)) % 12
		var months: Array = _daily_clim[name]
		var carr: PackedFloat32Array = months[mi]
		return _daily_grid_sample(carr, 0, lat, lon)
	var m: float = fposmod(month_frac, 12.0)
	var doy: float = m / 12.0 * 365.0
	var fday: float = floorf(doy)
	var i0: int = int(fday) % DAILY_DAYS
	var i1: int = (i0 + 1) % DAILY_DAYS
	var frac: float = doy - fday
	var fld: PackedFloat32Array = _daily_fields[name]
	var a := _daily_grid_sample(fld, i0 * DAILY_NCELLS, lat, lon)
	var b := _daily_grid_sample(fld, i1 * DAILY_NCELLS, lat, lon)
	return lerpf(a, b, frac)


## 由 u/v 分量重建垂直切变（kt）。u200/u850/v200/v850 各自先加距平，再取向量差（不能对切变标量加距平）。
static func shear_from_uv(u200: float, u850: float, v200: float, v850: float) -> float:
	var du := u200 - u850
	var dv := v200 - v850
	return sqrt(du * du + dv * dv) * 1.94384


## RH600（%，2018 逐日回放；固定月为月气候态）。
static func rh600(lat: float, lon: float, month_frac: float) -> float:
	var v := _daily_value("rh600", lat, lon, month_frac)
	if is_nan(v):
		return 100.0  # 无数据 → dry=0（不额外惩罚）
	return v


## 陆面温度（℃，air.sig995；只做显示，不喂 sst_effect / MPI / 强度）。固定月=月气候态。
static func land_t(lat: float, lon: float, month_frac: float) -> float:
	var v := _daily_value("tland", lat, lon, month_frac)
	if is_nan(v):
		return NAN
	return v - 273.15


# ============================ 旧 AR(1) 快照字段（stage2b 已退役，仅留 schema 兼容） ============================
## 1.3.1-beta.3 stage2b：切变天气噪声已由 NCEP 2018 逐日回放替代，AR(1) 不再步进、不再影响任何物理。
## bind/get/set 仅为旧 stage1/stage2a 快照的 environment 段兼容；新快照 noise 恒为空数组。
## 1.3.1-beta.3 stage1：会话开始时由 TyphoonSim 注入主种子派生的 env_noise_rng。
static func bind_noise_rng(rng: RandomNumberGenerator) -> void:
	_noise_rng = rng
	_noise_rng_ready = true
	_noise = PackedFloat32Array()
	_noise_day_key = -99999999


## 快照兼容用：旧格式的 noise/day_key/rng；stage2b 后 noise 为空、day_key 不再推进。
static func get_noise_state() -> Dictionary:
	var arr: Array = []
	arr.resize(_noise.size())
	for i in _noise.size():
		arr[i] = float(_noise[i])
	return {"noise": arr, "day_key": _noise_day_key, "rng": SeedStreams.rng_to_dict(_noise_rng)}


static func set_noise_state(d: Dictionary) -> bool:
	var raw: Variant = d.get("noise", null)
	if typeof(raw) != TYPE_ARRAY:
		return false
	var arr: Array = raw
	var packed := PackedFloat32Array()
	packed.resize(arr.size())
	for i in arr.size():
		if typeof(arr[i]) != TYPE_FLOAT and typeof(arr[i]) != TYPE_INT:
			return false
		packed[i] = float(arr[i])
	var rng := _noise_rng
	if not SeedStreams.rng_from_dict(rng, d.get("rng", {})):
		return false
	_noise_rng = rng
	_noise = packed
	_noise_day_key = int(d.get("day_key", -99999999))
	_noise_rng_ready = true
	return true


## 测试/自检用：丢弃已加载的月场与 legacy noise 状态。逐日回放静态表不在此清除（不可变资产）。
static func reset_cache() -> void:
	_months.clear()
	_land_masks.clear()
	_d26_cell_months.clear()
	_noise = PackedFloat32Array()
	_noise_day_key = -99999999
	_noise_rng_ready = false
