import {labelFor} from '@shared/shortcuts';
import {useActionMenu} from '../controls/controls';
import { settingsStore, useSettings } from '../state/settings';
import { openDialog, openFilesDialog } from './actions';
// Filmstrip.tsx — one cell per frame (`Panels/Filmstrip.swift`). Each shows
// the **whole** photograph, turned and flipped, with the outside of the crop
// under an 82 % mask (Capture One's behaviour; ARCHITECTURE §7.7): the live
// geometry for the open frame, the saved one for the rest.
//
// Click opens (and collapses the picked set); Ctrl/Cmd-click toggles one
// frame in the set and leaves the canvas where it is.

import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { ChevronLeft, ChevronRight } from '../controls/icons';
import {FieldScope} from '../panels/FieldScope';

import { removePicked,retrySync,syncSettings,moveFrame,click, orderedFrames, selectRelative, useSession } from '../state/session';
import { thumbs } from '../state/thumbs';
import { type Geometry, GEOMETRY_DEFAULT } from '@shared/geometry';
import { thumbnailGeometryPlan } from '@shared/surfaces';
import { t, tz } from '../i18n';

import {baseName,platform} from '../platform';
import {createPair,forgetPair,sessionStore,select,resetOtherFrame,resetParams,resetAdjustments} from '../state/session';
function StripIcon({path}: {path:string}) {
  return <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor"
    strokeWidth="1.45" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <path d={path}/>
  </svg>;
}

