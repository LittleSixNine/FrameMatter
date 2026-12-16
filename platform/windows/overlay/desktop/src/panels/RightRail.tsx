// RightRail.tsx — "Parameters" (`Panels/RightPanel.swift`):
//   Pre-Dev:  Latitude · Input / Camera · Film Format · Scene Placement
//   Post-Dev: White Balance · Exposure · Curve · Color Balance (Layer 2)

import { useEffect, useRef, useState } from 'react';
import { Checkbox, NumberField, PillMenu, ScrubSlider, Section, ToggleRow, signed } from '../controls/controls';
import { t, tz } from '../i18n';
import { currentGrade,sessionStore, startPick,beginGesture,hostRedecodes, setAdjustments, setDecode, setFilmFrame, setFilmSide, setParams, setSideLengthMM, useSession } from '../state/session';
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
  medium: { shadow_ev: number; highlight_ev: number; latitude_stops: number };
  scene: { histogram: { lo_ev: number; hi_ev: number; fractions: number[]; placed_fractions?: number[] } };
}

export function LatitudeSection() {
  const sid = useSession((s) => s.engineSession);
  const badge = useSession((s) => s.badge);
  const film = useSession((s) => s.sidecar.params.filmStock);
  const paper = useSession((s) => s.sidecar.params.printStock);
  const catalog = useSession((s) => s.catalog);
  const [reply, setReply] = useState<LatitudeReply | null>(null);
  const [why, setWhy] = useState<string | null>(null);
  useEffect(() => {
    if (!sid || badge !== 'full') return;
    let live = true;
    const t0 = setTimeout(() => {
      host()
        .sceneLatitude(sid, {})
        .then((r) => {
          if (live) {
            setReply(r as unknown as LatitudeReply);
            setWhy(null);
          }
        })
        .catch((e) => {
          if (!live) return;
          setReply(null);
          setWhy(e instanceof HostCallError && (e.code === 'unsupported' || e.code === 'bad_request') ? unsupportedReason('scene_latitude_mapping', false) : String((e as Error).message));
        });
    }, 250);
    return () => {
      live = false;
      clearTimeout(t0);
    };
  }, [sid, badge, film, paper]);
  const name = (id: string) => catalog.stock(id)?.name.replace(/^(Kodak|Fujifilm) (Professional )?/, '') ?? id;
  return (
    <Section id="latitude" title={t('sectionLatitude')} trailing={`${name(film)} · ${name(paper)}`} unsupported={why}>
      <LatitudePlot reply={reply} />
    </Section>
  );
}

function LatitudePlot({ reply }: { reply: LatitudeReply | null }) {
  const drag=useRef<{start:number;ev:number;sid:string|null}|null>(null);
  const W = 240;
  const H = 60;
  if (!reply) return <svg className="plot" viewBox={`0 0 ${W} ${H}`} height={H} />;
  const h = reply.scene.histogram;
  const f = h.placed_fractions ?? h.fractions;
  const peak = Math.max(...f, 1e-9);
  const x = (ev: number) => ((ev - h.lo_ev) / (h.hi_ev - h.lo_ev)) * W;
  const n = f.length;
  let below = 0;
  let above = 0;
  let total = 0;
  f.forEach((v, i) => {
    const c = h.lo_ev + ((i + 0.5) * (h.hi_ev - h.lo_ev)) / n;
    total += v;
    if (c < reply.medium.shadow_ev) below += v;
    else if (c > reply.medium.highlight_ev) above += v;
  });
  const pct = (v: number) => ((v / (total || 1)) * 100).toFixed(1) + ' %';
  return (
    <>
      <svg className="plot" viewBox={`0 0 ${W} ${H}`} height={H} data-testid="latitude-plot"
        style={{touchAction:'none',cursor:'ew-resize'}}
        onPointerDown={e=>{
          const state=sessionStore.getState();
          if(e.button!==0||!state.engineSession||state.batchExporting||state.sidecar.params.noFilm)return;
          e.currentTarget.setPointerCapture(e.pointerId);
          beginGesture();
          drag.current={start:e.clientX,ev:state.sidecar.params.exposureCompensationEV,sid:state.engineSession};
        }}
        onPointerMove={e=>{
          const d=drag.current;
          if(!d||sessionStore.getState().engineSession!==d.sid)return;
          const shift=(e.clientX-d.start)*(h.hi_ev-h.lo_ev)/e.currentTarget.getBoundingClientRect().width;
          const ev=Math.max(-4,Math.min(4,Math.round((d.ev-shift)*10)/10));
          setParams(p=>({...p,exposureCompensationEV:ev}));
        }} onLostPointerCapture={()=>{drag.current=null}}>
        <rect x={x(reply.medium.shadow_ev)} y={0} width={x(reply.medium.highlight_ev) - x(reply.medium.shadow_ev)} height={H} fill="var(--latitude-beyond)" />
        {f.map((v, i) => (
          <rect key={i} x={(i / n) * W} y={H - (v / peak) * (H - 4)} width={W / n} height={(v / peak) * (H - 4)} fill="var(--latitude-inside)" />
        ))}
        {[reply.medium.shadow_ev,reply.medium.highlight_ev].map(ev=><line key={ev} x1={x(ev)} x2={x(ev)} y1={0} y2={H} stroke="var(--accent)" strokeDasharray="3 2"/>)}
      </svg>
      <div className="caption num">
        {t('latitudeBelow')} {pct(below)} · {t('latitudeWithin')} {pct(total - below - above)} · {t('latitudeAbove')} {pct(above)} · {reply.medium.latitude_stops.toFixed(2)} {t('latitudeHeld')}
      </div>
    </>
  );
}

