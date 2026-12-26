// RightRail.tsx — "Parameters" (`Panels/RightPanel.swift`):
//   Pre-Dev:  Latitude · Input / Camera · Film Format · Scene Placement
//   Post-Dev: White Balance · Exposure · Curve · Color Balance (Layer 2)

import { useEffect, useRef, useState } from 'react';
import { Checkbox, NumberField, PillMenu, ScrubSlider, Section, ToggleRow, signed } from '../controls/controls';
import { t, tz } from '../i18n';
import {inputLimits} from '@shared/input';
import { balanceInput,currentGrade,sessionStore, startPick,previewLatitude,finishLatitude,hostRedecodes, setAdjustments, setDecode, setFilmFrame, setFilmSide, setParams, setSideLengthMM, useSession } from '../state/session';
import { settingsStore, useSettings } from '../state/settings';
import {
  type AEMethod,
  EFFECTS_DEFAULT,
  SCENE_LATITUDE_DEFAULT,
  EFFECT_RANGES,
  FILM_FRAMES,
  FILM_FRAME_CUSTOM,
  SIDE_UNIT_DECIMALS,
  SIDE_UNIT_PER_MM,
  type SideUnit,
  aeMethodOf,
  applyAEMethod,
} from '@shared/params';
import { ADJUSTMENTS_DEFAULT, bands, rgb, CURVES_IDENTITY, type ColorZone, type CurveChannel, CURVE_CHANNELS, } from '@shared/adjustments';
import {
  type AsShot,
  TEMPERATURE_RANGE,
  TINT_RANGE,
  WB_MODES,
  applyBoxes,
  boxesOf,
  isRawPath,
  modeOf,
  shownDecode,
  withPreset,
  withTemperature,
  withTint,
} from '@shared/whiteBalance';
import { CurveEditor } from './CurveEditor';
import { unsupportedReason } from './gate';
import { host, HostCallError } from '../host/client';

interface LatitudeReply {
  medium: { shadow_ev: number; highlight_ev: number; latitude_stops: number; y_white?: number; ramp_ev?: number[]; ramp_y?: number[] };
  scene: { histogram: { lo_ev: number; hi_ev: number; fractions: number[]; placed_fractions?: number[] } };
}

function meteringOptions(ae: AEMethod) {
  const options: { value: AEMethod; label: string }[] = [
    { value: 'custom', label: t('meteringCustom') },
    { value:'adaptive',label:tz('Adaptive','自适应') },
    { value: 'balanced', label: t('meteringBalanced') },
    { value: 'center', label: t('meteringCenter') },
    { value: 'protect_highlights', label: t('meteringProtectHighlights') },
    { value: 'protect_shadows', label: t('meteringProtectShadows') },
  ];
  if (ae === 'legacy') options.push({ value: 'legacy', label: t('meteringCenterWeightedLegacy') });
  return options;
}

export function LatitudeSection({floating=false,embedded=false}:{floating?:boolean;embedded?:boolean}={}) {
  const sid = useSession((s) => s.engineSession);
  const badge = useSession((s) => s.badge);
  const film = useSession((s) => s.sidecar.params.filmStock);
  const paper = useSession((s) => s.sidecar.params.printStock);
  const catalog = useSession((s) => s.catalog);
  const [measurement, setMeasurement] = useState<{sid:string; film:string; paper:string; ev:number; reply:LatitudeReply} | null>(null);
  const reply = measurement?.sid === sid && measurement?.film === film && measurement?.paper === paper ? measurement : null;
  const [why, setWhy] = useState<string | null>(null);
  useEffect(() => {
    if (!sid || badge !== 'full') return;
    let live = true;
    const t0 = setTimeout(() => {
      const ev = sessionStore.getState().sidecar.params.exposureCompensationEV;
      host()
        .sceneLatitude(sid, {})
        .then((r) => {
          if (live) {
            setMeasurement({sid, film, paper, ev, reply:r as unknown as LatitudeReply});
            setWhy(null);
          }
        })
        .catch((e) => {
          if (!live) return;
          setMeasurement(null);
          setWhy(e instanceof HostCallError && (e.code === 'unsupported' || e.code === 'bad_request') ? unsupportedReason('scene_latitude_mapping', false) : String((e as Error).message));
        });
    }, 250);
    return () => {
      live = false;
      clearTimeout(t0);
    };
  }, [sid, badge, film, paper]);
  if(floating||embedded) return <div className="section-body" data-measurement={why?'failed':reply?'ready':'waiting'}>
    {why ? <span className="caption">{why}</span> : <LatitudePlot slider={!embedded} key={sid} reply={reply?.reply ?? null} measuredEV={reply?.ev ?? 0}/>}
  </div>;
  const name = (id: string) => catalog.stock(id)?.name.replace(/^(Kodak|Fujifilm) (Professional )?/, '') ?? id;
  return (
    <Section id="latitude" title={t('sectionLatitude')} trailing={`${name(film)} · ${name(paper)}`} unsupported={why}>
      <LatitudePlot key={sid} reply={reply?.reply ?? null} measuredEV={reply?.ev ?? 0} />
    </Section>
  );
}

