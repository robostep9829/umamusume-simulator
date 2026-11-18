shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, depth_test_disabled,
	cull_disabled, shadows_disabled;

// Copies the sun camera's native depth buffer into the viewport colour target.
// The raw value is stored verbatim (no INV_PROJECTION_MATRIX reconstruction):
// for an orthographic camera it is affine in the distance from the near plane.
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

void vertex() {
	// Hardcoded clip-space full-screen triangle. It is parented to the camera
	// to dodge CPU-side frustum culling.
	if (VERTEX_ID == 0) {
		POSITION = vec4(-1.0, -1.0, 1.0, 1.0);
	} else if (VERTEX_ID == 1) {
		POSITION = vec4(3.0, -1.0, 1.0, 1.0);
	} else {
		// Vertex 2 plus any extra vertices (the quad's fourth vertex) collapse
		// onto the last corner; the first triangle already covers the screen.
		POSITION = vec4(-1.0, 3.0, 1.0, 1.0);
	}
}

void fragment() {
	ALBEDO = vec3(texture(depth_tex, SCREEN_UV).r);
	ALPHA = 1.0;
}
