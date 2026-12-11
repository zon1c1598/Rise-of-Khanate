shader_type canvas_item;
render_mode unshaded;

uniform float flow_amount = 0.0;
varying vec2 world_point;

void vertex() {
	world_point = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	if (flow_amount > 0.01) {
		vec2 p = world_point;
		float swell = sin(p.x * 0.83 + p.y * 1.67 - TIME * 1.65);
		float bank_break = sin(p.x * 2.40 - p.y * 0.47 + TIME * 0.65);
		float glint = max(0.0, swell * 0.64 + bank_break * 0.36 - 0.58);
		COLOR.rgb += vec3(0.22, 0.41, 0.39) * glint * flow_amount;
	}
}
