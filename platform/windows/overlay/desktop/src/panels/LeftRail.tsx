import {dateGate,gates} from '@shared/effects';
import {cameraFor,exposureLine,advanceGate,madeIn,lcdFaces,edgePrint,FILM_EDGE_FORMATS,dateText,FILM_EDGE_DEFAULT,DATE_BACK_DEFAULT} from '@shared/params';
import {cropGeometry,printGeometry} from '@shared/effects';
// LeftRail.tsx — "Film and Print" (`Panels/LeftPanel.swift`):
// Navigator · Settings Clipboard · Film · Film Edge · Date Back · Print · Crop
// · Enlarger. Everything here runs in the engine except Crop (geometry, one
// draw).

import { useEffect, useRef } from 'react';
import { SegmentedSwitch,ScrubSlider, Section, ToggleRow, PillMenu, Checkbox, signed } from '../controls/controls';
import { Crop, Disclosure, FlipH, FlipV, RotateLeft, RotateRight } from '../controls/icons';
import { t, tz } from '../i18n';
import {
  aspectOf,createPair,setTool,solveNow,
  copySettings,
  pasteSettings,
  setGeometry,
  setPages,
  setParams,
  syncSettings,
  useSession,
  zoomToFit,
  sessionStore,
  setView,
} from '../state/session';
import { WINDOWS_GROUPS, type ClipboardGroup } from '@shared/clipboard';
import {
  CROP_ASPECT_PICKER,
  type CropAspect,
  aspectCanonical,
  aspectHasOrientation,
  aspectIsPortrait,
  aspectLabel,
  aspectTransposed,
  outputSize,
  straightened,
  turned,
  withAspect,
} from '@shared/geometry';
import { clamp } from '@shared/params';
import { useOutput } from '../canvas/output';
import { useSettings } from '../state/settings';
import { StockList } from './StockList';
import { unsupportedReason } from './gate';

export function NavigatorSection() {
  const out = useOutput();
  const view = useSession((s) => s.view);
  const canvasPx = useSession((s) => s.canvasPx);
  const native = useSession((s) => s.nativeSize);
  const geometry = useSession((s) => s.tool==='crop'?cropGeometry(s.sidecar):printGeometry(s.sidecar));
  const o = native ? outputSize(geometry, native) : null;
  // The part of the output the canvas shows, in output uv.
  const vis =
    o && !view.fit
      ? (() => {
          const w = Math.min(1, canvasPx.width / (o.width * view.zoom));
          const h = Math.min(1, canvasPx.height / (o.height * view.zoom));
          return { x: clamp(view.cx - w / 2, 0, 1 - w), y: clamp(view.cy - h / 2, 0, 1 - h), w, h };
        })()
      : null;
  const pan = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!o || !out) return;
    const r = e.currentTarget.getBoundingClientRect();
    // The output is letterboxed inside the well (object-fit: contain).
    const k = Math.min(r.width / out.width, r.height / out.height);
    const ox = (r.width - out.width * k) / 2;
    const oy = (r.height - out.height * k) / 2;
    const u = clamp((e.clientX - r.left - ox) / (out.width * k), 0, 1);
    const v = clamp((e.clientY - r.top - oy) / (out.height * k), 0, 1);
    const s = sessionStore.getState().view;
    setView({ fit: false, zoom: s.fit ? Math.max(1, sessionStore.getState().fitZoom * 2) : s.zoom, cx: u, cy: v });
  };
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    const ctx = c.getContext('2d')!;
    if (!out) {
      ctx.clearRect(0, 0, c.width, c.height);
      return;
    }
    c.width = out.width;
    c.height = out.height;
    ctx.putImageData(new ImageData(new Uint8ClampedArray(out.data), out.width, out.height), 0, 0);
  }, [out, view.fit, view.zoom, canvasPx]);
  const tool = useSession(s => s.tool);
  if (tool === 'crop' || !vis || (vis.w >= 1 && vis.h >= 1)) return null;
  return (
    <div className="nav-overlay">
      <div className="navigator" data-testid="navigator" onPointerDown={e=>{e.currentTarget.setPointerCapture(e.pointerId);pan(e)}} onPointerMove={(e) => e.buttons === 1 && pan(e)}>
        <canvas ref={ref} />
        {vis && out && <NavigatorBox vis={vis} aspect={out.width / out.height} />}
        <button className="navigator-fit" onClick={zoomToFit} title={tz('Fit (,)', '适合窗口（,）')}>
          {view.fit ? t('helpFit') : `${Math.round(view.zoom * 100)} %`}
        </button>
      </div>
    </div>
  );
}

