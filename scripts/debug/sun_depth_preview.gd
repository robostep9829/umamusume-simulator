class_name SunDepthPreview
extends VBoxContainer

## Shows three of [SunDepthCapture]'s viewport textures in this container's
## [TextureRect] children. Set `texture_1_index`, `texture_2_index` and
## `texture_3_index` in the inspector to choose which capture slot each widget
## displays.
##
## The indices are positions in [member SunDepthCapture.viewports] - pool slots,
## which match element indices while the endless track's window starts at 0 and
## shift once it re-centres. An out-of-range index clears that widget.
##
## A slot that has not been captured yet shows black instead of the viewport's
## uninitialised texture, which reads white. Chunks outside the visibility
## corridor are not captured until the runner gets close, so this is the normal
## state of the slots far ahead, not an error. The widget refreshes when
## [signal SunDepthCapture.chunk_captured] reports one of its slots.

@export var sun_depth_capture: SunDepthCapture

@export_group("Preview slots")
## Index into [member SunDepthCapture.viewports] shown by TextureRect1.
@export var texture_1_index: int = 0:
	set(value):
		texture_1_index = value
		_apply()

## Index into [member SunDepthCapture.viewports] shown by TextureRect2.
@export var texture_2_index: int = 1:
	set(value):
		texture_2_index = value
		_apply()

## Index into [member SunDepthCapture.viewports] shown by TextureRect3.
@export var texture_3_index: int = 2:
	set(value):
		texture_3_index = value
		_apply()

var _last_viewport_count := -1
## 1x1 black texture: reverse-Z depth 0 is the far plane, i.e. "no capture".
var _black_texture: ImageTexture


func _ready() -> void:
	if sun_depth_capture == null:
		sun_depth_capture = _find_capture()
	_connect_capture()
	_apply()


func _process(_delta: float) -> void:
	if sun_depth_capture == null:
		sun_depth_capture = _find_capture()
		_connect_capture()
		return
	_connect_capture()
	if sun_depth_capture.viewports.size() != _last_viewport_count:
		_apply()


func _connect_capture() -> void:
	if sun_depth_capture == null:
		return
	if not sun_depth_capture.chunk_captured.is_connected(_on_chunk_captured):
		sun_depth_capture.chunk_captured.connect(_on_chunk_captured)


## A slot captured while on screen becomes readable; re-apply so the widget
## replaces its black placeholder with the now-valid texture.
func _on_chunk_captured(slot: int) -> void:
	if slot == texture_1_index or slot == texture_2_index or slot == texture_3_index:
		_apply()


func _apply() -> void:
	if not is_inside_tree() or sun_depth_capture == null:
		return
	# The capture node creates its viewports in its own `_ready()`. Keep the
	# placeholders until that array exists instead of clearing the widgets first.
	if sun_depth_capture.viewports.is_empty():
		return

	var indices: Array[int] = [texture_1_index, texture_2_index, texture_3_index]
	var rects := _texture_rects()
	for i in mini(indices.size(), rects.size()):
		rects[i].texture = _texture_at(indices[i])
	_last_viewport_count = sun_depth_capture.viewports.size()


## The three preview widgets, in tree order. Looking them up by type rather
## than by name keeps the script working if a TextureRect is renamed.
func _texture_rects() -> Array[TextureRect]:
	var rects: Array[TextureRect] = []
	for child in get_children():
		if child is TextureRect:
			rects.append(child as TextureRect)
	return rects


func _texture_at(index: int) -> Texture2D:
	if index < 0 or index >= sun_depth_capture.viewports.size():
		return _placeholder()
	# A viewport that has never rendered has no depth in its texture yet.
	if not sun_depth_capture.has_capture(index):
		return _placeholder()
	return sun_depth_capture.viewports[index].get_texture()


func _placeholder() -> Texture2D:
	if _black_texture == null:
		var image := Image.create(1, 1, false, Image.FORMAT_RGB8)
		image.fill(Color.BLACK)
		_black_texture = ImageTexture.create_from_image(image)
	return _black_texture


## The capture node is a sibling of this widget's parent in scrolling_track.tscn,
## but walk up so the script also works when the widget is nested deeper.
func _find_capture() -> SunDepthCapture:
	var node := get_parent()
	while node != null:
		var capture := node.get_node_or_null("SunDepthCapture") as SunDepthCapture
		if capture != null:
			return capture
		node = node.get_parent()
	return null
