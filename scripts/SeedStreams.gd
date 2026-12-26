extends RefCounted
## 1.3.1-beta.3 stage1：主种子 + 独立随机子流。
##
## · master_seed：每局一个（玩家输入或自动随机）。
## · 会话级子流：env_noise_rng（1° 风切变 AR(1) 噪声）、merge_rng（合并/甩飞/平局）、
##   spawn_rng（自动投放间隔/偏移/新风暴 seed 生成）。
## · 每场风暴再由 storm.seed 派生自己的 intensity_rng / transition_rng / erc_rng / organize_rng
##   （见 storm_stream_seeds），所以一场风暴多抽一次不会让别的风暴/子系统错位。
## · 派生用固定 FNV-1a + 32位 mix，跨运行/跨平台确定；不依赖引擎随机 hash 种子。
## · 64 位 seed/state 在 JSON 里一律写成十进制字符串（ser_* helpers）。

const STREAM_VERSION := 1
const _MASK32 := 0xFFFFFFFF

var master_seed := 0
var env_noise_rng := RandomNumberGenerator.new()
var merge_rng := RandomNumberGenerator.new()
var spawn_rng := RandomNumberGenerator.new()


func configure(p_master_seed: int) -> void:
	master_seed = p_master_seed
	env_noise_rng = RandomNumberGenerator.new()
	merge_rng = RandomNumberGenerator.new()
	spawn_rng = RandomNumberGenerator.new()
	env_noise_rng.seed = derive(master_seed, "env_noise", 0)
	merge_rng.seed = derive(master_seed, "merge", 0)
	spawn_rng.seed = derive(master_seed, "spawn", 0)


## 由 master+tag+index 派生一个独立的 32-bit seed（非零）
static func derive(p_master_seed: int, tag: String, index: int = 0) -> int:
	var h := _fnv1a("%d|%s|%d" % [p_master_seed, tag, index])
	h = (h ^ (h >> 16)) & _MASK32
	h = (h * 2246822519) & _MASK32
	h = (h ^ (h >> 13)) & _MASK32
	h = (h * 3266489917) & _MASK32
	h = (h ^ (h >> 16)) & _MASK32
	if h == 0:
		h = 1
	return h


static func _fnv1a(text: String) -> int:
	var h := 2166136261
	for i in text.length():
		h = (h ^ text.unicode_at(i)) & _MASK32
		h = (h * 16777619) & _MASK32
	return h


## 一场风暴的 4 个独立子流 seed（由 storm.seed 派生；organize 为 2a 新增，老快照缺省时由 seed 重派生）
static func storm_stream_seeds(storm_seed: int) -> Dictionary:
	return {
		"intensity": derive(storm_seed, "intensity", 0),
		"transition": derive(storm_seed, "transition", 0),
		"erc": derive(storm_seed, "erc", 0),
		"organize": derive(storm_seed, "organize", 0),
	}


static func seed_to_text(v: int) -> String:
	return str(v)


static func text_to_seed(s: Variant, fallback: int = 0) -> int:
	if typeof(s) == TYPE_STRING:
		var t := str(s).strip_edges()
		if t == "":
			return fallback
		if not t.is_valid_int():
			return fallback
		return t.to_int()
	if typeof(s) == TYPE_INT or typeof(s) == TYPE_FLOAT:
		return int(s)
	return fallback


static func rng_to_dict(rng: RandomNumberGenerator) -> Dictionary:
	# 用字符串，避免 JSON 双精度丢 64 位
	return {"seed": str(rng.seed), "state": str(rng.state)}


static func rng_from_dict(rng: RandomNumberGenerator, d: Variant) -> bool:
	if typeof(d) != TYPE_DICTIONARY:
		return false
	var dd: Dictionary = d
	if not dd.has("seed") or not dd.has("state"):
		return false
	rng.seed = text_to_seed(dd.get("seed", 0), 0)
	rng.state = text_to_seed(dd.get("state", 0), 0)
	return true


func to_dict() -> Dictionary:
	return {
		"version": STREAM_VERSION,
		"master_seed": str(master_seed),
		"env_noise_rng": rng_to_dict(env_noise_rng),
		"merge_rng": rng_to_dict(merge_rng),
		"spawn_rng": rng_to_dict(spawn_rng),
	}


func from_dict(d: Dictionary) -> bool:
	if int(d.get("version", 0)) != STREAM_VERSION:
		return false
	if not d.has("env_noise_rng") or not d.has("merge_rng") or not d.has("spawn_rng"):
		return false
	master_seed = text_to_seed(d.get("master_seed", 0), 0)
	var e := RandomNumberGenerator.new()
	var m := RandomNumberGenerator.new()
	var s := RandomNumberGenerator.new()
	if not rng_from_dict(e, d.get("env_noise_rng")) or not rng_from_dict(m, d.get("merge_rng")) \
			or not rng_from_dict(s, d.get("spawn_rng")):
		return false
	env_noise_rng = e
	merge_rng = m
	spawn_rng = s
	return true