function NavigatorBox({ vis, aspect }: { vis: { x: number; y: number; w: number; h: number }; aspect: number }) {
  // Drawn in the well's own box: the picture's letterbox is computed by CSS
  // with a percentage-based inner frame of the same aspect.
  return (
    <div style={{ position: 'absolute', inset: 0, display: 'flex', alignItems: 'center', justifyContent: 'center', pointerEvents: 'none' }}>
      <div style={{ position: 'relative', aspectRatio: String(aspect), maxWidth: '100%', maxHeight: '100%', width: aspect >= 203 / 183 ? '100%' : 'auto', height: aspect >= 203 / 183 ? 'auto' : '100%' }}>
        <div
          style={{
            position: 'absolute',
            left: `${vis.x * 100}%`,
            top: `${vis.y * 100}%`,
            width: `${vis.w * 100}%`,
            height: `${vis.h * 100}%`,
            border: '1px solid var(--accent)',
          }}
        />
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- Clipboard

const GROUP_LABEL: Record<ClipboardGroup, () => string> = {
  filmAndPaper: () => t('clipFilmAndPaper'),
  exposure: () => t('clipExposure'),
  whiteBalance: () => t('clipWhiteBalance'),
  filmEffects: () => t('clipFilmEffects'),
  printEffects: () => t('clipPrintEffects'),
  scenePlacement: () => t('clipScenePlacement'),
  postDev:()=>tz('Post-development','后期调色'),
  perspective:()=>tz('RAW perspective','RAW 透视'),
  rawInterpretation:()=>tz('RAW interpretation','RAW 解释'),
};

export function ClipboardSection() {
  const groups = useSession((s) => s.clipboardGroups);
  const clip = useSession((s) => s.clipboard);
  const picked = useSession((s) => s.picked);
  const selection = useSession((s) => s.selection);
  const others = picked.filter((p) => p !== selection).length;
  const toggle = (g: ClipboardGroup) =>{
    const clipboardGroups=groups.includes(g)?groups.filter(x=>x!==g):WINDOWS_GROUPS.filter(x=>x===g||groups.includes(x));
    setPages({clipboardGroups});
    try{localStorage.setItem('clipboard.groups',JSON.stringify(clipboardGroups))}catch{/* keep in memory */}
  };
  return (
    <Section id="clipboard" title={t('sectionClipboard')}>
      {WINDOWS_GROUPS.map((g) => (
        <div className="row toggle-row" key={g}>
          <span className="row-label">{GROUP_LABEL[g]()}</span>
          <Checkbox on={groups.includes(g)} onChange={() => toggle(g)} label={GROUP_LABEL[g]()} />
        </div>
      ))}
      <div className="row" style={{ gap: 8 }}>
        <button className="btn" disabled={!selection || !groups.length} onClick={copySettings} title={t('clipCopyHelp')}>
          {t('clipCopy')}
        </button>
        <button className="btn" disabled={!clip || !selection} onClick={() => void pasteSettings()}>
          {others > 0 ? t('clipPasteTo').replace('%d', String(others + 1)) : t('clipPaste')}
        </button>
        <button className="btn" disabled={!selection || others === 0 || !groups.length} data-testid="sync-picked" onClick={() => void syncSettings()}>
          {others > 0 ? t('clipSyncTo').replace('%d', String(others)) : t('clipSync')}
        </button>
      </div>
      <div className="caption">{clip ? tz(`Holds: ${clip.sourceName} · ${clip.groups.length} groups`, `内容：${clip.sourceName} · ${clip.groups.length} 组`) : t('clipEmpty')}</div>
    </Section>
  );
}

// --------------------------------------------------------------------- Film

export function FilmSection() {
  const catalog = useSession((s) => s.catalog);
  const film = useSession((s) => s.sidecar.params.filmStock);
  const bypass = useSession(s=>!!s.sidecar.params.noFilm);
  const prefs=useSettings(s=>s);
  const choose=(id:string)=>setParams(p=>catalog.selectFilm(p,id));
  const reset=()=>setParams(p=>catalog.selectFilm(p,'kodak_portra_400',true));
  const rows = catalog.filmGroups().flatMap((g) => [
    { id: '__g' + g.title, name: g.title === 'Monochrome' ? tz('Black & white', '黑白负片') : g.title === 'Positive' ? t('filmGroupPositive') : t('filmGroupNegative'), header: true },
    ...g.films.map((f) => ({ id: f.id, name: f.name, cine: f.use === 'cine', cover: catalog.coverURL(f.id,prefs) })),
  ]);
  return (
    <Section
      id="film" resetEnabled={film!=='kodak_portra_400'||bypass} cover={bypass?undefined:catalog.coverURL(film,prefs)??undefined}
      trailing={bypass?tz("Off","未应用"):catalog.stock(film)?.name}
      onReset={reset} resetHelp={tz('Reset film to Portra 400','将胶片重置为 Portra 400')}
      title={t('sectionFilm')}
      menu={[
        {label:tz("Don't apply film simulation","不应用胶片模拟"),checked:bypass,onSelect:()=>setParams(p=>({...p,noFilm:!p.noFilm}))},
        {label:tz('Reset film to Portra 400','将胶片重置为 Portra 400'),onSelect:reset},
      ]}>
      <div className="stock-view">
        <button aria-pressed={!prefs.stockList} onClick={()=>prefs.set('stockList',false)}>{tz('Grid','封面网格')}</button>
        <button aria-pressed={prefs.stockList} onClick={()=>prefs.set('stockList',true)}>{tz('List','列表')}</button>
      </div>
      <StockList rows={rows} selected={bypass?'':film} onSelect={choose} list={prefs.stockList} testId="film-list" />
    </Section>
  );
}

// ------------------------------------------------- Film Edge, Date Back

export function FilmEdgeSection() {
  const formats=useSession(s=>s.catalog.stock(s.sidecar.params.filmStock)?.formats);
  const gate = useSession((s) => s.gate);
  const fe = useSession((s) => s.sidecar.params.filmEdge);
  const reason = unsupportedReason('overscan', gate.overscan);
  const set=(patch:Partial<typeof fe>)=>setParams(p=>({...p,filmEdge:{...p.filmEdge,...patch}}));
  const size=useSession(s=>s.nativeSize);
  const geo=useSession(s=>cropGeometry(s.sidecar));
  const label=useSession(s=>edgePrint(s.sidecar.params));
  const aperture=useSession(s=>s.metadata?.aperture);
  const [longMM,shortMM]=gates[fe.format]??gates['135']!;
  const across=fe.orientation?fe.orientation>0:!size||size.width>=size.height;
  const cine=/^(8|16|35|65)_/.test(fe.format);
  const names:Record<string,string>={'8_super':'Super 8','16_super':'Super 16','35_4perf':'35 mm · 4 perf','65_5perf':'65 mm · 5 perf','65_15perf':'65 mm · 15 perf','135_half':tz('135 half','135 半格'),'135_full_67':tz('135 full width','135 全宽'),'135_xpan':'XPan'};
  const rotateLabel=across?tz('Switch to portrait','改为竖向'):tz('Switch to landscape','改为横向');
  const edgeValue=(v:number)=>v.toFixed(Number.isInteger(v*10)?1:2);
  const depth=<ScrubSlider snap={0.1} label={tz('Gate depth','片门深度')} value={fe.gateDepth} range={[1,4]} zero={1} format={edgeValue} onChange={gateDepth=>set({gateDepth})}/>;
  return (
    <Section onReset={()=>set({...FILM_EDGE_DEFAULT,frameNumber:fe.frameNumber,cameraSeed:fe.cameraSeed,frameSeed:fe.frameSeed,seeded:fe.seeded,pair:fe.pair,format:fe.pair?'135_half':'135'})} id="filmEdge" foldedNote={fe.active?[names[fe.format]??fe.format,fe.view==='strip'?t('edgeViewStrip'):t('edgeViewFiled')].join(' · '):undefined} title={t('sectionFilmEdge')} unsupported={reason}
      trailing={<Checkbox label={t('sectionFilmEdge')} on={fe.active} onChange={active=>setParams(q=>({...q,filmEdge:{...q.filmEdge,active}}))}/>}>
      {!fe.pair&&<>
        <div className="row edge-format">
          <span className="row-label">{t('edgeFormat')}</span>
          <PillMenu value={fe.format} display={fe.format==='135_full_67'?tz('Full width','全宽'):undefined} testId="film-gate"
            options={[...FILM_EDGE_FORMATS].sort((a,b)=>Number(!a.startsWith('135'))-Number(!b.startsWith('135'))).map(value=>({
              value,group:value.startsWith('135')?'135':value.startsWith('120')?'120':tz('Motion picture','电影胶片'),
              badge:gates[value]?.join(' × ')+' mm',disabled:!madeIn(value,formats),label:names[value]??value.replace('_',' ').replace('x','×')
            }))} onChange={format=>set({format,active:true})}/>
          <small>{longMM} × {shortMM}</small>
        </div>
        {fe.format==='135_half'&&<button className="btn" onClick={()=>void createPair()}>{tz('Enter half-frame pair','进入半格拼接')}</button>}
      </>}
      <div className="row">
        <span className="row-label">{t('edgeView')}</span>
        <SegmentedSwitch value={fe.view} options={[{value:'strip',label:t('edgeViewStrip')},{value:'filed',label:t('edgeViewFiled')}]}
          onChange={view=>set({view})}/>
      </div>
      {!fe.pair&&<>
        <div className="row gate-actions">
          <span className="row-label">{tz('Framing','取景')}</span>
          <button className="btn edge-action" disabled={!fe.active} onClick={()=>setTool(sessionStore.getState().tool==='crop'?'select':'crop',true)}>
            <Crop size={14}/>{tz('Frame in gate','在片门中')}
          </button>
          <button className="icon-btn gate-orientation" disabled={!fe.active} title={rotateLabel} aria-label={rotateLabel} onClick={()=>set({orientation:across?-1:1})}>
            <svg width="17" height="17" viewBox="0 0 18 18" stroke="currentColor" fill="none" strokeWidth="1.2" aria-hidden>
              <rect x={across?2:4} y={across?4:2} width={across?14:10} height={across?10:14} rx="1.3"/>
            </svg>
          </button>
        </div>
        <ScrubSlider snap={1} label={t('cropStraighten')} disabled={!fe.active} value={geo.angle} range={[-45,45]}
          format={v=>(v>=0?'+':'')+v.toFixed(1)+'°'} onChange={angle=>setGeometry(g=>({...g,angle}))}/>
        {size&&fe.active&&<div className="caption edge-note">
          {size.width.toLocaleString('en-US')} × {size.height.toLocaleString('en-US')} px · {(size.width*size.height/1e6).toFixed(1)} MP
          <br/>{tz('The film edge takes no picture pixels.','片边不占用画面像素')}
        </div>}
      </>}
      <div className="edge-subhead">{tz('Gate and scan','片门与扫描')}</div>
      <div className="edge-inset">
        {fe.format.startsWith('120')&&<ToggleRow label={tz('Slit 65 mm','65 mm 分切齿孔')} on={fe.slitFilmPerforations} onChange={slitFilmPerforations=>set({slitFilmPerforations})}/>}
        <div className="row">
          <span className="row-label">{tz('Hole backing','齿孔背景')}</span>
          <SegmentedSwitch value={fe.holes} options={[{value:'white',label:tz('White','白色')},{value:'black',label:tz('Black','黑色')}]} onChange={holes=>set({holes})}/>
        </div>
        {!cine&&fe.format!=='135_full_67'&&depth}
        <div className="row">
          <span className="row-label">{tz('Advance','过片')}</span>
          <button className="btn edge-action" onClick={()=>set(advanceGate(fe,true))}>
            <svg width="13" height="13" viewBox="0 0 16 16" fill="currentColor" aria-hidden>
              <rect x="1.5" y="1.5" width="13" height="13" rx="2" stroke="currentColor" strokeWidth="1.2" fill="none"/>
              {[5,11].map(x=><circle key={x} cx={x} cy={x} r="1"/>)}<circle cx="8" cy="8" r="1"/>
            </svg>{tz('Advance frame','换一格')}
          </button>
        </div>
        {!cine&&<ScrubSlider snap={1} label={tz('Frame number','片号')} value={fe.frameNumber} range={[0,99]} format={v=>v.toFixed(0)} onChange={n=>set({frameNumber:Math.round(n)})}/>}
      </div>
      {!cine&&<ToggleRow label={tz('Lettering halation','独立片边字光晕')} on={fe.independentLetteringHalation} onChange={independentLetteringHalation=>set({independentLetteringHalation})}/>}
      <div className="edge-subhead">{tz('Light leaks and fog','漏光与灰雾')}</div>
      <div className="edge-inset">
        <ScrubSlider snap={0.25} label={t('edgeFog')} value={fe.fog} range={[0,4]} zero={1} format={edgeValue} onChange={fog=>set({fog})}/>
        <ScrubSlider snap={0.25} label={t('edgeLeaks')} value={fe.leaks} range={[0,4]} format={edgeValue} onChange={leaks=>set({leaks})}/>
      </div>
      {(!!aperture||label)&&<div className="caption edge-note">
        {!!aperture&&<div>{tz('Lens','镜头')} f/{aperture}{tz(' from EXIF sets gate softness.','，来自 EXIF，决定片门边缘的柔和程度。')}</div>}
        {label&&<div>{tz('Edge code','边码')} {label}{fe.edgeText?tz(' · custom','，自定义。'):tz(' from the film stock.','，来自所选胶片。')}</div>}
      </div>}
      {!cine&&<details className="edge-more">
        <summary><span className="disclosure"><Disclosure/></span>{tz('More gate settings','更多片门设置')}</summary>
        <div className="edge-inset">
          <PillMenu label={tz('Gate','片门')} value={fe.gate} options={['auto','square','rounded','eared','shouldered','kicked'].map((value,i)=>({value,label:tz(value,['实测','方形','圆角','耳形','肩形','偏角'][i]!)}))} onChange={gate=>set({gate})}/>
          {fe.format==='135_full_67'&&depth}
          <button className="btn" onClick={()=>set(advanceGate(fe))}>{tz('New gate','更换片门')}</button>
          {fe.format.startsWith('135')&&<ScrubSlider snap={1} label={tz('Advance offset','过片偏移')} value={fe.rollOffset} range={[-4,3]} format={v=>v.toFixed(0)} onChange={n=>set({rollOffset:Math.round(n)})}/>}
          <label className="row"><span className="row-label">{tz('Edge print','片边文字')}</span><input className="unit-field" placeholder={label} value={fe.edgeText} maxLength={32} onChange={e=>set({edgeText:e.target.value})}/></label>
        </div>
      </details>}
    </Section>
  );
}

export function DateBackSection() {
  const gate = useSession((s) => s.gate);
  const d = useSession((s) => s.sidecar.params.dateBack);
  const meta=useSession(s=>s.metadata);
  const edge=useSession(s=>s.sidecar.params.filmEdge.active);
  useSettings(s=>s.recalculateEffectsAfterCrop);
  const support=useSession(s=>{
    const p=s.sidecar.params;
    return dateGate(p.pair?'135_half':s.gate.overscan&&p.filmEdge.active?p.filmEdge.format:cameraFor(p.filmFormatMM,aspectOf()));
  });
  const marginOnly=support==='margin'||d.face==='data'||d.order==='dateTimeSeconds';
  const reason=unsupportedReason('date_imprint',gate.dateImprint);
  const set=(patch:Partial<typeof d>)=>setParams(p=>({...p,dateBack:{...p.dateBack,...patch}}));
  const now=new Date();
  const capture=meta?.datetime_original?.replace(/^(\d{4}):(\d{2}):(\d{2}) /,'$1-$2-$3T');
  const stamp=capture??new Date(+now-now.getTimezoneOffset()*60000).toISOString().slice(0,19);
  const data=exposureLine(meta);
  const dateSummary=d.face==='data'?d.dataText:d.customText??(d.stamp?dateText(d.stamp,d.order):d.text);
  const summary=d.active?[d.face==='dots'?t('dateFaceDots'):d.face==='data'?t('dateFaceData'):'LCD',dateSummary].filter(Boolean).join(' · '):undefined;
  // A date saved for another camera is retained when the current gate cannot print it.
  const unavailable=support==='none';
  const switchDate=(active:boolean)=>set({active,text:capture?dateText(capture,d.order):d.text,dataText:d.dataText||data});
  return (
    <Section id="dateBack" title={t('sectionDateBack')} unsupported={reason} onReset={()=>set(DATE_BACK_DEFAULT)}
      foldedNote={summary}
      trailing={<Checkbox label={t('sectionDateBack')} on={d.active} disabled={unavailable&&!d.active} onChange={switchDate}/>}>
      {unavailable?<div className="caption">{tz('Date imprint is unavailable on panoramic and cinema gates','全景和电影画幅不支持日期打印')}</div>:<>
      <div className="row"><span className="row-label">{t('dateFace')}</span>
        <SegmentedSwitch value={d.face==='dots'||d.face==='data'?d.face:'lcd'}
          options={[{value:'lcd',label:'LCD'},{value:'dots',label:t('dateFaceDots')},{value:'data',label:t('dateFaceData')}]}
          onChange={v=>{
            const lcdStyle=Object.keys(lcdFaces).find(k=>lcdFaces[k]===d.face)??d.lcdStyle;
            set({face:v==='lcd'?lcdFaces[lcdStyle]??DATE_BACK_DEFAULT.face:v,lcdStyle,
              size:d.size===(d.face==='dots'?.6:.4)?(v==='dots'?.6:.4):d.size});
          }}/>
      </div>
      {d.face!=='dots'&&d.face!=='data'&&<PillMenu label={tz('LCD style','LCD 样式')} value={d.face}
        options={[
          {value:'dseg_classic_regular',label:'DSEG7 Classic'},
          {value:'dseg_mini_regular',label:'DSEG7 Mini'},
          {value:'dseg_mini_italic',label:'DSEG7 Mini Italic'},
          {value:'dseg',label:'DSEG7 Mini Bold Italic'},
          ...(d.face==='lcd'?[{value:'lcd',label:tz('Original','原版')}]:[]),
        ]} onChange={face=>set({face,lcdStyle:Object.keys(lcdFaces).find(k=>lcdFaces[k]===face)??'classicRegular'})}/>}
      {support==='margin'&&d.order==='dateTimeSeconds'&&d.face!=='data'&&<div className="caption">{tz('Date with seconds requires 135 film','完整日期加时分秒需要 135 画幅')}</div>}
      {!edge&&(marginOnly||d.placement==='rebate')&&<div className="caption">{tz('Enable film edge for margin printing','请开启片边后进行片间打印')}</div>}
      {d.face!=='data'&&<>
        <PillMenu label={tz('Format','格式')} value={d.order} options={['japan','us','europe','dayTime','timeSeconds','dateTimeSeconds'].map(value=>({value,label:dateText(d.stamp||stamp,value)}))} onChange={order=>set({order,text:capture?dateText(capture,order):d.text,customText:null})}/>
        <ToggleRow testId="date-manual" label={tz('Manual time','手动时间')} on={!!d.stamp}
          onChange={on=>set({stamp:on?stamp:'',text:capture?dateText(capture,d.order):'',customText:null})}/>
        {d.stamp&&<label className="row"><span className="row-label">{tz('Time','时间')}</span><input type="datetime-local" step="1" value={d.stamp||stamp} onChange={e=>set({stamp:e.target.value,customText:null})}/></label>}
        {!d.stamp&&!capture&&<div className="caption">{tz('No capture time. Set manual time.','无拍摄时间，请设置手动时间。')}</div>}
        {d.order==='dayTime'&&<div className="row"><span className="row-label">{tz('Time marks','时分标记')}</span>
          <SegmentedSwitch value={d.underline?'underline':'colon'} options={[{value:'colon',label:tz('Colon','冒号')},{value:'underline',label:tz('Underline','下划线')}]} onChange={v=>set({underline:v==='underline'})}/></div>}
        {support==='frame'&&<PillMenu label={tz('Placement','位置')} disabled={marginOnly||(!edge&&d.placement==='frame')} value={marginOnly?'rebate':d.placement} options={[{value:'frame',label:tz('Frame','画面内')},{value:'rebate',label:tz('Margin','片间')}]}
          onChange={placement=>set({placement})}/>}
        {d.face!=='lcd'&&<ScrubSlider snap={0.05} label={tz('Field gap','字段间距')} value={d.fieldGapH} range={[.2,3]} zero={1.2} onChange={fieldGapH=>set({fieldGapH})}/>}
        {support==='frame'&&<ScrubSlider snap={1} disabled={marginOnly||d.placement!=='frame'} label={tz('Margin','边距')} value={d.margin<0?20:d.margin} range={[0,100]} zero={20} onChange={margin=>set({margin})}/>}
        <ToggleRow label={tz('Also print data','同时打印拍摄数据')} disabled={!edge} reason={tz('Requires film edge','需要开启片边')} on={d.withData} onChange={withData=>set({withData,dataText:d.dataText||data})}/>
      </>}
      {(d.withData||d.face==='data')&&<input maxLength={48} value={d.dataText} onChange={e=>set({dataText:e.target.value})}/>}
      {!marginOnly&&d.placement==='frame'&&<div className="row">
        <span className="row-label">{t('dateCorner')}</span>
        <div className="date-corners" role="group" aria-label={t('dateCorner')}>
          {([['tl','Top left','左上'],['tr','Top right','右上'],['bl','Bottom left','左下'],['br','Bottom right','右下']] as const).map(([corner,en,zh])=>
            <button key={corner} type="button" title={tz(en,zh)} aria-label={tz(en,zh)} aria-pressed={d.corner===corner}
              data-corner={corner} onClick={()=>set({corner})}/>)}
        </div>
      </div>}
      <ScrubSlider snap={0.01} label={t('dateSize')} value={d.size} range={[0.2, 1]} zero={d.face==='dots'?.6:.4} onChange={(v) => set({ size: v })} />
      <ScrubSlider snap={1} label={t('dateBrightness')} sublabel={t('dateStops')} value={d.brightnessEV} range={[-2, 8]} zero={3.5} onChange={(v) => set({ brightnessEV: v })} />
      </>}
    </Section>
  );
}

// -------------------------------------------------------------------- Print

const POSITIVE_ID = '__positive';
const DIGITAL_ID = '__digital';

export function PrintFinishing() {
  const p = useSession(s => s.sidecar.params);
  const mask = p.contrastMask;
  return <>
    <Section id="toneMask" title={tz('Contrast mask', '反差蒙版')}>
      <ToggleRow label={tz('Enable','启用')} on={mask.active} disabled={!p.printEffects} reason={t('reasonPrintEffectsOff')}
        onChange={active => setParams(q => ({ ...q, contrastMask: { ...q.contrastMask, active } }))} />
      {(['highlights','shadows'] as const).map(k => <ScrubSlider key={k} label={k === 'highlights' ? tz('Highlights','高光') : tz('Shadows','阴影')}
        range={[0,3]} disabled={!p.printEffects} value={mask[k]} onChange={v => setParams(q => ({ ...q, contrastMask: { ...q.contrastMask, active: true, [k]: v } }))} />)}
    </Section>
  </>;
}

export function PrintSection() {
  const catalog = useSession((s) => s.catalog);
  const p = useSession((s) => s.sidecar.params);
  const gate = useSession((s) => s.gate);
  const positive = catalog.isPositive(p.filmStock);
  const paper=catalog.stock(p.filmStock)?.targetPrint;
  const prefs=useSettings(s=>s);
  const canSolve=useSession(s=>!!s.engineSession&&!s.batchExporting);
  const selectPaper=(id:string)=>setParams(q=>catalog.selectPaper(q,id));
  const mono = !!catalog.stock(p.filmStock)?.monochrome;
  const paperNotes:Record<string,string>={
    fujifilm_crystal_archive_typeii:'富士 · 晶彩相纸',ilford_multigrade_iv_rc:'伊尔福 · 多级反差黑白相纸',
    kodak_ektacolor_edge:'柯达 · 日常彩色相纸',kodak_endura_premier:'柯达 · 专业全能相纸',
    kodak_portra_endura:'柯达 · 柔和人像相纸',kodak_supra_endura:'柯达 · 均衡专业相纸',
    kodak_ultra_endura:'柯达 · 高反差商业相纸',kodak_2383:'柯达 · 电影正片 2383',kodak_2393:'柯达 · 电影正片 2393',
  };
  const positiveReason = t('reasonPositiveFilmDisablesPaper');
  const diReason = unsupportedReason('digital_intermediate', gate.digitalIntermediate);
  const rows = [
    ...catalog.paperGroups().flatMap((g) =>
      g.papers.length
        ? [
            { id: '__g' + g.title, name: g.title === 'Still' ? t('printGroupStill') : t('printGroupCine'), header: true },
            ...g.papers.map((s) => ({ id: s.id, name: s.name, subtitle:tz('',paperNotes[s.id]??''), cine: s.use === 'cine', disabled: positive || !!s.monochrome!==mono, reason: positive?positiveReason:mono?tz('Black-and-white film requires black-and-white paper','黑白胶片需使用黑白相纸印相'):tz('Select black-and-white film first','选择黑白胶片后可使用') })),
          ]
        : [],
    ),
    { id: '__gDigital', name: t('printGroupDigital'), header: true },
    { id: DIGITAL_ID, name: t('printDigitalIntermediate'), disabled: mono || positive || !!diReason, reason: mono ? tz('Colour negative only', '仅适用于彩色负片') : diReason ?? positiveReason },
    { id: '__gPositive', name: tz('Positive', '正片'), header: true },
    { id: POSITIVE_ID, name: t('printNone') },
  ];
  const selected = p.scanFilm || positive ? POSITIVE_ID : p.digitalIntermediate && gate.digitalIntermediate ? DIGITAL_ID : p.printStock;
  return (
    <Section id="print" menu={[
        {label:t('helpUseFilmPaper'),disabled:positive||!paper,onSelect:()=>{if(paper)selectPaper(paper)}},
        {label:t('actionProcess'),disabled:!canSolve,onSelect:()=>void solveNow()},
        {label:t('helpFastFlip'),disabled:!catalog.papers.some(s=>s.hasPreviewLUT),checked:prefs.fastPaper,onSelect:()=>prefs.set('fastPaper',!prefs.fastPaper)}
      ]} title={t('sectionPrint')} trailing={selected === POSITIVE_ID ? t('printNone') : selected === DIGITAL_ID ? t('printDigitalIntermediate') : catalog.stock(selected)?.name}>
      <StockList
        rows={rows}
        selected={selected}
        testId="paper-list"
        onSelect={(id) => {
          if (id === POSITIVE_ID) setParams((q) => ({ ...q, scanFilm: true, digitalIntermediate: false }));
          else if (id === DIGITAL_ID && !positive && !mono && !diReason) setParams((q) => ({ ...q, scanFilm: false, digitalIntermediate: true }));
          else selectPaper(id);
        }}
      />
      <ToggleRow label={t('printEffects')} disabled={positive||p.scanFilm||p.digitalIntermediate} on={p.printEffects} onChange={(v) => setParams((q) => ({ ...q, printEffects: v }))} />
      <ToggleRow
        label={t('printEDR')}
        sublabel={t('statusEDRScope')}
        on={p.extendedDynamicRange}
        disabled={p.scanFilm || positive || mono || p.digitalIntermediate}
        reason={t('reasonEDRDisabledInScanFilm')}
        onChange={(v) => setParams((q) => ({ ...q, extendedDynamicRange: v }))}
      />
    </Section>
  );
}

// --------------------------------------------------------------------- Crop

export function CropSection() {
  const g = useSession((s) => cropGeometry(s.sidecar));
  const held=useSession(s=>s.sidecar.params.filmEdge.active&&!s.sidecar.params.noFilm);
  const native = useSession((s) => s.nativeSize);
  const size = native ?? { width: 3000, height: 2000 };
  const out = native ? outputSize(g, native) : null;
  const portrait = aspectIsPortrait(g.aspect);
  return (
    <Section
      id="crop"
      title={t('sectionCrop')}
      onReset={() => setGeometry(() => ({ ...g, crop: { x: 0, y: 0, width: 1, height: 1 }, angle: 0, aspect: 'free', intendedSize: null, lockedRatio: null }))}
      resetHelp={t('helpResetCrop')}
      menu={[
        { label: t('helpCropWholeFrame'), onSelect: () => setGeometry((q) => ({ ...q, crop: { x: 0, y: 0, width: 1, height: 1 }, intendedSize: null })) },
        { label: t('helpStraightenZero'), onSelect: () => setGeometry((q) => straightened(q, 0, size)) },
      ]}
    >
      <div className="row">
        <span className="row-label">{t('cropAspect')}</span>
        {held?<span>{tz("Set by film edge","由片边设定")}</span>:<><PillMenu<CropAspect>
          fill
          value={aspectCanonical(g.aspect)}
          options={CROP_ASPECT_PICKER.map((a) => ({ value: a, label: a === 'free' ? t('cropAspectFree') : a === 'original' ? t('cropAspectOriginal') : aspectLabel(a) }))}
          onChange={(a) => setGeometry((q) => withAspect(q, portrait && aspectHasOrientation(a) ? aspectTransposed(a) : a, size))}
          testId="crop-aspect"
        />
        <Checkbox
          on={portrait}
          disabled={!aspectHasOrientation(g.aspect)}
          label={tz('Portrait', '竖向')}
          onChange={() => setGeometry((q) => withAspect(q, aspectTransposed(q.aspect), size))}
        />
      </>} </div>
      <ScrubSlider
        label={t('cropStraighten')}
        sublabel={t('cropStraightenUnit')}
        value={g.angle}
        range={[-45, 45]}
        snap={0.5}
        format={(v) => signed(1)(v) + '°'}
        onChange={(v) => setGeometry((q) => straightened(q, v, size), { coalesce: true })}
        testId="straighten"
      />
      <div className="row">
        <span className="row-label">{t('cropRotate')}</span>
        <button className="icon-btn" title={tz('Rotate Left (Ctrl+Alt+[)', '向左旋转（Ctrl+Alt+[）')} onClick={() => setGeometry((q) => turned(q, -1))}>
          <RotateLeft />
        </button>
        <button className="icon-btn" title={tz('Rotate Right (Ctrl+Alt+])', '向右旋转（Ctrl+Alt+]）')} onClick={() => setGeometry((q) => turned(q, 1))} data-testid="rotate-right">
          <RotateRight />
        </button>
        <button className="icon-btn" title={tz('Flip Horizontally', '水平翻转')} onClick={() => setGeometry((q) => ({ ...q, flipH: !q.flipH }))}>
          <FlipH />
        </button>
        <button className="icon-btn" title={tz('Flip Vertically', '垂直翻转')} onClick={() => setGeometry((q) => ({ ...q, flipV: !q.flipV }))}>
          <FlipV />
        </button>
      </div>
      {out && (
        <div className="caption num" data-testid="crop-size">
          {out.width} × {out.height} · {((out.width * out.height) / 1e6).toFixed(1)} MP
        </div>
      )}
    </Section>
  );
}

// ----------------------------------------------------------------- Enlarger

import {trimEdit,type trimOf} from '@shared/pairPrint';
export function EnlargerSection() {
  const whole=useSession(s=>s.sidecar.params),key=useSession(s=>s.hole);
  const p={...whole,...(key?whole.pair?.[key]?.trim:undefined)};
  const change=(f:(q:ReturnType<typeof trimOf>)=>ReturnType<typeof trimOf>)=>setParams(q=>trimEdit(q,key,f));
  return (
    <Section
      id="enlarger" resetEnabled={!!(p.printBrightnessStops||p.yFilterShift||p.mFilterShift||p.preflashExposure)}
      title={t('sectionEnlarger')}
      onReset={() => change((q) => ({ ...q, printBrightnessStops: 0, yFilterShift: 0, mFilterShift: 0, preflashExposure: 0 }))}
      resetHelp={t('helpResetEnlarger')}
    >
      <ScrubSlider
        label={tz('Brightness', '亮度')}
        sublabel={tz('stops', '档')}
        value={p.printBrightnessStops}
        range={[-3, 3]}
        snap={0.25}
        format={signed(2)}
        onChange={(v) => change((q) => ({ ...q, printBrightnessStops: v }))}
        testId="enlarger-brightness"
      />
      <ScrubSlider
        label={tz('Yellow', '黄')}
        sublabel={tz('→ blue', '→ 蓝')}
        value={p.yFilterShift}
        range={[-1, 1]}
        snap={0.05}
        format={signed(2)}
        gradient="linear-gradient(90deg,#b8a860,#8a8a8a,#6f7fb0)"
        onChange={(v) => change((q) => ({ ...q, yFilterShift: v }))}
      />
      <ScrubSlider
        label={tz('Magenta', '品红')}
        sublabel={tz('→ green', '→ 绿')}
        value={p.mFilterShift}
        range={[-1, 1]}
        snap={0.05}
        format={signed(2)}
        gradient="linear-gradient(90deg,#b07cae,#8a8a8a,#7ca87c)"
        onChange={(v) => change((q) => ({ ...q, mFilterShift: v }))}
      />
      <ScrubSlider
        label={t('enlargerPreflash')}
        sublabel="×100"
        value={p.preflashExposure * 100}
        range={[0, 3]}
        snap={0.25}
        disabled={!p.printEffects}
        reason={t('reasonPrintEffectsOff')}
        onChange={(v) => change((q) => ({ ...q, preflashExposure: clamp(v / 100, 0, 0.03) }))}
      />
    </Section>
  );
}

void sessionStore;
