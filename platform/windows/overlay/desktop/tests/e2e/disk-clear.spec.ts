import {test,expect} from '@playwright/test';

test('clearing disk previews fences pending writes and malformed records',async({page})=>{
 await page.goto('/');
 const result=await page.evaluate(async()=>{
  const path='/src/state/thumbDisk.ts';
  const disk=await import(path);
  await disk.trimCache(true);
  let release!:()=>void;
  const ready=new Promise<void>(r=>{release=r});
  class Delayed extends Blob{
   override async arrayBuffer(){await ready;return super.arrayBuffer()}
  }
  const pending=disk.remember('card:before',new Delayed(['old']));
  await disk.trimCache(true);
  release();await pending;
  const residual=await disk.trimCache();
  const db=await new Promise<IDBDatabase>((ok,bad)=>{
   const req=indexedDB.open('FrameMatter-previews',1);
   req.onsuccess=()=>ok(req.result);req.onerror=()=>bad(req.error);
  });
  const tx=db.transaction('photos','readwrite');
  tx.objectStore('photos').put({key:'card:damaged',stamp:1,blob:new Blob(['bad']),hash:'broken'});
  tx.objectStore('photos').put({key:'photo:bad',stamp:2,blob:null});
  await new Promise<void>((ok,bad)=>{tx.oncomplete=()=>ok();tx.onabort=()=>bad(tx.error)});
  const damaged=await disk.cached('card:damaged');
  await disk.remember('card:new',new Blob(['new']));
  const hit=await disk.cached('card:new');
  const bytes=await disk.trimCache();
  if(hit)URL.revokeObjectURL(hit);
  db.close();await disk.trimCache(true);
  return {residual,damaged,bytes,hit:!!hit};
 });
 expect(result).toEqual({residual:0,damaged:null,bytes:3,hit:true});
});