function LatitudePlot({ reply, measuredEV, slider=true }: { slider?:boolean;reply: LatitudeReply | null; measuredEV: number }) {
  const drag = useRef<{start:number; ev:number; sid:string; pointer:number} | null>(null);
  const [draft, setDraft] = useState<number | null>(null);
  const ev = useSession(s => s.sidecar.params.exposureCompensationEV);
  const ae = useSession(s => aeMethodOf(s.sidecar.params));
  const enabled = useSession(s => !s.sidecar.params.noFilm && !s.sidecar.params.pair &&
    !s.batchExporting && !s.exportOpen && !s.settingsOpen && !s.aboutOpen && s.tool !== 'crop');
  const finish = (commit:boolean) => {
    const current = drag.current;
    if (!current) return;
    drag.current = null;
    setDraft(null);
    finishLatitude(current.sid, commit);
  };
  useEffect(() => {
    const cancel = () => finish(false);
    const escape = (e:KeyboardEvent) => {
      if (e.key !== 'Escape' || !drag.current) return;
      e.stopPropagation();
      cancel();
    };
    window.addEventListener('keydown',escape,true);
    window.addEventListener('blur',cancel);
    return () => {
      window.removeEventListener('keydown',escape,true);
      window.removeEventListener('blur',cancel);
      cancel();
    };
  }, []);
  useEffect(() => { if (!enabled || !reply) finish(false); }, [enabled,reply]);
  const W = 240, H = 60;
  if (!reply) return <svg className="plot" viewBox={`0 0 ${W} 70`} height={70} />;
  const value = draft ?? ev;
  const meter = value < 0 ? 'protect_highlights' : value > 0 ? 'protect_shadows' : ae;
  const shift = enabled ? value - measuredEV : 0;
  const m = reply.medium, h = reply.scene.histogram;
  const low = m.shadow_ev - shift, high = m.highlight_ev - shift;
  const f = h.placed_fractions ?? h.fractions;
  const bin = (h.hi_ev - h.lo_ev) / Math.max(1,f.length);
  const x = (v:number) => (v + 8) * W / 16;
  const centre = (i:number) => h.lo_ev + (i + .5) * bin;
  const peak = Math.max(1e-9,...f.filter((_,i) => Math.abs(centre(i)) <= 8));
  let below = 0, above = 0, total = 0, under = 0, over = 0;
  f.forEach((v,i) => {
    const c = centre(i);
    total += v;
    if (c < low) below += v;
    if (c > high) above += v;
    if (c < -8) under += v;
    if (c > 8) over += v;
  });
  const pct = (v:number) => ((v / (total || 1)) * 100).toFixed(1) + ' %';
  // The band is the derivative of print lightness, as in LatitudeReadout.
  const stops = m.ramp_ev ?? [];
  const light = (m.ramp_y ?? []).map(y => {
    const r = y / Math.max(m.y_white ?? 1,1e-9);
    return r > .008856 ? 116 * Math.cbrt(r) - 16 : 903.3 * r;
  });
  const slopes = stops.slice(1, light.length).map((end,i) => {
    const span = end - stops[i]!;
    return span > 0 ? Math.max(0,(light[i+1]! - light[i]!) / span) : 0;
  });
  const maxSlope = Math.max(1e-9,...slopes);
  return (
    <>
      <svg className="plot" viewBox={`0 0 ${W} 70`} preserveAspectRatio="none" height={70}
        data-testid="latitude-plot" data-ev={value} style={{touchAction:'none'}}
        onPointerDown={e => {
          const sid = sessionStore.getState().engineSession;
          const r = e.currentTarget.getBoundingClientRect();
          const stop = (e.clientX-r.left)*16/r.width-8;
          if (drag.current || !enabled || !sid || e.button !== 0 || stop < low || stop > high) return;
          e.currentTarget.setPointerCapture(e.pointerId);
          drag.current = {start:e.clientX,ev,sid,pointer:e.pointerId};
        }}
        onPointerMove={e => {
          const d = drag.current;
          if (!d || d.pointer !== e.pointerId || !enabled) return;
          const delta = (e.clientX-d.start)*16/e.currentTarget.getBoundingClientRect().width;
          const v = Math.max(-4,Math.min(4,Math.round((d.ev-delta)*10)/10));
          setDraft(v);
          previewLatitude(d.sid,v);
        }}
        onPointerUp={e => { if (drag.current?.pointer === e.pointerId) finish(enabled); }}
        onPointerCancel={() => finish(false)} onLostPointerCapture={() => finish(false)}>
        {Array.from({length:15},(_,i) => <line key={i} x1={x(i-7)} x2={x(i-7)} y2={H}
          stroke="currentColor" opacity={i === 7 ? .45 : .14} strokeWidth={.6}/>)}
        {f.map((v,i) => {
          const c = centre(i);
          if (Math.abs(c)>8) return null;
          const height = Math.sqrt(Math.max(0,v)/peak)*(H-4);
          return <rect key={i} x={x(c-bin/2)} y={H-height} width={bin*W/16} height={height}
            fill={c < low || c > high ? 'var(--latitude-beyond)' : 'var(--latitude-inside)'}/>;
        })}
        {slopes.map((v,i) => <rect key={i} x={x(stops[i]!-shift)} y={63} height={6}
          width={Math.max(0,stops[i+1]!-stops[i]!)*W/16} opacity={.9*v/maxSlope} fill="currentColor"/>)}
        {[low,high].map((boundary,i) => Math.abs(boundary)<7.8 &&
          <text key={i} x={x(boundary)+(i ? -3 : 3)} y={10} fontSize={9}
            textAnchor={i ? 'end' : 'start'} fill="currentColor">{signed(1)(boundary)}</text>)}
        {under>.0005 && <path d="M2 3h5l-5 5Z" fill="var(--accent)"/>}
        {over>.0005 && <path d="M238 3h-5l5 5Z" fill="var(--accent)"/>}
        {[low,high].map((boundary,i) => <line key={i} x1={x(boundary)} x2={x(boundary)}
          y2={70} stroke="var(--accent)" strokeDasharray="3 2"/>)}
        {enabled && <rect x={x(low)} width={Math.max(0,x(high)-x(low))} height={70}
          fill="currentColor" fillOpacity={.06} cursor="ew-resize">
          <title>{tz('Drag between the dashed lines to adjust film exposure','拖动虚线之间的区域调整胶片曝光')}</title>
        </rect>}
      </svg>
      {enabled && slider && <ScrubSlider label={t('cameraFilmExposure')} fine testId="latitude-exposure"
        value={value} range={[-4,4]} snap={.1} format={signed(1)}
        sublabel={meteringOptions(ae).find(item => item.value === meter)?.label}
        onChange={v => setParams(p=>({...p,exposureCompensationEV:Math.round(v*10)/10}))}/>}
      <div className="caption num">
        {t('latitudeBelow')} {pct(below)} · {t('latitudeWithin')} {pct(total - below - above)} · {t('latitudeAbove')} {pct(above)} · {reply.medium.latitude_stops.toFixed(2)} {t('latitudeHeld')}
      </div>
    </>
  );
}

