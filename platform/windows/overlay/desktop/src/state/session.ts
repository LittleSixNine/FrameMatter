import {readLooks,changed,projectLook,type Look} from '@shared/looks';
import type { InspectorTab } from './settings';
// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// session.ts — the one session (the Mac's `Model/Session.swift`, reduced to
// what this port carries): the library, the open frame and its edits, the
// engine session behind it, undo, the clipboard and the view.
//
// Three kinds of edit, three costs (ARCHITECTURE.md §7.1):
//   params      → a `set_params` delta and a render (reprint if print-only)
//   adjustments → Layer 2 in the canvas shader, no host call
//   geometry    → applied when the canvas samples, no host call
//
// Pixels do not live in this store: `frames.ts` holds them, and the store
// carries a version number the canvas watches.

import { createStore } from 'zustand/vanilla';
import { useStore } from 'zustand';
import type { HelloResult, HostState, FileMetadata, Tier } from '@shared/protocol';
import {
  type FeatureGate,
  dateText, exposureLine,cameraFor,type FilmParams,
  type FilmSide,
  ALL_FEATURES,
  FILM_FRAME_CUSTOM,
  delta as paramsDelta,
  featureGate,
  filmFormatMM,
  filmFrameNamed,
  fullDelta,
  jsonEqual,
  clamp,
} from '@shared/params';
import {samplePoint,PROPHOTO_MID_GREY,SRGB_MID_GREY,type Adjustments, ADJUSTMENTS_DEFAULT, insertPoint, evaluateCurve } from '@shared/adjustments';
import { type Geometry, GEOMETRY_DEFAULT, outputSize } from '@shared/geometry';
import { effective,type DecodeSettings, type Sidecar, decodeSidecar, encodeSidecar, newSidecar } from '@shared/sidecar';
import {pairPreview,separate} from '@shared/pairPrint';
import {invoke} from '@tauri-apps/api/core';
import {inTauri} from '../host/transport';
import {RevisitCache} from './revisit';
import {clearCards} from './cardCache';
import {encodePair,decodePair,pairSources} from '@shared/pairFile';
import { cutsFrame,gates,cropGeometry,onFilm,holeDefault,sourceRequest,type Hole } from '@shared/effects';
import { isRawPath, modeOf } from '@shared/whiteBalance';
import { type ClipboardGroup, type SettingsClip, storedGroups, applyClip, clipChanges } from '@shared/clipboard';
import { EMPTY_CATALOG, type StockCatalog, loadCatalog } from '@shared/stocks';
import { HostCallError, host, type RenderReply } from '../host/client';
import { type FileEntry, joinPath, baseName, dirName, platform } from '../platform';
import { settingsStore,developLocation } from './settings';
import { frameImages, makeThumbFromPrint } from './frames';
import { thumbs } from './thumbs';
import { tz } from '../i18n';

export type Tool = 'select' | 'hand' | 'crop';

export interface ViewState {
  /** Fit the output to the canvas; when false, `zoom` is native px → device px. */
  fit: boolean;
  zoom: number;
  /** Pan: the output point (0…1) at the canvas centre. */
  cx: number;
  cy: number;
}

export type UndoEntry = Pick<Sidecar,'params'|'adjustments'|'geometry'|'decode'|'solvedEV'|'placementNeedsFit'>;

function historyEntry({params,adjustments,geometry,decode,solvedEV,placementNeedsFit}:Sidecar):UndoEntry {
  return {params,adjustments,geometry,decode,solvedEV,placementNeedsFit};
}

import {project,resume,remainingSelection,type Project} from './projects';
function loadEdit(path:string){
 const id=get().projectId;
 return id?project<unknown>('load',id,path):platform().sidecarLoad(path);
}
function saveEdit(path:string,edit:unknown,userEdit=true){
 const id=get().projectId;
 return id?project<string>('edit',id,{path,edit,userEdit}):platform().sidecarSave(path,edit);
}
let queueTask=Promise.resolve();
let scheduledQueue:ReturnType<typeof setTimeout>|undefined;
function persistQueue(next?:FileEntry[],seeds?:Record<string,unknown>,initial?:Record<string,unknown>){
 clearTimeout(scheduledQueue);

 const {projectId:id}=get();
 // A temporary export preview must not become the project's resume point.
 const {selection,picked}=exportOrigin && validExportOrigin(exportOrigin) ? exportOrigin : get();
 const frames=next??get().frames;
 if(!id)return Promise.resolve();
 const paths=new Set(frames.map(f=>f.path));
 const current=selection&&paths.has(selection)?selection:null;
 const chosen=picked.filter(p=>paths.has(p));
 if(current&&!chosen.includes(current))chosen.push(current);
 const {stripSort:sort,stripFilter:filter}=settingsStore.getState();
 const task=queueTask.then(()=>project<void>('queue',id,{frames,selection:current,picked:chosen,sort,filter,seeds,initial}));
 queueTask=task.then(()=>{
   if(get().projectId===id)clearSaveFailure('queueFailure');
 },e=>{
   if(get().projectId!==id)return;
   noteError(tz('Save project','保存项目'),e,'queue');
 });
 return task;
}
export async function checkpoint(backup:boolean|number=false){
 if(get().batchExporting||!await flushSave())throw Error(tz('Save failed or export in progress','保存失败或正在导出'));
 await persistQueue();
 const id=get().projectId;
 if(!id||!backup)return;
 if(backup===true)await project('backup',id);
 else try{await project('auto_backup',id,backup)}
 catch(e){noteError(tz('Automatic backup failed after save','项目已保存，自动备份失败'),e)}
}
export async function switchProject(id:string|null,alreadySaved=false){
 if(get().batchExporting)return;
 const request=++libraryRequest;
 const stale=()=>request!==libraryRequest||get().batchExporting;
 if(!alreadySaved)await checkpoint(id!==get().projectId&&settingsStore.getState().automaticCopies);
 if(stale())return;
 if(get().hello?.methods?.includes('clear_meter'))await host().transport.request('clear_meter',{});
 if(stale())return;
 const doc=id?await project<Project>('open',id):null;
 if(stale())return;
 const first=doc?.frames[0];
 if(!await setLibrary(first?dirName(first.path):'',doc?.frames??[],doc?.title??'FrameMatter',request,id)||stale())return;
 if(doc?.filter)settingsStore.getState().set('stripFilter',doc.filter);
 if(doc?.sort)settingsStore.getState().set('stripSort',doc.sort);
 const {selection,picked}=doc?resume(doc,settingsStore.getState().first):{selection:null,picked:[]};
 settingsStore.getState().set('lastProject',id??'');
 set({projectTitle:doc?.title,picked,offline:doc?.offline??[]});
 if(selection)await select(selection);
}
async function removalPrompt(count:number){
 if(!settingsStore.getState().confirmRemoval)return true;
 const dialog=document.createElement('dialog');
 dialog.className='remove-photos';
 dialog.style.cssText='padding:24px;background:#222;color:#eee;border:1px solid #555;border-radius:12px;max-width:380px;white-space:normal';
 const message=document.createElement('p'),choice=document.createElement('label'),skip=document.createElement('input');
 message.textContent=tz('Remove '+count+' photos from the project? Originals and edits are kept.','从项目移除 '+count+' 张照片？原片和编辑都会保留。');
 skip.type='checkbox';choice.append(skip,document.createTextNode(tz(' Do not ask again',' 不再询问')));
 const row=document.createElement('div');row.style.cssText='display:flex;justify-content:flex-end;gap:8px;margin-top:20px';
 for(const [key,label] of [['cancel',tz('Cancel','取消')],['remove',tz('Remove','移除')]] as const){
   const button=document.createElement('button');button.className='btn';button.textContent=label;button.value=key;
   button.onclick=()=>dialog.close(key);row.append(button);
 }
 dialog.append(message,choice,row);document.body.append(dialog);
 try{
   const answer=new Promise<boolean>(resolve=>dialog.addEventListener('close',()=>resolve(dialog.returnValue==='remove'),{once:true}));
   dialog.showModal();
   if(!await answer)return false;
   if(skip.checked)settingsStore.getState().set('confirmRemoval',false);
   return true;
 }finally{dialog.remove()}
}
export async function removePicked(target?:string){
 const state=get();
 const paths=target&&!state.picked.includes(target)?[target]:state.picked;
 if(!state.projectId||state.batchExporting||!paths.length||!await removalPrompt(paths.length))return;
 const stale=()=>state.projectId!==get().projectId||get().batchExporting||state.frames!==get().frames;
 if(stale())return;
 await checkpoint();
 if(stale())return;
 const frames=state.frames.filter(f=>!paths.includes(f.path));
 const {selection,picked}=remainingSelection(state.selection,state.picked,paths);
 await project('queue',state.projectId,{frames,picked,selection});
 if(!stale())await switchProject(state.projectId,true);
}
export interface SessionState {
  failedSync?:FailedSync;
  projectId:string|null;
  offline:string[];

  sourceError?:boolean;
  hole?:'left'|'right';
  // host
  hostState: HostState;
  hello: HelloResult | null;
  gate: FeatureGate;
  unsupported: string[];
  catalog: StockCatalog;
  // library
  projectTitle?:string;
  folder: string | null;
  frames: FileEntry[];
  selection: string | null;
  picked: string[];
  processed: Record<string, boolean>;
  savedGeometry: Record<string, Geometry>;
  thumbVersion: number;
  // the open frame
  sidecar: Sidecar;
  engineSession: string | null;
  nativeSize: { width: number; height: number } | null;
  metadata: FileMetadata | null;
  /** The open frame's kind as the host decoded it (`raw`, `tiff`, …); null until it lands. */
  proPhoto:boolean;
  hoverValue?:number;
  rangeOnly?:boolean;
  picker:'neutral'|'curve'|'point'|'input'|null;
  frameKind: string | null;
  /** A decode-setting change (white balance) is being re-decoded. */
  redecoding: boolean;
  draftBusy?:boolean;exposureRequest?:boolean;
  exposureGain?:number;
  imageVersion: number;
  badge: Tier | null;
  developing: boolean;
  openingPath: string | null;
  printActivity: 'running' | 'waiting' | null;
  status: string;
  lastError: string | null;
  presetWarning?:string;
  queueFailure?: {lastError:string;status:string};
  discardPending?: boolean;
  saveFailure?: {lastError: string; status: string};
  // view
  tool: Tool;
  view: ViewState;
  fitZoom: number;
  /** The canvas in device px (the navigator draws the visible part from it). */
  canvasPx: { width: number; height: number };
  showingOriginal: boolean;
  comparing: boolean;
  comparePosition: number;
  // edits
  undo: UndoEntry[];
  redo: UndoEntry[];
  clipboard: SettingsClip | null;
  clipboardGroups: ClipboardGroup[];
  // pages
  exportOpen: boolean;
  homeOpen: boolean;
  settingsOpen: boolean;
  aboutOpen: boolean;
  batchExporting: boolean;
}

const INITIAL: SessionState = {
  projectId:null,offline:[],
  hostState: { phase: 'starting' },
  hello: null,
  gate: ALL_FEATURES,
  unsupported: [],
  catalog: EMPTY_CATALOG,
  folder: null,
  frames: [],
  selection: null,
  picked: [],
  processed: {},
  savedGeometry: {},
  thumbVersion: 0,
  sidecar: newSidecar(),
  engineSession: null,
  nativeSize: null,
  metadata: null,
  proPhoto:false,picker:null,frameKind: null,
  redecoding: false,
  imageVersion: 0,
  badge: null,
  developing: false,
  openingPath: null,
  printActivity: null,
  status: '',
  lastError: null,
  tool: 'select',
  fitZoom: 1,
  canvasPx: { width: 1, height: 1 },
  view: { fit: true, zoom: 1, cx: 0.5, cy: 0.5 },
  showingOriginal: false,
  comparing: false,
  comparePosition: 0.5,
  undo: [],
  redo: [],
  clipboard: null,
  clipboardGroups: storedGroups(),
  exportOpen: false,
  homeOpen: false,
  settingsOpen: false,
  aboutOpen: false,
  batchExporting: false,
};

export const sessionStore = createStore<SessionState>(() => INITIAL);
export const useSession = <T>(sel: (s: SessionState) => T): T => useStore(sessionStore, sel);
const get = () => sessionStore.getState();
const set = (p: Partial<SessionState>) => sessionStore.setState(p);

// ------------------------------------------------------------ the scheduler
//
// "Sent vs wanted" (`RenderScheduler.swift`): one render in flight; edits
// made while it runs only move what is wanted, and the loop catches up with
// the newest state when it lands. The original-resolution render starts
// 400 ms after the last edit and is dropped if anything moved meanwhile.

let sentParams: FilmParams | null = null;
// Keep scrubs out of the document, undo stack and export path. Only the
// canvas sees the gain, until a print with the committed exposure lands.
let presentedEV:number|undefined;
let exposureDraft: { sid: string; params: FilmParams; ev: number; gesture:number } | null = null;
let dragSerial=0;


