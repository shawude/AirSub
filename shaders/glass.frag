#version 460 core
#include <flutter/runtime_effect.glsl>

// Input dimensions and sampler are supplied by the Flutter backdrop filter.
uniform vec2 extent;
uniform vec2 tilt;
uniform vec2 handle; // selected center, press
uniform sampler2D surface;
out vec4 fragColor;

void main(){
    vec2 pixel = FlutterFragCoord().xy;
    vec2 center = 0.5 * extent;
    vec2 p = pixel - center;
    float radius = max(center.y, 1.0);
    float core = max(0.0, center.x - radius);
    vec2 normal = p - vec2(clamp(p.x,-core,core),0.0);
    float dist = length(normal);
    float rim = smoothstep(0.24,1.0,dist/radius);
    // Bend a thin band of the real surface toward the rounded rim.
    vec2 bend = normal / max(1.0,dist) * radius * 0.28 * rim * rim;
    vec2 touch = (pixel - vec2(handle.x*extent.x,center.y)) / radius;
    vec2 loupe = touch * exp(-dot(touch,touch)*0.64)*radius*0.22*handle.y;
    vec2 uv = (pixel - bend - loupe + tilt * radius * 0.07*rim)/extent;
    #ifdef IMPELLER_TARGET_OPENGLES
      uv.y = 1.0-uv.y;
    #endif
    vec4 sampleColor=texture(surface,clamp(uv,vec2(0.001),vec2(0.999)));
    float y=dot(sampleColor.rgb,vec3(0.2126,0.7152,0.0722));
    vec3 vivid=mix(vec3(y),sampleColor.rgb,1.18);
    fragColor=vec4(clamp(vivid,vec3(0.),vec3(sampleColor.a)),sampleColor.a);
}