// -------------------------------------------------------------------- Camera

function InputControls(){
 const params=useSession(s=>s.sidecar.params);
 const key=params.simulateCapture?'inputBalance':'manualInput';
 const input=useSession(s=>s.sidecar.decode[key]);
 const labels={exposure:tz('Exposure (EV)','曝光 (EV)'),brightness:tz('Brightness','亮度'),contrast:tz('Contrast','对比度'),highlights:tz('Highlights','高光'),shadows:tz('Shadows','阴影'),warmth:tz('Warmth','冷暖'),tint:tz('Tint','色调'),saturation:tz('Saturation','饱和度')};
 if(params.pair)return null;
 return <>
  <div className="row"><button className="btn" onClick={()=>void balanceInput()}>{tz('Auto WB','自动白平衡')}</button>
  <button className="btn" disabled={params.filmEdge.active} onClick={()=>startPick('input')}>{tz('Sample neutral','吸管')}</button></div>
  {(['exposure','contrast','brightness','highlights','shadows','warmth','tint','saturation'] as const).filter(k=>!params.simulateCapture||k==='warmth'||k==='tint').map(k=>
  <ScrubSlider key={k} testId={'input-'+k} label={labels[k]} value={input?.[k]??0} range={[-inputLimits[k],inputLimits[k]]}
    gradient={k==='warmth'?'linear-gradient(90deg,#549cdc,#f7be64)':k==='tint'?'linear-gradient(90deg,#67be67,#ef6aa3)':undefined}
    fine={k==='exposure'} snap={k==='exposure'?.1:1} format={signed(k==='exposure'?2:0)} onChange={v=>setDecode(d=>({...d,[key]:{...d[key],[k]:v}}))}/>)}
 </>;
}
export function CameraSection() {
  const p = useSession((s) => s.sidecar.params);
  const raw=useSession(s=>s.frameKind==='raw');
  const ae = aeMethodOf(p);
  const supported = useSession(s => s.frameKind==='raw' && !!s.metadata?.lens_supported && !s.sidecar.params.pair);
  const correction = useSession(s=>s.sidecar.decode.lensCorrection);
  const lensReason = tz('Requires a RAW file with a matching lens profile','需要有匹配镜头配置的 RAW 单张照片');
  const wb = useWhiteBalance();
  const options = meteringOptions(ae);
  const asShot = !p.autoExposure && p.exposureCompensationEV === 0;
  return (
    <Section
      id="camera"
      title={p.simulateCapture?tz('Input & Latitude','输入与宽容度'):tz('Manual input','手动调整输入')}
      onReset={p.simulateCapture ? () => setParams((q) => ({ ...q, exposureCompensationEV: 0 })) : ()=>setDecode(d=>({...d,manualInput:{}}))}
      resetHelp={p.simulateCapture?t('helpResetFilmExposure'):tz('Reset manual input','重置手动调整输入')}
      menu={p.simulateCapture ? [
        { label: t('helpResetFilmExposure'), onSelect: () => setParams((q) => ({ ...q, exposureCompensationEV: 0 })) },
        // The presets keep their English names, as on the Mac.
        {label:t('helpPickNeutral'),disabled:!!wb.reason||p.filmEdge.active,onSelect:()=>startPick('neutral')},
        ...WB_MODES.filter((m) => m !== 'Custom').map((m) => ({
          label: `${t('helpWhiteBalancePreset')}: ${m}`,
          checked: wb.mode === m,
          disabled: !!wb.reason,
          onSelect: () => setDecode((d) => withPreset(d, wb.asShot, m)),
        })),
      ] : undefined}
    >
      {p.simulateCapture&&<>
      <LatitudeSection embedded/>
      <PillMenu label={t('cameraMetering')} value={ae} options={options} fill onChange={(v) => setParams((q) => applyAEMethod(q, v))} testId="metering" />
      <ScrubSlider
        label={t('cameraFilmExposure')}
        sublabel={
          <span style={{ display: 'inline-flex', gap: 4, alignItems: 'center' }}>
            {t('cameraFilmExposureAsShot')}
            <Checkbox on={asShot} label={t('cameraFilmExposureAsShot')} onChange={() => setParams((q) => ({ ...applyAEMethod(q, 'custom'), exposureCompensationEV: 0 }))} />
          </span>
        }
        value={p.exposureCompensationEV}
        range={[-4, 4]}
        snap={1 / 3}
        format={signed(1)}
        onChange={(v) => setParams((q) => ({ ...q, exposureCompensationEV: v }))}
        fine testId="film-exposure"
      />
      </>}
      <InputControls/>
      {p.simulateCapture&&raw&&<>
      {!wb.reason&&<div className="row" data-testid="raw-decoder">
        <span className="row-label">{tz('RAW decoder','RAW 解码')}</span>
        <span className="caption">{tz('LibRaw · Linear 16-bit','LibRaw · 16 位线性')}</span>
      </div>}
      <ScrubSlider
        label={t('cameraTemperature')}
        sublabel={<AsShotLine on={wb.boxes.temp} enabled={!!wb.asShot && !wb.reason} onChange={(v) => setDecode((d) => applyBoxes(d, wb.asShot, { temp: v }))} />}
        value={wb.shown.temperature}
        range={TEMPERATURE_RANGE}
        zero={wb.asShot?.temperature ?? 5500}
        snap={100}
        format={(v) => v.toFixed(0)}
        onChange={(v) => setDecode((d) => withTemperature(d, wb.asShot, v))}
        disabled={!!wb.reason}
        reason={wb.reason ?? undefined}
        gradient="linear-gradient(90deg,#005982,#8FA83C,#FFF100)"
        testId="wb-temperature"
      />
      <ScrubSlider
        label={t('cameraTint')}
        sublabel={<AsShotLine on={wb.boxes.tint} enabled={!!wb.asShot && !wb.reason} onChange={(v) => setDecode((d) => applyBoxes(d, wb.asShot, { tint: v }))} />}
        value={wb.shown.tint}
        range={TINT_RANGE}
        zero={wb.asShot?.tint ?? 0}
        snap={5}
        format={signed(1)}
        onChange={(v) => setDecode((d) => withTint(d, wb.asShot, v))}
        disabled={!!wb.reason}
        reason={wb.reason ?? undefined}
        gradient="linear-gradient(90deg,#00A93A,#8AA45E,#E4007F)"
        testId="wb-tint"
      />
      </>}
      <ToggleRow label={t('cameraLensCorrection')} testId="lens-correction" on={supported && correction} onChange={lensCorrection=>setDecode(d=>({...d,lensCorrection}))} disabled={!supported} reason={lensReason} />
    </Section>
  );
}