let draftBusy=false,draftTimer:ReturnType<typeof setTimeout>|undefined;
let committed:typeof frameImages.print|undefined;
async function paintDraft(){
 const d=exposureDraft;
 if(!d||draftBusy||get().batchExporting)return;
 draftBusy=true;set({draftBusy:true});
 try{
   const r=await host().render(d.sid,'live',{draftEV:d.ev,pictureMask:d.params.filmEdge.active});
   // New pointer samples replace the queued EV, not the in-flight preview.
   // A release, cancellation or new gesture invalidates that preview.
   if(exposureDraft?.gesture===d.gesture&&get().engineSession===d.sid&&get().sidecar.params===d.params&&!get().batchExporting){
     if(committed===undefined)committed=frameImages.print;
     frameImages.print=r;
     set({imageVersion:get().imageVersion+1,exposureGain:1});
   }
 }catch(e){if(exposureDraft===d)noteError(tz('Preview','预印'),e)}
 finally{draftBusy=false;set({draftBusy:false});if(exposureDraft&&exposureDraft!==d&&!draftTimer)void paintDraft()}
}
export function previewLatitude(sid: string, ev: number) {
  const s = get();
  if (sid !== s.engineSession || s.batchExporting || s.sidecar.params.pair || s.sidecar.params.noFilm) return;
  const previous=exposureDraft;
  const continuing=previous?.sid===sid&&previous.params===s.sidecar.params;
  if (continuing && previous.ev === ev) return;
  if(!s.sidecar.params.simulateCapture)return;
  if(fullTimer)clearTimeout(fullTimer);
  const starting=!continuing;
  if(starting){clearTimeout(draftTimer);draftTimer=undefined;committed=undefined}
  exposureDraft = { sid, params: s.sidecar.params, ev, gesture:continuing?previous.gesture:++dragSerial };
  if(s.hello?.methods?.includes('draft_ev')){
    if(starting)draftTimer=setTimeout(()=>{draftTimer=undefined;void paintDraft()},16);
    else if(!draftTimer)void paintDraft();
    return;
  }
  set({exposureGain:2**((ev-(presentedEV??s.sidecar.params.exposureCompensationEV))/2.2)});
}

export function finishLatitude(sid: string, commit: boolean) {
  if (exposureDraft?.sid !== sid) return;
  clearTimeout(draftTimer);draftTimer=undefined;
  const {params, ev} = exposureDraft;
  exposureDraft = null;
  set({draftBusy:false});
  const s = get();
  if (s.engineSession !== sid) return;
  if (commit && !s.batchExporting && s.sidecar.params === params && ev !== params.exposureCompensationEV) {
    lastUndoAt = -Infinity;
    setParams(p => ({ ...p, exposureCompensationEV: ev }));
    lastUndoAt = -Infinity;
  } else {
    if(committed!==undefined)frameImages.print=committed;
    set({exposureGain:1,imageVersion:get().imageVersion+1});
    scheduleFull();
  }
  committed=undefined;
}

let wantedGen = 0;
let inFlight = false;
let fullTimer: ReturnType<typeof setTimeout> | null = null;
let saveTimer: ReturnType<typeof setTimeout> | null = null;
let lastUndoAt = 0;
let openGen = 0;
let selectionRequest = 0;
const FULL_DELAY_MS = 400;
const revisits = new RevisitCache();
export function clearRevisits(){revisits.clear()}
let sourceStamp = '';
let renderIndex = 0;
let activeRender: { sid:string; id:string; full:boolean } | undefined;

function cancelEditorRender() {
  const task = activeRender;
  if (!task) return;
  activeRender = undefined;
  void host().cancel(task.sid,task.id).catch(()=>{ /* still discard stale replies */ });
}
async function editorPrint(sid:string,p:FilmParams,a:Adjustments,tier:'live'|'full',again=false,retained?:RenderReply) {
  // A pair temporarily changes shared print parameters. Let it restore them.
  if (get().batchExporting || p.pair || !get().hello?.methods?.includes('cancel'))
    return pairPreview(sid,p,a,tier,again);
  const task={sid,id:'editor-'+(++renderIndex),full:tier==='full'};
  activeRender=task;
  try {
    if(retained && !p.noFilm)
      return await host().render(sid,'full',{retained,progressId:task.id,pictureMask:p.filmEdge.active});
    return await pairPreview(sid,p,a,tier,again,task.id);
  }
  finally { if(activeRender===task)activeRender=undefined; }
}
async function stampOf(path:string) {
  if (!inTauri()) return '';
  try {
    const stamp=await invoke('preview_identity',{image:path});
    return stamp ? JSON.stringify(stamp) : '';
  } catch { return ''; }
}
function displayKey(path:string,sc:Sidecar,stamp:string) {
  if (!stamp || sc.params.noFilm || sc.params.pair || sc.params.doubleExposure.active || sc.placementNeedsFit ||
      get().batchExporting || !settingsStore.getState().developGB) return '';
  return JSON.stringify([get().projectId,path,stamp,get().hello?.build_info,
    sourceRequest(path,sc),wireParams(effective(sc.params))]);
}


function noteError(op: string, e: unknown, saveFailure:boolean|'queue' = false) {
  const msg = e instanceof HostCallError ? `${e.message} (${e.code})` : e instanceof Error ? e.message : String(e);
  platform().log('error', `${op}: ${msg}`);
  const error = { lastError: `${op}: ${msg}`, status: tz(`${op} failed: ${msg}`, `${op} 失败：${msg}`) };
  set(saveFailure==='queue'?{...error,queueFailure:error}:saveFailure?{...error,saveFailure:error}:error);
}

function previewEdge() {
  return settingsStore.getState().previewLongEdge;
}

const pairExif=new Map<string,FileMetadata>();
function wireParams(p: FilmParams) {
  return { ...fullDelta(p, get().gate), preview_long_edge: previewEdge() };
}

/**
 * As Shot keeps the camera's pair in the sidecar too, once a decode reported
 * it (the Mac does the same when the decode lands). Derived: no undo step.
 */
function noteAsShot() {
  const s = get();
  const shot = s.metadata?.as_shot;
  const d = s.sidecar.decode;
  if (!shot || modeOf(d) !== 'As Shot') return;
  if (d.temperature === shot.temperature_k && d.tint === shot.tint) return;
  set({ sidecar: { ...s.sidecar, decode: { ...d, temperature: shot.temperature_k, tint: shot.tint } } });
  scheduleSave();
}

export async function requestPrint(): Promise<void> {
  wantedGen++;
  if (fullTimer) clearTimeout(fullTimer);
  if (inFlight) {
    if(activeRender?.full)cancelEditorRender();
    return;
  }
  const sid = get().engineSession;
  if (!sid) return;
  inFlight = true;
  set({ printActivity: 'running' });
  let needsFull = false;
  let fitWarning: {generation:number; message:string} | undefined;
  const first=get().badge===null&&get().developing&&isRawFrame()&&!get().sidecar.params.pair&&!get().sidecar.params.doubleExposure.active;
  try {
    for (;;) {
      const gen = wantedGen;
      const s = get();
      if (s.engineSession !== sid) return;
      const framing=s.tool==='crop'&&cutsFrame(s.sidecar);
      let params = effective(s.sidecar.params);
      const imprint=params.dateBack;
      if(params.filmEdge.active||imprint.active){
        let first=s.metadata,second:FileMetadata|null=null;
        if(params.pair){
          const lookup=async(path?:string)=>{
            if(!path)return null;
            const saved=pairExif.get(path);
            if(saved)return saved;
            const metadata=(await host().probe(path)).metadata;
            if(get().engineSession===sid)pairExif.set(path,metadata);
            return metadata;
          };
          [first,second]=await Promise.all([lookup(params.pair.left?.path),lookup(params.pair.right?.path)]);
          if(get().engineSession!==sid)return;
          if(gen!==wantedGen)continue;
        }
        const stamp=(m:FileMetadata|null)=>imprint.customText??(imprint.stamp||m?.datetime_original?dateText(imprint.stamp||m!.datetime_original!,imprint.order):imprint.text);
        params={...params,filmEdge:{...params.filmEdge,fNumber:first?.aperture??0},
          dateBack:{...imprint,camera:params.pair?'135_half':cameraFor(params.filmFormatMM,aspectOf()),
            dataText:exposureLine(first)||imprint.dataText,text:stamp(first),
            textB:params.pair?(imprint.face==='data'?exposureLine(second):stamp(second)):imprint.textB}};
      }
      const want = framing
        ? {...params, dateBack:{...params.dateBack,active:false}, filmEdge:{...params.filmEdge,active:false}}
        : params;
      const {decode}=sourceRequest(s.selection!,{...s.sidecar,params:want},isRawFrame());
      const key=JSON.stringify(decode);
      const changed=key!==sentDecode&&sentDecode!==null&&hostRedecodes(s.hello?.methods)&&!!(decode||sentDecode.includes('"direct"')||sentDecode.includes('"composition"')||sentDecode.includes('"input"'));
      if(changed){
        set({redecoding:true});
        try{
          const r=await host().redecode(sid,decode??{});
          if(get().engineSession!==sid)return;
          sentDecode=key;
          set({nativeSize:{width:r.width,height:r.height},sourceError:false});
          if(framing&&get().tool==='crop'&&onFilm(get().sidecar)){
            const sc=get().sidecar,g=cropGeometry(sc);
            const [a,b]=gates[sc.params.filmEdge.format]??gates['135']!;
            const w=r.width*g.crop.width,h=r.height*g.crop.height;
            const orientation=sc.params.filmEdge.orientation;
            const ratio=(orientation?orientation>0:w>=h)?a/b:b/a;
            const width=Math.min(w,h*ratio)/r.width,height=Math.min(h,w/ratio)/r.height;
            const gateCrop={...g,lockedRatio:ratio,crop:{width,height,x:g.crop.x+(g.crop.width-width)/2,y:g.crop.y+(g.crop.height-height)/2}};
            set({sidecar:{...sc,params:{...sc.params,filmEdge:{...sc.params.filmEdge,gateCrop}}}});
          }
          void updateOriginal(sid,key);
          if(gen!==wantedGen)continue;
        }catch(e){
          if(get().engineSession!==sid)return;
          if(gen!==wantedGen)continue;
          frameImages.print=null;
          set({sourceError:true,badge:null,imageVersion:get().imageVersion+1});
          noteError(tz('Check the source photos','请检查合成原图'),e);
          return;
        }finally{if(get().engineSession===sid)set({redecoding:false})}
      }
      const side = want.placementIsRight ? 'sceneLatitudeOther' : 'sceneLatitude';
      const sl = want[side];
      const before = sentParams?.[side];
      const refit = s.sidecar.placementNeedsFit || !before ||
        before.highlightPullBack !== sl.highlightPullBack || before.shadowPullBack !== sl.shadowPullBack ||
        sentParams?.filmStock !== want.filmStock || sentParams?.printStock !== want.printStock ||
        sentParams?.exposureCompensationEV !== want.exposureCompensationEV;
      const d = sentParams ? paramsDelta(want, sentParams, s.gate) : { delta: wireParams(want), layers: new Set(['shoot']) };
      if (Object.keys(d.delta).length) {
        await host().setParams(sid, d.delta);
        sentParams = want;
      }
      if (want.simulateCapture && !framing && refit && s.gate.sceneLatitude && (sl.highlightPullBack || sl.shadowPullBack || sl.active || s.sidecar.placementNeedsFit)) {
        const response = await host().sceneLatitude(sid, { highlight_pull_back: sl.highlightPullBack, shadow_pull_back: sl.shadowPullBack });
        if (get().engineSession !== sid) return;
        if (get().sidecar.params !== s.sidecar.params) continue;
        const fit = response.fit as { params_delta?: {
          scene_latitude_active: boolean; scene_latitude_norm: string;
          scene_latitude_highlight_knee: number; scene_latitude_highlight_room: number;
          scene_latitude_shadow_knee: number; scene_latitude_shadow_room: number;
          scene_latitude_rolloff: number; scene_latitude_max_lift: number;
        }; issues?: { code: string; side: string; message: string }[];
          shadow: { minimum_pull_back: number }; highlight: { minimum_pull_back: number } };
        const delta = fit?.params_delta;
        if (!delta) {
          const issue = fit?.issues?.[0];
          const isShadow = issue?.side === 'shadow';
          const minimum = (isShadow ? fit?.shadow : fit?.highlight)?.minimum_pull_back;
          const label = isShadow ? tz('Shadow', '阴影') : tz('Highlight', '高光');
          const message = issue?.code === 'pull_back_below_minimum' && Number.isFinite(minimum)
            ? tz(label + ' pull-back must exceed ' + minimum.toFixed(2) + ' EV or be zero.',
                label + '回收量需要大于 ' + minimum.toFixed(2) + ' EV，或设为 0。')
            : tz('No valid fit. Reduce the pull-back.', '无法拟合，请减小回收量或点击自动适配。');
          // Never serialize the rejected slider against a previously fitted curve.
          const reverted = s.sidecar.placementNeedsFit || !before ? { ...sl, active: false, highlightPullBack: 0, shadowPullBack: 0 } : before;
          const restored = { ...want, [side]: reverted };
          set({ sidecar: { ...get().sidecar, params: restored, placementNeedsFit: false } });
          scheduleSave();
          const correction = paramsDelta(restored, want, s.gate);
          if (Object.keys(correction.delta).length) await host().setParams(sid, correction.delta);
          if (get().engineSession !== sid) return;
          sentParams = restored;
          // An invalid slider value is not a decode failure. Re-render the
          // restored curve so export sees a usable, current frame.
          fitWarning = {generation:gen, message};
          continue;
        }
        const fitted = { ...sl, active: delta.scene_latitude_active, norm: delta.scene_latitude_norm,
          highlightKnee: delta.scene_latitude_highlight_knee, highlightRoom: delta.scene_latitude_highlight_room,
          shadowKnee: delta.scene_latitude_shadow_knee, shadowRoom: delta.scene_latitude_shadow_room,
          rolloff: delta.scene_latitude_rolloff, maxLift: delta.scene_latitude_max_lift };
        set({ sidecar: { ...get().sidecar, params: { ...want, [side]: fitted }, placementNeedsFit: false } });
        sentParams = want;
        scheduleSave();
        continue;
      }
      sentParams = want;
      const reprint = !changed && d.layers.size === 1 && d.layers.has('print');
      if (reprint && !want.noFilm && !want.scanFilm && !want.digitalIntermediate &&
          'print_stock' in d.delta && settingsStore.getState().fastPaper && s.catalog.stock(want.printStock)?.hasPreviewLUT) {
        try {
          const preview=await host().stockPreview(sid,want.printStock);
          if(get().engineSession===sid && gen===wantedGen){
            frameImages.print={...preview,tier:"live",reprinted:true,ms:0};
            set({imageVersion:get().imageVersion+1,badge:'preview'});
          }
        } catch { /* Some film/paper pairs have no baked table. Render normally. */ }
      }
      // A cached display is useful immediately, but only the host can
      // confirm it against this open's actual metering and print record.
      const displayed=frameImages.print;
      const retained=displayed?.tier==='full' && displayed.printStamp && s.badge===null &&
        s.developing && !framing && s.selection && !exposureDraft &&
        revisits.get(displayKey(s.selection,s.sidecar,sourceStamp))?.print===displayed ? displayed : undefined;
      let r:RenderReply;
      try {
        r=await editorPrint(sid,want,s.sidecar.adjustments,retained?'full':'live',reprint,retained);
      } catch(e) {
        if(get().engineSession!==sid)return;
        if(gen!==wantedGen && e instanceof HostCallError && e.code==='cancelled')continue;
        throw e;
      }
      if (get().engineSession !== sid) return;
      if(gen!==wantedGen)continue;
      if(!!r.displayLut!==get().proPhoto)set({proPhoto:!!r.displayLut});
      frameImages.print = r;
      // The key names the exact engine inputs. Geometry and Layer 2 are
      // still drawn from the current sidecar, just as for a fresh live frame.
      const live=get();
      if(live.selection && live.nativeSize && !framing && live.sidecar.params===s.sidecar.params &&
         sentDecode===JSON.stringify(sourceRequest(live.selection,live.sidecar).decode)) {
        const key=displayKey(live.selection,live.sidecar,sourceStamp);
        if(key)revisits.put(key,{print:r,native:live.nativeSize,metadata:live.metadata,kind:live.frameKind});
      }
      presentedEV=want.exposureCompensationEV;
      const exposureGain=!get().hello?.methods?.includes('draft_ev')&&exposureDraft?.sid===sid?2**((exposureDraft.ev-presentedEV)/2.2):1;
      set({ exposureGain,imageVersion: get().imageVersion + Number(r!==displayed), badge: r.tier==='full'?'full':'preview', sourceError:false,
        status:fitWarning?.generation===gen ? fitWarning.message : '' });
      const sc = get().sidecar;
      if (!framing && gen === wantedGen && sc.state !== 'processed') {
        set({ sidecar: { ...sc, state: 'processed' } });
        scheduleSave();
      }
      if (gen === wantedGen) {
        if(r.tier==='full'){
          // No second full request or redundant full-size thumbnail copy.
          if(r!==retained)void refreshThumb();
          return;
        }
        const size = get().nativeSize;
        needsFull = !size || Math.max(size.width, size.height) > previewEdge();
        break;
      }
    }
  } catch (e) {
    if(get().engineSession===sid){
      set({sourceError:true,exposureGain:1});
      noteError(tz('Render', '渲染'), e);
    }
    return;
  } finally {
    inFlight = false;
    if (get().engineSession === sid) {
      set({ exposureRequest:false,printActivity: needsFull && !get().batchExporting ? 'waiting' : null });
    } else if (get().engineSession) {
      // A replacement frame may have opened while the old preview was draining.
      void requestPrint();
    }
  }
  scheduleFull(first||(get().developing&&settingsStore.getState().inspector==='presets'));
}

