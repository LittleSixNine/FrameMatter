import {changed,projectLook,type Look} from '@shared/looks';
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
import { type Adjustments, ADJUSTMENTS_DEFAULT, insertPoint, evaluateCurve } from '@shared/adjustments';
import { type Geometry, GEOMETRY_DEFAULT, outputSize } from '@shared/geometry';
import { type DecodeSettings, type Sidecar, decodeSidecar, encodeSidecar, newSidecar } from '@shared/sidecar';
import {pairPreview,separate} from '@shared/pairPrint';
import {invoke} from '@tauri-apps/api/core';
import {encodePair,decodePair,pairSources} from '@shared/pairFile';
import { cutsFrame,gates,cropGeometry,onFilm,holeDefault,sourceRequest,type Hole } from '@shared/effects';
import { isRawPath, modeOf } from '@shared/whiteBalance';
import { type ClipboardGroup, type SettingsClip, storedGroups, applyClip, clipChanges } from '@shared/clipboard';
import { EMPTY_CATALOG, type StockCatalog, loadCatalog } from '@shared/stocks';
import { HostCallError, host } from '../host/client';
import { type FileEntry, joinPath, baseName, dirName, platform } from '../platform';
import { settingsStore } from './settings';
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

export interface SessionState {
  sourceError?:boolean;
  hole?:'left'|'right';
  // host
  hostState: HostState;
  hello: HelloResult | null;
  gate: FeatureGate;
  unsupported: string[];
  catalog: StockCatalog;
  // library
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
  picker:'neutral'|'curve'|null;
  frameKind: string | null;
  /** A decode-setting change (white balance) is being re-decoded. */
  redecoding: boolean;
  exposureGain?:number;
  imageVersion: number;
  badge: Tier | null;
  developing: boolean;
  openingPath: string | null;
  printActivity: 'running' | 'waiting' | null;
  status: string;
  lastError: string | null;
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
  settingsOpen: boolean;
  aboutOpen: boolean;
  batchExporting: boolean;
}