/** "As Shot ☐" — the second line under Temperature and Tint (`AsShotLine`). */
function AsShotLine({ on, enabled, onChange }: { on: boolean; enabled: boolean; onChange: (v: boolean) => void }) {
  return (
    <span style={{ display: 'inline-flex', gap: 4, alignItems: 'center' }}>
      {t('cameraFilmExposureAsShot')}
      <Checkbox on={on} label={t('cameraFilmExposureAsShot')} disabled={!enabled} onChange={onChange} />
    </span>
  );
}

/**
 * The decode white balance as the rows read it (`WhiteBalanceRows.swift`):
 * RAW only, and only on a host that can re-decode (R2's `redecode`).
 */
function useWhiteBalance() {
  const decode = useSession((s) => s.sidecar.decode);
  const shot = useSession((s) => s.metadata?.as_shot);
  const selection = useSession((s) => s.selection);
  const kind = useSession((s) => s.frameKind);
  const methods = useSession((s) => s.hello?.methods);
  const asShot: AsShot | null = shot ? { temperature: shot.temperature_k, tint: shot.tint } : null;
  const isRaw = kind ? kind === 'raw' : !!selection && isRawPath(selection);
  let reason: string | null = null;
  if (selection && !isRaw) reason = t('reasonDecodeWBDisabled');
  else if (!hostRedecodes(methods))
    reason = tz('This engine host cannot change white balance at decode (it has no `redecode`).', '此引擎进程不能在解码时更改白平衡（没有 `redecode`）。');
  return { mode: modeOf(decode), shown: shownDecode(decode, asShot), boxes: boxesOf(decode, asShot), asShot, reason };
}

// --------------------------------------------------------------- Film Format

export function FilmFormatSection() {
  const p = useSession((s) => s.sidecar.params);
  const unit = useSettings((s) => s.sideUnit);
  const held=p.filmEdge.active&&!p.noFilm;
  const isCustom = p.filmFrame === FILM_FRAME_CUSTOM.id;
  return (
    <Section
      id="filmFormat"
      title={t('filmFormat')}
      onReset={() => {
        if(!held){setFilmFrame('135');setFilmSide('short')}
        setParams(q=>({...q,grainActive:true,glareActive:true,halationActive:true,effects:EFFECTS_DEFAULT,headroom:4}));

      }}
      resetHelp={t('helpResetFilmFormat')}
      menu={[
        {label:t('helpAllEffectsOn'),onSelect:()=>setParams(q=>({...q,grainActive:true,halationActive:true,glareActive:true}))},
        {label:t('helpAllEffectsOff'),onSelect:()=>setParams(q=>({...q,grainActive:false,halationActive:false,glareActive:false}))},
        {label:t('helpResetEffectStrengths'),onSelect:()=>setParams(q=>({...q,effects:EFFECTS_DEFAULT,headroom:4}))}
      ]}
    >
      {held?<div className="caption">{tz('Set by film edge','由片边设定')} · {p.filmEdge.format}</div>:<PillMenu
        label={t('filmFormatSize')}
        value={p.filmFrame}
        options={FILM_FRAMES.map((f) => ({ value: f.id, label: f.id, badge: f.isCine ? 'CINE' : undefined }))}
        onChange={(v) => setFilmFrame(v)}
        testId="film-format-size"
      />}
      <PillMenu
        disabled={held} label={t('filmFormatSide')}
        value={p.filmSide}
        options={[
          { value: 'short', label: t('filmFormatShort') },
          { value: 'long', label: t('filmFormatLong') },
        ]}
        onChange={(v) => setFilmSide(v)}
      />
      <div className="row" title={isCustom ? undefined : t('reasonNonCustomSideLength')}>
        <span className="row-label">{t('filmFormatSideLength')}</span>
        <NumberField
          disabled={held||!isCustom} value={p.sideLengthMM / SIDE_UNIT_PER_MM[unit]}
          decimals={SIDE_UNIT_DECIMALS[unit]}
          label={t('filmFormatSideLength')}
          onCommit={(v) => setSideLengthMM(v * SIDE_UNIT_PER_MM[unit])}
        />
        <PillMenu<SideUnit>
          value={unit}
          options={[
            { value: 'mm', label: 'mm' },
            { value: 'cm', label: 'cm' },
            { value: 'inch', label: 'inch' },
          ]}
          onChange={(v) => settingsStore.getState().set('sideUnit', v)}
        />
      </div>
      <Optics/>
    </Section>
  );
}

