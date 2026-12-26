import {it,expect} from 'vitest';
import {items,fields,defaults} from './fields';
import {applyClip} from './clipboard';
import {newSidecar} from './sidecar';
import {projectLook,previewLook,readLooks,type Look} from './looks';
it('tracks the two independent defaults',()=>{
 expect([items.length,defaults('preset').length,defaults('sync').length]).toEqual([61,34,57]);
});
for(const item of items)it('transfers only '+item,()=>{
 const settings=structuredClone(newSidecar()),target=structuredClone(newSidecar());
 const path=fields[item].paths[0]!.split('.');
 const key=path.pop()!;
 const parent=(sc:unknown)=>path.reduce((a,k)=>(a[k]??={}) as Record<string,unknown>,sc as Record<string,unknown>);
 if(item==='placement')settings.params.sceneLatitude.highlightPullBack=1;
 else parent(settings)[key]=item==='edge'?true:item==='paperBorder'?'ins-w':'sentinel';
 const next=applyClip({groups:[],items:[item],settings,sourceName:'test'},target,true);
 if(item==='placement')expect(next.placementNeedsFit).toBe(true);
 else expect(parent(next)[key]).toEqual(parent(settings)[key]);
 expect(next.geometry).toEqual(target.geometry);
 expect(next.params.filmEdge.frameSeed).toBe(target.params.filmEdge.frameSeed);
});
it('keeps unselected edge independent of preview and preserves empty scope',()=>{
 const settings=structuredClone(newSidecar()),target=structuredClone(newSidecar());
 target.params.filmEdge.active=true;
 const look:Look={id:'a',name:'a',category:'',star:false,settings,groups:[],items:['film']};
 expect(previewLook(look,target).params.filmEdge.active).toBe(false);
 expect(projectLook(look,target).params.filmEdge.active).toBe(true);
 expect(readLooks(JSON.stringify([{...look,items:[]}]))[0]?.items).toEqual([]);
});

it('checks all listed subfields, including optional values, against unselected sentinels',()=>{
 const assign=(sc:unknown,path:string,value:unknown)=>{
  const parts=path.split('.'),key=parts.pop()!;
  const parent=parts.reduce((v,k)=>(v[k]??={}) as Record<string,unknown>,sc as Record<string,unknown>);
  parent[key]=value;
 };
 const src=structuredClone(newSidecar()),target=structuredClone(newSidecar());
 for(const k of items)if(k!=='placement')for(const path of fields[k].paths){
   assign(src,path,'source:'+path);assign(target,path,'target:'+path);
 }
 for(const k of items)if(k!=='placement'){
   const expected=structuredClone(target);
   for(const path of fields[k].paths)assign(expected,path,'source:'+path);
   if(k==='edge')expected.params.paperBorder='';
   if(k==='paperBorder')expected.params.filmEdge.active=false;
   if(k==='film'||k==='paper')expected.params.noFilm=false;
   const copy=structuredClone(target);
   const next=applyClip({groups:[],items:[k],settings:src,sourceName:'all'},copy,true);
   expect(copy,k).toEqual(target);expect(next,k).toEqual(expected);
 }
});
it('edge wins independent of the selected order, RAW controls skip raster files',()=>{
 const settings=newSidecar(),target=newSidecar();
 settings.params.filmEdge.active=true;settings.params.paperBorder='ins-w';
 settings.decode.lensCorrection=true;
 for(const list of [['edge','paperBorder'],['paperBorder','edge']] as const){
  const next=applyClip({groups:[],items:[...list,'lensCorrection'],settings,sourceName:'edge'},target,false);
  expect(next.params.paperBorder).toBe('');
  expect(next.params.filmEdge.active).toBe(true);
  expect(next.decode).toEqual(target.decode);
 }
});
