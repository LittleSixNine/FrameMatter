// main.tsx — boot: theme, language, interface scale, keys, menu, session.

import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './styles/theme.css'; import './styles/inspector.css';
import { setLanguage, tz } from './i18n';
import { settingsStore } from './state/settings';
import { boot } from './state/session';
import { EditorWindow } from './windows/EditorWindow';
import { installKeys } from './windows/keys';
import { showMenu, installMenu } from './windows/menus';
import { inTauri } from './host/transport';
import { useSettings } from './state/settings';

function applySettings() {
  const s = settingsStore.getState();
  setLanguage(s.language);
  document.documentElement.style.setProperty('--ui-scale', String(s.interfaceScale / 100));
}
import {invoke} from '@tauri-apps/api/core';
import {loadSettings} from './state/settings';
import {readLooks} from './shared/looks';

const oldSettings='ui2.settings',oldLooks='framematter.windows.looks.v1';
async function migrateProfile(){
  const marker='framematter.migration.01';
  if(localStorage.getItem(marker))return;
  const previous=await invoke<{settings:string|null;looks:string|null}|null>('previous_profile');
  if(previous?.settings && !localStorage.getItem(oldSettings)){
    const prefs=JSON.parse(previous.settings);
    if(!prefs||typeof prefs!=='object'||Array.isArray(prefs))throw Error('Invalid old preferences');
    const accepted=loadSettings({getItem:()=>previous.settings});
    // Do not reopen a previous folder automatically during the upgrade.
    accepted.lastFolder=null;
    localStorage.setItem(oldSettings,JSON.stringify(accepted));
    settingsStore.setState(accepted);
  }
  if(previous?.looks){
    const fresh=localStorage.getItem(oldLooks)??'[]';
    const current=readLooks(fresh),old=readLooks(previous.looks);
    const unique=old.filter(p=>!current.some(q=>p.id===q.id||
      p.category.toLowerCase()===q.category.toLowerCase()&&p.name.toLowerCase()===q.name.toLowerCase()));
    if(unique.length)localStorage.setItem(oldLooks,JSON.stringify([...JSON.parse(fresh),...JSON.parse(previous.looks).filter((x:{id:string})=>unique.some(u=>u.id===x.id))]));
  }
  localStorage.setItem(marker,'done');
}

function startEditor(){
applySettings();

let lastLanguage = settingsStore.getState().language;
settingsStore.subscribe((s) => {
  applySettings();
  if (s.language !== lastLanguage) {
    lastLanguage = s.language;
    if (inTauri()) void installMenu().catch((e) => console.error('menu', e));
  }
});

installKeys();
if (inTauri()) window.addEventListener('keydown', e => {
  if (e.isComposing || e.defaultPrevented) return;
  const key = e.key.toLowerCase();
  if (e.ctrlKey && !e.shiftKey && !e.altKey && key === 'q') {
    e.preventDefault();
    if (!e.repeat) void import('@tauri-apps/api/window').then(w => w.getCurrentWindow().close());
  } else if (!e.ctrlKey && !e.shiftKey && ((e.altKey && /^[fevrcth]$/.test(key)) || key === 'f10')) {
    e.preventDefault();
    if (!e.repeat) showMenu(key === 'f10' ? undefined : key);
  }
}, true);
if (inTauri()) void installMenu().catch((e) => console.error('menu', e));

// The webview's own context menu (Reload / Inspect) is not the app's.
if (import.meta.env.PROD) window.addEventListener('contextmenu', (e) => e.preventDefault());

function App() {
  // Re-render everything on a language change: strings are looked up at render.
  useSettings((s) => s.language);
  return <EditorWindow />;
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

void boot();

}
if(inTauri()&&location.search==='?previous-profile'){
  void invoke('return_profile',{settings:localStorage.getItem(oldSettings),looks:localStorage.getItem(oldLooks)});
}else if(inTauri()){
  void invoke<{active:boolean}>('agent_settings').then(async state=>{
    if(state.active){const {runAgent}=await import('./agent');await runAgent();return}
    await migrateProfile().catch(()=>console.warn('FrameMatter: retained old preferences. Will retry at next launch.')).finally(startEditor);
  }).catch(e=>console.error(e));
}else startEditor();

// For the layout harness and for debugging from the webview inspector.
import { canLeaveFrame,sessionStore } from './state/session';
if (inTauri() && location.search !== '?previous-profile') {
  let closing = false;
  void import('@tauri-apps/api/window').then(({getCurrentWindow}) => {
    const win = getCurrentWindow();
    return win.onCloseRequested(async event => {
      event.preventDefault();
      if (closing || sessionStore.getState().batchExporting) return;
      closing = true;
      try {
        const confirmed = await invoke<boolean>('confirm_close', { chinese: tz('en','zh') === 'zh' });
        if (confirmed && !sessionStore.getState().batchExporting && await canLeaveFrame() &&
            !sessionStore.getState().batchExporting) await win.destroy();
      } finally {
        closing = false;
      }
    });
  });
}
import { frameImages } from './state/frames';
if(import.meta.env.DEV)(window as unknown as Record<string, unknown>).__spk = { sessionStore, settingsStore, frameImages };