function Optics() {
  const p = useSession(s => s.sidecar.params);
  const decouple = useSettings(s => s.decoupleEffects);
  const e = p.effects;
  const setE = (patch: Partial<typeof e>) => setParams((q) => ({ ...q, effects: { ...q.effects, ...patch } }));
  const strength = (label: string, key: 'grain' | 'halation' | 'scatter' | 'couplers' | 'glare', enabled: boolean) => (
    <ScrubSlider label={label} value={e[key]} range={[...EFFECT_RANGES[key]] as [number, number]} zero={1} snap={0.25} format={(v) => v.toFixed(2)} disabled={!enabled} reason={t('reasonEffectOff')} onChange={(v) => setE({ [key]: v })} />
  );
  return <>
      <ToggleRow label={t('filmHalation')} on={p.halationActive} onChange={(v) => setParams((q) => ({ ...q, halationActive: v }))} />
      <ToggleRow label={t('filmAntihalationLayer')} on={p.filmStock!=='cinestill_800t'&&!e.antihalationRemoved} disabled={!p.halationActive||p.filmStock==='cinestill_800t'} reason={t('reasonEffectOff')} onChange={(v) => setE({ antihalationRemoved: !v })} />
      {(p.filmStock === 'cinestill_800t' || p.effects.antihalationRemoved) &&
        <ScrubSlider label={tz('Halation headroom','光晕高光余量')} sublabel="EV" value={p.headroom} range={[0,8]} zero={4} snap={.5} onChange={v => setParams(q => ({ ...q, headroom: v }))} />}
      {decouple && (
        <>
          {strength(t('filmHalationStrength'), 'halation', p.halationActive)}
          {strength(t('filmScatterStrength'), 'scatter', p.halationActive)}
          <ScrubSlider label={t('filmHighlightBoost')} value={e.highlightBoost} range={[0, 8]} snap={0.5} format={(v) => v.toFixed(1)} disabled={!p.halationActive} onChange={(v) => setE({ highlightBoost: v })} />
          <ToggleRow label={t('filmCouplers')} on={e.couplersActive} onChange={(v) => setE({ couplersActive: v })} />
          {strength(t('filmCouplersStrength'), 'couplers', e.couplersActive)}
        </>
      )}
      <ToggleRow label={t('filmGlare')} on={p.glareActive} disabled={!p.printEffects} reason={t('reasonPrintEffectsOff')} onChange={(v) => setParams((q) => ({ ...q, glareActive: v }))} />
      {decouple && strength(t('filmGlareStrength'), 'glare', p.glareActive && p.printEffects)}
  </>;
}

export function GrainSection() {
  const p = useSession(s => s.sidecar.params);
  const mono=useSession(s=>!!s.catalog.stock(p.filmStock)?.monochrome);
  const e=p.effects;
  const toggle=(v:boolean)=>setParams(q=>({...q,grainActive:v}));
  const setE=(patch:Partial<typeof e>)=>setParams(q=>({...q,effects:{...q.effects,...patch}}));
  const {grain,grainLayered,grainParticleAreaUM2,grainBlur}=EFFECTS_DEFAULT;
  return <Section id="grain" title={t('filmGrain')} resetHelp={t('helpReset')}
    onReset={()=>setParams(q=>({...q,grainActive:true,effects:{...q.effects,grain,grainLayered,grainParticleAreaUM2,grainBlur}}))}
    trailing={<Checkbox label={t('filmGrain')} on={p.grainActive} onChange={toggle}/>}
    menu={[{label:t('helpSubLayerGrain'),checked:!mono&&e.grainLayered,disabled:mono||!p.grainActive,onSelect:()=>setE({grainLayered:!e.grainLayered})}]}>
    {(['grain','grainParticleAreaUM2','grainBlur'] as const).map(key=>
      <ScrubSlider key={key} label={key==='grain'?t('filmGrainStrength'):key==='grainBlur'?t('grainSoftness'):t('grainParticleArea')}
        value={e[key]} range={[key==='grainParticleAreaUM2'?0.01:0,2]} zero={EFFECTS_DEFAULT[key]}
        snap={key==='grain'?0.25:0.05} format={v=>v.toFixed(2)} disabled={!p.grainActive}
        reason={t('reasonEffectOff')} testId={key} onChange={v=>setE({[key]:v})}/>)}
  </Section>;
}

// ----------------------------------------------------------- Scene Placement

export function ScenePlacementSection() {
  const p = useSession(s => s.sidecar.params);
  const key = p.placementIsRight ? 'sceneLatitudeOther' : 'sceneLatitude';
  const update = (field: 'highlightPullBack' | 'shadowPullBack', value: number) =>
    setParams(q => ({ ...q, [key]: { ...q[key], [field]: value } }));
  const gate = useSession((s) => s.gate);
  const sl = p[key];
  const sid = useSession(s => s.engineSession);
  const [hint, setHint] = useState('');
  useEffect(() => setHint(''), [sid, p.filmStock, p.printStock]);
  const auto = async () => {
    if (!sid) return;
    try {
      const reply = await host().sceneLatitude(sid, {});
      if (sessionStore.getState().engineSession !== sid || sessionStore.getState().sidecar.params !== p) return;
      const suggestion = reply.suggested as { valid: boolean; highlight_pull_back: number; shadow_pull_back: number };
      if (!suggestion?.valid) {
        setHint(tz('No valid fit for this frame.', '此画面没有可用的自动拟合。'));
        return;
      }
      const { highlight_pull_back: high, shadow_pull_back: low } = suggestion;
      setHint(high || low ? '' : tz('Already within range.', '画面已在宽容度范围内。'));
      setParams(q => ({ ...q, [key]: { ...q[key], highlightPullBack: high, shadowPullBack: low } }));
    } catch (e) {
      if (sessionStore.getState().engineSession === sid) setHint(String(e));
    }
  };
  const reason = p.digitalIntermediate&&!p.scanFilm?t('reasonPlacementInDigitalIntermediate'):unsupportedReason('scene_latitude_mapping', gate.sceneLatitude);
  return (
    <Section id="scenePlacement" title={t('sectionScenePlacement')} unsupported={reason} onReset={() => setParams(q => ({ ...q, [key]: SCENE_LATITUDE_DEFAULT,  }))} resetHelp={t('helpResetPlacement')} resetEnabled={sl.active || !!sl.highlightPullBack || !!sl.shadowPullBack}>
      <div className="row">
        <button className="btn" disabled={!sid || !!reason} data-testid="scene-auto" onClick={() => void auto()}>{tz('Fit scene','自动适配')}</button>
        <button className="btn" data-testid="scene-reset" onClick={() => { setHint(''); setParams(q => ({ ...q, [key]: SCENE_LATITUDE_DEFAULT })); }}>{tz('Reset placement','重置高光与阴影')}</button>
      </div>
      {hint && <div className="caption">{hint}</div>}
      <ScrubSlider label={t('placementHighlight')} value={sl.highlightPullBack} range={[0, 8]} snap={0.25} onChange={v => update('highlightPullBack',v)} disabled={!!reason} reason={reason ?? undefined} />
      <ScrubSlider label={t('placementShadow')} value={sl.shadowPullBack} range={[0, 8]} snap={0.25} onChange={v => update('shadowPullBack',v)} disabled={!!reason} reason={reason ?? undefined} />
    </Section>
  );
}

