shader_type spatial;
render_mode fog_disabled, cull_disabled, shadows_disabled, specular_disabled, depth_test_disabled, ambient_light_disabled, specular_occlusion_disabled, unshaded, depth_draw_never;

void fragment() {
	ALBEDO = vec3(1.0);
}

//void light() {
//	// Called for every pixel for every light affecting the material.
//	// Uncomment to replace the default light processing function with this one.
//}
