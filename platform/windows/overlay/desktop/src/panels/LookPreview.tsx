import {printGeometry} from '@shared/effects';
import {useEffect,useRef,useState} from 'react';
import {fullDelta,type FeatureGate} from '@shared/params';
import {pairPreview,finalGrade} from '@shared/pairPrint';
import {sourceRequest} from '@shared/effects';
import {pageSize,loadPaper} from '@shared/paper';
import {toDisplay} from '../state/frames';
import {PROPHOTO_MID_GREY,SRGB_MID_GREY} from '@shared/adjustments';
import {outputSize} from '@shared/geometry';
import {effective,type Sidecar} from '@shared/sidecar';
import {host} from '../host/client';
import {useSession} from '../state/session';
import {filePixels} from '../export/exporter';
import {tz} from '../i18n';

// The foreground canvas owns the render queue. File identity, RAM and
// persistent lookups can run during decode. Only GPU work is serialised.
let queue=Promise.resolve();
import {invoke} from '@tauri-apps/api/core';
import {inTauri} from '../host/transport';
import {loadCard,storeCard,diskEpoch} from '../state/cardDisk';
import {cards as cache,cardEpoch,put} from '../state/cardCache';
import {previewLook,type Look} from '@shared/looks';
import {isRawPath} from '@shared/whiteBalance';
import {sessionStore,nextCardInput} from '../state/session';
export {clearCards} from '../state/cardCache';
const sleep=(ms:number)=>new Promise<void>(done=>setTimeout(done,ms));
// Share only an in-flight fingerprint read across visible cards. A later
// request must check the file again even when the path is unchanged.
const pendingStamps=new Map<string,Promise<unknown>>();
function cardStamp(image:string){
  const pending=pendingStamps.get(image);
  if(pending)return pending;
  const read=invoke('preview_identity',{image}).finally(()=>pendingStamps.delete(image));
  pendingStamps.set(image,read);
  return read;
}
async function stableKey(path:string,sc:Sidecar,scope?:string,build='',version='win-b6-card-v3'){
 if(!inTauri()||sc.params.pair)return '';
 const paths=[path];
 if(sc.params.doubleExposure.active)paths.push(sc.params.doubleExposure.path);
 const stamps=await Promise.all(paths.map(cardStamp));
 const data=JSON.stringify([version,build,scope,stamps,effective(sc.params),sourceRequest(path,sc),sc.adjustments,sc.geometry,sc.placementNeedsFit],(_,v)=>v&&typeof v==='object'&&!Array.isArray(v)
   ?Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])):v);
 const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(data));
 return 'card:'+Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,'0')).join('');
}
async function fromDisk(key:string){
  const blob=await loadCard(key);
  if(!blob)return '';
  // Keep the original PNG. No canvas conversion or lossy re-encoding on hits.
  const reader=new FileReader();
  const url=await new Promise<string>((ok,fail)=>{
    reader.onload=()=>ok(String(reader.result));reader.onerror=()=>fail(reader.error);
    reader.readAsDataURL(blob);
  });
  const img=new Image();img.src=url;await img.decode();
  return img.width&&img.width<=360&&img.height<=270?url:'';
}
export function expandPixels(src:Uint8Array){
  const out=new Uint16Array(src.length);
  for(let i=0;i<src.length;i++)out[i]=257*src[i]!;
  return out;
}
export function contractPixels(src:Uint16Array){
  const out=new Uint8Array(src.length);
  for(let i=0;i<src.length;i++)out[i]=Math.round(src[i]!/257);
  return out;
}
type Anchor={session?:string};
export async function previewPixels(path:string,sc:Sidecar,gate:FeatureGate,discard?:()=>boolean,anchor?:Anchor){
  function guard(){if(discard?.())throw Error('Card no longer visible')}
  guard();
  const client=host();
  const params={...fullDelta(effective(sc.params),gate),preview_long_edge:800};
  const {actual,decode}=sourceRequest(path,sc);
  const {session}=await client.open(actual,params,decode,anchor?'idle':'visible');
  try {
    guard();
    if(sc.params.simulateCapture&&sc.placementNeedsFit&&gate.sceneLatitude){
      const sl=sc.params.placementIsRight?sc.params.sceneLatitudeOther:sc.params.sceneLatitude;
      const response=await client.sceneLatitude(session,{highlight_pull_back:sl.highlightPullBack,shadow_pull_back:sl.shadowPullBack});
      const fit=response.fit as {params_delta?:Parameters<typeof client.setParams>[1]};
      if(fit?.params_delta)await client.setParams(session,fit.params_delta);
    }
    guard();
    const image=await pairPreview(session,sc.params,sc.adjustments,'live');
    guard();
    const size=pageSize(outputSize(printGeometry(sc),image),sc.params.paperBorder);
    const scale=Math.min(360/size.width,270/size.height);
    const out={width:Math.max(1,Math.round(size.width*scale)),height:Math.max(1,Math.round(size.height*scale))};
    const px=filePixels(expandPixels(image.data),image,printGeometry(sc),finalGrade(sc.params,sc.adjustments),out,image.displayLut?PROPHOTO_MID_GREY:SRGB_MID_GREY,await loadPaper(sc.params.paperBorder));
    return {...out,data:new Uint8ClampedArray(toDisplay(contractPixels(px),image.displayLut))};
  }finally{
    if(anchor&&!anchor.session)anchor.session=session;
    else if(anchor)await client.close(session);
    else {
      // The RGBA result above is already owned by the webview. Queue the
      // close before the next card, but don't hold the image for its ack:
      // the main view's original comparison may be ahead of it in the FIFO.
      void client.close(session).catch(()=>{});
    }
  }
}
type Card={path:string;sc:Sidecar;gate:FeatureGate;scope?:string;build:string;look?:Look};
type Job=Card&{current:()=>boolean};
const visible=new Set<Job>();
let waiting=0,revision=0;
let idle:ReturnType<typeof setTimeout>|undefined;
const state=()=>sessionStore.getState();
function foregroundBusy(){
  const s=state();
  return !s.engineSession||s.sourceError||s.developing||s.redecoding||s.batchExporting||
    s.printActivity||s.exportOpen||s.settingsOpen||s.tool==='crop'||s.showingOriginal||s.comparing;
}
async function lookup(disk:string,id:string){
  const url=cache.get(id);
  if(url)return url;
  return disk?fromDisk(disk).catch(()=>''):'';
}
async function make(job:Job,disk:string,id:string,anchor?:Anchor){
  const {path,sc,gate,scope,build,current}=job;
  const epoch=diskEpoch();
  const image=await previewPixels(path,sc,gate,()=>!current(),anchor);
  if(!current())return '';
  const canvas=document.createElement('canvas');
  canvas.width=image.width;canvas.height=image.height;
  canvas.getContext('2d')!.putImageData(new ImageData(image.data,image.width,image.height),0,0);
  const url=canvas.toDataURL('image/png');
  if(disk){
    if(!current()||await stableKey(path,sc,scope,build).catch(()=>'')!==disk||!current())return '';
    // Encode once. Reuse exactly the bytes displayed on screen.
    const binary=atob(url.substring(url.indexOf(',')+1));
    const bytes=new Uint8Array(binary.length);
    for(let i=0;i<bytes.length;i++)bytes[i]=binary.charCodeAt(i);
    void storeCard(disk,new Blob([bytes],{type:'image/png'}),epoch).catch(()=>{});
  }
  if(current()&&id)put(id,url);
  return url;
}

