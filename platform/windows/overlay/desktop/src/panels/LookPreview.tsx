import {printGeometry} from '@shared/effects';
import {useEffect,useRef,useState} from 'react';
import {fullDelta,type FeatureGate} from '@shared/params';
import {pairPreview,finalGrade} from '@shared/pairPrint';
import {sourceRequest} from '@shared/effects';
import {pageSize,loadPaper} from '@shared/paper';
import {toDisplay} from '../state/frames';
import {PROPHOTO_MID_GREY,SRGB_MID_GREY} from '@shared/adjustments';
import {outputSize} from '@shared/geometry';
import type {Sidecar} from '@shared/sidecar';
import {host} from '../host/client';
import {filePixels} from '../export/exporter';
import {tz} from '../i18n';

// Limit GPU work to one additional session. Never change the editor session.
let queue=Promise.resolve();
const cache=new Map<string,string>();
export async function previewPixels(path:string,sc:Sidecar,gate:FeatureGate){
  const client=host();
  const params={...fullDelta(sc.params,gate),preview_long_edge:800};
  const {actual,decode}=sourceRequest(path,sc);
  const {session}=await client.open(actual,params,decode);
  try {
    if(sc.placementNeedsFit&&gate.sceneLatitude){
      const sl=sc.params.placementIsRight?sc.params.sceneLatitudeOther:sc.params.sceneLatitude;
      const response=await client.sceneLatitude(session,{highlight_pull_back:sl.highlightPullBack,shadow_pull_back:sl.shadowPullBack});
      const fit=response.fit as {params_delta?:Parameters<typeof client.setParams>[1]};
      if(fit?.params_delta)await client.setParams(session,fit.params_delta);
    }
    const image=await pairPreview(session,sc.params,sc.adjustments,'live');
    const size=pageSize(outputSize(printGeometry(sc),image),sc.params.paperBorder);
    const scale=300/Math.max(size.width,size.height);
    const out={width:Math.max(1,Math.round(size.width*scale)),height:Math.max(1,Math.round(size.height*scale))};
    const px=filePixels(Uint16Array.from(image.data,n=>257*n),image,printGeometry(sc),finalGrade(sc.params,sc.adjustments),out,image.displayLut?PROPHOTO_MID_GREY:SRGB_MID_GREY,await loadPaper(sc.params.paperBorder));
    return {...out,data:new Uint8ClampedArray(toDisplay(Uint8Array.from(px,n=>Math.round(n/257)),image.displayLut))};
  }finally{await client.close(session)}
}
export function LookPreview({path,sc,gate,session}:{path:string;sc:Sidecar;gate:FeatureGate;session:string}){
  const el=useRef<HTMLDivElement>(null);
  const key=JSON.stringify([session,path,sc.params,sc.decode,sc.adjustments,sc.geometry,sc.placementNeedsFit]);
  const [result,setResult]=useState({key:'',url:''});
  useEffect(()=>{
    let cancelled=false;
    const observer=new IntersectionObserver(([entry])=>{
      if(!entry?.isIntersecting)return;
      observer.disconnect();
      queue=queue.then(async()=>{
        if(cancelled)return;
        let url=cache.get(key);
        if(!url){
          const image=await previewPixels(path,sc,gate);
          const canvas=document.createElement('canvas');
          canvas.width=image.width;canvas.height=image.height;
          canvas.getContext('2d')!.putImageData(new ImageData(image.data,image.width,image.height),0,0);
          url=canvas.toDataURL('image/jpeg',0.91);
          if(cache.size>=64)cache.delete(cache.keys().next().value!);
          cache.set(key,url);
        }
        if(!cancelled)setResult({key,url});
      }).catch(()=>{if(!cancelled)setResult({key,url:''})});
    },{rootMargin:'100px'});
    observer.observe(el.current!);
    return ()=>{cancelled=true;observer.disconnect()};
  },[key,path,gate,sc]);
  return <div className="look-image" ref={el}>{result.key!==key?'…':result.url?<img alt="" src={result.url}/>:tz('Preview unavailable','预览暂不可用')}</div>;
}
