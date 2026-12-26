import {cleanInput} from './input';
import type { FileMetadata } from './protocol';
// params.ts — Layer 1: the engine's parameters as the interface holds them.
// A port of `Model/Params.swift` (FilmParams) with the same two rules:
//
// 1. Wire names are the host's `params_schema` names. `wire()` produces
//    exactly the `set_params` delta the host validates, nothing else;
//    `params.test.ts` pins every name against the schema the mock host
//    carries, which is extracted from `engine/src/core/params.cpp`.
// 2. Every field knows its layer (`shoot` / `print`): a print-only delta is a
//    reprint (API-SPEC §2), anything shoot-side is a re-render.
//
// The JSON keys of `FilmParams` are the Swift `Codable` keys, so a sidecar
// written by the macOS app opens here and the other way round.

export type ParamLayer = 'shoot' | 'print';
export type WireValue = number | boolean | string;
export interface WireField {
  name: string;
  value: WireValue;
  layer: ParamLayer;
}

import {decodeGeometry,type Geometry} from './geometry';
import {decodeAdjustments} from './adjustments';
import {clamp} from './bounds';
import {type CurveSet,CURVE_CHANNELS,CURVES_IDENTITY,decodeCurve,curvesIdentity,evaluateCurve} from './adjustments';
export {clamp};

// ---------------------------------------------------------------- film frame

export interface FilmFrame {
  id: string;
  short: number;
  long: number;
  isCine: boolean;
}

export const FILM_FRAMES_CINE: FilmFrame[] = [
  { id: 'Super 8', short: 4.01, long: 5.79, isCine: true },
  { id: '16mm', short: 7.49, long: 10.26, isCine: true },
  { id: 'Super 16', short: 7.41, long: 12.52, isCine: true },
  { id: 'Super 35', short: 14.0, long: 24.89, isCine: true },
  { id: '65mm', short: 23.01, long: 52.63, isCine: true },
];
export const FILM_FRAME_CUSTOM: FilmFrame = { id: 'Custom', short: 24, long: 36, isCine: false };
export const FILM_FRAMES_STILL: FilmFrame[] = [
  { id: '110', short: 13, long: 17, isCine: false },
  { id: 'APS', short: 16.7, long: 30.2, isCine: false },
  { id: '135', short: 24, long: 36, isCine: false },
  { id: '120', short: 56, long: 56, isCine: false },
  FILM_FRAME_CUSTOM,
];
export const FILM_FRAMES: FilmFrame[] = [...FILM_FRAMES_CINE, ...FILM_FRAMES_STILL];
export const filmFrameNamed = (id: string) => FILM_FRAMES.find((f) => f.id === id) ?? FILM_FRAME_CUSTOM;

export type FilmSide = 'short' | 'long';
export type SideUnit = 'mm' | 'cm' | 'inch';
export const SIDE_UNIT_PER_MM: Record<SideUnit, number> = { mm: 1, cm: 10, inch: 25.4 };
export const SIDE_UNIT_DECIMALS: Record<SideUnit, number> = { mm: 1, cm: 2, inch: 3 };

/**
 * `Session.filmFormatMM(side:sideLengthMM:aspect:cropScale:)`: the frame's long
 * edge, from a side, its length and the photograph's own aspect (≥ 1).
 */
export function filmFormatMM(side: FilmSide, sideLengthMM: number, aspect: number, cropScale = 1): number {
  const long = side === 'long' ? sideLengthMM : sideLengthMM * Math.max(aspect, 1);
  return clamp(long * Math.max(cropScale, 1), 4, 200);
}

// ----------------------------------------------------------- exposure method

export const EXPOSURE_METHODS = ['adaptive','balanced', 'center', 'protect_highlights', 'protect_shadows'] as const;
export type ExposureMethod = (typeof EXPOSURE_METHODS)[number];
/** The AE Method pill: `custom` is the meter switched off, not a fifth meter. */
export type AEMethod = 'custom' | ExposureMethod | 'legacy';

export function aeMethodOf(p: FilmParams): AEMethod {
  if (!p.autoExposure) return 'custom';
  if (p.autoExposureMethod == null) return 'legacy';
  return (EXPOSURE_METHODS as readonly string[]).includes(p.autoExposureMethod)
    ? (p.autoExposureMethod as ExposureMethod)
    : 'legacy';
}

export function applyAEMethod(p: FilmParams, m: AEMethod): FilmParams {
  if (m === 'custom') return { ...p, autoExposure: false };
  if (m === 'legacy') return { ...p, autoExposure: true, autoExposureMethod: null };
  return { ...p, autoExposure: true, autoExposureMethod: m };
}

// -------------------------------------------------------- nested settings

export interface ContrastMaskSettings {
  active: boolean;
  highlights: number;
  shadows: number;
  core: number;
  scale: number;
  scheme: string;
}
export const CONTRAST_MASK_DEFAULT: ContrastMaskSettings = {
  active: false,
  highlights: 0,
  shadows: 0,
  core: 1,
  scale: 0.03,
  scheme: 'gaussian',
};
export const CONTRAST_MASK_SCALE: [number, number] = [0.002, 0.12];

export interface SceneLatitudeSettings {
  highlightPullBack: number;
  shadowPullBack: number;
  shadowPercentile: number;
  highlightPercentile: number;
  active: boolean;
  norm: string;
  highlightKnee: number;
  highlightRoom: number;
  shadowKnee: number;
  shadowRoom: number;
  rolloff: number;
  maxLift: number;
}
export const SCENE_LATITUDE_DEFAULT: SceneLatitudeSettings = {
  highlightPullBack: 0,
  shadowPullBack: 0,
  shadowPercentile: 0.1,
  highlightPercentile: 99.9,
  active: false,
  norm: 'power',
  highlightKnee: 2,
  highlightRoom: 0,
  shadowKnee: -2,
  shadowRoom: 0,
  rolloff: 2,
  maxLift: 4,
};

