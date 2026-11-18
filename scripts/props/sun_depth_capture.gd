class_name SunDepthCapture
extends Node3D

## Owns one SubViewport that captures the scene's depth from a sun-aligned
## orthographic camera. The camera looks along the sunlight direction, so its
## image plane is the light plane used by shadow comparison. Call [method
## capture_at] to aim and render once; the resulting ViewportTexture stays
## available until the next capture.
##
## The quad lives on a dedicated render layer that only this camera sees, so
## it cannot appear in the gameplay view or pollute other captures.
##
## A debug wireframe mirrors the capture camera's frustum so it can be checked
## against the scene without opening the SubViewport.

const CAPTURE_SHADER: Shader = preload(
	"res://worlds/scrolling_track/biomes/rural/materials/shaders/sun_depth_capture.gdshader"
)
const CAPTURE_LAYER := 32
const CAPTURE_MASK := 1 << (CAPTURE_LAYER - 1)
## Debug wireframe is on its own layer so the sun camera cannot capture it,
## while the gameplay camera is told to see it.
const DEBUG_LAYER := 24
const DEBUG_MASK := 1 << (DEBUG_LAYER - 1)
const DEBUG_COLOR := Color(1.0, 0.8, 0.2, 0.85)
const DEBUG_ORIGIN_COLOR := Color(1.0, 0.15, 0.1)
const DEBUG_ORIGIN_RADIUS := 1.0
const DEBUG_EDGE_COUNT := 12
## Mirrors the gameplay camera's default mask so scenery on any layer (not
## just layer 1) is present in the captured depth.
const SCENE_LAYERS := 0xFFFFF

@export var tile_size: int = 256
@export var half_extent: float = 64.0
@export var near: float = 0.01
@export var show_debug: bool = true
@export var debug_thickness: float = 2.0
@export var viewport_container: Node = null
## Sun the viewport is pre-aimed at. Found automatically when left null.
@export var sun_light: DirectionalLight3D = null
@export var biome_director: BiomeDirector = null

var _viewport: SubViewport
var _camera: Camera3D
var _quad: MeshInstance3D
var _debug_root: Node3D
var _debug_segments: Array[MeshInstance3D] = []
var _center := Vector3.ZERO
var _sun := Vector3.FORWARD
var _basis := Basis.IDENTITY
var _far: float = 128.0


func _ready() -> void:
	_far = half_extent * 2.0

	_viewport = SubViewport.new()
	_viewport.name = "SunDepthViewport"
	_viewport.size = Vector2i(2*tile_size, tile_size)
	_viewport.use_hdr_2d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS # TODO! Debug value. Change to ONCE later.
	add_child(_viewport)

	_camera = Camera3D.new()
	_camera.name = "SunCamera"
	_camera.set_orthogonal(half_extent * 2.0, near, _far)
	_camera.environment = Environment.new()
	_camera.environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_camera.compositor = Compositor.new()
	# All scene layers plus the capture quad's layer.
	#_camera.cull_mask = SCENE_LAYERS | CAPTURE_MASK
	_viewport.add_child(_camera)

	_build_debug_wire()
	# Bounding box of the first track segment
	const FIRST_AABB: AABB = AABB(Vector3(-100, 0.0, -100), Vector3(200, 0.0, 100))
	# This func updates the debug wire
	_aim_parallel_to_sun(FIRST_AABB)
	var tile_aabb := biome_director.connect_shadow_cache(0, _viewport.get_texture(), get_sun_view_proj())

	var material := ShaderMaterial.new()
	material.shader = CAPTURE_SHADER
	var fullscreen_quad: QuadMesh = QuadMesh.new()
	fullscreen_quad.material = material
	var mesh_node: MeshInstance3D = MeshInstance3D.new()
	mesh_node.mesh = fullscreen_quad
	_viewport.add_child(mesh_node)
	
	(viewport_container as TextureRect).texture = get_texture()
	
	
## Builds a twelve-edge box that mirrors the capture camera's frustum. Each
## edge is a stretched unit box so the wire has actual thickness and stays
## visible from a distance. The whole rig sits on [constant DEBUG_LAYER].
func _build_debug_wire() -> void:
	_debug_root = Node3D.new()
	_debug_root.name = "DebugFrustum"
	# Positioned from the capture camera, never from this node.
	_debug_root.top_level = true
	_debug_root.visible = true
	_camera.add_child(_debug_root)

	var edge_mesh := BoxMesh.new()
	edge_mesh.size = Vector3.ONE

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = DEBUG_COLOR
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Debug overlay: show the frustum even through terrain.
	# material.no_depth_test = true
	edge_mesh.material = material

	for i in DEBUG_EDGE_COUNT:
		var segment := MeshInstance3D.new()
		segment.name = "Edge%d" % i
		segment.mesh = edge_mesh
		# segment.layers = DEBUG_MASK
		segment.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		segment.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		_debug_root.add_child(segment)
		_debug_segments.append(segment)

	_layout_debug_wire()
	_build_debug_origin()


