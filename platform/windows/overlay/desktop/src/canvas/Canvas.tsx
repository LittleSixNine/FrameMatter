import {settingsStore as wheelPrefs} from '../state/settings';
import {useActionMenu} from '../controls/controls';
import {cropGeometry,printGeometry} from '@shared/effects';
// Canvas.tsx — the picture: WebGL2 draw, fit / 100 % / zoom / pan, the crop
// tool's overlay, the before/after split, the histogram and the tier badge.
//
// Gestures (Capture One's, as the Mac app has them): wheel zooms about the
// pointer; drag pans with the Hand tool (H), with the middle button, or with
// the Select tool while zoomed in; Space held shows the original. Zoom is in
// *native* pixels per device pixel, so "100 %" is the frame's own pixels
// whatever tier is on the canvas (§7.3: zoom selects no tier).

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  type Geometry,
  type Point,
  GEOMETRY_DEFAULT,
  centre,
  handleAt,constrained,straightened,unrotated,MIN_SIDE,
  moved,
  outputPoint,
  outputSize,
  resized,
  sourcePoint,
  type CropHandle,
  handlePosition,
  CROP_HANDLES,
  isCorner,
  rotated,
} from '@shared/geometry';
import { clamp } from '@shared/params';
import { GLRenderer, type DrawState } from './glRenderer';
import { frameImages } from '../state/frames';
import {
  beginGesture,replaceSlot,pickAt,zoomToFit,zoomTo,resetCrop,setPages,
  noteFitZoom,
  noteCanvasPx,
  sessionStore,
  setComparePosition,
  setGeometry,
  setView,
  useSession,
} from '../state/session';
import { HistogramOverlay, histogramOf, type Histogram } from './histogram';
import { publishOutput } from './output';
import { tz,useI18n } from '../i18n';

const SURROUND = 0x5f / 255;

export interface Layout {
  viewport: { width: number; height: number };
  offset: { x: number; y: number };
  outSize: { width: number; height: number };
  out: { width: number; height: number };
  zoom: number;
  fitZoom: number;
  display: Geometry;
  native: { width: number; height: number };
}

export function displayGeometry(g: Geometry, cropping: boolean): Geometry {
  return cropping ? { ...GEOMETRY_DEFAULT, quarterTurns: g.quarterTurns, flipH: g.flipH, flipV: g.flipV } : g;
}

import {finalGrade} from '@shared/pairPrint';
import {setParams} from '../state/session';
import {useSettings} from '../state/settings';
import {loadPaper,pageSize,photoRect,type Paper} from '@shared/paper';
export function computeLayout(
  viewport: { width: number; height: number },
  native: { width: number; height: number },
  g: Geometry,
  cropping: boolean,
  view: { fit: boolean; zoom: number; cx: number; cy: number },
  margin: number,id='',
): Layout {
  const display = displayGeometry(g, cropping);
  const out = pageSize(outputSize(display,native),id);
  const fitZoom = Math.min((viewport.width - 2 * margin) / out.width, (viewport.height - 2 * margin) / out.height);
  const zoom = view.fit || cropping ? fitZoom : view.zoom;
  const outSize = { width: out.width * zoom, height: out.height * zoom };
  const cx = view.fit || cropping ? 0.5 : view.cx;
  const cy = view.fit || cropping ? 0.5 : view.cy;
  let ox = viewport.width / 2 - cx * outSize.width;
  let oy = viewport.height / 2 - cy * outSize.height;
  // Smaller than the canvas: centred on that axis.
  if (outSize.width <= viewport.width) ox = (viewport.width - outSize.width) / 2;
  if (outSize.height <= viewport.height) oy = (viewport.height - outSize.height) / 2;
  return { viewport, offset: { x: ox, y: oy }, outSize, out, zoom, fitZoom, display, native };
}

