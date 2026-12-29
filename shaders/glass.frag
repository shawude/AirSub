#version 460 core
#include <flutter/runtime_effect.glsl>

// Live scene sampling for both the fixed outer lens and the travelling lens.
// Flutter provides the captured area and sampler at zero.
uniform vec2 extent;
uniform vec2 tilt;
uniform vec2 state; // pressed, moving lens
uniform sampler2D surface;
out vec4 fragColor;
vec4 sampleAt(vec2 uv){
#ifdef IMPELLER_TARGET_OPENGLES
    uv.y=1.0-uv.y;
#endif
    return texture(surface,clamp(uv,vec2(0.002),vec2(0.998)));
}
void main(){
    vec2 halfSize=extent*0.5;
    vec2 p=FlutterFragCoord().xy-halfSize;
    float radius=max(1.0,halfSize.y);
    float line=max(0.0,halfSize.x-radius);
    vec2 radial=p-vec2(clamp(p.x,-line,line),0.0);
    float distanceToEdge=radius-length(radial);
    vec2 n=radial/max(length(radial),0.01);
    float lift=state.x;
    float lens=state.y;
    float shell=mix(.73,.52,lens)*radius;
    float height=clamp(distanceToEdge/shell,0.0,1.0);
    float curve=1.0-sqrt(max(0.0,height*(2.0-height)));
    // The outer edge folds the scene inward. The travelling lens also
    // magnifies the glyphs and catches a reflected band on its inner wall.
    vec2 bend=n*radius*curve*mix(.72,.21+.25*lift,lens);
    vec2 magnified=p*(1.0-lens*(.015+.115*lift));
    vec2 uv=(magnified-bend+halfSize+tilt*curve*radius*.08)/extent;
    vec4 base=sampleAt(uv);
    vec2 bounce=(p-n*(radius*.42+distanceToEdge*1.45)+halfSize)/extent;
    float grazing=1.0-smoothstep(.01,.19,distanceToEdge/radius);
    vec4 shine=sampleAt(bounce);
    vec4 color=mix(base,shine,grazing*mix(.38,.36*lift,lens));
    float gray=dot(color.rgb,vec3(.2126,.7152,.0722));
    color.rgb=mix(vec3(gray),color.rgb,1.19);
    fragColor=vec4(clamp(color.rgb,vec3(0.0),vec3(color.a)),color.a);
}
