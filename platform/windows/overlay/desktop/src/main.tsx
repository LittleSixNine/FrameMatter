// main.tsx — boot: theme, language, interface scale, keys, menu, session.

import {checkUpdate} from './state/updates';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './styles/theme.css'; import './styles/inspector.css'; import './styles/build6.css'; import './styles/forms.css';
import { setLanguage, tz } from './i18n';
import { settingsStore } from './state/settings';
import { boot } from './state/session';
import { EditorWindow } from './windows/EditorWindow';
import { installKeys } from './windows/keys';
import { showMenu } from './windows/menus';
import { inTauri } from './host/transport';
import { useSettings } from './state/settings';

function applySettings() {
  const s = settingsStore.getState();
  setLanguage(s.language);
  document.documentElement.style.setProperty('--ui-scale', String(s.interfaceScale / 100));
}
import {invoke} from '@tauri-apps/api/core';
import {migrateStorage,oldSettings,oldLooks} from './state/migrateStorage';
let migrationFailed=false;
async function migrateProfile(){
  const updated=await migrateStorage(localStorage,()=>invoke('previous_profile'));
  if(updated)settingsStore.setState(updated);
}

function startEditor(){
applySettings();

settingsStore.subscribe(applySettings);

installKeys();
if (inTauri()) window.addEventListener('keydown', e => {
  if (e.isComposing || e.defaultPrevented || e.keyCode===229 || (e.target instanceof HTMLElement&&e.target.matches('[data-command]'))) return;
  const key = e.key.toLowerCase();
  if (e.ctrlKey && !e.shiftKey && !e.altKey && key === 'q') {
    e.preventDefault();
    if (!e.repeat) void import('@tauri-apps/api/window').then(w => w.getCurrentWindow().close());
  } else if (!e.ctrlKey && !e.shiftKey && ((e.altKey && /^[fevrcth]$/.test(key)) || key === 'f10')) {
    e.preventDefault();
    if (!e.repeat) showMenu(key === 'f10' ? undefined : key);
  }
}, true);


// The webview's own context menu (Reload / Inspect) is not the app's.
if (import.meta.env.PROD) window.addEventListener('contextmenu', (e) => e.preventDefault());

function App() {
  // Re-render everything on a language change: strings are looked up at render.
  useSettings((s) => s.language);
  return <>{migrationFailed&&<button role="alert" className="btn" style={{position:'fixed',bottom:12,left:12,zIndex:2000}} onClick={()=>location.reload()}>{tz('Migration incomplete. Restart to retry.','迁移未完成，点击重启重试。')}</button>}<EditorWindow /></>;
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

void boot().then(()=>{if(inTauri())void checkUpdate(true)});

}
if(inTauri()&&location.search==='?previous-profile'){
  void invoke('return_profile',{settings:localStorage.getItem(oldSettings),looks:localStorage.getItem(oldLooks)});
}else if(inTauri()){
  void invoke<{active:boolean}>('agent_settings').then(async state=>{
    if(state.active){const {runAgent}=await import('./agent');await runAgent();return}
    await migrateProfile().catch(()=>{migrationFailed=true}).finally(startEditor);
  }).catch(e=>console.error(e));
}else startEditor();

// For the layout harness and for debugging from the webview inspector.
import { checkpoint,sessionStore } from './state/session';
if (inTauri() && location.search !== '?previous-profile') {
  let closing = false;
  void import('@tauri-apps/api/window').then(({getCurrentWindow}) => {
    const win = getCurrentWindow();
    return win.onCloseRequested(async event => {
      event.preventDefault();
      if (closing || sessionStore.getState().batchExporting || sessionStore.getState().discardPending) return;
      closing = true;
      try {
        const confirmed = await invoke<boolean>('confirm_close', { chinese: tz('en','zh') === 'zh' });
        if(!confirmed)return;
        while(!sessionStore.getState().batchExporting){
          try{await checkpoint(settingsStore.getState().automaticCopies)}
          catch(e){
            const {ask}=await import('@tauri-apps/plugin-dialog');
            if(await ask(String(e),{title:'FrameMatter',okLabel:tz('Retry','重试'),cancelLabel:tz('More','更多')}))continue;
            if(!await ask(tz('Discard unsaved changes and quit?','放弃未保存的更改并退出？'),{kind:'warning'}))return;
          }
          if(!sessionStore.getState().batchExporting)await win.destroy();
          return;
        }
      } finally {
        closing = false;
      }
    });
  });
}
import { frameImages } from './state/frames';
if(import.meta.env.DEV)(window as unknown as Record<string, unknown>).__spk = { sessionStore, settingsStore, frameImages };
