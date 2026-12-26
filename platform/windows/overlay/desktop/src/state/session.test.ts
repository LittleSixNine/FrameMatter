// The store's edit doors, against a stand-in host and platform: what makes an
// undo step and what does not.

import { beforeEach, describe, expect, it, vi } from 'vitest';

const calls: string[] = [];
const confirmDiscard=vi.fn(async()=>false);
const save = vi.fn(async (_path:string,_data:unknown)=> "");
vi.mock('../host/client', () => {
  class HostCallError extends Error {
    code = 'internal';
  }
  const h = {
    state:vi.fn().mockResolvedValueOnce({phase:'starting'}).mockResolvedValue({phase:'ready',hello:{methods:[]}}),
    onState:()=>()=>{},
    configureDisplay:()=>{},
    sceneLatitude:vi.fn(),
    setParams: vi.fn(async () => {
      calls.push('set_params');
      return {};
    }),
    render: vi.fn(async (_sid: string, tier: string) => {
      calls.push(`render:${tier}`);
      return { width: 4, height: 4, data: new Uint8Array(64), colorSpace: 'sRGB', tier, reprinted: false, ms: 1 };
    }),
    redecode: vi.fn(async (_sid: string, decode: object) => {
      calls.push('redecode:' + JSON.stringify(decode));
      return { session: 's1', width: 6000, height: 4000, kind: 'raw', metadata: { orientation: 1 }, params: {} };
    }),
  };
  return { HostCallError, host: () => h };
});
vi.mock('../platform', () => ({
  platform: () => ({ onOpenPaths:()=>{},onDrop:()=>{},takeLaunchPaths:async()=>[],log: () => {}, sidecarSave: save, confirm:confirmDiscard }),
  baseName: (p: string) => p.split(/[\\/]/).pop() ?? p,
  dirName: (p: string) => p,
}));

import { canLeaveFrame,retrySave,select, requestPrint, boot,recomputeFilmFormat, sessionStore, setDecode, setGeometry, setParams, undo } from './session';
import type { HelloResult } from '@shared/protocol';
import { settingsStore } from './settings';
import { newSidecar } from '@shared/sidecar';

// Undo steps coalesce within 500 ms; each case starts well past the last one.
let clock = 0;
beforeEach(() => {
  clock += 10_000;
  vi.spyOn(performance, 'now').mockReturnValue(clock);
  calls.length = 0;
  sessionStore.setState({
    selection: '/x/a.cr2',
    engineSession: 's1',
    nativeSize: { width: 6000, height: 4000 },
    sidecar: newSidecar(),
    undo: [],
    redo: [],
    batchExporting: false,
  });
  settingsStore.getState().set('recalculateEffectsAfterCrop', true);
});

describe('the derived film format', () => {
  it('keeps the source format when reopening a film gate',()=>{
    const sc=newSidecar();
    sc.params={...sc.params,filmEdge:{...sc.params.filmEdge,active:true},filmFormatMM:36};
    sessionStore.setState({sidecar:sc,nativeSize:{width:960,height:1432}});
    recomputeFilmFormat();
    expect(sessionStore.getState().sidecar.params.filmFormatMM).toBe(36);
    expect(sessionStore.getState().undo).toHaveLength(0);
  });

  it('is written without an undo step', () => {
    const before = sessionStore.getState().sidecar.params.filmFormatMM;
    sessionStore.setState({ sidecar: { ...newSidecar(), params: { ...newSidecar().params, filmFormatMM: before + 7 } } });
    recomputeFilmFormat();
    const s = sessionStore.getState();
    expect(s.sidecar.params.filmFormatMM).toBeCloseTo(before, 3);
    expect(s.undo).toHaveLength(0);
  });

  it('rides along with the crop that moved it: one undo step, and undo restores both', async () => {
    const mm0 = sessionStore.getState().sidecar.params.filmFormatMM;
    setGeometry((g) => ({ ...g, crop: { x: 0.25, y: 0.25, width: 0.5, height: 0.5 } }));
    const s = sessionStore.getState();
    expect(s.undo).toHaveLength(1);
    expect(s.sidecar.params.filmFormatMM).not.toBeCloseTo(mm0, 3);
    undo();
    const u = sessionStore.getState();
    expect(u.sidecar.geometry.crop.width).toBe(1);
    expect(u.sidecar.params.filmFormatMM).toBeCloseTo(mm0, 3);
    await vi.waitFor(() => expect(calls).toContain('render:live'));
  });

  it('keeps each rapid edge and paper switch as one undo step', () => {
    setParams(p => ({ ...p, filmEdge: { ...p.filmEdge, active: true } }));
    setParams(p => ({ ...p, paperBorder: 'ins-w' }));
    expect(sessionStore.getState().sidecar.params.filmEdge.active).toBe(false);
    undo();
    const p = sessionStore.getState().sidecar.params;
    expect(p.filmEdge.active).toBe(true);
    expect(p.paperBorder).toBeFalsy();
    undo();
    expect(sessionStore.getState().sidecar.params.filmEdge.active).toBe(false);
  });

  it('a real edit still makes an undo step', () => {
    setParams((p) => ({ ...p, exposureCompensationEV: 1 }));
    expect(sessionStore.getState().undo).toHaveLength(1);
  });
});

