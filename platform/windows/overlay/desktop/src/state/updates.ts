import {create} from 'zustand';
import {settingsStore as prefs} from './settings';
import {platform} from '../platform';
export function newerWindows(releases:{tag_name:string;draft?:boolean;prerelease?:boolean;assets?:{name:string}[]}[],current:string){
  const parts=(v:string)=>v.split('.').map(Number);
  const compare=(a:string,b:string)=>{const left=parts(a),right=parts(b);for(let i=0;i<3;i++){const d=(left[i]??0)-(right[i]??0);if(d)return d}return 0};
  return releases.flatMap(r=>{
    const version=/^windows-v(\d+\.\d+(?:\.\d+)?)$/i.exec(r.tag_name)?.[1];
    return version&&!r.draft&&!r.prerelease&&compare(version,current)>0?[version]:[];
  }).sort((a,b)=>compare(b,a))[0];
}

type Release={tag_name:string;draft?:boolean;prerelease?:boolean;body?:string;assets?:{name:string;browser_download_url?:string}[]};
type Offer={version:string;body:string;setup?:string;zip?:string;installed:string};
const base='https://github.com/LittleSixNine/FrameMatter/releases/';
export const releasePage=(version:string)=>base+'tag/windows-v'+version;
export function pick(list:Release[],installed:string):Offer|undefined{
 if(!Array.isArray(list)||!list.length)throw Error('Invalid releases');
 const releases=list.filter(x=>x&&typeof x.tag_name==='string'&&!x.draft&&!x.prerelease&&/^windows-v\d+\.\d+(?:\.\d+)?$/.test(x.tag_name));
 if(!releases.length)throw Error('No Windows releases');
 const version=newerWindows(releases,installed);
 if(!version)return;
 const r=releases.find(x=>x.tag_name==='windows-v'+version)!;
 function asset(suffix:string){
   const name='FrameMatter-Windows-'+version+'-x64'+suffix;
   const url=base+'download/'+r.tag_name+'/'+name;
   return r.assets?.some(x=>x.name===name&&x.browser_download_url===url)?url:undefined;
 }
 return {installed,version,body:typeof r.body==='string'?r.body.slice(0,4000):'',setup:asset('-Setup.exe'),zip:asset('.zip')};
}
export const useUpdate=create<{offer?:Offer;busy:boolean;status:''|'error'|'current'}>(()=>({busy:false,status:''}));
let launched=false,pending:Promise<void>|undefined,manual=false;
const key='windows.offer.v1';
export function checkUpdate(auto=false){
 if(auto){
   if(launched)return;
   launched=true;
   if(!prefs.getState().automatic)return;
 }
 manual ||= !auto;
 if(pending)return pending;
 useUpdate.setState({busy:true,status:''});
 pending=(async()=>{
  try{
   const installed=(await platform().appPaths()).version;
   try{
    const raw=JSON.parse(localStorage.getItem(key)??'null') as Offer|null;
    if(!useUpdate.getState().offer&&raw?.installed===installed&&typeof raw.body==='string'&&/^\d+\.\d+(?:\.\d+)?$/.test(raw.version))
     useUpdate.setState({offer:{installed,version:raw.version,body:raw.body.slice(0,4000)}});
   }catch{/* no trusted cached offer */}
   const res=await fetch('https://api.github.com/repos/LittleSixNine/FrameMatter/releases?per_page=100',{credentials:'omit',signal:AbortSignal.timeout(5000)});
   if(!res.ok)throw Error('Unavailable');
   const offer=pick(await res.json(),installed);
   useUpdate.setState({offer,status:offer?'':'current'});
   prefs.getState().set('lastChecked',Date.now());
   try{localStorage.setItem(key,JSON.stringify(offer??null))}catch{/* session only */}
  }catch{if(manual)useUpdate.setState({status:'error'})}
  finally{manual=false;pending=undefined;useUpdate.setState({busy:false})}
 })();
 return pending;
}