// ---------------------------------------------------------------- Post-Dev

export function WhiteBalanceSection() {
  const a = useSession((s) => currentGrade(s));
  return (
    <Section id="wb2" title={t('sectionWhiteBalance')} trailing={t('statusRightRailWBScope')} onReset={() => setAdjustments((q) => ({ ...q, temperature: 0, tint: 0,shadowTemp:0,shadowTint:0,highlightTemp:0,highlightTint:0 }))} resetHelp={t('helpReset')}>
      <ScrubSlider label={tz('Temp.','色温偏移')} value={a.temperature} range={[-100, 100]} snap={5} format={signed(0)} gradient="linear-gradient(90deg,#5d7de8,#bbb,#e8c04e)" onChange={(v) => setAdjustments((q) => ({ ...q, temperature: v }))} />
      <ScrubSlider label={tz('Tint','色调偏移')} value={a.tint} range={[-100, 100]} snap={5} format={signed(0)} gradient="linear-gradient(90deg,#62c462,#bbb,#d05bd0)" onChange={(v) => setAdjustments((q) => ({ ...q, tint: v }))} />
      {(['shadowTemp','shadowTint','highlightTemp','highlightTint'] as const).map((k,i)=><ScrubSlider key={k} label={tz(['Shadow warmth','Shadow tint','Highlight warmth','Highlight tint'][i]!,['阴影冷暖','阴影色调','高光冷暖','高光色调'][i]!)} range={[-100,100]} value={a[k]} onChange={v=>setAdjustments(q=>({...q,[k]:v}))}/>)}
    </Section>
  );
}

export function ExposureSection() {
  const a = useSession((s) => currentGrade(s));
  const row = (label: string, key: 'exposure' | 'contrast' | 'brightness' | 'saturation' | 'vibrance' | 'clarity' | 'texture' | 'highlights' | 'shadows' | 'blackPoint' | 'whitePoint', range: [number, number], digits: number, snap: number) => (
    <ScrubSlider key={key} label={label} value={a[key]} range={range} snap={snap} format={signed(digits)} onChange={(v) => setAdjustments((q) => ({ ...q, [key]: v }))} testId={'adj-' + key} />
  );
  return (
    <Section
      id="exposure2"
      title={t('sectionExposure')}
      onReset={() => setAdjustments((q) => ({ ...q, exposure: 0, contrast: 0, brightness: 0, saturation: 0, vibrance:0,clarity:0,texture:0, highlights: 0, shadows: 0, blackPoint: 0, whitePoint: 0, vignette:{...q.vignette,amount:0} }))}
      resetHelp={t('helpReset')}
    >
      {row(t('clipExposure'), 'exposure', [-3, 3], 2, 0.25)}
      {row(t('exposureContrast'), 'contrast', [-50, 50], 0, 5)}
      {row(t('exposureBrightness'), 'brightness', [-50, 50], 0, 5)}
      {row(t('exposureSaturation'), 'saturation', [-100, 100], 0, 5)}
      {row(tz('Vibrance','自然饱和度'),'vibrance',[-100,100],0,5)}
      {row(tz('Clarity','清晰度'),'clarity',[-100,100],0,1)}
      {row(tz('Texture','纹理'),'texture',[-100,100],0,1)}
      {row(t('exposureHighlights'), 'highlights', [-100, 100], 0, 5)}
      {row(t('exposureShadows'), 'shadows', [-100, 100], 0, 5)}
      {row(t('exposureBlackPoint'), 'blackPoint', [0, 50], 0, 1)}
      {row(t('exposureWhitePoint'), 'whitePoint', [0, 50], 0, 1)}
      <ScrubSlider label={t('cameraVignetting')} value={a.vignette.amount} range={[-100, 100]} snap={5} format={signed(0)} onChange={(v) => setAdjustments((a) => ({ ...a, vignette: { ...a.vignette, amount: v } }))} />
    </Section>
  );
}

const CHANNEL_LABEL: Record<CurveChannel, () => string> = {
  rgb: () => 'RGB',
  luma: () => t('curveLuma'),
  red: () => t('curveRed'),
  green: () => t('curveGreen'),
  blue: () => t('curveBlue'),
};

export function CurveSection({scene=false}:{scene?:boolean}) {
  const [ch,setCh]=useState<CurveChannel>('rgb');
  function reset(all:boolean){
    if(scene)setParams(p=>({...p,sceneMid:.5,sceneCurve:all?CURVES_IDENTITY:{...p.sceneCurve,[ch]:CURVES_IDENTITY[ch]}}));
    else setAdjustments(q=>({...q,curves:all?CURVES_IDENTITY:{...q.curves,[ch]:CURVES_IDENTITY[ch]}}));
  }
  return (
    <Section id={scene?'sceneCurve':'curve'} title={scene?tz('Scene curve','场景曲线'):t('sectionCurve')}
      onReset={()=>reset(false)} resetHelp={t('helpReset')}
      menu={[{label:t('helpResetChannels'),onSelect:()=>reset(true)},...scene?[]:[{label:tz('Pick RGB point','从图像选取 RGB 曲线点'),onSelect:()=>{setCh('rgb');startPick('curve')}}]]}>
      <div className="channel-options">
        {CURVE_CHANNELS.map((c) => (
          <button key={c} className={'btn' + (c === ch ? ' primary' : '')} aria-pressed={c === ch} onClick={() => setCh(c)}>
            {CHANNEL_LABEL[c]()}
          </button>
        ))}
      </div>
      <CurveEditor channel={ch} scene={scene}/>
      {scene&&<div className="caption">{tz('Before film · middle gray ±8 stops','胶片前 · 以中灰为中心 ±8 档，包含曝光补偿')}</div>}
    </Section>
  );
}

