// controls.tsx — the rails' building blocks (`Controls/*.swift`):
// a collapsible section, the one slider (ScrubSlider), a toggle row, a pill
// menu, a unit field and the Pre-Dev / Post-Dev switch.
//
// ScrubSlider semantics, as on the Mac: drag anywhere on the track; Alt for
// ×0.25 sensitivity; Shift snaps to `snap`; double-click resets to `zero`; the
// value is an editable field (Enter commits, Esc cancels). `onChange` runs
// while dragging; `onCommit` on release.

import * as DropdownMenu from '@radix-ui/react-dropdown-menu';
import { type ReactNode, useEffect, useRef, useState } from 'react';
import { clamp } from '@shared/params';
import { settingsStore, useSettings } from '../state/settings';
import { beginGesture, sessionStore } from '../state/session';
import {tz} from '../i18n';
import { Disclosure, Ellipsis, Reset } from './icons';

// ------------------------------------------------------------------ Section

export interface SectionProps {
  id: string;
  title: string;
  children: ReactNode;
  trailing?: ReactNode;
  foldedNote?: string;
  cover?:string;
  onReset?: () => void;
  resetHelp?: string;
  resetEnabled?: boolean;
  menu?: { label: string; onSelect: () => void; disabled?: boolean; checked?: boolean }[];
  /** A feature the host cannot do: shown, greyed, with the reason. */
  unsupported?: string | null;
}

export function Section({ id, title, children, trailing, foldedNote, cover, onReset, resetHelp, resetEnabled = true, menu, unsupported }: SectionProps) {
  const collapsed = useSettings((s) => !!s.collapsedSections[id]);
  const [closing,close]=useState(false);
  const toggle=()=>{
    if(!collapsed && !window.matchMedia?.('(prefers-reduced-motion: reduce)').matches){
      close(true);
    }else close(false);
    settingsStore.getState().toggleSection(id);
  };
  useEffect(()=>{
    if(!closing)return;
    const timer=setTimeout(()=>close(false),190);
    return ()=>clearTimeout(timer);
  },[closing]);
  const summary=typeof trailing==='string'?trailing:collapsed?foldedNote:undefined;
  const height=useSettings(s=>s.sectionHeights?.[id]);
  const body=useRef<HTMLDivElement>(null);
  const resize=useRef<{y:number;h:number;scale:number}|null>(null);
  const [draft,setDraft]=useState<number>();
  const bound=(h:number)=>clamp(Math.round(h),24,2000-(body.current?.closest('section')?.querySelector('.section-header')?.clientHeight??38));
  const saveHeight=(h?:number)=>{
    const prefs=settingsStore.getState();
    const sizes={...prefs.sectionHeights};
    if(h===undefined)delete sizes[id];else sizes[id]=bound(h);
    prefs.set('sectionHeights',sizes);
    setDraft(undefined);
  };
  return (
    <section className={'section' + (unsupported ? ' unsupported' : '')} data-section={id}>
      <div className="section-header" data-summary={!!summary} onClick={e=>{if(e.target===e.currentTarget)toggle()}}>
        <button type="button" className="section-toggle" onClick={toggle} aria-label={title} aria-expanded={!collapsed}>
          <span aria-expanded={!collapsed} className={'disclosure'+(collapsed?' closed':'')}><Disclosure/></span>
          <span className="section-heading"><span className="title">{title}</span>
            {summary&&<span className="trailing" title={summary}>{summary}</span>}
          </span>
          {cover&&<img className="section-cover" src={cover} alt=""/>}
        </button>
        {typeof trailing!=='string'&&trailing&&<span className="trailing">{trailing}</span>}
        {onReset && resetEnabled && (
          <button className="icon-btn" style={{ width: 18, height: 18 }} aria-label={resetHelp||tz('Reset ','重置')+title} title={resetHelp} disabled={!resetEnabled || !!unsupported} onClick={onReset}>
            <Reset />
          </button>
        )}
        {menu && menu.length > 0 && (
          <DropdownMenu.Root>
            <DropdownMenu.Trigger asChild>
              <button className="icon-btn" style={{ width: 22, height: 18 }} aria-label={tz('More ','更多')+title} disabled={!!unsupported}>
                <Ellipsis />
              </button>
            </DropdownMenu.Trigger>
            <DropdownMenu.Portal>
              <DropdownMenu.Content className="menu" align="end" sideOffset={4}>
                {menu.map((m) => (
                  <DropdownMenu.Item key={m.label} className="menu-item" disabled={m.disabled} onSelect={m.onSelect}>
                    {m.checked !== undefined && <span className="check">{m.checked ? '✓' : ''}</span>}
                    {m.label}
                  </DropdownMenu.Item>
                ))}
              </DropdownMenu.Content>
            </DropdownMenu.Portal>
          </DropdownMenu.Root>
        )}
      </div>
      {unsupported && !collapsed && <div className="unsupported-note" title={unsupported}>{unsupported}</div>}
      {(!collapsed||closing) && (
        <div className="section-reveal" inert={collapsed} data-closed={collapsed}><div>
        <div ref={body} style={{height:draft??height,overflowY:(draft??height)!=null?'auto':undefined}} className="section-body" title={unsupported ?? undefined} aria-disabled={!!unsupported}>
          {children}
        </div></div></div>
      )}
      {!collapsed&&<div className="section-grip" role="separator" tabIndex={0} aria-orientation="horizontal"
        aria-label={title} aria-valuemin={24} aria-valuemax={2000} aria-valuenow={draft??height}
        onDoubleClick={()=>saveHeight()}
        onPointerDown={e=>{
          if(e.button!==0||!body.current)return;
          const h=body.current.offsetHeight;
          resize.current={y:e.clientY,h,scale:body.current.getBoundingClientRect().height/(h||1)||1};
          e.currentTarget.setPointerCapture(e.pointerId);
        }}
        onPointerMove={e=>{const d=resize.current;if(d&&Math.abs(e.clientY-d.y)>=1)setDraft(bound(d.h+(e.clientY-d.y)/d.scale))}}
        onPointerUp={e=>{const d=resize.current;resize.current=null;if(d&&Math.abs(e.clientY-d.y)>=1)saveHeight(d.h+(e.clientY-d.y)/d.scale);else setDraft(undefined)}}
        onLostPointerCapture={()=>{resize.current=null;setDraft(undefined)}}
        onKeyDown={e=>{
          if(!['ArrowUp','ArrowDown','Home'].includes(e.key))return;
          e.stopPropagation();e.preventDefault();
          if(e.key==='Home')saveHeight();else saveHeight((height??body.current?.offsetHeight??24)+(e.key==='ArrowUp'?-4:4))
        }}/>}
    </section>
  );
}

