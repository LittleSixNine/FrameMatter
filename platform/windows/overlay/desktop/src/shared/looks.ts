import type {StockCatalog} from './stocks';
import {applyClip,DEFAULT_GROUPS,CLIPBOARD_GROUPS,type ClipboardGroup} from './clipboard';
import {decodeSidecar,newSidecar,type Sidecar} from './sidecar';
import {jsonEqual} from './params';

export type Scope=ClipboardGroup|'secondPhoto'|'postDev'|'effects';
export const standard:Scope[]=['filmAndPaper','filmEffects','printEffects','postDev','effects'];
import {items,type Item} from './fields';
export interface Look {
  items?:Item[]; implicitDiffusion?:boolean;
  id:string; name:string; category:string; star:boolean; groups:Scope[];
  settings:Sidecar; legacy?:boolean;
}
// Renaming or duplicating must not sample the photo currently under the cursor.
export function editedLook(fields:Pick<Look,'id'|'name'|'category'|'items'|'groups'>,old:Look|null,current:Sidecar,resample:boolean):Look{
  const second=fields.items?fields.items.includes('second'):fields.groups.includes('secondPhoto');
  const source=old&&!resample?old.settings:current;
  return {...old,...fields,star:old?.star??false,settings:capture(source,second)};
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
    if(x.items!==undefined&&(!Array.isArray(x.items)||x.items.some((k:Item)=>!items.includes(k))))throw Error('Invalid field list');
    // Older Mac archives used membership in filmEffects as the fallback
    // for two absent flags. Native Windows groups retain their original scope.
    const inherited=!x.groups&&!x.items&&!!x.settings&&
      (x.includedGroups===undefined||Array.isArray(x.includedGroups)&&x.includedGroups.includes('filmEffects'));
    const groups:Scope[]=x.groups??(x.settings||x.includedGroups?[
      ...(x.includedGroups??[...DEFAULT_GROUPS,'postDev']),
      ...(x.includesEffects===true?['effects']:[]),
      ...((x.includesSecondPhoto??inherited)===true?['secondPhoto']:[]),
    ]:standard);
    if(!Array.isArray(groups)||(!groups.length&&!x.items)||groups.some(g=>![...CLIPBOARD_GROUPS,'effects','postDev','secondPhoto'].includes(g)))throw Error('Unknown preset group');
    return {id:x.id,items:x.items,name:x.name,category:typeof x.category==='string'?x.category:'',star:!!(x.star??x.favorite),groups,
      implicitDiffusion:x.implicitDiffusion??(inherited&&x.includesEffects==null),
      legacy:x.legacy??!x.settings,settings:capture(decodeSidecar(x.settings??x),x.items?x.items.includes('second'):groups.includes('secondPhoto'))};
  });
}
export function previewLook(look:Look,target:Sidecar,raw=true,catalog?:StockCatalog):Sidecar{
 const base=newSidecar();
 base.geometry=target.geometry;
 base.params.cropScaleOverride=target.params.cropScaleOverride;
 base.params.blueOverride=target.params.blueOverride;
 base.decode.rawInterpretation=target.decode.rawInterpretation;
 const {cameraSeed,frameSeed,gateSeed,frameNumber}=target.params.filmEdge;
 Object.assign(base.params.filmEdge,{cameraSeed,frameSeed,gateSeed,frameNumber});
 Object.assign(base.params,{grainActive:false,halationActive:false,glareActive:false,pair:target.params.pair});
 return projectLook(look,base,raw,catalog);
}
export function projectLook(look:Look,target:Sidecar,raw=true,catalog?:StockCatalog):Sidecar{
  if(look.items)return applyClip({items:look.items,groups:[],settings:look.settings,sourceName:look.name},target,raw,catalog);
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
  if(has('filmEffects')&&!has('effects')){
    p.filmEdge.independentLetteringHalation=s.filmEdge.independentLetteringHalation;
    p.filmEdge.slitFilmPerforations=s.filmEdge.slitFilmPerforations;
  }
  p.diffusion=look.implicitDiffusion&&has('filmEffects')?s.diffusion:fx.diffusion;p.scratches=fx.scratches;p.paperBorder=p.filmEdge.active?'':t.paperBorder;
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
export function changed(look:Look,target:Sidecar,raw=true,catalog?:StockCatalog){
  const next=projectLook(look,target,raw,catalog);
  const fields=(s:Sidecar)=>{
    const p=s.params,sl=p.placementIsRight?p.sceneLatitudeOther:p.sceneLatitude;
    return [{...p,noFilm:!!p.noFilm,sceneLatitude:null,sceneLatitudeOther:null},sl.highlightPullBack,sl.shadowPullBack,s.decode,s.adjustments];
  };
  return !jsonEqual(fields(next),fields(target));
}

// A preset archive never imports project paths or replaces an existing ID.
export function mergeArchive(current:Look[],data:unknown){
 const doc=data as {version?:number;looks?:unknown};
 if(doc?.version!==1||!Array.isArray(doc.looks)||!doc.looks.length)throw Error('Invalid preset archive');
 const incoming=readLooks(JSON.stringify(doc.looks));
 const result=[...current];
 const key=(x:Look)=>JSON.stringify([x.category.trim().toLowerCase(),x.name.trim().toLowerCase()]);
 const names=new Set(current.map(key));
 for(const x of incoming){
   if(!x.id.trim()||!(x.items??x.groups).length)throw Error('Invalid preset');
   const name=x.name.trim();
   let index=1;
   while(names.has(key(x)))x.name=name+' ('+(++index)+')';
   names.add(key(x));
   result.push({...x,id:crypto.randomUUID(),settings:capture(x.settings)});
 }
 return result;
}
