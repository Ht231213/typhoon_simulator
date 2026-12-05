extends Node
## 背景音乐（2026-12-05 新数据包格式）：
## 标题画面 → 当前数据包 music/titlescreen/ 下随机一首
## 模拟中   → 当前数据包 music/simulation/ 下随机一首（避免连续重复）
## 目录空 → 静音；「音乐音量」滑块显示条件 = 两目录任一有文件。

const ResourcePacksClass := preload("res://scripts/ResourcePacks.gd")

var _title: AudioStreamPlayer = null
var _sim: AudioStreamPlayer = null
var _last_title := ""
var _last_sim := ""


func _ready() -> void:
	_title = _make_player()
	_sim = _make_player()
	_sim.finished.connect(_play_next_sim_track)


func _make_player() -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.bus = GameSettings.BUS_MUSIC
	add_child(p)
	return p


func _files(kind: String) -> Array[String]:
	return ResourcePacksClass.music_files(GameSettings.icon_pack, kind)


func has_music() -> bool:
	return not _files("titlescreen").is_empty() or not _files("simulation").is_empty()


func _pick(files: Array[String], last: String) -> String:
	if files.is_empty():
		return ""
	var pick := files[randi() % files.size()]
	if files.size() > 1 and pick == last:
		pick = files[(files.find(pick) + 1) % files.size()]
	return pick


func play_title() -> void:
	_sim.stop()
	var files := _files("titlescreen")
	var path := _pick(files, _last_title)
	if path == "":
		_title.stop()
		return
	_last_title = path
	var st := ResourcePacksClass.load_audio_file(path)
	if st == null:
		_title.stop()
		return
	_title.stream = st
	_title.play()


func play_sim() -> void:
	_title.stop()
	_last_sim = ""
	_play_next_sim_track()


func _play_next_sim_track() -> void:
	var files := _files("simulation")
	var path := _pick(files, _last_sim)
	if path == "":
		_sim.stop()
		return
	_last_sim = path
	var st := ResourcePacksClass.load_audio_file(path)
	if st == null:
		_sim.stop()
		return
	_sim.stream = st
	_sim.play()


## ESC 全暂停
func set_paused(p: bool) -> void:
	for pl in [_title, _sim]:
		if pl != null and pl.playing:
			pl.stream_paused = p


func stop_sim() -> void:
	_sim.stop()


func refresh_pack() -> void:
	_title.stop()
	_sim.stop()
	_last_title = ""
	_last_sim = ""
