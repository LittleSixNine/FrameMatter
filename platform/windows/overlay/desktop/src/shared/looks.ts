import {applyClip,DEFAULT_GROUPS,CLIPBOARD_GROUPS,type ClipboardGroup} from './clipboard';
import {decodeSidecar,newSidecar,type Sidecar} from './sidecar';
import {jsonEqual} from './params';

export type Scope=ClipboardGroup|'secondPhoto'|'postDev'|'effects';
export const standard:Scope[]=['filmAndPaper','filmEffects','printEffects','postDev','effects'];
export interface Look {
  id:string; name:string; category:string; star:boolean; groups:Scope[];
  settings:Sidecar; legacy?:boolean;
}
export function capture(sc:Sidecar,includeSecond=false):Sidecar {
  const {params,adjustments,decode}=sc;
  const clean=newSidecar();
  return {...clean,params:{...params,pair:null,doubleExposure:includeSecond?params.doubleExposure:clean.params.doubleExposure,filmEdge:{...params.filmEdge,
    gateCrop:undefined,frameNumber:0,frameSeed:1,cameraSeed:1,seeded:false,framing:'',pair:false,edgeText:''}},
    adjustments,decode};
}
export function readLooks(text:string):Look[]{
  const list=JSON.parse(text);
  if(!Array.isArray(list))throw Error('Invalid preset library');
  const ids=new Set<string>();
  return list.map(x=>{
    if(!x||typeof x.id!=='string'||ids.has(x.id)||typeof x.name!=='string'||!x.name.trim()||
        !(x.settings??x).params?.filmStock)throw Error('Invalid preset');
    ids.add(x.id);
    const groups:Scope[]=x.groups??(x.settings||x.includedGroups?[
      ...(x.includedGroups??[...DEFAULT_GROUPS,'postDev']),
      ...(x.includesEffects===true?['effects']:[]),
      ...(x.includesSecondPhoto===true?['secondPhoto']:[]),
    ]:standard);
    if(!Array.isArray(groups)||!groups.length||groups.some(g=>![...CLIPBOARD_GROUPS,'effects','postDev','secondPhoto'].includes(g)))throw Error('Unknown preset group');
    return {id:x.id,name:x.name,category:typeof x.category==='string'?x.category:'',star:!!(x.star??x.favorite),groups,
      legacy:x.legacy??!x.settings,settings:capture(decodeSidecar(x.settings??x),groups.includes('secondPhoto'))};
  });
}
export function projectLook(look:Look,target:Sidecar):Sidecar{
  const has=(group:Scope)=>look.groups.includes(group);
  const groups=DEFAULT_GROUPS.filter(has);
  const out=applyClip({groups,settings:look.settings,sourceName:look.name},target);
  const s=look.settings.params, t=target.params;
  const p={...out.params};
  if(has('filmAndPaper'))p.noFilm=false;
  // These fields travelled inside the broad r07 clipboard groups. New
  // presets have a separate effects switch; frame identity always stays local.
  const fx=has('effects')?s:t;
  const {frameNumber,frameSeed,cameraSeed,gateSeed,gateSampleDivisor,rollOffset,seeded,edgeText,framing,pair}=t.filmEdge;
  p.filmEdge={...fx.filmEdge,gateCrop:t.filmEdge.gateCrop,frameNumber,frameSeed,cameraSeed,gateSeed,gateSampleDivisor,rollOffset,seeded,edgeText,framing,pair};
  p.diffusion=fx.diffusion;p.scratches=fx.scratches;p.paperBorder=t.paperBorder;
  p.doubleExposure=has('secondPhoto')?s.doubleExposure:t.doubleExposure;p.pair=t.pair;
  p.dateBack=look.legacy?s.dateBack:t.dateBack;
  p.contrastMask=look.legacy?s.contrastMask:t.contrastMask;
  p.leaksEnabled=fx.leaksEnabled;p.wideEnabled=fx.wideEnabled;p.ageEnabled=fx.ageEnabled;p.ageFlip=fx.ageFlip;p.ageBorder=fx.ageBorder;p.ageRotation=fx.ageRotation;p.wide=fx.wide;p.ageAmount=fx.ageAmount;p.ageIndex=fx.ageIndex;p.leakAmount=fx.leakAmount;p.leakIndex=fx.leakIndex;
  if(has('scenePlacement')){
    const sl=s.placementIsRight?s.sceneLatitudeOther:s.sceneLatitude;
    const key=t.placementIsRight?'sceneLatitudeOther':'sceneLatitude';
    p.sceneLatitude=t.sceneLatitude;
    p[key]={...t[key],highlightPullBack:sl.highlightPullBack,shadowPullBack:sl.shadowPullBack,active:false};
    out.placementNeedsFit=!!(sl.highlightPullBack||sl.shadowPullBack);
  }
  return {...out,params:p,adjustments:has('postDev')?look.settings.adjustments:target.adjustments};
}
export function changed(look:Look,target:Sidecar){
  const next=projectLook(look,target);
  const fields=(s:Sidecar)=>{
    const p=s.params,sl=p.placementIsRight?p.sceneLatitudeOther:p.sceneLatitude;
    return [{...p,noFilm:!!p.noFilm,sceneLatitude:null,sceneLatitudeOther:null},sl.highlightPullBack,sl.shadowPullBack,s.decode,s.adjustments];
  };
  return !jsonEqual(fields(next),fields(target));
}
