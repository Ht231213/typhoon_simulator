extends Node2D
## 名称/登陆文字的独立绘制层：放在 PathLayer 下、z_index=25，
## 这样文字跟着地图缩放移动，但永远在图标(z2)/ERI(z20)之上、闪白(z30)之下。

var owner_layer: PathLayer = null


func _draw() -> void:
	if owner_layer != null:
		owner_layer.draw_overlay_text(self)