const ZONES: { key: 'master' | 'shadows' | 'midtones' | 'highlights'; label: () => string }[] = [
  { key: 'master', label: () => tz('Master', '整体') },
  { key: 'shadows', label: () => t('exposureShadows') },
  { key: 'midtones', label: () => t('balanceMidtones') },
  { key: 'highlights', label: () => t('exposureHighlights') },
];

export function ColorBalanceSection() {
  const strength=useSession(s=>currentGrade(s).wheelStrength);
  const cb = useSession((s) => currentGrade(s).colorBalance);
  const [zone, setZone] = useState<(typeof ZONES)[number]['key']>('master');
  const z = cb[zone];
  const setZ = (patch: Partial<ColorZone>) => setAdjustments((q) => ({ ...q, colorBalance: { ...q.colorBalance, [zone]: { ...q.colorBalance[zone], ...patch } } }));
  return (
    <Section
      id="colorbalance"
      title={t('sectionColorBalance')}
      onReset={() => setAdjustments((q) => ({ ...q, wheelStrength:100,colorBalance: { master: zero, shadows: zero, midtones: zero, highlights: zero } }))}
      resetHelp={t('helpReset')}
    >
      <div className="channel-options">
        {ZONES.map((zz) => (
          <button key={zz.key} className={'btn' + (zz.key === zone ? ' primary' : '')} aria-pressed={zz.key === zone} onClick={() => setZone(zz.key)}>
            {zz.label()}
          </button>
        ))}
      </div>
      <ScrubSlider label={tz('Wheel strength','色轮强度')} value={strength} range={[0,100]} zero={100} onChange={wheelStrength=>setAdjustments(q=>({...q,wheelStrength}))}/>
      <HueWheel zone={z} onChange={setZ} />
      <ScrubSlider label={tz('Hue', '色相')} value={z.hue} range={[0, 360]} snap={15} format={(v) => v.toFixed(0) + '°'} gradient="linear-gradient(90deg,#e8524e,#e8c04e,#62c462,#4ec0e8,#5d7de8,#d05bd0,#e8524e)" onChange={(v) => setZ({ hue: v })} />
      <ScrubSlider label={t('exposureSaturation')} value={z.saturation} range={[0, 1]} snap={0.05} onChange={(v) => setZ({ saturation: v })} />
      <ScrubSlider label={tz('Luminance', '亮度')} value={z.luminance} range={[-1, 1]} snap={0.05} format={signed(2)} onChange={(v) => setZ({ luminance: v })} />
    </Section>
  );
}
const zero: ColorZone = { hue: 0, saturation: 0, luminance: 0 };

/** The two arcs share the disc centre. Capture preserves angle tracking outside the track. */
function HueWheel({ zone, onChange }: { zone: ColorZone; onChange: (z: Partial<ColorZone>) => void }) {
  const ref = useRef<SVGSVGElement>(null);
  const R = 46;
  const set = (e: React.PointerEvent) => {
    const r = ref.current!.getBoundingClientRect();
    const dx = e.clientX - (r.left + r.width / 2);
    const dy = e.clientY - (r.top + r.height / 2);
    const sat = Math.min(1, Math.hypot(dx, dy) * 132 / r.width / R);
    const hue = ((Math.atan2(-dy, dx) * 180) / Math.PI + 360) % 360;
    onChange({ hue, saturation: sat });
  };
  const a = (zone.hue * Math.PI) / 180;
  return (
    <div className="row" style={{ justifyContent: 'center' }}>
      <svg
        ref={ref}
        onDoubleClick={()=>onChange(zero)}
        width={132} height={132} viewBox="-66 -66 132 132"
        onPointerDown={(e) => {
          if(e.button!==0)return;
          (e.target as Element).setPointerCapture(e.pointerId);
          set(e);
        }}
        onPointerMove={(e) => e.buttons && set(e)}
        style={{ cursor: 'crosshair' }}
      >
        <defs>
          <radialGradient id="wheel-fade">
            <stop offset="0" stopColor="#2d2d2c" stopOpacity="1" />
            <stop offset="1" stopColor="#2d2d2c" stopOpacity="0" />
          </radialGradient>
        </defs>
        <circle r={R} fill="none" stroke="url(#hue)" />
        {Array.from({ length: 36 }, (_, i) => {
          const a0 = (i * 10 * Math.PI) / 180;
          const a1 = ((i + 1) * 10 * Math.PI) / 180;
          return <path key={i} d={`M0 0 L${R * Math.cos(a0)} ${-R * Math.sin(a0)} A${R} ${R} 0 0 0 ${R * Math.cos(a1)} ${-R * Math.sin(a1)} Z`} fill={`hsl(${i * 10 + 5} 55% 50%)`} />;
        })}
        <circle r={R} fill="url(#wheel-fade)" />
        {([-1,1] as const).map(side=>{
          const left=side===-1, field=left?'saturation':'luminance';
          const t=left?zone.saturation:(zone.luminance+1)/2;
          const point=(v:number,r=56)=>{
            const angle=(v-.5)*Math.PI*2/3;
            return [side*r*Math.cos(angle),-r*Math.sin(angle)].join(' ');
          };
          const edit=(e:React.PointerEvent)=>{
            const box=ref.current!.getBoundingClientRect();
            const a=Math.atan2(box.top+box.height/2-e.clientY,Math.max(0,side*(e.clientX-box.left-box.width/2)));
            const v=Math.min(1,Math.max(0,.5+1.5*a/Math.PI));
            onChange({[field]:left?v:2*v-1});
          };
          const path='M'+point(0)+' A56 56 0 0 '+(left?1:0)+' '+point(1);
          return <g key={field} fill="none" data-arc={field} style={{cursor:'ns-resize',touchAction:'none'}}
            onPointerDown={e=>{e.stopPropagation();if(!e.button){e.currentTarget.setPointerCapture(e.pointerId);edit(e)}}}
            onPointerMove={e=>{e.stopPropagation();if(e.currentTarget.hasPointerCapture(e.pointerId))edit(e)}}
            onDoubleClick={e=>{e.stopPropagation();onChange({[field]:0})}}>
            <path d={path} stroke="#555" strokeWidth="5" strokeLinecap="round"/>
            <path d={'M'+point(0)+' A56 56 0 0 '+(left?1:0)+' '+point(t)} stroke={left?'hsl('+zone.hue+' 70% 60%)':'#ddd'} strokeWidth="4"/>
            <path d={'M'+point(t,51)+' L'+point(t,61)} stroke="white" strokeWidth="2"/>
            <path d={path} stroke="transparent" strokeWidth="16"/>
          </g>
        })}
        <circle cx={zone.saturation * R * Math.cos(a)} cy={-zone.saturation * R * Math.sin(a)} r={4} fill="none" stroke="var(--knob)" strokeWidth={1.5} />
      </svg>
    </div>
  );
}