async function prefetch(group:Job[],ticket:number){
  const here=state(),epoch=cardEpoch;
  const current=()=>ticket===revision&&cardEpoch===epoch&&here.engineSession===state().engineSession&&
    here.sidecar===state().sidecar&&!foregroundBusy()&&!waiting&&state().badge==='full';
  if(!current())return;
  const next=await nextCardInput();
  if(!next||!current()||next.stale())return;
  const anchor:Anchor={};
  try{
    for(const job of group){
      if(!job.look||!current()||next.stale()||!job.current())break;
      const sc=previewLook(job.look,next.sc,isRawPath(next.path),next.catalog);
      if(sc.params.pair||sc.params.doubleExposure.active)continue;
      const {actual,decode}=sourceRequest(next.path,sc);
      if(actual!==next.path||decode?.composition)continue;
      const id=await stableKey(next.path,sc,job.scope,job.build);
      if(!id||cache.has(id))continue;
      const hit=await fromDisk(id).catch(()=>'');
      if(!current()||next.stale())break;
      if(hit){put(id,hit);continue}
      // A hint never waits for a decoder on the command worker. Cancel
      // on any edit, navigation, new foreground request or panel change.
      for(let i=0;i<70;i++){
        if(!current()||next.stale())return;
        const {result}=await host().transport.request('prime_card',{session:next.session,path:next.path,decode});
        if(!result.started)return;
        if(result.ready)break;
        await sleep(60);
      }
      if(!current()||next.stale())return;
      await make({...job,path:next.path,sc,current:()=>current()&&!next.stale()},id,id,anchor);
      await sleep(32);
    }
  }finally{
    if(anchor.session)await host().close(anchor.session);
  }
}
export function cardCanvasReady(s:Pick<ReturnType<typeof state>,'engineSession'|'badge'|'developing'|'printActivity'>){
  return !!s.engineSession&&s.badge==='full'&&!s.developing&&!s.printActivity;
}
function idleAfterCards(){
  clearTimeout(idle);
  if(!visible.size||waiting||!inTauri()||!cardCanvasReady(state()))return;
  const ticket=revision;
  idle=setTimeout(()=>{
    if(ticket!==revision||!visible.size||waiting)return;
    if(foregroundBusy()||!cardCanvasReady(state()))return;
    const group=Array.from(visible).filter(j=>j.current()).slice(0,4);
    if(group.length)queue=queue.then(()=>prefetch(group,ticket)).catch(()=>{});
  },240);
}
export function LookPreview({path,sc,gate,session,scope,look}:{scope?:string;path:string;sc:Sidecar;gate:FeatureGate;session:string;look?:Look}){
  // A RAM or disk hit can happen before the host has even opened a JPEG.
  // Whichever finishes last (cards or main frame) starts the idle delay.
  const ready=useSession(cardCanvasReady);
  useEffect(()=>{if(ready)idleAfterCards()},[ready]);
  const el=useRef<HTMLDivElement>(null);
  const build=useSession(s=>[s.hello?.host_version,s.hello?.build_info].join('/'));
  // Ordinary cards are identified by their actual inputs, independent of
  // engine startup. Pairs never use persisted previews.
  const key=JSON.stringify([build,scope,sc.params.pair?session:'',path,sc.params,sc.decode,sc.adjustments,sc.geometry,sc.placementNeedsFit],(_,v)=>v&&typeof v==='object'&&!Array.isArray(v)
    ?Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])):v);
  const [result,setResult]=useState({key:'',url:''});
  useEffect(()=>{
    let cancelled=false,shown=false,scheduled=false,complete=false;
    const mounted=cardEpoch;
    const job:Job={path,sc,gate,scope,build,look,current:()=>!cancelled&&shown&&state().selection===path&&mounted===cardEpoch};
    const schedule=async()=>{
      if(scheduled||complete||!job.current())return;
      scheduled=true;waiting++;revision++;
      const project=cardEpoch;
      try{
        const disk=await stableKey(path,sc,scope,build).catch(()=>'');
        // Unstamped sources cannot safely share across replacements.
        const id=disk||(sc.params.pair&&session?key:'');
        let url=await lookup(disk,id);
        if(url&&id&&project===cardEpoch&&job.current())put(id,url);
        if(!url&&job.current()){
          // Do not put disk hits behind a previous image's render. A miss
          // waits for the editor's initial live frame and queued full request.
          const run=async()=>{
            while(job.current()&&!state().sourceError&&!state().batchExporting&&
              (!state().engineSession||!state().badge||state().developing||state().printActivity==='waiting')){
              await sleep(16);
            }
            if(!job.current()||state().sourceError||state().batchExporting)return;
            url=cache.get(id)||await make(job,disk,id);
          };
          const pending=queue.then(run);
          queue=pending.catch(()=>{});
          await pending;
        }
        if(job.current()&&project===cardEpoch){
          complete=true;setResult({key,url});
        }
      }catch{
        if(job.current())setResult({key,url:''});
      }finally{scheduled=false;waiting--;idleAfterCards()}
    };
    const observer=new IntersectionObserver(([entry])=>{
      shown=!!entry?.isIntersecting;
      if(shown){visible.add(job);void schedule()}
      else{visible.delete(job);revision++}
    },{rootMargin:'60px'});
    observer.observe(el.current!);
    return ()=>{cancelled=true;visible.delete(job);revision++;observer.disconnect()};
    // The serialized key covers the effective fields, including the scope.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  },[key,path,gate,scope,look]);
  return <div className="look-image" ref={el}>{result.key!==key?'…':result.url?<img alt="" src={result.url}/>:tz('Preview unavailable','预览暂不可用')}</div>;
}
