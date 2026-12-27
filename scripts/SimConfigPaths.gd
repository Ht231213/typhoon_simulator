extends RefCounted
## simulation.cfg 路径解析（2026-12-27 统一；Constants 与 GameConfig 共用这一份，避免再分叉）。
##
## 读取优先级（高 → 低；**逐键**覆盖：高层有该 key 用高层的，否则往下一层找，最后才用代码默认值）：
##   ① <exe 目录>/config/simulation.cfg   —— 外部 · 首选（导出版首次启动自动从内置释放一份给玩家改）
##   ② <exe 目录>/simulation.cfg          —— 旧版放置习惯（兼容；不再由 ensure 生成新文件）
##   ③ res://config/simulation.cfg        —— 打包在游戏里的内置默认值
##
## 说明：
##   · 编辑器里「exe 目录」= Godot 可执行文件所在目录（不是工程目录）；旧版行为相同。
##   · 导出版里「exe 目录」= 导出的 .exe 所在目录。
##   · 测试/探针可设 `exe_dir_override` 把「exe 目录」指到临时目录（不碰真实 exe 目录）。
##   · GameConfig.ensure_user_config() 只在**外部与旧版都不存在**时才把内置释放到 ①；
##     若用户已有旧版 ②，不生成 ① 去遮住它（② 继续生效）。

const BUILTIN_PATH := "res://config/simulation.cfg"
const EXTERNAL_REL := "config/simulation.cfg"
const LEGACY_REL := "simulation.cfg"

static var exe_dir_override := ""


static func exe_dir() -> String:
	if exe_dir_override != "":
		return exe_dir_override
	return OS.get_executable_path().get_base_dir()


static func external_path() -> String:
	return exe_dir().path_join(EXTERNAL_REL).simplify_path()


static func legacy_path() -> String:
	return exe_dir().path_join(LEGACY_REL).simplify_path()


## 外部覆盖文件（高 → 低，不含内置）
static func override_paths() -> Array[String]:
	return [external_path(), legacy_path()]


## 所有可能读取的路径（高 → 低，含内置）
static func all_paths() -> Array[String]:
	return [external_path(), legacy_path(), BUILTIN_PATH]


## 日志/来源显示用：最高优先级且存在的覆盖文件；都没有 → 内置路径
static func primary_path() -> String:
	for p in override_paths():
		if FileAccess.file_exists(p):
			return p
	return BUILTIN_PATH


## 读一个 .cfg（BOM 安全）。文件不存在/打不开/解析失败 → 空 ConfigFile（或已解析的部分）。
## ⚠ 不要直接用 ConfigFile.load()：带 UTF-8 BOM 时它会返回 OK 但解析出空段（实测），
##   所以这里手动读文本、剥 U+FEFF（用码位判断，防止编译版把字符常量优化成空串）再 parse。
static func read_cfg(path: String) -> ConfigFile:
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(path):
		return cfg
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("[SimConfig] 打不开配置文件：%s" % path)
		return cfg
	var text := f.get_as_text()
	f.close()
	if text.length() > 0 and text.unicode_at(0) == 0xFEFF:
		text = text.substr(1)
	var err := cfg.parse(text)
	if err != OK:
		push_warning("[SimConfig] 配置文件解析失败（错误码 %d）：%s" % [err, path])
	return cfg


## 把若干 ConfigFile 从低到高叠加成一个新 ConfigFile（同名 key 后者覆盖前者）。
static func overlay(low_to_high: Array) -> ConfigFile:
	var out := ConfigFile.new()
	for c in low_to_high:
		if not (c is ConfigFile):
			continue
		var cfg := c as ConfigFile
		for section in cfg.get_sections():
			for key in cfg.get_section_keys(section):
				out.set_value(section, key, cfg.get_value(section, key))
	return out


## 仅覆盖层：旧版 exe 根目录，再被「外部 config/simulation.cfg」覆盖（不含内置）。
## Constants 用：内置仍是 base，逐键回退；这是「外部 > 旧版 > 内置」。
static func merged_overrides() -> ConfigFile:
	return overlay([read_cfg(legacy_path()), read_cfg(external_path())])


## 全部层合并（内置 → 旧版 → 外部）。GameConfig 用：一次读出生效值。
static func merged_all() -> ConfigFile:
	return overlay([read_cfg(BUILTIN_PATH), read_cfg(legacy_path()), read_cfg(external_path())])
