import {resolveKey} from '@shared/shortcuts';
import { createPair,toggleInspector } from '../state/session';
// Editor shortcuts share the same path in the WebView and the browser.
//
// AGENTS.md trap 32 / ARCHITECTURE §7.10: a single-key shortcut must never
// fire while a text field has focus. The single keys are therefore not menu
// accelerators at all (a GTK or Win32 accelerator would take the key before
// the field); they are handled here, behind `isTypingKey`, which hands
// characters, arrows and delete to a focused editable element. Ctrl/Alt
// combinations and Return/Enter/Esc/Tab are not typing keys.

import { setAdjustments, syncSettings, cancelCrop, setGeometry, selectRelative, setOriginal, setTool, toggleCompare, undo, redo, zoomStep, zoomTo, zoomToFit, currentFitZoom, copySettings, pasteSettings, selectAllFrames, sessionStore, setPages } from '../state/session';
import { turned } from '@shared/geometry';
import { openFilesDialog, openExport, restartHost } from './actions';
import { settingsStore } from '../state/settings';
import { platform } from '../platform';

export interface KeyLike {
  key: string;
  ctrlKey: boolean;
  metaKey: boolean;
  altKey: boolean;
  shiftKey: boolean;
  target: EventTarget | null;
}

export function isEditable(t: EventTarget | null): boolean {
  const el = t as HTMLElement | null;
  if (!el || typeof el.tagName !== 'string') return false;
  if (el.isContentEditable) return true;
  if (el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') return true;
  if (el.tagName === 'INPUT') {
    const type = ((el as HTMLInputElement).type || 'text').toLowerCase();
    return !['checkbox', 'radio', 'button', 'range', 'submit', 'reset', 'color', 'file'].includes(type);
  }
  return false;
}

/** The guard: true when the key belongs to a focused text field. */
export function isTypingKey(e: KeyLike): boolean {
  if (!isEditable(e.target)) return false;
  if (e.ctrlKey || e.metaKey) return false;
  if (['Enter', 'Escape', 'Tab'].includes(e.key)) return false;
  return true;
}

type Action = () => void;

/** The shortcut table. Keys are `[ctrl+][alt+][shift+]<key>` with `key` lower-cased. */
export function shortcutTable(): Record<string, Action> {
  const geo = (fn: Parameters<typeof setGeometry>[0]) => () => setGeometry(fn);
  return {
    // Ctrl (Cmd on a Mac keyboard) — also menu accelerators in the app.
    'ctrl+n':()=>{window.dispatchEvent(new Event('framematter-new'))},
    'ctrl+shift+p':()=>{window.dispatchEvent(new Event('framematter-home'))},
    'ctrl+j':()=>void createPair(),
    'ctrl+shift+o':()=>void openFilesDialog(),
    'ctrl+o': () => { window.dispatchEvent(new Event('framematter-import')); },
    'ctrl+e': openExport,
    'ctrl+z': undo,
    'ctrl+shift+z': redo,
    'ctrl+y': redo,
    'ctrl+shift+c': copySettings,
    'ctrl+shift+v': () => void pasteSettings(),
    'ctrl+a': selectAllFrames, 'ctrl+shift+s': () => void syncSettings(),
    'ctrl+=': () => zoomStep(1, currentFitZoom),
    'ctrl++': () => zoomStep(1, currentFitZoom),
    'ctrl+-': () => zoomStep(-1, currentFitZoom),
    'ctrl+0': zoomToFit,
    'ctrl+b': () => {
      const s = settingsStore.getState();
      toggleInspector(s.inspector);
    },
    'ctrl+shift+f': () => settingsStore.getState().set('filmstripCollapsed', !settingsStore.getState().filmstripCollapsed),
    'ctrl+shift+b': () => {
      setAdjustments(a=>({...a,enabled:!a.enabled}));
    },
    'ctrl+alt+[': geo((g) => turned(g, -1)),
    'ctrl+alt+]': geo((g) => turned(g, 1)),
    'ctrl+alt+r': () => void restartHost(),
    'ctrl+,': () => setPages({ settingsOpen: true }),
    f11: () => void platform().toggleFullscreen(),
    // Capture One's single keys.
    v: () => setTool('select'),
    h: () => setTool('hand'),
    c: () => setTool('crop'),
    z: () => {const s=sessionStore.getState();if(s.selection&&s.tool!=='crop'){if(!s.view.fit&&s.view.zoom===1)zoomToFit();else zoomTo(1)}},
    y: toggleCompare,
    ',': zoomToFit,
    '.': () => zoomTo(1),
    arrowleft: () => selectRelative(-1),
    arrowright: () => selectRelative(1),
    enter: () => { if (sessionStore.getState().tool === 'crop') setTool('select'); },
    escape: () => {
      const s = sessionStore.getState();
      if (s.exportOpen && !s.batchExporting) setPages({ exportOpen: false });
      else if (s.settingsOpen) setPages({ settingsOpen: false });
      else if (s.aboutOpen) setPages({ aboutOpen: false });
      else if (s.tool === 'crop') cancelCrop();
      else if(s.picker)sessionStore.setState({picker:null,status:''});
      else if(s.showingOriginal)setOriginal(false);
      else if(!settingsStore.getState().rightCollapsed)settingsStore.getState().set('rightCollapsed',true);
    },
  };
}

export function chord(e: KeyLike): string {
  const k = e.key.length === 1 ? e.key.toLowerCase() : e.key.toLowerCase();
  return (e.ctrlKey || e.metaKey ? 'ctrl+' : '') + (e.altKey ? 'alt+' : '') + (e.shiftKey && k.length > 1 ? 'shift+' : e.shiftKey && /[a-z]/.test(k) ? 'shift+' : '') + k;
}

export function installKeys(): () => void {
  const table = shortcutTable();
  const onKey = (e: KeyboardEvent) => {
    if(document.querySelector('dialog[open]'))return;
    if (e.defaultPrevented || e.isComposing || e.keyCode === 229 || isTypingKey(e)||(isEditable(e.target)&&(e.ctrlKey||e.metaKey))) return;
    if (e.key==='Enter' && e.target instanceof HTMLElement && e.target.closest('input,textarea,select,button,[contenteditable]')) return;
    if(e.key==='Escape'&&(e.repeat||isEditable(e.target)))return;
    if(e.getModifierState('AltGraph')||e.keyCode===229)return;
    // Pages over the editor take only their own keys (and Escape).
    const s = sessionStore.getState();
    const c = chord(e);
    if(s.homeOpen&&!s.settingsOpen&&!s.aboutOpen){
      const key=resolveKey(c,settingsStore.getState().keys);
      if(key==='ctrl+o'||key==='ctrl+shift+o'||key==='ctrl+n'){
        e.preventDefault();
        if(!e.repeat)window.dispatchEvent(new Event('framematter-new'));
        return;
      }
      if(!['ctrl+,','f11'].includes(key))return;
    }
    if(s.batchExporting||((s.exportOpen||s.settingsOpen||s.aboutOpen)&&c!=='escape'))return;
    if(c===' '&&(e.repeat||(e.target instanceof HTMLElement&&e.target.closest('button,select,input,[role=button],[role=switch]'))))return;
    if (c===' ' && !isEditable(e.target) && s.tool!=='crop' && s.selection) {
      e.preventDefault();
      setOriginal(true);
      return;
    }
    const target=resolveKey(c,settingsStore.getState().keys);
    if(e.repeat&&['ctrl+j','ctrl+e','ctrl+o','ctrl+shift+o','ctrl+,','ctrl+n','ctrl+shift+p','ctrl+alt+r'].includes(target))return;
    const a=table[target];
    if (a) {
      e.preventDefault();
      a();
    }
  };
  window.addEventListener('keydown', onKey);
  const release = () => { if (sessionStore.getState().showingOriginal) setOriginal(false); };
  const onUp = (e:KeyboardEvent) => { if (e.key===' ') release(); };
  window.addEventListener('keyup',onUp);
  window.addEventListener('blur',release);
  return () => {
    window.removeEventListener('keydown',onKey);
    window.removeEventListener('keyup',onUp);
    window.removeEventListener('blur',release);
  };
}
