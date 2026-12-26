// The disk cache outlives a project. The in-memory cards do not.
export const cards=new Map<string,string>();
export let cardEpoch=0;
let bytes=0;
export function clearCards(){cardEpoch++;cards.clear();bytes=0}
export function put(key:string,url:string){
 const old=cards.get(key);
 if(old)bytes-=old.length*2;
 cards.delete(key);cards.set(key,url);bytes+=url.length*2;
 while(bytes>128*1024*1024&&cards.size){
   const first=cards.keys().next().value!;
   bytes-=cards.get(first)!.length*2;cards.delete(first);
 }
}
