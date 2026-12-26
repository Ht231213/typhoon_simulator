extends RefCounted
## 1.3.1-beta.3 stage1：原子 JSON 文件读写（ace_records / 快照 / 预设共用）。
##
## 写：校验旧主档（坏档拒绝覆盖，保护现场） → 写 .tmp → 关闭 → 重新读取+validator →
##     旧主档改名为 .bak → .tmp 改名为正式文件；任何一步失败尽量恢复旧主档。
## 读：先读主档；主档损坏时尝试 .bak（from_backup=true 且带 error 文案，让 UI 报错）；
##     不把坏档当空档，不自动修复/覆盖，.bak 始终保留。
##
## ⚠ 64 位 seed/state 在调用方用十进制字符串存储；不要用 JSON 数字（双精度会丢精度）。


static func read_json(path: String, validator: Callable = Callable()) -> Dictionary:
	var primary := _read_file(path, validator)
	if primary.ok:
		return {"ok": true, "data": primary.data, "error": "", "from_backup": false, "missing": false}
	var bak_path := path + ".bak"
	var has_bak := FileAccess.file_exists(bak_path)
	if primary.missing and not has_bak:
		return {"ok": false, "data": null, "error": "", "from_backup": false, "missing": true}
	if has_bak:
		var backup := _read_file(bak_path, validator)
		if backup.ok:
			return {
				"ok": true, "data": backup.data, "from_backup": true, "missing": false,
				"error": "主文件损坏（%s）；已改读 .bak（原备份保留）" % str(primary.error),
				"primary_error": str(primary.error),
			}
		return {
			"ok": false, "data": null, "from_backup": false, "missing": false,
			"error": "主文件损坏（%s）；备份 .bak 也不可用（%s）" % [str(primary.error), str(backup.error)],
		}
	return {
		"ok": false, "data": null, "from_backup": false, "missing": false,
		"error": "主文件损坏（%s）；没有 .bak" % str(primary.error),
	}


static func write_json(path: String, data: Variant, validator: Callable = Callable()) -> Dictionary:
	var dir := path.get_base_dir()
	if dir != "" and not DirAccess.dir_exists_absolute(dir):
		var mk := DirAccess.make_dir_recursive_absolute(dir)
		if mk != OK and not DirAccess.dir_exists_absolute(dir):
			return {"ok": false, "error": "无法创建目录：%s" % dir}
	# 1) 旧主档必须是合法 & 通过校验的；坏档拒绝覆盖（保留 .bak 与原档）
	if FileAccess.file_exists(path):
		var old := _read_file(path, validator)
		if not old.ok:
			return {"ok": false, "error": "现有文件损坏，拒绝覆盖（原文件与 .bak 已保留）：" + str(old.error)}
	# 2) 写 .tmp → flush → close
	var tmp := path + ".tmp"
	var text := JSON.stringify(data, "\t")
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "无法写入临时文件：%s" % tmp}
	f.store_string(text)
	f.flush()
	f.close()
	# 3) 重新读取并对内容做校验（格式 + 调用方 validator）
	var chk := _read_file(tmp, validator)
	if not chk.ok:
		DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "重新读取校验失败：" + str(chk.error)}
	# 4) 备份旧文件 → 5) 原子改名
	var had_old := FileAccess.file_exists(path)
	var bak := path + ".bak"
	if had_old:
		if FileAccess.file_exists(bak):
			DirAccess.remove_absolute(bak)
		var er := DirAccess.rename_absolute(path, bak)
		if er != OK:
			DirAccess.remove_absolute(tmp)
			return {"ok": false, "error": "无法备份旧文件（err=%d）" % er}
	var er2 := DirAccess.rename_absolute(tmp, path)
	if er2 != OK:
		# 恢复旧文件；tmp 清理
		if had_old:
			DirAccess.rename_absolute(bak, path)
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "无法替换目标文件（err=%d）" % er2}
	return {"ok": true, "error": ""}


static func _read_file(path: String, validator: Callable = Callable()) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": false, "missing": true, "error": "文件不存在", "data": null}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "missing": false, "error": "无法打开文件", "data": null}
	var text := f.get_as_text()
	f.close()
	if text.strip_edges() == "":
		return {"ok": false, "missing": false, "error": "空文件", "data": null}
	var parsed: Variant = JSON.parse_string(text)
	if parsed == null:
		return {"ok": false, "missing": false, "error": "JSON 解析失败（截断/损坏）", "data": null}
	if validator.is_valid() and not bool(validator.call(parsed)):
		return {"ok": false, "missing": false, "error": "内容校验失败（字段/版本/范围）", "data": null}
	return {"ok": true, "missing": false, "error": "", "data": parsed}
