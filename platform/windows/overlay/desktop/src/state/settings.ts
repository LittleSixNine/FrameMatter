import {normalizeKeys} from '@shared/shortcuts';
// settings.ts — the app's own preferences (the macOS `UserDefaults` `ui2.*`).
//
// Per-viewer conveniences live in the webview's localStorage, which Tauri
// keeps in the app's data directory. The store takes its `Storage` as an
// argument (AGENTS.md trap 24): tests inject a throwaway one and never read
// the shared store.

import { createStore, type StoreApi } from 'zustand/vanilla';
import { useStore } from 'zustand';
import type { LanguageSetting } from '../i18n';
import type { SideUnit } from '@shared/params';

export type InterfaceScale = 100 | 115 | 130;
export const INTERFACE_SCALES: InterfaceScale[] = [100, 115, 130];
export const PREVIEW_EDGES = [3840, 2560, 1920, 1080] as const;

export const inspectorTabs = ['presets', 'preDev', 'film', 'postDev', 'effects', 'crop'] as const;
export type InspectorTab = typeof inspectorTabs[number];
export const railWidth = (px: number) => Math.max(280, Math.min(364, Math.round(px)));
import {defaults,items,type Item} from '@shared/fields';
export const pages=['general', 'appearance', 'projects', 'rendering', 'covers', 'presets', 'export', 'memory', 'storage', 'shortcuts', 'agents', 'diagnostics', 'about'] as const;
export interface Settings {
  rememberLayout:boolean;initialInspector:InspectorTab;initialStripCollapsed:boolean;
  hud:boolean;exposureHUD:boolean;
  film:string;paper:string;preset:string;first:boolean;selectNew:boolean;recursive:boolean;warnDuplicate:boolean;
  autoSave:number;keepZoom:boolean;keepCenter:boolean;reverseWheel:boolean;newFolder:string;
  projectOrder:'modified'|'created'|'name';latestCover:boolean;
  resume:boolean;lastProject:string;confirmRemoval:boolean;simulate:boolean;largePreviews:boolean;
  presetItems:Item[];syncItems:Item[];keys:Record<string,string>;
  automatic:boolean;skipVersion:string;laterVersion:string;laterUntil:number;lastChecked:number;
  exif:boolean;date:boolean;author:boolean;gps:boolean;stopOnError:boolean;automaticCopies:number;

  language: LanguageSetting;
  interfaceScale: InterfaceScale;
  previewLongEdge: number;
  sideUnit: SideUnit;
  decoupleEffects: boolean;
  recalculateEffectsAfterCrop: boolean;
  diBlueCompensation: boolean;
  importMapCrop: boolean|null;
  importBlue: boolean|null;
  inspector: InspectorTab;
  stripHeight:number;stripGap:number;stripTips:boolean;
  stripFilter: 'all' | 'processed' | 'pending';
  stripSort: 'asc' | 'desc'|'manual';
  developFolder:string;thumbLimit:number;diskMB:number;cardGB:number;developGB:number;reserveMB:number;workingMB:number;exceed:boolean;
  leftCollapsed: boolean;
  rightCollapsed: boolean;
  filmstripCollapsed: boolean;
  leftWidth: number;
  rightWidth: number;
  sectionHeights: Record<string,number>;
  collapsedSections: Record<string, boolean>;
  lastFolder: string | null;
  stockList:boolean; fastPaper:boolean; alternate:boolean; artwork:Record<string,string>;
  jobLog:boolean;
  gpuTimings:boolean;
  settingsPage: typeof pages[number];
}

