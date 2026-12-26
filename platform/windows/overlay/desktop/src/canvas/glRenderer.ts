// glRenderer.ts — the canvas, in WebGL2 (the Mac's `Canvas/Renderer.swift`
// + `canvasFragment` and `layer2` in Shaders.metal, folded into one pass).
//
// The Windows host supplies ProPhoto pixels and a display LUT. The shader
// samples the print through the geometry map,
// runs Layer 2, and writes. The geometry map is `geometryMap` from the Metal
// shader, transliterated; `src/shared/geometry.ts::shaderMap` is the same
// function in TypeScript and `geometry.test.ts` pins it to the model's
// `sourcePoint`, so the canvas, the export and the navigator agree (trap 33).
//
// The same program renders the *output* (geometry + Layer 2, no viewport) to
// an offscreen target for the navigator and the histogram, so those surfaces
// show exactly the canvas's frame.

import { type Adjustments, CURVE_TABLE_SIZE, PROPHOTO_MID_GREY, SRGB_MID_GREY, curveTables, layer2Uniforms } from '@shared/adjustments';
import { type Geometry, type GeometryUniform, GEOMETRY_DEFAULT, uniform } from '@shared/geometry';

const VERT = `#version 300 es
in vec2 aPos;
out vec2 vUv;
void main() {
  vUv = vec2(aPos.x * 0.5 + 0.5, 0.5 - aPos.y * 0.5);
  gl_Position = vec4(aPos, 0.0, 1.0);
}`;

const FRAG = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 outColor;

uniform sampler2D uImage;
uniform sampler2D uOriginal;
uniform sampler2D uCurves;
uniform highp sampler3D uDisplay;
uniform sampler2D uPaper;
uniform vec4 uPhoto;
uniform bool uSheet;
uniform bool proPhoto;
uniform bool uHasImage;
uniform bool uHasOriginal;

// viewport: output uv = (fragPx - offset) / size
uniform vec2 uViewport;      // device px
uniform vec2 uOffset;        // device px, top-left of the output
uniform vec2 uOutSize;       // device px of the output on screen
uniform bool uOffscreen;     // render the output itself (navigator, histogram)
uniform float uSurround;

// geometry (display) — GeometryUniform
uniform vec2 gCentre;
uniform vec2 gHalf;
uniform vec2 gCosSin;
uniform vec2 gPixelRatio;
uniform int gTurns;
uniform int gFlips;
uniform bool gActive;

// crop being edited: dim outside it
uniform bool uEditingCrop;
uniform vec2 cCentre;
uniform vec2 cHalf;
uniform vec2 cCosSin;

uniform int uCompare;        // 0 off, 1 split, 2 original only
uniform float uSplit;
uniform float uPreviewGain;

// layer 2
uniform bool lEnabled;
uniform vec3 lWb;
uniform float lExposure;
uniform float lContrast;
uniform float lBrightness;
uniform float lSaturation;
uniform float lHighlights;
uniform float lShadows;
uniform float lBlack;
uniform float lWhite;
uniform vec3 lCbMaster;
uniform vec3 lCbShadows;
uniform vec3 lCbMidtones;
uniform vec3 lCbHighlights;
uniform vec4 lCbLum, splitWB;
uniform vec2 detailAmount;
uniform float lVignetteAmount;
uniform float lVignetteMid;
uniform float lMidGrey;
uniform bool lCurves;
uniform float vibrance;
uniform bool hasBands;
uniform vec3 bands[8],pointHSL,pointWidth,pointDelta;
uniform bool rangeOnly;
uniform vec3 mixer[3];
vec3 applyHSL(vec3 src){
  vec3 c=clamp(src,0.,1.);
  float hi=max(c.r,max(c.g,c.b)), lo=min(c.r,min(c.g,c.b)), d=hi-lo;
  if(d<=1e-5)return rangeOnly?vec3(0.):src;
  float l=(hi+lo)*.5, s=d/max(1e-5,1.-abs(2.*l-1.));
  float h=fract((hi==c.r?(c.g-c.b)/d:hi==c.g?(c.b-c.r)/d+2.:(c.r-c.g)/d+4.)/6.+1.);
  const float anchors[9]=float[9](0.,30.,60.,120.,180.,240.,270.,300.,360.);
  int i=0;
  while(i<7 && h*360.>=anchors[i+1])++i;
  vec3 a=mix(bands[i],bands[(i+1)%8],smoothstep(anchors[i],anchors[i+1],h*360.));
  if(pointWidth.x>0.){
    vec3 dist=abs(vec3(h,s,l)-pointHSL);
    dist.x=min(dist.x,1.-dist.x);
    vec3 w=1.-smoothstep(vec3(0.),pointWidth,dist);
    float weight=w.x*w.y*w.z*smoothstep(.005,.05,d);
    if(rangeOnly)return vec3(weight);
    a+=pointDelta*weight;
    a.yz=clamp(a.yz,-1.,1.);
  }
  if(all(equal(a,vec3(0.))))return src;
  h=fract(h+a.x+1.);
  s+=a.y*s*(a.y>0.?1.-s:1.);
  l=clamp(l+.45*a.z*d*smoothstep(0.,.06,d),0.,1.);
  vec3 wheel=clamp(abs(fract(h+vec3(0.,2./3.,1./3.))*6.-3.)-1.,0.,1.);
  return l+(wheel-.5)*(1.-abs(2.*l-1.))*s+(src-c);
}

