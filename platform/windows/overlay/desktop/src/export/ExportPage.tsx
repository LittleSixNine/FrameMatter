import { CaptionButtons } from '../windows/TopBar';
import {settingsStore} from '../state/settings';
import {useActionMenu} from '../controls/controls';
import {printGeometry} from '@shared/effects';
// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// ExportPage.tsx — the export page (`Export/ExportPage.swift`, drawn to
// `reference_layout/Export_Page`): recipes on the left, the frame in the
// middle, the batch (the picked frames) on the right.
//
// **The batch holds the frame** (AGENTS.md trap 34): the exporter writes
// whatever frame is open, so while `batchExporting` is set every way a person
// can change the open frame is a no-op (`click`, `openPaths`, undo, the keys,
// the editor takes no hits). The run's own door is `select`. Stop cancels
// between frames; a frame being written is finished whole.

import { useEffect, useRef, useState } from 'react';
import { ToggleRow,Checkbox, NumberField, PillMenu, ScrubSlider, Section } from '../controls/controls';
import { t, tz } from '../i18n';
import { platform, baseName } from '../platform';
import { select, sessionStore, setPages, useSession } from '../state/session';
import { Thumb } from '../windows/Filmstrip';
import { GEOMETRY_DEFAULT } from '@shared/geometry';
import { useOutput } from '../canvas/output';
import { pathKey,type ExportRecipe, DEFAULT_RECIPES, NAME_TOKENS, type NameToken, decodeRecipes, extensionOf } from './recipes';
import { softProof,exportCube, exportFrame, hostWrites, outputFor, targetFor, type ExportOutcome } from './exporter';

const TOKEN_LABEL: Record<NameToken, () => string> = {
  originalName: () => tz('Org. Name', '原文件名'),
  filmStock: () => tz('Film', '胶片'),
  printStock: () => tz('Print', '相纸'),
  date: () => tz('Date', '日期'),
};

async function loadRecipes(): Promise<ExportRecipe[]> {
  try {
    return decodeRecipes(await platform().storeRead('Export', 'recipes.json'));
  } catch {
    return DEFAULT_RECIPES;
  }
}

import {sourceReady} from '../state/session';
function waitForDeveloped(path: string, timeoutMs = 600_000): Promise<boolean> {
  const initial=sessionStore.getState();
  if(initial.sourceError||(!initial.engineSession&&!initial.developing))return Promise.resolve(false);
  return new Promise((resolve) => {
    const ok = () => {
      const s = sessionStore.getState();
      return s.selection === path && !!s.engineSession && !s.developing && !!s.nativeSize&&sourceReady();
    };
    if (ok()) return resolve(true);
    const t0 = setTimeout(() => {
      un();
      resolve(false);
    }, timeoutMs);
    const un = sessionStore.subscribe(() => {
      if(sessionStore.getState().sourceError){clearTimeout(t0);un();resolve(false);return}
      if (ok()) {
        clearTimeout(t0);
        un();
        resolve(true);
      }
    });
  });
}

