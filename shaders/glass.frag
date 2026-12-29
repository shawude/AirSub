#version 460 core
#include <flutter/runtime_effect.glsl>

// Only the blurred, clipped track is input to this pass. Navigation glyphs
// are drawn later, so no shader can replace them with the chat underneath.
uniform vec2 extent;
uniform vec2 tilt;
uniform float lift;
uniform float positionX;
uniform float lensWidth;
uniform sampler2D surface;
out vec4 fragColor;

vec4 sampleAt(vec2 pixel) {
    vec2 uv = clamp(pixel / extent, 0.5 / extent, 1.0 - 0.5 / extent);
#ifdef IMPELLER_TARGET_OPENGLES
    uv.y = 1.0 - uv.y;
#endif
    return texture(surface, uv);
}

void main() {
    vec2 pixel = FlutterFragCoord().xy;
    vec2 halfSize = extent * 0.5;
    vec2 p = pixel - halfSize;
    float radius = max(1.0, halfSize.y);
    float line = max(0.0, halfSize.x - radius);
    vec2 radial = p - vec2(clamp(p.x, -line, line), 0.0);
    float distanceToEdge = radius - length(radial);
    vec2 n = radial / max(length(radial), 0.01);
    float height = clamp(distanceToEdge / (.73 * radius), 0.0, 1.0);
    float curve = 1.0 - sqrt(max(0.0, height * (2.0 - height)));

    vec2 focus = vec2(positionX * extent.x, halfSize.y);
    vec2 delta = pixel - focus;
    vec2 local = delta / max(vec2(1.0), vec2(lensWidth * extent.x * .5, radius));
    float lens = lift * (1.0 - smoothstep(0.18, 1.0, dot(local, local)));
    vec2 bend = n * radius * curve * .70 + delta * (.14 * lens);
    vec4 base = sampleAt(pixel - bend + tilt * curve * radius * .08);
    vec4 shine = sampleAt(pixel - n * (radius * .42 + distanceToEdge * 1.45));
    float grazing = 1.0 - smoothstep(.01, .19, distanceToEdge / radius);
    vec4 color = mix(base, shine, grazing * .38);
    float gray = dot(color.rgb, vec3(.2126,.7152,.0722));
    color.rgb = mix(vec3(gray), color.rgb, 1.19);
    fragColor = vec4(clamp(color.rgb, vec3(0.0), vec3(color.a)), color.a);
}
