import { useRef, useLayoutEffect, useState } from 'react';
import { t, tz } from '../i18n';
import { SidebarRight } from '../controls/icons';
import { inspectorTabs, type InspectorTab, railWidth, settingsStore, useSettings } from '../state/settings';
import { toggleInspector, useSession } from '../state/session';
import { CropSection, DateBackSection, EnlargerSection, FilmEdgeSection, FilmSection, PrintSection } from '../panels/LeftRail';
import { HSLSection, MixerSection, PerspectiveSection, CameraSection, ColorBalanceSection, CurveSection, ExposureSection, FilmFormatSection, GrainSection, LatitudeSection, ScenePlacementSection, WhiteBalanceSection } from '../panels/RightRail';
import {isNeutral} from '@shared/adjustments';
import { Presets } from '../panels/Presets';

function title(tab: InspectorTab) {
  return { presets:tz('Presets','预设'), preDev:t('tabPreDev'), film:t('sectionFilm'), postDev:t('tabPostDev'), effects:tz('Effects','效果'), crop:tz('Crop','裁剪') }[tab];
}

// Same 24-point paths as InspectorGlyph in Build 4.
function Glyph({ tab }: { tab: InspectorTab }) {
  const shapes = {
    presets: <><path d="M3 16 2 4 15 3 M9 18h5"/><rect x="6" y="6" width="15" height="15" rx="1"/><rect x="9" y="9" width="9" height="6"/></>,
    preDev: <><circle cx="12" cy="12" r="10"/>{Array.from({length:6},(_,i)=><path key={i} transform={'rotate('+i*60+' 12 12)'} d="M20.28 6.57 16.4 12 14.2 15.81"/>)}</>,
    film: <><rect x="3" y="5" width="10" height="15" rx="2"/><path d="M5 5V3h6v2M13 8l8-1v7l-3 1v3h-5M6 9h4M6 16h4"/></>,
    postDev: <><path d="M4 20V4h10v2M12 10v2h4v-2M12 15l-2 3m6-3 2 3M2 21h19"/><rect x="10" y="6" width="8" height="4" rx="1"/></>,
    effects: <><rect x="3" y="3" width="18" height="18" rx="1.5"/><path d="M5 5h2v2H5zM5 11h2v2H5zM5 17h2v2H5zM16 3Q9 9 14 14Q16 18 13 21M19 8l-2 3"/></>,
    crop: <path d="M1 6h16v16M6 2v16h16M10 14l5-5m-4 0h4v4"/>,
  };
  return <svg width="22" height="22" viewBox="0 0 24 24" stroke="currentColor" fill="none" strokeWidth="1.45" strokeLinecap="round" strokeLinejoin="round" aria-hidden>{shapes[tab]}</svg>;
}

import {Layer,Optics,Leaks,PaperBorder,Wear,HalfFrame} from '../panels/Effects';
function Sections({tab}:{tab:Exclude<InspectorTab,'presets'>}) {
  const pair=useSession(s=>!!s.sidecar.params.pair);
  switch(tab) {
    case 'film': return <><FilmSection/><PrintSection/><GrainSection/><EnlargerSection/></>;
    case 'preDev': return <><LatitudeSection/><CameraSection/><PerspectiveSection/><FilmFormatSection/><ScenePlacementSection/><CurveSection scene/></>;
    case 'postDev': return <><WhiteBalanceSection/><ExposureSection/><HSLSection/><MixerSection/><CurveSection/><ColorBalanceSection/></>;
    case 'effects': return <><Optics/><FilmEdgeSection/><PaperBorder/><Leaks/><DateBackSection/><Wear/></>;
    case 'crop': return pair?<HalfFrame/>:<CropSection/>;
  }
}

export function Inspector() {
  const [creating,setCreating] = useState(false);
  const tab = useSettings(s=>s.inspector);
  const collapsed = useSettings(s=>s.rightCollapsed);
  const width = useSettings(s=>s.rightWidth);
  const graded=useSession(s=>s.sidecar.adjustments.enabled&&!isNeutral(s.sidecar.adjustments));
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
  return <>
    <div className="rail-hotspot"><button className="btn" aria-label={collapsed?tz('Expand panel','展开面板'):tz('Collapse panel','收起面板')}
      onClick={()=>toggleInspector(tab)}>{collapsed?'‹':'›'}</button></div>
    <aside className="rail right" data-testid="right-rail" hidden={collapsed}>
      <div className="rail-grip" role="separator" tabIndex={0} aria-orientation="vertical" aria-valuemin={280} aria-valuemax={364} aria-valuenow={width}
        aria-label={tz('Adjust panel width','调节面板宽度')} onDoubleClick={()=>resize(288)}
        onPointerDown={e=>{drag.current={x:e.clientX,w:width};e.currentTarget.setPointerCapture(e.pointerId)}}
        onPointerMove={e=>{if(drag.current)resize(drag.current.w+drag.current.x-e.clientX)}}
        onLostPointerCapture={()=>{drag.current=null}}
        onKeyDown={e=>{if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();e.stopPropagation();resize(width+(e.key==='ArrowLeft'?4:-4))}}}/>
      <div className="rail-header">
        <strong>{title(tab)}</strong>
        {tab==='presets'&&<button className="btn" disabled={!canCrop} onClick={()=>setCreating(!creating)}>＋ {tz('New','新建')}</button>}
        <button className="collapse-panel" aria-label={tz('Collapse','收起')} onClick={()=>toggleInspector(tab)}><SidebarRight/>{tab!=='presets'&&tz('Collapse','收起')}</button>
      </div>
      {tab==='presets'?<Presets creating={creating} onClose={()=>setCreating(false)}/>:<div key={tab} className="rail-scroll" ref={scroll} onScroll={e=>{if(!collapsed)offsets.current[tab]=e.currentTarget.scrollTop}}>
        {(tab==='postDev'||tab==='film')&&<Layer/>}<Sections tab={tab}/>
      </div>}
    </aside>
    <nav className="inspector-tabs" aria-label={tz('Editing tools','编辑工具')}>
      {inspectorTabs.map(key=><button key={key} data-graded={key==='postDev'&&graded} data-testid={'tab-'+key} aria-pressed={!collapsed&&key===tab} disabled={key==='crop'&&!canCrop} onClick={()=>{setCreating(false);toggleInspector(key)}}>
        <Glyph tab={key}/>{title(key)}
      </button>)}
    </nav>
  </>;
}
