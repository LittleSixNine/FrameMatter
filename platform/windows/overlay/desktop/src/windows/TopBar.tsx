import {labelFor} from '@shared/shortcuts';
import {UpdateDot} from '../panels/Services';

import { invoke } from '@tauri-apps/api/core';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { inTauri } from '../host/transport';
import { BrandMenu } from './BrandMenu';
import {useEffect, useRef, useState} from 'react';
import {LatitudeSection} from '../panels/RightRail';
import {useSettings} from '../state/settings';
import * as DropdownMenu from '@radix-ui/react-dropdown-menu';
import { BeforeAfter, ZoomIn, ZoomOut } from '../controls/icons';
import { t, tz } from '../i18n';
import { sessionStore,cancelCrop, retrySave, currentFitZoom, setOriginal, setPages, setTool, toggleCompare, useSession, zoomStep, zoomTo, zoomToFit } from '../state/session';
import { baseName } from '../platform';

export function TransferGlyph() {
  return <svg width={'1.25em'} height={'1.25em'} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={1.9} strokeLinecap="round" strokeLinejoin="round" aria-hidden>
    <path d="M3.5 13.6v4.9Q3.5 20 5 20h14q1.5 0 1.5-1.5v-4.9" />
    <path d={'M12 14.5v-11M8.25 7.25 12 3.5l3.75 3.75'} />
  </svg>;
}

function ProcessingSpinner() {
  return <svg data-testid="processing-spinner" aria-hidden="true" width="14" height="14" viewBox="0 0 24 24"
    stroke="currentColor" strokeWidth="2.6" strokeLinecap="round">
    {Array.from({ length: 12 }, (_, i) =>
      <path key={i} d="M12 2v4" transform={'rotate(' + 30*i + ' 12 12)'} opacity={0.16 + 0.84*i/11}/>)}
  </svg>;
}

function useProcessingLabel() {
  const opening = useSession(s => s.openingPath ?? (s.developing && !s.engineSession ? s.selection : null));
  const path = useSession(s => s.selection);
  const active = useSession(s => !!s.openingPath || s.developing || s.redecoding || s.printActivity === 'running');
  const waiting = useSession(s => s.printActivity === 'waiting');
  const [visible, setVisible] = useState(false);
  useEffect(() => {
    // Keep an existing indicator through the preview-to-full debounce.
    // The debounce alone must never start an indicator.
    if (!active) {
      if (!waiting) setVisible(false);
      return;
    }
    if (visible) return;
    const timer = window.setTimeout(() => setVisible(true), 200);
    return () => window.clearTimeout(timer);
  }, [active, waiting, visible]);
  const file = opening ?? path;
  if (!visible || !(active || waiting) || !file) return null;
  return (opening ? tz('Loading photo…', '正在加载照片…') : tz('Applying effects…', '正在应用效果…')) + '  ' + baseName(file);
}

const icon = new URL('../../src-tauri/icons/64x64.png', import.meta.url).href;