// -------------------------------------------------------------------- Camera

export function CameraSection() {
  const p = useSession((s) => s.sidecar.params);
  const vignette = useSession((s) => currentGrade(s).vignette.amount);
  const ae = aeMethodOf(p);
  const lensReason = tz(
    'Lens correction is not available on Linux and Windows: the RAW decoder carries no lens profiles.',
    'Linux 与 Windows 版不提供镜头校正：RAW 解码器不含镜头配置文件。',
  );
  const wb = useWhiteBalance();
  const options: { value: AEMethod; label: string }[] = [
    { value: 'custom', label: t('meteringCustom') },
    { value:'adaptive',label:tz('Adaptive','自适应') },
    { value: 'balanced', label: t('meteringBalanced') },
    { value: 'center', label: t('meteringCenter') },
    { value: 'protect_highlights', label: t('meteringProtectHighlights') },
    { value: 'protect_shadows', label: t('meteringProtectShadows') },
  ];
  if (ae === 'legacy') options.push({ value: 'legacy', label: t('meteringCenterWeightedLegacy') });
  const asShot = !p.autoExposure && p.exposureCompensationEV === 0;
  return (
    <Section
      id="camera"
      title={t('sectionCamera')}
      onReset={() => setParams((q) => ({ ...q, exposureCompensationEV: 0 }))}
      resetHelp={t('helpResetFilmExposure')}
      menu={[
        { label: t('helpResetFilmExposure'), onSelect: () => setParams((q) => ({ ...q, exposureCompensationEV: 0 })) },
        // The presets keep their English names, as on the Mac.
        {label:t('helpPickNeutral'),disabled:!!wb.reason||p.filmEdge.active,onSelect:()=>startPick('neutral')},
        ...WB_MODES.filter((m) => m !== 'Custom').map((m) => ({
          label: `${t('helpWhiteBalancePreset')}: ${m}`,
          checked: wb.mode === m,
          disabled: !!wb.reason,
          onSelect: () => setDecode((d) => withPreset(d, wb.asShot, m)),
        })),
      ]}
    >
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
        testId="film-exposure"
      />
      {!wb.reason&&<div className="row" title={tz('LibRaw has no Apple-specific shadow bias.','LibRaw 不使用 Apple 的阴影偏置，旧版阴影模式仅在 Mac 生效。')}>
        <span className="row-label">{tz('RAW Input','RAW 输入')}</span><span className="caption">{tz('Neutral shadows · LibRaw','中性阴影 · LibRaw')}</span>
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
      <ScrubSlider label={t('cameraVignetting')} value={vignette} range={[-100, 100]} snap={5} format={signed(0)} onChange={(v) => setAdjustments((a) => ({ ...a, vignette: { ...a.vignette, amount: v } }))} />
      <ToggleRow label={t('cameraLensCorrection')} on={false} onChange={() => {}} disabled reason={lensReason} />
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
    <Section id="wb2" title={t('sectionWhiteBalance')} trailing={t('statusRightRailWBScope')} onReset={() => setAdjustments((q) => ({ ...q, temperature: 0, tint: 0 }))} resetHelp={t('helpReset')}>
      <ScrubSlider label={tz('Temp.','色温偏移')} value={a.temperature} range={[-100, 100]} snap={5} format={signed(0)} gradient="linear-gradient(90deg,#5d7de8,#bbb,#e8c04e)" onChange={(v) => setAdjustments((q) => ({ ...q, temperature: v }))} />
      <ScrubSlider label={tz('Tint','色调偏移')} value={a.tint} range={[-100, 100]} snap={5} format={signed(0)} gradient="linear-gradient(90deg,#62c462,#bbb,#d05bd0)" onChange={(v) => setAdjustments((q) => ({ ...q, tint: v }))} />
    </Section>
  );
}

export function ExposureSection() {
  const a = useSession((s) => currentGrade(s));
  const row = (label: string, key: 'exposure' | 'contrast' | 'brightness' | 'saturation' | 'vibrance' | 'highlights' | 'shadows' | 'blackPoint' | 'whitePoint', range: [number, number], digits: number, snap: number) => (
    <ScrubSlider key={key} label={label} value={a[key]} range={range} snap={snap} format={signed(digits)} onChange={(v) => setAdjustments((q) => ({ ...q, [key]: v }))} testId={'adj-' + key} />
  );
  return (
    <Section
      id="exposure2"
      title={t('sectionExposure')}
      onReset={() => setAdjustments((q) => ({ ...q, exposure: 0, contrast: 0, brightness: 0, saturation: 0, vibrance:0, highlights: 0, shadows: 0, blackPoint: 0, whitePoint: 0 }))}
      resetHelp={t('helpReset')}
    >
      {row(t('clipExposure'), 'exposure', [-3, 3], 2, 0.25)}
      {row(t('exposureContrast'), 'contrast', [-50, 50], 0, 5)}
      {row(t('exposureBrightness'), 'brightness', [-50, 50], 0, 5)}
      {row(t('exposureSaturation'), 'saturation', [-100, 100], 0, 5)}
      {row(tz('Vibrance','自然饱和度'),'vibrance',[-100,100],0,5)}
      {row(t('exposureHighlights'), 'highlights', [-100, 100], 0, 5)}
      {row(t('exposureShadows'), 'shadows', [-100, 100], 0, 5)}
      {row(t('exposureBlackPoint'), 'blackPoint', [0, 50], 0, 1)}
      {row(t('exposureWhitePoint'), 'whitePoint', [0, 50], 0, 1)}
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
      <div className="row" style={{ gap: 4 }}>
        {CURVE_CHANNELS.map((c) => (
          <button key={c} className={'btn' + (c === ch ? ' primary' : '')} style={{ height: 18, padding: '0 8px', fontSize: 'var(--fs-small)' }} onClick={() => setCh(c)}>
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
  const cb = useSession((s) => currentGrade(s).colorBalance);
  const [zone, setZone] = useState<(typeof ZONES)[number]['key']>('master');
  const z = cb[zone];
  const setZ = (patch: Partial<ColorZone>) => setAdjustments((q) => ({ ...q, colorBalance: { ...q.colorBalance, [zone]: { ...q.colorBalance[zone], ...patch } } }));
  return (
    <Section
      id="colorbalance"
      title={t('sectionColorBalance')}
      onReset={() => setAdjustments((q) => ({ ...q, colorBalance: { master: zero, shadows: zero, midtones: zero, highlights: zero } }))}
      resetHelp={t('helpReset')}
    >
      <div className="row" style={{ gap: 4 }}>
        {ZONES.map((zz) => (
          <button key={zz.key} className={'btn' + (zz.key === zone ? ' primary' : '')} style={{ height: 18, padding: '0 8px', fontSize: 'var(--fs-small)' }} onClick={() => setZone(zz.key)}>
            {zz.label()}
          </button>
        ))}
      </div>
      <HueWheel zone={z} onChange={setZ} />
      <ScrubSlider label={tz('Hue', '色相')} value={z.hue} range={[0, 360]} snap={15} format={(v) => v.toFixed(0) + '°'} gradient="linear-gradient(90deg,#e8524e,#e8c04e,#62c462,#4ec0e8,#5d7de8,#d05bd0,#e8524e)" onChange={(v) => setZ({ hue: v })} />
      <ScrubSlider label={t('exposureSaturation')} value={z.saturation} range={[0, 1]} snap={0.05} onChange={(v) => setZ({ saturation: v })} />
      <ScrubSlider label={tz('Luminance', '亮度')} value={z.luminance} range={[-1, 1]} snap={0.05} format={signed(2)} onChange={(v) => setZ({ luminance: v })} />
    </Section>
  );
}
const zero: ColorZone = { hue: 0, saturation: 0, luminance: 0 };

/** A small hue/saturation disc: drag to set both (the Mac's ColorWheel, simplified). */
function HueWheel({ zone, onChange }: { zone: ColorZone; onChange: (z: Partial<ColorZone>) => void }) {
  const ref = useRef<SVGSVGElement>(null);
  const R = 46;
  const set = (e: React.PointerEvent) => {
    const r = ref.current!.getBoundingClientRect();
    const dx = e.clientX - (r.left + r.width / 2);
    const dy = e.clientY - (r.top + r.height / 2);
    const sat = Math.min(1, Math.hypot(dx, dy) / R);
    const hue = ((Math.atan2(-dy, dx) * 180) / Math.PI + 360) % 360;
    onChange({ hue, saturation: sat });
  };
  const a = (zone.hue * Math.PI) / 180;
  return (
    <div className="row" style={{ justifyContent: 'center' }}>
      <svg
        ref={ref}
        width={R * 2 + 6}
        height={R * 2 + 6}
        viewBox={`${-R - 3} ${-R - 3} ${R * 2 + 6} ${R * 2 + 6}`}
        onPointerDown={(e) => {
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
        <circle cx={zone.saturation * R * Math.cos(a)} cy={-zone.saturation * R * Math.sin(a)} r={4} fill="none" stroke="var(--knob)" strokeWidth={1.5} />
      </svg>
    </div>
  );
}

const colours=['#fa5755','#ff9932','#fdd344','#3ec963','#34d0d9','#458bff','#ae69ef','#ed539d'];
const names=['红','橙','黄','绿','青','蓝','紫','洋红'];
export function HSLSection(){
  const [band,select]=useState<typeof bands[number]>('red');
  const hsl=useSession(s=>currentGrade(s).hsl);
  return <Section id="hsl" title="HSL" resetHelp={t('helpReset')} onReset={()=>setAdjustments(a=>({...a,hsl:ADJUSTMENTS_DEFAULT.hsl}))}>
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
