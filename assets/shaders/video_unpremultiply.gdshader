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

// 可选调色（在反预乘之后乘，避免被 alpha 干扰）；默认白色 = 不调
uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
// 色相旋转（度）：保持饱和度和亮度，白色像素（低饱和）不受影响
uniform float hue_shift_deg : hint_range(-180.0, 180.0) = 0.0;
// 目标色相（度，0~360；<0 = 不用目标色相模式）。
// ⚠ 2026-12-06 修「反色/绿斑」：固定平移 hue_shift 会把素材里原本偏青的像素推到绿色。
//   目标色相模式改为把每个彩色像素的色相**朝同一个目标拉近**（最短路径），
//   这样红/橙/品红都收敛到青蓝，而原本已经青的像素不会被推过头 → 不会出现绿斑。
uniform float hue_target_deg : hint_range(-1.0, 360.0) = -1.0;
// 目标色相拉近强度（0~1）：1 = 全部收到目标色相（环流几乎纯青）；0 = 不动
uniform float hue_target_pull : hint_range(0.0, 1.0) = 1.0;
// 饱和度倍率（2026-12-06 超顶超 170+/190+ 蓝白特效）：1.0 = 不变，>1 = 更艳（可拉满）
uniform float saturation : hint_range(0.0, 5.0) = 1.0;
// 亮度（HSV 的 V）倍率：1.0 = 不变，>1 = 更亮（白核会更烧）
uniform float brightness : hint_range(0.0, 5.0) = 1.0;
// 亮部混白（0~1）：只在**已经比较亮**的像素上向白色混合 → 「亮青白」的高光；
// 暗部（光晕外缘/黑底）不受影响，保持「亮部亮、暗部暗」的明度结构。
uniform float whiten : hint_range(0.0, 1.0) = 0.0;
// 通道重映射（2026-12-06 用户最终方案，190kt）：把 R 通道直接设成 r_curve、B 通道设成 b_curve，
// 绿通道保持原样 → 结果 ≈ (0, G, 1) 的亮青蓝。负数 = 该通道不重映射（默认关闭，老数据不受影响）。
//   ⚠ 输出仍是预乘 COLOR = rgb × alpha → alpha=0 的黑底/透明区域不会变成亮蓝。
uniform float r_curve : hint_range(-1.0, 1.0) = -1.0;
uniform float b_curve : hint_range(-1.0, 1.0) = -1.0;
// 低饱和（白/灰）区域染色（2026-12-06 190+ 超顶超）：把纯白数字/高光压成指定颜色。
//   amount=0 → 不生效；1 → 白色完全变成 desat_tint 颜色（保留亮度）。
uniform vec4 desat_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float desat_tint_amount : hint_range(0.0, 1.0) = 0.0;
// 档内颜色渐变（用户 2026-11-07）：朝下一档官方色的色相偏移（度），叠加在 hue_shift 之后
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
	// 先按反预乘后的亮色乘调色，再重新预乘
	rgb *= tint.rgb;
	// 反预乘 → tint → effect（目标色相/饱和度/亮度/混白）→ 档内颜色渐变（最后）
	if (hue_target_deg >= 0.0 || abs(hue_shift_deg) > 0.001
			|| abs(saturation - 1.0) > 0.001 || abs(brightness - 1.0) > 0.001) {
		vec3 hsv = rgb2hsv(rgb);
		if (hue_target_deg >= 0.0) {
			// 目标色相模式：最短路径把色相拉向同一目标（不会把青→绿，不会「反色」）
			float target_h = fract(hue_target_deg / 360.0);
			float d = mod(target_h - hsv.x + 0.5, 1.0) - 0.5;   // (-0.5, 0.5]
			hsv.x = fract(hsv.x + d * clamp(hue_target_pull, 0.0, 1.0));
		} else {
			hsv.x = fract(hsv.x + hue_shift_deg / 360.0);
		}
		hsv.y = clamp(hsv.y * saturation, 0.0, 1.0);   // 饱和度倍率
		// 亮度：**两档语义**（2026-12-06 用户：170 档保持原样、190 档才提亮）
		//   · brightness < 2  → 旧式线性倍率（和之前完全一致，170 档用 1.5）
		//   · brightness ≥ 2  → 软曲线提亮 v' = 1-(1-v)^brightness（190 档用 2.7），
		//     高光只平滑压向 1、不会硬裁成一片白 → 保留明暗结构/细节
		if (brightness < 2.0) {
			hsv.z = clamp(hsv.z * brightness, 0.0, 1.0);
		} else {
			hsv.z = 1.0 - pow(clamp(1.0 - hsv.z, 0.0, 1.0), brightness);
		}
		rgb = hsv2rgb(hsv);
	}
	// 低饱和（白/灰）区域染色：环流是高饱和色 → 几乎不受影响；
	// 中间纯白数字（S≈0）→ 压成 desat_tint 的深蓝。
	// ⚠ 必须放在 whiten **之前**：先压数字，再把环流亮部提白；反过来会把刚压暗的数字又提亮。
	if (desat_tint_amount > 0.001) {
		vec3 hsvd = rgb2hsv(rgb);
		float w = clamp((1.0 - hsvd.y) * desat_tint_amount, 0.0, 1.0);
		rgb = mix(rgb, desat_tint.rgb * hsvd.z, w);
	}
	// 亮部混白：按「最大通道（≈HSV 的 V）」判断亮部 → 蓝色本身亮度低但 V 高，
	// 用 V 才能把环流亮部提成「亮蓝白」，同时暗部/光晕外缘不被提亮（保持明度结构）。
	if (whiten > 0.001) {
		float vmax = max(rgb.r, max(rgb.g, rgb.b));
		float w = clamp(whiten * smoothstep(0.35, 0.85, vmax), 0.0, 1.0);
		rgb = mix(rgb, vec3(1.0), w);
	}
	// 档内颜色渐变（最后）
	if (abs(tier_hue_deg) > 0.001) {
		vec3 hsv2 = rgb2hsv(rgb);
		hsv2.x = fract(hsv2.x + tier_hue_deg / 360.0);
		rgb = hsv2rgb(hsv2);
	}
	// 通道重映射（190kt 最终效果）：红压到底、蓝拉满、绿保持 → (0, G, 1) 亮青蓝。
	// 放在**所有 HSV 调色之后**：跨 170→190 时 hue_shift 还在渐变，如果先重映射再转色相
	// 可能瞬间转出绿色；放最后则 R 恒 0、B 恒 1，G 在 0~1 之间只会落在青↔蓝，永不发绿。
	// alpha 由末尾预乘处理 → alpha=0 的黑底/透明区域不会变成亮蓝。
	if (r_curve >= 0.0) {
		rgb.r = r_curve;
	}
	if (b_curve >= 0.0) {
		rgb.b = b_curve;
	}
	// 亮度也要作用到**不透明度**（仅提亮档 brightness≥2）：素材是半透明光晕，
	// 预乘混合后屏幕亮度 = rgb×alpha；只提 rgb 不提 alpha 的话半透明处仍然暗。
	// 170 档（brightness<2）保持 alpha 不变 = 与之前完全一致。
	float alpha_gain = brightness >= 2.0 ? clamp(brightness, 1.0, 2.0) : 1.0;
	float out_a = clamp(a * fade * COLOR.a * alpha_gain, 0.0, 1.0);
	COLOR = vec4(rgb * out_a, out_a);
}