vec2 geometryMap(vec2 uv) {
  if (!gActive) return uv;
  vec2 u = uv;
  if ((gFlips & 1) != 0) u.x = 1.0 - u.x;
  if ((gFlips & 2) != 0) u.y = 1.0 - u.y;
  if (gTurns == 1) u = vec2(u.y, 1.0 - u.x);
  else if (gTurns == 2) u = vec2(1.0 - u.x, 1.0 - u.y);
  else if (gTurns == 3) u = vec2(1.0 - u.y, u.x);
  float px = (u.x - 0.5) * 2.0 * gHalf.x;
  float py = (u.y - 0.5) * 2.0 * gHalf.y * gPixelRatio.y;
  float rx = px * gCosSin.x - py * gCosSin.y;
  float ry = px * gCosSin.y + py * gCosSin.x;
  return vec2(gCentre.x + rx, gCentre.y + ry * gPixelRatio.x);
}

bool insideCrop(vec2 suv) {
  float dx = suv.x - cCentre.x;
  float dy = (suv.y - cCentre.y) * gPixelRatio.y;
  float lx =  dx * cCosSin.x + dy * cCosSin.y;
  float ly = -dx * cCosSin.y + dy * cCosSin.x;
  return abs(lx) <= cHalf.x && abs(ly) <= cHalf.y * gPixelRatio.y;
}

float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

float tonePosition(float l, float m0) {
  float m = clamp(m0, 0.0, 1.0);
  if (m <= 0.0 || m >= 1.0) m = 0.5;
  return (l <= m) ? 0.5 * l / m : 0.5 + 0.5 * (l - m) / (1.0 - m);
}

float curve(float x, int row) {
  float n = ${CURVE_TABLE_SIZE}.0;
  float u = (clamp(x, 0.0, 1.0) * (n - 1.0) + 0.5) / n;
  return texture(uCurves, vec2(u, (float(row) + 0.5) / 5.0)).r;
}

