import { ZoomIn, ZoomOut } from '../controls/icons';
import { CaptionButtons, TransferGlyph } from '../windows/TopBar';
import {settingsStore} from '../state/settings';
import {useActionMenu} from '../controls/controls';
import {printGeometry} from '@shared/effects';
// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// ExportPage.tsx — the export page (`Export/ExportPage.swift`, drawn to
// `reference_layout/Export_Page`): proof and filmstrip on the left, export controls on the right.
//
// **The batch holds the frame** (AGENTS.md trap 34): the exporter writes
// whatever frame is open, so while `batchExporting` is set every way a person
// can change the open frame is a no-op (`click`, `openPaths`, undo, the keys,
// the editor takes no hits). The run's own door is `select`. Stop cancels
// between frames; a frame being written is finished whole.

import * as DropdownMenu from '@radix-ui/react-dropdown-menu';
import React,{useCallback,useMemo,useEffect,useLayoutEffect,useRef,useState} from 'react';
import { ToggleRow, NumberField, PillMenu, ScrubSlider, Section } from '../controls/controls';
import { tz } from '../i18n';
import { platform, baseName } from '../platform';
import { orderedFrames,select, previewExport, sessionStore, setPages, useSession } from '../state/session';
import { Thumb } from '../windows/Filmstrip';
import { GEOMETRY_DEFAULT } from '@shared/geometry';
import {exportRange,includedPhotos,proofZoomStep,type RangeMode} from './workspace';
import { useOutput } from '../canvas/output';
import { applyOutputTemplate,component,pathKey,parseLongEdge,type ExportRecipe, DEFAULT_RECIPES, NAME_TOKENS, type NameToken, decodeRecipes, extensionOf } from './recipes';
import { softProof,exportCube, exportFrame, hostWrites, outputFor, targetFor, type ExportOutcome } from './exporter';

const TOKEN_LABEL: Record<NameToken, () => string> = {
  originalName: () => tz('Org. Name', '原文件名'),
  filmStock: () => tz('Film', '胶片'),
  printStock: () => tz('Print', '相纸'),
  date:()=>tz('Export date','导出日期'),project:()=>tz('Project','项目'),capture:()=>tz('Capture','拍摄日期'),
  custom:()=>tz('Text','文字'),number:()=>tz('Sequence','序号'),
};

