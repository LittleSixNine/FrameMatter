import {labelFor} from '@shared/shortcuts';
import { useRef, useLayoutEffect, useState } from 'react';
import { t, tz } from '../i18n';
import { SidebarRight } from '../controls/icons';
import { inspectorTabs, type InspectorTab, railWidth, settingsStore, useSettings } from '../state/settings';
import { currentGrade,setParams,toggleInspector, useSession } from '../state/session';
import { CropSection, DateBackSection, EnlargerSection, FilmEdgeSection, FilmSection, PrintSection } from '../panels/LeftRail';
import { HSLSection, MixerSection, PerspectiveSection, CameraSection, ColorBalanceSection, CurveSection, ExposureSection, FilmFormatSection, GrainSection, ScenePlacementSection, WhiteBalanceSection } from '../panels/RightRail';
import {isNeutral} from '@shared/adjustments';
import { Presets } from '../panels/Presets';

function title(tab: InspectorTab) {
  return { presets:tz('Presets','预设'), preDev:t('tabPreDev'), film:t('sectionFilm'), postDev:t('tabPostDev'), effects:tz('Effects','效果'), crop:tz('Crop','裁剪') }[tab];
}

// Same 24-point paths as InspectorGlyph in Build 4.
function Glyph({ tab,layout }: { tab: InspectorTab; layout?:'stack'|'across' }) {
  const shapes = {
    presets: <><path d="M3 16 2 4 15 3 M9 18h5"/><rect x="6" y="6" width="15" height="15" rx="1"/><rect x="9" y="9" width="9" height="6"/></>,
    preDev: <><circle cx="12" cy="12" r="10"/>{Array.from({length:6},(_,i)=><path key={i} transform={'rotate('+i*60+' 12 12)'} d="M20.28 6.57 16.4 12 14.2 15.81"/>)}</>,
    film: <><rect x="3" y="5" width="10" height="15" rx="2"/><path d="M5 5V3h6v2M13 8l8-1v7l-3 1v3h-5M6 9h4M6 16h4"/></>,
    postDev: <><path d="M4 20V4h10v2M12 10v2h4v-2M12 15l-2 3m6-3 2 3M2 21h19"/><rect x="10" y="6" width="8" height="4" rx="1"/></>,
    effects: <><rect x="3" y="3" width="18" height="18" rx="1.5"/><path d="M5 5h2v2H5zM5 11h2v2H5zM5 17h2v2H5zM16 3Q9 9 14 14Q16 18 13 21M19 8l-2 3"/></>,
    crop: layout?<g transform={layout==='stack'?'rotate(90 12 12)':undefined}>
      <rect x="2" y="5" width="8" height="14" rx="1.4"/>
      <rect x="14" y="5" width="8" height="14" rx="1.4"/>
    </g>:<path d="M1 6h16v16M6 2v16h16M10 14l5-5m-4 0h4v4"/>,
  };
  return <svg width="22" height="22" viewBox="0 0 24 24" stroke="currentColor" fill="none" strokeWidth="1.45" strokeLinecap="round" strokeLinejoin="round" aria-hidden>{shapes[tab]}</svg>;
}

import {ToggleRow} from '../controls/controls';
import {pairLabel,Optics,Leaks,PaperBorder,Wear,HalfFrame} from '../panels/Effects';
function Sections({tab}:{tab:Exclude<InspectorTab,'presets'>}) {
  const simulate=useSession(s=>s.sidecar.params.simulateCapture);
  const pair=useSession(s=>!!s.sidecar.params.pair);
  switch(tab) {
    case 'film': return <><FilmSection/><PrintSection/><GrainSection/><EnlargerSection/></>;
    case 'preDev': return <>
      <CameraSection/><PerspectiveSection/><FilmFormatSection/>{simulate&&<><ScenePlacementSection/><CurveSection scene/></>}</>;
    case 'postDev': return <><WhiteBalanceSection/><ExposureSection/><HSLSection/><MixerSection/><CurveSection/><ColorBalanceSection/></>;
    case 'effects': return <><Optics/><FilmEdgeSection/><PaperBorder/><Leaks/><DateBackSection/><Wear/></>;
    case 'crop': return pair?<HalfFrame/>:<CropSection/>;
  }
}

function CaptureMode(){
  const simulate=useSession(s=>s.sidecar.params.simulateCapture);
  const bypass=useSession(s=>s.sidecar.params.noFilm);
  const disabled=useSession(s=>!s.selection||s.batchExporting)||bypass;
  return <div className="capture-mode">
    <ToggleRow testId="simulate-capture" label={tz('Simulate capture','模拟拍摄')} disabled={disabled} on={simulate} onChange={simulateCapture=>setParams(p=>({...p,simulateCapture}))}/>
    {!bypass&&<strong>{simulate?tz('Simulated re-exposure','模拟二次曝光'):tz('Direct exposure','原始曝光直通')}</strong>}
    <p>{bypass?tz('Enable film simulation to choose how to expose the image.','先启用胶片模拟，再选择如何处理原片。'):
      simulate?tz('Simulate photographing the scene again with a film camera. The film’s exposure latitude shapes the highlights and shadows for a closer match to its look.','像用胶片相机再拍一次，并模拟胶片的宽容度范围，更贴近胶片的风格。'):
      tz('Apply the film to the photo as shot, keeping its exposure and white balance. Film and paper can still change the final brightness and color. Skipping re-exposure helps keep results consistent when editing a batch.','沿用原片的曝光和白平衡，直接套用胶片效果。胶片和相纸仍会改变成片的亮度和颜色。由于不需要二次曝光，在批量编辑过程中效果更稳定。')}</p>
  </div>;
}

