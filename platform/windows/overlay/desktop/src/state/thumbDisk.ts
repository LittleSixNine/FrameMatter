import {settingsStore} from './settings';
async function checksum(blob:Blob){return Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",await blob.arrayBuffer()))).join(",")}
type Item={hash?:string;key:string;stamp:number;blob:Blob};
let db:Promise<IDBDatabase>|undefined;
let generation=0;
export function cacheGeneration(){return generation}
function database(){
  return db??=new Promise((resolve,reject)=>{
    const r=indexedDB.open('FrameMatter-previews',1);
    r.onupgradeneeded=()=>r.result.createObjectStore('photos',{keyPath:'key'}).createIndex('stamp','stamp');
    r.onsuccess=()=>{
      const storage=r.result;
      storage.onversionchange=()=>{storage.close();db=undefined};
      storage.onclose=()=>{db=undefined};
      resolve(storage);
    };
    r.onerror=()=>{db=undefined;reject(r.error)};
  });
}
function valid(item:Item|undefined):item is Item{
  return !!item && item.blob instanceof Blob && item.blob.size>0 && Number.isFinite(item.stamp);
}
function done(tx:IDBTransaction){
  return new Promise<void>((resolve,reject)=>{
    tx.oncomplete=()=>resolve();
    tx.onabort=()=>reject(tx.error??Error('Cache transaction aborted'));
  });
}
async function discard(storage:IDBDatabase,item:Item){
  const tx=storage.transaction('photos','readwrite');
  const store=tx.objectStore('photos'),r=store.get(item.key);
  // Do not delete a newer record installed while its predecessor was being checked.
  r.onsuccess=()=>{
    const current:Item|undefined=r.result;
    if(current&&current.stamp===item.stamp&&current.hash===item.hash)store.delete(item.key);
  };
  await done(tx);
}
export async function cached(key:string):Promise<string|null>{
  const start=generation;
  if(!key||!settingsStore.getState().diskMB)return null;
  const storage=await database();
  const item=await new Promise<Item|undefined>((resolve,reject)=>{
    const r=storage.transaction('photos').objectStore('photos').get(key);
    r.onsuccess=()=>resolve(r.result);
    r.onerror=()=>reject(r.error);
  });
  if(!item||generation!==start)return null;
  if(!valid(item)||(key.startsWith('card:')&&await checksum(item.blob)!==item.hash)){
    await discard(storage,item);
    return null;
  }
  return start===generation&&settingsStore.getState().diskMB?URL.createObjectURL(item.blob):null;
}
let pending=0;
export async function remember(key:string,blob:Blob,start=generation){
  const cap=settingsStore.getState().diskMB*1024*1024;
  if(start!==generation||!key||!blob.size||blob.size>cap)return;
  const storage=await database();
  const hash=key.startsWith('card:')?await checksum(blob):undefined;
  if(start!==generation||!settingsStore.getState().diskMB)return;
  const tx=storage.transaction('photos','readwrite');
  tx.objectStore('photos').put({hash,key,stamp:Date.now(),blob});
  await done(tx);
  if(start===generation&&++pending%32===1)await trimCache();
}
export async function trimCache(clear=false){
  const cap=settingsStore.getState().diskMB*1024*1024;
  if(clear||!cap){generation++;pending=0}
  const storage=await database();
  const tx=storage.transaction('photos','readwrite');
  let bytes=0;
  const store=tx.objectStore('photos');
  if(clear||!cap)store.clear();
  else{
    const cursor=store.index('stamp').openCursor(null,'prev');
    cursor.onsuccess=()=>{
      const c=cursor.result;
      if(!c)return;
      const item:Item=c.value;
      if(!valid(item)||bytes+item.blob.size>cap)c.delete();else bytes+=item.blob.size;
      c.continue();
    };
  }
  await done(tx);
  return bytes;
}