export function CaptionButtons() {
  const [maximized, setMaximized] = useState(false);
  const [fullscreen, setFullscreen] = useState(false);
  useEffect(() => {
    if (!inTauri()) return;
    const win = getCurrentWindow();
    let disposed = false;
    const update = async () => {
      const [max, full] = await Promise.all([win.isMaximized(), win.isFullscreen()]);
      if (!disposed) { setMaximized(max); setFullscreen(full); }
    };
    const stop = win.onResized(update);
    void update();
    return () => { disposed = true; void stop.then(fn => fn()); };
  }, []);
  const restore = maximized || fullscreen;
  const minimize = tz('Minimize','最小化');
  const maximize = restore ? tz('Restore','还原') : tz('Maximize','最大化');
  const close = tz('Close','关闭');
  return <div className="caption-buttons" onMouseDown={event => event.preventDefault()}>
    <button title={minimize} aria-label={minimize} onClick={()=>void getCurrentWindow().minimize()}>
      <svg viewBox="0 0 12 12"><path d="M1 6.5h10"/></svg>
    </button>
    <button title={maximize} aria-label={maximize}
      onPointerEnter={() => { if (inTauri() && !fullscreen) void invoke('maximize_hover'); }} onClick={()=>void (fullscreen ? getCurrentWindow().setFullscreen(false) : getCurrentWindow().toggleMaximize())}>
      <svg viewBox="0 0 12 12">{restore ? <path d="M3.5 3.5v-2h7v7h-2M1.5 3.5h7v7h-7z"/> : <rect x="1.5" y="1.5" width="9" height="9"/>}</svg>
    </button>
    <button title={close} aria-label={close} onClick={()=>void getCurrentWindow().close()}>
      <svg viewBox="0 0 12 12"><path d="M1 1l10 10M1 11L11 1"/></svg>
    </button>
  </div>;
}

export function TopBar() {
  const keys=useSettings(s=>s.keys);
  const project=useSession(s=>s.projectTitle);
  const missing=useSession(s=>s.offline.length);
  const processing = useProcessingLabel();
  const exporting = useSession(s => s.exportOpen);
  const crop = useSession(s => s.tool === 'crop');
  const selection = useSession(s => s.selection);
  const status = useSession(s => s.status);
  const warning=useSession(s=>s.presetWarning);
  const failure = useSession(s => s.saveFailure??s.queueFailure);
  const deciding = useSession(s=>s.discardPending);
  const batch = useSession(s => s.batchExporting);
  const native = useSession(s => s.nativeSize);
  const proPhoto=useSession(s=>s.proPhoto);
  const info = selection ? [baseName(selection),native && native.width+'×'+native.height,proPhoto?'ProPhoto RGB → sRGB':'sRGB'].filter(Boolean).join('  ·  ') : '';
  const message = failure?.status ?? processing ?? (status || info);
  return <header data-tauri-drag-region="deep" className="topbar editor-bar" data-testid="topbar">
    <div className="identity">
      <BrandMenu icon={icon}/>
      {!exporting&&<>{inTauri()&&<button className="project-back" disabled={batch||deciding}
        title={[tz('All projects','返回项目列表'),project].filter(Boolean).join(' · ')}
        aria-label={tz('All projects','返回项目列表')} onClick={()=>window.dispatchEvent(new Event('framematter-home'))}>
        <svg viewBox="0 0 24 24" aria-hidden><path d="M8 7l-5 5 5 5M3 12h18"/></svg>
        <span>{tz('Projects','返回项目')}</span></button>}
      {!!missing&&project&&<button className="project-options" disabled={batch||deciding} title={tz('Project management','项目管理')}
        onClick={()=>window.dispatchEvent(new Event('framematter-manage'))}>{tz(missing+' missing',missing+' 张原片缺失')}</button>}<UpdateDot/></>}
      {warning&&<button data-testid="preset-warning" className="btn" style={{maxWidth:'35vw',overflow:'hidden',textOverflow:'ellipsis'}} title={warning}
        onClick={()=>sessionStore.setState({presetWarning:undefined})}>{warning} ×</button>}
      {failure && <button className="btn" data-testid="retry-save" disabled={batch||deciding}
        title={failure.status} onClick={()=>void retrySave()}>{tz('Retry save','重试保存')}</button>}
    </div>
    {!crop&&<span className="bar-status" data-testid="status" role="status" title={message}>
        {processing && <ProcessingSpinner/>}
        {selection&&!failure&&!processing&&!status?<><span className="fm-filename">{baseName(selection)}</span>
          {native&&<span className="fm-meta">·&ensp;{native.width} × {native.height}</span>}
          <span className="fm-meta fm-space">·&ensp;{proPhoto?'ProPhoto RGB → sRGB':'sRGB'}</span></>:<span>{message}</span>}
      </span>}
    {crop && <div className="crop-actions">
      <button className="btn" onClick={cancelCrop}>{tz('Cancel','取消')}</button>
      <button className="btn primary" onClick={() => setTool('select')}>{tz('Apply crop','确认裁剪')}</button>
    </div>}
    <div className="editor-actions">
    <button aria-label={tz('Export','导出')} className="transfer" title={t('helpExport')+' ('+labelFor('ctrl+e',keys)+')'} disabled={!selection} onClick={() => setPages({exportOpen:true})} data-testid="export-button">
      <TransferGlyph/><span>{tz('Export','导出')}</span>
    </button>
    {!exporting && <CaptionButtons/>}
    </div>
  </header>;
}

