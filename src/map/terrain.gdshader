shader_type canvas_item;
render_mode unshaded;

varying vec2 world_point;

float grain(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise_at(vec2 p) {
	vec2 cell = floor(p);
	vec2 weight = fract(p);
	weight = weight * weight * (3.0 - 2.0 * weight);
	return mix(mix(grain(cell), grain(cell + vec2(1.0, 0.0)), weight.x),
		mix(grain(cell + vec2(0.0, 1.0)), grain(cell + 1.0), weight.x), weight.y);
}

void vertex() {
	world_point = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	float broad = noise_at(world_point * 0.007);
	float medium = noise_at(world_point * 0.028);
	float fine = noise_at(world_point * 0.26);
	float mural = broad * 0.63 + medium * 0.28 + fine * 0.09;
	vec3 earth = mix(vec3(0.29, 0.33, 0.24), vec3(0.51, 0.49, 0.33), mural);
	float contour = smoothstep(0.965, 0.995, fract((broad + medium * 0.08) * 15.0));
	COLOR = vec4(earth + contour * 0.012, 1.0);
}
