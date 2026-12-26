import {invoke} from '@tauri-apps/api/core';
import type {Settings} from './settings';
import type {FileEntry} from '../platform';

export type Queue={frames:FileEntry[];selection:string|null;picked:string[]};
export type Project=Queue & {title:string;offline:string[];sort?:Settings["stripSort"];filter?:Settings["stripFilter"];processed?:string[]};
export type Recent={group?:boolean;removed?:boolean;cover?:string|null;id:string;title:string;backup:boolean;created?:number;firstCover?:string;edited?:number;count:number;modified:number;error?:string};
export function project<T>(op:string,id='',data:unknown=null){
  return invoke<T>('project',{op,id,data});
}

export function remainingSelection(current:string|null,chosen:string[],removed:string[]){
  const selection=current&&!removed.includes(current)?current:null;
  const picked=chosen.filter(p=>!removed.includes(p));
  if(selection&&!picked.includes(selection))picked.push(selection);
  return {selection,picked};
}

export function resume(doc:Project,first=false){
  const offline=new Set(doc.offline),processed=new Set(doc.processed);
  const online=doc.frames.filter(f=>!offline.has(f.path)&&
    (!doc.filter||doc.filter==='all'||processed.has(f.path)===(doc.filter==='processed')));
  if(doc.sort==='desc'||doc.sort==='asc'){
    const direction=doc.sort==='desc'?-1:1;
    online.sort((a,b)=>direction*a.name.localeCompare(b.name,undefined,{numeric:true}));
  }
  const visible=new Set(online.map(f=>f.path));
  if(first&&online[0])return {selection:online[0].path,picked:[online[0].path]};
  const selection=online.find(f=>f.path===doc.selection)?.path??online[0]?.path??null;
  const picked=selection?(doc.picked.includes(selection)?doc.picked.filter(p=>visible.has(p)):[selection]):[];
  return {selection,picked};
}
