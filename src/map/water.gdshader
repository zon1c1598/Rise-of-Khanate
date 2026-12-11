shader_type canvas_item;
render_mode unshaded;

varying vec2 world_point;

void vertex() {
	world_point = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	vec2 p = world_point;
	float a = sin(p.x * 1.65 + p.y * 1.04 + 1.2 * sin(p.y * 0.34));
	float b = sin(p.y * 3.8 + p.x * 0.35 + sin(p.x * 0.18));
	float fleck = pow(max(0.0, a * 0.66 + b * 0.34), 6.0);
	COLOR.rgb = COLOR.rgb + vec3(0.23, 0.34, 0.34) * fleck * 0.29;
}
