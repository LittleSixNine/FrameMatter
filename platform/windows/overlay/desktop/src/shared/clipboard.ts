// clipboard.ts — RFC-027's settings clipboard (`Model/SettingsClipboard.swift`):
// what Copy Settings takes and what Paste Settings writes, in groups ticked
// at copy time. Pure: Sidecar in, Sidecar out.
//
// A paste writes *settings, not solved numbers*: the target meters its own
// exposure and fits its own Scene Placement (`placementNeedsFit`).

import type { Sidecar } from './sidecar';
import { SCENE_LATITUDE_DEFAULT, jsonEqual } from './params';

export const DEFAULT_GROUPS = [
  'filmAndPaper',
  'exposure',
  'whiteBalance',
  'filmEffects',
  'printEffects',
  'scenePlacement',
] as const;
export const CLIPBOARD_GROUPS=[...DEFAULT_GROUPS,'postDev','perspective','rawInterpretation'] as const;
// Preserve the Mac value in the sidecar without offering an inert Windows edit.
export const WINDOWS_GROUPS=CLIPBOARD_GROUPS.filter(g=>g!=='rawInterpretation');
export function storedGroups():ClipboardGroup[]{
  try{
    const list=JSON.parse(localStorage.getItem('clipboard.groups')??'null');
    if(Array.isArray(list))return WINDOWS_GROUPS.filter(k=>list.includes(k));
  }catch{/* Unavailable in headless hosts. */}
  return [...DEFAULT_GROUPS];
}
export type ClipboardGroup = (typeof CLIPBOARD_GROUPS)[number];

export const GROUP_PATHS: Record<ClipboardGroup, string[]> = {
  filmAndPaper: ['params.filmStock', 'params.printStock', 'params.scanFilm', 'params.digitalIntermediate', 'params.extendedDynamicRange'],
  exposure: ['params.autoExposure', 'params.autoExposureMethod', 'params.exposureCompensationEV', 'params.printBrightnessStops'],
  whiteBalance: ['decode.whiteBalance', 'decode.temperature', 'decode.tint', 'params.yFilterShift', 'params.mFilterShift'],
  filmEffects: [
    'params.filmFormatMM',
    'params.filmFrame',
    'params.filmSide',
    'params.sideLengthMM',
    'params.grainActive',
    'params.halationActive',
    'params.glareActive',
    'params.effects', 'params.diffusion', 'params.doubleExposure',
    'params.filmEdge.independentLetteringHalation', 'params.filmEdge.slitFilmPerforations',
  ],
  printEffects: ['params.printEffects', 'params.preflashExposure'],
  postDev:['adjustments'],
  perspective:['decode.perspective'],
  rawInterpretation:['decode.rawInterpretation'],
  scenePlacement: ['params.sceneCurve', 'params.sceneMid'],
};

export interface SettingsClip {
  groups: ClipboardGroup[];
  settings: Sidecar;
  sourceName: string;
}

type Obj = Record<string, unknown>;

function getPath(o: Obj, path: string): unknown {
  return path.split('.').reduce<unknown>((v, k) => (v && typeof v === 'object' ? (v as Obj)[k] : undefined), o);
}
function setPath(o: Obj, path: string, value: unknown): Obj {
  const [head, ...rest] = path.split('.');
  if (!rest.length) return { ...o, [head!]: value };
  return { ...o, [head!]: setPath(((o[head!] as Obj) ?? {}) as Obj, rest.join('.'), value) };
}

/** The clip applied to a target sidecar. */
export function applyClip(clip: SettingsClip, target: Sidecar,raw=false): Sidecar {
  let out = target as unknown as Obj;
  const src = clip.settings as unknown as Obj;
  for (const g of clip.groups) {
    if((g==='perspective'||g==='rawInterpretation')&&(!raw||target.params.pair))continue;
    for (const path of GROUP_PATHS[g]) {
      if (clip.settings.decode.whiteBalance === 'As Shot' &&
          (path === 'decode.temperature' || path === 'decode.tint')) continue;
      out = setPath(out, path, structuredClone(getPath(src, path)));
    }
    if (g === 'exposure' && (clip.settings.params.autoExposure !== target.params.autoExposure ||
        clip.settings.params.autoExposureMethod !== target.params.autoExposureMethod)) out.solvedEV = null;
    if (g === 'scenePlacement') {
      // Transfer fit inputs only. The source's knees are specific to its histogram.
      const from = clip.settings.params;
      const {highlightPullBack,shadowPullBack,highlightPercentile,shadowPercentile,rolloff,maxLift,norm} =
        from.placementIsRight ? from.sceneLatitudeOther : from.sceneLatitude;
      const key = target.params.placementIsRight ? 'params.sceneLatitudeOther' : 'params.sceneLatitude';
      out = setPath(out,key,{...SCENE_LATITUDE_DEFAULT,highlightPullBack,shadowPullBack,
        highlightPercentile,shadowPercentile,rolloff,maxLift,norm});
      out.placementNeedsFit = highlightPullBack > 0 || shadowPullBack > 0;
    }
  }
  return out as unknown as Sidecar;
}

export function clipChanges(clip: SettingsClip, target: Sidecar,raw=false): boolean {
  const next = applyClip(clip, target,raw);
  return !jsonEqual(
    { a:next.adjustments,p: next.params, d: next.decode, f: next.placementNeedsFit },
    { a:target.adjustments,p: target.params, d: target.decode, f: target.placementNeedsFit },
  );
}