function ExposureControl(){
  const ready=useSession(s=>s.badge==='full');
  const [open,setOpen]=useState(false);
  const first=useRef(true);
  const fresh=useSession(s=>s.sidecar.state==='unprocessed');
  const offer=useRef(fresh);
  const automatic=useRef(false);
  const trigger=useRef<HTMLButtonElement>(null);
  const panel=useRef<HTMLDivElement>(null);
  const inspector=useSettings(s=>!s.rightCollapsed && s.inspector==='preDev');
  const close=()=>{
    setOpen(false);
    requestAnimationFrame(()=>trigger.current?.focus({preventScroll:true}));
  };
  useEffect(()=>{
    if(!ready || !first.current)return;
    first.current=false;
    if(offer.current && !inspector){automatic.current=true;setOpen(true)}
  },[ready,inspector]);
  useEffect(()=>{
    if(!open)return;
    const card=panel.current;
    let timer:number|undefined;
    const start=()=>{
      if(automatic.current&&card?.querySelector('[data-measurement=failed]')){setOpen(false);return}
      if(automatic.current && timer===undefined && card?.querySelector('[data-testid="latitude-plot"]')){
        timer=window.setTimeout(()=>{
          if(!automatic.current)return;
          if(card.matches(':hover,:focus-within'))automatic.current=false;
          else setOpen(false);
        },6000);
      }
    };
    const pin=()=>{automatic.current=false};
    card?.addEventListener('pointermove',pin);
    card?.addEventListener('focusin',pin);
    const observer=new MutationObserver(start);
    if(card)observer.observe(card,{childList:true,subtree:true,attributes:true,attributeFilter:['data-measurement']});
    start();
    const key=(e:KeyboardEvent)=>{
      if(e.key!=='Escape' || e.target instanceof HTMLInputElement || panel.current?.querySelector(':active'))return;
      e.stopPropagation();close();
    };
    const away=(e:PointerEvent)=>{
      if(panel.current?.contains(e.target as Node))automatic.current=false;
      else if(automatic.current)setOpen(false);
    };
    document.addEventListener('keydown',key,true);
    document.addEventListener('pointerdown',away,true);
    return ()=>{card?.removeEventListener('pointermove',pin);card?.removeEventListener('focusin',pin);observer.disconnect();clearTimeout(timer);document.removeEventListener('keydown',key,true);document.removeEventListener('pointerdown',away,true)};
  },[open]);
  const label=tz('Adjust exposure','调整曝光');
  return open ? <div ref={panel} className="latitude-card" data-testid="latitude-overlay">
    <div className="latitude-title">{t('sectionLatitude')}
      <button className="icon-btn" aria-label={tz('Collapse','收起')} onClick={close}>⌄</button>
    </div>
    <LatitudeSection floating/>
  </div> : <button ref={trigger} className="exposure-button" data-testid="canvas-latitude" aria-label={label} title={label}
    onClick={()=>{automatic.current=false;setOpen(true)}}>
      <svg width="20" height="20" viewBox="0 0 24 24" aria-hidden="true" fill="currentColor">
        <circle cx="12" cy="12" r="5.8"/>
        <path d="M12 1v2.5M12 20.5V23M1 12h2.5M20.5 12H23M4.2 4.2 6 6M18 18l1.8 1.8M19.8 4.2 18 6M6 18l-1.8 1.8" stroke="currentColor" strokeWidth="1.8"/>
      </svg>
    </button>;
}