describe('white balance at decode (R2)', () => {
  beforeEach(()=>{const sc=newSidecar();sc.params.simulateCapture=true;sessionStore.setState({sidecar:sc})});
  const hello = { methods: ['open', 'redecode', 'render'] } as unknown as HelloResult;

  it('a decode edit is one undo step and re-decodes the session, then renders', async () => {
    sessionStore.setState({ hello, frameKind: 'raw' });
    setDecode((d) => ({ ...d, whiteBalance: 'Custom', temperature: 3200, tint: 0 }));
    expect(sessionStore.getState().undo).toHaveLength(1);
    await vi.waitFor(() => expect(calls).toContain('redecode:{"white_balance":{"mode":"custom","temperature_k":3200,"tint":0}}'));
    await vi.waitFor(() => expect(calls.indexOf('render:live')).toBeGreaterThan(calls.findIndex((c) => c.startsWith('redecode'))));
    calls.length = 0;
    undo();
    expect(sessionStore.getState().sidecar.decode.whiteBalance).toBe('As Shot');
    await vi.waitFor(() => expect(calls).toContain('redecode:{"white_balance":{"mode":"as_shot"}}'));
  });

  it('a raster frame is not re-decoded', async () => {
    sessionStore.setState({ hello, frameKind: 'tiff', selection: '/x/a.tif' });
    setDecode((d) => ({ ...d, whiteBalance: 'Custom', temperature: 3200 }));
    await vi.waitFor(() => expect(calls).toContain('render:live'));
    expect(calls.some((c) => c.startsWith('redecode'))).toBe(false);
  });
});

it('recovers from a missing WebView ready notification on first launch',async()=>{
  vi.useFakeTimers();
  vi.stubGlobal('window',{addEventListener:()=>{}});
  try{
    sessionStore.setState({selection:null,engineSession:null});
    await boot();
    expect(sessionStore.getState().hostState.phase).toBe('starting');
    await vi.advanceTimersByTimeAsync(450);
    expect(sessionStore.getState().hostState.phase).toBe('ready');
  }finally{vi.unstubAllGlobals();vi.useRealTimers()}
});

import {resetParams,resetAdjustments,pasteSettings,redo,zoomStep,zoomTo,zoomToFit} from './session';
import {applyClip} from '@shared/clipboard';
it('resets the whole process to new-photo values while retaining photo-specific choices',()=>{
  const sc=newSidecar();
  Object.assign(sc.params,{filmStock:'kodak_gold_200',printStock:'kodak_portra_endura',grainActive:false,paperBorder:'border',noFilm:true});
  sc.params.dateBack.active=true;
  sc.adjustments={...sc.adjustments,enabled:false,brightness:0.4};
  sessionStore.setState({sidecar:sc});
  resetParams();
  expect(sessionStore.getState().sidecar.params).toEqual({...newSidecar().params,paperBorder:'border',noFilm:true});
  resetAdjustments();
  expect(sessionStore.getState().sidecar.adjustments).toEqual({...newSidecar().adjustments,enabled:false});
});
it('keeps the target framing, as-shot values and curve fit local',()=>{
  const s=newSidecar(), t=newSidecar();
  s.params.filmEdge.frameNumber=28;
  s.params.dateBack.active=true;
  Object.assign(s.params.sceneLatitude,{highlightPullBack:1,highlightKnee:7,active:true});
  s.params.autoExposure=false;
  t.solvedEV=1.2;
  t.decode.temperature=4300;
  const out=applyClip({groups:['filmEffects','whiteBalance','scenePlacement','exposure'],settings:s,sourceName:'test'},t);
  expect(out.params.filmEdge.frameNumber).toBe(t.params.filmEdge.frameNumber);
  expect(out.params.dateBack.active).toBe(false);
  expect(out.decode.temperature).toBe(4300);
  expect(out.solvedEV).toBeNull();
  expect(out.params.sceneLatitude).toMatchObject({active:false,highlightKnee:2,highlightPullBack:1});
  expect(out.placementNeedsFit).toBe(true);
});
it('pastes white balance alone as one undoable operation',async()=>{
  const sc=newSidecar();sc.decode.whiteBalance='Custom';sc.decode.temperature=4700;
  sessionStore.setState({picked:[],clipboard:{groups:['whiteBalance'],settings:sc,sourceName:'src'}});
  await pasteSettings();
  expect(sessionStore.getState().undo).toHaveLength(1);
  undo(); expect(sessionStore.getState().sidecar.decode.temperature).toBe(5500);
  redo(); expect(sessionStore.getState().sidecar.decode.temperature).toBe(4700);
});
it('does not alter zoom while framing',()=>{
  const view={fit:false,zoom:2,cx:.4,cy:.6};
  sessionStore.setState({tool:'crop',view});zoomStep(1,1);zoomTo(1);zoomToFit();
  expect(sessionStore.getState().view).toEqual(view);
  sessionStore.setState({tool:'select'});
});