export interface EffectStrengths {
  grain: number;
  grainParticleAreaUM2: number;
  grainBlur: number;
  grainLayered: boolean;
  halation: number;
  antihalationRemoved: boolean;
  highlightBoost: number;
  scatter: number;
  couplersActive: boolean;
  couplers: number;
  glare: number;
}
export const EFFECTS_DEFAULT: EffectStrengths = {
  grain: 1,
  grainParticleAreaUM2: 0.2, grainBlur: 0.65,
  grainLayered: true,
  halation: 1,
  antihalationRemoved: false,
  highlightBoost: 0,
  scatter: 1,
  couplersActive: true,
  couplers: 1,
  glare: 1,
};
export const EFFECT_RANGES = {
  grain: [0, 2],
  halation: [0, 4],
  scatter: [0, 1],
  highlightBoost: [0, 8],
  // Not the wire's 0…4: above ≈1.736 the coupler inverse is not monotonic
  // (AGENTS.md trap 22), so the slider stops short of it.
  couplers: [0, 1.5],
  glare: [0, 30],
} as const satisfies Record<string, readonly [number, number]>;

export const FILM_EDGE_FORMATS = [
  '135',
  '135_half','135_full_67','8_super','16_super','35_4perf','65_5perf','65_15perf',
  '135_xpan',
  '120_645',
  '120_6x6',
  '120_6x7',
  '120_6x8',
  '120_6x9',
  '120_6x12',
  '120_6x17',
] as const;
export type FilmEdgeFormat = (typeof FILM_EDGE_FORMATS)[number];

export interface FilmEdgeSettings {
  active: boolean;
  format: string;
  view: string;
  gate: string;
  holes: string;
  gateCrop?:Geometry;
  orientation:number;
  gateDepth:number;
  gateSeed:number;
  gateSampleDivisor:number;
  rollOffset:number;
  slitFilmPerforations:boolean;
  independentLetteringHalation:boolean;
  cameraSeed: number;
  frameSeed: number;
  frameNumber: number;
  fog: number;
  leaks: number;
  edgeText: string;
  fNumber: number;
  framing: string;
  pair: boolean;
  seeded: boolean;
}
export const FILM_EDGE_DEFAULT: FilmEdgeSettings = {
  active: false,
  format: '135',
  view: 'strip',
  gate: 'auto',
  holes: 'black',orientation:0,gateDepth:1,gateSampleDivisor:1,gateSeed:0,rollOffset:0,slitFilmPerforations:false,independentLetteringHalation:false,
  cameraSeed: 1,
  frameSeed: 1,
  frameNumber: 0,
  fog: 1,
  leaks: 0,
  edgeText: '',
  fNumber: 0,
  framing: '',
  pair: false,
  seeded: false,
};

export interface DateBackSettings {
  lcdStyle:string;
  active: boolean;
  face: string;
  order: string;
  stamp:string; fieldGapH:number; margin:number; underline:boolean;
  placement: string;
  corner: string;
  insetXMM: number;
  insetYMM: number;
  size: number;
  brightnessEV: number;
  text: string;
  textB: string;
  withData: boolean;
  dataText: string;
  customText?: string | null;
  camera?: string | null;
  framing: string;
  frameScale: number;
}
export const DATE_BACK_DEFAULT: DateBackSettings = {
  active: false,
  face: 'dseg_classic_regular',lcdStyle:'classicRegular',
  order: 'japan',stamp:'',fieldGapH:1.2,margin:20,underline:false,
  placement: 'frame',
  corner: 'br',
  insetXMM: 3,
  insetYMM: 2.4,
  size: .4,
  brightnessEV: 3.5,
  text: '',
  textB: '',
  withData: false,
  dataText: '',
  customText: null,
  camera: '135',
  framing: '',
  frameScale: 1,
};

// ------------------------------------------------------------- FilmParams

// Mac Session.edgeText(for:gauge:), indexed by 135 / 120.
const markings:Record<string,string[]>={
 "kodak_portra_160nc": [
  "KODAK 160NC",
  "KODAK 160NC-2"
 ],
 "kodak_portra_160vc": [
  "KODAK 160VC",
  "KODAK 160VC-2"
 ],
 "kodak_portra_400nc": [
  "KODAK 400NC",
  "KODAK 400NC-3"
 ],
 "kodak_portra_400vc": [
  "KODAK 400VC",
  "KODAK 400VC-3"
 ],
 "kodak_gold_200": [
  "KODAK GB 200-7",
  "KODAK 200"
 ],
 "kodak_portra_800": [
  "KODAK PORTRA 800-3",
  "KODAK PORTRA 800"
 ],
 "kodak_portra_800_push1": [
  "KODAK PORTRA 800-3",
  "KODAK PORTRA 800"
 ],
 "kodak_portra_800_push2": [
  "KODAK PORTRA 800-3",
  "KODAK PORTRA 800"
 ],
 "kodak_ultramax_400": [
  "KODAK GC 400",
  "KODAK GC 400"
 ],
 "kodak_ektachrome_100": [
  "KODAK E100",
  "KODAK E100"
 ],
 "fujifilm_c200": [
  "FUJI 200",
  "FUJI 200"
 ],
 "fujifilm_xtra_400": [
  "S-400",
  "FUJI S-400"
 ],
 "fujifilm_pro_400h": [
  "PRO400H",
  "FUJI PRO400H"
 ],
 "fujifilm_provia_100f": [
  "FUJI RDPIII",
  "FUJI RDPIII"
 ],
 "fujifilm_velvia_100": [
  "RVP100",
  "FUJI RVP100"
 ],
 "kodak_vision3_50d": [
  "EASTMAN 5203",
  "EASTMAN 5203"
 ],
 "kodak_vision3_250d": [
  "EASTMAN 5207",
  "EASTMAN 5207"
 ],
 "kodak_vision3_200t": [
  "EASTMAN 5213",
  "EASTMAN 5213"
 ],
 "kodak_vision3_500t": [
  "EASTMAN 5219",
  "EASTMAN 5219"
 ],
 "cinestill_800t": [
  "CINESTILL 800T",
  "CINESTILL 800T"
 ],
 "kodak_tri_x_400": [
  "KODAK 400TX",
  "KODAK 400TX"
 ],
 "kodak_tmax_100": [
  "KODAK 100TMX",
  "KODAK 100TMX"
 ],
 "fujifilm_neopan_acros_100_ii": [
  "FUJI 100 ACROS II",
  "FUJI 100 ACROS II"
 ],
 "ilford_hp5_plus_400": [
  "ILFORD HP5 PLUS",
  "ILFORD HP5 PLUS"
 ],
 "kodak_ektar_100": [
  "KODAK EKTAR 100",
  "KODAK EKTAR 100"
 ],
 "kodak_kodachrome_64": [
  "KODAK KODACHROME 64",
  "KODAK KODACHROME 64"
 ],
 "kodak_portra_160": [
  "KODAK PORTRA 160",
  "KODAK PORTRA 160"
 ],
 "kodak_portra_400": [
  "KODAK PORTRA 400",
  "KODAK PORTRA 400"
 ],
 "kodak_verita_200d": [
  "KODAK VERITA 200D",
  "KODAK VERITA 200D"
 ]
};
export function edgePrint(p:FilmParams){
  const format=p.pair?'135_half':p.filmEdge.format;
  if(!format.startsWith('135')&&(!format.startsWith('120')||p.filmEdge.slitFilmPerforations))return '';
  return p.filmEdge.edgeText||markings[p.filmStock]?.[format.startsWith('120')?1:0]||'';
}
// Material raw values in engine asset order (light-leak-001 through 041).
export const leakIds='11 14 28 36 42 17 34 39 15 23 01 02 03 04 05 06 07 09 10 12 13 16 18 19 20 22 24 26 27 29 31 32 38 41 40-pair 40-warm 40-cool onetake_020_v1 onetake_035_v1 onetake_040_v1 onetake_060_v1'.split(' ');
const flips=['original','horizontal','vertical','both'],directions=['left','right','top','bottom'];
const choice=(list:string[],key:unknown)=>Math.max(0,list.indexOf(String(key)));
const wideDefault={scale:1.2,depth:.28,softness:0,direction:0,seed:1,flip:0};
export const lcdFaces:Record<string,string>={
  classicRegular:'dseg_classic_regular',classicMiniRegular:'dseg_mini_regular',
  classicMiniItalic:'dseg_mini_italic',style2:'dseg',style1:'lcd',
};

