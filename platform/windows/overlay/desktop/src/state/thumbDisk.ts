import {settingsStore} from './settings';
type Item={key:string;stamp:number;blob:Blob};
let db:Promise<IDBDatabase>|undefined;
function database(){
  return db??=new Promise((resolve,reject)=>{
    const r=indexedDB.open('FrameMatter-previews',1);
    r.onupgradeneeded=()=>r.result.createObjectStore('photos',{keyPath:'key'}).createIndex('stamp','stamp');
    r.onsuccess=()=>resolve(r.result);
    r.onerror=()=>reject(r.error);
  });
}
export async function cached(key:string):Promise<string|null>{
  if(!key||!settingsStore.getState().diskMB)return null;
  const storage=await database();
  return new Promise(resolve=>{
    const r=storage.transaction('photos').objectStore('photos').get(key);
    r.onsuccess=()=>resolve(r.result?URL.createObjectURL(r.result.blob):null);
    r.onerror=()=>resolve(null);
  });
}
let pending=0;
export async function remember(key:string,blob:Blob){
  if(!key||!settingsStore.getState().diskMB)return;
  const storage=await database();
  const store=storage.transaction('photos','readwrite').objectStore('photos');
  store.put({key,stamp:Date.now(),blob});
  if(++pending%32===1)await trimCache();
}
export async function trimCache(clear=false){
  const storage=await database();
  const cap=settingsStore.getState().diskMB*1024*1024;
  return new Promise<number>((resolve,reject)=>{
    const tx=storage.transaction('photos','readwrite');
    let bytes=0;
    tx.oncomplete=()=>resolve(bytes);
    tx.onabort=()=>reject(tx.error);
    const store=tx.objectStore('photos');
    if(clear){store.clear();return}
    const cursor=store.index('stamp').openCursor(null,'prev');
    cursor.onsuccess=()=>{
      const c=cursor.result;
      if(!c)return;
      const size=(c.value as Item).blob.size;
      if(bytes+size>cap)c.delete();else bytes+=size;
      c.continue();
    };
  });
}
