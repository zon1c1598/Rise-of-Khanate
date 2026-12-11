shader_type canvas_item;
render_mode unshaded;

uniform sampler2D ground : source_color, filter_linear_mipmap, repeat_enable;
uniform bool surroundings = false;
varying vec2 world_point;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float field(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + 1.0), f.x), f.y);
}

vec2 mirrored(vec2 p) {
	return abs(fract(p * 0.5) * 2.0 - 1.0);
}

void vertex() {
	world_point = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	vec2 p = world_point;
	vec2 screen = SCREEN_UV - vec2(0.50, 0.46);
	float shade = smoothstep(0.18, 0.61, length(screen));
	vec3 first = texture(ground, mirrored(p / 352.0)).rgb;
	if (surroundings) {
		vec3 border = mix(first * vec3(0.54, 0.59, 0.62), vec3(0.06, 0.10, 0.10), 0.30);
		COLOR = vec4(border * (1.0 - shade * 0.44), 1.0);
	} else {
		vec3 second = texture(ground, mirrored(mat2(vec2(0.86, 0.5), vec2(-0.5, 0.86)) * p / 196.0)).rgb;
		float patch = field(p * 0.008 + vec2(12.0, 7.0));
		float grain = field(p * 0.066);
		float moisture = smoothstep(0.25, 0.76, patch * 0.73 + grain * 0.27);
		vec3 rock = mix(first, second, 0.43);
		vec3 warm = rock * vec3(1.05, 1.04, 0.85) + vec3(0.08, 0.09, 0.043);
		vec3 meadow = rock * vec3(0.70, 1.12, 0.75) + vec3(0.09, 0.13, 0.085);
		COLOR = vec4(mix(warm, meadow, moisture) * (1.0 - shade * 0.44), 1.0);
	}
}