function scheduleFull(first=false) {
  if (fullTimer) clearTimeout(fullTimer);
  // An export run renders the frame itself, at the file's own resolution.
  if (get().batchExporting) return;
  const gen = wantedGen;
  if(exposureDraft)return;
  // A first RAW print is already wanted. Retain edit debouncing and
  // generation checks, but don't idle the host after showing its preview.
  fullTimer = setTimeout(() => void renderFull(gen), first?0:FULL_DELAY_MS);
}

async function renderFull(gen: number) {
  const s = get();
  const sid = s.engineSession;
  if (!sid || inFlight || gen !== wantedGen) return;
  const native = s.nativeSize;
  // A frame no larger than the preview edge is already at its own size.
  if (native && Math.max(native.width, native.height) <= previewEdge()) {
    set({ badge: 'full', printActivity: null });
    requestOriginalIfPending();
    await refreshThumb();
    return;
  }
  inFlight = true;
  set({ printActivity: 'running' });
  try {
    const t0 = performance.now();
    const r = await editorPrint(sid,s.sidecar.params,s.sidecar.adjustments,'full');
    // Dropped when the generation, selection or session moved (ARCHITECTURE §7.3).
    if (gen !== wantedGen || get().engineSession !== sid ||exposureDraft) return;
    frameImages.print = r;
    if(r.printStamp && native && s.selection && s.tool!=='crop' &&
       get().sidecar.params===s.sidecar.params && sentDecode===JSON.stringify(sourceRequest(s.selection,s.sidecar).decode)){
      const key=displayKey(s.selection,s.sidecar,sourceStamp);
      if(key)revisits.put(key,{print:r,native,metadata:s.metadata,kind:s.frameKind});
    }
    platform().log('info', `session: full render ${r.width}x${r.height} landed in ${Math.round(performance.now() - t0)} ms`);
    set({ imageVersion: get().imageVersion + 1, badge: 'full', printActivity: null });
    requestOriginalIfPending();
    await refreshThumb();
  } catch (e) {
    if (gen === wantedGen && get().engineSession === sid) noteError(tz('Full render', '全尺寸渲染'), e);
  } finally {
    inFlight = false;
    if (gen !== wantedGen) void requestPrint();
    else if (get().engineSession === sid) set({ printActivity: null });
  }
}

async function refreshThumb() {
  const s = get();
  if (!s.selection || !frameImages.print) return;
  const url = await makeThumbFromPrint(frameImages.print);
  if (url && get().selection === s.selection) {
    thumbs.setPrint(s.selection, url);
    set({ thumbVersion: get().thumbVersion + 1 });
  }
}

// -------------------------------------------------------------- persistence

let dirty = false;
let saving: Promise<boolean> | null = null;

// Poll only the active record's directory entry. Replacement by rename does
// not invalidate the watch. Never reopen or hash the RAW on an idle tick.
let acknowledged:unknown;
let watching=false;
function comparable(raw:unknown){
  if(!raw||typeof raw!=='object')return null;
  return {...raw,source:null};
}
function observeEdits(){
  if(watching||platform().kind!=='tauri')return;
  watching=true;
  let key='',stamp='',changed=0,running=false;
  setInterval(async()=>{
    const s=get(),path=s.selection,gen=openGen;
    if(s.projectId||running||!path||!s.engineSession||s.sidecar.params.pair||s.batchExporting||s.developing||s.redecoding||s.tool==='crop'||saving||dirty)return;
    running=true;
    try{
      const at=String(gen)+':'+path;
      const next=await invoke<string>('sidecar_stamp',{image:path});
      if(get().selection!==path||openGen!==gen)return;
      if(key!==at||next!==stamp){key=at;stamp=next;changed=performance.now();return}
      if(!changed||performance.now()-changed<250)return;
      const raw=await loadEdit(path);
      const current=get();
      if(gen!==openGen||current.selection!==path||dirty||saving||current.batchExporting||current.sidecar!==s.sidecar)return;
      changed=0;
      if(!raw||jsonEqual(comparable(raw),acknowledged))return;
      const fresh=decodeSidecar(raw);
      if(fresh.params.pair)return;
      await seedFrame(fresh,path,current.frames.findIndex(f=>f.path===path));
      if(gen!==openGen||dirty||saving||get().batchExporting||get().sidecar!==current.sidecar){changed=performance.now();return}
      acknowledged=comparable(raw);
      if(jsonEqual(historyEntry(fresh),historyEntry(current.sidecar))&&jsonEqual(fresh.raw,current.sidecar.raw))return;
      set({sidecar:fresh,savedGeometry:{...current.savedGeometry,[path]:fresh.geometry},undo:[],redo:[],status:tz('External edits loaded','已载入外部修改')});
      if(!jsonEqual(fresh.decode,current.sidecar.decode))scheduleRedecode();
      else void requestPrint();
    }catch(e){
      changed=0;
      if(key!==String(gen)+':'+path){key=String(gen)+':'+path;noteError(tz('Watch settings','监听设置'),e)}
    }finally{running=false}
  },120);
}
let interactiveSession=true;
function scheduleSave() {
  if(!interactiveSession)return;
  dirty = true;
  if (saveTimer) clearTimeout(saveTimer);
  saveTimer = setTimeout(() => void flushSave(), settingsStore.getState().autoSave*1000||500);
}

// Serialize edits and include the write that a debounce timer already started.
export async function flushSave(): Promise<boolean> {
  // A native discard prompt is asynchronous. Do not save the very edit
  // whose fate the user is still deciding, even if the file lock clears.
  if(get().discardPending)return false;
  while (dirty || saving) {
    if (saving) {
      if (!await saving) return false;
      continue;
    }
    if (saveTimer) clearTimeout(saveTimer);
    saveTimer = null;
    dirty = false;
    const {selection,sidecar} = get();
    if (!selection) continue;
    saving = saveFrame(selection,sidecar).finally(()=>{ saving=null; });
    if (!await saving) return false;
  }
  return true;
}

export async function retrySave(){
  const id=get().projectId;
  if(!await flushSave()||!id||get().projectId!==id||!get().queueFailure)return;
  // The queue handler owns its error and leaves the retry action visible.
  await persistQueue().catch(()=>{});
}

function clearSaveFailure(kind:'saveFailure'|'queueFailure'='saveFailure'){
  const {lastError,status}=get();
  const saveFailure=get()[kind];
  if(!saveFailure)return;
  // Keep unrelated errors reported while the write was in flight.
  set({[kind]:undefined,
    lastError:lastError===saveFailure.lastError?null:lastError,
    status:status===saveFailure.status?'':status});
}

async function saveFrame(path:string,sidecar:Sidecar) {
  try {
    const encoded=encodeSidecar(sidecar);
    await saveEdit(path,encoded,get().undo.length>0);
    if(path===get().selection){
      acknowledged=comparable(JSON.parse(JSON.stringify(encoded)));
      if(!dirty)clearSaveFailure();
    }
    set({savedGeometry:{...get().savedGeometry,[path]:sidecar.geometry}});
    return true;
  } catch(e) {
    dirty = true;
    noteError(tz('Saving settings','保存设置'),e,true);
    return false;
  }
}

export async function canLeaveFrame() {
  if(await flushSave())return true;
  const s=get();
  if(s.discardPending)return false;
  set({discardPending:true});
  let discard=false;
  try{
    discard=await platform().confirm('FrameMatter',tz(
      'Could not save edits. Discard unsaved changes and continue?',
      '编辑未能保存。放弃未保存的改动并继续吗？'));
  }finally{
    set({discardPending:false});
  }
  if(!discard || get().selection!==s.selection || get().sidecar!==s.sidecar)return false;
  dirty=false;
  clearSaveFailure();
  if(saveTimer)clearTimeout(saveTimer);
  saveTimer=null;
  return true;
}

function pushUndo() {
  const now = performance.now();
  if (now - lastUndoAt < 500) return;
  lastUndoAt = now;
  const sc = get().sidecar;
  const undo = [...get().undo, historyEntry(sc)].slice(-60);
  set({ undo, redo: [] });
}

export async function applyLook(look:Look,selected=false) {
  const s=get();
  if (!s.selection || s.batchExporting) return '';
  const targets=selected && s.picked.length?s.picked:[s.selection];
  const offline=targets.filter(path=>path!==s.selection);
  const failures:string[]=[];
  let writes=0;
  if(targets.includes(s.selection)&&changed(look,s.sidecar,isRawPath(s.selection),get().catalog)){
    const next=projectLook(look,s.sidecar,isRawPath(s.selection),get().catalog);
    if(next.params!==get().sidecar.params)next.params=compatible(next.params);
    lastUndoAt=-Infinity;
    pushUndo();
    lastUndoAt=-Infinity;
    set({sidecar:{...next,state:'stale'}});
    scheduleSave();
    if(!jsonEqual(next.decode,s.sidecar.decode))scheduleRedecode();
    else void requestPrint();
    writes++;
  }
  if(offline.length){
    set({batchExporting:true});
    try{
      for(const path of offline){
        try {
          const raw=await loadEdit(path);
          const target=raw?decodeSidecar(raw):importedSidecar();
  await seedFrame(target,path,get().frames.findIndex(f=>f.path===path));
          if(!changed(look,target,isRawPath(path),get().catalog))continue;
          const next=projectLook(look,target,isRawPath(path),get().catalog);
          if(next.params!==get().sidecar.params)next.params=compatible(next.params);
          await saveEdit(path,encodeSidecar({...next,state:'stale'}));
          set({processed:{...get().processed,[path]:false}});
          writes++;
        }catch{failures.push(baseName(path))}
      }
    } finally {set({batchExporting:false})}
  }
  return tz('Updated '+writes+' photos','已更新 '+writes+' 张照片')+
    (failures.length?tz(' · Failed: ',' · 保存失败 ')+failures.join(', '):'');
}

/** The single door for a Layer 1 edit. */
export function setParams(fn: (p: FilmParams) => FilmParams) {
  const s = get();
  if (s.batchExporting) return;
  let next = fn(s.sidecar.params);
  if(next.paperBorder&&next.filmEdge.active){
    next=next.paperBorder!==s.sidecar.params.paperBorder?{...next,filmEdge:{...next.filmEdge,active:false}}:{...next,paperBorder:''};
  }
  if(next.pair?.left?.path!==s.sidecar.params.pair?.left?.path||next.pair?.right?.path!==s.sidecar.params.pair?.right?.path)pairExif.clear();
  if (jsonEqual(next, s.sidecar.params)) return;
  const old=s.sidecar.params;
  if(old.simulateCapture!==next.simulateCapture){exposureDraft=null;committed=undefined;set({badge:null,exposureGain:1})}
  set({exposureRequest:old.exposureCompensationEV!==next.exposureCompensationEV});
  const discrete=old.filmEdge.active!==next.filmEdge.active||old.paperBorder!==next.paperBorder||
    old.simulateCapture!==next.simulateCapture||old.filmStock!==next.filmStock||old.printStock!==next.printStock||
    old.noFilm!==next.noFilm||old.scanFilm!==next.scanFilm||old.digitalIntermediate!==next.digitalIntermediate;
  if(discrete)lastUndoAt=-Infinity;
  pushUndo();
  if(discrete)lastUndoAt=-Infinity;
  set({ sidecar: { ...get().sidecar, params: next, state: get().sidecar.state === 'processed' ? 'stale' : get().sidecar.state } });
  scheduleSave();
  if(!s.engineSession&&s.sourceError&&s.selection){void develop(s.selection,++openGen);return}
  void requestPrint();
}

