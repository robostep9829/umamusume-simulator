shader_type spatial;

const float SCALE = 0.12;
const float CUTOFF = 0.618;

const vec2 SCALE_V = vec2(SCALE);
const vec2 CUTOFF_V = vec2(CUTOFF);

const vec3 COLOR_PRIMARY = vec3(0.713723, 0.682353, 0.419615);
const vec3 COLOR_SECONDARY = vec3(1.0, 1.0, 1.0 );

float rand(float n){return fract(sin(n) * 43758.5453123);}

float noise(float p){
	float fl = floor(p);
	float fc = fract(p);
	return mix(rand(fl), rand(fl + 1.0), fc);
}

void vertex() {
	// Called for every vertex the material is visible on.
}

void fragment() {
    vec2 diff = abs(mod(UV, SCALE_V) - CUTOFF_V);
    float is_primary = step(0.5, diff.x) * step(0.5, diff.y);
    ALBEDO = mix(COLOR_SECONDARY, COLOR_PRIMARY, is_primary);
	//METALLIC = mix(0.0, 0.0, is_primary);
	ROUGHNESS = mix(1.0, noise(UV.x * 512.0) + 0.1, is_primary);
}

//void light() {
//	// Called for every pixel for every light affecting the material.
//	// Uncomment to replace the default light processing function with this one.
//}
