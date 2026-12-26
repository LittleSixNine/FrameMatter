#version 300 es
// ProjectEmulsion.msl (FrameMatter Mac Build 6), rendered once in WebView2.
// Maintain the same pixel-space shot locations, transfer and sRGB byte values.
precision highp float;
precision highp int;
uniform vec2 size;
out vec4 outColor;

// Independent, aperiodic shot locations. The cells are a spatial index only.
uint hash32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    return x ^ (x >> 16);
}
uint key(ivec2 p,uint s) {return hash32(uint(p.x)*0x98765abdu + uint(p.y)*0xa32bdc9bu + s*0x72e31acdu);}
float rnd(uint h) {return float(h >> 8) * (1.0/16777216.0);}
float field(vec2 p, uint seed) {
    ivec2 ij=ivec2(floor(p)); vec2 f=fract(p);
    f=f*f*(3.0-2.0*f);
    float a=mix(rnd(key(ij,seed)),rnd(key(ij+ivec2(1,0),seed)),f.x);
    float b=mix(rnd(key(ij+ivec2(0,1),seed)),rnd(key(ij+ivec2(1,1),seed)),f.x);
    return (mix(a,b,f.y)-0.5)*4.5;
}
vec2 rotateField(vec2 p) {return vec2(0.8*p.x+0.6*p.y,-0.6*p.x+0.8*p.y);}

// Sum signed density fluctuations through a mix of small optical footprints.
// Each scattered deposit has an independent diameter, dye content and density.
vec3 clouds(vec2 p, uint seed) {
    ivec2 ij=ivec2(floor(p)); vec2 f=fract(p);
    vec3 sum=vec3(0.0);
    for(int j=-1;j<=1;++j) for(int i=-1;i<=1;++i){
        ivec2 cell=ivec2(i,j);
        uint h=key(ij+cell,seed);
        uint b=hash32(h+163u), c=hash32(b+397u), d=hash32(c+727u);
        vec2 q=vec2(cell)+vec2(rnd(h),rnd(b))-f;
        float radius=0.24+0.23*rnd(c);
        float w=exp(-0.5*dot(q,q)/(radius*radius));
        float density=(rnd(d)+rnd(hash32(h+821u))-1.0)*3.46;
        vec3 dye=vec3(rnd(hash32(h+11u)),rnd(hash32(h+12u)),rnd(hash32(h+13u)))-0.5;
        sum+=w*(density+1.72*dye);
    }
    return sum;
}

// Normalized abscissae, crest heights and derivatives measured in C's space.
const vec3 anchors[10]=vec3[10](
    vec3(0.0,831,101),vec3(.085,842,119),vec3(.16,852,106),
    vec3(.238,857.5,0),vec3(.30,856,-45),vec3(.40,846,-90),
    vec3(.55,825,-120),vec3(.73,800,-149),vec3(.90,774,-157),
    vec3(1,759,-133)
);
float boundary(float x) {
    int i=0;
    while(i<8 && x>anchors[i+1].x)++i;
    vec3 a=anchors[i], b=anchors[i+1]; float w=b.x-a.x, t=(x-a.x)/w;
    return mix(a.y,b.y,t*t*(3.0-2.0*t))+w*t*(1.0-t)*mix(a.z,-b.z,t);
}
void main() {
    // Metal's grid starts at the upper left. gl_FragCoord already includes 0.5.
    vec2 p=vec2(gl_FragCoord.x, size.y-gl_FragCoord.y);
    ivec2 gid=ivec2(p);
    vec2 uv=p/size;
    vec2 r=rotateField(p);
    float x=uv.x;
    float crest=boundary(x);
    float slow=field(r/216.0,190u);
    float clump=field(p/27.0,385u);
    float modulation=clamp(1.0+0.085*slow+0.10*clump+0.09*field(r/8.0,82u),0.58,1.52);
    float depth=(uv.y*887.0-crest)+0.55*field(p/91.0,131u)+0.48*field(r/26.0,57u)
              +0.57*field(p/7.3,47u)+0.36*field(r/2.4,83u);
    float edge=smoothstep(-26.0,17.0,depth);
    float intensity=73.0+19.0*smoothstep(.28,1.0,x);
    float above=depth/(17.6+3.8*x);
    float below=max(depth,0.0)/(887.0-crest);
    float light=depth<0.0 ? exp(-0.5*above*above) : exp(-2.35*pow(below,1.50));
    vec3 dark=vec3(1.6,15.6,13.55)+vec3(.18,.46,.40)*slow;
    vec3 base=mix(dark,vec3(21.5,5.0,5.5),edge);
    base.r+=light*(intensity-mix(dark.r,21.5,edge));
    base.g+=3.4*light*(1.0-edge)-1.1*light*edge;
    vec3 grains=0.77*clouds(p/1.18,18u)+0.53*clouds(r/1.93,220u)
                 +0.27*clouds(rotateField(r)/3.32,34u);
    uint h=key(ivec2(gid),451u);
    float fine=(rnd(h)+rnd(hash32(h))-1.0)*2.45;
    grains+=fine*0.44;
    vec3 amplitude=vec3(1.23,2.20,2.08)+vec3(9.2,1.25,1.10)*sqrt(light)
                     +vec3(2.7,-0.85,-0.73)*edge;
    vec3 color=base+grains*amplitude*modulation;
    outColor=vec4(clamp(round(color),0.0,255.0)/255.0,1.0);
}