async function loadRecipes(): Promise<ExportRecipe[]> {
  try {
    return decodeRecipes(await platform().storeRead('Export', 'recipes.json'));
  } catch(e) {
    throw Error(tz("Recipes could not be loaded","无法载入导出配方")+" "+String(e));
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


type MenuChoice={
  label:string;
  run:()=>void;
  selected?:boolean;
  disabled?:boolean;
  testId?:string;
  group?:string;
  danger?:boolean;
};

// Export menus use the same keyboard, focus and collision handling as the inspector.
function ExportMenu({label,title,items,children,disabled,className='',testId,align='start'}:{
  label:string; title?:string; items:(MenuChoice|null)[]; children:React.ReactNode;
  disabled?:boolean; className?:string; testId?:string; align?:'start'|'end';
}){
  return <DropdownMenu.Root>
    <DropdownMenu.Trigger asChild disabled={disabled}>
      <button className={className} title={title??label} aria-label={label} data-testid={testId}>{children}</button>
    </DropdownMenu.Trigger>
    <DropdownMenu.Portal>
      <DropdownMenu.Content className="menu export-menu" align={align} sideOffset={5} collisionPadding={8}
        onCloseAutoFocus={e=>{if(document.querySelector('dialog[open]'))e.preventDefault()}}>
        {items.map((item,i)=>item?<React.Fragment key={i}>
          {item.group&&<DropdownMenu.Label className="menu-label">{item.group}</DropdownMenu.Label>}
          <DropdownMenu.Item className="menu-item" data-testid={item.testId} data-danger={item.danger}
            aria-current={item.selected||undefined} disabled={item.disabled} onSelect={item.run}>
            {item.selected&&<span className="check">✓</span>}{item.label}
          </DropdownMenu.Item>
        </React.Fragment>:<DropdownMenu.Separator className="menu-sep" key={i}/>)}
      </DropdownMenu.Content>
    </DropdownMenu.Portal>
  </DropdownMenu.Root>;
}
function Chevron(){
  return <svg aria-hidden="true" viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round"><path d="m3 6 5 5 5-5"/></svg>;
}

export function ExportPage() {
  const menu=useActionMenu();
  const [panelHidden,hidePanel]=useState(false);
  const [stripHidden,hideStrip]=useState(false);
  const [width,setWidth]=useState(()=>{
    const saved=Number(localStorage.getItem('export.width'));
    return saved>=308&&saved<=490?saved:352;
  });
  const grip=useRef<{x:number;width:number}|null>(null);
  const resize=(value:number)=>setWidth(Math.max(308,Math.min(490,Math.round(value))));
  useEffect(()=>{localStorage.setItem('export.width',String(width))},[width]);
  const [grid,setGrid]=useState(false);
  const [cell,setCell]=useState(140);
  const [zoom,setZoom]=useState(0),[compression,simulate]=useState(false);
  const actual=zoom>0;
  const anchor=useRef<{x:number;y:number}|undefined>(undefined);
  const rememberCentre=()=>{
    const pane=proof.current?.parentElement;
    if(!pane)return;
    anchor.current={x:(pane.scrollLeft+pane.clientWidth/2)/pane.scrollWidth,y:(pane.scrollTop+pane.clientHeight/2)/pane.scrollHeight};
  };
  const [ratio,dpi]=useState(window.devicePixelRatio||1);
  useEffect(()=>{
    const resize=()=>dpi(window.devicePixelRatio||1);
    window.addEventListener('resize',resize);return ()=>window.removeEventListener('resize',resize);
  },[]);
  const tokenDrag=useRef<number|null>(null),tokenMoved=useRef(false);
  const open = useSession((s) => s.exportOpen);
  const page=useRef<HTMLDivElement>(null);
  useEffect(()=>{
    if(!open)return;
    page.current?.focus({preventScroll:true});
    return ()=>{
      if(!sessionStore.getState().exportOpen)
        document.querySelector<HTMLButtonElement>('[data-testid=export-button]')?.focus({preventScroll:true});
    };
  },[open]);
  const starting=useRef(false);
  const lastScope=useRef('');
  const [rangeMode,setRangeMode]=useState<RangeMode>('current');
  const initial=useRef<string[]>([]);
  const originalPath=useRef<string|null>(null);
  const [editing,setEditing]=useState(false);
  const total=useSession(s=>s.frames.length);
  const [scope,range]=useState<string[]>([]),[excluded,exclude]=useState<string[]>([]);
  const [drafts,draft]=useState<Record<string,ExportRecipe>>({});
  const [options,change]=useState(settingsStore.getState);
  const plan=useRef<{recipe:ExportRecipe;date:Date;paths:string[];privacy:number;halt:boolean;jobLog:boolean}|null>(null);
  const project=useSession(s=>s.projectTitle),capture=useSession(s=>s.metadata?.datetime_original);
  const frames=useMemo(()=>includedPhotos(scope,excluded),[scope,excluded]);
  const captureRange=useCallback((mode:RangeMode)=>{
    const state=sessionStore.getState();
    const ordered=orderedFrames(state,state.sidecar.state,'all',settingsStore.getState().stripSort);
    const next=exportRange(mode,ordered.map(f=>f.path),originalPath.current,initial.current);
    setRangeMode(mode);
    range(next);
    exclude([]);
    if(next[0]&&!next.includes(state.selection??''))void previewExport(next[0]).catch(e=>setProblem(String(e)));
  },[]);
  const selection = useSession((s) => s.selection);
  useEffect(()=>{
    if(open&&!grid&&!stripHidden)document.querySelector<HTMLElement>('.export-strip .open')?.scrollIntoView({block:'nearest',inline:'nearest'});
  },[open,grid,stripHidden,selection,scope]);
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
  const [nameDialog,askName]=useState<{copy:boolean;name:string}|null>(null);
  const dialog=useRef<HTMLDialogElement>(null);
  useEffect(()=>{
    if(open&&nameDialog&&!dialog.current?.open){
      dialog.current?.showModal();
      recipeName.current?.select();
    }
  },[open,nameDialog]);
  const [destination,showDestination]=useState('');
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
    const s=sessionStore.getState(),key=JSON.stringify([s.projectId,s.frames.map(f=>f.path),s.picked]);
    if(lastScope.current!==key){setLog([]);setRemaining([]);setProgress(null);plan.current=null;lastScope.current=key}
    initial.current=[...s.picked];
    originalPath.current=s.selection;
    captureRange(s.picked.length>1?'selected':'current');
    askName(null);setEditing(false);setGrid(false);setZoom(0);hideStrip(false);hidePanel(false);draft({});change(settingsStore.getState());
    void writes.current.then(loadRecipes).then(list=>{
      if(!active)return;
      setRecipes(list);
      setCurrent(Math.max(0,list.findIndex(x=>x.id===localStorage.getItem('export.last'))));
    }).catch(e=>{if(active)setProblem(String(e))});
    return ()=>{active=false};
  }, [open,captureRange]);

  const savedRecipe = recipes[Math.min(current, recipes.length - 1)] ?? DEFAULT_RECIPES[0]!;
  const r=drafts[savedRecipe.id]??savedRecipe;
  function restore(){draft(d=>{const copy={...d};delete copy[savedRecipe.id];return copy})}
  const invalidPath=!!r.unsafeFolder||!!(r.subfolder&&component(r.subfolder)!==r.subfolder);
  function nextTitle(base:string){
    let name=base;
    for(let i=2;recipes.some(x=>x.name===name);i++)name=base+' '+i;
    return name;
  }
  const copyName=()=>nextTitle(r.name+tz(' copy',' 副本'));
  function addRecipe(copy:boolean,name=copy?copyName():nextTitle(tz('New recipe','新建配方'))){
    if(batch)return;
    const base=copy?r:{...DEFAULT_RECIPES[0]!,subfolder:settingsStore.getState().newFolder};
    const id=crypto.randomUUID();
    save([...recipes,{...base,id,name}]);
    setCurrent(recipes.length);
  }
  const save = (next: ExportRecipe[]) => {
    setRecipes(next);
    writes.current=writes.current.then(async()=>{
      try{await platform().storeWrite('Export','recipes.json',next);setProblem('')}
      catch(e){setProblem(tz('Recipe save failed','方案保存失败')+' '+String(e))}
    });
  };
  const edit=(patch:Partial<ExportRecipe>)=>{
    if(batch)return;
    draft(prev=>({...prev,[savedRecipe.id]:{...(prev[savedRecipe.id]??savedRecipe),...patch}}));
  };
  useEffect(()=>{
    if(!selection||!open)return;
    let live=true;
    void targetFor(r.folder.kind==='ask'?{...r,folder:{kind:'besideOriginal'}}:r,{path:selection,session:'',params,adjustments,geometry,native:native??{width:1,height:1},project,dateTaken:capture,index:Math.max(0,frames.indexOf(selection))},catalog)
     .then(x=>{if(live){showDestination(x.dir);setSample(x.base+'.'+extensionOf(r))}}).catch(e=>{if(live){showDestination('');setSample(String(e))}});
    return ()=>{live=false};
  },[open,r,selection,params,catalog,adjustments,geometry,native,frames,project,capture]);

  const {format,bitDepth,colorSpace,longEdge,quality,sharpen}=r;
  const proofRecipe=useMemo(()=>({format,bitDepth,colorSpace,longEdge,quality,sharpen}),
    [format,bitDepth,colorSpace,longEdge,quality,sharpen]);
  useEffect(() => {
    setPreview(undefined);setPreviewError('');
    if(!open||batch||!selection||!sid||!native||!badge||proofRecipe.format==='di'||!hello?.methods?.includes('soft_proof'))return;
    let live=true;
    const timer=setTimeout(()=>{
      if(!sourceReady())return;
      setProofBusy(true);
      activeProof.current=activeProof.current.then(async()=>{
        if(!live)return;
        try{
          const made=await softProof(proofRecipe,{path:selection,session:sid,native,params,adjustments,geometry},hello.methods!,actual,compression);
          if(live)setPreview(made);
        }catch(e){if(live)setPreviewError(String(e))}
        finally{if(live)setProofBusy(false)}
      });
    },300);
    return ()=>{clearTimeout(timer);live=false;setProofBusy(false)};
  },[open,batch,selection,sid,native,params,adjustments,geometry,proofRecipe,hello,badge,actual,compression]);

  const editView=editing&&r.format!=='di';
  const hasOutput=!!output;
  useEffect(()=>{
    if(!open||grid||batch||!hasOutput||r.format==='di')return;
    function compare(e:KeyboardEvent){
      if(e.defaultPrevented||e.isComposing||e.repeat||e.target instanceof HTMLInputElement)return;
      if(e.ctrlKey&&e.shiftKey&&!e.altKey&&e.code==='KeyP'){e.preventDefault();setEditing(v=>!v)}
    }
    window.addEventListener('keydown',compare);
    return ()=>window.removeEventListener('keydown',compare);
  },[open,grid,batch,r.format,hasOutput]);
  useEffect(()=>{
    const c = proof.current;
    const image=editView?output:preview??output;
    if(!c)return;
    if(!image){c.width=0;c.height=0;return}
    c.width=image.width;c.height=image.height;
    c.getContext('2d')!.putImageData(new ImageData(new Uint8ClampedArray(image.data),image.width,image.height),0,0);
  },[output,open,preview,editView]);

  useLayoutEffect(()=>{
    const pane=proof.current?.parentElement;
    if(!pane||!open||grid)return;
    const centre=anchor.current;
    pane.scrollLeft=pane.scrollWidth*(centre?.x??.5)-pane.clientWidth/2;
    pane.scrollTop=pane.scrollHeight*(centre?.y??.5)-pane.clientHeight/2;
    anchor.current=undefined;
  },[open,zoom,grid,selection,editView,native]);
  if (!open) return null;

  const writesEdits = hostWrites(hello?.methods as string[] | undefined);
  const size = preview?.out??(native ? outputFor(r, geometry, native,params.paperBorder) : null);

  const displayed=editView?output:size;

  // Respect the actual crop and paper dimensions. A different photo in a
  // batch may be larger than the preview, so only cap the same single frame.
  const original=preview?.original??(native ? outputFor({...r,longEdge:0},geometry,native,params.paperBorder) : null);
  const currentEdge=original ? Math.max(original.width,original.height) : 3000;
  const ceiling=frames.length===1 && frames[0]===selection && original ? currentEdge : 60000;
  const count=(kind:ExportOutcome['kind'])=>log.filter(row=>row.outcome.kind===kind).length;
  const retry=[...log.filter(l=>l.outcome.kind==='failed').map(l=>l.path),...remaining].filter(path=>frames.includes(path));
  const run=async(resume=false)=>{
    if(starting.current)return;
    starting.current=true;
    try{await startJob(resume)}catch(e){setProblem(String(e))}
    finally{starting.current=false}
  };
  const startJob=async(resume:boolean)=>{
    const completed:string[]=[];
    const initial=sessionStore.getState();
    if(initial.batchExporting||(!resume&&invalidPath))return;
    const queue=resume?retry:[...frames];
    if(!queue.length)return;
    if(!resume){
      if(r.existing==='overwrite'&&!await platform().confirm('FrameMatter',tz('Overwrite matching output files?','覆盖同名输出文件？')))return;
      const stillCurrent=()=>{
        const latest=sessionStore.getState();
        return latest.exportOpen&&!latest.batchExporting&&initial.projectId===latest.projectId&&
          initial.selection===latest.selection&&initial.frames===latest.frames&&initial.picked===latest.picked;
      };
      if(!stillCurrent())return;
      const frozen=structuredClone(r);
      if(frozen.folder.kind==='ask'){
        const path=await platform().pickFolder(tz('Export to…','导出到…'));
        if(!path||!stillCurrent())return;
        frozen.folder={kind:'fixed',path};
      }
      plan.current={recipe:frozen,date:new Date(),paths:queue,privacy:+options.exif+2*+options.date+4*+options.author+8*+options.gps,halt:options.stopOnError,jobLog:settingsStore.getState().jobLog};
      localStorage.setItem('export.last',r.id);
    }
    const job=plan.current;if(!job)return;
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
          outcome=await exportFrame(job.recipe,{path,index:job.paths.indexOf(path),date:job.date,privacy:job.privacy,project,session:s.engineSession,params:s.sidecar.params,adjustments:s.sidecar.adjustments,
            geometry:printGeometry(s.sidecar),native:s.nativeSize,dateTaken:s.metadata?.datetime_original,protectedPaths,writtenPaths:written.current},
            s.catalog,s.hello?.methods as string[]|undefined);
          if(outcome.kind==='written'){written.current.add(pathKey(outcome.path));completed.push(outcome.path);
            if(job.jobLog&&platform().kind==='tauri'){
              try{const {invoke}=await import('@tauri-apps/api/core');
                await invoke('export_job_log',{path:outcome.path,source:baseName(path),recipe:job.recipe.name,
                  engine:s.hello?.host_version??'',elapsedMs:performance.now()-began,ev:s.sidecar.solvedEV??null,
                  width:outcome.width,height:outcome.height})
              }catch(e){setProblem(tz('Exported, but job log was not saved: ','导出成功，任务日志未写入：')+String(e))}
            }
          }
        }catch(e){outcome={kind:'failed',message:String(e)}}
        const row={path,name:baseName(path),outcome};
        setLog(l=>[...l,row]);setProgress({done:prior.length+i+1,total});
        platform().log(outcome.kind==='failed'?'error':'info','export '+outcome.kind);
        if(job.halt&&outcome.kind==='failed'){setRemaining(queue.slice(i+1));break}
      }
    }finally{
      try{
        if(initial.selection&&sessionStore.getState().selection!==initial.selection)await select(initial.selection);
        if(completed.length)try{
          if(job.recipe.openWith==='folder')await platform().reveal(completed[0]!);
          if(job.recipe.openWith==='default' && platform().kind==='tauri'){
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

  const color=({'display-p3':'Display P3','adobe-rgb':'Adobe RGB (1998)',prophoto:'ProPhoto RGB',rec2020:'Rec. 2020'} as Record<string,string>)[r.colorSpace]??r.colorSpace.replace(/^icc:/,'');
  const privacy=options.gps?tz('Keep GPS','保留 GPS'):tz('Remove GPS','移除 GPS');
  const target=r.folder.kind==='ask'?tz('Ask at export','导出时询问保存位置'):destination;
  const chooseFolder=async()=>{
    const path=await platform().pickFolder(tz('Export to…','导出到…'));
    if(path)edit({folder:{kind:'fixed',path}});
  };
  const canReveal=!!destination&&!!selection&&r.folder.kind!=='ask'&&!invalidPath;
  const revealFolder=async()=>{
    if(!canReveal)return;
    try{
      if(await platform().pathExists(destination))await platform().reveal(destination);
      else setProblem(tz('The output folder does not exist yet.','输出文件夹尚未创建。'));
    }catch(error){setProblem(String(error))}
  };
  const folderLabel=r.folder.kind==='ask'?tz('Ask each time','每次询问'):r.folder.kind==='fixed'?r.folder.path:tz('Beside the original','原片所在文件夹');
  const scopeNames={current:tz('Current','当前照片'),selected:tz('Selected','所选照片'),all:tz('All photos','全部照片')};
  const scopeLabel=scopeNames[rangeMode];
  const rangeTotal=rangeMode==='current'?total:scope.length;
  const compareLabel=editView?tz('Show output','查看输出模拟'):tz('Edit view','查看编辑效果');
  const zoomLabel=(z:number)=>z?Math.round(z*100)+'%':tz('Fit','适合窗口');
  const zoomTitle=zoomLabel(zoom);
  const stepZoom=(factor:number)=>{
    const pane=proof.current?.parentElement;
    if(!pane||!displayed)return;
    const next=proofZoomStep(zoom,factor,ratio,pane,displayed);
    if(next===zoom)return;
    rememberCentre();
    setZoom(next);
  };
  const sizeSummary=r.longEdge?tz('Long edge ','长边 ')+r.longEdge+' px':tz('Original size','原始尺寸');
  const outputSummary=[r.format.toUpperCase()+(r.format==='jpeg'?' '+r.quality:r.format==='tiff'?' '+r.bitDepth+tz(' bit',' 位'):''),
    r.format==='di'?'':color,sizeSummary,privacy].filter(Boolean).join(' · ');
  const locationSummary=[folderLabel,r.subfolder].filter(Boolean).join(' / ');
  const changed=!!drafts[r.id];
  const templateNames=['高清照片','高质量存档','无损图片','数字中间片','日常分享','社交媒体'];
  const recipeOptions:(MenuChoice|null)[]=[
    ...recipes.map((x,i)=>({label:x.name,selected:i===current,run:()=>setCurrent(i),testId:'recipe-'+i})),
    null,
    ...DEFAULT_RECIPES.map((x,i)=>({
      label:tz(x.name,templateNames[i]+' · '+x.name),
      group:i===0?tz('Use a template for this export','本次套用输出模板'):undefined,
      testId:'template-'+i,disabled:x.format==='di'&&!sessionStore.getState().gate.digitalIntermediate,
      run:()=>edit(applyOutputTemplate(r,x))
    }))
  ];
  return (
    <div className="export-page" data-testid="export-page" role="region" aria-label={tz('Export','导出')} tabIndex={-1} ref={page}>
      <div className={'export-body'+(grid?' grid-mode':'')+(panelHidden?' no-panel':'')+(scope.length<2||stripHidden?' no-strip':'')}
           style={{'--export-width':width+'px'} as React.CSSProperties}>
      <div className="topbar proof-toolbar" data-tauri-drag-region="deep">
        <button className="back-editor" disabled={batch} onClick={()=>setPages({exportOpen:false})}
          aria-label={tz('Back to editor','返回编辑')} title={tz('Back to editor (Esc)','返回编辑 (Esc)')}>
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" aria-hidden><path d="M9 5l-7 7 7 7M3 12h18"/></svg>
          <span>{tz('Back to editor','返回编辑')}</span>
        </button>
        <ExportMenu label={tz('Export range','导出范围')+' · '+scopeLabel+' '+frames.length+' / '+rangeTotal}
          className="scope-field" testId="export-scope" disabled={batch} items={[
            {label:scopeNames.current,selected:rangeMode==='current',run:()=>captureRange('current')},
            {label:scopeNames.selected+' ('+initial.current.length+')',selected:rangeMode==='selected',disabled:!initial.current.length,run:()=>captureRange('selected')},
            {label:scopeNames.all+' ('+total+')',selected:rangeMode==='all',run:()=>captureRange('all')},
            ...(scope.length>1?[null,
              {label:tz('Include all in range','全选当前范围'),disabled:!excluded.length,run:()=>exclude([])},
              {label:tz('Exclude all in range','取消全选'),disabled:!frames.length,run:()=>exclude([...scope])}]:[])
          ]}>
          <span>{scopeLabel}</span><span className="num">{frames.length} / {rangeTotal}</span><Chevron/>
        </ExportMenu>
        {!grid&&r.format!=='di'&&<button className="compare-proof" disabled={batch||!output} aria-pressed={editView}
          title={compareLabel+' (Ctrl+Shift+P)'} aria-label={compareLabel} data-testid="edit-proof" onClick={()=>setEditing(!editing)}>
          <svg aria-hidden viewBox="0 0 20 20" width="16" height="16" fill="none" stroke="currentColor" strokeWidth="1.5"><rect x="2" y="3" width="16" height="14" rx="2"/><path d="M10 3v14H3V3Z" fill="currentColor"/></svg>
          <span>{compareLabel}</span>
        </button>}
        <div className="bar-space" data-tauri-drag-region/>
        {menu.menu}
        <div className="proof-zoom">
        {grid?<input aria-label={tz('Grid size','网格大小')} type="range" min={80} max={260} value={cell} onChange={e=>setCell(+e.target.value)}/>:<>
          <button aria-label={tz('Zoom out','缩小')} title={tz('Zoom out','缩小')} onClick={()=>stepZoom(1/1.5)}><ZoomOut size={17}/></button>
          <ExportMenu label={tz('Zoom','缩放')+' · '+zoomTitle} className="zoom-field"
            items={[0,.5,1,2,4].map(value=>({label:value===1?tz('Actual pixels 100%','实际像素 100%'):zoomLabel(value),selected:zoom===value,run:()=>{if(value!==zoom){rememberCentre();setZoom(value)}}}))}>
            <span>{zoomTitle}</span><Chevron/>
          </ExportMenu>
          <button aria-label={tz('Zoom in','放大')} title={tz('Zoom in','放大')} onClick={()=>stepZoom(1.5)}><ZoomIn size={17}/></button>
        </>}
        </div>
        <div className="proof-modes">
          <button className="btn" aria-pressed={!grid} aria-label={tz('Viewer','查看')} title={tz('Viewer','查看')} onClick={()=>setGrid(false)}>
            <svg viewBox="0 0 20 20" width="17" height="17" fill="none" stroke="currentColor" strokeWidth="1.5"><rect x="2" y="3" width="16" height="14" rx="2"/><path d="m2 14 5-5 3 3 2-2 6 5"/><circle cx="13.5" cy="7.5" r="1"/></svg></button>
          <button className="btn" aria-pressed={grid} aria-label={tz('Grid view','网格')} title={tz('Grid view','网格')} onClick={()=>setGrid(true)}>
            <svg viewBox="0 0 20 20" width="17" height="17" fill="none" stroke="currentColor" strokeWidth="1.5">{[2,12].map(x=>[2,12].map(y=><rect key={x+'-'+y} x={x} y={y} width="6" height="6" rx="1"/>))}</svg></button>
        </div>
        {!grid&&scope.length>1&&<button className="proof-tool" aria-pressed={!stripHidden} data-testid="export-filmstrip" title={tz('Filmstrip','胶片条')} aria-label={tz('Filmstrip','胶片条')} onClick={()=>hideStrip(!stripHidden)}>
          <svg width="16" height="16" viewBox="0 0 16 16" stroke="currentColor" fill="none"><rect x="1" y="2" width="14" height="12" rx="2"/><path d="M1 10h14M6 10v4M10 10v4"/></svg></button>}
        <button className="proof-tool" data-testid="export-panel" aria-expanded={!panelHidden} title={panelHidden?tz('Show export settings','显示导出设置'):tz('Hide export settings','收起导出设置')} aria-label={tz('Export settings','导出设置')} disabled={batch} onClick={()=>hidePanel(!panelHidden)}>
          <svg width="16" height="16" viewBox="0 0 16 16" stroke="currentColor" fill="none"><rect x="1" y="2" width="14" height="12" rx="2"/><path d="M10 2v12"/></svg></button>
        <CaptionButtons/>
      </div>
        <aside className="rail right export-controls" hidden={panelHidden}>
          <div className="rail-grip" role="separator" tabIndex={0} aria-orientation="vertical"
            aria-valuemin={308} aria-valuemax={490} aria-valuenow={width} aria-label={tz('Adjust panel width','调节面板宽度')}
            onDoubleClick={()=>resize(352)}
            onPointerDown={e=>{grip.current={x:e.clientX,width};e.currentTarget.setPointerCapture(e.pointerId)}}
            onPointerMove={e=>{if(grip.current)resize(grip.current.width+grip.current.x-e.clientX)}}
            onLostPointerCapture={()=>{grip.current=null}}
            onKeyDown={e=>{if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();e.stopPropagation();resize(width+(e.key==='ArrowLeft'?4:-4))}}}/>
          <div className="rail-scroll" inert={batch||undefined}>
            <section data-section="exp-recipes" className="section">
              <div className="recipe-heading">
                <strong>{tz('Export recipe','导出配方')}</strong>
                {changed&&<span className="recipe-changed" title={tz('Only used for this export until updated','本次导出使用这些改动，更新配方后才会保存')}>{tz('Modified','已修改')}</span>}
                <ExportMenu label={tz('Recipe actions','配方操作')} className="icon-btn" align="end" testId="recipe-actions-menu" disabled={batch} items={[
                  {label:tz('Save as…','另存为新配方…'),testId:'duplicate-recipe',disabled:invalidPath,run:()=>askName({copy:true,name:copyName()})},
                  {label:tz('New recipe','新建配方'),testId:'new-recipe',run:()=>addRecipe(false)},
                  {label:tz('Duplicate','复制配方'),disabled:invalidPath,run:()=>addRecipe(true)},
                  {label:tz('Rename…','重命名…'),testId:'rename-recipe',run:()=>askName({copy:false,name:r.name})},
                  null,
                  {label:tz('Show recipes in Explorer','在资源管理器中显示配方文件'),run:async()=>{
                    const {appData}=await platform().appPaths();
                    const path=appData+'\\Export\\recipes.json';
                    if(await platform().pathExists(path))await platform().reveal(path);
                    else setProblem(tz('Save a recipe first.','请先保存配方。'));
                  }},
                  {label:tz('Export the print as a .cube LUT…','将相纸导出为 .cube LUT…'),
                    run:()=>void exportCube(params.printStock,params.printStock+'.cube').catch(e=>platform().message('FrameMatter',String(e),'error'))},
                  null,
                  {label:tz('Restore the built-in recipes…','恢复内置配方…'),run:async()=>{
                    if(!await platform().confirm('FrameMatter',tz('Replace saved recipes with defaults?','用内置配方替换现有配方？')))return;
                    draft({});save(DEFAULT_RECIPES);setCurrent(0);localStorage.removeItem('export.last');
                  }},
                  {label:tz('Remove this recipe…','删除配方…'),disabled:recipes.length<=1,danger:true,run:async()=>{
                    if(!await platform().confirm('FrameMatter',tz('Remove this recipe?','删除此配方？')))return;
                    restore();save(recipes.filter((_,i)=>i!==current));setCurrent(0);localStorage.removeItem('export.last');
                  }}
                ]}>
                  <svg aria-hidden width="18" height="16" viewBox="0 0 18 16" fill="currentColor">{[3,9,15].map(x=><circle key={x} cx={x} cy="8" r="1.65"/>)}</svg>
                </ExportMenu>
              </div>
              <ExportMenu className="pill-menu recipe-picker" label={tz('Export recipe','导出配方')+' · '+r.name}
                title={r.name} items={recipeOptions} disabled={batch} testId="recipe-picker"><span>{r.name}</span><Chevron/></ExportMenu>
              {changed&&<div className="recipe-actions">
                <button className="btn" disabled={batch} onClick={restore}>{tz('Revert','恢复配方')}</button>
                <button className="btn" data-testid="save-recipe" disabled={batch||invalidPath} onClick={()=>{save(recipes.map((x,i)=>i===current?r:x));restore()}}>{tz('Update','更新配方')}</button>
              </div>}
              {nameDialog&&<dialog ref={dialog} className="project-name" onClose={()=>askName(null)}>
                <form onSubmit={e=>{
                  e.preventDefault();
                  const name=nameDialog.name.trim();
                  if(!name||batch)return;
                  if(nameDialog.copy)addRecipe(true,name);
                  else {
                    save(recipes.map(x=>x.id===r.id?{...x,name}:x));
                    if(drafts[r.id])edit({name});
                  }
                  dialog.current?.close();
                }}>
                  <label>{nameDialog.copy?tz('Save as','另存为'):tz('Rename','重命名')}
                    <input ref={recipeName} value={nameDialog.name} onChange={e=>askName({...nameDialog,name:e.target.value})}/>
                  </label>
                  <button type="button" className="btn" onClick={()=>dialog.current?.close()}>{tz('Cancel','取消')}</button>
                  <button className="btn primary" disabled={!nameDialog.name.trim()||batch}>{tz('Save','保存')}</button>
                </form>
              </dialog>}
            </section>
            <Section id="exp-location" title={tz('Save to', '保存位置')} foldedNote={locationSummary}>
              <div className="row">
                <span className="row-label">{tz('Folder','文件夹')}</span>
                <ExportMenu label={tz('Folder','文件夹')+' · '+folderLabel} testId="export-folder" title={folderLabel} className="pill-menu fill" disabled={batch} items={[
                  {label:tz('Beside the original','原片所在文件夹'),selected:r.folder.kind==='besideOriginal',run:()=>edit({folder:{kind:'besideOriginal'}})},
                  {label:tz('Choose folder…','选择文件夹…'),selected:r.folder.kind==='fixed',run:()=>void chooseFolder()},
                  {label:tz('Choose at export','导出时选择文件夹'),selected:r.folder.kind==='ask',testId:'ask-folder',run:()=>edit({folder:{kind:'ask'}})},
                  null,
                  {label:tz('Clear subfolder','清除子文件夹'),disabled:!r.subfolder&&!r.unsafeFolder,run:()=>edit({subfolder:'',unsafeFolder:false})},
                  {label:tz('Reveal in Explorer','在资源管理器中显示'),disabled:!canReveal,run:()=>void revealFolder()},
                ]}>
                  <span>{r.folder.kind==='fixed'?(baseName(r.folder.path)||r.folder.path):folderLabel}</span><Chevron/>
                </ExportMenu>
              </div>
              <div className="row">
                <span className="row-label">{tz('Subfolder', '子文件夹')}</span>
                <input className="unit-field" aria-label={tz('Subfolder','子文件夹')} aria-invalid={invalidPath} value={r.subfolder} onChange={(e) => edit({ unsafeFolder:false,subfolder: e.target.value.replace(/[\\/:]/g, '-') })} />
              </div>
              <PillMenu
                label={tz('Existing File', '已有文件')}
                value={r.existing}
                fill
                options={[
                  { value: 'addSuffix', label: tz('Add a number', '自动编号') },
                  { value: 'ask', label: tz('Ask for each file','逐个询问') },
                  { value: 'overwrite', label: tz('Overwrite', '覆盖') },
                  { value: 'skip', label: tz('Keep (skip)', '保留（跳过）') },
                ]}
                onChange={(v) => edit({ existing: v })}
              />
            </Section>
            <Section id="exp-format" title={tz('Format and Size', '格式与尺寸')} foldedNote={outputSummary}>
              <div className="row">
                <span className="row-label">{tz('Format', '文件格式')}</span>
                <PillMenu
                  value={r.format}
                  options={[
                    { value: 'jpeg', label: 'JPEG' },
                    { value: 'png', label: 'PNG' },
                    { value: 'tiff', label: 'TIFF' },
                    { value: 'di', label: 'Digital Intermediate', disabled: !sessionStore.getState().gate.digitalIntermediate },
                  ]}
                  onChange={(v) => edit({ format: v, bitDepth: v==='di'?16:v==='tiff'?r.bitDepth:8 })}
                />
                {r.format==='tiff'?<PillMenu
                  value={r.bitDepth}
                  options={[
                    { value: 8, label: tz('8 bit','8 位') },
                    { value: 16, label: tz('16 bit','16 位') },
                  ]}
                  onChange={(v) => edit({ bitDepth: v })}
                />:<span className="fixed-depth">{r.format==='di'?16:8}{tz(' bit',' 位')}</span>}
              </div>
              {r.format!=='di'&&<PillMenu
                label={tz('Color Space', '色彩空间')}
                value={r.colorSpace}
                fill
                options={[
                  { value: 'sRGB', label: 'sRGB' },
                  { value: 'display-p3', label: 'Display P3' },
                  {value:'adobe-rgb',label:'Adobe RGB (1998)'},{ value: 'prophoto', label: 'ProPhoto RGB' },
                  {value:'rec2020',label:'Rec. 2020'},
                  ...profiles.map(name=>({value:'icc:'+name as typeof r.colorSpace,label:name})),
                  ...(r.colorSpace.startsWith('icc:')&&!profiles.includes(r.colorSpace.slice(4))?[{value:r.colorSpace,label:tz('Missing','缺失')+' · '+r.colorSpace.slice(4)}]:[]),
                ]}
                onChange={(v) => edit({ colorSpace: v })}
              />}
              {r.format==='tiff'&&<>
                <PillMenu label={tz('Compression','压缩')} options={[{value:'lzw',label:'LZW'},{value:'none',label:tz('Uncompressed','无压缩（快速）')}]} value={r.tiffCompression??'none'} onChange={tiffCompression=>edit({tiffCompression})}/>
                <ToggleRow label={tz('Embed preview','嵌入预览页')} on={!!r.embedsPreview} onChange={embedsPreview=>edit({embedsPreview})}/>
              </>}

              {r.format==='jpeg'&&<ScrubSlider label={tz('Quality','图像质量')} value={r.quality} range={[30,100]} zero={95} snap={1} format={v=>v.toFixed(0)} onChange={v=>edit({quality:Math.round(v)})}/>}
              <div className="row output-size">
                <span className="row-label">{tz('Output size','输出尺寸')}</span>
                <PillMenu fill value={r.longEdge?'edge':'original'} options={[{value:'original',label:tz('Original size','原始尺寸')},{value:'edge',label:tz('Long edge','长边')}]}
                  onChange={v=>edit({longEdge:v==='original'?0:Math.max(16,Math.min(60000,currentEdge))})}/>
                {r.longEdge > 0 && <NumberField label={tz('Long edge','长边')} value={r.longEdge} decimals={0} parse={text=>parseLongEdge(text,ceiling)} onCommit={longEdge=>edit({longEdge})} />}
              </div>
              <div className="output-dims">{size&&<><span className="caption num">{size.width} × {size.height} px</span></>}</div>
            </Section>
            <Section id="exp-naming" menu={[
              {label:tz('Original name only','仅原文件名'),onSelect:()=>edit({naming:{...r.naming,tokens:['originalName']}})},
              {label:tz('Select all','全选'),onSelect:()=>edit({naming:{...r.naming,tokens:[...NAME_TOKENS]}})},
              {label:tz('Reset the order','恢复默认顺序'),onSelect:()=>edit({naming:{...r.naming,order:[...NAME_TOKENS]}})},
            ]} foldedNote={r.naming.order.filter(t=>r.naming.tokens.includes(t)).map(t=>TOKEN_LABEL[t]()).join(' + ')} title={tz('File naming', '文件命名')}>
              <div className="row" style={{ flexWrap: 'wrap', gap: 7 }}>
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
              {r.naming.tokens.includes('custom')&&<label className="row">
                <span className="row-label">{tz('Custom text','自定义文字')}</span>
                <input className="unit-field" aria-label={tz('Custom text','自定义文字')} value={r.naming.text??''} onChange={e=>edit({naming:{...r.naming,text:e.target.value}})}/>
              </label>}
              {r.naming.tokens.includes('number')&&<div className="naming-sequence">
                {(['start','digits'] as const).map(k=><label key={k}>
                  {k==='start'?tz('Start','起始值'):tz('Digits','位数')}
                  <input className="unit-field" type="number" min={k==='start'?0:1} max={k==='start'?999999:9} value={r.naming[k]??(k==='start'?1:3)}
                    onChange={e=>edit({naming:{...r.naming,[k]:Math.trunc(Math.min(+e.target.max,Math.max(+e.target.min,+e.target.value)))}})}/>
                </label>)}
              </div>}
              <div className="row">
                <span className="row-label">{tz('Sample', '示例')}</span>
                <span className="caption" style={{ userSelect: 'text' }} data-testid="export-sample">
                  {sample}
                </span>
              </div>
            </Section>

            <Section id="exp-privacy" foldedNote={(options.exif?tz('Keep EXIF','保留相机 EXIF'):tz('Remove EXIF','移除相机 EXIF'))+' · '+privacy} title={tz('Metadata & privacy','元数据与隐私')}>
              {(['exif','date','author','gps'] as const).map((k,i)=><ToggleRow key={k}
                label={tz(['Camera EXIF','Capture date','Creator & copyright','GPS location'][i]!,['相机 EXIF','拍摄日期','作者与版权','GPS 定位'][i]!)}
                on={options[k]} onChange={v=>change({...options,[k]:v})}/>)}
              <p className="caption">{tz('Applies to this export window only. Text can still mention places.','仅本窗口生效。文字描述中仍可能包含地点。')}</p>
            </Section>
            <Section id="exp-advanced" title={tz('Advanced','高级设置')}>
              {r.format==='jpeg'&&<ToggleRow label={tz('Preview JPEG compression','预览 JPEG 压缩效果')} disabled={!hello?.methods?.includes('soft_proof')} on={compression} onChange={simulate}/>}
              <ScrubSlider label={tz('Output sharpening','输出锐化')} value={r.sharpen??0} range={[0,100]} snap={1} disabled={r.format==='di'||params.filmEdge.active||params.dateBack.active||!!params.paperBorder} onChange={sharpen=>edit({sharpen})}/>
              <ToggleRow label={tz('Stop on failure','失败时停止')} on={options.stopOnError} onChange={v=>change({...options,stopOnError:v})}/>
            <PillMenu testId="after-export" label={tz('After export','导出后')} value={r.openWith??'none'}
              options={[
                {value:'none',label:tz('Do nothing','不执行任何操作')},
                {value:'folder',label:tz('Open containing folder','打开所在文件夹')},
                {value:'default',label:tz('Open in default application','使用系统默认应用打开')},
              ]}
              onChange={openWith=>edit({openWith})}/>
              <div className="caption">
                {r.format==='di'?tz('Negative density TIFF, without crop or post grade','底片密度 TIFF，不应用裁剪和显影后调色'):writesEdits
                  ? tz('The file is the canvas’s frame: crop, rotation and Post-Dev included.', '文件即画布上的画面：包含裁剪、旋转与显影后调整。')
                  : tz('This engine writes the print only: the crop, rotation and Post-Dev grade are not in the file.', '此引擎只写入相纸画面：裁剪、旋转与显影后调整不会写入文件。')}
              </div>
            </Section>
            {log.length>0&&<Section id="exp-summary" title={tz('Results','导出结果')}>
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
            </Section>}
          </div>
          <footer className="export-footer">
              {(problem||progress)&&<div role="status" className="caption">
          {problem}
          {progress&&<span data-testid="batch-summary">{progress.done}/{progress.total} · {tz('Written','写入')} {count('written')} · {tz('Skipped','跳过')} {count('skipped')} · {tz('Failed','失败')} {count('failed')}{remaining.length?' · '+tz('Stopped','已停止'):''}</span>}
              </div>}
              <div className="export-summary" title={outputSummary}>{outputSummary}</div>
              <div className="proof-target" title={target}>
                <span>{locationSummary}</span>
                {canReveal&&<button disabled={batch} onClick={()=>void revealFolder()} aria-label={tz('Reveal in Explorer','在资源管理器中显示')} title={tz('Reveal in Explorer','在资源管理器中显示')}>
                  <svg aria-hidden width="16" height="16" viewBox="0 0 20 20" stroke="currentColor" fill="none" strokeWidth="1.5" strokeLinecap="round"><circle cx="8" cy="8" r="5.5"/><path d="m12.5 12.5 5 5"/></svg>
                </button>}
              </div>
              {invalidPath&&<span role="alert" className="path-error">{tz('Check the folder and subfolder name.','请检查保存位置和子文件夹名称。')}</span>}
              {r.existing==='overwrite'&&<span className="path-error">{tz('Matching files will be overwritten after confirmation.','确认导出后将覆盖同名文件。')}</span>}
        {batch ? (
          <button className="btn" data-testid="stop" disabled={stopping} onClick={()=>{stop.current=true;setStopping(true)}}>
            {stopping?tz('Finishing current file…','正在完成当前文件…'):tz('Stop','停止')}
          </button>
        ) : (
          <>
            {retry.length>0&&<button data-testid="retry" className="btn" onClick={()=>void run(true)}>{tz('Retry unfinished','重试未完成项')} ({retry.length})</button>}
            <button className="btn primary" disabled={!frames.length||invalidPath} onClick={() => void run()} data-testid="export-run">
              <TransferGlyph/>{frames.length?tz('Export '+frames.length+(frames.length===1?' photo':' photos'),'导出 '+frames.length+' 张照片'):tz('No selection','未选择照片')}
            </button>
          </>
        )}
          </footer>
        </aside>
        <div className="proof-stage">
        <main className="export-proof">
          <canvas ref={proof} style={{width:actual&&displayed?displayed.width*zoom/ratio:'100%',height:actual&&displayed?displayed.height*zoom/ratio:'100%',flexShrink:0,margin:'auto'}} data-testid="export-proof" />
        </main>
          <div className="proof-caption" data-testid="proof-info" role="status">{editView?tz('Edit view','编辑效果'):previewError||(proofBusy?tz('Updating proof…','正在更新校样…'):preview?
            <>{tz('Output simulation','输出模拟')} · {color}{preview.clipped>0&&<span>{(100*preview.clipped).toFixed(2)}% {tz('at color limits','达到色值边界')}</span>}</>:tz('Canvas preview','画布预览'))}</div>
        </div>
        <aside className="export-strip" style={grid?{gridTemplateColumns:"repeat(auto-fill,minmax(min(100%,"+Math.round(cell*1.4)+"px),1fr))"}:undefined}>
          {scope.map((p) => (
            <div key={p} onContextMenu={e=>menu.show(e,[{label:tz('Show in folder','在文件夹中显示'),run:()=>void platform().reveal(p)}])}
              onDoubleClick={()=>setGrid(false)} onClick={()=>{if(!batch&&!proofBusy)void previewExport(p)}} className={'export-cell' + (p === selection ? ' open' : '')}>
              {/* The whole photograph, turned, the crop under a mask — as the filmstrip (§7.7). */}
              <div className="proof-tile" title={baseName(p)}>
                <Thumb path={p} geometry={p === selection ? geometry : (saved[p] ?? GEOMETRY_DEFAULT)} height={grid?Math.max(200,cell*2):200} />
                {scope.length>1&&<label className="tile-check" onClick={e=>e.stopPropagation()} onDoubleClick={e=>e.stopPropagation()}>
                  <input type="checkbox" data-testid="export-include" disabled={batch} checked={!excluded.includes(p)}
                    aria-label={(excluded.includes(p)?tz('Include ','加入导出 '):tz('Exclude ','取消导出 '))+baseName(p)}
                    onChange={e=>exclude(e.target.checked?excluded.filter(x=>x!==p):[...excluded,p])}/>
                </label>}
              </div>
              <span title={baseName(p)}>{baseName(p)}</span>
            </div>
          ))}
        </aside>
      </div>
    </div>
  );
}
