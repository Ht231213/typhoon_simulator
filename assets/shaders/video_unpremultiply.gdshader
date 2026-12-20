shader_type canvas_item;
// 视频素材抠像：**反预乘（un-premultiply）+ 预乘 alpha 混合**（用户 2026-11-05 定案）
//
// 为什么不用亮度阈值：素材是「半透明动画叠在黑底上」导出的，像素 C = A × F（已被乘过透明度），
// 半透明处天然偏暗。按亮度 <50% 抠会把整圈光晕砍掉（边缘发硬、变暗）。
//
// 正确做法（背景是纯黑，所以最大通道 ≈ 原图 alpha）：
//     a   = max(C.r, C.g, C.b)          // ≈ 原 alpha
//     rgb = C.rgb / max(a, 0.004)       // 反预乘：恢复原本亮度
//     COLOR = vec4(rgb * a, a)          // 输出**预乘**颜色
// 并且必须用预乘混合（blend_premul_alpha），否则半透明处又会变暗 —— 等于没修。
render_mode blend_premul_alpha;

// ------------------------- RGB 三条通道曲线（2026-12-06 定案 + 2026-12-07 色调曲线扩展）---------
// 两种写法（每个通道独立）：
//   ① 常量：`r_curve: 0.0` → 该通道整体渐变到常量（mix 权重控制进度）
//   ② **色调曲线**：`r_curve: [[0,0],[26,127],[255,255]]`（0~255 控制点，逐点采样）
//      → g_out = curve(g_in)，保留原通道的明暗层次，不会变成纯色。
// PathLayer 把 0~255 的曲线点归一化成 0~1，并上传 `*_curve_pts[]` + `*_curve_n`。
const int CURVE_MAX = 8;
uniform float r_curve : hint_range(-1.0, 1.0) = -1.0;
uniform float g_curve : hint_range(-1.0, 1.0) = -1.0;
uniform float b_curve : hint_range(-1.0, 1.0) = -1.0;
uniform int r_curve_n = 0;
uniform int g_curve_n = 0;
uniform int b_curve_n = 0;
uniform vec2 r_curve_pts[CURVE_MAX];
uniform vec2 g_curve_pts[CURVE_MAX];
uniform vec2 b_curve_pts[CURVE_MAX];
// ------------------------- 1D LUT 图片（2026-12-07 用户要求，png 一条 1D LUT 图）-----------------
// 图片按「x = 输入值 0~255，像素通道 = 输出」解码：`g_lut` 取图片 G 通道、r_lut 取 R、b_lut 取 B。
// 写了 `*_lut` 时**优先用 LUT 图片**（覆盖同通道的控制点/常量写法）。
uniform sampler2D r_lut_tex : hint_default_white;
uniform sampler2D g_lut_tex : hint_default_white;
uniform sampler2D b_lut_tex : hint_default_white;
uniform int r_lut_on = 0;
uniform int g_lut_on = 0;
uniform int b_lut_on = 0;
uniform float r_mix : hint_range(0.0, 1.0) = 0.0;
uniform float g_mix : hint_range(0.0, 1.0) = 0.0;
uniform float b_mix : hint_range(0.0, 1.0) = 0.0;
// 档内颜色渐变（用户 2026-11-07）：朝下一档官方色的色相偏移（度）
uniform float tier_hue_deg : hint_range(-180.0, 180.0) = 0.0;
// 额外整体透明度（叠加在 modulate 的 alpha 上，用于淡入淡出/叠化）
uniform float fade : hint_range(0.0, 1.0) = 1.0;


vec3 rgb2hsv(vec3 c) {
	vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
	vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
	vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
	float d = q.x - min(q.w, q.y);
	float e = 1.0e-10;
	return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}


vec3 hsv2rgb(vec3 c) {
	vec4 K = vec4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
	vec3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
	return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}


// 色调曲线采样：分段线性（控制点 x 升序，0~1），v 超出两端用端点值。
float curve_sample(float v, vec2 pts[CURVE_MAX], int n) {
	if (n < 2) {
		return v;
	}
	float x = clamp(v, 0.0, 1.0);
	for (int i = 1; i < n; i++) {
		if (x <= pts[i].x) {
			float dx = max(pts[i].x - pts[i - 1].x, 1.0e-5);
			float t = (x - pts[i - 1].x) / dx;
			return mix(pts[i - 1].y, pts[i].y, t);
		}
	}
	return pts[n - 1].y;
}