function decodeDate(raw:unknown):DateBackSettings {
  const o=obj(raw),d=decodeShape(raw,DATE_BACK_DEFAULT);
  if(d.face==='lcd' && typeof o.lcdStyle==='string') d.face=lcdFaces[o.lcdStyle]??DATE_BACK_DEFAULT.face;
  if(typeof o.timeMark==='string') d.underline=o.timeMark==='underline';
  if(typeof o.marginPercent==='number') d.margin=o.marginPercent;
  else if(raw && !('margin' in o)) d.margin=-1;
  if(typeof o.customDateTime==='string') d.stamp=o.customDateTime.replace(/^(\d{4}):(\d{2}):(\d{2}) /,'$1-$2-$3T');
  return d;
}

export function encodeDate(d:DateBackSettings){
  const lcdStyle=Object.keys(lcdFaces).find(k=>lcdFaces[k]===d.face);
  return {...d, face:lcdStyle?'lcd':d.face, lcdStyle:lcdStyle??d.lcdStyle,
    marginPercent:d.margin<0?null:d.margin, timeMark:d.underline?'underline':'colon',
    customDateTime:d.stamp?d.stamp.replace(/^(\d{4})-(\d{2})-(\d{2})T/,'$1:$2:$3 ').padEnd(19,':00'):null};
}

// Match ShootingData.dataText. Omit unavailable fields and truncate whole fields.
export function exposureLine(m?:FileMetadata|null){
  const fields:string[]=[];
  const short=(v:number)=>String(Math.round(v*10)/10);
  if(m?.shutter_s && m.shutter_s>0)fields.push(m.shutter_s>=1?short(m.shutter_s)+'s':'1/'+Math.round(1/m.shutter_s));
  if(m?.aperture && m.aperture>0)fields.push('F'+short(m.aperture));
  const mode=['','M','P','A','S'][m?.exposure_program??0];
  if(mode)fields.push(mode);
  const ev=m?.exposure_bias??0,rounded=Math.sign(ev)*Math.round(Math.abs(ev)*10)/10;
  if(rounded)fields.push((rounded>0?'+':'')+rounded.toFixed(1));
  if(m?.equivalent_mm && m.equivalent_mm>0)fields.push(Math.round(m.equivalent_mm)+'mm');
  while(fields.join(' ').length>22)fields.pop();
  return fields.join(' ');
}
export function cameraFor(long:number,aspect:number){
  const short=long/Math.max(1,aspect);
  return ['135','135_half','120_645'].find(k=>Math.abs(gates[k]![0]-long)<=1&&Math.abs(gates[k]![1]-short)<=1)??'none';
}
export function dateText(stamp:string,order:string){
  const a=stamp.match(/\d+/g);
  if(!a||a.length<3)return '';
  const [year,month,day,h='00',m='00',sec='00']=a;
  const yy="'"+year!.slice(-2);
  switch(order){
    case 'us':return [Number(month),Number(day),yy].join(' ');
    case 'europe':return [Number(day),Number(month),yy].join(' ');
    case 'yearMonthDayHour':return [yy,month,day,h].join(' ');
    case 'monthDayTime':return [month,day,h,':',m].join(' ');
    case 'dayTimeSeconds':return [day,h,':',m,':',sec].join(' ');
    case 'dayTime':return [day,h,':',m].join(' ');
    case 'timeSeconds':return [h,':',m,':',sec].join(' ');
    case 'dateTimeSeconds':return [yy,month,day,h,':',m,':',sec].join(' ');
    default:return [yy,Number(month),Number(day)].join(' ');
  }
}
import {dateGate,gates,diffusionDefault,doubleDefault,wearDefault,wearFormats,holeDefault,type Pair} from './effects';
import {paperId} from './paper';
export interface FilmParams {
  simulateCapture:boolean;
  diffusion:typeof diffusionDefault;
  doubleExposure:typeof doubleDefault;
  scratches:typeof wearDefault;
  pair:Pair|null;
  paperBorder:string;
  noFilm?: boolean;
  cropScaleOverride?: boolean;
  blueOverride?: boolean;
  filmStock: string;
  printStock: string;
  exposureCompensationEV: number;
  /** `null` = a legacy sidecar: send no method, the engine keeps its own. */
  autoExposureMethod: string | null;
  autoExposure: boolean;
  filmFormatMM: number;
  filmFrame: string;
  filmSide: FilmSide;
  sideLengthMM: number;
  grainActive: boolean;
  halationActive: boolean;
  printBrightnessStops: number;
  yFilterShift: number;
  mFilterShift: number;
  glareActive: boolean;
  scanFilm: boolean;
  digitalIntermediate: boolean;
  extendedDynamicRange: boolean;
  preflashExposure: number;
  contrastMask: ContrastMaskSettings;
  sceneLatitude: SceneLatitudeSettings;
  sceneLatitudeOther: SceneLatitudeSettings;
  placementIsRight: boolean;
  pairSplit: number;
  effects: EffectStrengths;
  printEffects: boolean;
  filmEdge: FilmEdgeSettings;
  dateBack: DateBackSettings;
  leaksEnabled:boolean;wideEnabled:boolean;ageEnabled:boolean;
  ageFlip:number;ageRotation:number;ageBorder:boolean;
  wide:typeof wideDefault;
  leakAmount: number;
  leakIndex: number;
  ageAmount: number;
  ageIndex: number;
  sceneCurve:CurveSet;
  sceneMid: number;
  headroom: number;
}

