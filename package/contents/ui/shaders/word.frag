#version 440

// One word of a lyric line while it is being sung (see SpicyWordLine.qml): the light that
// sweeps over it, the wave that lifts and swells its letters, and the halo around it, in a
// single pass over one texture of the plain word that never has to be redrawn.
// Rebuild word.frag.qsb after editing (see README).

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float pad;       // margin around the word in the texture, px
    float letters;   // how many letters the word has
    float direction; // 1 = left to right, -1 = right to left
    float sweep;     // the light front and the wave, measured in letters
    float sweepEdge;
    float wave;
    float waveWidth;
    float restLift;  // px a sung letter stays raised
    float peakLift;  // px of extra float while it is sung
    float swell;     // extra size at the top of the wave
    float glow;      // brightness of the halo
    float glowRadius; // px
    float texelsPerPx;
    vec2 size;       // item size with margins, px
    vec4 baseColor;  // colors arrive with premultiplied alpha
    vec4 litColor;
};
layout(binding = 1) uniform sampler2D source;

const float TAU = 6.28318531;

float ink(vec2 p, float lod) { return texture(source, p / size, lod).a; }

void main() {
    vec2 p = qt_TexCoord0 * size;
    float span = max(1.0, size.x - 2.0 * pad);
    float along = (p.x - pad) / span;
    float letter = (direction > 0.0 ? along : 1.0 - along) * letters - 0.5;

    float lit = smoothstep(0.0, 1.0, (sweep - letter) / sweepEdge + 0.5);

    // Every letter rises, swells and settles on the same curve, one after the other
    float phase = clamp((wave - clamp(letter, 0.0, letters - 1.0)) / waveWidth, 0.0, 1.0);
    float s = sin(0.5 * TAU * phase);
    float bump = s * s * exp(-2.0 * phase) * 2.4606;
    float lift = restLift * smoothstep(0.0, 1.0, phase) + peakLift * bump;
    float foot = size.y - pad;
    vec2 at = vec2(p.x, foot - (foot - p.y - lift) / (1.0 + swell * bump));

    vec4 text = mix(baseColor, litColor, lit) * ink(at, 0.0);

    vec4 halo = vec4(0.0);
    if (glow > 0.0) {
        // A tight bloom for the bright edge and a wide one for the soft aura. Smaller mip levels
        // do most of the blurring, so a few samples are enough.
        float unit = max(0.0, log2(glowRadius * texelsPerPx));
        float tight = ink(at, unit - 2.8) * 0.5, wide = ink(at, unit - 0.9) * 0.6;
        float tightSum = 0.5, wideSum = 0.6;
        for (int i = 0; i < 8; i++) {
            float angle = TAU * (float(i) + 0.25) / 8.0;
            vec2 dir = vec2(cos(angle), sin(angle)) * glowRadius;
            tight += ink(at + dir * 0.22, unit - 2.8) * 0.5;
            wide += ink(at + dir * 0.50, unit - 1.2) * 0.5 + ink(at + dir.yx * 1.05, unit - 0.9) * 0.22;
            tightSum += 0.5;
            wideSum += 0.72;
        }
        float bloom = 1.0 - (1.0 - 0.62 * glow * tight / tightSum) * (1.0 - 0.85 * glow * wide / wideSum);
        // The glow of the lit letters reaches a little ahead of the light front
        float ahead = smoothstep(0.0, 1.0, (sweep - letter) / (sweepEdge * 2.5) + 0.6);
        halo = mix(baseColor, litColor, ahead) * clamp(bloom, 0.0, 1.0);
        // Nothing may be cut off at the edge of the item
        vec2 rim = min(p, size - p) / max(1.0, pad * 0.35);
        halo *= clamp(rim.x, 0.0, 1.0) * clamp(rim.y, 0.0, 1.0);
    }

    fragColor = (text + halo * (1.0 - text.a)) * qt_Opacity;
}