export function Filmstrip() {
  const keys=useSettings(s=>s.keys);
  const actions=useActionMenu();
  const importButton = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    const show = () => importButton.current?.click();
    window.addEventListener('framematter-import', show);
    return () => window.removeEventListener('framematter-import', show);
  }, []);
  const all = useSession(s => s.frames);
  const processed = useSession(s => s.processed);
  const current = useSession(s => s.sidecar.state);
  const height=useSettings(s=>s.stripHeight),gap=useSettings(s=>s.stripGap),tips=useSettings(s=>s.stripTips);
  const collapsed = useSettings(s => s.filmstripCollapsed);
  const filter = useSettings(s => s.stripFilter);
  const sort = useSettings(s => s.stripSort);
  const selection = useSession((s) => s.selection);
  const frames = orderedFrames({ frames: all, processed, selection }, current, filter, sort);
  const picked = useSession((s) => s.picked);
  const scopeDefault=useSettings(s=>s.syncItems);
  const [items,setItems]=useState(scopeDefault);
  const [scope,showScope]=useState(false);
  const id=useSession(s=>s.projectId);
  const failure=useSession(s=>s.failedSync);
  const tab=useSettings(s=>s.inspector);
  useEffect(()=>{setItems(scopeDefault);showScope(false)},[id,scopeDefault]);
  const live = useSession((s) => s.sidecar.geometry);
  const saved = useSession((s) => s.savedGeometry);
  const batch = useSession((s) => s.batchExporting);
  useThumbUpdates();
  const drag=useRef<{path:string;x:number;last?:string}|null>(null);
  const moved=useRef(false);
  const strip = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = strip.current?.querySelector('.thumb.open');
    el?.scrollIntoView({ block: 'nearest', inline: 'center',behavior:matchMedia('(prefers-reduced-motion: reduce)').matches?'instant':'smooth' });
  }, [selection,collapsed,sort,filter,height,gap]);
  return (
    <footer data-testid="filmstrip">
      {failure&&<div className="look-dialog" style={{position:'fixed',top:'25%',left:'25%',right:'25%'}} role="alert">
       {failure.errors.map(e=><div key={e}>{e}</div>)}
       <button disabled={selection!==failure.source||batch} onClick={()=>void retrySync()}>{tz('Retry failed photos','只重试失败照片')}</button>
       <button onClick={()=>sessionStore.setState({failedSync:undefined})}>{tz('Close','关闭')}</button>
      </div>}
      {actions.menu}
      <div className="strip-controls">
        {selection&&picked.length>1&&<div className="strip-source">
          <span title={baseName(selection)}>{baseName(selection)}</span>
          <button disabled={batch} aria-label={tz('End multiple selection','结束多选')} title={tz('End multiple selection','结束多选')} onClick={()=>{showScope(false);sessionStore.setState({picked:[selection]})}}>×</button>
        </div>}
        {selection&&picked.includes(selection)&&picked.length>1&&tab!=='presets'&&<>
         <button data-testid="strip-save-look" disabled={batch} onClick={()=>window.dispatchEvent(new Event('framematter-save-look'))}>{tz('Save preset','保存预设')}</button>
         <button disabled={batch||!items.length} onClick={()=>void syncSettings(items)}>{tz('Sync to ','同步到 ')}{picked.length-1}</button>
         <button disabled={batch} onClick={()=>showScope(!scope)}>{tz('Scope','范围')} · {items.length}</button>
         {scope&&<div className="look-dialog" style={{position:'fixed',left:16,top:'15%',width:310,maxHeight:'60vh',zIndex:40}}>
          <button onClick={()=>showScope(false)}>{tz('Done','完成')}</button><FieldScope value={items} change={setItems}/>
         </div>}
        </>}

        <button ref={importButton} aria-haspopup="menu" onClick={e => actions.show(e, [
          {label:tz('Open Photographs…','打开照片…'), run:() => void openFilesDialog()},
          {label:tz('Open Folder…','打开文件夹…'), run:() => void openDialog()},
        ])} disabled={batch} data-testid="open-button" title={t('helpOpen')+' ('+labelFor('ctrl+o',keys)+')'}><StripIcon path="M8 1.5v8m-3-3 3 3 3-3M2 9v3q0 1.5 1.5 1.5h9Q14 13.5 14 12V9"/>{tz('Import','导入')}</button>
        <label>
          <StripIcon path="M1.5 4h13M4 8h8M6.5 12h3"/>
          <select value={filter} aria-label={tz('Filter','筛选')} onChange={e => settingsStore.getState().set('stripFilter',e.target.value as typeof filter)}>
            <option value="all">{tz('All photos','全部照片')}</option>
            <option value="processed">{tz('Processed','已处理')}</option>
            <option value="pending">{tz('Pending','待处理')}</option>
          </select>
        </label>
        <label className="strip-sort" data-order={sort}>
          <StripIcon path={sort==='manual' ? 'M2 4h12M2 8h12M2 12h12' :
            sort==='asc' ? 'M2 4h3M2 8h5M2 12h7M12 13V3m-2.5 2.5L12 3l2.5 2.5' :
            'M2 4h7M2 8h5M2 12h3M12 3v10m-2.5-2.5L12 13l2.5-2.5'}/>
          <span aria-hidden="true">{sort==='manual' ? tz('Custom order','自定义顺序') : tz('Filename','文件名')}</span>
          <svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" strokeLinecap="round" aria-hidden="true"><path d="M2.5 4.5 6 8l3.5-3.5"/></svg>
          <select value={sort} aria-label={tz('Sort','排序')} onChange={e => settingsStore.getState().set('stripSort',e.target.value as typeof sort)}>
            <option value="asc">{tz('Filename (ascending)','文件名（升序）')}</option><option value="desc">{tz('Filename (descending)','文件名（降序）')}</option><option value="manual">{tz('Custom order','自定义顺序')}</option>
          </select>
        </label>
        <button className="btn" data-testid="pair" disabled={batch||!selection||selection.endsWith('.spektrapair')} onClick={()=>void createPair()}>＋ {tz('Half frame','半格')}</button>
        <span>{tz(picked.length+' selected · '+all.length+' total','已选 '+picked.length+' 张 · 共 '+all.length+' 张')}</span>
        <button className="fold-strip" data-testid="fold-strip" aria-expanded={!collapsed} title={tz('Toggle thumbnails','收起或展开缩略图')} onClick={()=>settingsStore.getState().set('filmstripCollapsed',!collapsed)}>
          <svg width="14" height="14" viewBox="0 0 14 14" stroke="currentColor" fill="none"><path d={collapsed?'M3 9 7 5l4 4':'M3 5 7 9l4-4'}/></svg>
        </button>
      </div>
      {!collapsed && <div className="filmstrip" style={{height:height+10}}>
      <button className="strip-chevron" onClick={() => selectRelative(-1)} disabled={batch} aria-label={tz('Previous','上一张')}>
        <ChevronLeft />
      </button>
      <div className="filmstrip-cells" style={{gap}} ref={strip}>
        {frames.length === 0 && <span className="caption">{all.length ? tz('No matching frames','没有符合条件的照片') : t('statusEmptyFilmstrip').replace('⌘O', labelFor('ctrl+o',keys))}</span>}
        {frames.map((f) => (
          <div
            onContextMenu={e=>{
              if(batch)return;
              const activate=async(run:()=>void)=>{
                if(f.path!==selection)await select(f.path);
                if(sessionStore.getState().selection===f.path)run();
              };
              actions.show(e,[
                {label:tz('Use as source','设为同步来源'),run:()=>void select(f.path)},
                ...(id?[{label:tz('Remove from project','从项目移除'),run:()=>void removePicked(f.path).catch(e=>sessionStore.setState({lastError:String(e),status:String(e)}))}]:[]),
                {label:tz('Show in folder','在文件夹中显示'),run:()=>void platform().reveal(f.path)},
                f.path.endsWith('.spektrapair')?
                  {label:tz('Remove pair from list','从列表移除半格'),run:()=>void activate(forgetPair)}:
                  {label:tz('New half-frame pair','新建半格拼接'),run:()=>void activate(()=>void createPair())},
                {label:tz('Reset settings','重置设置'),run:()=>{
                  if(sessionStore.getState().selection!==f.path)void resetOtherFrame(f.path);
                  else {resetParams();resetAdjustments()}
                }}
              ]);
            }}
            key={f.path}
            className={'thumb' + (f.path === selection ? ' open' : '') + (picked.includes(f.path) ? ' picked' : '')}
            onPointerDown={e=>{moved.current=false;if(!batch&&e.button===0){drag.current={path:f.path,x:e.clientX};e.currentTarget.setPointerCapture(e.pointerId)}}}
            onPointerCancel={()=>{drag.current=null}}
            onPointerUp={()=>{drag.current=null}}
            onPointerMove={e=>{
              const start=drag.current;
              if(!start||Math.abs(e.clientX-start.x)<=6&&!moved.current)return;
              const target=document.elementFromPoint(e.clientX,e.clientY)?.closest<HTMLElement>('.thumb')?.dataset.path;
              if(!target||target===start.last)return;
              start.last=target;
              if(start.path!==target){
                const strip=e.currentTarget.parentElement!;
                const old=new Map(Array.from(strip.children,item=>[item,item.getBoundingClientRect().left] as const));
                moved.current=true;moveFrame(start.path,target);
                if(!matchMedia('(prefers-reduced-motion: reduce)').matches)requestAnimationFrame(()=>{
                  old.forEach((x,item)=>{
                    const dx=x-item.getBoundingClientRect().left;
                    if(item.isConnected&&dx)item.animate([{transform:'translateX('+dx+'px)'},{transform:'none'}],{duration:150,easing:'ease-out'});
                  });
                });
              }
            }}
            onClick={(e)=>{if(!moved.current)click(f.path,e.ctrlKey||e.metaKey,e.shiftKey)}}
            title={tips?f.name:undefined} aria-label={f.name} style={{height}}
            data-path={f.path}
          >
            <Thumb height={height} path={f.path} geometry={f.path === selection ? live : (saved[f.path] ?? GEOMETRY_DEFAULT)} />
            <span className="thumb-name">{f.name}</span>
          </div>
        ))}
      </div>
      <button className="strip-chevron" onClick={() => selectRelative(1)} disabled={batch} aria-label={tz('Next','下一张')}>
        <ChevronRight />
      </button>
    </div>}
    </footer>
  );
}