export const FILM_PARAMS_DEFAULT: FilmParams = {
  simulateCapture:true,
  filmStock: 'kodak_portra_400',
  printStock: 'kodak_supra_endura',
  exposureCompensationEV: 0,
  autoExposureMethod: 'balanced',
  autoExposure: true,
  filmFormatMM: 36,
  filmFrame: '135',
  filmSide: 'short',
  sideLengthMM: 24,
  grainActive: true,
  halationActive: true,
  printBrightnessStops: 0,
  yFilterShift: 0,
  mFilterShift: 0,
  glareActive: true,
  scanFilm: false,
  digitalIntermediate: false,
  extendedDynamicRange: false,
  preflashExposure: 0,
  contrastMask: CONTRAST_MASK_DEFAULT,
  sceneLatitude: SCENE_LATITUDE_DEFAULT,
  sceneLatitudeOther: SCENE_LATITUDE_DEFAULT,
  placementIsRight: false,
  pairSplit: 0,
  effects: EFFECTS_DEFAULT,
  printEffects: true,
  diffusion:diffusionDefault,doubleExposure:doubleDefault,scratches:wearDefault,pair:null,paperBorder:"",
  filmEdge: FILM_EDGE_DEFAULT,
  dateBack: DATE_BACK_DEFAULT,
  leaksEnabled:true,wideEnabled:true,ageEnabled:true,ageFlip:0,ageRotation:0,ageBorder:false,wide:wideDefault,leakAmount: 0, leakIndex: 1, ageAmount: 0, ageIndex: 1,
  sceneCurve:CURVES_IDENTITY, sceneMid: 0.5, headroom: 4,
};

/** What the Yellow / Magenta sliders' ends are, in CC (`filter_shift_scale`). */
export const FILTER_SHIFT_CC = 40;

/** UI stops (brighter positive) → the wire's `print_exposure`. */
export const printExposure = (stops: number) => clamp(Math.pow(2, -stops), 0.05, 20);

/** Fields written onto a live pipeline without a rebuild (informational). */
export const LIVE_MUTABLE = new Set([
  'print_exposure',
  'm_filter_shift',
  'y_filter_shift',
  'preflash_exposure',
  'filter_shift_scale',
]);

function obj(v: unknown): Record<string, unknown> {
  return v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
}

/** Decode a nested settings object key by key: absent or mistyped → default. */
function decodeShape<T extends object>(raw: unknown, d: T): T {
  const o = obj(raw);
  const out: Record<string, unknown> = { ...(d as Record<string, unknown>) };
  for (const k of Object.keys(d)) {
    const v = o[k];
    const dv = (d as Record<string, unknown>)[k];
    if (v === undefined) continue;
    if (dv === null || dv === undefined) {
      if (v === null || typeof v === 'string' || typeof v === 'number') out[k] = v;
    } else if (typeof v === typeof dv) out[k] = v;
  }
  return out as T;
}

/**
 * A sidecar's `params` → FilmParams. Tolerant where Swift is tolerant (newer
 * fields default when absent); a missing `autoExposureMethod` stays `null`,
 * which is the legacy wire state (see Params.swift).
 */