float highPass(vec2 uv,float y,float amount,float radius,float limit){
 if(amount==0.)return 0.;
 ivec2 size=textureSize(uImage,0);
 float stepPx=max(1.,float(max(size.x,size.y))*radius/3000.);
 float total=1.,sum=0.;
 for(int j=-2;j<=2;j++)for(int i=-2;i<=2;i++){
   if(i==0&&j==0)continue;
   vec2 offset=sign(vec2(i,j))*floor(abs(vec2(i,j))*stepPx+.5);
   float d=y-luma(texelFetch(uImage,clamp(ivec2(uv*vec2(size))+ivec2(offset),ivec2(0),size-1),0).rgb);
   float weight=exp2(-.55*float(i*i+j*j)-64.*d*d);
   total+=weight;sum+=weight*d;
 }
 float hp=sum/total;
 return amount*limit*tanh(hp/limit)*smoothstep(.002,.018,abs(hp));
}
vec3 layer2(vec3 c, vec2 suv) {
  if (!lEnabled) return c;
  float y0=luma(c);
  if(y0>0.&&y0<1.)c*=1.+4.*(1.-y0)*(highPass(suv,y0,detailAmount.x,18.,.08)+highPass(suv,y0,detailAmount.y,2.,.04));
  if(any(notEqual(splitWB,vec4(0.)))){
    float y=luma(c),p=tonePosition(y,lMidGrey);
    vec2 v=splitWB.xy*(1.-smoothstep(0.,.5,p))+splitWB.zw*smoothstep(.5,1.,p);
    c*=vec3(1.+.0018*v.x,1.-.0012*v.y,1.-.0018*v.x);
    float after=luma(c);
    if(y>1e-6&&after>1e-6)c*=y/after;
  }
  c *= lWb;
  if (lExposure != 1.0) c = pow(pow(max(c, 0.0), vec3(2.2)) * lExposure, vec3(1.0 / 2.2));
  if (lContrast != 0.0) { float k = 1.0 + lContrast * 1.2; c = (c - lMidGrey) * k + lMidGrey; }
  if (lBrightness != 0.0) c = pow(max(c, 0.0), vec3(1.0 / (1.0 + lBrightness * 0.8)));
  float l = tonePosition(luma(c), lMidGrey);
  if (lShadows != 0.0) { float w = (1.0 - l); w = w * w; c += lShadows * 0.25 * w * (1.0 - c); }
  if (lHighlights != 0.0) { float w = l * l; c += lHighlights * 0.25 * w * (lHighlights > 0.0 ? (1.0 - c) : c); }
  c = (c - lBlack) / max(1.0 - lBlack - lWhite, 0.05);
  l = luma(c);
  c = l + (c - l) * lSaturation;
  float ls = clamp(tonePosition(l, lMidGrey), 0.0, 1.0);
  float wS = (1.0 - ls) * (1.0 - ls);
  float wH = ls * ls;
  float wM = max(1.0 - wS - wH, 0.0);
  c += lCbMaster + lCbShadows * wS + lCbMidtones * wM + lCbHighlights * wH;
  c *= 1.0 + lCbLum.x + lCbLum.y * wS + lCbLum.z * wM + lCbLum.w * wH;
  if(vibrance!=0.){
    float mx=max(c.r,max(c.g,c.b)),mn=min(c.r,min(c.g,c.b));
    float sat=mx>1e-4?clamp((mx-mn)/mx,0.,1.):0.;
    float y=luma(c);
    c=y+(c-y)*max(1.+vibrance*(1.-sat),0.);
  }
  if(hasBands)c=applyHSL(c);
  if(rangeOnly)return c;
  c=vec3(dot(c,mixer[0]),dot(c,mixer[1]),dot(c,mixer[2]));
  if (lCurves) {
    c = clamp(c, 0.0, 1.0);
    float ly = luma(c);
    float ly2 = curve(ly, 1);
    c *= (ly > 1e-4) ? (ly2 / ly) : 1.0;
    c = clamp(c, 0.0, 1.0);
    c = vec3(curve(c.r, 0), curve(c.g, 0), curve(c.b, 0));
    c = vec3(curve(c.r, 2), curve(c.g, 3), curve(c.b, 4));
  }
  if (lVignetteAmount != 0.0) {
    vec2 p = suv - 0.5;
    float d = length(p * 2.0);
    float fall = smoothstep(lVignetteMid * 1.2, 1.5, d);
    c *= 1.0 + lVignetteAmount * fall * 0.9;
  }
  return clamp(c, 0.0, 1.0);
}

