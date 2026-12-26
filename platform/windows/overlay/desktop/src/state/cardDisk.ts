// Separate from the filmstrip. One IndexedDB record per lossless PNG.
// Cursor order and sizes are in a lightweight index, never scan image data.
import {invoke} from '@tauri-apps/api/core';
import {inTauri} from '../host/transport';
import {settingsStore} from './settings';
import {clearCards} from './cardCache';

export function limitGB(n:number){
  return Number.isInteger(n)&&n>=1&&n<=10?n:2;
}
export function cardBudget(limit:number,free:number|null,used:number){
  const cap=limitGB(limit)*1e9;
  return free===null||!Number.isFinite(free)?cap:Math.min(cap,Math.floor((Math.max(0,free)+used)/10));
}
type Info={key:string;bytes:number;stamp:number};
type RecordData={image:Blob;hash:string};
const stores=['meta','pixels'];
let db:Promise<IDBDatabase>|undefined;
let generation=0;
let capacity=0,next=0,configured=0;
let work:Promise<unknown>=Promise.resolve();
export const diskEpoch=()=>generation;
function serialize<T>(fn:()=>Promise<T>){
  const task=work.then(fn,fn);
  work=task.catch(()=>{});
  return task;
}
function database(){
  if(!db)db=new Promise<IDBDatabase>((resolve,reject)=>{
    const r=indexedDB.open('FrameMatter-preset-cards',1);
    r.onupgradeneeded=()=>{
      r.result.createObjectStore('meta',{keyPath:'key'}).createIndex('stamp','stamp');
      r.result.createObjectStore('pixels');
    };
    r.onsuccess=()=>{
      const d=r.result;
      d.onversionchange=()=>{d.close();db=undefined};
      d.onclose=()=>{db=undefined};
      resolve(d);
    };
    r.onerror=()=>{db=undefined;reject(r.error)};
  });
  return db;
}
function done(t:IDBTransaction){
  return new Promise<void>((ok,fail)=>{
    t.oncomplete=()=>ok();
    t.onabort=()=>fail(t.error??Error('Preview cache unavailable'));
  });
}
async function checksum(b:Blob){
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',await b.arrayBuffer()))).join(',');
}
async function available(){
  if(!inTauri())return null;
  try{return await invoke<number|null>('preset_disk_free')}catch{return null}
}
// Keep the configured preference, even while temporary pressure shrinks the
// budget. Include bytes we can reclaim, as in Build 6 PresetCardDisk.
async function maintain(force=false,put?:{key:string;data:RecordData;epoch:number}){
  const d=await database();
  const pref=limitGB(settingsStore.getState().cardGB);
  const check=force||configured!==pref||Date.now()>=next;
  const free=check?await available():null;
  if(put&&put.epoch!==generation)return {used:0,capacity};
  const tx=d.transaction(stores,'readwrite');
  const index=tx.objectStore('meta'),pixels=tx.objectStore('pixels');
  const finished=done(tx);
  let used=0;
  // The total and the blobs commit together. No full metadata scan on
  // each card write. The total has no stamp so it is never a victim.
  const total=index.get('total');
  const old=put?index.get(put.key):undefined;
  const apply=(initial:number)=>{
    used=initial;
    if(check){
      configured=pref;
      capacity=cardBudget(pref,free,used);
      next=Date.now()+30000;
    }
    const saving=put&&put.epoch===generation&&put.data.image.size<=capacity;
    if(saving){
      const previous:Info|undefined=old?.result;
      if(previous&&Number.isSafeInteger(previous.bytes))used=Math.max(0,used-previous.bytes);
      index.delete(put.key);
      used+=put.data.image.size;
    }
    const commit=()=>{
      if(saving){
        pixels.put(put.data,put.key);
        index.put({key:put.key,bytes:put.data.image.size,stamp:Date.now()});
      }
      index.put({key:'total',bytes:used});
    };
    if(used<=capacity){commit();return}
    const cursor=index.index('stamp').openCursor();
    cursor.onsuccess=()=>{
      const row=cursor.result;
      if(!row||used<=capacity){commit();return}
      const item:Info=row.value;
      if(Number.isSafeInteger(item.bytes)&&item.bytes>0)used=Math.max(0,used-item.bytes);
      row.delete();pixels.delete(item.key);
      row.continue();
    };
  };
  (old??total).onsuccess=()=>{
    const bytes=total.result?.bytes;
    if(Number.isSafeInteger(bytes)&&bytes>=0){apply(bytes);return}
    // First access, or a profile made before accounting was introduced.
    const rows=index.index('stamp').getAll();
    rows.onsuccess=()=>apply(rows.result.reduce((sum:number,r:Info)=>
      sum+(Number.isSafeInteger(r.bytes)&&r.bytes>0?r.bytes:0),0));
  };
  await finished;
  return {used,capacity};
}
export const cardUsage=()=>serialize(()=>maintain(true));
export function emptyCardDisk(){
  ++generation;clearCards();
  return serialize(async()=>{
    const d=await database();
    const tx=d.transaction(stores,'readwrite');
    for(const name of stores)tx.objectStore(name).clear();
    await done(tx);
    return maintain(true);
  });
}
export async function storeCard(key:string,image:Blob,epoch=generation){
  if(!key.startsWith('card:')||!image.size||epoch!==generation)return;
  const hash=await checksum(image);
  if(epoch===generation)await serialize(()=>maintain(false,{key,data:{image,hash},epoch}));
}
export async function loadCard(key:string){
  if(!key.startsWith('card:'))return;
  const epoch=generation,d=await database();
  if(Date.now()>=next)void serialize(async()=>{if(Date.now()>=next)await maintain()}).catch(()=>{});
  const tx=d.transaction(stores);
  const record=tx.objectStore('pixels').get(key),meta=tx.objectStore('meta').get(key);
  await done(tx);
  const data:RecordData|undefined=record.result;
  const item:Info|undefined=meta.result;
  if(epoch!==generation||!data||!item||!(data.image instanceof Blob)||!item.bytes||
     data.image.size!==item.bytes||data.hash!==await checksum(data.image)||epoch!==generation)return;
  // Never bring back an evicted card or touch new pixels for an old lookup.
  void serialize(async()=>{
    if(epoch!==generation)return;
    const t=d.transaction('meta','readwrite'),s=t.objectStore('meta'),r=s.get(key);
    r.onsuccess=()=>{if(r.result?.stamp===item.stamp)s.put({...item,stamp:Date.now()})};
    await done(t);
  }).catch(()=>{});
  return data.image;
}