export function decodeFilmParams(raw: unknown): FilmParams {
  const o = obj(raw);
  const base = decodeShape(o, FILM_PARAMS_DEFAULT);
  if(typeof o.cropScaleOverride==='boolean') base.cropScaleOverride=o.cropScaleOverride;
  if(typeof o.blueOverride==='boolean') base.blueOverride=o.blueOverride;
  base.autoExposureMethod =
    'autoExposureMethod' in o ? (typeof o.autoExposureMethod === 'string' ? o.autoExposureMethod : null) : null;
  if (!('filmStock' in o)) base.autoExposureMethod = FILM_PARAMS_DEFAULT.autoExposureMethod;
  if (o.noFilm === true) base.noFilm=true;
  base.filmSide = base.filmSide === 'long' ? 'long' : 'short';
  base.contrastMask = decodeShape(o.contrastMask, CONTRAST_MASK_DEFAULT);
  const scene=obj(o.sceneCurve);
  base.sceneCurve=Object.fromEntries(CURVE_CHANNELS.map(ch=>[ch,decodeCurve(scene[ch])])) as CurveSet;
  if(!o.sceneCurve&&base.sceneMid!==.5){
    base.sceneCurve.rgb={points:[[0,0],[.5,clamp(base.sceneMid,.2,.8)],[1,1]]};
    base.sceneMid=.5;
  }
  if(typeof obj(o.effects).highlightHeadroom==='number')base.headroom=clamp(Number(obj(o.effects).highlightHeadroom),0,8);
  base.sceneLatitude = decodeShape(o.sceneLatitude, SCENE_LATITUDE_DEFAULT);
  base.sceneLatitudeOther = decodeShape(o.sceneLatitudeOther, SCENE_LATITUDE_DEFAULT);
  base.effects = decodeShape(o.effects, EFFECTS_DEFAULT);
  base.diffusion=decodeShape(o.diffusion,diffusionDefault);
  base.doubleExposure=decodeShape(o.doubleExposure,doubleDefault);
  base.scratches=decodeShape(o.scratches,wearDefault);
  base.paperBorder=paperId(o.paperBorder);
  const pair=obj(o.pair);
  const hole=(v:unknown):Pair['left']=>{
    const h=decodeShape(v,holeDefault);
    const o=obj(v);
    return h.path?{...h,geometry:o.geometry?decodeGeometry(o.geometry):undefined,grade:o.grade?decodeAdjustments(o.grade):undefined,
      trim:o.trim?decodeShape(o.trim,{printBrightnessStops:0,yFilterShift:0,mFilterShift:0,preflashExposure:0}):undefined,
      printFilm:o.printFilm!==false,exposureFilm:o.exposureFilm===true,decode:{...decodeShape(o.decode,{whiteBalance:'As Shot',temperature:5500,tint:0,lensCorrection:false}),
        manualInput:cleanInput(obj(o.decode).manualInput),inputBalance:cleanInput(obj(o.decode).inputBalance),
        rawInterpretation:obj(o.decode).rawInterpretation==='shadowNeutralV1'?'shadowNeutralV1':'legacy',
        perspective:decodeShape(obj(o.decode).perspective,{horizontal:0,vertical:0})}}:null;
  };
  const left=hole(pair.left),right=hole(pair.right);
  base.pair=left||right?{left,right,turned:pair.turned===true,spacing:typeof pair.spacing==='number'?clamp(pair.spacing,.5,2):1}:null;
  base.filmEdge = decodeShape(o.filmEdge, FILM_EDGE_DEFAULT);
  base.filmEdge.gateSampleDivisor=clamp(Math.round(base.filmEdge.gateSampleDivisor),1,4);
  if(obj(o.filmEdge).gateCrop)base.filmEdge.gateCrop=decodeGeometry(obj(o.filmEdge).gateCrop);
  base.wide=decodeShape(o.wide,wideDefault);
  const scale=obj(o.diffusion).scale;
  if(typeof scale==='number')base.diffusion.spatialScale=scale;
  if(o.lightLeaks){
    const l=obj(o.lightLeaks),halo=l.style==='halo';
    base.leaksEnabled=l.active===true;
    base.wideEnabled=l.wideActive===true;
    base.leakAmount=typeof l.wideStrength==='number'?l.wideStrength:.7;
    base.leakIndex=choice(leakIds,l.wideMaterial)+1;
    base.wide=decodeShape({scale:l.wideScale,depth:l.wideDepth,seed:l.wideSeed,softness:l.wideSoftness,
      direction:choice(directions,l.wideDirection),flip:choice(flips,l.wideFlip)},wideDefault);
    const setting=(key:string,d:number)=>typeof l[key]==='number'?Number(l[key]):d;
    const prefix=halo?'halo':'rim';
    Object.assign(base.scratches,{
      rimStrength:setting('rimStrength',0),rimSpread:setting('rimSpread',.5),rimSeed:setting('rimSeed',1),
      haloStrength:setting('haloStrength',0),haloSpread:setting('haloSpread',.5),haloSeed:setting('haloSeed',1),
      leakEnabled:l.perforationActive!==false,leakStyle:typeof l.style==='string'&&['shadow','band','streak','burn'].includes(l.style)?l.style:prefix,
      leakStrength:setting(prefix+'Strength',0),leakSpread:setting(prefix+'Spread',.5),leakSeed:setting(prefix+'Seed',1),
      leakCoverage:setting('rimCoverage',0),leakSoftness:setting('rimSoftness',0)});
  }
  if(o.agingTextures){
    const a=obj(o.agingTextures);
    base.ageEnabled=a.active===true;
    base.ageAmount=typeof a.strength==='number'?a.strength:.5;
    base.ageIndex=choice(['dust01','dust02','dust03','dust04','dust05'],a.material)+1;
    base.ageRotation=typeof a.rotation==='number'?clamp(Math.round(a.rotation),0,3):0;
    base.ageBorder=a.borderOnly===true;
    base.ageFlip=choice(flips,a.flip);
  }
  base.dateBack = decodeDate(o.dateBack);
  if (o.filmEdge && !('seeded' in obj(o.filmEdge))) base.filmEdge.seeded = 'frameSeed' in obj(o.filmEdge);
  return base;
}

/** Features the host may refuse (`capabilities.backend.unsupported_features`). */
export interface FeatureGate {
  digitalIntermediate: boolean;
  sceneLatitude: boolean;
  contrastMask: boolean;
  overscan: boolean;
  dateImprint: boolean;
  /** Settings ▸ Rendering: RFC-028 §10 blue compensation. */
  diBlueCompensation: boolean;
  /** The Windows mask requires both Vulkan mask passes. */
  toneMask: boolean;
}
export const ALL_FEATURES: FeatureGate = {
  digitalIntermediate: true,
  sceneLatitude: true,
  contrastMask: true,
  overscan: true,
  dateImprint: true,
  diBlueCompensation: false,
  toneMask: true,
};

export function featureGate(unsupported: readonly string[] | undefined, diBlue = false): FeatureGate {
  const u = new Set(unsupported ?? []);
  return {
    digitalIntermediate: !u.has('digital_intermediate'),
    sceneLatitude: !u.has('scene_latitude_mapping'),
    contrastMask: !u.has('contrast_mask'),
    overscan: !u.has('overscan'),
    dateImprint: !u.has('date_imprint'),
    diBlueCompensation: diBlue,
    toneMask: !u.has('contrast_mask'),
  };
}

export function effectiveEDR(p: FilmParams): boolean {
  return p.extendedDynamicRange && !p.scanFilm && !p.digitalIntermediate;
}

export function digitalIntermediateActive(p: FilmParams, filmIsPositive: boolean): boolean {
  return p.digitalIntermediate && !p.scanFilm && !filmIsPositive;
}

/**
 * Every wire field, in a stable order (the Swift `wire`). Features the host
 * cannot do are sent in their off state, so an unported feature in a sidecar
 * from the Mac never makes the host refuse the whole delta; the setting itself
 * stays in the sidecar.
 */