import {timing} from '@shared/interaction';
function WorkIndicator(){
 const active=useSession(s=>!!s.openingPath||s.developing||s.redecoding||s.printActivity==='running');
 const exposure=useSession(s=>s.draftBusy||s.exposureRequest&&s.printActivity==='running');
 const frame=useSession(s=>s.openingPath??s.selection);
 const loading=useSession(s=>!!s.openingPath||s.developing&&!s.engineSession);
 const enabled=useSettings(s=>s.hud&&(!exposure||s.exposureHUD));
 const [elapsed,tick]=useState(0);
 const lastDrag=useRef(-Infinity),adjusting=useRef(false);
 const [mute,suppress]=useState(false);
 useEffect(()=>{
   const start=(e:PointerEvent)=>{if(e.target instanceof Element&&e.target.closest('.scrub,.value-field')){adjusting.current=true;suppress(true)}};
   const end=()=>{if(adjusting.current){lastDrag.current=performance.now();adjusting.current=false}};
   window.addEventListener('pointerdown',start,true);window.addEventListener('pointerup',end,true);
   window.addEventListener('pointercancel',end,true);window.addEventListener('blur',end);
   return ()=>{window.removeEventListener('pointerdown',start,true);window.removeEventListener('pointerup',end,true);window.removeEventListener('pointercancel',end,true);window.removeEventListener('blur',end)};
 },[]);
 useEffect(()=>{
   tick(0);
   if(!active||!enabled)return;
   const start=performance.now();
   suppress(adjusting.current||start-lastDrag.current<600);
   let timer=setTimeout(update,500);
   function update(){
     const ms=Math.round(performance.now()-start);tick(ms);
     timer=setTimeout(update,ms<500?500-ms:ms<3000?3000-ms:1000);
   }
   return ()=>clearTimeout(timer);
 },[active,frame,enabled]);
 const kind=timing(elapsed,mute?0:Infinity,!!exposure);
 if(!enabled||!frame||!active&&!exposure||kind==='none')return null;
 return <div className="work-label" role="status">
  {exposure?tz('Exposure','曝光'):loading?tz('Loading photo','加载照片'):tz('Processing','正在处理')}
  {kind==='detail'&&<> · {Math.floor(elapsed/1000)} s <progress/></>}
 </div>
}
export function Canvas() {
  const actions=useActionMenu();
  const { tz } = useI18n();
  const wrap = useRef<HTMLDivElement>(null);
  const canvas = useRef<HTMLCanvasElement>(null);
  const gl = useRef<GLRenderer | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0, dpr: 1 });
  const [glError, setGlError] = useState<string | null>(null);
  const [histogram, setHistogram] = useState<Histogram | null>(null);
  const uploaded = useRef({ print: null as unknown, original: null as unknown });

  const exposureGain=useSession(s=>s.exposureGain);
  // New pixels still trigger a render of this component. A hidden
  // comparison source should not redraw the print or read a histogram.
  useSession((s) => s.imageVersion);
  const geometry = useSession((s) => s.tool==='crop'?cropGeometry(s.sidecar):printGeometry(s.sidecar));
  const rangeOnly=useSession(s=>s.rangeOnly);
  const picker=useSession(s=>s.picker);
  const adjustments = useSession(s=>finalGrade(s.sidecar.params,s.sidecar.adjustments));
  const nativeSize = useSession((s) => s.nativeSize);
  const view = useSession((s) => s.view);
  const tool = useSession((s) => s.tool);
  const comparing = useSession((s) => s.comparing);
  const comparePosition = useSession((s) => s.comparePosition);
  const showingOriginal = useSession((s) => s.showingOriginal);
  const badge = useSession((s) => s.badge);
  const hasFrames = useSession(s => s.frames.length > 0);
  const selection = useSession((s) => s.selection);
  const batch = useSession((s) => s.batchExporting);
  const exportOpen = useSession((s) => s.exportOpen);
  const cropping = tool === 'crop';

  useEffect(() => {
    if (!canvas.current) return;
    try {
      gl.current = new GLRenderer(canvas.current);
    } catch (e) {
      setGlError((e as Error).message);
    }
  }, []);

  useEffect(() => {
    const el = wrap.current;
    if (!el) return;
    const ro = new ResizeObserver(() => {
      const r = el.getBoundingClientRect();
      setSize({ width: r.width, height: r.height, dpr: window.devicePixelRatio || 1 });
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  const id=useSession(s=>s.sidecar.params.paperBorder);
  const edge=useSession(s=>s.sidecar.params.filmEdge.active&&!s.sidecar.params.noFilm);
  const [sheet,setSheet]=useState<Paper>();
  useEffect(()=>{
    let current=true;
    loadPaper(id).then(p=>{if(current)setSheet(p)}).catch(e=>{if(current)sessionStore.setState({lastError:String(e)})});
    return ()=>{current=false};
  },[id]);
  const paper=sheet?.id===id&&!cropping&&(!showingOriginal||exportOpen)?sheet:undefined;
  const img=frameImages.print;
  const before=comparing||showingOriginal?frameImages.original:null;
  const proofOriginal=showingOriginal&&!exportOpen?before:null;
  const factor=img&&nativeSize?Math.max(nativeSize.width,nativeSize.height)/Math.max(img.width,img.height):1;
  const native = edge&&!cropping&&img?{width:Math.round(img.width*factor),height:Math.round(img.height*factor)}:nativeSize ?? (frameImages.print ? { width: frameImages.print.width, height: frameImages.print.height } : null);
  const sourceWidth=native?.width,sourceHeight=native?.height;
  const layout = useMemo(() =>
    sourceWidth && sourceHeight && size.width > 0
      ? computeLayout(
          { width: Math.round(size.width * size.dpr), height: Math.round(size.height * size.dpr) },
          {width:sourceWidth,height:sourceHeight},
          geometry,
          cropping,
          view,
          cropping ? 24 * size.dpr : 0,paper?.id,
        )
      : null, [sourceWidth,sourceHeight,size,geometry,cropping,view,paper?.id]);
  useEffect(() => {
    if (layout) {
      noteFitZoom(layout.fitZoom);
      noteCanvasPx(layout.viewport.width, layout.viewport.height);
    }
  },[layout]);

  // The frame's textures, uploaded once per image. Both the draw and the
  // output (navigator, histogram) need them; the output must not depend on the
  // draw having run first, which it has not while the canvas is unmeasured --
  // a histogram computed from no image then never came back.
  const ensureUploaded = (r: GLRenderer) => {
    if(!selection && !frameImages.print){
      r.releaseFrames();
      uploaded.current={print:null,original:null};
      return;
    }
    if (uploaded.current.print !== frameImages.print) {
      r.setImage(frameImages.print);
      uploaded.current.print = frameImages.print;
    }
    if ((!frameImages.original || comparing || showingOriginal) && uploaded.current.original !== frameImages.original) {
      r.setOriginal(frameImages.original);
      uploaded.current.original = frameImages.original;
    }
  };


  // Draw.
  useEffect(() => {
    const r = gl.current;
    const c = canvas.current;
    if (!r || !c || size.width === 0) return;
    const vw = Math.round(size.width * size.dpr);
    const vh = Math.round(size.height * size.dpr);
    if (c.width !== vw || c.height !== vh) {
      c.width = vw;
      c.height = vh;
    }
    ensureUploaded(r);
    if (!layout) {
      const g = r.gl;
      g.viewport(0, 0, vw, vh);
      g.clearColor(SURROUND, SURROUND, SURROUND, 1);
      g.clear(g.COLOR_BUFFER_BIT);
      return;
    }
    const state: DrawState = {
      viewport: layout.viewport,
      offset: layout.offset,
      outSize: layout.outSize,
      display: layout.display,paper,
      editingCrop: cropping ? geometry : null,
      sourceSize: layout.native,
      adjustments,
      compare: showingOriginal ? 2 : comparing ? 1 : 0,
      rangeOnly,exposureGain,split: comparePosition,
      surround: SURROUND,
    };
    r.draw(state);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [rangeOnly,exposureGain,img,before,selection,size,geometry,adjustments,cropping,comparing,comparePosition,showingOriginal,layout,paper]);

  // The output, small: navigator and histogram (the canvas's frame, trap 33).
  useEffect(() => {
    const r = gl.current;
    if (!r || !native || !frameImages.print) {
      publishOutput(null);
      setHistogram(null);
      return;
    }
    let current=true;
    const t = setTimeout(() => {
      const out = pageSize(outputSize(geometry,native),paper?.id);
      // Small for the navigator and the histogram; larger while the export
      // page shows it as the proof.
      const k = (sessionStore.getState().exportOpen ? 1400 : 256) / Math.max(out.width, out.height);
      const w = Math.max(1, Math.round(out.width * k));
      const h = Math.max(1, Math.round(out.height * k));
      const state: DrawState = {
        viewport: { width: w, height: h },
        offset: { x: 0, y: 0 },
        outSize: { width: w, height: h },
        display: geometry,paper,
        editingCrop: null,
        sourceSize: native,
        adjustments,
        compare: showingOriginal&&!exportOpen ? 2 : 0,
        split: 0.5,
        surround: SURROUND,
      };
      ensureUploaded(r);
      const px = r.renderOutput(state, w, h);
      publishOutput(px ? { width: w, height: h, data: px } : null);
      if (px) void histogramOf(px).then(h=>{if(current)setHistogram(h)});
      else setHistogram(null);
      // renderOutput draws only to its own FBO. The preserved canvas
      // already contains the latest viewport, including any draft gesture.
    }, 60);
    return () => {current=false;clearTimeout(t)};
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [img,proofOriginal, geometry, adjustments, native?.width, native?.height, exportOpen,paper,showingOriginal]);

  // ---- pointer
  const drag = useRef<
    | null
    | {kind:'draw'|'rotate'; start:Point;g:Geometry}
    | { kind: 'pan'; x: number; y: number; cx: number; cy: number }
    | { kind: 'crop'; handle: CropHandle; start: Point; g: Geometry }
    | {kind:'overlay';start:Point;x:number;y:number}
    | {kind:'slot';key:'left'|'right';start:Point;x:number;y:number}
    | { kind: 'split' }
  >(null);

  const toSource = useCallback(
    (clientX: number, clientY: number): Point | null => {
      if (!layout || !wrap.current) return null;
      const rect = wrap.current.getBoundingClientRect();
      const px = (clientX - rect.left) * size.dpr;
      const py = (clientY - rect.top) * size.dpr;
      const ouv = { x: (px - layout.offset.x) / layout.outSize.width, y: (py - layout.offset.y) / layout.outSize.height };
      if(paper){
        const [x,y,w,h]=photoRect(outputSize(layout.display,layout.native),paper.id);
        ouv.x=(ouv.x-x)/w;ouv.y=(ouv.y-y)/h;
      }
      return sourcePoint(layout.display, ouv, layout.native);
    },
    [layout, size.dpr,paper],
  );

  const isEffects=useSettings(s=>s.inspector==='effects'&&!s.rightCollapsed);
  const pairEditing=useSettings(s=>!s.rightCollapsed&&(s.inspector==='crop'||s.inspector==='effects'));
  const slotAt=useCallback((x:number,y:number)=>{
    const pair=sessionStore.getState().sidecar.params.pair;
    if(!pair||!pairEditing||batch||cropping||!wrap.current?.contains(document.elementFromPoint(x,y)))return;
    const pos=toSource(x,y);
    if(!pos||pos.x<0||pos.x>1||pos.y<0||pos.y>1)return;
    return (pair.turned?pos.y:pos.x)<.5?'left' as const:'right' as const;
  },[pairEditing,batch,cropping,toSource]);
  useEffect(()=>{
    function drop(event:Event){
      const {x,y,path}=(event as CustomEvent).detail;
      const slot=slotAt(x,y);
      if(slot){event.preventDefault();void replaceSlot(slot,path)}
    }
    window.addEventListener('framematter-photo-drop',drop);
    return ()=>window.removeEventListener('framematter-photo-drop',drop);
  },[slotAt]);
  const [turnCursor,setTurnCursor]=useState(false);
  const [alt,setAlt]=useState(false);
  const pickDelay=useRef<ReturnType<typeof setTimeout>|undefined>(undefined);
  useEffect(()=>()=>{clearTimeout(pickDelay.current);drag.current=null;pickStart.current=null},[selection,picker]);
  useEffect(()=>{
    if(!cropping){setTurnCursor(false);setAlt(false);return}
    const key=(e:KeyboardEvent)=>setAlt(e.altKey);
    const clear=()=>setAlt(false);
    window.addEventListener('keydown',key);window.addEventListener('keyup',key);window.addEventListener('blur',clear);
    return ()=>{window.removeEventListener('keydown',key);window.removeEventListener('keyup',key);window.removeEventListener('blur',clear)};
  },[cropping]);
  function hover(pos:Point|null){
    const frame=frameImages.print;
    let hoverValue:number|undefined;
    if(frame&&pos&&pos.x>=0&&pos.x<=1&&pos.y>=0&&pos.y<=1){
      const i=4*(Math.floor(pos.y*(frame.height-1))*frame.width+Math.floor(pos.x*(frame.width-1)));
      hoverValue=(.2126*frame.data[i]!+.7152*frame.data[i+1]!+.0722*frame.data[i+2]!)/255;
    }
    if(sessionStore.getState().hoverValue!==hoverValue)sessionStore.setState({hoverValue});
  }
  const pickStart=useRef<{x:number;y:number;selection:typeof selection}|null>(null);
  const onPointerDown = (e: React.PointerEvent) => {
    if (!layout || batch) return;
    if(picker&&e.button===0){
      clearTimeout(pickDelay.current);
      pickStart.current={x:e.clientX,y:e.clientY,selection};
      e.currentTarget.setPointerCapture(e.pointerId);
      return;
    }
    (e.target as Element).setPointerCapture?.(e.pointerId);
    if (cropping && e.button === 0) {
      const s = toSource(e.clientX, e.clientY);
      if (!s) return;
      const tol = (12 * size.dpr) / layout.zoom;
      const h = handleAt(geometry, s, layout.native, tol);
      beginGesture();
      drag.current = e.altKey||!h
        ? {kind:e.altKey?'draw':'rotate',start:s,g:geometry}
        : {kind:'crop',handle:h,start:s,g:geometry};
      return;
    }
    const pair=sessionStore.getState().sidecar.params.pair;
    if(pairEditing&&pair&&tool==='select'&&e.button===0&&!batch){
      const pos=toSource(e.clientX,e.clientY);
      if(!pos||pos.x<0||pos.x>1||pos.y<0||pos.y>1)return;
      const key=(pair.turned?pos.y:pos.x)<.5?'left':'right';
      sessionStore.setState({hole:key});
      const h=pair[key];
      if(h)drag.current={kind:'slot',key,start:pos,x:h.x,y:h.y};
      return;
    }
    const overlay=sessionStore.getState().sidecar.params.doubleExposure;
    if(isEffects&&overlay.active&&overlay.path&&!pair&&tool==='select'&&e.button===0){
      const pos=toSource(e.clientX,e.clientY);
      if(pos)drag.current={kind:'overlay',start:pos,x:overlay.x,y:overlay.y};
      return;
    }
    const zoomedIn = layout.outSize.width > layout.viewport.width + 1 || layout.outSize.height > layout.viewport.height + 1;
    if (e.button === 1 || tool === 'hand' || (tool === 'select' && zoomedIn)) {
      const s = sessionStore.getState().view;
      const cx = s.fit ? 0.5 : s.cx;
      const cy = s.fit ? 0.5 : s.cy;
      if (s.fit) setView({ fit: false, zoom: layout.zoom, cx, cy });
      drag.current = { kind: 'pan', x: e.clientX, y: e.clientY, cx, cy };
    }
  };

  const onPointerMove = (e: React.PointerEvent) => {
    const d = drag.current;
    if(!layout)return;
    if(!d){
      const pos=toSource(e.clientX,e.clientY);
      if(cropping){
        setAlt(e.altKey);
        setTurnCursor(!!pos&&!handleAt(geometry,pos,layout.native,12*size.dpr/layout.zoom));
      }
      hover(pos);return;
    }
    if(d.kind==='draw'||d.kind==='rotate'){
      const pos=toSource(e.clientX,e.clientY);
      if(!pos)return;
      const g=d.g,img=layout.native;
      if(d.kind==='rotate'){
        const c=centre(g);
        const bearing=(pt:Point)=>Math.atan2((pt.y-c.y)*img.height,(pt.x-c.x)*img.width);
        const delta=(bearing(pos)-bearing(d.start))*180/Math.PI;
        const angle=g.angle-((delta+540)%360-180);
        setGeometry(()=>straightened(g,angle,img),{coalesce:true});
      }else{
        const a=unrotated(g,d.start,img),b=unrotated(g,pos,img);
        const w=Math.abs(a.x-b.x),h=Math.abs(a.y-b.y);
        if(w*img.width<=MIN_SIDE||h*img.height<=MIN_SIDE)return;
        const x=(d.start.x+pos.x-w)/2,y=(d.start.y+pos.y-h)/2;
        setGeometry(()=>constrained({...g,crop:{x,y,width:w,height:h}},img),{coalesce:true});
      }
      return;
    }
    if(d.kind==='overlay'){
      const pos=toSource(e.clientX,e.clientY);
      if(pos)setParams(p=>({...p,doubleExposure:{...p.doubleExposure,
        x:clamp(d.x-2*(pos.x-d.start.x),-1,1),y:clamp(d.y+2*(pos.y-d.start.y),-1,1)}}));
      return;
    }
    if(d.kind==='slot'){
      const pos=toSource(e.clientX,e.clientY);
      if(!pos)return;
      setParams(p=>{
        const pair=p.pair,h=pair?.[d.key];
        if(!pair||!h)return p;
        const x=clamp(d.x-(pos.x-d.start.x)*(pair.turned?2:4),-1,1);
        const y=clamp(d.y-(pos.y-d.start.y)*(pair.turned?4:2),-1,1);
        return {...p,pair:{...pair,[d.key]:{...h,x,y}}};
      });
      return;
    }
    if (d.kind === 'pan') {
      const dx = ((e.clientX - d.x) * size.dpr) / layout.outSize.width;
      const dy = ((e.clientY - d.y) * size.dpr) / layout.outSize.height;
      setView({ cx: clamp(d.cx - dx, 0, 1), cy: clamp(d.cy - dy, 0, 1) });
    } else if (d.kind === 'crop') {
      const s = toSource(e.clientX, e.clientY);
      if (!s) return;
      if (d.handle === 'body') {
        setGeometry(() => moved(d.g, { x: s.x - d.start.x, y: s.y - d.start.y }, layout.native), { coalesce: true });
      } else {
        setGeometry(() => resized(d.g, d.handle, s, layout.native), { coalesce: true });
      }
    } else if (d.kind === 'split' && wrap.current) {
      const rect = wrap.current.getBoundingClientRect();
      const px = (e.clientX - rect.left) * size.dpr;
      setComparePosition((px - layout.offset.x) / layout.outSize.width);
    }
  };

  const onPointerUp = (e:React.PointerEvent) => {
    const start=pickStart.current;pickStart.current=null;
    if(start&&picker&&start.selection===selection&&e.type==='pointerup'&&Math.hypot(e.clientX-start.x,e.clientY-start.y)<3){
      const pos=toSource(e.clientX,e.clientY);
      if(pos&&e.detail<2)pickDelay.current=setTimeout(()=>{
        if(sessionStore.getState().selection===selection&&sessionStore.getState().picker===picker)void pickAt(pos.x,pos.y);
      },260);
    }
    drag.current = null;
  };

  const changeZoom = (e: React.MouseEvent, factor:number, absolute=false) => {
    if (!layout || cropping || !wrap.current) return;
    const rect = wrap.current.getBoundingClientRect();
    const px = (e.clientX - rect.left) * size.dpr;
    const py = (e.clientY - rect.top) * size.dpr;
    const ou = { x: (px - layout.offset.x) / layout.outSize.width, y: (py - layout.offset.y) / layout.outSize.height };

    const zoom = clamp(layout.zoom * factor, Math.min(layout.fitZoom, 0.05), 16);
    const outW = layout.out.width * zoom;
    const outH = layout.out.height * zoom;
    // Keep the output point under the pointer where it is.
    const cx = clamp(ou.x - (px - layout.viewport.width / 2) / outW, 0, 1);
    const cy = clamp(ou.y - (py - layout.viewport.height / 2) / outH, 0, 1);
    if (!absolute && zoom <= layout.fitZoom * 1.0001 && factor < 1) setView({ fit: true, cx: 0.5, cy: 0.5 });
    else setView({ fit: false, zoom, cx, cy });
  };

  const onWheel=(e:React.WheelEvent)=>{
    if(!layout||cropping||batch)return;
    if(e.ctrlKey||e.altKey||e.metaKey){changeZoom(e,Math.exp((wheelPrefs.getState().reverseWheel?1:-1)*e.deltaY*(e.ctrlKey?.01:.0015)));return}
    if(view.fit)return;
    const unit=e.deltaMode===1?16:e.deltaMode===2?layout.viewport.height:1;
    const dx=e.shiftKey&&!e.deltaX?e.deltaY:e.deltaX,dy=e.shiftKey&&!e.deltaX?0:e.deltaY;
    setView({cx:clamp(view.cx+dx*size.dpr*unit/layout.outSize.width,0,1),cy:clamp(view.cy+dy*size.dpr*unit/layout.outSize.height,0,1)});
  };
  const cursor = cropping&&turnCursor&&!alt&&!picker
    ? 'url("data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%2224%22 height=%2224%22%3E%3Cpath fill=%22none%22 stroke=%22black%22 stroke-width=%224%22 d=%22M19 14A8 8 0 1 1 18 7M18 1V8H11%22/%3E%3Cpath fill=%22none%22 stroke=%22white%22 stroke-width=%222%22 d=%22M19 14A8 8 0 1 1 18 7M18 1V8H11%22/%3E%3C/svg%3E") 12 12, crosshair'
    : picker||cropping ? 'crosshair' : tool === 'hand' ? 'grab' : 'default';
  const css = (v: number) => v / size.dpr;

  return (
    <div
      ref={wrap}
      className="canvas-wrap"
      style={{ cursor }}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={onPointerUp}
      onPointerCancel={onPointerUp}
      onLostPointerCapture={onPointerUp}
      onPointerLeave={()=>{hover(null);setTurnCursor(false)}}
      onWheel={onWheel}
      onDoubleClick={e=>{clearTimeout(pickDelay.current);if(layout&&!batch&&!cropping&&selection){
        if(!view.fit&&view.zoom===1)zoomToFit();else changeZoom(e,1/layout.zoom,true);
      }}}
      onContextMenu={e=>{
        const slot=slotAt(e.clientX,e.clientY),pair=sessionStore.getState().sidecar.params.pair;
        if(pair&&slot){
          sessionStore.setState({hole:slot});
          const other=slot==='left'?'right':'left';
          actions.show(e,[
            {label:tz('Replace photo…','替换照片…'),run:()=>void replaceSlot(slot)},
            {label:tz('Swap','换位'),run:()=>setParams(p=>p.pair===pair?{...p,pair:{...pair,left:pair.right,right:pair.left}}:p)},
            {label:tz('Clear frame','清空这一格'),disabled:!pair[other]||!pair[slot],run:()=>setParams(p=>p.pair===pair?{...p,pair:{...pair,[slot]:null}}:p)}
          ]);return;
        }
        if(selection&&!batch&&!cropping)actions.show(e,[
        {label:tz('Fit','适合窗口'),run:zoomToFit},
        {label:'100%',run:()=>zoomTo(1)},
        {label:tz('Reset crop','重置裁剪'),run:resetCrop},
        {label:tz('Export…','导出…'),run:()=>setPages({exportOpen:true})}
      ])}}
      data-testid="canvas"
    >
      {actions.menu}
      <canvas ref={canvas} className="canvas-gl" />
      <WorkIndicator key={selection}/>
      {glError && <div className="canvas-message">{tz('This display cannot draw the picture (WebGL2): ', '此显示无法绘制画面（WebGL2）：') + glError}</div>}
      {!selection && !glError && (hasFrames
        ? <div className="canvas-message">{tz('Select a photograph below.', '请在下方选择一张照片。')}</div>
        : <div className="canvas-message empty-canvas" data-testid="empty-canvas">
            {tz('Drop photos here', '将照片拖放至此')}
          </div>
      )}
      {layout && cropping && <CropOverlay layout={layout} geometry={geometry} dpr={size.dpr} />}
      {layout && comparing && !cropping && (
        <div
          className="compare-line"
          style={{ left: css(layout.offset.x + layout.outSize.width * comparePosition), top: Math.max(0, css(layout.offset.y)), height: Math.min(size.height, css(layout.outSize.height)) }}
          onPointerDown={(e) => {
            e.stopPropagation();
            (e.target as Element).setPointerCapture?.(e.pointerId);
            drag.current = { kind: 'split' };
          }}
        >
          <span className="compare-label left">{tz('Before', '之前')}</span>
          <span className="compare-label right">{tz('After', '之后')}</span>
          <span className="compare-handle" />
        </div>
      )}
      <div className="canvas-corner">
        {histogram && <HistogramOverlay h={histogram} />}
        {badge && selection && (
          <span className={'tier-badge ' + badge} data-testid="tier-badge" title={badge === 'full' ? tz('The frame at its own resolution', '照片自身分辨率') : tz('Preview resolution — the frame’s own is on its way', '预览分辨率——全尺寸正在渲染')}>
            {badge === 'full' ? 'full' : 'preview'}
          </span>
        )}
      </div>
    </div>
  );
}

export function isTyping(t: EventTarget | null): boolean {
  const el = t as HTMLElement | null;
  if (!el || !el.tagName) return false;
  if (el.isContentEditable) return true;
  if (el.tagName === 'TEXTAREA') return true;
  if (el.tagName === 'INPUT') {
    const type = (el as HTMLInputElement).type;
    return !['checkbox', 'radio', 'button', 'range', 'submit'].includes(type);
  }
  return false;
}

function CropOverlay({ layout, geometry, dpr }: { layout: Layout; geometry: Geometry; dpr: number }) {
  const toView = (s: Point) => {
    const o = outputPoint(layout.display, s, layout.native);
    return { x: (layout.offset.x + o.x * layout.outSize.width) / dpr, y: (layout.offset.y + o.y * layout.outSize.height) / dpr };
  };
  const g = geometry;
  const at = (fx: number, fy: number) => toView(rotated(g, { x: g.crop.x + g.crop.width * fx, y: g.crop.y + g.crop.height * fy }, layout.native));
  const corners = [at(0, 0), at(1, 0), at(1, 1), at(0, 1)];
  const lines: [Point, Point][] = [];
  for (const t of [1 / 3, 2 / 3]) {
    lines.push([at(t, 0), at(t, 1)], [at(0, t), at(1, t)]);
  }
  void centre;
  return (
    <svg className="crop-overlay" width="100%" height="100%">
      <polygon points={corners.map((p) => `${p.x},${p.y}`).join(' ')} fill="none" stroke="var(--selection-frame)" strokeWidth={1} />
      {lines.map(([a, b], i) => (
        <line key={i} x1={a.x} y1={a.y} x2={b.x} y2={b.y} stroke="var(--selection-frame)" strokeOpacity={0.35} strokeWidth={0.5} />
      ))}
      {CROP_HANDLES.map((h) => {
        const pos = handlePosition(h);
        const p = at(pos.x, pos.y);
        const horiz = pos.y !== 0.5 && !isCorner(h);
        const w = isCorner(h) ? 11 : horiz ? 22 : 4;
        const hh = isCorner(h) ? 11 : horiz ? 4 : 22;
        return <rect key={h} x={p.x - w / 2} y={p.y - hh / 2} width={w} height={hh} fill="var(--selection-frame)" />;
      })}
    </svg>
  );
}