void main() {
  vec2 ouv;
  if (uOffscreen) {
    ouv = vUv;
  } else {
    vec2 px = vUv * uViewport;
    ouv = (px - uOffset) / uOutSize;
    if (ouv.x < 0.0 || ouv.y < 0.0 || ouv.x > 1.0 || ouv.y > 1.0) {
      outColor = vec4(vec3(uSurround), 1.0);
      return;
    }
  }
  vec2 suv = geometryMap(uSheet?clamp((ouv-uPhoto.xy)/uPhoto.zw,0.,1.):ouv);
  if (suv.x < 0.0 || suv.y < 0.0 || suv.x > 1.0 || suv.y > 1.0) {
    outColor = vec4(vec3(uSurround), 1.0);
    return;
  }
  bool before = uCompare == 2 || (uCompare == 1 && ouv.x < uSplit);
  vec3 c;
  if (before && uHasOriginal) {
    c = texture(uOriginal, suv).rgb;
  } else if (uHasImage) {
    vec4 sampleColor=texture(uImage,suv);
    c = layer2(sampleColor.rgb*mix(1.,uPreviewGain,sampleColor.a), suv);
    if(uSheet){vec4 ink=texture(uPaper,ouv);c=ink.rgb+c*(1.-ink.a);}
    if(proPhoto&&!rangeOnly)c=texture(uDisplay,(c*64.+.5)/65.).rgb;
  } else {
    c = vec3(uSurround);
  }
  if (uEditingCrop && !insideCrop(suv)) c *= 0.4;
  outColor = vec4(c, 1.0);
}`;

import {type Paper,photoRect} from '@shared/paper';
import {outputSize} from '@shared/geometry';
export interface DrawState {
  exposureGain?:number;
  paper?:Paper;
  /** Device px of the canvas. */
  viewport: { width: number; height: number };
  /** Device px: where the output's top-left is and how big it is on screen. */
  offset: { x: number; y: number };
  outSize: { width: number; height: number };
  /** The geometry used to map output → source (identity-crop while cropping). */
  display: Geometry;
  /** The crop being edited (dims outside), or null. */
  editingCrop: Geometry | null;
  /** The source's size in pixels (the native frame's; the texture may be smaller). */
  sourceSize: { width: number; height: number };
  rangeOnly?:boolean;
  adjustments: Adjustments;
  compare: 0 | 1 | 2;
  split: number;
  surround: number;
}

export class GLRenderer {
  readonly gl: WebGL2RenderingContext;
  private program: WebGLProgram;
  private loc = new Map<string, WebGLUniformLocation | null>();
  private paper:WebGLTexture;
  private loaded?:Paper;
  private image: WebGLTexture;
  private original: WebGLTexture;
  private currentPixels?:WeakRef<Uint8Array>;
  private previous?:{texture:WebGLTexture; pixels:WeakRef<Uint8Array>};
  private dropPrevious(){
    if(this.previous)this.gl.deleteTexture(this.previous.texture);
    this.previous=undefined;
  }
  private curves: WebGLTexture;
  private display:WebGLTexture;
  private table?:Uint8Array;
  private proPhoto=false;
  private hasImage = false;
  private hasOriginal = false;
  private curvesKey = '';
  private lastGrade?: { adjustments:Adjustments; proPhoto:boolean; range:boolean };
  private fbo: WebGLFramebuffer | null = null;
  private fboTex: WebGLTexture | null = null;
  private fboSize = { width: 0, height: 0 };
  readonly maxTexture: number;

  constructor(canvas: HTMLCanvasElement | OffscreenCanvas) {
    const gl = canvas.getContext('webgl2', { antialias: false, premultipliedAlpha: false, preserveDrawingBuffer: true }) as WebGL2RenderingContext | null;
    if (!gl) throw new Error('WebGL2 is not available in this webview');
    this.gl = gl;
    this.maxTexture = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;
    this.program = this.link();
    const buf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]), gl.STATIC_DRAW);
    const vao = gl.createVertexArray();
    gl.bindVertexArray(vao);
    const a = gl.getAttribLocation(this.program, 'aPos');
    gl.enableVertexAttribArray(a);
    gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    this.paper=this.texture(gl.LINEAR);
    this.image = this.texture(gl.LINEAR);
    this.original = this.texture(gl.LINEAR);
    this.curves = this.texture(gl.LINEAR);
    this.display=gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_3D,this.display);
    for(const p of [gl.TEXTURE_WRAP_S,gl.TEXTURE_WRAP_T,gl.TEXTURE_WRAP_R])gl.texParameteri(gl.TEXTURE_3D,p,gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_3D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_3D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
    gl.texImage3D(gl.TEXTURE_3D,0,gl.RGBA8,1,1,1,0,gl.RGBA,gl.UNSIGNED_BYTE,null);
  }

  private link(): WebGLProgram {
    const gl = this.gl;
    const sh = (type: number, src: string) => {
      const s = gl.createShader(type)!;
      gl.shaderSource(s, src);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error('shader: ' + gl.getShaderInfoLog(s));
      return s;
    };
    const p = gl.createProgram()!;
    gl.attachShader(p, sh(gl.VERTEX_SHADER, VERT));
    gl.attachShader(p, sh(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error('program: ' + gl.getProgramInfoLog(p));
    return p;
  }

  private texture(filter: number): WebGLTexture {
    const gl = this.gl;
    const t = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return t;
  }

  private u(name: string) {
    if (!this.loc.has(name)) this.loc.set(name, this.gl.getUniformLocation(this.program, name));
    return this.loc.get(name)!;
  }

  /** Upload rgba8 (top row first). A frame larger than the GPU allows is refused. */
  private upload(tex: WebGLTexture, img: { width: number; height: number; data: Uint8Array } | null): boolean {
    if (!img) return false;
    if (img.width > this.maxTexture || img.height > this.maxTexture) return false;
    const gl = this.gl;
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, img.width, img.height, 0, gl.RGBA, gl.UNSIGNED_BYTE, img.data);
    return true;
  }

  setImage(img: { width: number; height: number; data: Uint8Array;displayLut?:Uint8Array;printStamp?:string;tier?:string } | null) {
    this.proPhoto=!!img?.displayLut;
    if(img?.displayLut&&img.displayLut!==this.table){
      const gl=this.gl;
      this.table=img.displayLut;
      gl.bindTexture(gl.TEXTURE_3D,this.display);
      gl.texImage3D(gl.TEXTURE_3D,0,gl.RGBA8,65,65,65,0,gl.RGBA,gl.UNSIGNED_BYTE,this.table);
    }
    if(!img){this.hasImage=false;return}
    // Flipping between two large photos must not queue hundreds of MB
    // of WebGL uploads per keystroke. Retain one extra texture only for
    // verified displays. Never use the filename or settings as a match.
    const gl=this.gl;
    const current=this.currentPixels?.deref();
    const previous=this.previous?.pixels.deref();
    const cap=320*1024*1024;
    const cost=img.data.byteLength;
    const retain=!!img.printStamp && cost<=192*1024*1024 && typeof WeakRef!=='undefined';
    if(retain && current===img.data){this.hasImage=true;return}
    if(retain && previous===img.data && this.previous){
      const spare=this.previous;
      this.previous=this.currentPixels?{texture:this.image,pixels:this.currentPixels}:undefined;
      if(!this.previous)gl.deleteTexture(this.image);
      this.image=spare.texture;
      this.currentPixels=spare.pixels;
      this.hasImage=true;
      return;
    }
    if(this.previous && (!previous || previous.byteLength+cost>cap || (img.tier==='full'&&!retain)))
      this.dropPrevious();
    if(current && this.currentPixels && current.byteLength+cost<=cap && (retain||img.tier==='live')){
      const next=this.previous?.texture ?? this.texture(gl.LINEAR);
      if(next){
        this.previous={texture:this.image,pixels:this.currentPixels};
        this.image=next;
      }
    }
    this.hasImage=this.upload(this.image,img);
    if(this.previous && this.hasImage && gl.getError()===gl.OUT_OF_MEMORY){
      // Retry the exact same image with the original single-texture budget.
      this.dropPrevious();
      this.hasImage=this.upload(this.image,img);
    }
    this.currentPixels=this.hasImage&&retain?new WeakRef(img.data):undefined;
  }
  setOriginal(img: { width: number; height: number; data: Uint8Array } | null) {
    this.hasOriginal = this.upload(this.original, img);
  }

  // Drop allocations retained by the WebView even after a project is gone.
  releaseFrames() {
    this.dropPrevious();
    this.currentPixels=undefined;
    const gl=this.gl;
    for(const texture of [this.image,this.original]){
      gl.bindTexture(gl.TEXTURE_2D,texture);
      gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA8,1,1,0,gl.RGBA,gl.UNSIGNED_BYTE,null);
    }
    this.hasImage=this.hasOriginal=false;
    this.lastGrade=undefined;
    this.proPhoto=false;
  }

  private setCurves(a: Adjustments) {
    const key = JSON.stringify(a.curves);
    if (key === this.curvesKey) return;
    this.curvesKey = key;
    const gl = this.gl;
    gl.bindTexture(gl.TEXTURE_2D, this.curves);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R16F, CURVE_TABLE_SIZE, 5, 0, gl.RED, gl.FLOAT, curveTables(a.curves));
  }

  private setGeometry(prefix: 'g', u: GeometryUniform) {
    const gl = this.gl;
    gl.uniform2f(this.u(prefix + 'Centre'), u.centre[0], u.centre[1]);
    gl.uniform2f(this.u(prefix + 'Half'), u.halfExtent[0], u.halfExtent[1]);
    gl.uniform2f(this.u(prefix + 'CosSin'), u.cosSin[0], u.cosSin[1]);
    gl.uniform2f(this.u(prefix + 'PixelRatio'), u.pixelRatio[0], u.pixelRatio[1]);
    gl.uniform1i(this.u(prefix + 'Turns'), u.quarterTurns);
    gl.uniform1i(this.u(prefix + 'Flips'), u.flips);
    gl.uniform1i(this.u(prefix + 'Active'), u.active ? 1 : 0);
  }

  private bind(s: DrawState, offscreen: boolean) {
    const gl = this.gl;
    gl.useProgram(this.program);
    // Viewport, split and crop move independently from the grade. Uniforms
    // belong to this program and survive a draw into either framebuffer.
    const range=!!s.rangeOnly && !offscreen;
    const changed=this.lastGrade?.adjustments!==s.adjustments ||
      this.lastGrade.proPhoto!==this.proPhoto || this.lastGrade.range!==range;
    if(changed)this.setCurves(s.adjustments);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.image);
    gl.uniform1i(this.u('uImage'), 0);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, this.original);
    gl.uniform1i(this.u('uOriginal'), 1);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, this.curves);
    gl.uniform1i(this.u('uCurves'), 2);
    gl.uniform1i(this.u('uHasImage'), this.hasImage ? 1 : 0);
    gl.uniform1i(this.u('uHasOriginal'), this.hasOriginal ? 1 : 0);
    gl.uniform2f(this.u('uViewport'), s.viewport.width, s.viewport.height);
    gl.uniform2f(this.u('uOffset'), s.offset.x, s.offset.y);
    gl.uniform2f(this.u('uOutSize'), s.outSize.width, s.outSize.height);
    gl.uniform1i(this.u('uOffscreen'), offscreen ? 1 : 0);
    gl.uniform1f(this.u('uSurround'), s.surround);
    this.setGeometry('g', uniform(s.display, s.sourceSize));
    const crop = s.editingCrop ? uniform(s.editingCrop, s.sourceSize) : uniform(GEOMETRY_DEFAULT, s.sourceSize);
    gl.uniform1i(this.u('uEditingCrop'), s.editingCrop && !offscreen ? 1 : 0);
    gl.uniform2f(this.u('cCentre'), crop.centre[0], crop.centre[1]);
    gl.uniform2f(this.u('cHalf'), crop.halfExtent[0], crop.halfExtent[1]);
    gl.uniform2f(this.u('cCosSin'), crop.cosSin[0], crop.cosSin[1]);
    gl.uniform1i(this.u('uCompare'), offscreen && s.compare===1 ? 0 : s.compare);
    gl.uniform1f(this.u('uSplit'), s.split);
    gl.uniform1f(this.u('uPreviewGain'),offscreen?1:s.exposureGain??1);
    gl.activeTexture(gl.TEXTURE3);
    gl.bindTexture(gl.TEXTURE_3D,this.display);
    gl.uniform1i(this.u('uDisplay'),3);
    gl.activeTexture(gl.TEXTURE4);
    gl.bindTexture(gl.TEXTURE_2D,this.paper);
    gl.uniform1i(this.u('uPaper'),4);
    gl.uniform1i(this.u('uSheet'),Number(!!s.paper));
    if(s.paper){
      const p=s.paper;
      gl.uniform4f(this.u('uPhoto'),...photoRect(outputSize(s.display,s.sourceSize),p.id));
      if(this.loaded!==p){
        gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,p.width,p.height,0,gl.RGBA,gl.UNSIGNED_BYTE,p.pixels);
        this.loaded=p;
      }
    }
    if(!changed)return;
    this.lastGrade={adjustments:s.adjustments,proPhoto:this.proPhoto,range};
    gl.uniform1i(this.u('proPhoto'),Number(this.proPhoto));
    const l = layer2Uniforms(s.adjustments, this.proPhoto?PROPHOTO_MID_GREY:SRGB_MID_GREY);
    gl.uniform1i(this.u('lEnabled'), l.enabled ? 1 : 0);
    gl.uniform3f(this.u('lWb'), ...l.wbGain);
    gl.uniform1f(this.u('lExposure'), l.exposureGain);
    gl.uniform1f(this.u('lContrast'), l.contrast);
    gl.uniform1f(this.u('lBrightness'), l.brightness);
    gl.uniform1f(this.u('lSaturation'), l.saturation);
    gl.uniform1f(this.u('vibrance'),l.vibrance);
    gl.uniform1i(this.u('hasBands'),Number(l.hasBands));
    gl.uniform3fv(this.u('bands[0]'),l.bands);
    gl.uniform3fv(this.u('mixer[0]'),l.matrix);
    gl.uniform1f(this.u('lHighlights'), l.highlights);
    gl.uniform1f(this.u('lShadows'), l.shadows);
    gl.uniform1f(this.u('lBlack'), l.blackPoint);
    gl.uniform1f(this.u('lWhite'), l.whitePoint);
    gl.uniform3f(this.u('lCbMaster'), ...l.cbMaster);
    gl.uniform3f(this.u('lCbShadows'), ...l.cbShadows);
    gl.uniform3f(this.u('lCbMidtones'), ...l.cbMidtones);
    gl.uniform3f(this.u('lCbHighlights'), ...l.cbHighlights);
    const point=l.point;
    gl.uniform1i(this.u('rangeOnly'),Number(!!point&&!!s.rangeOnly&&!offscreen));
    gl.uniform3f(this.u('pointHSL'),point?.h??0,point?.s??0,point?.l??0);
    gl.uniform3f(this.u('pointWidth'),(point?.dh??0)/360,(point?.ds??0)/100,(point?.dl??0)/100);
    gl.uniform3f(this.u('pointDelta'),(point?.hue??0)/360,(point?.saturation??0)/100,(point?.lightness??0)/100);
    gl.uniform4f(this.u('splitWB'),...l.split);
    gl.uniform2f(this.u('detailAmount'),s.adjustments.clarity/100,s.adjustments.texture/100);
    gl.uniform4f(this.u('lCbLum'), ...l.cbLum);
    gl.uniform1f(this.u('lVignetteAmount'), l.vignetteAmount);
    gl.uniform1f(this.u('lVignetteMid'), l.vignetteMidpoint);
    gl.uniform1f(this.u('lMidGrey'), l.midGrey);
    gl.uniform1i(this.u('lCurves'), l.curvesActive ? 1 : 0);
  }

  draw(s: DrawState) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, s.viewport.width, s.viewport.height);
    this.bind(s, false);
    gl.drawArrays(gl.TRIANGLES, 0, 6);
  }

  /**
   * The output (geometry + Layer 2, no viewport, no split) at `width` ×
   * `height`, read back as rgba8 top row first: the navigator's and the
   * histogram's picture.
   */
  renderOutput(s: DrawState, width: number, height: number): Uint8Array | null {
    if (!this.hasImage) return null;
    const gl = this.gl;
    if (!this.fbo || this.fboSize.width !== width || this.fboSize.height !== height) {
      if (this.fbo) gl.deleteFramebuffer(this.fbo);
      if (this.fboTex) gl.deleteTexture(this.fboTex);
      this.fboTex = this.texture(gl.NEAREST);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
      this.fbo = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.fboTex, 0);
      this.fboSize = { width, height };
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.fbo);
    gl.viewport(0, 0, width, height);
    this.bind({ ...s, viewport: { width, height } }, true);
    gl.drawArrays(gl.TRIANGLES, 0, 6);
    const out = new Uint8Array(width * height * 4);
    gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, out);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    // GL's rows are bottom-up; the vertex shader's uv is top-down, so row 0
    // of the framebuffer is the output's *bottom*. Flip into top-first.
    const row = width * 4;
    const flipped = new Uint8Array(out.length);
    for (let y = 0; y < height; y++) flipped.set(out.subarray((height - 1 - y) * row, (height - y) * row), y * row);
    return flipped;
  }
}