export function wire(p: FilmParams, gate: FeatureGate = ALL_FEATURES): WireField[] {
  const anchored=p.leakIndex>=38;
  const anchor=[[.27,.5],[.38,.5],[1,.5],[.5,1]][p.leakIndex-38]??[.5,.5];
  const filmMM=p.pair?24:gate.overscan&&p.filmEdge.active?(gates[p.filmEdge.format]?.[0]??p.filmFormatMM):p.filmFormatMM;
  const bw = ['kodak_tri_x_400', 'ilford_hp5_plus_400', 'kodak_tmax_100', 'fujifilm_neopan_acros_100_ii'].includes(p.filmStock);
  const silver = 'ilford_multigrade_iv_rc';
  const paper = bw ? silver : p.printStock === silver ? FILM_PARAMS_DEFAULT.printStock : p.printStock;
  const di = gate.digitalIntermediate && p.digitalIntermediate && !bw && !p.scanFilm;
  const index = (v: number, max: number) => String(clamp(Math.round(v), 1, max)).padStart(3, '0');
  const placement = p.placementIsRight ? p.sceneLatitudeOther : p.sceneLatitude;
  const f: WireField[] = [
    { name: 'film_stock', value: p.filmStock, layer: 'shoot' },
    { name: 'print_stock', value: paper, layer: 'print' },
    { name: 'exposure_compensation_ev', value: p.exposureCompensationEV, layer: 'shoot' },
  ];
  if (p.autoExposureMethod != null) f.push({ name: 'auto_exposure_method', value: p.autoExposureMethod, layer: 'shoot' });
  f.push(
    { name: 'auto_exposure', value: !p.pair&&p.autoExposure, layer: 'shoot' },
    { name: 'film_format_mm', value: clamp(filmMM, 4, 200), layer: 'shoot' },
    { name: 'grain_active', value: p.grainActive, layer: 'shoot' },
    { name: 'grain_sublayers_active', value: !bw && p.grainActive && p.effects.grainLayered, layer: 'shoot' },
    { name: 'halation_active', value: p.halationActive, layer: 'shoot' },
    { name: 'print_exposure', value: printExposure(p.printBrightnessStops), layer: 'print' },
    { name: 'y_filter_shift', value: clamp(p.yFilterShift, -1, 1), layer: 'print' },
    { name: 'm_filter_shift', value: clamp(p.mFilterShift, -1, 1), layer: 'print' },
    { name: 'filter_shift_scale', value: FILTER_SHIFT_CC, layer: 'print' },
    { name: 'glare_active', value: p.glareActive && p.printEffects, layer: 'print' },
    { name: 'scan_film', value: p.scanFilm, layer: 'print' },
    { name: 'extended_dynamic_range', value: !bw && effectiveEDR(p), layer: 'print' },
    { name: 'preflash_exposure', value: p.printEffects ? clamp(p.preflashExposure, 0, 1) : 0, layer: 'print' },
  );
  if (bw) f.push(
    { name: 'c_filter_neutral', value: 0, layer: 'print' },
    { name: 'm_filter_neutral', value: 0, layer: 'print' },
    { name: 'y_filter_neutral', value: 68, layer: 'print' },
  );
  f.push(
    { name: 'halation_headroom_ev', value: clamp(p.headroom, 0, 8), layer: 'shoot' },
    { name: 'aging_active', value: !di && p.ageEnabled && p.ageAmount > 0, layer: 'print' },
    { name:'aging_rotation',value:p.ageRotation,layer:'print'},
    {name:'aging_flip',value:p.ageFlip,layer:'print'},
    { name: 'aging_border_only', value: p.ageBorder, layer: 'print' },
    { name: 'aging_strength', value: clamp(p.ageAmount, 0, 1), layer: 'print' },
    { name: 'aging_texture', value: 'aging-' + index(p.ageIndex, 5) + '.spkleak', layer: 'print' },
    {name:'wide_leak_depth',value:clamp(p.wide.depth,0,1),layer:'print'},
    {name:'wide_leak_scale',value:clamp(p.wide.scale,.5,3),layer:'print'},
    {name:'wide_leak_softness',value:anchored?0:clamp(p.wide.softness,0,1),layer:'print'},
    {name:'wide_leak_direction',value:clamp(Math.round(p.wide.direction),0,3),layer:'print'},
    {name:'wide_leak_flip',value:anchored?clamp(Math.round(p.wide.flip),0,3):0,layer:'print'},
    {name:'wide_leak_seed',value:clamp(Math.round(p.wide.seed),1,2147483647),layer:'print'},
    {name:'wide_leak_anchored',value:anchored,layer:'print'},
    {name:'wide_leak_anchor_x',value:anchor[0]!,layer:'print'},
    {name:'wide_leak_anchor_y',value:anchor[1]!,layer:'print'},
    { name: 'wide_leak_active' , value: !di && p.leaksEnabled && p.wideEnabled && p.leakAmount > 0, layer: 'print' },
    { name: 'wide_leak_strength', value: clamp(p.leakAmount, 0, 1), layer: 'print' },
    { name: 'wide_leak_texture', value: 'light-leak-' + index(p.leakIndex, 41) + '.spkleak', layer: 'print' },
  );
  if (gate.contrastMask) {
    f.push(
      {
        name: 'contrast_mask_active',
        value: false, // Match the disabled Mac toneMask flag, retaining saved settings.
        layer: 'print',
      },
      { name: 'contrast_mask_highlights', value: p.contrastMask.highlights, layer: 'print' },
      { name: 'contrast_mask_shadows', value: p.contrastMask.shadows, layer: 'print' },
      { name: 'contrast_mask_core', value: p.contrastMask.core, layer: 'print' },
      {
        name: 'contrast_mask_scale',
        value: clamp(p.contrastMask.scale, CONTRAST_MASK_SCALE[0], CONTRAST_MASK_SCALE[1]),
        layer: 'print',
      },
      { name: 'contrast_mask_scheme', value: p.contrastMask.scheme, layer: 'print' },
    );
  }
  if (gate.sceneLatitude) {
    const curve = !curvesIdentity(p.sceneCurve)? CURVE_CHANNELS.flatMap(ch=>Array.from({length:129},(_,i)=>Math.fround(clamp(evaluateCurve(p.sceneCurve[ch],i/128),0,1)))).join(',') : p.sceneMid === 0.5 ? '' : '0,' + clamp(p.sceneMid, 0.2, 0.8) + ',1' + ',0,0.5,1'.repeat(4);
    f.push({ name: 'scene_curve', value: curve, layer: 'shoot' });
    f.push(
      { name: 'scene_latitude_active', value: placement.active && !(di && !p.scanFilm), layer: 'shoot' },
      { name: 'scene_latitude_norm', value: placement.norm, layer: 'shoot' },
      { name: 'scene_latitude_highlight_knee', value: placement.highlightKnee, layer: 'shoot' },
      { name: 'scene_latitude_highlight_room', value: placement.highlightRoom, layer: 'shoot' },
      { name: 'scene_latitude_shadow_knee', value: placement.shadowKnee, layer: 'shoot' },
      { name: 'scene_latitude_shadow_room', value: placement.shadowRoom, layer: 'shoot' },
      { name: 'scene_latitude_rolloff', value: placement.rolloff, layer: 'shoot' },
      { name: 'scene_latitude_max_lift', value: placement.maxLift, layer: 'shoot' },
    );
  }
  const e = p.effects;
  const r = EFFECT_RANGES;
  f.push(
    { name: 'halation_amount', value: clamp(e.halation, r.halation[0], r.halation[1]), layer: 'shoot' },
    { name: 'halation_scatter_amount', value: clamp(e.scatter, r.scatter[0], r.scatter[1]), layer: 'shoot' },
    { name: 'grain_particle_area_um2', value: clamp(e.grainParticleAreaUM2,0.01,2), layer: 'shoot' },
    { name: 'grain_blur', value: clamp(e.grainBlur,0,2), layer: 'shoot' },
    { name: 'grain_amount', value: clamp(e.grain, r.grain[0], r.grain[1]), layer: 'shoot' },
    { name: 'dir_couplers_active', value: e.couplersActive, layer: 'shoot' },
    { name: 'dir_couplers_amount', value: clamp(e.couplers, r.couplers[0], r.couplers[1]), layer: 'shoot' },
    { name: 'glare_amount', value: clamp(e.glare, r.glare[0], r.glare[1]), layer: 'print' },
    { name: 'antihalation_removed', value: e.antihalationRemoved, layer: 'shoot' },
    { name: 'halation_boost_ev', value: clamp(e.highlightBoost, r.highlightBoost[0], r.highlightBoost[1]), layer: 'shoot' },
  );
  if (gate.digitalIntermediate) {
    f.push(
      { name: 'digital_intermediate', value: di, layer: 'print' },
      {
        name: 'digital_intermediate_blue_compensation',
        value: di && (p.blueOverride ?? gate.diBlueCompensation),
        layer: 'print',
      },
    );
  }
  if (gate.overscan) {
    const fe = p.filmEdge;
    f.push({ name: 'overscan_active', value: fe.active&&!p.noFilm, layer: 'shoot' });
    if (fe.active&&!p.noFilm) {
      f.push(
        { name: 'overscan_format', value: p.pair?'135_half':fe.format, layer: 'shoot' },
        { name: 'overscan_mode', value: fe.view, layer: 'shoot' },
        { name: 'overscan_gate', value: /^(8|16|35|65)_/.test(fe.format)?'auto':fe.gate==='auto'?'sampled':fe.gate, layer: 'shoot' },
        {name:'overscan_gate_depth',value:clamp(fe.gateDepth,1,4),layer:'shoot'},
        {name:'overscan_gate_sample_divisor',value:clamp(Math.round(fe.gateSampleDivisor),1,4),layer:'shoot'},
        {name:'overscan_gate_seed',value:fe.gateSeed,layer:'shoot'},
        {name:'overscan_roll_offset',value:fe.format.startsWith('135')?clamp(Math.round(fe.rollOffset),-4,3):0,layer:'shoot'},
        {name:'overscan_perforation',value:!p.pair&&fe.format.startsWith('120')&&fe.slitFilmPerforations?'ks65':'none',layer:'shoot'},
        {name:'overscan_factory_separate_halation',value:fe.independentLetteringHalation,layer:'shoot'},
        { name: 'overscan_holes', value: fe.holes, layer: 'shoot' },
        { name: 'overscan_camera_seed', value: clamp(Math.round(fe.cameraSeed), 0, 2147483647), layer: 'shoot' },
        { name: 'overscan_frame_seed', value: clamp(Math.round(fe.frameSeed), 0, 2147483647), layer: 'shoot' },
        { name: 'overscan_frame_number', value: clamp(Math.round(fe.frameNumber), 0, 99), layer: 'shoot' },
        { name: 'overscan_fog', value: clamp(fe.fog, 0, 4), layer: 'shoot' },
        { name: 'overscan_leaks', value: clamp(fe.leaks, 0, 4), layer: 'shoot' },
        { name: 'overscan_edge_text', value: edgePrint(p), layer: 'shoot' },
        { name: 'overscan_f_number', value: clamp(fe.fNumber, 0, 64), layer: 'shoot' },
      );
    }
  }
  if (gate.dateImprint) {
    const d = p.dateBack;
    const rawText=d.customText??(d.stamp?dateText(d.stamp,d.order):d.text);
    const underline=d.underline&&d.order==='dayTime'&&/^\d{2} \d{2} : \d{2}$/.test(rawText);
    const printed=d.face.startsWith('dseg')?rawText.replaceAll("'",""):rawText;
    const text=underline?printed.replace(' : ',' '):printed;
    const support=dateGate(p.pair?'135_half':gate.overscan&&p.filmEdge.active?p.filmEdge.format:d.camera??'135');
    const placement=support==='margin'||d.face==='data'||d.order==='dateTimeSeconds'?'rebate':d.placement;
    const on = !(support==='margin' && d.order==='dateTimeSeconds' && d.face!=='data') && support!=='none'&&!p.noFilm&&d.active && ((d.face !== 'data' && placement === 'frame') || (gate.overscan && p.filmEdge.active));
    f.push({ name: 'date_imprint_active', value: on, layer: 'shoot' });
    if (on) {
      if (!(gate.overscan && p.filmEdge.active))
        f.push({ name: 'overscan_format', value: p.pair?'135_half':d.camera ?? '135', layer: 'shoot' });
      f.push(
        { name: 'date_imprint_style', value: d.face, layer: 'shoot' },
        { name: 'date_imprint_text', value: d.face === 'data' ? d.dataText : text, layer: 'shoot' },
        {name:'date_imprint_text_b',value:p.pair?(d.face==='data'?d.textB:(d.face.startsWith('dseg')?d.textB.replaceAll("'",""):d.textB)||text):'',layer:'shoot'},
        { name: 'date_imprint_placement', value: placement, layer: 'shoot' },
        {name:'date_imprint_margin',value:clamp(d.margin,-1,100),layer:'shoot'},
        {name:'date_imprint_field_gap',value:d.face==='dots'||d.face.startsWith('dseg')?clamp(d.fieldGapH,.2,3):1.2,layer:'shoot'},
        {name:'date_imprint_time_underline',value:underline,layer:'shoot'},
        { name: 'date_imprint_corner', value: d.corner, layer: 'shoot' },
        { name: 'date_imprint_inset_x', value: clamp(d.insetXMM, 0, 30), layer: 'shoot' },
        { name: 'date_imprint_inset_y', value: clamp(d.insetYMM, 0, 30), layer: 'shoot' },
        { name: 'date_imprint_size', value: clamp(d.size, 0.2, 1), layer: 'shoot' },
        { name: 'date_imprint_ev', value: clamp(d.brightnessEV, -2, 8), layer: 'shoot' },
        { name: 'date_imprint_data_text', value: d.withData && d.face!=='data' && gate.overscan && p.filmEdge.active ? d.dataText : '', layer: 'shoot' },
      );
    }
  }
  const w=p.scratches,d=p.diffusion;
  const canWear=gate.overscan&&p.filmEdge.active&&(!!p.pair||wearFormats.includes(p.filmEdge.format));
  const unit=(v:number)=>clamp(v,0,1);
  const extra={
    diffusion_filter_active:d.active,diffusion_filter_family:d.family==='pro_mist'?d.family:'black_pro_mist',
    diffusion_filter_strength:unit(d.strength),diffusion_filter_spatial_scale:clamp(d.spatialScale,.25,4),
    overscan_pair:!!p.pair&&gate.overscan&&p.filmEdge.active,
    scratch_active:canWear&&w.active,scratch_long_lines:unit(w.longLines),scratch_strength:unit(w.strength),
    scratch_edge_marks:unit(w.edgeMarks),scratch_seed:clamp(Math.round(w.seed),1,2147483647),
    scratch_dust_amount:clamp(w.dustAmount,0,4),scratch_dust_size:unit(w.dustSize),
    scratch_dust_strength:unit(w.dustStrength),scratch_dust_fiber_ratio:unit(w.dustFiberRatio),
    scratch_dust_full_frame:w.dustFullFrame,scratch_leak_enabled:Number(canWear&&p.leaksEnabled&&w.leakEnabled),
    scratch_leak_style:w.leakStyle,scratch_leak_seed:clamp(Math.round(w.leakSeed),1,2147483647),
    scratch_leak_strength:unit(w.leakStrength),scratch_leak_spread:unit(w.leakSpread),
    scratch_leak_softness:w.leakStyle==='halo'?0:unit(w.leakSoftness),scratch_leak_coverage:w.leakStyle==='halo'?0:unit(w.leakCoverage)
  };
  for(const [name,value] of Object.entries(extra))f.push({name,value,layer:'shoot'});
  return f;
}

