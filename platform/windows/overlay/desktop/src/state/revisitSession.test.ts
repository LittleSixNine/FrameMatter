import {expect,it,vi} from 'vitest';
import {frameImages} from './frames';
import {newSidecar,encodeSidecar} from '@shared/sidecar';
import {sessionStore,select,clearRevisits,setView,adjacentRaw,browseDelay} from './session';
import type {HelloResult} from '@shared/protocol';

const records = new Map<string,unknown>();
const seen: {path:string, pixel?:number, tier?:string}[]=[];
const calls:string[]=[];
let stamp=1;
let session=0;
const image=(pixel:number)=>({width:6,height:4,data:new Uint8Array(96).fill(pixel),colorSpace:'sRGB'});

vi.mock('../host/transport',()=>({inTauri:()=>true}));
vi.mock('@tauri-apps/api/core',()=>({invoke:async(method:string)=>method==='preview_identity'?{revision:stamp}:null}));
vi.mock('../platform',()=>({
  baseName:(p:string)=>p,dirName:()=>'/x',
  platform:()=>({
    log:()=>{},confirm:async()=>false,
    sidecarLoad:async(p:string)=>structuredClone(records.get(p)),
    sidecarSave:async(p:string,raw:unknown)=>{records.set(p,structuredClone(raw));return ''}
  })
}));
vi.mock('../host/client',()=>{
  class HostCallError extends Error {}
  const h={
    async open(path:string){
      calls.push('open:'+path);
      const p=frameImages.print;
      seen.push({path,pixel:p?.data[0],tier:p?.tier});
      return {session:String(++session),width:6000,height:4000,kind:'raw',metadata:{orientation:1},params:{}};
    },
    close:async()=>{},thumbnail:async(path:string)=>{calls.push("compare:"+path);return image(0)},setParams:async()=>({}),
    render:async(id:string,tier:string)=>{calls.push(tier);return {...image(Number(id)),tier,ms:1,reprinted:false}}
  };
  return {host:()=>h,HostCallError};
});

it('presents only the correct frame before open, invalidates on replacement, settings change and cache clear',async()=>{
  const a='/x/a.nef',b='/x/b.nef';
  for(const path of [a,b]){
    const sc=newSidecar();
    sc.params.filmEdge.seeded=true;
    sc.state='processed';
    records.set(path,encodeSidecar(sc));
  }
  const hello={methods:['render','open'],build_info:'probe'} as unknown as HelloResult;
  sessionStore.setState({hello,hostState:{phase:'ready',hello}});
  await select(a);
  expect(sessionStore.getState().lastError).toBeFalsy();
  await select(b);
  await select(a);
  expect(seen.map(v=>v.pixel)).toEqual([undefined,undefined,1]);
  expect(frameImages.print?.data[0]).toBe(3);
  stamp++;
  await select(b);
  await select(a);
  expect(seen.slice(-2).map(v=>v.pixel)).toEqual([undefined,undefined]);
  const sc=newSidecar();
  sc.params.filmEdge.seeded=true;
  sc.params.simulateCapture=true;
  sc.params.exposureCompensationEV=1;
  records.set(b,encodeSidecar(sc));
  await select(b);
  expect(seen.at(-1)?.pixel).toBeUndefined();
  clearRevisits();
  await select(a);
  expect(seen.at(-1)?.pixel).toBeUndefined();
});

it('skips queued repeat decodes and preserves view identity at a pan boundary',async()=>{
  const hello={methods:['render','open'],build_info:'probe'} as unknown as HelloResult;
  sessionStore.setState({hello,hostState:{phase:'ready',hello},selection:'/x/a.nef'});
  for(const path of ['/x/a.nef','/x/b.nef']){
    const sc=newSidecar();
    sc.params.filmEdge.seeded=true;
    sc.state='processed';
    records.set(path,encodeSidecar(sc));
  }
  const current=sessionStore.getState().view;
  setView({cx:current.cx,cy:current.cy});
  expect(sessionStore.getState().view).toBe(current);
  const start=seen.length;
  const delayed=select('/x/b.nef',performance.now()+180);
  await vi.waitFor(()=>expect(sessionStore.getState().selection).toBe('/x/b.nef'),{interval:5});
  await select('/x/a.nef');
  await delayed;
  expect(seen.slice(start).map(v=>v.path)).toEqual(['/x/a.nef']);
});

it('prioritizes live and full RAW pixels over the hidden comparison and drops a superseded original',async()=>{
  const hello={methods:['render','open'],build_info:'probe'} as unknown as HelloResult;
  sessionStore.setState({hello,hostState:{phase:'ready',hello},comparing:false});
  const a='/x/new1.nef', b='/x/new2.nef';
  for(const path of [a,b]){
    const sc=newSidecar();
    sc.params.filmEdge.seeded=true;
    sc.state='processed';
    records.set(path,encodeSidecar(sc));
  }
  clearRevisits();
  const start=calls.length;
  await select(a);
  await select(b);
  await vi.waitFor(()=>expect(calls).toContain('compare:'+b));
  const path=calls.slice(start);
  expect(path).not.toContain('compare:'+a);
  expect(path.slice(path.indexOf('open:'+b))).toEqual(['open:'+b,'live','full','compare:'+b]);
});

it('only primes one adjacent RAW in the current visible order',()=>{
  const paths=['a.nef','c.cr3','b.arw','d.jpg','e.nef'];
  expect(adjacentRaw(paths,'a.nef',null)).toBe('c.cr3');
  expect(adjacentRaw(paths,'c.cr3','b.arw')).toBe('a.nef');
  expect(adjacentRaw(paths,'c.cr3','a.nef')).toBe('b.arw');
  expect(adjacentRaw(paths,'b.arw','c.cr3')).toBeUndefined();
  expect(adjacentRaw(paths,'b.arw','e.nef')).toBeUndefined();
  expect(adjacentRaw(paths,'outside.nef',null)).toBeUndefined();
  expect(adjacentRaw(paths,'e.nef','d.jpg')).toBeUndefined();
});

it('coalesces rapid 20-frame navigation without pausing isolated clicks',()=>{
  expect(browseDelay(Infinity)).toBe(0);
  expect(browseDelay(750)).toBe(0);
  for(const interval of [33,100,175,200,230,270,305]){
    const ms=browseDelay(interval);
    expect(ms).toBeGreaterThan(interval);
    expect(ms).toBeLessThanOrEqual(340);
  }
});
