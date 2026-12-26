import {ProjectHomeBackground} from './ProjectHomeBackground';
import homeTitle from './project-title.png';
import '../styles/projects.css';
import {CaptionButtons} from './TopBar';
import {UpdateDot} from '../panels/Services';
import {useActionMenu} from '../controls/controls';
import {sessionStore,setPages,createFromSelection} from '../state/session';
import {useEffect,useRef,useState} from 'react';
import {project,type Recent} from '../state/projects';
import {checkpoint,switchProject,removePicked,useSession,openPaths} from '../state/session';
import {platform,baseName} from '../platform';
import {tz} from '../i18n';
import {useSettings} from '../state/settings';
import {host} from '../host/client';
import {rgbaToURL} from '../state/frames';
import {inTauri} from '../host/transport';

function Cover({path}:{path:string}){
 const [url,setURL]=useState<string>();
 const anchor=useRef<HTMLSpanElement>(null);
 useEffect(()=>{
   let cancelled=false,link:string|null=null;
   const observer=new IntersectionObserver(entries=>{
     if(!entries.some(e=>e.isIntersecting)||cancelled)return;
     observer.disconnect();
     void host().thumbnail(path,720).then(img=>rgbaToURL(img,720)).then(src=>{
       if(!src)return;
       if(cancelled)URL.revokeObjectURL(src);
       else{link=src;setURL(src)}
     }).catch(()=>{ /* An offline project can still be opened. */ });
   });
   if(anchor.current)observer.observe(anchor.current);
   return ()=>{cancelled=true;observer.disconnect();if(link)URL.revokeObjectURL(link)};
 },[path]);
 return <span ref={anchor} className="cover-image">
   {url&&<img src={url} title={baseName(path)} alt={tz('Project cover','项目封面')} style={{width:'100%',height:'100%',objectFit:'cover'}}/>}
 </span>
}

type Audit={id:string;title?:string;error?:string;offline?:string[];changed?:string[];unreadable?:string[]};

function relative(stamp:number){
 const seconds=Math.max(0,(Date.now()-stamp)/1000);
 const formatter=new Intl.RelativeTimeFormat(tz('en','zh-CN'),{numeric:'auto'});
 for(const [unit,length] of [['year',31536000],['month',2592000],['day',86400],['hour',3600],['minute',60]] as const){
   if(seconds>=length)return formatter.format(-Math.floor(seconds/length),unit);
 }
 return tz('Just now','刚刚');
}
const show=(homeOpen:boolean)=>sessionStore.setState({homeOpen,showingOriginal:false});
const stack=<svg width="48" height="48" viewBox="0 0 48 48" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round">
 <rect x="6" y="14" width="36" height="28" rx="4"/><path d="M10 10h28M15 6h18M6 36l10-10 8 8 5-5 13 11"/><circle cx="31" cy="22" r="3"/></svg>;