const INITIAL: SessionState = {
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
let exposureDraft: { sid: string; params: FilmParams; ev: number } | null = null;


export function previewLatitude(sid: string, ev: number) {
  const s = get();
  if (sid !== s.engineSession || s.batchExporting || s.sidecar.params.pair || s.sidecar.params.noFilm) return;
  if (exposureDraft?.sid === sid && exposureDraft.ev === ev) return;
  exposureDraft = { sid, params: s.sidecar.params, ev };
  set({exposureGain:2**((ev-(presentedEV??s.sidecar.params.exposureCompensationEV))/2.2)});
}

export function finishLatitude(sid: string, commit: boolean) {
  if (exposureDraft?.sid !== sid) return;
  const {params, ev} = exposureDraft;
  exposureDraft = null;
  const s = get();
  if (s.engineSession !== sid) return;
  if (commit && !s.batchExporting && s.sidecar.params === params && ev !== params.exposureCompensationEV) {
    lastUndoAt = -Infinity;
    setParams(p => ({ ...p, exposureCompensationEV: ev }));
    lastUndoAt = -Infinity;
  } else set({exposureGain:1});
}

let wantedGen = 0;
let inFlight = false;
let fullTimer: ReturnType<typeof setTimeout> | null = null;
let saveTimer: ReturnType<typeof setTimeout> | null = null;
let lastUndoAt = 0;
let openGen = 0;
let selectionRequest = 0;
const FULL_DELAY_MS = 400;

function noteError(op: string, e: unknown) {
  const msg = e instanceof HostCallError ? `${e.message} (${e.code})` : e instanceof Error ? e.message : String(e);
  platform().log('error', `${op}: ${msg}`);
  set({ lastError: `${op}: ${msg}`, status: tz(`${op} failed: ${msg}`, `${op} 失败：${msg}`) });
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
  if (inFlight) return;
  const sid = get().engineSession;
  if (!sid) return;
  inFlight = true;
  set({ printActivity: 'running' });
  let needsFull = false;
  try {
    for (;;) {
      const gen = wantedGen;
      const s = get();
      if (s.engineSession !== sid) return;
      const framing=s.tool==='crop'&&cutsFrame(s.sidecar);
      let params = s.sidecar.params;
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
      const changed=key!==sentDecode&&(!!decode?.composition||!!sentDecode?.includes('"composition"'));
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
      if (!framing && refit && s.gate.sceneLatitude && (sl.highlightPullBack || sl.shadowPullBack || sl.active || s.sidecar.placementNeedsFit)) {
        const response = await host().sceneLatitude(sid, { highlight_pull_back: sl.highlightPullBack, shadow_pull_back: sl.shadowPullBack });
        if (get().engineSession !== sid) return;
        if (get().sidecar.params !== want) continue;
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
          if (gen !== wantedGen) continue;
          throw new Error(message);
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
      const r = await pairPreview(sid,want,s.sidecar.adjustments,'live',reprint);
      if (get().engineSession !== sid) return;
      if(gen!==wantedGen)continue;
      if(!!r.displayLut!==get().proPhoto)set({proPhoto:!!r.displayLut});
      frameImages.print = r;
      presentedEV=want.exposureCompensationEV;
      const exposureGain=exposureDraft?.sid===sid?2**((exposureDraft.ev-presentedEV)/2.2):1;
      set({ exposureGain,imageVersion: get().imageVersion + 1, badge: 'preview', sourceError:false,status: '' });
      const sc = get().sidecar;
      if (!framing && gen === wantedGen && sc.state !== 'processed') {
        set({ sidecar: { ...sc, state: 'processed' } });
        scheduleSave();
      }
      if (gen === wantedGen) {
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
      set({ printActivity: needsFull && !get().batchExporting ? 'waiting' : null });
    } else if (get().engineSession) {
      // A replacement frame may have opened while the old preview was draining.
      void requestPrint();
    }
  }
  scheduleFull();
}

function scheduleFull() {
  if (fullTimer) clearTimeout(fullTimer);
  // An export run renders the frame itself, at the file's own resolution.
  if (get().batchExporting) return;
  const gen = wantedGen;
  fullTimer = setTimeout(() => void renderFull(gen), FULL_DELAY_MS);
}

async function renderFull(gen: number) {
  const s = get();
  const sid = s.engineSession;
  if (!sid || inFlight || gen !== wantedGen) return;
  const native = s.nativeSize;
  // A frame no larger than the preview edge is already at its own size.
  if (native && Math.max(native.width, native.height) <= previewEdge()) {
    set({ badge: 'full', printActivity: null });
    await refreshThumb();
    return;
  }
  inFlight = true;
  set({ printActivity: 'running' });
  try {
    const t0 = performance.now();
    const r = await pairPreview(sid,s.sidecar.params,s.sidecar.adjustments,'full');
    // Dropped when the generation, selection or session moved (ARCHITECTURE §7.3).
    if (gen !== wantedGen || get().engineSession !== sid) return;
    frameImages.print = r;
    platform().log('info', `session: full render ${r.width}x${r.height} landed in ${Math.round(performance.now() - t0)} ms`);
    set({ imageVersion: get().imageVersion + 1, badge: 'full', printActivity: null });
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
    if(running||!path||!s.engineSession||s.sidecar.params.pair||s.batchExporting||s.developing||s.redecoding||s.tool==='crop'||saving||dirty)return;
    running=true;
    try{
      const at=String(gen)+':'+path;
      const next=await invoke<string>('sidecar_stamp',{image:path});
      if(get().selection!==path||openGen!==gen)return;
      if(key!==at||next!==stamp){key=at;stamp=next;changed=performance.now();return}
      if(!changed||performance.now()-changed<250)return;
      const raw=await platform().sidecarLoad(path);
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
function scheduleSave() {
  dirty = true;
  if (saveTimer) clearTimeout(saveTimer);
  saveTimer = setTimeout(() => void flushSave(), 500);
}

// Serialize edits and include the write that a debounce timer already started.
export async function flushSave(): Promise<boolean> {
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

async function saveFrame(path:string,sidecar:Sidecar) {
  try {
    const encoded=encodeSidecar(sidecar);
    await platform().sidecarSave(path,encoded);
    if(path===get().selection)acknowledged=comparable(JSON.parse(JSON.stringify(encoded)));
    set({savedGeometry:{...get().savedGeometry,[path]:sidecar.geometry}});
    return true;
  } catch(e) {
    dirty = true;
    noteError(tz('Saving settings','保存设置'),e);
    return false;
  }
}

export async function canLeaveFrame() {
  if(await flushSave())return true;
  const s=get();
  const discard=await platform().confirm('FrameMatter',tz(
    'Could not save edits. Discard unsaved changes and continue?',
    '编辑未能保存。放弃未保存的改动并继续吗？'));
  if(!discard || get().selection!==s.selection || get().sidecar!==s.sidecar)return false;
  dirty=false;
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
  if(targets.includes(s.selection)&&changed(look,s.sidecar)){
    const next=projectLook(look,s.sidecar);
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
          const raw=await platform().sidecarLoad(path);
          const target=raw?decodeSidecar(raw):newSidecar();
  await seedFrame(target,path,get().frames.findIndex(f=>f.path===path));
          if(!changed(look,target))continue;
          const next=projectLook(look,target);
          await platform().sidecarSave(path,encodeSidecar({...next,state:'stale'}));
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
  const next = fn(s.sidecar.params);
  if(next.pair?.left?.path!==s.sidecar.params.pair?.left?.path||next.pair?.right?.path!==s.sidecar.params.pair?.right?.path)pairExif.clear();
  if (jsonEqual(next, s.sidecar.params)) return;
  const old=s.sidecar.params;
  const discrete=old.filmStock!==next.filmStock||old.printStock!==next.printStock||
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
  else if (settingsStore.getState().recalculateEffectsAfterCrop) recomputeFilmFormat();
}

/**
 * A decode edit (camera white balance): the host decodes the file again
 * (`redecode`, R2) and the frame re-renders with the same params. Debounced:
 * a decode is the slow part of an open, so a drag decodes once it settles.
 */
export function startPick(picker:'neutral'|'curve'){
  set({picker,status:picker==='neutral'?tz('Click a neutral patch · Esc cancels','点击中性色区域，Esc 取消'):tz('Click the image to add an RGB point','点击图像添加 RGB 曲线点')});
}
export async function pickAt(x:number,y:number){
  const s=get(),sid=s.engineSession;
  if(!sid||!s.picker||x<0||x>1||y<0||y>1)return;
  set({picker:null,status:''});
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
  if (!wire || key === sentDecode || !hostRedecodes(s.hello?.methods)) {
    void requestPrint();
    return;
  }
  set({ redecoding: true, status: tz('Decoding with the new white balance…', '正在以新的白平衡解码…') });
  try {
    const r = await host().redecode(sid, wire);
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
  if (settingsStore.getState().recalculateEffectsAfterCrop) {
    const o = outputSize(g, n);
    return Math.max(o.width, o.height) / Math.min(o.width, o.height);
  }
  return Math.max(n.width, n.height) / Math.max(1, Math.min(n.width, n.height));
}

function cropScale(): number {
  if (!settingsStore.getState().recalculateEffectsAfterCrop) return 1;
  const c = get().sidecar.geometry.crop;
  return 1 / Math.max(Math.max(c.width, c.height), 1e-3);
}

function derived(side: FilmSide, mm: number) {
  return filmFormatMM(side, mm, aspectOf(), cropScale());
}

export function recomputeFilmFormat() {
  const p = get().sidecar.params;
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

export function openFolder(dir: string) {
  return openSelection([dir], dir);
}

export function openPaths(paths: string[]) {
  return openSelection(paths);
}

let libraryRequest = 0;
async function openSelection(paths: string[], directory?: string, append = false) {
  if (get().batchExporting || !paths.length) return;
  const request = ++libraryRequest;
  try {
    const project = paths.find(p => /\.spektrapair$/i.test(p));
    if (project) return await importPair(project);
    const expanded = directory ? await platform().listImages(directory) : await platform().expandPaths(paths);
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
    if (append && get().frames.length) {
      const seen = new Set(get().frames.map(f => pathKey(f.path)));
      const additions = files.filter(f => !seen.has(pathKey(f.path)));
      if (additions.length) {
        const batch = await withPairs(additions);
        if (request !== libraryRequest || get().batchExporting) return;
        const state = get();
        const prefs = settingsStore.getState();
        const prior = orderedFrames(state, state.sidecar.state, 'all', prefs.stripSort);
        const frames = prior.concat(batch.filter(f => !seen.has(pathKey(f.path))));
        prefs.set('stripFilter', 'all');
        prefs.set('stripSort', 'manual');
        thumbs.index(frames);
        set({ frames, thumbVersion: state.thumbVersion + 1 });
        void platform().setTitle('FrameMatter — ' + tz(frames.length + ' files', frames.length + ' 个文件'));
        readFrameStates(batch, libraryGeneration);
      }
      if (files.length === 1) {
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

export async function importPair(path?:string){
  if(get().batchExporting)return;
  try{
    if(!path){
      const {open}=await import('@tauri-apps/plugin-dialog');
      path=await open({filters:[{name:'Half-frame',extensions:['spektrapair']}]})??undefined;
    }
    if(!path)return;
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
    await platform().sidecarSave(key,encodeSidecar(sc));
    await platform().storeWrite('Pairs','index.json',[...list,key]);
    if (!await setLibrary(home,await platform().listImages(home))) return;
    await select(key);
    settingsStore.getState().set('inspector','crop');
    settingsStore.getState().set('rightCollapsed',false);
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
  const list=await platform().storeRead('Pairs','index.json');
  return Array.isArray(list)?list.filter((v):v is string=>typeof v==='string'&&v.endsWith('.spektrapair')):[];
}
export async function makeHole(path:string):Promise<Hole>{
  const raw=await platform().sidecarLoad(path);
  const sc=raw?decodeSidecar(raw):newSidecar();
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
  const s=get(),first=s.selection;
  if(!first||!s.folder||s.sidecar.params.pair||s.batchExporting)return;
  try{
    if(!await canLeaveFrame())return;
    const other=second??s.picked.find(v=>v!==first&&!v.endsWith('.spektrapair'));
    const [left,right,list]=await Promise.all([makeHole(first),other?makeHole(other):null,pairs()]);
    const path=joinPath(s.folder,'Half-frame-'+Date.now()+'.spektrapair');
    const p=s.sidecar.params;
    const sc={...newSidecar(),adjustments:s.sidecar.adjustments,params:{...p,autoExposure:false,exposureCompensationEV:0,
      pair:{left,right,turned:false,spacing:1},filmFrame:'Custom',filmSide:'long' as const,sideLengthMM:24,filmFormatMM:24,
      filmEdge:{...p.filmEdge,format:'135_half',pair:true,active:false}}};
    await platform().sidecarSave(path,encodeSidecar(sc));
    await platform().storeWrite('Pairs','index.json',[...list,path]);
    if(get().folder!==s.folder)return;
    set({frames:[...get().frames,pairEntry(path)],picked:[path]});
    await select(path);
    if(get().selection===path){
      const prefs=settingsStore.getState();
      prefs.set('inspector','crop');prefs.set('rightCollapsed',false);
      if(prefs.collapsedSections.half)prefs.toggleSection('half');
      set({hole:right?'left':'right'});
    }
  }catch(e){noteError(tz('Half frame','半格'),e)}
}
export async function forgetPair(){
  const s=get(),path=s.selection;
  if(!s.sidecar.params.pair||!path||s.batchExporting)return;
  const frames=s.frames.filter(f=>f.path!==path);
  if(!frames.length)return;
  await platform().storeWrite('Pairs','index.json',(await pairs()).filter(v=>v!==path));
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
  const sides = await Promise.all(projects.map(path => platform().sidecarLoad(path).catch(() => null)));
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
async function setLibrary(folder: string, input: FileEntry[], title = baseName(folder), request = ++libraryRequest) {
  let files = await withPairs(input);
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
  frameImages.print = null;
  frameImages.original = null;
  try{
    const order:unknown=JSON.parse(localStorage.getItem('frameOrder:'+folder)??'null');
    if (folders.size === 1 && Array.isArray(order) && order.every(v => typeof v === 'string')) {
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
    folder, frames: files, processed: {}, selection: null, picked: [], savedGeometry: {},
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
  void Promise.all(
    files.map(async (f) => {
      const raw = await platform().sidecarLoad(f.path).catch(() => null);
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
  });
}

async function closeEngineSession(openingPath: string | null = null) {
  exposureDraft = null;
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
  if (frames.some(f => pathKey(dirName(f.path)) !== pathKey(s.folder!))) return;
  try{localStorage.setItem('frameOrder:'+s.folder,JSON.stringify(frames.map(f=>f.path)))}
  catch(e){noteError(tz('Save order','保存顺序'),e)}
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
    set({ picked: [path] });
    void select(path);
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

export async function select(path: string): Promise<void> {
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
    await openFrame(path, gen);
  } catch (e) {
    if (gen === openGen) noteError(tz('Opening photo', '打开照片'), e);
  } finally {
    if (gen === openGen) set({ openingPath: null });
  }
}

async function openFrame(path: string, gen: number) {
  await closeEngineSession(path);
  if(gen!==openGen)return;
  frameImages.print = null;
  frameImages.original = null;
  const raw = await platform().sidecarLoad(path).catch(() => null);
  if (gen !== openGen) return;
  acknowledged=comparable(raw);
  const sidecar = raw ? decodeSidecar(raw) : newSidecar();
  await seedFrame(sidecar,path,get().frames.findIndex(f=>f.path===path));
  if(gen!==openGen)return;
  set({
    selection: path,
    picked: get().picked.includes(path) ? get().picked : [path],
    sidecar,
    nativeSize: null,
    metadata: null,
    hoverValue:undefined,hole:undefined,sourceError:false,proPhoto:false,picker:null,frameKind: null,
    badge: null,
    undo: [],
    redo: [],
    imageVersion: get().imageVersion + 1,
    view: { fit: true, zoom: 1, cx: 0.5, cy: 0.5 },
    showingOriginal: false,
    status: tz(`Opening ${baseName(path)}…`, `正在打开 ${baseName(path)}…`),
  });
  if(!sidecar.params.pair)void loadOriginal(path, gen);
  await develop(path, gen);
}

async function updateOriginal(sid:string,key:string){
  try{
    const img=await host().original(sid);
    if(get().engineSession!==sid||key!==sentDecode)return;
    frameImages.original=img;
    set({imageVersion:get().imageVersion+1});
  }catch(e){if(get().engineSession===sid)noteError(tz('Original','原图'),e)}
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
    let params = get().sidecar.params;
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
    await host().solve(s.engineSession, 'both');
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
  const start=get();
  if(start.batchExporting||path===start.selection||!start.frames.some(f=>f.path===path))return;
  try{
    const raw=await platform().sidecarLoad(path);
    if(!raw||get().selection===path||get().batchExporting||get().folder!==start.folder)return;
    const prior=decodeSidecar(raw),fresh=newSidecar();
    fresh.raw=prior.raw;
    fresh.decode={...fresh.decode,rawInterpretation:prior.decode.rawInterpretation};
    if(prior.params.pair){
      fresh.params={...fresh.params,pair:prior.params.pair,filmFrame:'Custom',filmSide:'long',filmFormatMM:24,
        filmEdge:{...fresh.params.filmEdge,format:'135_half',pair:true}};
    }
    await platform().sidecarSave(path,encodeSidecar(fresh));
    if(get().folder!==start.folder)return;
    thumbs.forgetPrint(path);
    set({processed:{...get().processed,[path]:false},savedGeometry:{...get().savedGeometry,[path]:fresh.geometry}});
  }catch(e){noteError(tz('Reset settings','重置设置'),e)}
}

export function resetParams() {
  // The Mac keeps paper framing, simulation bypass and pair identity outside FilmParams.
  setParams(({pair,paperBorder,noFilm,filmEdge}) => {
    const defaults=newSidecar().params;
    const {frameSeed,cameraSeed,frameNumber,seeded}=filmEdge;
    Object.assign(defaults.filmEdge,{frameSeed,cameraSeed,frameNumber,seeded});
    if(pair){
      defaults.filmFrame='Custom';
      defaults.filmSide='long';
      defaults.filmFormatMM=24;
      defaults.filmEdge={...defaults.filmEdge,format:'135_half',pair:true};
    }
    return {...defaults,pair,paperBorder,noFilm};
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
  const raw = await platform().sidecarLoad(path);
  const target = raw ? decodeSidecar(raw) : newSidecar();
  await seedFrame(target,path,get().frames.findIndex(f=>f.path===path));
  if (!clipChanges(clip, target,isRawPath(path))) return false;
  const next = applyClip(clip, target,isRawPath(path));
  await platform().sidecarSave(path, encodeSidecar({ ...next, state: next.state === 'processed' ? 'stale' : next.state }));
  return true;
}

async function transferSettings(clip: SettingsClip, sync: boolean) {
  const s=get();
  if (!s.selection || s.batchExporting || !clip.groups.length) return;
  const targets=s.picked.length?s.picked:[s.selection];
  let written=0;
  const failures:string[]=[];
  const offline=targets.filter(path=>path!==s.selection);
  if(offline.length){
    set({batchExporting:true});
    try {
      for(const path of offline){
        try { if(await pasteOffline(clip,path)) written++; }
        catch { failures.push(baseName(path)); }
      }
    } finally { set({batchExporting:false}); }
  }
  if(!sync && get().selection===s.selection && targets.includes(s.selection)){
    const current=get().sidecar;
    if(clipChanges(clip,current,isRawFrame())){
      const next=applyClip(clip,current,isRawFrame());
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
  const action=sync?tz('Synced','同步'):tz('Pasted','粘贴');
  const failed=failures.length;
  set({status:failed?tz(`${action}: ${written} written, ${failed} failed.`,`${action}成功 ${written} 张，失败 ${failed} 张。`)+' '+failures.join(', '):
    written?tz(`${action} to ${written} frames.`,`已${action}到 ${written} 张照片。`):tz('No settings changed.','没有需要更新的设置。')});
}

export async function pasteSettings() {
  const clip=get().clipboard;
  if(clip)await transferSettings(clip,false);
}

export async function syncSettings() {
  const s=get();
  if(s.selection)await transferSettings({groups:s.clipboardGroups,settings:s.sidecar,sourceName:baseName(s.selection)},true);
}

// --------------------------------------------------------------------- view

export const ZOOM_STEPS = [0.0625, 0.125, 0.25, 0.333, 0.5, 0.667, 1, 2, 3, 4, 8, 16];

export function setView(v: Partial<ViewState>) {
  set({ view: { ...get().view, ...v } });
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
  if (get().batchExporting) return;
  if (!prefs.rightCollapsed && prefs.inspector === tab) {
    if (get().tool === 'crop') setTool('select');
    prefs.set('rightCollapsed', true);
  } else if (tab === 'crop'&&!get().sidecar.params.pair) setTool('crop');
  else {
    if (get().tool === 'crop') setTool('select');
    prefs.set('inspector', tab);
    prefs.set('rightCollapsed', false);
  }
}
export function setOriginal(on: boolean) {
  set({ showingOriginal: on });
}
export function toggleCompare() {
  set({ comparing: !get().comparing });
}
export function setComparePosition(p: number) {
  const v = clamp(p, 0, 1);
  if (v !== get().comparePosition) set({ comparePosition: v });
}

export function setPages(p: Partial<Pick<SessionState, 'exportOpen' | 'settingsOpen' | 'aboutOpen' | 'batchExporting' | 'clipboardGroups'>>) {
  set(p);
}
export function setStatus(status: string) {
  set({ status });
}

// --------------------------------------------------------------------- boot

let lastReadyHello: unknown = null;

function takeHostState(st: HostState) {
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
        void host().transport.request('develop_cache',{gb:prefs.developGB,reserve:prefs.reserveMB,limit:prefs.workingMB,exceed:prefs.exceed}).catch(e=>noteError(tz('Develop cache','显影缓存'),e));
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
  if(interactive)observeEdits();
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
  void loadCatalog().then((catalog) => set({ catalog }));
  await snapshot(revision);
  platform().onOpenPaths(openPaths);
  platform().onDrop(dropPaths);
  const launch = await platform().takeLaunchPaths();
  if (launch.length) await openPaths(launch);
  window.addEventListener('beforeunload', () => void flushSave());
}

/** For tests and the export run. */
export function _internals() {
  return { get, set };
}