import {flushSave} from './session';
it('waits for a pending write and saves the newest edit before leaving',async()=>{
  // Count edits to a developed frame separately from the first print.
  sessionStore.setState({sidecar:{...newSidecar(),state:'processed'}});
  await flushSave();
  save.mockClear();
  let release!:()=>void;
  save.mockImplementationOnce(()=>new Promise<string>(resolve=>{release=()=>resolve('ok')}));
  setParams(p=>({...p,exposureCompensationEV:1}));
  const first=flushSave();
  await Promise.resolve();
  setParams(p=>({...p,exposureCompensationEV:2}));
  const second=flushSave();
  // Keep the disk busy until the updated render has landed. Both the
  // setting and its transition from stale to processed should be coalesced.
  await vi.waitFor(()=>expect(sessionStore.getState().sidecar.state).toBe('processed'));
  const count=save.mock.calls.length;
  release();await Promise.all([first,second]);
  expect(count).toBe(1);
  expect(save).toHaveBeenCalledTimes(2);
  expect(save.mock.calls.at(-1)?.[1]).toMatchObject({params:{exposureCompensationEV:2}});
});
it('retries a failed edit instead of dropping it on the next flush',async()=>{
  await flushSave();
  save.mockClear();
  save.mockRejectedValueOnce(Error('read only'));
  setParams(p=>({...p,exposureCompensationEV:1}));
  expect(await flushSave()).toBe(false);
  expect(await flushSave()).toBe(true);
  expect(save).toHaveBeenCalledTimes(2);
});

it('keeps the current frame when it is reselected while another open awaits a save',async()=>{
  await Promise.all([select('/x/b.cr2'),select('/x/a.cr2')]);
  expect(sessionStore.getState().engineSession).toBe('s1');
  expect(sessionStore.getState().selection).toBe('/x/a.cr2');
});
it('marks a saved stale edit processed when the live print lands',async()=>{
  const sc=newSidecar();sc.state='stale';
  sessionStore.setState({sidecar:sc});
  await requestPrint();
  expect(sessionStore.getState().sidecar.state).toBe('processed');
});

it('presents successive live renders while the slider is still moving and drops results after cancel',async()=>{
  vi.useFakeTimers({toFake:['setTimeout','clearTimeout']});
  const {host}=await import('../host/client');
  const {frameImages}=await import('./frames');
  const {previewLatitude,finishLatitude}=await import('./session');
  const old=sessionStore.getState().hello, base=frameImages.print;
  const sc=newSidecar();
  sc.params={...sc.params,simulateCapture:true,noFilm:false};
  sessionStore.setState({hello:{...old,methods:['draft_ev']} as HelloResult,sidecar:sc});
  const render=vi.mocked(host().render);
  const release: Array<()=>void>=[];
  const seen:number[]=[];
  for(let i=0;i<3;i++)render.mockImplementationOnce((_id,_tier,opts)=>{
    seen.push(opts!.draftEV!);
    return new Promise(resolve=>release.push(()=>resolve({
      width:4,height:4,data:new Uint8Array(64).fill(i+1),colorSpace:'sRGB',tier:'live',reprinted:false,ms:40
    } as Awaited<ReturnType<typeof render>>)));
  });
  try{
    previewLatitude('s1',.2);
    await vi.advanceTimersByTimeAsync(16);
    previewLatitude('s1',.4);previewLatitude('s1',.6);
    expect(seen).toEqual([.2]);
    release[0]!();await vi.advanceTimersByTimeAsync(1);
    expect(seen).toEqual([.2,.6]);
    const mid=frameImages.print?.data[0];
    previewLatitude('s1',.8);
    release[1]!();await vi.advanceTimersByTimeAsync(1);
    const newer=frameImages.print?.data[0];
    expect(seen).toEqual([.2,.6,.8]);
    finishLatitude('s1',false);
    release[2]!();await vi.advanceTimersByTimeAsync(1);
    expect(frameImages.print).toBe(base);
    expect(sessionStore.getState().sidecar).toBe(sc);
    expect(sessionStore.getState().undo).toHaveLength(0);
    expect([mid,newer]).toEqual([1,2]);
  }finally{
    finishLatitude('s1',false);sessionStore.setState({hello:old});vi.useRealTimers();
  }
});