export function Projects(){
 const open=useSession(s=>s.homeOpen);
 const importError=useSession(s=>s.lastError);
 const [query,search]=useState('');
 const [manage,tools]=useState(false);
 const [renaming,edit]=useState<Recent|null>(null);
 const [checks,review]=useState<Audit[]|null>(null);
 const [name,rename]=useState(''),[list,update]=useState<Recent[]>([]),[error,fail]=useState(''),[busy,lock]=useState(false);
 const [backups,setBackups]=useState(false),[removed,setRemoved]=useState(false);
 const batch=useSession(s=>s.batchExporting);
 const prefs=useSettings(s=>s);
 const id=useSession(s=>s.projectId),offline=useSession(s=>s.offline);
 const selected=useSession(s=>s.selection);

 const menu=useActionMenu();
 const page=useRef<HTMLElement>(null);

 const fetching=useRef(0);
 async function refresh(){
   const request=++fetching.current;
   const records=await project<Recent[]>('list');
   if(request===fetching.current)update(records);
 }
 useEffect(()=>{
   const present=(management=false)=>{
     show(true);search('');edit(null);tools(management);review(null);fail('');setBackups(false);setRemoved(false);
   };
   const manageProject=()=>{if(!batch&&!busy)present(true)};
   const home=async()=>{
     if(batch||busy||sessionStore.getState().discardPending)return;
     lock(true);
     try{
       if(sessionStore.getState().projectId)await switchProject(null);
       else await checkpoint();
       if(!sessionStore.getState().projectId)present();
     }catch(e){sessionStore.setState({status:String(e)})}
     finally{lock(false)}
   };
   const create=async()=>{
     if(batch||busy)return;
     lock(true);
     try{await createFromSelection(await platform().pickFiles(tz('Choose photos','选择照片')))}
     catch(e){fail(String(e));sessionStore.setState({status:String(e)})}
     finally{lock(false)}
   };
   window.addEventListener('framematter-new',create);
   window.addEventListener('framematter-home',home);
   window.addEventListener('framematter-manage',manageProject);
   return ()=>{
     window.removeEventListener('framematter-new',create);
     window.removeEventListener('framematter-home',home);
     window.removeEventListener('framematter-manage',manageProject);
   };
 },[batch,busy]);
 useEffect(()=>{
   if(!open||!inTauri())return;
   page.current?.focus();
   void refresh().catch(e=>fail(String(e)));
 },[open,id]);
 if(!open||!inTauri())return null;
 async function run(fn:()=>Promise<unknown>,enter=false){
   if(busy||batch)return;
   lock(true);fail('');
   try{
     await fn();
     if(enter)show(false);
     else await refresh();
   }catch(e){fail(String(e))}finally{lock(false)}
 }
 const visible=list.filter(r=>!!r.removed===removed&&r.backup===backups);
 if(prefs.projectOrder==='created')visible.sort((a,b)=>(b.created??b.modified)-(a.created??a.modified));
 if(prefs.projectOrder==='name')visible.sort((a,b)=>(a.title??'').localeCompare(b.title??'',undefined,{numeric:true}));
 const cover=(r:Recent)=>prefs.latestCover?r.cover:r.firstCover??r.cover;
 const matches=visible.filter(r=>!query.trim()||r.title?.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase()));
 const openCard=(r:Recent)=>run(async()=>{
   if(r.group){
     await checkpoint();const ids=await project<string[]>('restore_all',r.id);await switchProject(ids[0]!);
   }else await switchProject(r.backup?await project<string>('restore',r.id):r.id);
 },true);
 function actions(r:Recent){
   if(r.removed)return [
     {label:tz('Restore','恢复'),run:()=>void run(()=>project('unarchive',r.id))},
     {label:tz('Move to Recycle Bin…','移到回收站…'),run:()=>void run(async()=>{
       if(await platform().confirm('FrameMatter',tz('Move “'+r.title+'” to the Recycle Bin? Originals and backups are kept.','将“'+r.title+'”移到回收站？原片和备份不受影响。')))await project('recycle',r.id);
     })}];
   if(r.backup)return [{label:r.group?tz('Restore copies','全部恢复为副本'):tz('Restore copy','恢复为副本'),run:()=>void openCard(r)}];
   return [
    {label:tz('Open Project','打开项目'),run:()=>void openCard(r)},
    {label:tz('Rename…','重命名…'),run:()=>{edit(r);rename(r.title)}},
    {label:tz('Duplicate','复制项目'),run:()=>void run(async()=>{await checkpoint();await project('copy',r.id)})},
    {label:tz('Show in Explorer','在资源管理器中显示'),run:()=>void run(async()=>{
      const paths=await platform().appPaths();
      await platform().reveal(paths.sidecars.replace(/[^/\\]+$/,'Projects')+'\\'+r.id+'.json');
    })},
    {label:tz('Remove project…','移除项目…'),run:()=>void run(async()=>{
      if(!await platform().confirm('FrameMatter',tz('Move “'+r.title+'” to Removed? Originals are kept.','将“'+r.title+'”移入“已移除”？原片会保留。')))return;
      if(id===r.id)await switchProject(null);
      await project('archive',r.id);
    })}];
 }
 const pick=()=>run(async()=>createFromSelection(await platform().pickFiles(tz('Choose photos','选择照片'))));
 const heading=removed?tz('Removed','已移除'):backups?tz('Backups','备份'):tz('Recent projects','最近项目');
 return <main ref={page} tabIndex={-1} aria-label={tz('Projects','项目')} className="project-home" data-testid="project-home">
  <ProjectHomeBackground/>
  <header className="home-titlebar" data-tauri-drag-region="deep"><CaptionButtons/></header>
  <fieldset className="project-inner" disabled={busy||batch}>
   <div className="home-title"><img src={homeTitle} alt="FrameMatter" draggable={false}/>
    <button className="new-project" onClick={()=>void pick()}><span aria-hidden>＋</span>{tz('New Project','新建项目')}</button>
   </div>
   <div className="home-heading">
    <h2>{heading}</h2><span>{visible.length}</span>
    {(removed||backups)&&<button className="btn" onClick={()=>{setRemoved(false);setBackups(false);search('')}}>{tz('Recent projects','最近项目')}</button>}
    <div style={{flex:1}}/>
    {(!!visible.length||!!query)&&<label className="project-search"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5"><circle cx="6.5" cy="6.5" r="5"/><path d="M10 10l5 5"/></svg>
     <input type="search" aria-label={tz('Search projects','搜索项目')} placeholder={tz('Search projects','搜索项目')} value={query} onChange={e=>search(e.target.value)}/>
    </label>}
    <button className="home-more" aria-expanded={manage} aria-label={tz('Project management','项目管理')} onClick={()=>tools(!manage)}>•••</button>
   </div>
   {manage&&<div className="home-tools">
    <button className="btn" onClick={()=>run(async()=>{const dir=await platform().pickFolder(tz('New project from folder','从文件夹新建项目'));if(dir)await createFromSelection([dir],dir)})}>{tz('New from folder…','从文件夹新建…')}</button>
    <button className="btn" onClick={()=>{edit(null);rename('');document.querySelector<HTMLDialogElement>('.project-name')?.showModal()}}>{tz('Empty project…','新建空项目…')}</button>
    <button className="btn" onClick={()=>show(false)}>{tz('Editor','进入编辑器')}</button>
    <button className="btn" onClick={()=>{setBackups(true);setRemoved(false);tools(false);search('')}}>{tz('Backups','备份')}</button>
    <button className="btn" onClick={()=>{setBackups(false);setRemoved(true);tools(false);search('')}}>{tz('Removed','已移除')}</button>
   {list.some(r=>!r.backup&&!r.removed)&&<button className="btn" onClick={()=>run(async()=>{
     await checkpoint();await project('backup_all');
   })}>{tz('Back up all projects','备份全部项目')}</button>}
   {id&&<div style={{display:"flex",gap:8,flexWrap:"wrap"}}><button className="btn" onClick={()=>run(async()=>{const paths=await platform().pickFiles(tz('Append','追加照片'));if(paths.length){await openPaths(paths);show(false)}})}>{tz('Append','追加照片')}</button>
   <button className="btn" onClick={()=>run(removePicked,true)}>{tz('Remove selected','移除所选')}</button>
   <button className="btn" onClick={()=>run(()=>checkpoint(true))}>{tz('Back up','备份项目')}</button>
   <button className="btn" onClick={()=>run(()=>switchProject(null))}>{tz('Close project','关闭项目')}</button></div>}
   {id&&selected&&!selected.endsWith('.spektrapair')&&!offline.includes(selected)&&
     <button className="btn" onClick={()=>run(async()=>{
       await checkpoint();await project('cover',id,selected);
     })}>{tz('Set current photo as cover','将当前照片设为项目封面')}</button>}
   {id&&offline.length>0&&<button className="btn" onClick={()=>run(async()=>{
     const folder=await platform().pickFolder(tz('Locate missing originals','选择原片所在文件夹'));
     if(!folder)return;
     await checkpoint();
     const result=await project<{linked:number}>('relink_folder',id,folder);
     if(!result.linked)throw Error(tz('No matching originals. Select a file below to relink individually.','没有找到匹配的原片，请在下方逐张关联。'));
     await switchProject(id,true);
     if(result.linked<offline.length)throw Error(tz(
       'Relinked '+result.linked+' photos. Choose the remaining files below.',
       '已关联 '+result.linked+' 张，请在下方逐张关联其余原片。'));
   })}>{tz('Relink from folder','从文件夹批量关联')} · {offline.length}</button>}
   {id&&offline.map(from=><button key={from} className="btn" onClick={()=>run(async()=>{
     const [to]=await platform().pickFiles(baseName(from));if(!to)return;
     await checkpoint();await project('relink',id,{from,to});await switchProject(id,true);
   })}>{tz('Relink','重新关联')} · {baseName(from)}</button>)}
   {list.some(r=>!r.backup&&!r.removed)&&<button className="btn" data-testid="project-audit" onClick={()=>void run(async()=>review(await project<Audit[]>('audit')))}>{tz('Check saved projects','检查已保存的项目')}</button>}
   {checks&&<div role="status" data-testid="audit-result" style={{maxHeight:150,overflow:'auto',overflowWrap:'anywhere'}}>
    {checks.map(row=><div key={row.id}>{row.title||row.id} · {row.error?tz('Damaged or unreadable','损坏或无法读取')+' · '+row.error:
      row.offline?.length||row.changed?.length||row.unreadable?.length?<details>
       <summary>{tz('Source issues','原片异常')} · {(row.offline?.length??0)+(row.changed?.length??0)+(row.unreadable?.length??0)}</summary>
       {row.offline?.map(p=><div key={p}>{tz('Offline','离线')} · {p}</div>)}
       {row.changed?.map(p=><div key={p}>{tz('Changed','内容有变')} · {p}</div>)}
       {row.unreadable?.map(p=><div key={p}>{tz('Unreadable','无法读取')} · {p}</div>)}
      </details>:tz('OK','正常')}</div>)}
   </div>}
   </div>}
   {(error||importError)&&<div role="alert">{error||importError}</div>}
   {matches.length?<div className="project-scroll"><div className="project-grid">
    {matches.map(r=><article key={r.id} className="project-card" onContextMenu={e=>{if(!r.error&&!busy)menu.show(e,actions(r))}}>
     <button className="project-cover" disabled={!!r.error||!!r.removed} aria-label={tz('Open ','打开 ')+r.title} onClick={()=>openCard(r)}>
      {stack}{cover(r)&&<Cover key={cover(r)} path={cover(r)!}/>}
     </button>
     <div className="project-meta" onDoubleClick={()=>{if(!r.error&&!r.removed)void openCard(r)}}>
      <div><strong title={r.title}>{r.error??(r.group?tz('All projects','全部项目'):r.title)}</strong>
       <small>{!r.error&&(r.group?tz(r.count+' projects',r.count+' 个项目'):tz(r.count+' photos · '+(r.edited??0)+' edited',r.count+' 张 · 已编辑 '+(r.edited??0)+' 张'))}
        <time title={new Date(r.modified).toLocaleString()}>{relative(r.modified)}</time></small></div>
      {!r.error&&<button className="home-more" aria-label={tz('More ','更多 ')+r.title} aria-haspopup="menu" onDoubleClick={e=>e.stopPropagation()} onClick={e=>menu.show(e,actions(r))}>•••</button>}
     </div>
    </article>)}
   </div></div>:<div className="home-empty">{stack}
    {query?<strong>{tz('No matching projects','未找到匹配的项目')}</strong>:removed||backups?<strong>{removed?tz('No removed projects','没有已移除的项目'):tz('No backups yet','还没有备份')}</strong>:<>
    <strong>{tz('Drop photos or a folder here','将照片或文件夹拖到这里')}</strong>
    <span>{tz('Edits are saved automatically in each project. Originals stay in place.','每个项目独立保存编辑进度，原片留在原位置。')}</span>
    <button className="btn" onClick={()=>void pick()}>{tz('Choose Photos…','选择照片…')}</button></>}
   </div>}
   <footer><button onClick={()=>setPages({settingsOpen:true})}><svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7"><path d="M9 3l1-2h4l1 3 2 1 3-.4 2 4-2 2v3l2 2-2 4-3-.6-2 1-1 3h-4l-1-3-2-1-3 .6-2-4 2-2v-3l-2-2 2-4L7 5z"/><circle cx="12" cy="12" r="4"/></svg>{tz('Settings','设置')}<UpdateDot/></button>
    {!!visible.length&&<span>{tz('Drop photos or a folder to create a project','拖入照片或文件夹即可新建项目')}</span>}
    <label><input type="checkbox" checked={prefs.resume} onChange={e=>prefs.set('resume',e.target.checked)}/>{tz('Reopen last project at launch','启动时继续上次项目')}</label>
   </footer>
  </fieldset>
  <dialog className="project-name" ref={el=>{if(el&&renaming&&!el.open)el.showModal()}} onClose={()=>edit(null)}>
    <form onSubmit={e=>{e.preventDefault();const text=name.trim();if(!text||busy)return;
     e.currentTarget.closest('dialog')?.close();
     void run(async()=>{
      if(!renaming){await switchProject(await project<string>('new','',text));return}
      await checkpoint();await project('rename',renaming.id,text);if(renaming.id===id)sessionStore.setState({projectTitle:text});
     },!renaming)}}>
     <strong>{renaming?tz('Rename project','重命名项目'):tz('New Project','新建项目')}</strong>
     <input autoFocus value={name} aria-label={tz('Project name','项目名称')} onChange={e=>rename(e.target.value)}/>
     <button type="button" className="btn" onClick={e=>e.currentTarget.closest('dialog')?.close()}>{tz('Cancel','取消')}</button>
     <button className="btn primary" disabled={!name.trim()||busy}>{tz('Save','保存')}</button>
    </form>
  </dialog>
  {menu.menu}
 </main>
}