// ------------------------------------------------------------- ScrubSlider

import {remap} from '../shared/interaction';
export interface ScrubSliderProps {
  fine?:boolean;
  label: string;
  sublabel?: ReactNode;
  value: number;
  range: [number, number];
  zero?: number;
  snap?: number;
  format?: (v: number) => string;
  parse?: (s: string) => number | null;
  onChange: (v: number) => void;
  onCommit?: (v: number) => void;
  disabled?: boolean;
  reason?: string;
  blocked?: [number, number] | null;
  /** A coloured track (temperature, tint, the filter axes). */
  gradient?: string;
  testId?: string;
}

export function ScrubSlider(p: ScrubSliderProps) {
  const { label, sublabel, value, range, zero = 0, snap, format = (v) => v.toFixed(2), onChange, onCommit, disabled, reason, blocked, gradient } = p;
  const track = useRef<HTMLDivElement>(null);
  const numberDrag=useRef<{x:number;start:number;changed:boolean;pointer:number;session:string|null}|null>(null);
  const cancelling = useRef(false);
  const [text, setText] = useState<string | null>(null);
  const drag = useRef<{ x: number; v: number; w: number; start:number; pointer:number; session:string|null } | null>(null);
  const [lo, hi] = range;
  const unit=(v:number)=>(clamp(v,lo,hi)-lo)/(hi-lo||1);
  const frac=(v:number)=>p.fine?remap(unit(v),unit(zero),true):unit(v);
  const at=(x:number)=>lo+(p.fine?remap(x,unit(zero),false):clamp(x,0,1))*(hi-lo);

  const onPointerDown = (e: React.PointerEvent) => {
    if (disabled || e.button !== 0 || drag.current || numberDrag.current) return;
    const el = track.current!;
    el.setPointerCapture(e.pointerId);
    const r = el.getBoundingClientRect();
    beginGesture();
    // Click on the track jumps there; then the drag is relative.
    const v=at((e.clientX-r.left)/r.width);
    const start = e.detail > 1 ? value : v;
    drag.current = { x: e.clientX, v: start, w: r.width, start:value, pointer:e.pointerId, session:sessionStore.getState().engineSession };
    if (e.detail <= 1) onChange(snapTo(start, e.shiftKey));
  };
  const snapTo = (v: number, shift: boolean) => {
    let out = clamp(v, lo, hi);
    if (shift) { const step=snap??0.5; out=clamp(Math.round(out/step)*step,lo,hi); }
    return out;
  };
  const onPointerMove = (e: React.PointerEvent) => {
    const d = drag.current;
    if (!d || d.pointer!==e.pointerId || d.session!==sessionStore.getState().engineSession) return;
    const k = e.altKey ? 0.25 : 1;
    const v=at(frac(d.v)+(e.clientX-d.x)/d.w*k);
    onChange(snapTo(v, e.shiftKey));
  };
  // A normal release also emits lostpointercapture. Consume the gesture
  // first so that notification cannot roll back a completed edit.
  const finishTrack = (e:React.PointerEvent) => {
    const d=drag.current;
    if(!d || d.pointer!==e.pointerId)return;
    drag.current=null;
    if(d.session!==sessionStore.getState().engineSession)return;
    if(e.type==='pointerup')onCommit?.(value);
    else onChange(d.start);
  };
  const finishNumber = (e:React.PointerEvent<HTMLInputElement>) => {
    const d=numberDrag.current;
    if(!d || d.pointer!==e.pointerId)return;
    numberDrag.current=null;
    if(!d.changed)return;
    cancelling.current=true;
    setText(null);
    if(d.session===sessionStore.getState().engineSession){
      if(e.type==='pointerup')onCommit?.(value);
      else onChange(d.start);
    }
    e.currentTarget.blur();
    cancelling.current=false;
  };

  const commitText = () => {
    if (text == null) return;
    const n = p.parse ? p.parse(text) : Number.parseFloat(text.normalize('NFKC').replace('−','-').replace(',', '.').replace(/[^0-9.+-eE]/g, ''));
    setText(null);
    if (n != null && Number.isFinite(n)) {
      beginGesture();
      onChange(clamp(n, lo, hi));
      onCommit?.(clamp(n, lo, hi));
    }
  };

  return (
    <div className={'row slider-row' + (disabled ? ' disabled' : '')} title={disabled ? reason : undefined} data-testid={p.testId}>
      <span className="row-label" onDoubleClick={e=>{
        if(disabled||e.target!==e.currentTarget)return;
        beginGesture();onChange(zero);onCommit?.(zero);
      }}>
        {label}
        {sublabel && <span className="sub">{sublabel}</span>}
      </span>
      <div
        ref={track}
        className="scrub"
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={finishTrack}
        onPointerCancel={finishTrack}
        onLostPointerCapture={finishTrack}
        onDoubleClick={() => {
          if (disabled) return;
          beginGesture();
          onChange(zero);
          onCommit?.(zero);
        }}
        role="slider"
        aria-label={label}
        aria-valuemin={lo}
        aria-valuemax={hi}
        aria-valuenow={value}
      >
        <div className="track" style={gradient ? { background: gradient, height: 2 } : undefined} />
        {!gradient&&!blocked&&value!==zero&&<div className="slider-delta" style={{left:Math.min(frac(zero),frac(value))*100+'%',width:Math.abs(frac(zero)-frac(value))*100+'%'}}/>}
        {blocked && <div className="blocked" style={{ left: `${frac(blocked[0]) * 100}%`, width: `${(frac(blocked[1]) - frac(blocked[0])) * 100}%` }} />}
        {zero > lo && zero < hi && <div className="zero" style={{ left: `${frac(zero) * 100}%` }} />}
        <div className="knob" style={{ left: `${frac(value) * 100}%` }} />
      </div>
      <input
        className="value-field" data-adjusted={value!==zero}
        style={{cursor:text===null?'ew-resize':'text'}}
        onPointerDown={e=>{
          if(disabled||e.button!==0||text!==null||drag.current||numberDrag.current)return;
          e.currentTarget.setPointerCapture(e.pointerId);
          numberDrag.current={x:e.clientX,start:value,changed:false,pointer:e.pointerId,session:sessionStore.getState().engineSession};
        }}
        onPointerMove={e=>{
          const d=numberDrag.current;if(!d||d.pointer!==e.pointerId||d.session!==sessionStore.getState().engineSession)return;
          const dx=e.clientX-d.x;
          if(!d.changed){if(Math.abs(dx)<3)return;beginGesture();d.changed=true}
          const v=snapTo(d.start+dx*(hi-lo)/(e.altKey?2080:520),e.shiftKey);
          setText(format(v));onChange(v);
        }}
        onPointerCancel={finishNumber}
        onLostPointerCapture={finishNumber}
        onPointerUp={finishNumber}
        onDoubleClick={e=>{if(disabled)return;cancelling.current=true;setText(null);e.currentTarget.blur();beginGesture();onChange(zero);onCommit?.(zero)}}
        value={text ?? format(value)}
        disabled={disabled}
        onFocus={(e) => {
          setText(format(value));
          e.currentTarget.select();
        }}
        onChange={(e) => setText(e.target.value)}
        onBlur={()=>{ if (!cancelling.current) commitText(); cancelling.current=false; }}
        onKeyDown={(e) => {
          if(e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229)return;
          if (e.key === 'Enter') (e.target as HTMLInputElement).blur();
          if (e.key === 'Escape') {
            e.stopPropagation(); cancelling.current=true;
            setText(null);
            (e.target as HTMLInputElement).blur();
          }
          if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
            e.preventDefault();
            const step = snap ?? (hi - lo) / 100;
            beginGesture();
            const v = clamp(value + (e.key === 'ArrowUp' ? step : -step), lo, hi);
            onChange(v);
            setText(format(v));
          }
        }}
        aria-label={label + ' value'}
      />
    </div>
  );
}