it('rejects an infeasible pull-back without blocking the restored frame or its export', async () => {
  const {host}=await import('../host/client');
  const {gate}=sessionStore.getState();
  const sc=newSidecar();
  sc.params.simulateCapture=true;
  sessionStore.setState({gate:{...gate,sceneLatitude:true},sidecar:sc,sourceError:false,status:''});
  try {
    await requestPrint();
    const imageVersion=sessionStore.getState().imageVersion;
    vi.mocked(host().sceneLatitude).mockResolvedValueOnce({fit:{
      issues:[{code:'pull_back_below_minimum',side:'highlight'}],
      highlight:{minimum_pull_back:1.071},shadow:{minimum_pull_back:0}
    }});
    const params={...sc.params,sceneLatitude:{...sc.params.sceneLatitude,highlightPullBack:1}};
    sessionStore.setState({sidecar:{...sc,params}});
    await requestPrint();
    const next=sessionStore.getState();
    expect(next.status).toContain('1.07');
    expect(next.sidecar.params.sceneLatitude.highlightPullBack).toBe(0);
    expect(next.sourceError).toBe(false);
    expect(next.imageVersion).toBeGreaterThan(imageVersion);
    await requestPrint();
    expect(sessionStore.getState().status).toBe('');
  } finally {
    sessionStore.setState({gate});
  }
});

it('keeps editor picks across export preview and ignores removed photos', async()=>{
  const {setPages}=await import('./session');
  const {selection,frames,picked}=sessionStore.getState();
  const files=['a','b','c'].map(name=>({name,path:name,size:1,mtime_ms:0}));
  try{
    sessionStore.setState({frames:files,selection:'a',picked:['a','c']});
    setPages({exportOpen:true});
    sessionStore.setState({picked:['b'],selection:'b'});
    setPages({exportOpen:true});
    sessionStore.setState({selection:'a',picked:['a']});
    setPages({exportOpen:false});
    expect(sessionStore.getState().picked).toEqual(['a','c']);
    setPages({exportOpen:true});
    sessionStore.setState({selection:'b',picked:['b'],frames:files.slice(1)});
    setPages({exportOpen:false});
    expect(sessionStore.getState().selection).toBe('b');
    expect(sessionStore.getState().picked).toEqual(['b']);
  }finally{
    sessionStore.setState({selection,frames,picked,exportOpen:false});
  }
});

it('serializes the discard decision and retry after a blocked save',async()=>{
  await flushSave();
  save.mockClear();
  save.mockRejectedValueOnce(Error('locked'));
  let release!:()=>void;
  const asked=new Promise<void>(resolve=>confirmDiscard.mockImplementationOnce(()=>new Promise<boolean>(done=>{
    release=()=>done(false);
    resolve();
  })));
  setParams(p=>({...p,exposureCompensationEV:.875}));
  const leaving=canLeaveFrame();
  await asked;
  await retrySave();
  const count=save.mock.calls.length;
  release();
  expect(await leaving).toBe(false);
  await retrySave();
  expect(count).toBe(1);
  expect(save).toHaveBeenCalledTimes(2);
  expect(sessionStore.getState().saveFailure).toBeUndefined();
});

it('ignores a delayed selection that never entered the project', async()=>{
  const {projectId,frames,selection,lastError,engineSession}=sessionStore.getState();
  try{
    sessionStore.setState({projectId:'test-project',frames:[],lastError:null});
    await select('/x/not-admitted.tif');
    expect(sessionStore.getState()).toMatchObject({selection,engineSession,lastError:null});
  }finally{sessionStore.setState({projectId,frames,lastError})}
});
