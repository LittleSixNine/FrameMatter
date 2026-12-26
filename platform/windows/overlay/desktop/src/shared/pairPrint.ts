import type {FilmParams} from './params';
import {printExposure} from './params';
import type {Trim,Pair} from './effects';
import {PROPHOTO_MID_GREY,SRGB_MID_GREY,ADJUSTMENTS_DEFAULT,layer2Pixel,layer2Uniforms,curveTables,type Adjustments} from './adjustments';
import {host} from '../host/client';

export const trimOf=(p:Trim):Trim=>({printBrightnessStops:p.printBrightnessStops,yFilterShift:p.yFilterShift,mFilterShift:p.mFilterShift,preflashExposure:p.preflashExposure});
export const separate=(p:Pair|null)=>!!(p?.left?.grade||p?.right?.grade);
export const finalGrade=(p:FilmParams,a:Adjustments)=>separate(p.pair)?ADJUSTMENTS_DEFAULT:a;
export function trimEdit(p:FilmParams,key:'left'|'right'|undefined,fn:(t:Trim)=>Trim){
  const pair=p.pair,whole=trimOf(p),picked=key&&pair?.[key];
  if(!pair)return {...p,...fn(whole)};
  const was=picked?.trim??whole,next=trimOf(fn(was));
  const shift=(t:Trim)=>{
    const out={...t};
    for(const k of Object.keys(t) as (keyof Trim)[]){
      const max=k==='preflashExposure'?.03:k==='printBrightnessStops'?3:1;
      out[k]=Math.max(k==='preflashExposure'?0:-max,Math.min(max,t[k]+next[k]-was[k]));
    }
    return out;
  };
  const both={...pair};
  for(const k of ['left','right'] as const){
    const h=pair[k];
    if(!h)continue;
    if(picked)both[k]={...h,trim:k===key?next:h.trim??whole};
    else if(h.trim)both[k]={...h,trim:shift(h.trim)};
  }
  return {...p,...(picked?(picked.printFilm===false?whole:shift(whole)):next),pair:both};
}
export function bounds(pair:Pair,gates?:number[][]){
  if(gates?.length===2){
    return gates.map(g=>{
      const xx=g.filter((_,i)=>i%2===0),yy=g.filter((_,i)=>i%2===1);
      return {x:Math.min(...xx),y:Math.min(...yy),r:Math.max(...xx),b:Math.max(...yy)};
    }).sort((a,b)=>pair.turned?a.y-b.y:a.x-b.x);
  }
  const w=18/(36+pair.spacing);
  return pair.turned?[{x:0,y:0,r:1,b:w},{x:0,y:1-w,r:1,b:1}]:[{x:0,y:0,r:w,b:1},{x:1-w,y:0,r:1,b:1}];
}
// Reprint the cached negative. Always restore the session's shared print before
// yielding it to another edit. Keep the rebate on the shared grade.
export async function finishPair<T extends Uint8Array|Uint16Array>(session:string,p:FilmParams,a:Adjustments,
  dst:T,width:number,height:number,mid:number,render:()=>Promise<T>){
  const pair=p.pair;
  if(!pair)return;
  const grade=separate(pair);
  if(!grade&&!pair.left?.trim&&!pair.right?.trim)return;
  const client=host();
  const gates=p.filmEdge.active&&!p.noFilm?(await client.transport.request('overscan_geometry',{session})).result.gates as number[][]:undefined;
  const boxes=bounds(pair,gates);
  const max=dst.BYTES_PER_ELEMENT===1?255:65535;
  const settings=(v:Adjustments)=>{
    const u=layer2Uniforms(v,mid);
    return {u,t:u.curvesActive?curveTables(v.curves):null};
  };
  const print=(v:Trim)=>({print_exposure:printExposure(v.printBrightnessStops),y_filter_shift:v.yFilterShift,
    m_filter_shift:v.mFilterShift,preflash_exposure:p.printEffects?v.preflashExposure:0});
  const apply=(i:number,s:ReturnType<typeof settings>,x:number,y:number)=>{
    const c=layer2Pixel([dst[i]!/max,dst[i+1]!/max,dst[i+2]!/max],s.u,s.t,x,y);
    for(let k=0;k<3;k++)dst[i+k]=Math.round(c[k]!*max);
  };
  const film=settings(a);
  if(grade)for(let y=0;y<height;y++)for(let x=0;x<width;x++){
    const u=(x+.5)/width,v=(y+.5)/height;
    if(!boxes.some(b=>u>=b.x&&u<b.r&&v>=b.y&&v<b.b))apply((y*width+x)*4,film,u,v);
  }
  for(const [index,key] of (['left','right'] as const).entries()){
    const box=boxes[index]!,h=pair[key];
    const own=h?.grade?settings(h.grade):film;
    let src=dst;
    if(h?.trim&&!p.noFilm&&JSON.stringify(print(h.trim))!==JSON.stringify(print(p))){
      try{
        await client.setParams(session,print(h.trim));
        src=await render();
        if(src.length!==dst.length)throw Error('Half-frame print size changed');
      }finally{await client.setParams(session,print(p))}
    }
    if(src===dst&&!grade)continue;
    for(let y=Math.max(0,Math.ceil(box.y*height-.5));y<Math.min(height,Math.ceil(box.b*height-.5));y++){
      for(let x=Math.max(0,Math.ceil(box.x*width-.5));x<Math.min(width,Math.ceil(box.r*width-.5));x++){
        const i=(y*width+x)*4;
        if(src!==dst)for(let k=0;k<3;k++)dst[i+k]=src[i+k]!;
        if(grade)apply(i,own,(x+.5)/width,(y+.5)/height);
      }
    }
  }
}
export async function pairPreview(sid:string,p:FilmParams,a:Adjustments,tier:'full'|'live',reprint=false,progressId?:string){
  const render=(again:boolean)=>host().render(sid,tier,{progressId,noFilm:p.noFilm,pictureMask:p.filmEdge.active&&!p.noFilm&&!p.pair,reprint:again});
  const frame=await render(reprint);

  await finishPair(sid,p,a,frame.data,frame.width,frame.height,frame.displayLut?PROPHOTO_MID_GREY:SRGB_MID_GREY,async()=>(await render(true)).data);
  return frame;
}