export const signed = (digits: number) => (v: number) => (v > 0 ? '+' : v < 0 ? '−' : '') + Math.abs(v).toFixed(digits);
export const parseSigned = (s: string) => {
  const n = Number.parseFloat(s.replace('−', '-').replace(',', '.'));
  return Number.isFinite(n) ? n : null;
};

// ---------------------------------------------------------------- ToggleRow

export function ToggleRow(p: { label: string; sublabel?: string; on: boolean; onChange: (v: boolean) => void; disabled?: boolean; reason?: string; testId?: string }) {
  return (
    <div
      className={'row toggle-row' + (p.disabled ? ' disabled' : '')}
      title={p.disabled ? p.reason : undefined}
      onClick={() => !p.disabled && p.onChange(!p.on)}
      role="switch"
      tabIndex={p.disabled ? -1 : 0}
      aria-disabled={!!p.disabled}
      onKeyDown={e=>{
        if(e.nativeEvent.isComposing || e.nativeEvent.keyCode===229 || e.ctrlKey || e.metaKey || e.altKey)return;
        if(e.key!==' ' && e.key!=='Enter')return;
        e.preventDefault();
        e.stopPropagation();
        if(!e.repeat&&!p.disabled)p.onChange(!p.on);
      }}
      aria-checked={p.on}
      aria-label={p.label}
      data-testid={p.testId}
    >
      <span className="row-label">
        {p.label}
        {p.sublabel && <span className="sub">{p.sublabel}</span>}
      </span>
      <span className={'checkbox' + (p.on ? ' on' : '')} />
    </div>
  );
}

