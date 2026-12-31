shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, shadows_disabled, fog_disabled, specular_disabled;

// World position -> clip position of the sun camera that rendered [member
// sun_moments]. SunDepthCapture.get_sun_view_proj() supplies it.
uniform mat4 sun_view_proj;
// Variance shadow map moments: red = E[depth - 0.5], green = E[(depth - 0.5)^2].
// The ordinary depth is reverse-Z, so 1 is the near plane and 0 is the far
// plane. Linear filtering averages the moments in hardware; black is the safe
// default for an unwired slot.
uniform sampler2D sun_moments : filter_linear, repeat_disable, hint_default_black;
// Tinted overlay instead of a flat black one, so the grass texture below keeps
// its colour in the shade.
uniform vec4 shadow_color : source_color = vec4(0.04, 0.08, 0.04, 1.0);
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.6;
// Depth bias in normalized depth units (0..1 across the camera's near..far
// range). Shifting the receiver towards the light keeps the receiver's own
// texels from shadowing it.
uniform float depth_bias = 0.001;
// Variance floor for filtered moments whose samples all sit at the same depth.
// It also sets the softness floor near contact shadows.
uniform float min_variance : hint_range(0.0, 0.01) = 0.00001;

const float MOMENT_DEPTH_CENTER = 0.5;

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

	float visibility = 1.0;
	bool in_tile = (
		all(greaterThanEqual(sun_ndc.xy, vec2(-1.0)))
		&& all(lessThanEqual(sun_ndc.xy, vec2(1.0)))
	);
	if (in_tile) {
		vec2 moments = texture(sun_moments, sun_uv).rg;
		float mean = moments.x;
		float variance = max(moments.y - mean * mean, min_variance);
		// Reverse-Z: blockers are larger than the receiver. Compare in the
		// centered depth space used to store the moments.
		float receiver = receiver_depth - MOMENT_DEPTH_CENTER + depth_bias;
		if (receiver < mean) {
			// Chebyshev upper bound on the probability that a sample is farther
			// than the receiver, i.e. the fractional visibility through the
			// filtered depth distribution.
			float d = mean - receiver;
			visibility = variance / (variance + d * d);
		}
	}
	float shadow = 1.0 - visibility;

	// VSM gives a fractional shadow, so darken with a tinted overlay. A
	// multiplicative pass with the old 1000:1.3 range only becomes visible when
	// shadow is almost 1, which hides all soft/partial VSM shadows.
	ALBEDO = shadow_color.rgb;
	ALPHA = shadow * shadow_strength;
}