let version = 0;
thumbs.onChange(() => version++);
const thumbVersion = () => version;
const listenThumbs=(cb:()=>void)=>thumbs.onChange(cb);
export function useThumbUpdates(){
  return useSyncExternalStore(listenThumbs,thumbVersion);
}

const CELL_H = 110;

export function Thumb({ path, geometry, height = CELL_H }: { path: string; geometry: Geometry; height?: number }) {
  const [visible,setVisible]=useState(false);
  const placeholder=useRef<HTMLDivElement>(null);
  useEffect(()=>{
    const target=placeholder.current;
    if(!target)return;
    const io=new IntersectionObserver(([entry])=>setVisible(!!entry?.isIntersecting),{rootMargin:'400px'});
    io.observe(target);return ()=>io.disconnect();
  },[]);
  const url=visible?thumbs.get(path):null;
  const ref = useRef<HTMLCanvasElement>(null);
  const [img, setImg] = useState<HTMLImageElement | null>(null);
  useEffect(() => {
    if(!url){setImg(null);return}
    const i = new Image();
    i.onload = () => setImg(i);
    i.src = url;
    return ()=>{i.onload=null};
  }, [url]);
  useEffect(() => {
    const c = ref.current;
    if (!c || !img) return;
    const plan = thumbnailGeometryPlan(geometry, { width: img.naturalWidth, height: img.naturalHeight }, height);
    c.width = plan.width;
    c.height = plan.height;
    const ctx = c.getContext('2d')!;
    ctx.setTransform(...plan.imageTransform);
    ctx.drawImage(img, 0, 0);
    if (plan.cropPolygon) {
      // Darken outside the crop: whole cell minus the crop polygon.
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.fillStyle = 'rgba(45,45,44,0.82)';
      ctx.beginPath();
      ctx.rect(0, 0, plan.width, plan.height);
      const pts = plan.cropPolygon;
      ctx.moveTo(pts[0]!.x, pts[0]!.y);
      for (const p of pts.slice(1)) ctx.lineTo(p.x, p.y);
      ctx.closePath();
      ctx.fill('evenodd');
    }
  }, [img, geometry, height]);
  return <div ref={placeholder} style={{display:'flex',justifyContent:'center',alignItems:'center'}}>{url?<canvas ref={ref}/>:<div className="placeholder"/>}</div>;
}