export function Checkbox(p: { testId?:string; on: boolean; onChange: (v: boolean) => void; label?: string; disabled?: boolean }) {
  return (
    <button data-testid={p.testId} className={'checkbox' + (p.on ? ' on' : '')} disabled={p.disabled} onClick={() => p.onChange(!p.on)} aria-label={p.label} role="checkbox" aria-checked={p.on} />
  );
}

// ----------------------------------------------------------------- PillMenu

export interface PillOption<T> {
  value: T;
  label: string;
  badge?: string;
  disabled?: boolean;
  group?: string;
}

// Radix puts keyboard focus on the first item after mounting the portal.
// Scroll only the popup, preserving the inspector position underneath.
function revealCurrentOption(menu: HTMLDivElement | null) {
  if (!menu) return;
  requestAnimationFrame(() => {
    if (!menu.isConnected) return;
    const current = menu.querySelector<HTMLElement>('[aria-current=true]');
    if (!current) return;
    const box = current.getBoundingClientRect(), bounds = menu.getBoundingClientRect();
    if (box.top >= bounds.top && box.bottom <= bounds.bottom) return;
    if (menu.contains(document.activeElement) && !current.hasAttribute('data-disabled'))
      current.focus({preventScroll: true});
    menu.scrollTop += box.top - bounds.top - (bounds.height - box.height) / 2;
  });
}