const colours=['#fa5755','#ff9932','#fdd344','#3ec963','#34d0d9','#458bff','#ae69ef','#ed539d'];
const names=['红','橙','黄','绿','青','蓝','紫','洋红'];
export function HSLSection(){
  const [band,select]=useState<typeof bands[number]>('red');
  const point=useSession(s=>currentGrade(s).pointColor);
  const pair=useSession(s=>!!s.sidecar.params.pair);
  const mask=useSession(s=>s.rangeOnly);
  useEffect(()=>()=>{sessionStore.setState({rangeOnly:false})},[]);
  const hsl=useSession(s=>currentGrade(s).hsl);
  return <Section id="hsl" title="HSL" resetHelp={t('helpReset')} onReset={()=>setAdjustments(a=>({...a,pointColor:null,hsl:ADJUSTMENTS_DEFAULT.hsl}))}>
    {!pair&&<><div className="row"><button className="btn" onClick={()=>startPick('point')}>{tz('Pick colour','选取颜色')}</button>
    {point&&<><button className="btn" aria-pressed={!!mask} onClick={()=>sessionStore.setState({rangeOnly:!mask})}>{tz('Range','显示范围')}</button>
    <button className="btn" onClick={()=>{setAdjustments(a=>({...a,pointColor:null}));sessionStore.setState({rangeOnly:false})}}>×</button></>}</div>
    {point&&(['dh','ds','dl','hue','saturation','lightness'] as const).map((k,i)=><ScrubSlider key={k}
      label={tz(['Hue width','Sat. width','Lightness width','Hue offset','Sat. offset','Lightness offset'][i]!,['色相范围','饱和度范围','明度范围','色相偏移','饱和度偏移','明度偏移'][i]!)}
      value={point[k]} range={i===0?[5,180]:i<3?[5,100]:i===3?[-30,30]:[-100,100]} onChange={v=>setAdjustments(a=>({...a,pointColor:{...point,[k]:v}}))}/>)}</>}
    <div className="band-row">{bands.map((key,i)=><button key={key} aria-label={tz(key,names[i]!)} title={tz(key,names[i]!)}
      data-testid={'hsl-'+key} aria-pressed={band===key} onClick={()=>select(key)}><span style={{background:colours[i]}}/></button>)}</div>
    {(['hue','saturation','lightness'] as const).map((field,i)=><ScrubSlider key={field}
      label={tz(['Hue','Saturation','Lightness'][i]!,['色相','饱和度','明度'][i]!)} testId={'band-'+field}
      range={i===0?[-30,30]:[-100,100]} snap={i===0?1:5} format={v=>signed(0)(v)+(i===0?'°':'')}
      value={hsl[band][field]} onChange={v=>setAdjustments(a=>({...a,hsl:{...a.hsl,[band]:{...a.hsl[band],[field]:v}}}))}/>)}
  </Section>;
}
export function MixerSection(){
  const [row,select]=useState<typeof rgb[number]>('red');
  const mixer=useSession(s=>currentGrade(s).channelMixer);
  const label=(k:typeof row)=>CHANNEL_LABEL[k]();
  return <Section id="channelMixer" title={tz('Channel Mixer','通道混合器')} resetHelp={t('helpReset')}
    onReset={()=>setAdjustments(a=>({...a,channelMixer:ADJUSTMENTS_DEFAULT.channelMixer}))}>
    <div className="row mix-output"><span>{tz('Output','输出')}</span>{rgb.map(k=><button key={k} className={'btn'+(row===k?' primary':'')} data-testid={'output-'+k} onClick={()=>select(k)}>{label(k)}</button>)}</div>
    {rgb.map(k=><ScrubSlider key={k} label={label(k)} value={mixer[row][k]} range={[-100,100]} snap={5} format={v=>signed(0)(v)+'%'} testId={'input-'+k}
      onChange={v=>setAdjustments(a=>({...a,channelMixer:{...a.channelMixer,[row]:{...a.channelMixer[row],[k]:v}}}))}/>)}
    <div className="caption">{tz('Offsets from the original channels. Zero keeps the original mix.','相对于原通道的百分比偏移。全部为零时保留原通道。')}</div>
  </Section>;
}
export function PerspectiveSection(){
  const decode=useSession(s=>s.sidecar.decode);
  const raw=useSession(s=>s.frameKind==='raw'&&!s.sidecar.params.filmEdge.pair);
  const angles=decode.perspective??{vertical:0,horizontal:0};
  const reason=tz('Single RAW files only, before film simulation.','仅单张 RAW，在胶片模拟前校正。');
  return <Section id="perspective" title={tz('Perspective','透视校正')} onReset={()=>setDecode(d=>({...d,perspective:{vertical:0,horizontal:0}}))}
    resetEnabled={raw} resetHelp={t('helpReset')}>
    {(['vertical','horizontal'] as const).map(k=><ScrubSlider key={k} label={k==='vertical'?tz('Vertical','垂直'):tz('Horizontal','水平')}
      disabled={!raw} reason={reason} testId={'tilt-'+k} value={angles[k]} range={[-30,30]} snap={1} format={v=>signed(1)(v)+'°'}
      onChange={v=>setDecode(d=>({...d,perspective:{...angles,[k]:v}}))}/>)}
    <div className="caption">{reason}</div>
  </Section>;
}
