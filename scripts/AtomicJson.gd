extends RefCounted
## 1.3.1-beta.3 stage1 / beta.4 BUG6：原子 JSON 文件读写（ace_records / 快照 / 预设共用）。
##
## 写：写 .tmp → 关闭 → 重新读取+validator →
##     · 旧主档合法：旧主档改名 .bak（覆盖旧备份）→ .tmp 改名正式文件；
##     · 旧主档损坏：不把坏档当备份（保留原 .bak）→ 直接删除坏主档 → .tmp 改名覆盖保存；
##     · 旧主档不存在：直接写入，不改 .bak。
## 读：先读主档；主档损坏/缺失且有合法 .bak → **用 .bak 覆盖修复主档（原 .bak 保留）**，
##     from_backup=true/repaired=true 且带「加载备用档」提示；主档与 .bak 都坏 → ok=false 提示存档损坏。
##
## ⚠ 64 位 seed/state 在调用方用十进制字符串存储；不要用 JSON 数字（双精度会丢精度）。


static func read_json(path: String, validator: Callable = Callable()) -> Dictionary:
	var primary := _read_file(path, validator)
	if primary.ok:
		return {"ok": true, "data": primary.data, "error": "", "from_backup": false, "repaired": false, "missing": false}
	var bak_path := path + ".bak"
	var has_bak := FileAccess.file_exists(bak_path)
	if primary.missing and not has_bak:
		return {"ok": false, "data": null, "error": "", "from_backup": false, "repaired": false, "missing": true}
	if has_bak:
		var backup := _read_file(bak_path, validator)
		if backup.ok:
			var repaired := _restore_primary_from_backup(path, bak_path)
			var why := "主文件不存在" if bool(primary.get("missing", false)) else "主文件损坏（%s）" % str(primary.error)
			if bool(repaired.get("ok", false)):
				return {
					"ok": true, "data": backup.data, "from_backup": true, "repaired": true,
					"missing": false,
					"error": "加载备用档：%s，已用 .bak 覆盖修复主档（原备份保留）" % why,
				}
			return {
				"ok": true, "data": backup.data, "from_backup": true, "repaired": false,
				"missing": false,
				"error": "加载备用档：%s；读取 .bak 成功，但覆盖修复主档失败（%s；原备份保留）" % [
					why, str(repaired.get("error", ""))],
				"primary_error": str(primary.error),
			}
		return {
			"ok": false, "data": null, "from_backup": false, "repaired": false, "missing": false,
			"error": "存档损坏：主文件（%s）；备份 .bak 也不可用（%s）" % [str(primary.error), str(backup.error)],
		}
	return {
		"ok": false, "data": null, "from_backup": false, "repaired": false, "missing": false,
		"error": "存档损坏：主文件（%s）；没有 .bak" % str(primary.error),
	}


## 把合法的 .bak 按原字节写回主档（经 .repair.tmp 原子替换；.bak 本身不动）。
static func _restore_primary_from_backup(path: String, bak_path: String) -> Dictionary:
	var raw: PackedByteArray = FileAccess.get_file_as_bytes(bak_path)
	if raw.is_empty():
		return {"ok": false, "error": "备份为空"}
	var tmp := path + ".repair.tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "无法写入修复临时文件"}
	f.store_buffer(raw)
	f.flush()
	f.close()
	if FileAccess.file_exists(path):
		var er_rm := DirAccess.remove_absolute(path)
		if er_rm != OK:
			DirAccess.remove_absolute(tmp)
			return {"ok": false, "error": "无法移除损坏主档（err=%d）" % er_rm}
	var er := DirAccess.rename_absolute(tmp, path)
	if er != OK:
		DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "无法写回主档（err=%d）" % er}
	return {"ok": true, "error": ""}


static func write_json(path: String, data: Variant, validator: Callable = Callable()) -> Dictionary:
	var dir := path.get_base_dir()
	if dir != "" and not DirAccess.dir_exists_absolute(dir):
		var mk := DirAccess.make_dir_recursive_absolute(dir)
		if mk != OK and not DirAccess.dir_exists_absolute(dir):
			return {"ok": false, "error": "无法创建目录：%s" % dir}
	# 1) 旧主档是否合法：合法才拿去当 .bak；损坏的旧主档不覆盖现有 .bak，直接丢弃并覆盖保存。
	var old_valid := false
	if FileAccess.file_exists(path):
		old_valid = bool(_read_file(path, validator).get("ok", false))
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
	# 4) 旧主档合法：备份旧文件 → 5) 原子改名；旧主档损坏：保留原 .bak，直接覆盖主档。
	var bak := path + ".bak"
	if old_valid:
		if FileAccess.file_exists(bak):
			DirAccess.remove_absolute(bak)
		var er := DirAccess.rename_absolute(path, bak)
		if er != OK:
			DirAccess.remove_absolute(tmp)
			return {"ok": false, "error": "无法备份旧文件（err=%d）" % er}
		var er2 := DirAccess.rename_absolute(tmp, path)
		if er2 != OK:
			# 恢复旧文件；tmp 清理
			DirAccess.rename_absolute(bak, path)
			if FileAccess.file_exists(tmp):
				DirAccess.remove_absolute(tmp)
			return {"ok": false, "error": "无法替换目标文件（err=%d）" % er2}
		return {"ok": true, "error": ""}
	# 旧主档不存在/损坏：覆盖主档；不把损坏内容塞进 .bak。
	if FileAccess.file_exists(path):
		var er_rm := DirAccess.remove_absolute(path)
		if er_rm != OK:
			DirAccess.remove_absolute(tmp)
			return {"ok": false, "error": "无法移除损坏的主文件（err=%d）" % er_rm}
	var er2 := DirAccess.rename_absolute(tmp, path)
	if er2 != OK:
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