/** A Layer 2 edit: one draw. */
export function currentGrade(s:SessionState){
  return (s.hole?s.sidecar.params.pair?.[s.hole]?.grade:undefined)??s.sidecar.adjustments;
}
export function setAdjustments(fn: (a: Adjustments) => Adjustments) {
  const s = get();
  if(s.batchExporting)return;
  const key=s.hole,pair=s.sidecar.params.pair,h=key&&pair?.[key];
  if(h&&key&&pair){
    const grade=fn(h.grade??s.sidecar.adjustments);
    setParams(p=>({...p,pair:{...pair,[key]:{...h,grade}}}));
    return;
  }
  const next = fn(s.sidecar.adjustments);
  if (jsonEqual(next, s.sidecar.adjustments)) return;
  pushUndo();
  set({ sidecar: { ...s.sidecar, adjustments: next } });
  if(separate(pair))void requestPrint();
  scheduleSave();
}

/** A geometry edit: one draw (and the film format, when a crop re-maps it). */
export function setGeometry(fn: (g: Geometry) => Geometry, opts: { coalesce?: boolean } = {}) {
  const s = get();
  if(onFilm(s.sidecar)){
    const old=cropGeometry(s.sidecar);
    const gateCrop=fn(old);
    if(jsonEqual(old,gateCrop))return;
    if(!opts.coalesce)pushUndo();
    const params=s.sidecar.params;
    set({sidecar:{...s.sidecar,params:{...params,filmEdge:{...params.filmEdge,gateCrop}}}});
    scheduleSave();
    if(s.tool!=='crop')void requestPrint();
    return;
  }
  const next = fn(s.sidecar.geometry);
  if (jsonEqual(next, s.sidecar.geometry)) return;
  if (!opts.coalesce) pushUndo();
  set({ sidecar: { ...s.sidecar, geometry: next }, savedGeometry: s.selection ? { ...s.savedGeometry, [s.selection]: next } : s.savedGeometry });
  scheduleSave();
  if(cutsFrame(s.sidecar)&&s.tool!=='crop')void requestPrint();
  else if ((get().sidecar.params.cropScaleOverride ?? settingsStore.getState().recalculateEffectsAfterCrop)) recomputeFilmFormat();
}

/**
 * A decode edit (camera white balance): the host decodes the file again
 * (`redecode`, R2) and the frame re-renders with the same params. Debounced:
 * a decode is the slow part of an open, so a drag decodes once it settles.
 */
export async function balanceInput(x?:number,y?:number){
 const s=get(),session=s.engineSession;
 if(!session||s.batchExporting||s.sidecar.params.pair)return;
 try{
  const {result}=await host().transport.request('input_balance',{session,automatic:x===undefined,x,y});
  if(get().engineSession!==session||s.sidecar!==get().sidecar)return;
  const key=s.sidecar.params.simulateCapture?'inputBalance':'manualInput';
  setDecode(d=>({...d,[key]:{...d[key],warmth:Number(result.warmth),tint:Number(result.tint)}}));
 }catch(e){if(get().engineSession===session)noteError(tz('Input white balance','输入白平衡'),e)}
}
export function startPick(picker:'neutral'|'curve'|'point'|'input'){
  set({picker,status:picker==='point'?tz('Click a colour · Esc cancels','点击取样颜色，Esc 取消'):picker!=='curve'?tz('Click a neutral patch · Esc cancels','点击中性色区域，Esc 取消'):tz('Click the image to add an RGB point','点击图像添加 RGB 曲线点')});
}
export async function pickAt(x:number,y:number){
  const s=get(),sid=s.engineSession;
  if(!sid||!s.picker||x<0||x>1||y<0||y>1)return;
  set({picker:null,status:''});
  if(s.picker==='point'){
    const f=frameImages.print;
    if(!f||s.sidecar.params.pair)return;
    const rgb:[number,number,number]=[0,0,0];
    let n=0;
    const cx=Math.round(x*(f.width-1)),cy=Math.round(y*(f.height-1));
    for(let j=Math.max(0,cy-1);j<=Math.min(f.height-1,cy+1);j++)for(let i=Math.max(0,cx-1);i<=Math.min(f.width-1,cx+1);i++){
      for(const k of [0,1,2] as const)rgb[k]+=f.data[(j*f.width+i)*4+k]!/255;
      n++;
    }
    const pointColor=samplePoint([rgb[0]/n,rgb[1]/n,rgb[2]/n],s.sidecar.adjustments,f.displayLut?PROPHOTO_MID_GREY:SRGB_MID_GREY);
    if(pointColor)setAdjustments(a=>({...a,pointColor}));
    else set({status:tz('Choose a coloured area','请选取有颜色的区域')});
    return;
  }
  if(s.picker==='input')return balanceInput(x,y);
  if(s.picker==='curve'){
    const frame=frameImages.print;
    if(!frame)return;
    const i=4*(Math.floor(y*(frame.height-1))*frame.width+Math.floor(x*(frame.width-1)));
    const c=frame.data;
    const v=(.2126*c[i]!+.7152*c[i+1]!+.0722*c[i+2]!)/255;
    setAdjustments(a=>({...a,curves:{...a.curves,rgb:insertPoint(a.curves.rgb,v,evaluateCurve(a.curves.rgb,v)).curve}}));
    return;
  }
  try {
    const reply=await host().transport.request('pick_neutral',{session:sid,x,y},{timeoutMs:180000});
    if(get().engineSession!==sid||get().sidecar.decode!==s.sidecar.decode)return;
    const {temperature_k,tint}=reply.result;
    if(typeof temperature_k==='number'&&typeof tint==='number')
      setDecode(d=>({...d,whiteBalance:'Custom',temperature:temperature_k,tint}));
  }catch(e){if(get().engineSession===sid)noteError(tz('Neutral picker','中性色取样'),e)}
}
export function setDecode(fn: (d: DecodeSettings) => DecodeSettings) {
  const s = get();
  if (s.batchExporting) return;
  const next = fn(s.sidecar.decode);
  if (jsonEqual(next, s.sidecar.decode)) return;
  pushUndo();
  set({ sidecar: { ...get().sidecar, decode: next, state: get().sidecar.state === 'processed' ? 'stale' : get().sidecar.state } });
  scheduleSave();
  scheduleRedecode();
}

/** Whether this host can re-decode (it lists `redecode` in `hello.methods`). */
export function hostRedecodes(methods: readonly string[] | undefined): boolean {
  return !!methods?.includes('redecode');
}

let decodeTimer: ReturnType<typeof setTimeout> | null = null;
/** The wire decode the engine session was last decoded with. */
let sentDecode: string | null = null;
const REDECODE_DELAY_MS = 350;

function scheduleRedecode() {
  if (decodeTimer) clearTimeout(decodeTimer);
  if (get().printActivity === 'waiting') set({ printActivity: null });
  // Whatever full render was coming would show the old decode.
  if (fullTimer) clearTimeout(fullTimer);
  wantedGen++;
  decodeTimer = setTimeout(() => void redecodeNow(), REDECODE_DELAY_MS);
}

async function redecodeNow() {
  decodeTimer = null;
  const s = get();
  const sid = s.engineSession;
  if (!sid || !s.selection) return;
  const wire = sourceRequest(s.selection,s.sidecar,isRawFrame()).decode;
  const key = JSON.stringify(wire);
  if ((!wire&&!sentDecode?.includes('"direct"')&&!sentDecode?.includes('"input"')) || key === sentDecode || !hostRedecodes(s.hello?.methods)) {
    void requestPrint();
    return;
  }
  set({ redecoding: true, status: tz('Decoding with the new white balance…', '正在以新的白平衡解码…') });
  try {
    const r = await host().redecode(sid, wire??{});
    if(get().engineSession===sid && s.hello?.methods?.includes('display_lut'))
      void updateOriginal(sid,key);
    if (get().engineSession !== sid) return;
    sentDecode = key;
    set({ nativeSize: { width: r.width, height: r.height }, metadata: r.metadata ?? get().metadata, status: '' });
    void requestPrint();
  } catch (e) {
    if (get().engineSession === sid) noteError(tz('White balance', '白平衡'), e);
  } finally {
    if (get().engineSession === sid) set({ redecoding: false });
  }
}

function isRawFrame(): boolean {
  const s = get();
  if (s.frameKind) return s.frameKind === 'raw';
  return !!s.selection && isRawPath(s.selection);
}

export function beginGesture() {
  pushUndo();
  lastUndoAt = performance.now();
}

function restore(e: UndoEntry) {
  const s = get();
  const decodeMoved = !jsonEqual(e.decode, s.sidecar.decode);
  set({ sidecar: { ...s.sidecar, ...e } });
  scheduleSave();
  if (decodeMoved) scheduleRedecode();
  else void requestPrint();
}

export function undo() {
  const s = get();
  if (s.batchExporting || !s.selection) return;
  const prev = s.undo[s.undo.length - 1];
  if (!prev) return;
  const cur = historyEntry(s.sidecar);
  set({ undo: s.undo.slice(0, -1), redo: [...s.redo, cur] });
  lastUndoAt = 0;
  restore(prev);
  set({ status: tz(`Undo — ${get().undo.length} steps left.`, `撤销 — 还剩 ${get().undo.length} 步。`) });
}

export function redo() {
  const s = get();
  if (s.batchExporting || !s.selection) return;
  const next = s.redo[s.redo.length - 1];
  if (!next) return;
  const cur = historyEntry(s.sidecar);
  set({ redo: s.redo.slice(0, -1), undo: [...s.undo, cur] });
  lastUndoAt = 0;
  restore(next);
}

// ------------------------------------------------------------ film format

export function aspectOf(): number {
  const n = get().nativeSize;
  if (!n) return 1.5;
  const g = get().sidecar.geometry;
  if ((get().sidecar.params.cropScaleOverride ?? settingsStore.getState().recalculateEffectsAfterCrop)) {
    const o = outputSize(g, n);
    return Math.max(o.width, o.height) / Math.min(o.width, o.height);
  }
  return Math.max(n.width, n.height) / Math.max(1, Math.min(n.width, n.height));
}

function cropScale(): number {
  if (!(get().sidecar.params.cropScaleOverride ?? settingsStore.getState().recalculateEffectsAfterCrop)) return 1;
  const c = get().sidecar.geometry.crop;
  return 1 / Math.max(Math.max(c.width, c.height), 1e-3);
}

function derived(side: FilmSide, mm: number) {
  return filmFormatMM(side, mm, aspectOf(), cropScale());
}

export function recomputeFilmFormat() {
  // With a film edge the host returns the gate dimensions. The render wire
  // already uses the gate's own width. Preserve the underlying source format.
  const sc=get().sidecar;
  if(onFilm(sc))return;
  const p = sc.params;
  const mm = derived(p.filmSide, p.sideLengthMM);
  // Derived, not an edit: no undo step (the Mac writes it before the open).
  if (Math.abs(mm - p.filmFormatMM) > 0.001) {
    set({ sidecar: { ...get().sidecar, params: { ...get().sidecar.params, filmFormatMM: mm } } });
    scheduleSave();
    void requestPrint();
  }
}

export function setFilmFrame(id: string) {
  setParams((p) => {
    const f = filmFrameNamed(id);
    const side = id === FILM_FRAME_CUSTOM.id ? p.sideLengthMM : p.filmSide === 'short' ? f.short : f.long;
    return { ...p, filmFrame: f.id, sideLengthMM: side, filmFormatMM: derived(p.filmSide, side) };
  });
}
export function setFilmSide(side: FilmSide) {
  setParams((p) => {
    const mm = p.filmFrame !== FILM_FRAME_CUSTOM.id ? (side === 'short' ? filmFrameNamed(p.filmFrame).short : filmFrameNamed(p.filmFrame).long) : p.sideLengthMM;
    return { ...p, filmSide: side, sideLengthMM: mm, filmFormatMM: derived(side, mm) };
  });
}
export function setSideLengthMM(mm: number) {
  setParams((p) => {
    const v = clamp(mm, 1, 500);
    return { ...p, filmFrame: FILM_FRAME_CUSTOM.id, sideLengthMM: v, filmFormatMM: derived(p.filmSide, v) };
  });
}

// ------------------------------------------------------------------ library

// Explicit opens replace the roll. File drops build it one batch at a time.
const pathKey = (path: string) => path.includes('\\') || /^[a-z]:\//i.test(path)
  ? path.replaceAll('/', '\\').toLowerCase() : path;

let dropQueue = Promise.resolve();
export function dropPaths(paths: string[]) {
  if (!paths.length || get().batchExporting) return Promise.resolve();
  // Do not let two simultaneous directory expansions overwrite one another.
  const task = dropQueue.then(async () => {
    if (get().batchExporting) return;
    if(get().homeOpen){
      if(!get().settingsOpen&&!get().aboutOpen)await createFromSelection(paths);
      return;
    }
    const known = new Map(get().frames.map(f => [pathKey(f.path), f.path]));
    if (paths.every(path => known.has(pathKey(path)))) {
      if (paths.length === 1) click(known.get(pathKey(paths[0]!))!);
      return;
    }
    await openSelection(paths, undefined, true);
  });
  dropQueue = task.catch(e => noteError(tz('Import', '导入'), e));
  return dropQueue;
}