export const SETTINGS_DEFAULT: Settings = {
  rememberLayout:true,initialInspector:'film',initialStripCollapsed:false,
  hud:true,exposureHUD:true,
  film:'kodak_portra_400',paper:'',preset:'',first:false,selectNew:true,recursive:false,warnDuplicate:true,autoSave:0,
  keepZoom:false,keepCenter:false,reverseWheel:false,newFolder:'_prints',
  projectOrder:'modified',latestCover:true,
  resume:false,lastProject:'',confirmRemoval:true,simulate:false,largePreviews:false,
  presetItems:defaults('preset'),syncItems:defaults('sync'),keys:{},
  automatic:true,skipVersion:'',laterVersion:'',laterUntil:0,lastChecked:0,
  exif:true,date:true,author:true,gps:false,stopOnError:false,automaticCopies:0,
  language: 'system',
  interfaceScale: 115,
  previewLongEdge: 2560,
  sideUnit: 'mm',
  decoupleEffects: false,
  recalculateEffectsAfterCrop: false,
  diBlueCompensation: false,
  importMapCrop:null, importBlue:null,
  stripHeight:110,stripGap:9,stripTips:true,
  inspector: 'film', stripFilter:'all', stripSort:'asc',developFolder:'',thumbLimit:256,diskMB:512,cardGB:2,developGB:8,reserveMB:512,workingMB:0,exceed:false,
  leftCollapsed: false,
  rightCollapsed: false,
  filmstripCollapsed: false,
  leftWidth: 254,
  rightWidth: 288,
  sectionHeights:{},
  collapsedSections: {
    'exp-naming':true,'exp-privacy':true,'exp-advanced':true,
    hsl:true, channelMixer:true, perspective:true, sceneCurve:true, film:true, print:true, grain:true, enlarger:true, wb2:true, exposure2:true, colorbalance:true,
    diffusion:true,double:true,wear:true,border:true,filmEdge:true, dateBack:true, textures:true, toneMask:true, clipboard:true, scenePlacement:true,
  },
  lastFolder: null,
  stockList:false, fastPaper:false, alternate:false, artwork:{},
  gpuTimings:false,jobLog:false,settingsPage: 'general',
};

const KEY = 'ui2.settings';

// Migration and persistence must distinguish damaged settings from a fresh profile.
export function parseSettingsRecord(raw:string):Partial<Settings> {
  const value=JSON.parse(raw);
  if (!value || typeof value!=='object' || Array.isArray(value))
    throw Error('Invalid settings record');
  return value;
}

export function loadSettings(storage: Pick<Storage, 'getItem'> | null): Settings {
  try {
    const raw = storage?.getItem(KEY);
    if (!raw) return SETTINGS_DEFAULT;
    const o = parseSettingsRecord(raw);
    const out = { ...SETTINGS_DEFAULT } as Record<string, unknown>;
    for (const k of Object.keys(SETTINGS_DEFAULT) as (keyof Settings)[]) {
      const v = o[k];
      const d = SETTINGS_DEFAULT[k];
      if (v !== undefined && (typeof v === typeof d || d === null)) out[k] = v;
    }
    const s = out as unknown as Settings;
    if(typeof s.importMapCrop!=='boolean')s.importMapCrop=null;
    if(typeof s.importBlue!=='boolean')s.importBlue=null;
    if(!inspectorTabs.includes(s.initialInspector)||s.initialInspector==='crop')s.initialInspector='film';
    if(!s.rememberLayout){
      s.inspector=s.initialInspector;
      s.filmstripCollapsed=s.initialStripCollapsed;
      s.rightCollapsed=false;
      s.leftCollapsed=false;
    }
    if (!inspectorTabs.includes(s.inspector) || s.inspector === 'crop') s.inspector = 'film';
    if(!['modified','created','name'].includes(s.projectOrder))s.projectOrder='modified';
    if(!['asc','desc','manual'].includes(s.stripSort))s.stripSort='asc';
    if(![72,110,144].includes(s.stripHeight))s.stripHeight=110;
    if(![4,9,16].includes(s.stripGap))s.stripGap=9;
    if(typeof s.stripTips!=='boolean')s.stripTips=true;
    if(!['all','processed','pending'].includes(s.stripFilter))s.stripFilter='all';
    for(const k of ['syncItems','presetItems'] as const){
      if(!Array.isArray(s[k])||s[k].some(v=>!items.includes(v))) s[k]=SETTINGS_DEFAULT[k];
      else s[k]=items.filter(v=>s[k].includes(v));
    }
    if(![0,5,15,30].includes(s.autoSave))s.autoSave=0;
    if(o.automaticCopies===undefined&&'backupOnExit' in o&&o.backupOnExit===true)s.automaticCopies=3;
    if(![0,1,3,5,10,30].includes(s.automaticCopies))s.automaticCopies=0;
    try{s.keys=normalizeKeys(s.keys)}catch{s.keys={}}
    if(!pages.includes(s.settingsPage))s.settingsPage='general';
    if(![64,256,1024].includes(s.thumbLimit))s.thumbLimit=256;
    if(!Number.isInteger(s.cardGB)||s.cardGB<1||s.cardGB>10)s.cardGB=2;
    if(![0,128,512,2048].includes(s.diskMB))s.diskMB=512;
    s.rightWidth = railWidth(s.rightWidth);
    s.collapsedSections = { ...SETTINGS_DEFAULT.collapsedSections, ...s.collapsedSections };
    if (!INTERFACE_SCALES.includes(s.interfaceScale)) s.interfaceScale = SETTINGS_DEFAULT.interfaceScale;
    if (!(PREVIEW_EDGES as readonly number[]).includes(s.previewLongEdge)) s.previewLongEdge = SETTINGS_DEFAULT.previewLongEdge;
    return s;
  } catch {
    return SETTINGS_DEFAULT;
  }
}

