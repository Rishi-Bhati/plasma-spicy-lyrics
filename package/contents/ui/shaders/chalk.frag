#version 440

// Turns flat strokes into chalk: the edge of each stroke is dithered into
// specks, pressure varies along the line and the board shows through in places.
// Rebuild chalk.frag.qsb after editing (see README).

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float seed;      // changes a few times a second so the grain "boils"
    float radius;    // width of the crumbling edge, physical px
    float grain;     // speck size, physical px
    vec2 res;        // physical px
};
layout(binding = 1) uniform sampler2D source;

float hash(vec2 p) {
    vec3 q = fract(vec3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float noise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
               mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void main() {
    vec2 px = qt_TexCoord0 * res;
    vec2 t = radius / res;
    vec4 s = texture(source, qt_TexCoord0) * 2.0;
    float total = 2.0;
    for (int i = 0; i < 6; i++) {
        float a = float(i) * 1.0472 + 0.4;
        s += texture(source, qt_TexCoord0 + vec2(cos(a), sin(a)) * t * 0.5) * 1.4;
        s += texture(source, qt_TexCoord0 + vec2(cos(a + 0.52), sin(a + 0.52)) * t);
        total += 2.4;
    }
    s /= total;
    if (s.a < 0.02) {
        fragColor = vec4(0.0);
        return;
    }
    vec2 shift = vec2(seed * 37.0, seed * 91.0);
    float fine = mix(hash(floor(px / grain) + shift), noise(px / (grain * 1.6) + shift), 0.25);
    float pressure = noise(px / 46.0 + 11.0) * 0.6 + noise(px / 13.0 + shift * 0.1) * 0.4;
    // How much chalk a spot needs to catch. Spread over nearly 0..1, so the edge
    // thins out speck by speck; light pressure lets the board through inside too.
    float need = 0.08 + 0.76 * fine + 0.40 * (pressure - 0.40);
    float a = smoothstep(need - 0.05, need + 0.05, s.a);
    vec3 col = s.rgb / s.a;
    col *= 0.88 + 0.16 * hash(floor(px / grain) + 5.0);
    fragColor = vec4(col * a, a) * qt_Opacity;
}