export function CanvasControls() {
  const keys=useSettings(s=>s.keys);
  const view = useSession(s => s.view);
  const selection = useSession(s => s.selection);
  const comparing = useSession(s => s.comparing);
  const original = useSession(s => s.showingOriginal);
  const zoomLocked = useSession(s => s.tool === 'crop');
  const canExpose=useSession(s=>s.sidecar.params.simulateCapture&&!s.sidecar.params.pair&&!s.sidecar.params.noFilm&&!s.batchExporting&&!s.exportOpen&&!s.settingsOpen&&!s.aboutOpen);
  const fit = useSession(s => s.fitZoom);
  const pct = Math.round((view.fit ? fit : view.zoom)*100);
  if (!selection || zoomLocked) return null;
  return <>
    <div className="view-controls">
      <DropdownMenu.Root>
        <DropdownMenu.Trigger asChild disabled={zoomLocked}>
          <button className="zoom-pill" title={view.fit ? tz('Fitted to the window (,)', '适合窗口（,）') : tz('Zoom', '缩放')} data-testid="zoom-pill">
            {selection ? `${pct} %` : '—'}
          </button>
        </DropdownMenu.Trigger>
        <DropdownMenu.Portal>
          <DropdownMenu.Content className="menu" sideOffset={4}>
            <DropdownMenu.Item className="menu-item" onSelect={zoomToFit}>
              <span className="check">{view.fit ? '✓' : ''}</span>
              {t('helpFit')}
            </DropdownMenu.Item>
            {[0.25, 0.5, 1, 2, 4].map((f) => (
              <DropdownMenu.Item key={f} className="menu-item" onSelect={() => zoomTo(f)}>
                <span className="check">{!view.fit && view.zoom === f ? '✓' : ''}</span>
                {f * 100} %
              </DropdownMenu.Item>
            ))}
          </DropdownMenu.Content>
        </DropdownMenu.Portal>
      </DropdownMenu.Root>

      <button className="icon-btn" disabled={zoomLocked || !selection} title={t('helpZoomOut') + ' ('+labelFor('ctrl+-',keys)+')'} onClick={() => zoomStep(-1, currentFitZoom)}>
        <ZoomOut />
      </button>
      <button className="icon-btn" disabled={zoomLocked || !selection} title={t('helpZoomIn') + ' ('+labelFor('ctrl+=',keys)+')'} onClick={() => zoomStep(1, currentFitZoom)}>
        <ZoomIn />
      </button>

      <button className={'icon-btn compare-button'+(comparing?' active':'')} onClick={toggleCompare} title={t('helpBeforeAfter')+' ('+labelFor('y',keys)+')'}>
        <BeforeAfter/>
      </button>
      {canExpose && <ExposureControl key={selection}/>}
    </div>
    <button className="hold-original" data-testid="hold-original" aria-pressed={original} title={tz('Hold for original (Space)', '按住查看原图（空格）')}
      onPointerDown={e=>{e.currentTarget.setPointerCapture(e.pointerId);setOriginal(true)}}
      onPointerCancel={()=>setOriginal(false)} onLostPointerCapture={()=>setOriginal(false)} onPointerUp={()=>setOriginal(false)} onBlur={()=>setOriginal(false)}
      onKeyDown={e=>{if(e.key==='Enter'||e.key===' ')setOriginal(true)}} onKeyUp={()=>setOriginal(false)}>
      <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"><path d="M2 12Q12-2 22 12Q12 26 2 12Z"/><circle cx="12" cy="12" r="3"/></svg>
      {t('actionOriginal')}
    </button>
  </>;
}
