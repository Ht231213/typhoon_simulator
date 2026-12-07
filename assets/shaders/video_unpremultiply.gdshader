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

// ------------------------- RGB 三条通道曲线（2026-12-06 用户最终方案）-------------------------
// 每个通道：-1 = 不改；0~1 = 把该通道渐变到该目标值。
// 渐变权重 mix（0~1）由 PathLayer 控制：
//   · r_mix：跨 170 时 0→1（约 1 秒 gradient 过渡）
//   · b_mix：170→190 随强度线性从 0→1（170 时 B 保持原值，190 时 B=1）
//   · g_mix / g_curve：本数据不用（保持原图 G），保留通用能力
uniform float r_curve : hint_range(-1.0, 1.0) = -1.0;
uniform float g_curve : hint_range(-1.0, 1.0) = -1.0;
uniform float b_curve : hint_range(-1.0, 1.0) = -1.0;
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

void fragment() {
	vec4 c = texture(TEXTURE, UV);
	float a = max(c.r, max(c.g, c.b));
	vec3 rgb = c.rgb / max(a, 0.004);
	// 档内颜色渐变（先做，保持原 1.2.0 的档内调色行为）
	if (abs(tier_hue_deg) > 0.001) {
		vec3 hsv = rgb2hsv(rgb);
		hsv.x = fract(hsv.x + tier_hue_deg / 360.0);
		rgb = hsv2rgb(hsv);
	}
	// RGB 通道曲线（最后覆盖，带渐变权重）：
	//   R 通道 -> r_curve（190+ 为 0：红压到底）
	//   B 通道 -> b_curve（190+ 为 1：蓝拉满；170→190 由 b_mix 从原值渐变到 1）
	//   G 通道保持（g_curve=-1 时不动）→ 最终 ≈ (0, G, 1) 亮青蓝
	// 输出仍是预乘 rgb × alpha → alpha=0 的黑底/透明区域不会被填成亮蓝。
	if (r_mix > 0.001 && r_curve >= 0.0) {
		rgb.r = mix(rgb.r, r_curve, r_mix);
	}
	if (g_mix > 0.001 && g_curve >= 0.0) {
		rgb.g = mix(rgb.g, g_curve, g_mix);
	}
	if (b_mix > 0.001 && b_curve >= 0.0) {
		rgb.b = mix(rgb.b, b_curve, b_mix);
	}
	float out_a = a * fade * COLOR.a;   // COLOR 此时是 modulate
	COLOR = vec4(rgb * out_a, out_a);
}
