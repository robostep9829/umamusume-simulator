shader_type spatial;
render_mode unshaded, blend_mul, depth_draw_never, shadows_disabled, fog_disabled, specular_disabled;

// World position -> clip position of the sun camera that rendered [member
// sun_depth]. SunDepthCapture.get_sun_view_proj() supplies it.
uniform mat4 sun_view_proj;
// The sun camera's capture. The red channel is the raw depth buffer value:
// reverse-Z, so 1 is the near plane and 0 is the far plane. Black is the safe
// default: an unwired material reads the far plane and casts no shadow.
uniform sampler2D sun_depth : filter_nearest, repeat_disable, hint_default_black;
// Tinted overlay instead of a flat black one, so the grass texture below keeps
// its colour in the shade.
uniform vec4 shadow_color : source_color = vec4(0.04, 0.08, 0.04, 1.0);
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.6;
// Depth bias in normalized depth units (0..1 across the camera's near..far
// range). The skirt is part of the capture, so a receiver must sit this far
// behind its own texel to count as shadowed. At the default 128 m range this
// is roughly half a metre along the light, which covers the 2x2 tap spread
// (one texel is 0.5 m here) plus the slope of the ground under the sun.
uniform float depth_bias = 0.004;

void fragment() {
	// The fragment is already the ground surface: no need to rebuild it from
	// the camera depth buffer.
	vec3 world_position = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;

	vec4 sun_clip = sun_view_proj * vec4(world_position, 1.0);
	vec3 sun_ndc = sun_clip.xyz / sun_clip.w;

	// Clip space has +Y up, the captured image has +Y down.
	vec2 sun_uv = sun_ndc.xy * vec2(0.5, -0.5) + 0.5;
	// Reverse-Z depth: the near plane is 1, the far plane is 0.
	float receiver_depth = 0.5 - 0.5 * sun_ndc.z;

	float shadow = 0.0;
	bool in_tile = (
		all(greaterThanEqual(sun_ndc.xy, vec2(-1.0)))
		&& all(lessThanEqual(sun_ndc.xy, vec2(1.0)))
	);
	if (in_tile) {
		vec2 texel = 1.0 / vec2(textureSize(sun_depth, 0));
		// Four bilinear taps at half-texel offsets cover a 3x3 texel footprint,
		// softening the 0.5 m tile without a separate blur pass.
		float blockers = 0.0;
		blockers += step(receiver_depth + depth_bias, texture(sun_depth, sun_uv + vec2(-0.5, -0.5) * texel).r);
		blockers += step(receiver_depth + depth_bias, texture(sun_depth, sun_uv + vec2(0.5, -0.5) * texel).r);
		blockers += step(receiver_depth + depth_bias, texture(sun_depth, sun_uv + vec2(-0.5, 0.5) * texel).r);
		blockers += step(receiver_depth + depth_bias, texture(sun_depth, sun_uv + vec2(0.5, 0.5) * texel).r);
		shadow = blockers * 0.25;
	}

	//ALBEDO = shadow_color.rgb;
	//ALPHA = shadow * shadow_strength;
	//ALPHA = 1.0;
	// Possibly incorrect mul behavior. Adjusted the unshaded color to 1000x.
	ALBEDO = mix(vec3(1000.0), vec3(1.3), shadow);
	//ALBEDO = vec3(texture(sun_depth, sun_uv).r);
}