// Do not switch away from an active project for a cancelled or empty selection.
export async function createFromSelection(paths:string[],directory?:string){
  if(!paths.length||get().batchExporting)return;
  const request=++libraryRequest;
  const files=await expandSelection(paths,directory);
  if(request!==libraryRequest||get().batchExporting)return;
  if(!files.length)throw Error(tz('No supported photographs.','没有可以打开的照片。'));
  const now=new Date();
  const pad=(n:number)=>String(n).padStart(2,'0');
  const base=paths.length===1?baseName(paths[0]!):
    now.getFullYear()+'-'+pad(now.getMonth()+1)+'-'+pad(now.getDate())+' '+pad(now.getHours())+'.'+pad(now.getMinutes());
  const records=await project<{title?:string}[]>('list');
  const names=new Set(records.map(r=>r.title));
  let title=base||'FrameMatter';
  for(let n=2;names.has(title);n++)title=(base||'FrameMatter')+' '+n;
  if(request!==libraryRequest||get().batchExporting)return;
  await checkpoint(settingsStore.getState().automaticCopies);
  if(request!==libraryRequest||get().batchExporting)return;
  const id=await project<string>('new','',title);
  if(request!==libraryRequest||get().batchExporting)return;
  await switchProject(id,true);
  if(get().projectId!==id)return;
  await openSelection(paths,directory,true,files);
  if(get().projectId!==id)return;
  if(!get().frames.length)throw Error(get().lastError??tz('No supported photographs.','没有可以打开的照片。'));
  set({homeOpen:false});
  if(!get().selection)await select(get().frames[0]!.path);
}
export function openFolder(dir: string) {
  return openSelection([dir], dir);
}

export function openPaths(paths: string[]) {
  return openSelection(paths);
}

let libraryRequest = 0;
async function expandSelection(paths:string[],directory?:string){
  return directory ? (settingsStore.getState().recursive&&platform().kind==='tauri'
      ?await invoke<FileEntry[]>('list_images',{dir:directory,recursive:true}):await platform().listImages(directory)) : await platform().expandPaths(paths);
}
async function openSelection(paths: string[], directory?: string, append = false, prepared?:FileEntry[]) {
  if (get().batchExporting || !paths.length) return;
  const request = ++libraryRequest;
  try {
    const pairPath = paths.find(p => /\.spektrapair$/i.test(p));
    if (pairPath) return await importPair(pairPath);
    const expanded = prepared ?? await expandSelection(paths,directory);
    if (request !== libraryRequest || get().batchExporting) return;
    if (directory || (paths.length === 1 && expanded.length > 1)) {
      expanded.sort((a,b) => a.name.localeCompare(b.name, undefined, {numeric: true}));
    }
    const unique = new Map<string, FileEntry>();
    for (const file of expanded) {
      const key = pathKey(file.path);
      if (!unique.has(key)) unique.set(key, file);
    }
    const files = [...unique.values()];
    const first = files[0];
    if (!first) {
      set({ status: tz('Nothing there FrameMatter can open.', '没有 FrameMatter 能打开的文件。') });
      return;
    }
    if ((append && get().frames.length)||get().projectId) {
      const seen = new Set(get().frames.map(f => pathKey(f.path)));
      const additions = files.filter(f => !seen.has(pathKey(f.path)));
      if (additions.length) {
        let batch = get().projectId?additions:await withPairs(additions);
        if (request !== libraryRequest || get().batchExporting) return;
        const state = get();
        const prefs = settingsStore.getState();
        const prior = orderedFrames(state, state.sidecar.state, 'all', prefs.stripSort);
        let legacy:Record<string,unknown>={};
        const skipped:string[]=[];
        const warnSkipped=()=>{
          const message=tz("Skipped unreadable photos","已跳过无法读取的照片")+" ("+skipped.length+"): "+skipped.join(" · ");
          set({status:message,lastError:message});
        };
        if(state.projectId){
          const plan=await project<{legacy:Record<string,unknown>;rejected:Record<string,string>}>(
            'prepare_import',state.projectId,batch.map(f=>f.path));
          if(state.projectId!==get().projectId||request!==libraryRequest)return;
          legacy=plan.legacy;
          for(const [path,reason] of Object.entries(plan.rejected))skipped.push(baseName(path)+" ("+dirName(path)+"): "+reason);
          batch=batch.filter(f=>!Object.hasOwn(plan.rejected,f.path));
          if(!batch.length){warnSkipped();return}
        }
        const frames = prior.concat(batch.filter(f => !seen.has(pathKey(f.path))));
        if(state.projectId){
          const seeds=Object.fromEntries(Object.entries(legacy).map(([path,v])=>[path,encodeSidecar(decodeSidecar(v))]));
          // Freeze the defaults at import, even when selection is disabled.
          // Templates are shared per input kind. Frame seeds are assigned at open.
          const initial:Record<string,unknown>={},kinds:Record<string,string>={};
          const stale=()=>state.projectId!==get().projectId||request!==libraryRequest;
          for(const {path} of batch){
            if(Object.hasOwn(seeds,path)||path.endsWith('.spektrapair'))continue;
            const kind=isRawPath(path)?'raw':'rgb';
            if(!initial[kind])initial[kind]=encodeSidecar(await importDefaults(path,prefs,stale));
            if(stale())return;
            kinds[path]=kind;
          }
          await persistQueue(frames,seeds,{...initial,kinds});
          if(state.projectId!==get().projectId||request!==libraryRequest)return;
        }
        prefs.set('stripFilter', 'all');
        prefs.set('stripSort', 'manual');
        thumbs.index(frames);
        set({ frames,folder:state.folder||dirName(first.path), thumbVersion: state.thumbVersion + 1 });
        void platform().setTitle('FrameMatter — ' + tz(frames.length + ' files', frames.length + ' 个文件'));
        readFrameStates(batch, libraryGeneration);
        if(skipped.length)warnSkipped();
      }
      if(!additions.length&&get().projectId){
        if(settingsStore.getState().warnDuplicate)set({status:tz('Already in the project','照片已在本项目中')});
        return;
      }
      if (files.length === 1&&settingsStore.getState().selectNew) {
        const target = get().frames.find(f => pathKey(f.path) === pathKey(first.path));
        if (target) await select(target.path);
      }
      return;
    }
    const folder = directory ?? dirName(first.path);
    const title = paths.length === 1 ? baseName(paths[0]!) : tz(files.length + ' files', files.length + ' 个文件');
    if (!await setLibrary(folder, files, title, request)) return;
    if (directory) settingsStore.getState().set('lastFolder', directory);
    // Count the source photographs before inserting saved half-frame projects.
    if (files.length === 1) await select(first.path);
  } catch (e) {
    if (request === libraryRequest) noteError(tz('Opening', '打开'), e);
  }
}

// A folder can belong to several projects. Never infer edit ownership from its path.
function libraryGuard(){
  const request=libraryRequest, id=get().projectId;
  return ()=>request!==libraryRequest||id!==get().projectId||get().batchExporting;
}
export async function importPair(path?:string){
  const stale=libraryGuard();
  if(get().batchExporting)return;
  try{
    if(!path){
      const {open}=await import('@tauri-apps/plugin-dialog');
      path=await open({filters:[{name:'Half-frame',extensions:['spektrapair']}]})??undefined;
    }
    if(!path||stale())return;
    const raw=await invoke('pair_read',{path});
    const sources=pairSources(raw);
    const folder=dirName(path);
    const files=await platform().listImages(folder);
    const resolve=async(src:string|null)=>{
      if(!src)return null;
      const found=files.find(f=>f.name.toLowerCase()===baseName(src).toLowerCase());
      if(found)return found.path;
      const [picked]=await platform().pickFiles(tz('Locate ','重新定位 ')+baseName(src));
      if(!picked||picked.endsWith('.spektrapair'))throw Error(tz('Import cancelled','已取消导入'));
      return picked;
    };
    const left=await resolve(sources.left);
    const right=sources.left===sources.right?left:await resolve(sources.right);
    if(sources.left!==sources.right&&left===right)throw Error(tz('Ambiguous source names','原图重名，请分别定位'));
    const sc=decodePair(raw,{left,right});
    const home=dirName((left||right)!);
    const key=joinPath(home,'Half-frame-'+Date.now()+'.spektrapair');
    const list=await pairs();
    if(stale())return;
    await saveEdit(key,encodeSidecar(sc));
    if(stale())return;
    if(get().projectId){
      set({frames:[...get().frames,pairEntry(key)],folder:get().folder||home});
      await persistQueue();
      if(stale())return;
    }else{
      await platform().storeWrite('Pairs','index.json',[...list,key]);
      const images=await platform().listImages(home);
      if(stale()||!await setLibrary(home,images))return;
    }
    await select(key);
    if(get().selection!==key)return;
    setTool('crop');
  }catch(e){noteError(tz('Import pair','导入半格'),e)}
}
export async function exportPair(macFolder:string){
  const s=get();
  if(!s.folder||!s.sidecar.params.pair||s.batchExporting)return;
  try{
    const data=encodePair(s.sidecar,s.folder,macFolder);
    const path=await invoke<string|null>('workflow_save',{kind:'pair',data});
    if(path)set({status:tz('Saved ','已保存 ')+path});
  }catch(e){noteError(tz('Export pair','导出半格'),e)}
}
const pairEntry=(path:string)=>({path,name:baseName(path),size:0,mtime_ms:0});
async function pairs(){
  if(get().projectId)return get().frames.map(f=>f.path).filter(p=>p.endsWith('.spektrapair'));
  const list=await platform().storeRead('Pairs','index.json');
  return Array.isArray(list)?list.filter((v):v is string=>typeof v==='string'&&v.endsWith('.spektrapair')):[];
}
export async function makeHole(path:string):Promise<Hole>{
  const raw=await loadEdit(path);
  const sc=raw?decodeSidecar(raw):importedSidecar();
  return {...holeDefault,path,geometry:sc.geometry,decode:sc.decode,ev:sc.params.exposureCompensationEV,auto:sc.params.autoExposure,
    meter:sc.params.autoExposureMethod??'adaptive'};
}
export async function replaceSlot(key:'left'|'right',file?:string){
  const s=get(),pair=s.sidecar.params.pair;
  if(!pair||s.batchExporting)return;
  try{
    const path=file??(await platform().pickFiles(tz('Choose a photo','选择照片')))[0];
    if(!path)return;
    await host().probe(path);
    const hole=await makeHole(path);
    const current=get();
    if(current.selection!==s.selection||current.sidecar.params.pair!==pair||current.batchExporting)return;
    set({hole:key});
    setParams(p=>({...p,pair:{...pair,[key]:hole}}));
  }catch(e){noteError(tz('Replace frame','替换照片'),e)}
}
export async function createPair(second?:string){
  const s=get(),first=s.selection,stale=libraryGuard();
  if(!first||!s.folder||s.sidecar.params.pair||s.batchExporting)return;
  try{
    if(!await canLeaveFrame()||stale()||get().selection!==first)return;
    const other=second??s.picked.find(v=>v!==first&&!v.endsWith('.spektrapair'));
    const [left,right,list]=await Promise.all([makeHole(first),other?makeHole(other):null,pairs()]);
    if(stale()||get().selection!==first||s.sidecar!==get().sidecar)return;
    const path=joinPath(s.folder,'Half-frame-'+Date.now()+'.spektrapair');
    const p=s.sidecar.params;
    const sc={...newSidecar(),adjustments:s.sidecar.adjustments,params:{...p,autoExposure:false,exposureCompensationEV:0,
      pair:{left,right,turned:false,spacing:1},filmFrame:'Custom',filmSide:'long' as const,sideLengthMM:24,filmFormatMM:24,
      filmEdge:{...p.filmEdge,format:'135_half',pair:true,active:false}}};
    await saveEdit(path,encodeSidecar(sc));
    if(!s.projectId)await platform().storeWrite('Pairs','index.json',[...list,path]);
    if(stale()||get().folder!==s.folder||get().selection!==first)return;
    set({frames:[...get().frames,pairEntry(path)],picked:[path]});
    await select(path);
    if(get().selection===path){
      setTool('crop');
      set({hole:right?undefined:'right'});
    }
  }catch(e){noteError(tz('Half frame','半格'),e)}
}
export async function forgetPair(){
  const s=get(),path=s.selection,stale=libraryGuard();
  if(!s.sidecar.params.pair||!path||s.batchExporting)return;
  const frames=s.frames.filter(f=>f.path!==path);
  if(!frames.length)return;
  if(!s.projectId)await platform().storeWrite('Pairs','index.json',(await pairs()).filter(v=>v!==path));
  if(stale()||get().selection!==path||get().frames!==s.frames)return;
  set({frames,picked:[frames[0]!.path]});
  await select(frames[0]!.path);
}
export function sourceReady(){
  const s=get();
  return !s.sourceError&&!s.redecoding&&!inFlight&&!!s.selection&&
    sentDecode===JSON.stringify(sourceRequest(s.selection,s.sidecar,isRawFrame()).decode);
}
async function withPairs(input: FileEntry[]) {
  const files = [...input];
  const folders = new Set(input.map(f => pathKey(dirName(f.path))));
  const saved = await pairs().catch(() => []);
  const projects = [...new Set(saved)].filter(path => folders.has(pathKey(dirName(path))));
  const sides = await Promise.all(projects.map(path => loadEdit(path).catch(() => null)));
  projects.forEach((path, i) => {
    const pair = sides[i] ? decodeSidecar(sides[i]).params.pair : null;
    if (!pair) return;
    const left = pair.left?.path;
    const index = left ? files.findIndex(f => pathKey(f.path) === pathKey(left)) : -1;
    files.splice(index < 0 ? files.length : index + 1, 0, pairEntry(path));
  });
  return files;
}