## Marks the capture camera's origin with a small red sphere. The rig follows
## the camera transform, so the sphere sits exactly on the camera's position.
func _build_debug_origin() -> void:
	var sphere := SphereMesh.new()
	sphere.radius = DEBUG_ORIGIN_RADIUS
	sphere.height = DEBUG_ORIGIN_RADIUS * 2.0
	sphere.radial_segments = 12
	sphere.rings = 6

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = DEBUG_ORIGIN_COLOR
	material.no_depth_test = true
	sphere.material = material

	var marker := MeshInstance3D.new()
	marker.name = "Origin"
	marker.mesh = sphere
	marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	marker.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	_debug_root.add_child(marker)


## Lays the edges out in camera-local space: the near and far planes sit at
## -near and -far, both spanning the orthographic image rectangle.
func _layout_debug_wire() -> void:
	var half_size := _frustum_half_size()
	var x := half_size.x
	var y := half_size.y
	var near_z := -near
	var far_z := -_far
	var corners := PackedVector3Array([
		Vector3(-x, -y, near_z), Vector3(x, -y, near_z),
		Vector3(x, y, near_z), Vector3(-x, y, near_z),
		Vector3(-x, -y, far_z), Vector3(x, -y, far_z),
		Vector3(x, y, far_z), Vector3(-x, y, far_z),
	])
	var edges: Array[Vector2i] = [
		Vector2i(0, 1), Vector2i(1, 2), Vector2i(2, 3), Vector2i(3, 0),
		Vector2i(4, 5), Vector2i(5, 6), Vector2i(6, 7), Vector2i(7, 4),
		Vector2i(0, 4), Vector2i(1, 5), Vector2i(2, 6), Vector2i(3, 7),
	]
	for i in _debug_segments.size():
		var edge := edges[i]
		_set_debug_edge(i, corners[edge.x], corners[edge.y])


## Half-size of the image plane. `_camera.size` is the vertical extent unless
## the camera is configured to keep its width instead.
func _frustum_half_size() -> Vector2:
	var half := _camera.size * 0.5
	var aspect := float(_viewport.size.x) / float(_viewport.size.y)
	if _camera.keep_aspect == Camera3D.KEEP_WIDTH:
		return Vector2(half, half / aspect)
	return Vector2(half * aspect, half)


func _set_debug_edge(index: int, from: Vector3, to: Vector3) -> void:
	var axis := to - from
	var length := axis.length()
	var edge_basis: Basis
	if not is_zero_approx(axis.x):
		edge_basis = Basis.from_scale(Vector3(length, debug_thickness, debug_thickness))
	elif not is_zero_approx(axis.y):
		edge_basis = Basis.from_scale(Vector3(debug_thickness, length, debug_thickness))
	else:
		edge_basis = Basis.from_scale(Vector3(debug_thickness, debug_thickness, length))
	_debug_segments[index].transform = Transform3D(edge_basis, (from + to) * 0.5)


## Matches the wire to the camera and makes sure the gameplay camera renders
## its layer (the sun camera never does).
func _update_debug_wire() -> void:
	if _debug_root == null:
		return
	_debug_root.global_transform = _camera.global_transform
	_debug_root.visible = show_debug
	if not show_debug:
		return
	var view_camera := get_viewport().get_camera_3d()
	if view_camera != null and (view_camera.cull_mask & DEBUG_MASK) == 0:
		view_camera.cull_mask |= DEBUG_MASK


## Pre-aims the viewport camera along the scene's directional light, so the
## depth preview and debug frustum match the sun before the first capture.
## Copies the light's whole basis: the camera is exactly parallel to it, roll
## included, rather than only facing the same way under a world-up constraint.
## The camera is placed at the same origin [method capture_at] would use for
## this node's position, so the origin marker marks a real camera position
## instead of staying at the rig's default spot.
func _aim_parallel_to_sun(aabb: AABB) -> void:
	var light := sun_light
	if light == null or not is_instance_valid(light) or not light.is_inside_tree():
		light = _find_sun_light()
	if light == null:
		return
	_basis = light.global_transform.basis.orthonormalized()
	_sun = -_basis.z.normalized()
	_center = global_position
	_center = aabb.get_center()
	var origin := _center - _sun * half_extent
	_camera.global_transform = Transform3D(_basis, origin)
	_update_debug_wire()

func get_sun_view_proj() -> Projection:
	var view := Projection(_camera.global_transform.affine_inverse())
	return _camera.get_camera_projection() * view


## First lit directional light in the scene, mirroring how the tree shadows
## pick their sun. Cached in `sun_light` for subsequent calls.
func _find_sun_light() -> DirectionalLight3D:
	for node in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if light != null and light.visible and light.light_energy > 0.0:
			sun_light = light
			return light
	return null


## Aims the sun camera at `center` and renders the depth map once.
## `sun` is the direction the light travels (normalized internally).
func capture_at(center: Vector3, sun: Vector3) -> void:
	if _camera == null or sun.length_squared() < 0.0001:
		return
	_center = center
	_sun = sun.normalized()
	_basis = Basis.looking_at(_sun, Vector3.UP)
	var origin := center - _sun * half_extent
	_camera.global_transform = Transform3D(_basis, origin)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	_update_debug_wire()


## The captured depth texture. Remains valid until the next capture or free.
func get_texture() -> Texture2D:
	if _viewport == null:
		return null
	return _viewport.get_texture()