export function Inspector() {
  const direct=useSession(s=>!s.sidecar.params.simulateCapture);
  const keys=useSettings(s=>s.keys);
  const [creating,setCreating] = useState(false);
  useLayoutEffect(()=>{
    const create=()=>{toggleInspector('presets');setCreating(true)};
    window.addEventListener('framematter-save-look',create);
    return ()=>window.removeEventListener('framematter-save-look',create);
  },[]);
  const tab = useSettings(s=>s.inspector);
  const collapsed = useSettings(s=>s.rightCollapsed);
  const width = useSettings(s=>s.rightWidth);
  const pair=useSession(s=>s.sidecar.params.pair);
  const hole=useSession(s=>s.hole);
  const graded=useSession(s=>currentGrade(s).enabled&&!isNeutral(currentGrade(s)));
  const name=(key:InspectorTab)=>pair&&key==='crop'?tz('Half frame','半格'):title(key);
  const canCrop = useSession(s=>!!s.selection);
  const scroll = useRef<HTMLDivElement>(null);
  const offsets = useRef<Partial<Record<InspectorTab,number>>>({});
  const drag = useRef<{x:number;w:number} | null>(null);
  const resize = (w:number)=>settingsStore.getState().set('rightWidth',railWidth(w));
  useLayoutEffect(()=>{
    const el=scroll.current;
    if(!el)return;
    el.scrollTop=offsets.current[tab]??0;
  },[tab,collapsed]);
  const selection=useSession(s=>s.selection);
  const paired=!!pair;
  useLayoutEffect(()=>{
    if(tab==='crop'&&paired&&scroll.current)scroll.current.scrollTop=0;
  },[selection,tab,paired,hole]);
  return <>
    <div className="rail-hotspot"><button className="btn" title={labelFor('ctrl+b',keys)} aria-label={collapsed?tz('Expand panel','展开面板'):tz('Collapse panel','收起面板')}
      onClick={()=>toggleInspector(tab)}>{collapsed?'‹':'›'}</button></div>
    <aside className="rail right" data-testid="right-rail" hidden={collapsed}>
      <div className="rail-grip" role="separator" tabIndex={0} aria-orientation="vertical" aria-valuemin={280} aria-valuemax={364} aria-valuenow={width}
        aria-label={tz('Adjust panel width','调节面板宽度')} onDoubleClick={()=>resize(288)}
        onPointerDown={e=>{drag.current={x:e.clientX,w:width};e.currentTarget.setPointerCapture(e.pointerId)}}
        onPointerMove={e=>{if(drag.current)resize(drag.current.w+drag.current.x-e.clientX)}}
        onLostPointerCapture={()=>{drag.current=null}}
        onKeyDown={e=>{if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();e.stopPropagation();resize(width+(e.key==='ArrowLeft'?4:-4))}}}/>
      <div className="rail-header">
        <strong>{name(tab)}</strong>
        {pair&&hole&&pair[hole]&&(tab==='postDev'||tab==='film')&&<button className="pair-scope" title={tz('Edit half-frame pair','切换半格编辑范围')} onClick={()=>toggleInspector('crop')}>{pairLabel(pair.turned,hole)} ›</button>}
        {tab==='presets'&&<button className="btn" disabled={!canCrop} onClick={()=>setCreating(!creating)}>＋ {tz('New','新建')}</button>}
        <button className="collapse-panel" aria-label={tz('Collapse','收起')} onClick={()=>toggleInspector(tab)}><SidebarRight/>{tab!=='presets'&&tz('Collapse','收起')}</button>
      </div>
      {tab==='preDev'&&<CaptureMode/>}
      {tab==='presets'?<Presets creating={creating} onClose={()=>setCreating(false)}/>:<div key={tab} className="rail-scroll" data-tab={tab} ref={scroll} onScroll={e=>{if(!collapsed)offsets.current[tab]=e.currentTarget.scrollTop}}>
        <Sections tab={tab}/>
      </div>}
    </aside>
    <nav className="inspector-tabs" aria-label={tz('Editing tools','编辑工具')}>
      {inspectorTabs.map(key=><button key={key} data-graded={key==='postDev'&&graded} data-testid={'tab-'+key} title={key==='crop'?name(key)+' ('+labelFor('c',keys)+')':name(key)} aria-pressed={!collapsed&&key===tab} disabled={key==='crop'&&!canCrop} onClick={()=>{setCreating(false);toggleInspector(key)}}>
        <span className="tab-glyph"><Glyph tab={key} layout={key==='crop'&&pair?(pair.turned?'stack':'across'):undefined}/>{key==='preDev'&&direct&&
          <svg className="capture-off" viewBox="0 0 28 28" aria-label={tz('Capture simulation off','模拟拍摄已关闭')}>
            <path fill="currentColor" d="M3 9h6l2-3h6l2 3h6v14H3z"/><circle cx="14" cy="15" r="5" fill="var(--card)"/>
            <path d="M5 5l18 18" stroke="var(--card)" strokeWidth="6"/><path d="M5 5l18 18" stroke="currentColor" strokeWidth="2.6"/>
          </svg>}</span>{name(key)}
      </button>)}
    </nav>
  </>;
}