let libraryGeneration = 0;
async function setLibrary(folder: string, input: FileEntry[], title = baseName(folder), request = ++libraryRequest, projectId:string|null=null) {
  let files = projectId||!input.length?input:await withPairs(input);
  const folders = new Set(input.map(f => pathKey(dirName(f.path))));
  const stale = () => request !== libraryRequest || get().batchExporting;
  if (stale()) return false;
  if (!await canLeaveFrame()) throw Error(tz('Unsaved edits','有未保存的编辑'));
  if (stale()) return false;
  ++openGen;
  ++selectionRequest;
  await closeEngineSession();
  if (stale()) return false;
  thumbs.reset();
  lastBrowse=-Infinity;
  clearRevisits();
  clearCards();
  frameImages.print = null;
  frameImages.original = null;
  try{
    const order:unknown=JSON.parse(localStorage.getItem('frameOrder:'+folder)??'null');
    if (!projectId && folders.size === 1 && Array.isArray(order) && order.every(v => typeof v === 'string')) {
      // FrameOrder.ordered: new photos follow their original neighbour,
      // even when that neighbour was manually moved in an earlier session.
      const groups = new Map<string, FileEntry[]>(order.map(path => [pathKey(path), []]));
      const leading: FileEntry[] = [];
      let group = leading;
      for (const file of files) {
        group = groups.get(pathKey(file.path)) ?? group;
        group.push(file);
      }
      files = leading.concat([...groups.values()].flat());
    }
  }catch{ /* A damaged order cannot block opening a roll. */ }
  thumbs.index(files);
  const prefs = settingsStore.getState();
  prefs.set('stripFilter', 'all');
  prefs.set('stripSort', files.every((f,i) => !i || files[i-1]!.name.localeCompare(f.name, undefined, {numeric:true}) <= 0) ? 'asc' : 'manual');
  set({
    projectId,queueFailure:undefined,presetWarning:undefined,failedSync:undefined,saveFailure:undefined,offline:[],folder, frames: files, processed: {}, selection: null, picked: [], savedGeometry: {},
    thumbVersion: get().thumbVersion + 1, imageVersion: get().imageVersion + 1,
    sidecar: newSidecar(), nativeSize: null, metadata: null, frameKind: null, badge: null,
    hoverValue: undefined, hole: undefined, sourceError: false, proPhoto: false, picker: null,
    developing: false, redecoding: false, showingOriginal: false, comparing: false,
    tool: 'select', undo: [], redo: [], status: '', lastError: null,
    view: { fit: true, zoom: 1, cx: 0.5, cy: 0.5 },
  });
  void platform().setTitle('FrameMatter — ' + title);
  readFrameStates(files, ++libraryGeneration);
  return true;
}

function readFrameStates(files: FileEntry[], generation: number) {
  // The thumbnails' crop masks come from each frame's saved geometry.
  const id=get().projectId;
  const summaries=id?project<Record<string,unknown>>('summaries',id,files.map(f=>f.path)):null;
  void Promise.all(
    files.map(async (f) => {
      const raw = summaries?(await summaries)[f.path]:await loadEdit(f.path);
      return raw ? ([f.path, decodeSidecar(raw)] as const) : null;
    }),
  ).then((rows) => {
    const g: Record<string, Geometry> = {};
    if (generation !== libraryGeneration) return;
    const processed: Record<string, boolean> = {};
    for (const r of rows) if (r) {
      g[r[0]] = r[1].geometry;
      processed[r[0]] = r[1].state === 'processed';
    }
    set({ processed: { ...processed, ...get().processed } });
    set({ savedGeometry: { ...g, ...get().savedGeometry } });
  }).catch(e=>{if(generation===libraryGeneration)noteError(tz('Read photo settings','读取照片编辑'),e)});
}

async function closeEngineSession(openingPath: string | null = null) {
  pendingOriginal=undefined;
  exposureDraft = null;
  set({rangeOnly:false,draftBusy:false,exposureRequest:false});
  committed=undefined;clearTimeout(draftTimer);draftTimer=undefined;
  presentedEV=undefined;
  set({exposureGain:1});
  const sid = get().engineSession;
  set({ engineSession: null, openingPath, printActivity: null, developing: false, redecoding: false });
  sentParams = null;
  sentDecode = null;
  wantedGen++;
  if (fullTimer) clearTimeout(fullTimer);
  if (decodeTimer) clearTimeout(decodeTimer);
  decodeTimer = null;
  sourceStamp='';
  cancelEditorRender();
  if (sid) await host().close(sid).catch(() => {});
}

/** A plain click: picks exactly this frame and opens it (`Session.click`). */
export function moveFrame(from:string,to:string){
  const s=get();
  if(!s.folder||s.batchExporting||from===to)return;
  const prefs=settingsStore.getState();
  const frames=orderedFrames(s,s.sidecar.state,'all',prefs.stripSort);
  const i=frames.findIndex(f=>f.path===from),j=frames.findIndex(f=>f.path===to);
  if(i<0||j<0)return;
  frames.splice(j,0,...frames.splice(i,1));
  set({frames});
  prefs.set('stripSort','manual');
  if (s.projectId||frames.some(f => pathKey(dirName(f.path)) !== pathKey(s.folder!))) return;
  try{localStorage.setItem('frameOrder:'+s.folder,JSON.stringify(frames.map(f=>f.path)))}
  catch(e){noteError(tz('Save order','保存顺序'),e)}
}
let lastBrowse=-Infinity;
// The second and following steps in a burst must wait *longer* than a
// key repeat. A fixed 145 ms was starting a new decode between 200 ms steps.
// Selection and verified cached pixels still change on the key event.
export function browseDelay(interval:number){
  return interval<310 ? Math.max(145,Math.min(340,interval+80)) : 0;
}
export function click(path: string, additive = false,range=false) {
  const s = get();
  if (s.batchExporting) return;
  if(range&&s.selection){
    const all=visibleFrames(s).map(f=>f.path);
    const i=all.indexOf(s.selection),j=all.indexOf(path);
    if(i>=0&&j>=0){set({picked:[...new Set([...(additive?s.picked:[]),...all.slice(Math.min(i,j),Math.max(i,j)+1)])]});return}
  }
  if (!additive) {
    if(!s.picked.includes(path))set({ picked: [path] });
    const now=performance.now();
    const delay=browseDelay(now-lastBrowse);
    const settle=delay ? now+delay : 0;
    lastBrowse=now;
    void select(path,settle);
    return;
  }
  togglePick(path);
}

export function togglePick(path: string) {
  const s = get();
  if (s.batchExporting) return;
  if (!s.picked.includes(path)) set({ picked: [...s.picked, path] });
  else if (path !== s.selection) set({ picked: s.picked.filter((p) => p !== path) });
}

export function orderedFrames(s: Pick<SessionState, 'frames'|'selection'|'processed'>, state: string,
    filter: 'all'|'processed'|'pending', sort: 'asc'|'desc'|'manual') {
  return s.frames.filter(f => {
    const done = s.selection === f.path ? state === 'processed' : !!s.processed[f.path];
    return filter === 'all' || (filter === 'processed') === done;
  }).sort((a,b) => sort==='manual'?0:(sort === 'asc' ? 1 : -1)*a.name.localeCompare(b.name,undefined,{numeric:true}));
}

function visibleFrames(s: SessionState) {
  const prefs = settingsStore.getState();
  return orderedFrames(s, s.sidecar.state, prefs.stripFilter, prefs.stripSort);
}

export function selectAllFrames() {
  const s = get();
  if (s.batchExporting || !s.frames.length) return;
  const frames=visibleFrames(s);
  if (!frames.length) return;
  set({ picked: frames.map(f=>f.path) });
  if (!frames.some(f=>f.path===s.selection)) void select(frames[0]!.path);
}

export function selectRelative(delta: number) {
  const s = get();
  if (s.batchExporting || !s.selection) return;
  const frames = visibleFrames(s);
  if (!frames.length) return;
  const i = frames.findIndex(f => f.path === s.selection);
  const j = i < 0 ? (delta > 0 ? 0 : frames.length-1) : clamp(i+delta,0,frames.length-1);
  if (i !== j) click(frames[j]!.path);
}

/**
 * Put a frame on the canvas. **Not guarded by `batchExporting`**: it is the
 * export run's own door (AGENTS.md trap 34). Everything a person does goes
 * through `click`/`openPaths`, which are.
 */
// Persist a camera per installation and a frame per source, as Session+FilmEdge does.
let body=0;
function importedSidecar(){
  const fresh=newSidecar(),prefs=settingsStore.getState();
  // Undefined inherits the legacy preference. Explicit false is an override.
  if(prefs.importMapCrop!==null)fresh.params.cropScaleOverride=prefs.importMapCrop;
  if(prefs.importBlue!==null)fresh.params.blueOverride=prefs.importBlue;
  return fresh;
}
export async function seedFrame(sc:Sidecar,path:string,index:number){
  const edge=sc.params.filmEdge;
  if(edge.seeded)return;
  if(!body){
    try{body=Number(localStorage.getItem('filmEdge.bodySeed'))}catch{ /* Use a session seed. */ }
    if(!Number.isInteger(body)||body<1||body>2147483647){
      body=1+Math.floor(Math.random()*2147483647);
      try{localStorage.setItem('filmEdge.bodySeed',String(body))}catch{ /* Keep the in-memory seed. */ }
    }
  }
  const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(path));
  sc.params={...sc.params,filmEdge:{...edge,cameraSeed:body,frameSeed:new DataView(hash).getUint32(0)&0x7fffffff,
    frameNumber:index<0?0:index%99+1,seeded:true}};
}

export async function select(path: string, settle=0): Promise<void> {
  // A delayed click can outlive a removal or a partially rejected import.
  // Never attach edits to an input that the project did not admit.
  if(get().projectId && !get().frames.some(f=>f.path===path))return;
  // A click back on the active frame supersedes an open waiting for a save,
  // without cancelling the active frame's own render.
  const request = ++selectionRequest;
  if (path === get().selection && get().engineSession&&!get().sourceError) return;
  if (get().tool === 'crop') setTool('select');
  if (get().selection) set({ processed: { ...get().processed, [get().selection!]: get().sidecar.state === 'processed' } });
  const before = openGen;
  if(!await canLeaveFrame()){
    if(request===selectionRequest && before===openGen && get().selection)set({picked:[get().selection!]});
    return;
  }
  if(request!==selectionRequest || before!==openGen)return;
  const gen = ++openGen;
  try {
    await openFrame(path, gen, settle);
  } catch (e) {
    if (gen === openGen) noteError(tz('Opening photo', '打开照片'), e);
  } finally {
    if (gen === openGen) set({ openingPath: null });
  }
}

function compatible(p:FilmParams){
 const c=get().catalog;
 const film=c.stock(p.filmStock),paper=c.stock(p.printStock);
 if(!film)return p;
 if(!paper||!!paper.monochrome!==!!film.monochrome||c.isPositive(p.filmStock)&&!p.scanFilm)
   return c.selectFilm(p,p.filmStock,true);
 return p;
}
async function importDefaults(path:string,prefs:ReturnType<typeof settingsStore.getState>,stale:()=>boolean){
  let sidecar=importedSidecar();
    const c=get().catalog;
    if(prefs.simulate)sidecar.params.simulateCapture=true;
    if(prefs.film!==sidecar.params.filmStock)sidecar.params=c.selectFilm(sidecar.params,prefs.film);
    if(prefs.paper)sidecar.params=c.selectPaper(sidecar.params,prefs.paper);
    if(prefs.preset){
      try{
        const look=readLooks(localStorage.getItem('framematter.windows.looks.v1')??'[]').find(x=>x.id===prefs.preset);
        if(!look)throw Error(tz('The selected preset is missing. Check the default preset in Settings.','关联预设已不存在，请检查设置中的默认预设。'));
        const candidate=projectLook(look,sidecar,isRawPath(path),c);
        const second=candidate.params.doubleExposure;
        if(second.active){
          try{
            if(!second.path.trim())throw Error();
            await host().probe(second.path);
          }catch{
            if(stale())return sidecar;
            candidate.params.doubleExposure=sidecar.params.doubleExposure;
            set({presetWarning:tz('Second photo unavailable. Double exposure skipped.','找不到第二张照片，已跳过双重曝光。')});
          }
          if(stale())return sidecar;
        }
        sidecar=candidate;
      }catch(e){if(!stale())set({presetWarning:tz('Default preset','默认预设')+' · '+String(e)})}
    }
    sidecar.params=compatible(sidecar.params);
  return sidecar;
}
// The native host processes opens serially. Keep the latest selection in
// the editor rather than filling the transport queue with obsolete decodes.
let openingEditor:Promise<void>|undefined;
// Use the actual visible order. Never discover neighbours on disk or
// decode an unrelated frame after a jump, an export or a project change.
export function adjacentRaw(paths:readonly string[],current:string,previous:string|null) {
  const i=paths.indexOf(current);
  if(i<0)return;
  const j=previous?paths.indexOf(previous):-1;
  if(j>=0 && Math.abs(j-i)!==1)return;
  const candidate=paths[i+(j>i?-1:1)];
  return candidate && isRawPath(candidate)?candidate:undefined;
}