export interface SettingsStore extends Settings {
  set<K extends keyof Settings>(key: K, value: Settings[K]): void;
  toggleSection(key: string): void;
}

export function createSettingsStore(storage: Pick<Storage, 'getItem' | 'setItem'> | null): StoreApi<SettingsStore> {
  return createStore<SettingsStore>((set, get) => ({
    ...loadSettings(storage),
    set(key, value) {
      set({ [key]: value } as Partial<SettingsStore>);
      persist(get());
    },
    toggleSection(key) {
      const c = { ...get().collapsedSections };
      c[key] = !c[key];
      set({ collapsedSections: c });
      persist(get());
    },
  }));
  function persist(s: SettingsStore) {
    queueMicrotask(() => {
      try {
        const out: Record<string, unknown> = {};
        for (const k of Object.keys(SETTINGS_DEFAULT)) out[k] = (s as unknown as Record<string, unknown>)[k];
        // Do not silently replace a damaged record with startup defaults.
        const existing=storage?.getItem(KEY);
        if(existing!=null)parseSettingsRecord(existing);
        storage?.setItem(KEY, JSON.stringify(out));
      } catch {
        /* private window, blocked storage: the setting lasts the session */
      }
    });
  }
}

function defaultStorage(): Storage | null {
  try {
    return typeof window !== 'undefined' ? window.localStorage : null;
  } catch {
    return null;
  }
}

export const settingsStore = createSettingsStore(defaultStorage());
export function useSettings<T>(sel: (s: SettingsStore) => T): T {
  return useStore(settingsStore, sel);
}
export type CacheLocation={path:string;identity:string};
export function parseLocation(raw:string):CacheLocation|null{
 if(!raw)return null;
 try{
  const value=JSON.parse(raw);
  if(typeof value?.path==='string'&&typeof value.identity==='string'&&
    /^[a-z]:\\/i.test(value.path)&&/\\FrameMatterCache-[a-f0-9]{32}$/.test(value.path)&&
    !value.path.includes('\0')&&/^[a-f0-9]{64}$/.test(value.identity))
   return {path:value.path,identity:value.identity};
 }catch{ /* A damaged setting must never prevent startup. */ }
 return null;
}
// Engine restarts during editing keep the current location.
export const startupLocation=settingsStore.getState().developFolder;
export const developLocation=parseLocation(startupLocation)??{};
