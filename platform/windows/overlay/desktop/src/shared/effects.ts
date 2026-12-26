import type {Sidecar,DecodeSettings} from './sidecar';
import {decodeWire,isRawPath,type WireDecode} from './whiteBalance';

export const diffusionDefault={active:false,family:'black_pro_mist',strength:.5,spatialScale:1};
export const placement={turns:0,scale:1,x:0,y:0,flipped:false};
export const doubleDefault={...placement,active:false,path:'',balance:.5};
export const wearDefault={active:false,longLines:.4,strength:.35,edgeMarks:.35,dustAmount:0,dustSize:.5,
  dustStrength:.5,dustFiberRatio:.25,dustFullFrame:false,seed:1,leakEnabled:false,leakSeed:1,
  rimStrength:.5,rimSpread:.5,rimSeed:1,haloStrength:0,haloSpread:.5,haloSeed:1,
  leakStyle:'rim',leakStrength:.5,leakSpread:.5,leakSoftness:.5,leakCoverage:.5};
// FilmEdgeFormat.draws / printsInMargin in the Mac model.
export function dateGate(format:string) {
  if(format==='135'||format==='135_half')return 'frame';
  if(['120_645','120_6x6','120_6x7','120_6x8','120_6x9'].includes(format))return 'margin';
  return 'none';
}
export const wearFormats=['135','135_half','135_full_67'];
export const holeDefault={...placement,path:'',ev:0,auto:true,meter:'adaptive'};
import type {Adjustments} from './adjustments';
export type Trim={printBrightnessStops:number;yFilterShift:number;mFilterShift:number;preflashExposure:number};
import {GEOMETRY_DEFAULT,type Geometry} from './geometry';
export type Hole=typeof holeDefault & {geometry?:Geometry;decode:DecodeSettings;grade?:Adjustments;trim?:Trim;printFilm?:boolean;exposureFilm?:boolean};
export type Pair={turned:boolean,spacing:number,left:Hole|null,right:Hole|null};
export const gates:Record<string,[number,number]>={
  '135':[36.25,24.3],'135_half':[24,18],'135_xpan':[65,24],'135_full_67':[69.5,35],
  '120_645':[56,41.5],'120_6x6':[56,56],'120_6x7':[69.5,56],'120_6x8':[76,56],
  '120_6x9':[84,56],'120_6x12':[112,56],'120_6x17':[168,56],
  '8_super':[5.79,4.01],'16_super':[12.35,7.5],'35_4perf':[24.89,18.67],
  '65_5perf':[52.63,23.01],'65_15perf':[70.41,52.63]
};
export function onFilm(sc:Sidecar){
  return sc.params.filmEdge.active&&!sc.params.noFilm&&!sc.params.pair;
}
export function cropGeometry(sc:Sidecar){
  return onFilm(sc)?sc.params.filmEdge.gateCrop??sc.geometry:sc.geometry;
}
export function cutsFrame(sc:Sidecar){
  const p=sc.params;
  return onFilm(sc)||(!p.noFilm&&!p.pair&&p.dateBack.active&&dateGate(p.dateBack.camera??'135')==='frame'&&p.dateBack.face!=='data'&&p.dateBack.placement==='frame'&&p.dateBack.order!=='dateTimeSeconds');
}
export function printGeometry(sc:Sidecar){
  return cutsFrame(sc)?GEOMETRY_DEFAULT:sc.geometry;
}
import {cleanInput} from './input';
function effectiveDecode(d:DecodeSettings,raw:boolean,simulate:boolean):WireDecode|null{
 const wb=decodeWire(simulate?d:{...d,whiteBalance:'As Shot'},raw);
 const input=cleanInput(simulate?{warmth:d.inputBalance?.warmth,tint:d.inputBalance?.tint}:d.manualInput);
 return simulate&&!Object.values(input).some(Boolean)?wb:{...wb,...(!simulate?{direct:true}:{}),...(Object.values(input).some(Boolean)?{input}:{})};
}
export function sourceRequest(path:string,sc:Sidecar,raw=isRawPath(path)){
  const {pair,doubleExposure:d,filmEdge,noFilm}=sc.params;
  const actual=pair?.left?.path||pair?.right?.path||path;
  const sim=sc.params.simulateCapture;
  const base=pair?{direct:true}:effectiveDecode(sc.decode,raw,sim);
  const overlay=d.active&&d.path&&!noFilm?d:undefined;
  const slot=(h:Hole|null)=>h&&({path:h.path,geometry:h.geometry,turns:h.turns,flipped:h.flipped,scale:h.scale,x:h.x,y:h.y,ev:sim?h.ev:0,auto:sim&&h.auto,meter:h.meter,
    decode:effectiveDecode(h.decode,isRawPath(h.path),sim)});
  const [long,short]=gates[filmEdge.format]??gates['135']!;
  const gate=onFilm(sc)?{ratio:long/short,orientation:filmEdge.orientation,geometry:cropGeometry(sc)}
    :cutsFrame(sc)?{ratio:0,geometry:sc.geometry}:undefined;
  const decode:WireDecode|null=pair||overlay||gate?{...base,composition:{overlay,gate,
    pair:pair?{...pair,strip:filmEdge.active&&!noFilm,left:slot(pair.left),right:slot(pair.right)}:undefined}}:base;
  return {actual,decode};
}

export function switchLeak(w:typeof wearDefault,style:string){
  if(style===w.leakStyle)return w;
  const k=w.leakStyle==='halo'?'halo':'rim',n=style==='halo'?'halo':'rim';
  return {...w,[k+'Strength']:w.leakStrength,[k+'Spread']:w.leakSpread,[k+'Seed']:w.leakSeed,
    leakStyle:style,leakStrength:w[`${n}Strength`],leakSpread:w[`${n}Spread`],leakSeed:w[`${n}Seed`]};
}