export function PillMenu<T extends string | number>(p: {
  label?: string;
  options: PillOption<T>[];
  value: T;
  onChange: (v: T) => void;
  fill?: boolean;
  disabled?: boolean;
  reason?: string;
  testId?: string;
  display?: string;
}) {
  const cur = p.options.find((o) => o.value === p.value);
  let lastGroup: string | undefined;
  const pill = (
    <DropdownMenu.Root>
      <DropdownMenu.Trigger asChild disabled={p.disabled}>
        <button className={'pill-menu' + (p.fill ? ' fill' : '')} data-testid={p.testId} title={p.disabled ? p.reason : undefined}>
          <span>{p.display ?? cur?.label ?? String(p.value)}</span>
          <Disclosure size={11} aria-hidden="true"/>
        </button>
      </DropdownMenu.Trigger>
      <DropdownMenu.Portal>
        <DropdownMenu.Content className="menu" data-picker={p.testId} align="start" sideOffset={4}
          ref={revealCurrentOption}>
          {p.options.map((o) => {
            const header = o.group && o.group !== lastGroup ? o.group : null;
            lastGroup = o.group;
            return (
              <div key={String(o.value)}>
                {header && <DropdownMenu.Label className="menu-label">{header}</DropdownMenu.Label>}
                <DropdownMenu.Item className="menu-item" aria-current={o.value===p.value || undefined} disabled={o.disabled} onSelect={() => p.onChange(o.value)}>
                  <span className="check">{o.value === p.value ? '✓' : ''}</span>
                  {o.label}
                  {o.badge && (
                    <span className="cine-pill" style={{ marginLeft: 8 }}>
                      {o.badge}
                    </span>
                  )}
                </DropdownMenu.Item>
              </div>
            );
          })}
        </DropdownMenu.Content>
      </DropdownMenu.Portal>
    </DropdownMenu.Root>
  );
  if (!p.label) return pill;
  return (
    <div className={'row' + (p.disabled ? ' disabled' : '')} title={p.disabled ? p.reason : undefined}>
      <span className="row-label">{p.label}</span>
      {pill}
    </div>
  );
}

// ---------------------------------------------------------------- UnitField

export function NumberField(p: { value: number; decimals: number; parse?: (value:string)=>number; onCommit: (v: number) => void; disabled?: boolean; width?: number; label?: string }) {
  const [text, setText] = useState<string | null>(null);
  const cancelling = useRef(false);
  useEffect(() => setText(null), [p.value]);
  return (
    <input
      className="unit-field"
      style={p.width ? { width: p.width } : undefined}
      value={text ?? p.value.toFixed(p.decimals)}
      disabled={p.disabled}
      aria-label={p.label}
      onChange={(e) => setText(e.target.value)}
      onBlur={e => {
        if (cancelling.current) { cancelling.current = false; return; }
        const current=e.currentTarget.value;
        if (text != null || current!==p.value.toFixed(p.decimals)) {
          const n = p.parse ? p.parse(current) : Number.parseFloat(current.normalize('NFKC').replace('−','-').replace(',', '.'));
          if (Number.isFinite(n)) p.onCommit(n);
          setText(null);
        }
      }}
      onKeyDown={(e) => {
        if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return;
        if (e.key === 'Enter') (e.target as HTMLInputElement).blur();
        if (e.key === 'Escape') {
          e.stopPropagation();
          cancelling.current = true;
          setText(null);
          (e.target as HTMLInputElement).blur();
        }
      }}
    />
  );
}

// ----------------------------------------------------------- SegmentedSwitch

export function SegmentedSwitch<T extends string>(p: { options: { value: T; label: string; marked?: boolean; markHelp?: string }[]; value: T; onChange: (v: T) => void }) {
  return (
    <div className="segmented" role="tablist">
      {p.options.map((o) => (
        <button key={o.value} className={o.value === p.value ? 'on' : ''} role="tab" aria-selected={o.value === p.value} onClick={() => p.onChange(o.value)}>
          {o.label}
          {o.marked && <span className="mark" title={o.markHelp} />}
        </button>
      ))}
    </div>
  );
}

// One accessible context menu for the canvas, thumbnails and curve points.
export function useActionMenu(){
  const [position,setPosition]=useState<{x:number;y:number;items:{label:string;run:()=>void;disabled?:boolean}[]}|null>(null);
  function show(e:React.MouseEvent,items:NonNullable<typeof position>['items']){
    e.preventDefault();e.stopPropagation();
    const anchor = !e.detail && !e.clientX && !e.clientY ? e.currentTarget.getBoundingClientRect() : null;
    if(items.length)setPosition({x:anchor?.left ?? e.clientX,y:anchor?.bottom ?? e.clientY,items});
  }
  const menu=position&&<DropdownMenu.Root open onOpenChange={open=>{if(!open)setPosition(null)}}>
    <DropdownMenu.Trigger asChild><span style={{position:'fixed',left:position.x,top:position.y,width:1,height:1}}/></DropdownMenu.Trigger>
    <DropdownMenu.Portal><DropdownMenu.Content className="menu" collisionPadding={8} onCloseAutoFocus={e=>e.preventDefault()}>
      {position.items.map(i=><DropdownMenu.Item key={i.label} className="menu-item" disabled={i.disabled} onSelect={i.run}>{i.label}</DropdownMenu.Item>)}
    </DropdownMenu.Content></DropdownMenu.Portal>
  </DropdownMenu.Root>;
  return {show,menu};
}