// Use the same sorted/filter order as keyboard navigation. Avoid guessing
// where to go after a non-adjacent jump. Never enumerate the source folder.
let cardNeighbour:string|undefined;
export function nextCardPath(paths:readonly string[],current:string,previous:string|null){
  const i=paths.indexOf(current);
  if(i<0)return;
  const j=previous?paths.indexOf(previous):-1;
  if(j>=0&&Math.abs(j-i)!==1)return;
  return paths[i+(j>i?-1:1)];
}
export async function nextCardInput(){
  const s=get(),path=cardNeighbour,gen=openGen,prefs=settingsStore.getState();
  if(!s.selection||!path||!s.engineSession||!prefs.developGB||!inTauri()||
     !s.hello?.methods?.includes('prime_card')||s.sidecar.params.pair||s.sidecar.params.doubleExposure.active||
     path.endsWith('.spektrapair')||!visibleFrames(s).some(f=>f.path===path))return;
  const stale=()=>gen!==openGen||get().selection!==s.selection||s.projectId!==get().projectId;
  if(!await invoke<boolean>('allow_card_hint',{image:path})||stale())return;
  const raw=s.projectId?await project<unknown>('load',s.projectId,path):await invoke('card_sidecar',{image:path});
  if(stale()||(!raw&&prefs.preset))return;
  const sc=raw?decodeSidecar(raw):await importDefaults(path,prefs,stale);
  sc.params=compatible(sc.params);
  if(stale()||sc.params.pair||sc.params.doubleExposure.active)return;
  await seedFrame(sc,path,s.frames.findIndex(f=>f.path===path));
  if(!stale())return {path,sc,session:s.engineSession,stale,catalog:s.catalog};
}
function primeNextRaw(path:string,previous:string|null){
  const s=get();
  if(s.batchExporting||s.sourceError||s.selection!==path||!s.engineSession||
     s.frames.length<2||!s.hello?.methods?.includes('prime_raw')||
     !settingsStore.getState().developGB||s.sidecar.params.pair||s.sidecar.params.doubleExposure.active)return;
  const next=adjacentRaw(visibleFrames(s).map(f=>f.path),path,previous);
  if(next)void host().transport.request('prime_raw',{session:s.engineSession,path:next}).catch(()=>{});
}
async function openFrame(path: string, gen: number, settle:number) {
  const previousPath=get().selection;
  cardNeighbour=undefined;
  const [raw,stamp] = await Promise.all([loadEdit(path),get().batchExporting?'':stampOf(path)]);
  if(gen!==openGen)return;
  await closeEngineSession(path);
  if(gen!==openGen)return;
  frameImages.print = null;
  frameImages.original = null;
  if (gen !== openGen) return;
  acknowledged=comparable(raw);
  const prefs=settingsStore.getState();
  const sidecar=raw?decodeSidecar(raw):await importDefaults(path,prefs,()=>gen!==openGen);
  if(gen!==openGen)return;
  await seedFrame(sidecar,path,get().frames.findIndex(f=>f.path===path));
  if(gen!==openGen)return;
  // The pair panel shares the crop tab but does not start a crop gesture.
  // Return to the previous editing panel on a normal frame.
  const wasPair=!!get().sidecar.params.pair;
  sourceStamp=stamp;
  if(!settle&&get().frames.length>1)
    cardNeighbour=nextCardPath(visibleFrames(get()).map(f=>f.path),path,previousPath);
  const hot=revisits.get(displayKey(path,sidecar,stamp));
  if(hot)frameImages.print=hot.print;
  if(!sidecar.params.pair&&prefs.inspector==='crop')prefs.set('inspector',previousTab);
  set({
    selection: path,
    picked: get().picked.includes(path) ? get().picked : [path],
    sidecar,
    nativeSize: hot?.native??null,
    metadata: hot?.metadata??null,
    hoverValue:undefined,hole:undefined,sourceError:false,proPhoto:!!hot?.print.displayLut,picker:null,frameKind: hot?.kind??null,
    badge: null,
    undo: [],
    redo: [],
    imageVersion: get().imageVersion + 1,
    view:prefs.keepZoom?{...get().view,...(prefs.keepCenter?{}:{cx:.5,cy:.5})}:{fit:true,zoom:1,cx:.5,cy:.5},
    showingOriginal: false,
    status: tz(`Opening ${baseName(path)}…`, `正在打开 ${baseName(path)}…`),
  });
  if(sidecar.params.pair&&!wasPair&&!prefs.rightCollapsed)setTool('crop');
  // Do not enqueue a decode for every key repeat. Selection, settings and
  // any verified cached display above still move immediately. A single click,
  // import, automation and batch export have no wait.
  const remaining=settle-performance.now();
  if(remaining>0 && !get().batchExporting)await new Promise<void>(done=>setTimeout(done,remaining));
  if(gen!==openGen)return;
  const previous=openingEditor;
  if(previous)await previous;
  if(gen!==openGen)return;
  // The host executes image requests serially. The hidden comparison
  // must not make a cold RAW wait for its embedded JPEG before opening.
  const deferOriginal = !hot && isRawPath(path) && !get().comparing && !get().showingOriginal &&
    !sidecar.params.pair && !sidecar.params.doubleExposure.active && !sidecar.params.noFilm &&
    !get().batchExporting && !sidecar.decode.perspective?.horizontal && !sidecar.decode.perspective?.vertical;
  if(deferOriginal)pendingOriginal={path,gen};
  else if(!sidecar.params.pair&&!hot)void loadOriginal(path, gen);
  const pending=develop(path, gen);
  openingEditor=pending;
  try{
    await pending;
    if(gen===openGen && !hot && !settle && isRawPath(path))primeNextRaw(path,previousPath);
    if(hot&&gen===openGen&&!frameImages.original)void loadOriginal(path,gen);
    if(gen===openGen && (get().sourceError || get().badge==='full'))requestOriginalIfPending();
  }finally{if(openingEditor===pending)openingEditor=undefined}
}

async function updateOriginal(sid:string,key:string){
  try{
    const img=await host().original(sid);
    if(get().engineSession!==sid||key!==sentDecode)return;
    frameImages.original=img;
    set({imageVersion:get().imageVersion+1});
  }catch(e){if(get().engineSession===sid)noteError(tz('Original','原图'),e)}
}
let pendingOriginal:{path:string;gen:number}|undefined;
function requestOriginalIfPending(){
  const pending=pendingOriginal;
  pendingOriginal=undefined;
  if(pending && pending.gen===openGen && get().selection===pending.path && !frameImages.original)
    void loadOriginal(pending.path,pending.gen);
}
async function loadOriginal(path: string, gen: number) {
  try {
    const img = await host().thumbnail(path, 2048);
    if (gen !== openGen) return;
    if(get().engineSession && (get().sidecar.decode.perspective?.horizontal||get().sidecar.decode.perspective?.vertical))return;
    frameImages.original = img;
    set({ imageVersion: get().imageVersion + 1 });
  } catch {
    /* no original to compare against; the print still shows */
  }
}

async function develop(path: string, gen: number) {
  if (get().hostState.phase !== 'ready') {
    set({ status: tz('Waiting for the engine…', '正在等待引擎…') });
    return;
  }
  set({ developing: true });
  try {
    const t0 = performance.now();
    let params = effective(get().sidecar.params);
    const {actual,decode}=sourceRequest(path,get().sidecar);
    let r;
    try {
      r = await host().open(actual, wireParams(params), decode);
    } catch (e) {
      // A host without R2 refuses the decode key: open with the camera's own.
      if(e instanceof HostCallError && e.code==='meter_unavailable' && gen===openGen){
        params={...params,autoExposureMethod:'balanced'};
        set({sidecar:{...get().sidecar,params},lastError:tz('Face detection unavailable. Using balanced metering.','系统人脸检测不可用，已使用均衡测光。')});
        r=await host().open(actual,wireParams(params),decode);
      } else throw e;
    }
    if (gen !== openGen) {
      void host().close(r.session).catch(() => {});
      return;
    }
    pairExif.clear();
    sentParams = params;
    sentDecode = JSON.stringify(decode);
    if(decode?.lens_correction||decode?.perspective||decode?.composition)void updateOriginal(r.session,sentDecode);
    set({ engineSession: r.session, openingPath: null, nativeSize: { width: r.width, height: r.height }, metadata: r.metadata, frameKind: r.kind ?? (isRawPath(path) ? 'raw' : null) });
    const current=get().sidecar;
    const date=current.params.dateBack;
    const shot=r.metadata?.datetime_original;
    if(date.active && !date.stamp && !date.customText && shot && !current.params.pair){
      const text=dateText(shot,date.order);
      if(text!==date.text)set({sidecar:{...current,params:{...current.params,dateBack:{...date,text}}}});
    }
    noteAsShot();
    platform().log(
      'info',
      `session: open path (ms): decode ${r.timings_ms?.decode ?? '?'} · open ${r.timings_ms?.open ?? '?'} · TOTAL ${Math.round(performance.now() - t0)} · core=${get().hello?.capabilities?.backend?.render_core ?? '?'}`,
    );
    recomputeFilmFormat();
    // `recomputeFilmFormat` may have queued a render already.
    if (!inFlight) await requestPrint();
  } catch (e) {
    if(gen!==openGen)return;
    set({sourceError:true});
    noteError(tz(`Opening ${baseName(path)}`, `打开 ${baseName(path)}`), e);
  } finally {
    if (gen === openGen) set({ developing: false });
  }
}

/** Process: auto-exposure and the enlarger's filter pack for this paper. */
export async function solveNow() {
  const s = get();
  if (!s.engineSession || s.developing) return;
  set({ developing: true, status: tz('Solving…', '正在配光…') });
  try {
    await host().solve(s.engineSession, s.sidecar.params.simulateCapture?'both':'filter_pack');
    if (get().engineSession !== s.engineSession) return;
    // The pack is the engine's now; the user's shifts return to neutral.
    sentParams = null;
    setParams((p) => ({ ...p, yFilterShift: 0, mFilterShift: 0 }));
    void requestPrint();
    set({ status: tz('Solved.', '配光完成。') });
  } catch (e) {
    if (get().engineSession === s.engineSession) noteError(tz('Process', '配光'), e);
  } finally {
    if (get().engineSession === s.engineSession) set({ developing: false });
  }
}

// Off-canvas reset must not navigate, add undo entries to the current frame,
// or revive a 0.1 sidecar on the next read. Keep the pair and unknown fields.
export async function resetOtherFrame(path:string){
  const start=get(),stale=libraryGuard();
  const outdated=()=>stale()||get().selection===path||get().folder!==start.folder||
    !get().frames.some(f=>f.path===path);
  if(start.batchExporting||path===start.selection||!start.frames.some(f=>f.path===path))return;
  try{
    const raw=await loadEdit(path);
    if(!raw||outdated())return;
    const prior=decodeSidecar(raw),fresh=newSidecar();
    fresh.raw=prior.raw;
    fresh.params.cropScaleOverride=prior.params.cropScaleOverride;
    fresh.params.blueOverride=prior.params.blueOverride;
    fresh.decode={...fresh.decode,rawInterpretation:prior.decode.rawInterpretation};
    if(prior.params.pair){
      fresh.params={...fresh.params,pair:prior.params.pair,filmFrame:'Custom',filmSide:'long',filmFormatMM:24,
        filmEdge:{...fresh.params.filmEdge,format:'135_half',pair:true}};
    }
    await saveEdit(path,encodeSidecar(fresh));
    if(outdated())return;
    thumbs.forgetPrint(path);
    set({processed:{...get().processed,[path]:false},savedGeometry:{...get().savedGeometry,[path]:fresh.geometry}});
  }catch(e){noteError(tz('Reset settings','重置设置'),e)}
}

export function resetParams() {
  // The Mac keeps paper framing, simulation bypass and pair identity outside FilmParams.
  setParams(({pair,paperBorder,noFilm,filmEdge,cropScaleOverride,blueOverride}) => {
    const defaults=newSidecar().params;
    const {frameSeed,cameraSeed,frameNumber,seeded}=filmEdge;
    Object.assign(defaults.filmEdge,{frameSeed,cameraSeed,frameNumber,seeded});
    if(pair){
      defaults.filmFrame='Custom';
      defaults.filmSide='long';
      defaults.filmFormatMM=24;
      defaults.filmEdge={...defaults.filmEdge,format:'135_half',pair:true};
    }
    return {...defaults,pair,paperBorder,noFilm,cropScaleOverride,blueOverride};
  });
}
export function resetAdjustments() {
  setAdjustments(({enabled}) => ({ ...ADJUSTMENTS_DEFAULT,enabled }));
}
export function resetCrop() {
  setGeometry(() => GEOMETRY_DEFAULT);
}

// ---------------------------------------------------------------- clipboard

export function copySettings() {
  const s = get();
  if (!s.selection || !s.clipboardGroups.length) return;
  set({
    clipboard: { groups: s.clipboardGroups, settings: s.sidecar, sourceName: baseName(s.selection) },
    status: tz(`Copied ${s.clipboardGroups.length} groups from ${baseName(s.selection)}.`, `已从 ${baseName(s.selection)} 拷贝 ${s.clipboardGroups.length} 组设置。`),
  });
}

async function pasteOffline(clip: SettingsClip, path: string): Promise<boolean> {
  const raw = await loadEdit(path);
  const target = raw ? decodeSidecar(raw) : newSidecar();
  await seedFrame(target,path,get().frames.findIndex(f=>f.path===path));
  if (!clipChanges(clip, target,isRawPath(path),get().catalog)) return false;
  const next = applyClip(clip, target,isRawPath(path),get().catalog);
  if(next.params!==get().sidecar.params)next.params=compatible(next.params);
  await saveEdit(path, encodeSidecar({ ...next, state: next.state === 'processed' ? 'stale' : next.state }));
  return true;
}