export function ExportPage() {
  const menu=useActionMenu();
  const [grid,setGrid]=useState(false);
  const [cell,setCell]=useState(140);
  const [zoom,setZoom]=useState(1);
  const tokenDrag=useRef<number|null>(null),tokenMoved=useRef(false);
  const open = useSession((s) => s.exportOpen);
  const picked = useSession((s) => s.picked);
  const selection = useSession((s) => s.selection);
  const batch = useSession((s) => s.batchExporting);
  const catalog = useSession((s) => s.catalog);
  const hello = useSession((s) => s.hello);
  const params = useSession((s) => s.sidecar.params);
  const geometry = useSession((s) => s.tool==='crop'?s.sidecar.geometry:printGeometry(s.sidecar));
  const adjustments = useSession((s) => s.sidecar.adjustments);
  const native = useSession((s) => s.nativeSize);
  const saved = useSession((s) => s.savedGeometry);
  const output = useOutput();
  const [recipes, setRecipes] = useState<ExportRecipe[]>(DEFAULT_RECIPES);
  const [current, setCurrent] = useState(0);
  const recipeName=useRef<HTMLInputElement>(null);
  type Row={path:string;name:string;outcome:ExportOutcome};
  const [log,setLog]=useState<Row[]>([]);
  const [stopping,setStopping]=useState(false);
  const [remaining,setRemaining]=useState<string[]>([]);
  const [profiles,setProfiles]=useState<string[]>([]);
  useEffect(()=>{
    if(!open||!hello?.methods?.includes('system_profiles'))return;
    let active=true;
    void import('../host/client').then(({host})=>host().transport.request('system_profiles',{})).then(({result})=>{
      if(active)setProfiles(result.profiles as string[]);
    }).catch(e=>{if(active)setProblem(String(e))});
    return ()=>{active=false};
  },[open,hello]);
  const [problem,setProblem]=useState('');
  const writes=useRef(Promise.resolve());
  const written=useRef(new Set<string>());
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null);
  const [sample, setSample] = useState('');
  const stop = useRef(false);
  const proof=useRef<HTMLCanvasElement>(null);
  const sid=useSession(s=>s.engineSession);
  const badge=useSession(s=>s.imageVersion);
  const [preview,setPreview]=useState<Awaited<ReturnType<typeof softProof>>>();
  const [previewError,setPreviewError]=useState('');
  const [proofBusy,setProofBusy]=useState(false);
  const activeProof=useRef(Promise.resolve());

  useEffect(() => {
    if(!open)return;
    let active=true;
    void writes.current.then(loadRecipes).then(list=>{
      if(!active)return;
      setRecipes(list);
      setCurrent(Math.max(0,list.findIndex(x=>x.id===localStorage.getItem('export.last'))));
    });
    return ()=>{active=false};
  }, [open]);

  const r = recipes[Math.min(current, recipes.length - 1)] ?? DEFAULT_RECIPES[0]!;
  function rename(){
    recipeName.current?.focus();
    recipeName.current?.select();
  }
  function addRecipe(copy:boolean){
    if(batch)return;
    const base=copy?r:DEFAULT_RECIPES[0]!;
    const title=copy?r.name+' '+tz('copy','副本'):tz('New recipe','新建方案');
    let name=title;
    for(let i=2;recipes.some(x=>x.name===name);i++)name=title+' '+i;
    const id=crypto.randomUUID();
    save([...recipes,{...base,id,name}]);
    setCurrent(recipes.length);
    localStorage.setItem('export.last',id);
    requestAnimationFrame(rename);
  }
  const save = (next: ExportRecipe[]) => {
    setRecipes(next);
    writes.current=writes.current.then(async()=>{
      try{await platform().storeWrite('Export','recipes.json',next);setProblem('')}
      catch(e){setProblem(tz('Recipe save failed','方案保存失败')+' '+String(e))}
    });
  };
  const edit = (patch: Partial<ExportRecipe>) => !batch&&save(recipes.map((x, i) => (i === current ? { ...x, ...patch } : x)));

  useEffect(() => {
    if (!selection) return;
    void targetFor(r, { path: selection, session: '', params, adjustments, geometry, native: native ?? { width: 1, height: 1 } }, catalog).then((x) => setSample(`${x.base}.${extensionOf(r)}`));
  }, [r, selection, params, catalog, adjustments, geometry, native]);

  useEffect(() => {
    setPreview(undefined);setPreviewError('');
    if(!open||batch||!selection||!sid||!native||!badge||r.format==='di'||!hello?.methods?.includes('soft_proof'))return;
    let live=true;
    const timer=setTimeout(()=>{
      if(!sourceReady())return;
      setProofBusy(true);
      activeProof.current=activeProof.current.then(async()=>{
        if(!live)return;
        try{
          const made=await softProof(r,{path:selection,session:sid,native,params,adjustments,geometry},hello.methods!);
          if(live)setPreview(made);
        }catch(e){if(live)setPreviewError(String(e))}
        finally{if(live)setProofBusy(false)}
      });
    },300);
    return ()=>{clearTimeout(timer);live=false;setProofBusy(false)};
  },[open,batch,selection,sid,native,params,adjustments,geometry,r,hello,badge]);

  useEffect(()=>{
    const c = proof.current;
    const image=preview??output;
    if(!c||!image)return;
    c.width=image.width;c.height=image.height;
    c.getContext('2d')!.putImageData(new ImageData(new Uint8ClampedArray(image.data),image.width,image.height),0,0);
  },[output,open,preview]);

  if (!open) return null;
  const frames = picked.length ? picked : selection ? [selection] : [];
  const writesEdits = hostWrites(hello?.methods as string[] | undefined);
  const size = preview?.out??(native ? outputFor(r, geometry, native,params.paperBorder) : null);

  const count=(kind:ExportOutcome['kind'])=>log.filter(row=>row.outcome.kind===kind).length;
  const retry=[...log.filter(l=>l.outcome.kind==='failed').map(l=>l.path),...remaining].filter(path=>frames.includes(path));
  const run=async(resume=false)=>{
    const completed:string[]=[];
    const initial=sessionStore.getState();
    if(initial.batchExporting)return;
    const queue=resume?retry:[...frames];
    if(!queue.length)return;
    const prior=resume?log.filter(l=>!queue.includes(l.path)):[];
    const total=queue.length+prior.length;
    const protectedPaths=new Set(initial.frames.map(f=>pathKey(f.path)));
    if(!resume)written.current.clear();
    stop.current=false;setStopping(false);setRemaining([]);setLog(prior);
    setProgress({done:prior.length,total});
    sessionStore.setState({batchExporting:true});
    try{
      await activeProof.current;
      for(let i=0;i<queue.length;i++){
        if(stop.current){setRemaining(queue.slice(i));break}
        const path=queue[i]!;
        let outcome:ExportOutcome;
        try{
          await select(path);
          if(stop.current){setRemaining(queue.slice(i));break}
          const ready=await waitForDeveloped(path);
          const s=sessionStore.getState();
          if(!ready||s.selection!==path||!s.engineSession||!s.nativeSize)
            throw Error(s.lastError??tz('Could not develop','照片未能显影'));
          if(stop.current){setRemaining(queue.slice(i));break}
          const began=performance.now();
          outcome=await exportFrame(r,{path,session:s.engineSession,params:s.sidecar.params,adjustments:s.sidecar.adjustments,
            geometry:printGeometry(s.sidecar),native:s.nativeSize,dateTaken:s.metadata?.datetime_original,protectedPaths,writtenPaths:written.current},
            s.catalog,s.hello?.methods as string[]|undefined);
          if(outcome.kind==='written'){written.current.add(pathKey(outcome.path));completed.push(outcome.path);
            if(settingsStore.getState().jobLog&&platform().kind==='tauri'){
              try{const {invoke}=await import('@tauri-apps/api/core');
                await invoke('export_job_log',{path:outcome.path,source:baseName(path),recipe:r.name,
                  engine:s.hello?.host_version??'',elapsedMs:performance.now()-began,ev:s.sidecar.solvedEV??null,
                  width:outcome.width,height:outcome.height})
              }catch(e){setProblem(tz('Exported, but job log was not saved: ','导出成功，任务日志未写入：')+String(e))}
            }
          }
        }catch(e){outcome={kind:'failed',message:String(e)}}
        const row={path,name:baseName(path),outcome};
        setLog(l=>[...l,row]);setProgress({done:prior.length+i+1,total});
        platform().log(outcome.kind==='failed'?'error':'info','export '+outcome.kind);
      }
    }finally{
      try{
        if(initial.selection&&sessionStore.getState().selection!==initial.selection)await select(initial.selection);
        if(completed.length)try{
          if(r.openWith==='folder')await platform().reveal(completed[0]!);
          if(r.openWith==='default' && platform().kind==='tauri'){
            const {invoke}=await import('@tauri-apps/api/core');
            for(const path of completed)await invoke('open_export',{path});
          }
        }catch(e){setProblem(tz('Written but could not open','文件已写入，打开失败')+' '+String(e))}
      }finally{
        sessionStore.setState({batchExporting:false,picked:initial.picked});
        setStopping(false);
      }
    }
  };

  return (
    <div className="export-page" data-testid="export-page">
      <div className="topbar" data-tauri-drag-region="deep">
        <span style={{ fontWeight: 700, fontSize: 'var(--fs-rail-title)' }}>{t('helpExport')}</span>
        {menu.menu}
        <button className="btn" aria-pressed={!grid} onClick={()=>setGrid(false)}>{tz('Viewer','查看')}</button>
        <button className="btn" aria-pressed={grid} onClick={()=>setGrid(true)}>{tz('Grid view','网格')}</button>
        {grid?<input aria-label={tz('Grid size','网格大小')} type="range" min={80} max={260} value={cell} onChange={e=>setCell(+e.target.value)}/>:<>
          <button className="btn" title={tz('Zoom out','缩小')} onClick={()=>setZoom(z=>Math.max(.1,z/1.5))}>−</button>
          <select aria-label={tz('Zoom','缩放')} value={zoom} onChange={e=>setZoom(+e.target.value)}>
            <option value="1">{tz('Fit','适合')}</option>
            {Array.from(new Set([.5,1,2,4,zoom])).map(v=><option key={v} value={v}>{Math.round(v*100)}%</option>)}
          </select>
          <button className="btn" title={tz('Zoom in','放大')} onClick={()=>setZoom(z=>Math.min(8,z*1.5))}>+</button>
        </>}
        <span className="bar-status">
          {problem}
          {progress&&<span data-testid="batch-summary">{progress.done}/{progress.total} · {tz('Written','写入')} {count('written')} · {tz('Skipped','跳过')} {count('skipped')} · {tz('Failed','失败')} {count('failed')}{remaining.length?' · '+tz('Stopped','已停止'):''}</span>}
        </span>
        <span className="pill-menu" style={{ marginRight: 12 }}>
          {tz(`${frames.length} image${frames.length === 1 ? '' : 's'}`, `${frames.length} 张`)}
        </span>
        {batch ? (
          <button className="btn" data-testid="stop" disabled={stopping} onClick={()=>{stop.current=true;setStopping(true)}}>
            {stopping?tz('Finishing current file…','正在完成当前文件…'):tz('Stop','停止')}
          </button>
        ) : (
          <>
            <button className="btn" onClick={() => setPages({ exportOpen: false })} style={{ marginRight: 8 }}>
              {tz('Back to editor', '返回编辑')}
            </button>
            {retry.length>0&&<button data-testid="retry" className="btn" onClick={()=>void run(true)}>{tz('Retry unfinished','重试未完成项')} ({retry.length})</button>}
            <button className="btn primary" disabled={!frames.length} onClick={() => void run()} data-testid="export-run">
              {tz('Export', '导出')}
            </button>
          </>
        )}
        <CaptionButtons/>
      </div>
      <div className={grid?"export-body grid-mode":"export-body"}>
        <aside className="rail left" style={{ pointerEvents: batch ? 'none' : undefined }}>
          <div className="rail-scroll">
            <Section
              id="exp-recipes"
              title={tz('Export Formula', '导出方案')}
              menu={[
                {label:tz('New recipe','新建配方'),onSelect:()=>{
                  const id=crypto.randomUUID();
                  save([...recipes,{...DEFAULT_RECIPES[0]!,id,name:tz('New recipe','新配方')}]);
                  setCurrent(recipes.length);localStorage.setItem('export.last',id);
                }},
                { label: tz('Restore the built-in recipes', '恢复内置方案'), onSelect:()=>{save(DEFAULT_RECIPES);setCurrent(0);localStorage.removeItem('export.last')} },
                {
                  label: tz('Export the print as a .cube LUT…', '将相纸导出为 .cube LUT…'),
                  onSelect: () => void exportCube(params.printStock, `${params.printStock}.cube`).catch((e) => platform().message('FrameMatter', String(e), 'error')),
                },
              ]}
            >
              <div className="recipe-list">
                {recipes.map((x, i) => (
                  <div key={x.id} className={'stock-row' + (i === current ? ' selected' : '')} onClick={()=>{setCurrent(i);localStorage.setItem('export.last',x.id)}}>
                    <span className="name">{x.name}</span>
                  </div>
                ))}
              </div>
              <div className="row" style={{ justifyContent: 'flex-end', gap: 6 }}>
                <button className="icon-btn" title={tz('Add a recipe','添加方案')} disabled={batch} onClick={()=>addRecipe(false)}>+</button>
                <button className="btn" data-testid="duplicate-recipe" disabled={batch} onClick={()=>addRecipe(true)}>{tz('Duplicate','复制')}</button>
                <button className="btn" data-testid="rename-recipe" disabled={batch} onClick={rename}>{tz('Rename','重命名')}</button>
                <button className="icon-btn" title={tz('Remove this recipe', '删除方案')} disabled={recipes.length <= 1} onClick={()=>{save(recipes.filter((_,i)=>i!==current));setCurrent(0);localStorage.removeItem('export.last')}}>
                  −
                </button>
              </div>
              <div className="row">
                <span className="row-label">{tz('Name', '名称')}</span>
                <input className="unit-field" style={{ flex: 1, textAlign: 'left', padding: '0 6px' }} ref={recipeName} value={r.name} onChange={(e) => edit({ name: e.target.value })}
                  onKeyDown={e=>{if(e.key==='Enter'&&!e.nativeEvent.isComposing)e.currentTarget.blur()}} />
              </div>
            </Section>
            <Section id="exp-location" title={tz('Location', '位置')}>
              <div className="row">
                <span className="row-label">{tz('Folder', '文件夹')}</span>
                <button
                  className="pill-menu fill"
                  title={r.folder.kind === 'fixed' ? r.folder.path : undefined}
                  onClick={async () => {
                    const p = await platform().pickFolder(tz('Export to…', '导出到…'));
                    if (p) edit({ folder: { kind: 'fixed', path: p } });
                  }}
                >
                  <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>{r.folder.kind === 'fixed' ? r.folder.path : tz('Beside the original', '原图旁')}</span>
                </button>
                {r.folder.kind === 'fixed' && (
                  <button className="icon-btn" title={tz('Beside the original', '原图旁')} onClick={() => edit({ folder: { kind: 'besideOriginal' } })}>
                    ×
                  </button>
                )}
              </div>
              <div className="row">
                <span className="row-label">{tz('Subfolder', '子文件夹')}</span>
                <input className="unit-field" style={{ flex: 1, textAlign: 'left', padding: '0 6px' }} value={r.subfolder} onChange={(e) => edit({ subfolder: e.target.value.replace(/[\\/:]/g, '-') })} />
              </div>
              <PillMenu
                label={tz('Existing File', '已有文件')}
                value={r.existing}
                fill
                options={[
                  { value: 'addSuffix', label: tz('Add a number', '加编号') },
                  { value: 'overwrite', label: tz('Overwrite', '覆盖') },
                  { value: 'skip', label: tz('Keep (skip)', '保留（跳过）') },
                ]}
                onChange={(v) => edit({ existing: v })}
              />
            </Section>
            <Section id="exp-naming" title={tz('Naming', '命名')}>
              <div className="row" style={{ flexWrap: 'wrap', gap: 4 }}>
                <span className="row-label">{tz('Format', '格式')}</span>
                {r.naming.order.map((tok, i) => (
                  <button
                    data-token={i}
                    onPointerDown={e=>{
                      if(batch||e.button)return;
                      tokenDrag.current=i;tokenMoved.current=false;
                      e.currentTarget.setPointerCapture(e.pointerId);
                    }}
                    onPointerCancel={()=>{tokenDrag.current=null}}
                    onPointerUp={e=>{
                      const from=tokenDrag.current;tokenDrag.current=null;
                      const target=document.elementFromPoint(e.clientX,e.clientY)?.closest<HTMLElement>('[data-token]');
                      if(from===null||!target||target.parentElement!==e.currentTarget.parentElement)return;
                      const to=Number(target.dataset.token);if(from===to)return;
                      tokenMoved.current=true;
                      const order=[...r.naming.order];const item=order.splice(from,1)[0]!;
                      order.splice(to,0,item);edit({naming:{...r.naming,order}});
                    }}
                    key={tok}
                    className={'chip' + (r.naming.tokens.includes(tok) ? ' on' : '')}
                    title={tz('Click to include; drag to reorder; Alt-click to move left', '点击加入，拖动排序，按住 Alt 点击左移')}
                    onClick={(e) => {
                      if(tokenMoved.current&&e.detail){tokenMoved.current=false;return}
                      if (e.altKey && i > 0) {
                        const order = [...r.naming.order];
                        [order[i - 1], order[i]] = [order[i]!, order[i - 1]!];
                        edit({ naming: { ...r.naming, order } });
                        return;
                      }
                      const on = r.naming.tokens.includes(tok) ? r.naming.tokens.filter((x) => x !== tok) : [...r.naming.tokens, tok];
                      if (on.length) edit({ naming: { ...r.naming, tokens: NAME_TOKENS.filter((x) => on.includes(x)) } });
                    }}
                  >
                    {TOKEN_LABEL[tok]()}
                  </button>
                ))}
              </div>
              <label className="row"><span className="row-label">{tz('Separator','分隔符')}</span><input className="unit-field" maxLength={8} value={r.naming.separator} onChange={e=>edit({naming:{...r.naming,separator:e.target.value}})}/></label>
              <div className="row">
                <span className="row-label">{tz('Sample', '示例')}</span>
                <span className="caption" style={{ userSelect: 'text' }} data-testid="export-sample">
                  {sample}
                </span>
              </div>
            </Section>
            <Section id="exp-format" title={tz('Format and Size', '格式与尺寸')}>
              <div className="row">
                <span className="row-label">{tz('Format', '格式')}</span>
                <PillMenu
                  value={r.format}
                  options={[
                    { value: 'jpeg', label: 'JPEG' },
                    { value: 'png', label: 'PNG' },
                    { value: 'tiff', label: 'TIFF' },
                    { value: 'di', label: 'Digital Intermediate', disabled: !sessionStore.getState().gate.digitalIntermediate },
                  ]}
                  onChange={(v) => edit({ format: v, bitDepth: v === 'jpeg' || v === 'png' ? 8 : r.bitDepth })}
                />
                <PillMenu
                  value={r.bitDepth}
                  disabled={r.format !== 'tiff'}
                  reason={tz('JPEG and PNG are 8-bit on this host.', '此处 JPEG 与 PNG 为 8 位。')}
                  options={[
                    { value: 8, label: '8 bit' },
                    { value: 16, label: '16 bit' },
                  ]}
                  onChange={(v) => edit({ bitDepth: v })}
                />
              </div>
              <PillMenu
                label={tz('Color Space', '色彩空间')}
                value={r.colorSpace}
                fill
                disabled={r.format === 'di'}
                options={[
                  { value: 'sRGB', label: 'sRGB' },
                  { value: 'display-p3', label: 'Display P3' },
                  {value:'adobe-rgb',label:'Adobe RGB (1998)'},{ value: 'prophoto', label: 'ProPhoto RGB' },
                  {value:'rec2020',label:'Rec. 2020'},
                  ...profiles.map(name=>({value:'icc:'+name as typeof r.colorSpace,label:name})),
                  ...(r.colorSpace.startsWith('icc:')&&!profiles.includes(r.colorSpace.slice(4))?[{value:r.colorSpace,label:tz('Missing','缺失')+' · '+r.colorSpace.slice(4)}]:[]),
                ]}
                onChange={(v) => edit({ colorSpace: v })}
              />
              {r.format==='tiff'&&<>
                <PillMenu label={tz('Compression','压缩')} options={[{value:'lzw',label:'LZW'},{value:'none',label:tz('Uncompressed','无压缩（快速）')}]} value={r.tiffCompression??'none'} onChange={tiffCompression=>edit({tiffCompression})}/>
                <ToggleRow label={tz('Embed preview','嵌入预览页')} on={!!r.embedsPreview} onChange={embedsPreview=>edit({embedsPreview})}/>
              </>}
              <ScrubSlider label={tz('Quality', '质量')} value={r.quality} range={[30, 100]} zero={95} snap={1} format={(v) => v.toFixed(0)} disabled={r.format !== 'jpeg'} onChange={(v) => edit({ quality: Math.round(v) })} />
              <div className="row">
                <span className="row-label">{tz('Long Edge', '长边')}</span>
                <Checkbox on={r.longEdge === 0} label={tz('Original size', '原始尺寸')} onChange={(v) => edit({ longEdge: v ? 0 : 3000 })} />
                <span className="caption">{tz('Original', '原始')}</span>
                {r.longEdge > 0 && <NumberField value={r.longEdge} decimals={0} onCommit={(v) => edit({ longEdge: Math.min(60000,Math.max(16, Math.round(v))) })} />}
                <span className="caption num">{size ? `${size.width} × ${size.height}` : ''}</span>
              </div>
            </Section>
            <PillMenu testId="after-export" label={tz('After export','导出后')} value={r.openWith??'none'}
              options={[
                {value:'none',label:tz('Do nothing','不执行任何操作')},
                {value:'folder',label:tz('Open containing folder','打开所在文件夹')},
                {value:'default',label:tz('Open in default application','使用系统默认应用打开')},
              ]}
              onChange={openWith=>edit({openWith})}/>
            <Section id="exp-summary" title={tz('Summary', '摘要')}>
              <div className="caption">
                {r.format==='di'?tz('Negative density TIFF, without crop or post grade','底片密度 TIFF，不应用裁剪和显影后调色'):writesEdits
                  ? tz('The file is the canvas’s frame: crop, rotation and Post-Dev included.', '文件即画布上的画面：包含裁剪、旋转与显影后调整。')
                  : tz('This engine writes the print only: the crop, rotation and Post-Dev grade are not in the file.', '此引擎只写入相纸画面：裁剪、旋转与显影后调整不会写入文件。')}
              </div>
              <div className="caption" data-testid="proof-info">{previewError|| (proofBusy?tz('Updating proof…','正在更新校样…'):preview?
                r.colorSpace+' · '+tz('At limits','达到色值边界')+' '+(100*preview.clipped).toFixed(2)+'%':tz('Canvas preview','画布预览'))}</div>
              {log.map((l, i) => (
                <div key={i} className="caption mono" style={{ color: l.outcome.kind === 'failed' ? 'var(--hist-r)' : undefined }}>
                  {l.name}: {l.outcome.kind === 'written' ? `→ ${l.outcome.path}` : l.outcome.kind === 'skipped' ? tz(`skipped (${l.outcome.path} exists)`, `已跳过（${l.outcome.path} 已存在）`) : l.outcome.message}
                </div>
              ))}
              {log.some((l) => l.outcome.kind === 'written') && (
                <button
                  className="btn"
                  onClick={() => {
                    const w = log.find((l) => l.outcome.kind === 'written');
                    if (w && w.outcome.kind === 'written') void platform().reveal(w.outcome.path);
                  }}
                >
                  {tz('Show in folder', '在文件夹中显示')}
                </button>
              )}
            </Section>
          </div>
        </aside>
        <main className="export-proof">
          <canvas ref={proof} style={{width:zoom*100+"%",height:zoom*100+"%",flexShrink:0,margin:"auto"}} data-testid="export-proof" />
        </main>
        <aside className="export-strip" style={grid?{gridTemplateColumns:"repeat(auto-fill,minmax("+Math.round(cell*1.4)+"px,1fr))"}:undefined}>
          {frames.map((p) => (
            <div key={p} onContextMenu={e=>menu.show(e,[{label:tz('Show in folder','在文件夹中显示'),run:()=>void platform().reveal(p)}])}
              onDoubleClick={()=>setGrid(false)} onClick={()=>{if(!batch&&!proofBusy)void select(p)}} className={'export-cell' + (p === selection ? ' open' : '')}>
              {/* The whole photograph, turned, the crop under a mask — as the filmstrip (§7.7). */}
              <Thumb path={p} geometry={p === selection ? geometry : (saved[p] ?? GEOMETRY_DEFAULT)} height={grid?cell:120} />
              <span>{baseName(p)}</span>
            </div>
          ))}
        </aside>
      </div>
    </div>
  );
}
