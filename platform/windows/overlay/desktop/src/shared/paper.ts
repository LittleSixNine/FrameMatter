type Size={width:number,height:number};
export const sheets:Record<string,number[]>={
  'ins-w':[1344,2016,147,208,1058,1403],'ins-2':[1344,1680,160,205,1045,1077],
  'ins-70':[2138,2585,155,163,1831,1881],'120-sg':[2000,2000,318,193,1370,1370]
};
export function paperId(v:unknown){return typeof v==='string'&&Object.hasOwn(sheets,v)?v:''}
export function pageSize(photo:Size,id=''){
  if(!paperId(id))return photo;
  const [w,h]=sheets[id]! as [number,number];
  const k=Math.max(photo.width,photo.height)/Math.max(w,h);
  return {width:Math.max(1,Math.round(w*k)),height:Math.max(1,Math.round(h*k))};
}
export interface Paper extends Size {id:string;pixels:Uint8Array}
export function photoRect(photo:Size,id:string):[number,number,number,number]{
  const [w,h,x,y,a,b]=sheets[id]! as [number,number,number,number,number,number];
  const k=Math.max(a/photo.width,b/photo.height),pw=photo.width*k,ph=photo.height*k;
  return [(x+(a-pw)/2)/w,(y+(b-ph)/2)/h,pw/w,ph/h];
}
const cache=new Map<string,Promise<Paper>>();
export async function loadPaper(id:string){
  if(!paperId(id))return;
  if(!cache.has(id))cache.set(id,(async()=>{
    const r=await fetch('/assets/PaperBorders/'+id+'.rgba.bin');
    if(!r.ok||!r.body)throw Error('Missing paper '+id);
    const pixels=new Uint8Array(await new Response(r.body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer());
    const [width,height]=sheets[id]! as [number,number];
    if(pixels.length!==width*height*4)throw Error('Invalid paper '+id);
    return {width,height,pixels,id};
  })().catch(e=>{cache.delete(id);throw e}));
  return cache.get(id);
}
export function addPaper(p:Paper,u:number,v:number,c:number[]){
  const {width:w,height:h,pixels:t}=p;
  const x=Math.max(0,Math.min(w-1,u*w-.5)),y=Math.max(0,Math.min(h-1,v*h-.5));
  const i=Math.floor(x),j=Math.floor(y),dx=x-i,dy=y-j;
  const line=(r:number,k:number)=>(1-dx)*t[4*(w*r+i)+k]!+dx*t[4*(w*r+Math.min(i+1,w-1))+k]!;
  const channel=(k:number)=>((1-dy)*line(j,k)+dy*line(Math.min(j+1,h-1),k))/255;
  const alpha=1-channel(3);
  for(let k=0;k<3;k++)c[k]=Math.min(1,channel(k)+alpha*c[k]!);
}