import type {Item} from '@shared/fields';
type FailedSync={clip:SettingsClip;id:string|null;source:string;failed:string[];errors:string[]};
async function transferSettings(clip: SettingsClip, sync: boolean,retry?:string[]) {
  const s=get();
  if (!s.selection || s.batchExporting || !(clip.items??clip.groups).length) return;
  const failedPaths:string[]=[];
  const targets=retry??(s.picked.length?s.picked:[s.selection]);
  let written=0;
  const failures:string[]=[];
  const offline=targets.filter(path=>path!==s.selection);
  if(offline.length){
    set({batchExporting:true});
    try {
      for(const path of offline){
        try {
          if(sync&&s.projectId&&!path.endsWith('.spektrapair')&&!await platform().pathExists(path))
            throw Error(tz('Original offline','原片离线'));
          if(await pasteOffline(clip,path))written++;
        }
        catch(e){failedPaths.push(path);failures.push(path+" · "+String(e))}
      }
    } finally { set({batchExporting:false}); }
  }
  if(!sync && get().selection===s.selection && targets.includes(s.selection)){
    const current=get().sidecar;
    if(clipChanges(clip,current,isRawFrame(),get().catalog)){
      const next=applyClip(clip,current,isRawFrame(),get().catalog);
      if(next.params!==get().sidecar.params)next.params=compatible(next.params);
      lastUndoAt=-Infinity;
      pushUndo();
      lastUndoAt=-Infinity;
      set({sidecar:{...next,state:current.state==='processed'?'stale':current.state}});
      scheduleSave();
      if(!jsonEqual(next.decode,current.decode)) scheduleRedecode();
      else void requestPrint();
      written++;
    }
  }
  if(sync)set({failedSync:failedPaths.length?{clip,id:s.projectId,source:s.selection,failed:failedPaths,errors:failures}:undefined});
  const action=sync?tz('Synced','同步'):tz('Pasted','粘贴');
  const failed=failures.length;
  set({status:failed?tz(`${action}: ${written} written, ${failed} failed.`,`${action}成功 ${written} 张，失败 ${failed} 张。`)+' '+failures.join(', '):
    written?tz(`${action} to ${written} frames.`,`已${action}到 ${written} 张照片。`):tz('No settings changed.','没有需要更新的设置。')});
}

export async function pasteSettings() {
  const clip=get().clipboard;
  if(clip)await transferSettings(clip,false);
}

export async function retrySync(){
 const s=get(),f=s.failedSync;
 if(!f||s.projectId!==f.id||s.selection!==f.source)return;
 await transferSettings(f.clip,true,f.failed.filter(p=>s.frames.some(r=>r.path===p)));
}
export async function syncSettings(items?:Item[]) {
  const s=get();
  if(s.selection)await transferSettings({items,groups:s.clipboardGroups,settings:structuredClone(s.sidecar),sourceName:baseName(s.selection)},true);
}

// --------------------------------------------------------------------- view

export const ZOOM_STEPS = [0.0625, 0.125, 0.25, 0.333, 0.5, 0.667, 1, 2, 3, 4, 8, 16];

export function setView(v: Partial<ViewState>) {
  const view=get().view;
  const next={...view,...v};
  if(next.zoom===view.zoom && next.fit===view.fit && next.cx===view.cx && next.cy===view.cy)return;
  set({view:next});
}
export function zoomToFit() {
  if(get().tool==='crop')return;
  setView({ fit: true, cx: 0.5, cy: 0.5 });
}
export function zoomTo(zoom: number) {
  if(get().tool==='crop')return;
  setView({ fit: false, zoom });
}
/** `fitZoom` is the zoom the fit currently implies (the canvas knows it). */
export function zoomStep(dir: 1 | -1, fitZoom: number) {
  if(get().tool==='crop')return;
  const cur = get().view.fit ? fitZoom : get().view.zoom;
  const next = dir > 0 ? ZOOM_STEPS.find((z) => z > cur * 1.001) : [...ZOOM_STEPS].reverse().find((z) => z < cur * 0.999);
  if (next) setView({ fit: false, zoom: next });
}
export let currentFitZoom = 1;
export function noteCanvasPx(width: number, height: number) {
  const c = get().canvasPx;
  if (c.width !== width || c.height !== height) set({ canvasPx: { width, height } });
}
export function noteFitZoom(z: number) {
  currentFitZoom = z;
  if (Math.abs(get().fitZoom - z) > 1e-4) set({ fitZoom: z });
}

let previousTab: InspectorTab = 'film';
let cropStart: Pick<SessionState, 'selection' | 'undo' | 'redo'> & { geometry: Geometry; gateCrop?:Geometry } | null = null;

export function setTool(tool: Tool, keepInspector=false) {
  const prefs = settingsStore.getState();
  const state = get();
  if (tool === 'crop') {
    if (!state.selection || state.batchExporting) return;
    if(state.sidecar.params.pair){
      if(prefs.inspector!=='crop')previousTab=prefs.inspector;
      prefs.set('inspector','crop');
      prefs.set('rightCollapsed',false);
      if(prefs.collapsedSections.half)prefs.toggleSection('half');
      set({tool:'select',comparing:false,showingOriginal:false});
      return;
    }
    if (state.tool !== 'crop') {
      previousTab = prefs.inspector === 'crop' ? 'film' : prefs.inspector;
      cropStart = { gateCrop:state.sidecar.params.filmEdge.gateCrop,selection: state.selection, geometry: state.sidecar.geometry, undo: state.undo, redo: state.redo };
      lastUndoAt = 0;
    }
    if(!keepInspector)prefs.set('inspector', 'crop');
    prefs.set('rightCollapsed', false);
    set({ comparing: false, showingOriginal: false });
  } else if (state.tool === 'crop') {
    if (prefs.inspector === 'crop') prefs.set('inspector', previousTab);
    cropStart = null;
    lastUndoAt = 0;
  }
  set({ tool });
  if(cutsFrame(state.sidecar)&&state.tool!==tool&&(tool==='crop'||state.tool==='crop'))void requestPrint();
}

export function cancelCrop() {
  const start = cropStart;
  if (start && start.selection === get().selection) {
    const sc=get().sidecar;
    if(onFilm(sc)){
      set({sidecar:{...sc,params:{...sc.params,filmEdge:{...sc.params.filmEdge,gateCrop:start.gateCrop}}}});
      scheduleSave();
    }else setGeometry(() => start.geometry, { coalesce: true });
    set({ undo: start.undo, redo: start.redo });
  }
  setTool('select');
}

export function toggleInspector(tab: InspectorTab) {
  const prefs = settingsStore.getState();
  const {hole,sidecar,batchExporting}=get();
  if (batchExporting) return;
  if(tab!=='crop'&&hole&&!sidecar.params.pair?.[hole])set({hole:undefined});
  if (!prefs.rightCollapsed && prefs.inspector === tab) {
    if (get().tool === 'crop') setTool('select');
    prefs.set('rightCollapsed', true);
  } else if (tab === 'crop') setTool('crop');
  else {
    if (get().tool === 'crop') setTool('select');
    prefs.set('inspector', tab);
    prefs.set('rightCollapsed', false);
  }
}
export function setOriginal(on: boolean) {
  if(on)requestOriginalIfPending();
  set({ showingOriginal: on });
}
export function toggleCompare() {
  if(!get().comparing)requestOriginalIfPending();
  set({ comparing: !get().comparing });
}
export function setComparePosition(p: number) {
  const v = clamp(p, 0, 1);
  if (v !== get().comparePosition) set({ comparePosition: v });
}

type ExportOrigin = {generation:number; projectId:string|null; selection:string; picked:string[]};
let exportOrigin: ExportOrigin | undefined;
let pendingPreview: Promise<void> | undefined;

function validExportOrigin(origin:ExportOrigin){
  const current=get();
  return origin.generation===libraryGeneration && origin.projectId===current.projectId &&
    !current.offline.includes(origin.selection) && current.frames.some(f=>f.path===origin.selection);
}

export async function previewExport(path:string){
  if(!get().exportOpen || get().batchExporting)return;
  const pending=select(path);
  pendingPreview=pending;
  try {await pending} finally {if(pendingPreview===pending)pendingPreview=undefined}
}

async function restoreEditor(origin:ExportOrigin){
  const request=selectionRequest;
  if(pendingPreview)await pendingPreview;
  if(request!==selectionRequest || get().exportOpen || !validExportOrigin(origin))return;
  if(get().selection!==origin.selection){
    await select(origin.selection);
    if(selectionRequest!==request+1 || get().exportOpen || !validExportOrigin(origin))return;
  }
  if(get().selection!==origin.selection)return;
  const available=new Set(get().frames.map(f=>f.path));
  set({picked:origin.picked.filter(p=>available.has(p))});
}

export function setPages(p: Partial<Pick<SessionState, 'exportOpen' | 'settingsOpen' | 'aboutOpen' | 'batchExporting' | 'clipboardGroups'>>) {
  const {exportOpen,selection,picked,projectId}=get();
  if(p.exportOpen===true && !exportOpen){
    exportOrigin=selection ? {generation:libraryGeneration,projectId,selection,picked:[...picked]} : undefined;
  }
  const closing=p.exportOpen===false && exportOpen;
  const origin=exportOrigin;
  if(closing)exportOrigin=undefined;
  set(p.exportOpen||p.settingsOpen||p.aboutOpen?{...p,showingOriginal:false}:p);
  if(closing && origin)void restoreEditor(origin).catch(e=>noteError(tz('Restore selection','恢复选区'),e));
}
export function setStatus(status: string) {
  set({ status });
}

// --------------------------------------------------------------------- boot

let lastReadyHello: unknown = null;

function takeHostState(st: HostState) {
  if(st.phase==='ready')thumbs.setBuild([st.hello.host_version,st.hello.build_info].join('/'));
  // The host answers but its engine could not start (no Vulkan device): the
  // files still list and thumbnail, nothing develops. Shown as a failure with
  // the host's own words.
  if (st.phase === 'ready' && st.hello.backend?.available === false) {
    set({
      hello: st.hello,
      hostState: { phase: 'failed', reason: st.hello.backend.error || tz('The engine has no GPU device to render on.', '引擎没有可用于渲染的 GPU 设备。'), detail: st.hello.build_info },
    });
    return;
  }
  set({ hostState: st });
  if (st.phase === 'ready') {
    const unsupported = (st.hello.capabilities?.backend?.unsupported_features as string[] | undefined) ?? [];
    set({
      hello: st.hello,
      unsupported,
      gate: featureGate(unsupported, settingsStore.getState().diBlueCompensation),
    });
    // A new host (first start or a restart): re-open the frame from its sidecar.
    if (lastReadyHello !== st.hello) {
      lastReadyHello = st.hello;
      if(settingsStore.getState().gpuTimings && st.hello.methods?.includes('gpu_timings')){
        void host().transport.request('gpu_timings',{enabled:true}).catch(e=>platform().log('error',String(e)));
      }
      if(st.hello.methods?.includes('develop_cache')){
        const prefs=settingsStore.getState();
        void host().transport.request('develop_cache',{location:developLocation,gb:prefs.developGB,reserve:prefs.reserveMB,limit:prefs.workingMB,exceed:prefs.exceed}).catch(e=>noteError(tz('Develop cache','显影缓存'),e));
      }
      host().configureDisplay(st.hello);
      const sel = get().selection;
      if (sel && !get().engineSession) {
        if (get().tool === 'crop') setTool('select');
  if (get().selection) set({ processed: { ...get().processed, [get().selection!]: get().sidecar.state === 'processed' } });
  const gen = ++openGen;
        void develop(sel, gen);
      } else if (sel) {
        set({ engineSession: null });
        sentParams = null;
        if (get().tool === 'crop') setTool('select');
  if (get().selection) set({ processed: { ...get().processed, [get().selection!]: get().sidecar.state === 'processed' } });
  const gen = ++openGen;
        void develop(sel, gen);
      }
    }
  } else if (st.phase === 'restarting' || st.phase === 'failed') {
    set({ engineSession: null, openingPath: null, printActivity: null, developing: false, redecoding: false, status: st.phase === 'failed' ? st.reason : tz('Restarting the engine…', '正在重启引擎…') });
    sentParams = null;
  }
}

export async function boot(interactive=true) {
  interactiveSession=interactive;
  if(interactive && platform().kind==='tauri')set({homeOpen:true});
  if(interactive){
    observeEdits();
    settingsStore.subscribe((prefs,old)=>{
      if(get().projectId&&(prefs.stripFilter!==old.stripFilter||prefs.stripSort!==old.stripSort)){
        clearTimeout(scheduledQueue);
        scheduledQueue=setTimeout(()=>{void persistQueue().catch(()=>{})},150);
      }
    });
    sessionStore.subscribe((s,old)=>{
      if(s.projectId&&s.projectId===old.projectId&&!s.batchExporting&&
        (s.frames!==old.frames||s.selection!==old.selection||s.picked!==old.picked)){
        clearTimeout(scheduledQueue);
        scheduledQueue=setTimeout(()=>{void persistQueue().catch(()=>{/* recorded by queueTask */})},150);
      }
    });
  }
  // WebView2 registers its listener asynchronously. A ready event can land
  // between the initial snapshot and listener registration on a cold launch.
  let revision=0;
  let retry:ReturnType<typeof setTimeout>|undefined;
  function observe(st:HostState){
    revision++;
    clearTimeout(retry);
    takeHostState(st);
    if(st.phase==='starting'||st.phase==='restarting'){
      const ticket=revision;
      retry=setTimeout(()=>void snapshot(ticket),400);
    }
  }
  async function snapshot(ticket:number){
    try{
      const st=await host().state();
      if(revision===ticket)observe(st);
    }catch(error){
      if(revision===ticket)observe({phase:'failed',reason:String(error),detail:'host_state'});
    }
  }
  host().onState(observe);
  await Promise.all([loadCatalog().then((catalog) => set({ catalog })),snapshot(revision)]);
  if(!interactive)return;
  platform().onOpenPaths(paths=>get().homeOpen?dropPaths(paths):openPaths(paths));
  platform().onDrop(dropPaths);
  const launch = await platform().takeLaunchPaths();
  if (launch.length) {
    await openPaths(launch);
    if(get().frames.length)set({homeOpen:false});
  }
  else if(platform().kind==='tauri'&&settingsStore.getState().resume&&settingsStore.getState().lastProject)
    await switchProject(settingsStore.getState().lastProject).then(()=>set({homeOpen:false})).catch(e=>noteError(tz('Open project','打开项目'),e));
  window.addEventListener('beforeunload', () => void flushSave());
}

/** For tests and the export run. */
export function _internals() {
  return { get, set };
}