export function fullDelta(p: FilmParams, gate?: FeatureGate): Record<string, WireValue> {
  const out: Record<string, WireValue> = {};
  for (const f of wire(p, gate)) out[f.name] = f.value;
  return out;
}

/** The delta that turns `from` into `to`, and the layers it touches. */
export function delta(
  to: FilmParams,
  from: FilmParams,
  gate?: FeatureGate,
): { delta: Record<string, WireValue>; layers: Set<ParamLayer> } {
  const theirs = new Map(wire(from, gate).map((f) => [f.name, f.value]));
  const out: Record<string, WireValue> = {};
  const layers = new Set<ParamLayer>();
  for (const f of wire(to, gate)) {
    if (theirs.get(f.name) !== f.value) {
      out[f.name] = f.value;
      layers.add(f.layer);
    }
  }
  // A film change also invalidates the print side.
  if ('film_stock' in out) layers.add('print');
  return { delta: out, layers };
}

/** Deep equality for plain JSON-shaped values. */
export function jsonEqual(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (typeof a !== typeof b || a === null || b === null || typeof a !== 'object') return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  const ka = Object.keys(a as object);
  const kb = Object.keys(b as object);
  if (ka.length !== kb.length) return false;
  for (const k of ka) if (!jsonEqual((a as Record<string, unknown>)[k], (b as Record<string, unknown>)[k])) return false;
  return true;
}

