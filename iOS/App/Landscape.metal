#include <metal_stdlib>
using namespace metal;

// The Mac app's voice landscape (OpenWisprCore/Design/Landscape.swift) for the whole phone screen.
// x is time, each colour is a person, height is loudness. Below the horizon the voices' colours
// drift slowly, so the glass on top always has light to bend.
static float grain(float2 p) { return fract(sin(dot(p, float2(12.98, 78.23))) * 43758.5); }

static float loudness(device const float *voices, float x, int who) {
    float at = clamp(x, 0.0, 1.0) * 255;
    int i = min(int(at), 254);
    return mix(voices[i * 4 + who], voices[(i + 1) * 4 + who], at - i);
}

[[ stitchable ]] half4 landscape(float2 p, half4 current, float2 size, float horizon, float time, float voice, float day, float people,
                                 device const float *voices, int count, device const float *palette, int colours) {
    const float hero = 300;
    bool isDay = day > .5;
    float3 ground = isDay ? float3(.984, .980, .996) : float3(.027, .086, .075);
    if (count < 1024) return half4(half3(ground), 1);
    float2 at = p / size.x;
    float tall = size.y / size.x;

    // Slow light in the ground.
    for (int i = 0; i < 3; i++) {
        float3 colour = float3(palette[i * 3], palette[i * 3 + 1], palette[i * 3 + 2]);
        float2 middle = float2(.5 + .55 * sin(time * .07 + i * 2.1), tall * (.42 + .24 * i) + .12 * cos(time * .09 + i * 1.7));
        float glow = exp(-dot(at - middle, at - middle) * 3.6) * (1 + voice * .8);
        ground = mix(ground, colour, glow * (isDay ? .26 : .30));
    }
    float v = (horizon - p.y) / hero; // 0 at the horizon, 1 at the top of the art
    if (v <= 0) return half4(half3(ground + (grain(p) - .5) / 160), 1);
    float x = at.x;

    float3 c = isDay ? mix(float3(.93, .90, 1), float3(.78, .72, .98), clamp(v, 0.0, 1.0))
                     : mix(float3(.05, .21, .19), float3(.10, .08, .21), clamp(v * 1.1, 0.0, 1.0));
    float2 sun = float2(x - .68 - .05 * sin(time * .05), (v - .72) * hero / size.x);
    c += (isDay ? float3(.12, .10, .02) : float3(.26, .22, .42)) * exp(-dot(sun, sun) * 7) * (1 + voice * .5);

    for (int j = 0; j < 9; j++) {
        float f = j / 8.0;
        int who = j % int(people);
        float spread = .026 + f * .030, centre = x + sin(f * 19) * .014, loud = 0;
        for (int q = -2; q <= 2; q++)
            loud += loudness(voices, centre + q * spread, who) * (q == 0 ? .30 : abs(q) == 1 ? .22 : .13);
        float drift = .042 * sin(x * (3 + f * 3) + time * (.30 + f * .18) + f * 11) + .012 * sin(x * 7 + time * .38 + f * 23);
        // Speaking lifts every ridge a little differently.
        float speech = voice * (.10 + .10 * sin(x * (4 + f * 4) - time * 2.4 + f * 9)) * (1 - f * .5);
        float edge = mix(.44, .06, f) + drift + speech + loud * mix(.34, .22, f) * (.82 + .18 * sin(f * 31));
        float d = edge - v, inside = smoothstep(0, 1.6 / hero, d);
        if (inside <= 0) continue;
        float3 colour = float3(palette[who * 3], palette[who * 3 + 1], palette[who * 3 + 2]);
        float fall = exp(-max(d, 0.0) * mix(2.4, 4.4, f));
        float3 body = isDay ? mix(ground, colour, fall * .62) : mix(ground, colour * mix(.80, 1.0, f), fall * .86);
        c = mix(c, body, inside * mix(.55, .84, f));
        float rim = inside * exp(-max(d, 0.0) * hero * .30);
        c = isDay ? mix(c, float3(1), rim * .75) : c + mix(colour, float3(1), .45) * rim * .62;
        if (!isDay) c += .045 * colour * inside * fall * sin(d * 42 + x * 8 + f * 7);
    }
    c = mix(ground, c, smoothstep(.0, .32, v)); // clear ground for the title
    return half4(half3(c + (grain(p) - .5) / 160), 1);
}
