shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, depth_test_disabled,
	cull_disabled, shadows_disabled;

// Turns the sun camera's native depth buffer into variance shadow map samples.
// Per texel: red = depth - 0.5, green = (depth - 0.5)^2, blue = raw depth.
// Linear filtering averages red and green into the first and second moments.
// For an orthographic camera the raw depth is affine in light-space distance, so
// its moments can be written directly without INV_PROJECTION_MATRIX.
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

// Moments are stored relative to the middle of the capture's depth range. The
// smaller magnitude keeps E[z^2] - E[z]^2 from losing all precision when both
// moments are stored in the viewport's 16-bit float target.
const float MOMENT_DEPTH_CENTER = 0.5;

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
	float depth = texture(depth_tex, SCREEN_UV).r;
	float centered = depth - MOMENT_DEPTH_CENTER;
	// Blue keeps the raw depth for previews/debugging; the shadow pass reads
	// only the moments in red and green.
	ALBEDO = vec3(centered, centered * centered, depth);
	ALPHA = 1.0;
}
