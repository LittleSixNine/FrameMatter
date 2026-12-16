import type {Sidecar,DecodeSettings} from './sidecar';
import {decodeWire,isRawPath,type WireDecode} from './whiteBalance';

export const diffusionDefault={active:false,family:'black_pro_mist',strength:.5,spatialScale:1};
export const placement={turns:0,scale:1,x:0,y:0,flipped:false};
export const doubleDefault={...placement,active:false,path:'',balance:.5};
export const wearDefault={active:false,longLines:.4,strength:.35,edgeMarks:.35,dustAmount:0,dustSize:.5,
  dustStrength:.5,dustFiberRatio:.25,dustFullFrame:false,seed:1,leakEnabled:false,leakSeed:1,
  leakStyle:'rim',leakStrength:.5,leakSpread:.5,leakSoftness:.5,leakCoverage:.5};
export const wearFormats=['135','135_half','135_full_67'];
export const holeDefault={...placement,path:'',ev:0,auto:true,meter:'adaptive'};
import type {Adjustments} from './adjustments';
export type Trim={printBrightnessStops:number;yFilterShift:number;mFilterShift:number;preflashExposure:number};
import type {Geometry} from './geometry';
export type Hole=typeof holeDefault & {geometry?:Geometry;decode:DecodeSettings;grade?:Adjustments;trim?:Trim;printFilm?:boolean;exposureFilm?:boolean};
export type Pair={turned:boolean,spacing:number,left:Hole|null,right:Hole|null};
export function sourceRequest(path:string,sc:Sidecar,raw=isRawPath(path)){
  const {pair,doubleExposure:d,filmEdge,noFilm}=sc.params;
  const actual=pair?.left?.path||pair?.right?.path||path;
  const base=pair?null:decodeWire(sc.decode,raw);
  const overlay=d.active&&d.path&&!noFilm?d:undefined;
  const slot=(h:Hole|null)=>h&&({path:h.path,geometry:h.geometry,turns:h.turns,flipped:h.flipped,scale:h.scale,x:h.x,y:h.y,ev:h.ev,auto:h.auto,meter:h.meter,
    decode:decodeWire(h.decode,isRawPath(h.path))});
  const decode:WireDecode|null=pair||overlay?{...base,composition:{overlay,
    pair:pair?{...pair,strip:filmEdge.active&&!noFilm,left:slot(pair.left),right:slot(pair.right)}:undefined}}:base;
  return {actual,decode};
}
