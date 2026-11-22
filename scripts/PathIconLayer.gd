extends Node2D
## 台风图标层（2026-11-22 层级修正）。
##
## 目标层级（从下到上）：
##   地图/背景  <  路径线（父 PathLayer 的 _draw，z=0）
##              <  登陆特效（z=1）
##              <  台风图标 / 风圈 / 等级文字（本层 z=2）
##              <  ERI / note_ts 粒子（z=20）  <  UI
##
## 为什么需要独立一层：内置方案（Default / Advanced default）的图标和风圈是
## **画布绘制**的，如果还在父层 _draw 里画，就会和路径线同层 → 登陆特效（z=1）
## 会盖在图标上面 / 或图标压不住特效。把图标绘制挪到这层（z=2）后，
## 父层只画路径线，特效夹在中间，内置方案和方案包（视频图标）层级就一致了。

var owner_layer: PathLayer = null
## _draw 次数（调试/性能探针用）
var draw_count := 0


func _draw() -> void:
	draw_count += 1
	if owner_layer != null:
		owner_layer.draw_icon_layer(self)