// 单通道应用：LUT 图片优先 → 曲线点 → 常量（都没有则直通），最后按 w 与输入混合。
// lut_on=1 时 lut_v 已由调用方从 LUT 图片采样得到。
float apply_channel(float v, float constant, int n, vec2 pts[CURVE_MAX], float w,
		int lut_on, float lut_v) {
	if (w <= 0.001) {
		return v;
	}
	float target = v;
	bool active = false;
	if (lut_on == 1) {
		target = lut_v;
		active = true;
	} else if (n >= 2) {
		target = curve_sample(v, pts, n);
		active = true;
	} else if (constant >= 0.0) {
		target = constant;
		active = true;
	}
	return active ? mix(v, target, w) : v;
}

// 2026-12-20 用户报「图标放大时有格子」：Theora 源像素里的抖动/量化噪声在 8x 放大 +
// 通道曲线提亮后被放大成规则细网格。这里在**预乘 RGBA** 上做 3×3 二项式轻平滑
// （半 texel 偏移，半径 ≈ 1 个源像素）：压掉细网格，又基本不糊轮廓（1x 时源像素 < 屏幕 1px）。
// ⚠ TEXTURE 只能在 fragment() 里用，所以采样内联在 fragment 开头。
// 2026-12-20 用户补充线索：调色（反预乘放大 8bit 量化误差 + 通道曲线压台阶）后出现**色阶断层 banding**。
// 输出前加 ±0.5/255 的有序抖动（Interleaved Gradient Noise）→ 把台阶打散成细噪点，肉眼融合成平滑渐变。
float dither_ign(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

void fragment() {
	vec2 _o = 0.5 / vec2(textureSize(TEXTURE, 0));
	vec4 c = texture(TEXTURE, UV) * 4.0;
	c += texture(TEXTURE, UV + vec2(_o.x, 0.0)) * 2.0;
	c += texture(TEXTURE, UV - vec2(_o.x, 0.0)) * 2.0;
	c += texture(TEXTURE, UV + vec2(0.0, _o.y)) * 2.0;
	c += texture(TEXTURE, UV - vec2(0.0, _o.y)) * 2.0;
	c += texture(TEXTURE, UV + _o) * 1.0;
	c += texture(TEXTURE, UV - _o) * 1.0;
	c += texture(TEXTURE, UV + vec2(_o.x, -_o.y)) * 1.0;
	c += texture(TEXTURE, UV + vec2(-_o.x, _o.y)) * 1.0;
	c /= 16.0;
	float a = max(c.r, max(c.g, c.b));
	vec3 rgb = c.rgb / max(a, 0.004);
	// 档内颜色渐变（先做，保持原 1.2.0 的档内调色行为）
	if (abs(tier_hue_deg) > 0.001) {
		vec3 hsv = rgb2hsv(rgb);
		hsv.x = fract(hsv.x + tier_hue_deg / 360.0);
		rgb = hsv2rgb(hsv);
	}
	// RGB 通道曲线（最后覆盖，带渐变权重）：
	//   ① 1D LUT 图片（优先）：按输入值 x 在图片上采样对应通道（r/.r、g/.g、b/.b）
	//   ② 曲线点：逐点采样 g_out = curve(g_in)，保留原通道层次
	//   ③ 常量：整体渐变到常量（旧行为）
	// 输出仍是预乘 rgb × alpha → alpha=0 的黑底/透明区域不会被填成亮色。
	float r_lut_v = 0.0;
	float g_lut_v = 0.0;
	float b_lut_v = 0.0;
	if (r_lut_on == 1) {
		r_lut_v = texture(r_lut_tex, vec2(clamp(rgb.r, 0.0, 1.0), 0.5)).r;
	}
	if (g_lut_on == 1) {
		g_lut_v = texture(g_lut_tex, vec2(clamp(rgb.g, 0.0, 1.0), 0.5)).g;
	}
	if (b_lut_on == 1) {
		b_lut_v = texture(b_lut_tex, vec2(clamp(rgb.b, 0.0, 1.0), 0.5)).b;
	}
	rgb.r = apply_channel(rgb.r, r_curve, r_curve_n, r_curve_pts, r_mix, r_lut_on, r_lut_v);
	rgb.g = apply_channel(rgb.g, g_curve, g_curve_n, g_curve_pts, g_mix, g_lut_on, g_lut_v);
	rgb.b = apply_channel(rgb.b, b_curve, b_curve_n, b_curve_pts, b_mix, b_lut_on, b_lut_v);
	// 抖动：±0.5/255（在预乘之前加，透明处乘 alpha 后自然衰减）。G 曲线把 0~64 拉到 0~255 时
	// 源 8bit 的 1 级台阶被放大成 ~4 级 → 这里用 IGN 噪点把台阶边界打散。
	float _dn = dither_ign(FRAGCOORD.xy) - 0.5;
	rgb = clamp(rgb + vec3(_dn / 255.0), 0.0, 1.0);
	float out_a = a * fade * COLOR.a;   // COLOR 此时是 modulate
	COLOR = vec4(rgb * out_a, out_a);
}
