#version 440

// One direction of a Gaussian blur, for the light the CRT throws around (see
// crt.frag). The first pass reads the picture and adds a dark margin, so the glow can
// spill over the edge of the screen. Works on linear light.
// Rebuild glow.frag.qsb after editing (see README).

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float margin;  // size of the result relative to the picture; 1 = same area as the source
    vec2 stride;   // distance between samples, in texture coordinates of the source
};
layout(binding = 1) uniform sampler2D source;

vec3 light(vec2 uv) {
    vec3 c = texture(source, uv).rgb;
    if (margin <= 1.0) {
        return c;
    }
    vec2 in01 = step(vec2(0.0), uv) * step(uv, vec2(1.0));
    return pow(c, vec3(2.2)) * in01.x * in01.y;
}

void main() {
    vec2 uv = (qt_TexCoord0 - 0.5) * margin + 0.5;
    vec3 sum = vec3(0.0);
    float total = 0.0;
    for (int i = -8; i <= 8; i++) {
        float w = exp(-float(i * i) / 24.0);
        sum += light(uv + stride * float(i)) * w;
        total += w;
    }
    fragColor = vec4(sum / total, 1.0);
}