export function macEffects(p:FilmParams){
  const w=p.wide,s=p.scratches,k=s.leakStyle==='halo'?'halo':'rim';
  return {
    effects:{...p.effects,highlightHeadroom:p.headroom},
    diffusion:{...p.diffusion,scale:p.diffusion.spatialScale},
    agingTextures:{active:p.ageEnabled,material:'dust0'+clamp(Math.round(p.ageIndex),1,5),strength:p.ageAmount,
      rotation:p.ageRotation,flip:flips[p.ageFlip],borderOnly:p.ageBorder},
    lightLeaks:{active:p.leaksEnabled,perforationActive:s.leakEnabled,wideActive:p.wideEnabled,
      wideMaterial:leakIds[p.leakIndex-1]??'11',wideStrength:p.leakAmount,wideDepth:w.depth,wideScale:w.scale,
      wideSoftness:w.softness,wideDirection:directions[w.direction],wideSeed:w.seed,wideFlip:flips[w.flip],
      rimStrength:s.rimStrength,rimSpread:s.rimSpread,rimSeed:s.rimSeed,
      haloStrength:s.haloStrength,haloSpread:s.haloSpread,haloSeed:s.haloSeed,
      style:s.leakStyle,[k+'Strength']:s.leakStrength,[k+'Spread']:s.leakSpread,[k+'Seed']:s.leakSeed,
      rimCoverage:s.leakCoverage,rimSoftness:s.leakSoftness}
  };
}

export function advanceGate(edge:FilmEdgeSettings,frame=false){
  const draw=(old:number)=>1+(old+Math.floor(Math.random()*2147483646))%2147483647;
  const next={...edge,gate:'auto',gateSeed:draw(edge.gateSeed||edge.frameSeed),gateSampleDivisor:1+Math.floor(Math.random()*4)};
  if(frame){
    next.frameSeed=draw(edge.frameSeed);
    if(edge.pair||edge.format.startsWith('135'))next.rollOffset=(edge.rollOffset+5+Math.floor(Math.random()*7))%8-4;
  }
  return next;
}
export function madeIn(format:string,formats?:string[]|null){
  if(!formats||!/^1(20|35)/.test(format))return true;
  return format.startsWith('135')?formats.includes('135')||formats.includes('35mm_motion'):formats.includes('120');
}
