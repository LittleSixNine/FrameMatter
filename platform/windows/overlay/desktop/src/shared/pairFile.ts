import {type Sidecar,decodeSidecar,encodeSidecar,newSidecar} from './sidecar';
import type {Hole} from './effects';
import {decodeGeometry,encodeGeometry,GEOMETRY_DEFAULT} from './geometry';
import {EXPOSURE_METHODS} from './params';

const leaf=(p:string)=>p.split(/[\\/]/).pop()!;
const record=(value:unknown):Record<string,unknown>=>value&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:{};
export function encodePair(sc:Sidecar,folder:string,macFolder=''){
  const p=sc.params.pair;
  if(!p)throw Error('No pair');
  const mapped=macFolder.trim().replace(/\/+$/,'');
  if(mapped&&!mapped.startsWith('/'))throw Error('Expected absolute Mac folder / 请填写 Mac 绝对路径');
  const hole=(h:Hole|null)=>{
    if(!h)return undefined;
    const g=h.geometry??GEOMETRY_DEFAULT;
    // A horizontal flip after the placement rotation is a source vertical
    // flip on odd turns. Reflect the slack as well as the pixels.
    const geometry={...g};
    if(h.flipped){
      if(h.turns%2)geometry.flipV=!geometry.flipV;else geometry.flipH=!geometry.flipH;
    }
    return {
      path:mapped?mapped+'/'+leaf(h.path):h.path,
      placement:{quarterTurns:h.turns,x:h.flipped?-h.x:h.x,y:h.y,scale:h.scale},
      geometry:encodeGeometry(geometry),exposureEV:h.ev,autoExposure:h.auto,meterMethod:h.meter,
      decode:h.decode,adjustments:h.grade,print:h.trim?{brightnessStops:h.trim.printBrightnessStops,
        mFilterShift:h.trim.mFilterShift,yFilterShift:h.trim.yFilterShift,preflashExposure:h.trim.preflashExposure}:undefined,
      printScope:h.printFilm===false?'frame':'film',exposureScope:h.exposureFilm?'film':'frame'
    };
  };
  if(mapped&&p.left&&p.right&&p.left.path!==p.right.path&&leaf(p.left.path)===leaf(p.right.path))
    throw Error('Duplicate source name / 两张原图同名，请先区分文件名');
  const {params,...rest}=encodeSidecar({...sc,raw:{}});
  const safe={...record(params)};
  delete safe.pair;delete safe.doubleExposure;
  return {schemaVersion:1,folder:mapped||folder,turned:p.turned,spacingMM:p.spacing,onStrip:sc.params.filmEdge.active,
    left:hole(p.left),right:hole(p.right),frameMatterSettings:{...rest,params:safe}};
}
export function pairSources(value:unknown){
  const obj=record(value);
  if((obj.schemaVersion??1)!==1||typeof obj.folder!=='string')throw Error('Unsupported .spektrapair / 不支持的半格文件');
  const path=(v:unknown)=>{
    if(v==null)return null;
    const src=record(v).path;
    if(typeof src!=='string'||!leaf(src)||/[<>:"|?*]/.test(leaf(src))||['.','..'].includes(leaf(src)))throw Error('Invalid photo / 无效原图');
    return src;
  };
  const left=path(obj.left),right=path(obj.right);
  if(!left&&!right)throw Error('Empty pair / 空白半格');
  return {left,right};
}
export function decodePair(value:unknown,paths=pairSources(value)):Sidecar{
  const obj=record(value);
  pairSources(value);
  const slot=(v:unknown,path:string|null)=>{
    if(!path)return null;
    const h=record(v),pos=record(h.placement),trim=record(h.print);
    const n=(v:unknown,lo:number,hi:number,d=0)=>typeof v==='number'&&Number.isFinite(v)?Math.min(hi,Math.max(lo,v)):d;
    return {path,x:n(pos.x,-1,1),y:n(pos.y,-1,1),turns:(Math.round(n(pos.quarterTurns,-100,100))%4+4)%4,
      scale:n(pos.scale,1,4,1),auto:h.autoExposure!==false,ev:n(h.exposureEV,-5,5),
      meter:EXPOSURE_METHODS.find(m=>m===h.meterMethod)??'adaptive',
      decode:decodeSidecar({decode:h.decode}).decode,geometry:encodeGeometry(decodeGeometry(h.geometry)),grade:h.adjustments,
      trim:h.print?{...trim,printBrightnessStops:n(trim.brightnessStops,-3,3)}:undefined,
      printFilm:h.printScope!=='frame',exposureFilm:h.exposureScope==='film'};
  };
  const base=obj.frameMatterSettings?decodeSidecar(obj.frameMatterSettings):newSidecar();
  return decodeSidecar({...encodeSidecar(base),params:{...base.params,autoExposure:false,doubleExposure:undefined,
    filmFrame:'Custom',filmSide:'long',sideLengthMM:24,filmFormatMM:24,
    filmEdge:{...base.params.filmEdge,active:obj.onStrip===true,format:'135_half',pair:true},
    pair:{turned:obj.turned===true,spacing:obj.spacingMM,left:slot(obj.left,paths.left),right:slot(obj.right,paths.right)}}});
}
