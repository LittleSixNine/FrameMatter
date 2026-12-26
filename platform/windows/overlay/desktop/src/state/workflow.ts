import {normalizeKeys} from '@shared/shortcuts';
import {items} from '@shared/fields';
import {component} from '../export/recipes';
import {SETTINGS_DEFAULT as defaults,type Settings} from './settings';
const allowed=['hud','exposureHUD','simulate','preset','film','paper','presetItems','syncItems','first','selectNew','recursive','warnDuplicate',
 'importBlue','importMapCrop','autoSave','keepZoom','keepCenter','reverseWheel','largePreviews','confirmRemoval','exif','date','author','gps','stopOnError','newFolder','keys'] as const;
export function validFolder(value:string){
 return value.length>0&&component(value)===value&&new TextEncoder().encode(value).length<=255;
}
export function portable(s:Settings){
 return {version:1,values:Object.fromEntries(allowed.map(k=>[k,s[k]]))};
}
export function validatePrefs(input:unknown){
 const doc=input as ReturnType<typeof portable>;
 if(doc?.version!==1||!doc.values||Array.isArray(doc.values)||typeof doc.values!=='object'||!Object.keys(doc.values).length)throw Error('Invalid preferences');
 const out:Partial<Settings>={};
 for(const [key,value] of Object.entries(doc.values)){
   const k=allowed.find(x=>x===key);
   if(k==='importBlue'||k==='importMapCrop'){
     if(value!==null&&typeof value!=='boolean')throw Error('Invalid preference '+key);
     out[k]=value;continue;
   }
   if(!k||value==null||typeof defaults[k]!==typeof value)throw Error('Invalid preference '+key);
   if(k==='autoSave'&&![0,5,15,30].includes(Number(value)))throw Error('Invalid interval');
   if(k==='newFolder'&&!validFolder(String(value)))throw Error('Invalid folder');
   if(k==='keys'){out.keys=normalizeKeys(value);continue}
   if(k==='presetItems'||k==='syncItems'){
     if(!Array.isArray(value)||new Set(value).size!==value.length||value.some(x=>!items.includes(x)))throw Error('Invalid fields');
   }
   Object.assign(out,{[k]:value});
 }
 return out;
}
