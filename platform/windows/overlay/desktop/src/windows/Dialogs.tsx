import {Memory,Diagnostics,Agents,Update,UpdateDot} from "../panels/Services";
// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// Dialogs.tsx — Settings (`Windows/SettingsWindow.swift`, the pages this port
// carries), About (licences: CC BY-SA requires the attribution be visible),
// and the engine-failure dialog.

import * as Dialog from '@radix-ui/react-dialog';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { PillMenu, ToggleRow } from '../controls/controls';
import { t, tz } from '../i18n';
import { host } from '../host/client';
import { platform, type AppPaths } from '../platform';
import { requestPrint, setPages, useSession, sessionStore } from '../state/session';
import {cardUsage,emptyCardDisk} from '../state/cardDisk';
import { INTERFACE_SCALES, PREVIEW_EDGES, settingsStore, useSettings, SETTINGS_DEFAULT } from '../state/settings';


function Frame({ open, onClose, title, children, actions, testId, onEscape }: { open: boolean; onClose: () => void; title: string; children: React.ReactNode; actions?: React.ReactNode; testId?: string; onEscape?: (event: KeyboardEvent) => void }) {
  return (
    <Dialog.Root open={open} onOpenChange={(o) => !o && onClose()}>
      <Dialog.Portal>
        <Dialog.Overlay className="dialog-overlay" />
        <Dialog.Content onEscapeKeyDown={onEscape} className="dialog" data-testid={testId} aria-describedby={undefined}>
          <Dialog.Title asChild>
            <h2>{title}</h2>
          </Dialog.Title>
          {children}
          <div className="dialog-actions">
            {actions}
            <Dialog.Close asChild>
              <button className="btn primary">{tz('Done', '完成')}</button>
            </Dialog.Close>
          </div>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}

import {thumbs} from '../state/thumbs';
import {trimCache} from '../state/thumbDisk';
import {pages,type Settings} from '../state/settings';
import {FieldScope} from '../panels/FieldScope';
import {invoke as workflowInvoke} from '@tauri-apps/api/core';
import {portable,validatePrefs,validFolder} from '../state/workflow';
import {readLooks} from '@shared/looks';
import {chord} from './keys';
import {commands,labelFor,normalizeKeys} from '@shared/shortcuts';
const pageIcons:Record<Settings['settingsPage'],string>={
 general:'M3 6h6m4 0h8M3 12h12m4 0h2M3 18h3m4 0h11M9 4v4m6 2v4m-9 2v4',
 appearance:'M3 4h18v16H3zM3 9h18M9 9v11',
 projects:'M3 5h7l2 3h9v12H3z', rendering:'M4 4h16v16H4zM4 16l5-6 4 4 3-3 4 5M15 7h1',
 covers:'M3 4h18v16H3zM7 4v16M17 4v16M3 9h4m10 0h4M3 15h4m10 0h4',
 presets:'M3 7l9-4 9 4-9 4zM3 12l9 4 9-4M3 17l9 4 9-4',
 export:'M12 15V3M7 8l5-5 5 5M4 14v6h16v-6',
 memory:'M6 6h12v12H6zM9 3v3m6-3v3M9 18v3m6-3v3M3 9h3m-3 6h3m12-6h3m-3 6h3',
 storage:'M3 14l3-9h12l3 9v5H3zM3 14h18M6 16.5h1',
 shortcuts:'M2 5h20v14H2zM6 9h1m4 0h1m4 0h1M6 12h1m4 0h1m4 0h1M8 15h8',
 agents:'M12 3v4M4 7h16v13H4zM8 12v2m8-2v2M2 11v5m20-5v5',
 diagnostics:'M2 12h5l3-8 4 16 3-8h5',
 about:'M12 3a9 9 0 1 1 0 18 9 9 0 0 1 0-18M12 11v5m0-9v.4'
};
const labels:Record<Settings['settingsPage'],[string,string,string]> = {
 general:['General','常规','language 语言 update 更新'],appearance:['Interface','界面布局','zoom 缩放 reset 重置'],
 projects:['Projects','项目与导入','resume 首页 续开 remove 移除'],rendering:['Rendering','编辑与显影','film preview 模拟拍摄 预览 数字中间片 grain 颗粒 光晕 耀光 halation'],
 covers:['Film covers','胶片封面','artwork'],presets:['Presets & sync','预设与同步','scope 范围'],
 export:['Export','导出','GPS EXIF author 隐私 版权 日期'],memory:['Memory','性能与缓存','cache disk 硬盘 磁盘 缩略图'],
 storage:['Storage','存储与数据','backup 备份 路径'],shortcuts:['Shortcuts','快捷键','keyboard 键盘'],
 agents:['Agents','自动化与智能体','CLI MCP permissions 权限'],diagnostics:['Diagnostics','诊断与日志','gpu log'],about:['About','关于','license version 版本 许可']
};
// Search sections directly so a result can land below the fold.
type SectionLink={page:Settings['settingsPage'];anchor:string;title:string};
const sections:[Settings['settingsPage'],string,string,string,string][]=[
 ['general','language','Language','语言','english 简体中文'],
 ['general','updates','Updates','版本更新','检查 update'],
 ['appearance','appearance','Interface','界面缩放','reset 重置 scale'],
 ['appearance','layout','Editor layout','编辑器布局','panel 面板 胶片条'],
 ['appearance','view','Canvas and filmstrip','画布与胶片条','thumbnail 缩略图 hud 处理提示 滚轮 zoom wheel 中心'],
 ['projects','projects','Projects','项目管理','autosave 自动保存'],
 ['projects','imports','Import photos','照片导入','重复 duplicates 选中 移除 递归 子目录 继续 resume'],
 ['rendering','new','New photos','新照片默认设置','film paper 胶片 相纸 preset 预设 模拟拍摄'],
 ['rendering','preview','Preview','预览','快速 fast'],
 ['rendering','effects','Film effects','胶片效果','grain 颗粒 光晕 耀光 glare halation'],
 ['rendering','di','Digital Intermediate','数字中间片','di'],
 ['export','recipe','New recipes','新建配方','folder 文件夹'],
 ['export','privacy','Metadata and privacy','元数据与隐私','exif gps 位置 版权 作者 日期'],
 ['memory','develop','Develop cache','显影缓存','位置 disk cache path 目录'],
 ['memory','cards','Preset previews','预设预览','disk 硬盘 磁盘 缓存'],
 ['memory','thumbs','Thumbnail cache','缩略图缓存','disk 硬盘 磁盘'],
 ['diagnostics','logs','Session logs','会话日志','trace log 诊断包'],
];
function searchPages(text:string):SectionLink[]{
  const q=text.trim().toLowerCase();
  return pages.flatMap(page=>{
    const results=q?sections.filter(([p,...terms])=>p===page&&terms.join(' ').toLowerCase().includes(q)):[];
    if(results.length)return results.map(([,anchor,en,zh])=>({page,anchor,title:tz(en,zh)}));
    const [en,zh]=labels[page];
    return labels[page].join(' ').toLowerCase().includes(q)?[{page,anchor:'',title:tz(en,zh)}]:[];
  });
}
import {resets} from '../state/resetPages';
function updatePreviewSize(value:number){
 const prefs=settingsStore.getState();
 if(prefs.previewLongEdge===value)return;
 prefs.set('previewLongEdge',value);
 const sid=sessionStore.getState().engineSession;
 if(!sid)return;
 void host().setParams(sid,{preview_long_edge:value}).then(()=>{
   if(sessionStore.getState().engineSession===sid)return requestPrint();
 }).catch(e=>{
   if(sessionStore.getState().engineSession!==sid)return;
   if(settingsStore.getState().previewLongEdge===value)settingsStore.getState().set('previewLongEdge',prefs.previewLongEdge);
   sessionStore.setState({lastError:String(e)});
 });
}

export function SettingsDialog() {
  const open = useSession((s) => s.settingsOpen);
  const [query,search]=useState('');
  const scroll=useRef<HTMLDivElement>(null);
  const offsets=useRef<Partial<Record<Settings['settingsPage'],number>>>({});
  const [target,highlight]=useState('');
  function selectPage(link:SectionLink) {
    highlight(link.anchor);
    set('settingsPage',link.page);
    search('');
  }
  const [shortcutError,setShortcutError]=useState('');
  const matches=searchPages(query);
  useEffect(()=>{
   if(!open)return;
   const find=(e:KeyboardEvent)=>{if(e.ctrlKey&&e.key==='f'){e.preventDefault();document.getElementById('find-settings')?.focus()}};
   window.addEventListener('keydown',find);return ()=>window.removeEventListener('keydown',find);
  },[open]);


  const catalog=useSession(s=>s.catalog);
  const [msg,say]=useState('');
  const [folder,changeFolder]=useState('');
  const [looks,setLooks]=useState<ReturnType<typeof readLooks>>([]);
  useEffect(()=>{if(open){
    changeFolder(settingsStore.getState().newFolder);
    try{setLooks(readLooks(localStorage.getItem('framematter.windows.looks.v1')??'[]'))}catch{setLooks([])}
  }},[open]);
  async function transfer(load:boolean){
   try{
    if(load){
      const data=await workflowInvoke('workflow_open');if(data===null)return;
      const values=validatePrefs(data);
      if(!await platform().confirm('FrameMatter',tz('Apply these workflow preferences?','应用导入的工作偏好？')))return;
      for(const k of Object.keys(values) as (keyof Settings)[])set(k,values[k] as never);
      changeFolder(settingsStore.getState().newFolder);
    }else if(!await workflowInvoke('workflow_save',{kind:'preferences',data:portable(st)}))return;
    say(tz('Done','完成'));
   }catch(e){say(String(e))}
  }
  const page = useSettings((s) => s.settingsPage);
  useLayoutEffect(()=>{
    const body=scroll.current;
    if(!body || !open)return;
    if(!target){body.scrollTop=offsets.current[page]??0;return}
    const match=body.querySelector<HTMLElement>('[data-anchor="'+target+'"]');
    const region=match?.closest<HTMLElement>('.settings-group')??match??body.firstElementChild;
    if(!region)return;
    region.scrollIntoView({block:'start'});
    region.classList.add('preference-target');
    const timer=window.setTimeout(()=>{offsets.current[page]=body.scrollTop;highlight('')},1600);
    return ()=>{window.clearTimeout(timer);region.classList.remove('preference-target')};
  },[page,open,target]);
  const st = useSettings((s) => s);
  const hello = useSession((s) => s.hello);
  const hostState = useSession((s) => s.hostState);
  const gate = useSessionGate();
  const [paths, setPaths] = useState<AppPaths | null>(null);
  const [diag, setDiag] = useState<string>('');
  useEffect(() => {
    if (open) {
      void platform().appPaths().then(setPaths);
      void host()
        .diagnostics()
        .then((d) => setDiag(JSON.stringify(d, null, 1)))
        .catch(() => {});
    }
  }, [open]);
  const [bytes,setBytes]=useState(0);
  useEffect(()=>{if(open&&page==='memory')void trimCache().then(setBytes).catch(()=>setBytes(-1))},[open,page,st.diskMB]);
  const set = settingsStore.getState().set;
  return (
    <Frame open={open} onClose={() => {search('');highlight('');setPages({ settingsOpen: false })}}
        onEscape={event=>{
          // Radix observes Escape on document capture, before NumberField can cancel its draft.
          if(event.isComposing||event.keyCode===229||event.target instanceof HTMLInputElement&&event.target.classList.contains('unit-field')){
            event.preventDefault();return
          }
          if(query){event.preventDefault();search('')}
        }} title={tz('Settings', '设置')} testId="settings">
      <div className="preferences-layout">
      <aside className="preferences-sidebar">
      <input id="find-settings" type="search" aria-label={tz('Search settings','搜索设置')}
        onKeyDown={event=>{
          if(event.key!=='Enter'||event.nativeEvent.isComposing||event.keyCode===229)return;
          event.preventDefault();
          if(query.trim()&&matches[0])selectPage(matches[0]);
        }} placeholder={tz('Search settings · Ctrl+F','搜索设置 · Ctrl+F')} value={query} onChange={e=>search(e.target.value)}/>
      <nav className="tabs" aria-label={tz('Settings','设置')}>
        {!matches.length&&<p>{tz('No matching settings','未找到设置')}</p>}
        {matches.map(link=><button key={link.page+link.anchor} data-page={link.page} aria-current={page===link.page&&!query?'page':undefined}
          className={page===link.page&&!query?'on':''} onClick={()=>selectPage(link)}>
          <svg aria-hidden viewBox="0 0 24 24"><path d={pageIcons[link.page]}/></svg>
          <span>{link.title}{link.anchor&&<small>{tz(labels[link.page][0],labels[link.page][1])}</small>}</span>
          {link.page==='general'&&(!link.anchor||link.anchor==='updates')&&<UpdateDot/>}
        </button>)}
      </nav>
      </aside>
      <main className="preferences-content">
      <h3 className="preferences-title">{tz(labels[page][0],labels[page][1])}</h3>
      <div key={page} ref={scroll} onScroll={e=>{offsets.current[page]=e.currentTarget.scrollTop}}
           className="dialog-body" data-page={page}>
        {page==='about'&&<button className="btn" onClick={()=>setPages({settingsOpen:false,aboutOpen:true})}>FrameMatter {paths?.version} · {tz('About and licenses','关于和许可')}</button>}
        {page==='storage'&&<div className="settings-group" style={{overflowWrap:'anywhere',userSelect:'text'}}>
          <PillMenu label={tz('Automatic backups per project','每个项目保留的自动备份')} options={[0,1,3,5,10,30].map(value=>({value,label:value?String(value):tz('Off','关闭')}))} value={st.automaticCopies} onChange={v=>set('automaticCopies',v)}/>
          <small>{tz('Back up after saving on close or quit. Turning this off preserves existing copies.','关闭项目或退出时，保存成功后备份。关闭自动备份会保留已有副本。')}</small>
          {platform().kind==='tauri'&&<><div className="settings-actions"><button className="btn" onClick={()=>void transfer(false)}>{tz('Export preferences','导出工作偏好')}</button>
          <button className="btn" onClick={()=>void transfer(true)}>{tz('Import preferences','导入工作偏好')}</button></div><p role="status">{msg}</p></>}
          <LibraryUsage/><p>{paths?.appData}</p><p>{paths?.sidecars}</p></div>}
        {page==='shortcuts'&&<>
          <p>{tz('Focus a shortcut and press a letter, optionally with Ctrl or Shift. Backspace resets it.','点选快捷键，按字母键，可搭配 Ctrl 或 Shift。退格键恢复默认。')}</p>
          <div role="status" style={{color:'var(--accent)',minHeight:20}}>{shortcutError}</div>
          {Object.entries(commands).map(([id,[key,en,zh]])=><label key={id} className="key-binding">
           {tz(en,zh)}
           <input readOnly data-command={id} value={labelFor(key,st.keys)} style={{width:135,textAlign:'center'}}
            onFocus={()=>setShortcutError('')} onKeyDown={e=>{
             if(e.nativeEvent.isComposing||e.nativeEvent.keyCode===229||e.key==='Tab'||e.key==='Escape'||['Shift','Alt','Control','Meta'].includes(e.key))return;
             e.stopPropagation();e.preventDefault();
             if(e.repeat)return;
             try{
              if(e.metaKey||e.getModifierState('AltGraph'))throw Error();
              set('keys',normalizeKeys({...st.keys,[id]:e.key==='Backspace'?key:chord(e)}));
              setShortcutError('');
             }catch{setShortcutError(tz('Shortcut in use, reserved or unsupported.','该组合已占用、被系统保留或不支持。'))}
            }}/>
          </label>)}
        </>}
        {page==='appearance'&&<>
          <div className="settings-group" data-anchor="layout">
          <h3>{tz('Editor layout','编辑器布局')}</h3>
          <ToggleRow label={tz('Remember panels and filmstrip','记住面板和胶片条状态')} on={st.rememberLayout} onChange={v=>set('rememberLayout',v)}/>
          {!st.rememberLayout&&<>
            <PillMenu label={tz('Startup panel','启动面板')} value={st.initialInspector} onChange={v=>set('initialInspector',v)}
              options={(['presets','preDev','film','postDev','effects'] as const).map((value,i)=>({value,label:tz(['Presets','Pre-development','Film','Post-development','Effects'][i]!,['预设','显影前','胶片','显影后','效果'][i]!)}))}/>
            <ToggleRow label={tz('Collapse filmstrip on startup','启动时收起胶片条')} on={st.initialStripCollapsed} onChange={v=>set('initialStripCollapsed',v)}/>
          </>}
          </div>
          <div className="settings-group" data-anchor="view">
          <h3>{tz('Canvas and filmstrip','画布与胶片条')}</h3>
          <ToggleRow label={tz('Processing indicator','画布处理提示')} on={st.hud} onChange={v=>set('hud',v)}/>
          <ToggleRow label={tz('Show exposure activity','曝光处理提示')} disabled={!st.hud} on={st.exposureHUD} onChange={v=>set('exposureHUD',v)}/>
          <ToggleRow label={tz('Keep zoom','切图保持缩放')} on={st.keepZoom} onChange={v=>set('keepZoom',v)}/>
          <ToggleRow label={tz('Keep center','保持画面中心')} disabled={!st.keepZoom} on={st.keepCenter} onChange={v=>set('keepCenter',v)}/>
          <PillMenu label={tz('Thumbnail height','缩略图高度')} value={st.stripHeight} options={[72,110,144].map(value=>({value,label:value+' px'}))} onChange={v=>set('stripHeight',v)}/>
          <PillMenu label={tz('Thumbnail gap','缩略图间距')} value={st.stripGap} options={[4,9,16].map(value=>({value,label:value+' px'}))} onChange={v=>set('stripGap',v)}/>
          <ToggleRow label={tz('Show file names on hover','悬停显示文件名')} on={st.stripTips} onChange={v=>set('stripTips',v)}/>
          <ToggleRow label={tz('Reverse zoom wheel','反转滚轮缩放方向')} on={st.reverseWheel} onChange={v=>set('reverseWheel',v)}/>
        </div>
          </>}
        {page==='projects'&&<>
         <div className="settings-group" data-anchor="projects">
          <h3>{tz('Projects','项目管理')}</h3>
          <PillMenu label={tz('Project order','项目排序')} value={st.projectOrder} options={[
            {value:'modified',label:tz('Last modified','最近修改')},
            {value:'created',label:tz('Date created','创建时间')},
            {value:'name',label:tz('Project name','项目名称')},
          ]} onChange={v=>set('projectOrder',v)}/>
          <ToggleRow label={tz('Use last edited photo as cover','使用最近编辑的照片作为封面')} on={st.latestCover} onChange={v=>set('latestCover',v)}/>
          <PillMenu label={tz('Autosave','自动保存')} options={[0,5,15,30].map(value=>({value,label:value?value+' s':'500 ms'}))} value={st.autoSave} onChange={v=>set('autoSave',v)}/>
         </div>
          <div className="settings-group" data-anchor="imports">
          <h3>{tz('Import photos','照片导入')}</h3>
          <ToggleRow label={tz('Open first online photo','打开首张在线照片')} on={st.first} onChange={v=>set('first',v)}/>
         <ToggleRow label={tz('Select single additions','选中单张新增照片')} on={st.selectNew} onChange={v=>set('selectNew',v)}/>
         <ToggleRow label={tz('Include subfolders in folder picker','选择文件夹时包含子目录')} on={st.recursive} onChange={v=>set('recursive',v)}/>
         <ToggleRow label={tz('Warn about duplicates','提示重复照片')} on={st.warnDuplicate} onChange={v=>set('warnDuplicate',v)}/>
         <ToggleRow label={tz('Resume last project','继续上次项目')} on={st.resume} onChange={v=>set('resume',v)}/>
         <ToggleRow label={tz('Confirm removal','移除前询问')} on={st.confirmRemoval} onChange={v=>set('confirmRemoval',v)}/>
        </div>
          </>}
        {page==='presets'&&<>
          <div className="settings-group" data-anchor="presets">
          <h3>{tz('Preset options','预设选项')}</h3>
          <ToggleRow label={tz('Large previews','大预览')} on={st.largePreviews} onChange={v=>set('largePreviews',v)}/>
          <h3>{tz('New presets','新建预设')} · {st.presetItems.length}</h3><FieldScope value={st.presetItems} change={v=>set('presetItems',v)}/>
          <h3>{tz('Sync','同步')} · {st.syncItems.length}</h3><FieldScope value={st.syncItems} change={v=>set('syncItems',v)}/>
        </div>
          </>}
        {page==='export'&&<>
          <div className="settings-group" data-anchor="recipe">
          <h3>{tz('New recipes','新建配方')}</h3>
          <label>{tz('New recipe folder','新配方子文件夹')} <input value={folder} onChange={e=>{const value=e.target.value;changeFolder(value);if(validFolder(value))set('newFolder',value)}}/></label>
          {!validFolder(folder)&&<p role="alert">{tz('Invalid folder. Previous name retained.','名称无效，保留上次有效值。')}</p>}
          </div>
          <div className="settings-group" data-anchor="privacy"><h3>{tz('Metadata & privacy','元数据与隐私')}</h3>
          {(['exif','date','author','gps','stopOnError'] as const).map((k,i)=><ToggleRow key={k} label={tz(['Camera EXIF','Capture date','Creator & copyright','GPS location','Stop on failure'][i]!,['相机 EXIF','拍摄日期','作者与版权','GPS 定位','失败时停止'][i]!)} on={st[k]} onChange={v=>set(k,v)}/>)}
          </div>
        </>}
        {page==='rendering'&&<>
          <div className="settings-group" data-anchor="new">
          <h3>{tz('New photos','新照片默认设置')}</h3>
          <PillMenu label={tz('New photo film','新图胶片')} value={st.film} options={catalog.films.map(x=>({value:x.id,label:x.name}))} onChange={v=>{set('film',v);set('paper','')}}/>
          <PillMenu label={tz('New photo paper','新图相纸')} value={st.paper} options={[{value:'',label:tz('Automatic','自动')},...catalog.papers.filter(x=>!!x.monochrome===!!catalog.stock(st.film)?.monochrome).map(x=>({value:x.id,label:x.name}))]} disabled={catalog.isPositive(st.film)} onChange={v=>set('paper',v)}/>
          <PillMenu label={tz('Apply preset','自动套用预设')} value={st.preset} options={[{value:'',label:tz('None','无')},...looks.map(x=>({value:x.id,label:x.name}))]} onChange={v=>set('preset',v)}/>
        <ToggleRow label={tz('Simulate capture on new photos','新图默认模拟拍摄')} on={st.simulate} onChange={v=>set('simulate',v)}/>
          </div>
        </>}
        {page==='agents'&&<Agents/>}
        {page==='diagnostics'&&<ToggleRow label={tz('Write a job log beside exports','在导出文件旁写入任务日志')} on={st.jobLog} onChange={v=>set('jobLog',v)}/>}
        {page==='covers'&&<Covers/>}
        {page==='memory'&&<><Memory/><CardSettings/></>}
        {page==='diagnostics'&&<Diagnostics/>}
        {page==='memory'&&<div className="settings-group">
          <h3 data-anchor="thumbs" data-keywords="disk 硬盘 磁盘 缩略图">{tz('Thumbnail cache','缩略图缓存')}</h3>
          <PillMenu label={tz('In memory','内存张数')} value={st.thumbLimit} options={[64,256,1024].map(value=>({value,label:String(value)}))} onChange={v=>{set('thumbLimit',v);thumbs.trim()}}/>
          <PillMenu label={tz('Disk limit','磁盘上限')} value={st.diskMB} options={[0,128,512,2048].map(value=>({value,label:value+' MB'}))} onChange={v=>set('diskMB',v)}/>
          <p>{thumbs.count} {tz('in memory','张驻留内存')} · {bytes<0?tz('Disk cache unavailable','磁盘缓存不可用'):(bytes/1048576).toFixed(2)+' MB'}</p>
          <button className="btn" disabled={bytes<0} onClick={async()=>{if(await platform().confirm('FrameMatter',tz('Clear thumbnails?','清除缩略图？')))void trimCache(true).then(setBytes).catch(()=>setBytes(-1))}}>{tz('Clear disk thumbnails','清空磁盘缩略图')}</button>
        </div>}
        {page === 'general' && (
          <>
            <div className="settings-group">
              <h3 data-anchor="language">{t('setLanguage')}</h3>
              <PillMenu
                label={t('setLanguage')}
                value={st.language}
                options={[
                  { value: 'system', label: t('languageFollowSystem') },
                  { value: 'english', label: 'English' },
                  { value: 'simplifiedChinese', label: '简体中文 (zh-Hans)' },
                ]}
                onChange={(v) => set('language', v)}
                testId="language"
              />
              <div className="caption">{t('setLanguageCaption')}</div>
            </div>
          </>)}
        {page==='general'&&<Update/>}
        {page==='appearance'&&(<>
            <div className="settings-group">
              <h3 data-anchor="appearance">{t('setInterface')}</h3>
              <PillMenu label={t('setScale')} value={st.interfaceScale} options={INTERFACE_SCALES.map((s) => ({ value: s, label: `${s} %` }))} onChange={(v) => set('interfaceScale', v)} />
              <div className="row">
                <button
                  className="btn"
                  onClick={async() => {
                    if(!await platform().confirm('FrameMatter',tz('Reset layout?','重置布局？')))return;
                    for (const k of ['leftCollapsed', 'rightCollapsed', 'filmstripCollapsed', 'leftWidth', 'rightWidth', 'collapsedSections','sectionHeights'] as const) set(k, SETTINGS_DEFAULT[k] as never);
                  }}
                >
                  {t('setResetLayout')}
                </button>
              </div>
            </div>
          </>
        )}
        {page === 'rendering' && (
          <>
            <div className="settings-group">
              <h3 data-anchor="preview">{tz('Preview', '预览')}</h3>
              <ToggleRow label={tz('Fast stock preview','快速相纸预览')} on={st.fastPaper} onChange={v=>set('fastPaper',v)}/>
              <PillMenu
                label={tz('Preview', '预览')}
                value={st.previewLongEdge}
                options={PREVIEW_EDGES.map((e) => ({ value: e, label: `${e} px` }))}
                onChange={v=>updatePreviewSize(v)}
              />
              <div className="caption">
                {tz(
                  "The resolution every interactive edit renders at. The frame's own resolution is rendered separately once an edit settles, so this trades responsiveness while dragging against nothing in the finished picture.",
                  '每次交互编辑的渲染分辨率。编辑停下后会另外按照片本身的分辨率渲染，所以这里只是拖动时的流畅度，与最终画面无关。',
                )}
              </div>
            </div>
            <div className="settings-group">
              <h3 data-anchor="effects" data-keywords="grain 颗粒 光晕 耀光 halation">{tz('Film effects', '胶片效果')}</h3>
              <ToggleRow
                label={tz('Crop re-maps the frame', '裁剪重新映射画幅')}
                on={st.importMapCrop??st.recalculateEffectsAfterCrop}
                onChange={v=>set('importMapCrop',v)}
              />
              <div className="caption">{tz('New imports only. Whether cropping changes the physical scale of grain, halation and glare. Off — the default, and the physically true answer — the crop shows less of the same negative.', '仅用于新导入的照片。裁剪是否改变颗粒、光晕与耀光的物理尺度。关闭（默认，也是物理上正确的做法）时，裁剪只是看到同一张负片的更小部分。')}</div>
              <ToggleRow label={tz('Decouple effects', '分离效果强度')} on={st.decoupleEffects} onChange={(v) => set('decoupleEffects', v)} />
              <div className="caption">{tz('Show a strength for each film effect beside its switch. The strengths belong to the frame: turning this off hides the sliders and changes no picture.', '在每个胶片效果的开关旁显示强度滑块。强度属于照片本身：关闭此项只会隐藏滑块，不会改变任何画面。')}</div>
            </div>
            <div className="settings-group">
              <h3 data-anchor="di">{tz('Digital Intermediate', '数字中间片')}</h3>
              <ToggleRow
                label={tz('Blue compensation · new imports only', '蓝紫色偏移修正 · 仅限新导入')}
                on={st.importBlue??st.diBlueCompensation}
                disabled={!gate.digitalIntermediate}
                reason={tz('The Digital Intermediate is not available with this engine yet.', '此引擎暂不支持数字中间片。')}
                onChange={v=>set('importBlue',v)}
              />
            </div>
          </>
        )}
        {page === 'diagnostics' && (
          <>
            <div className="settings-group">
              <h3>{tz('This session', '本次会话')}</h3>
              <div className="caption">
                {tz('App', '应用')}: {paths?.version ?? '—'} · {paths?.os ?? ''}
                <br />
                {tz('Engine', '引擎')}: {hello ? `${hello.host_version} — ${hello.build_info}` : hostState.phase}
                <br />
                GPU: {hello?.backend?.device_name ?? '—'} ({hello?.backend?.api ?? '—'}) · {tz('Render core', '渲染核心')}: {String(hello?.capabilities?.backend?.render_core ?? '—')}
                <br />
                {tz('Not available here', '此处不可用')}: {(hello?.capabilities?.backend?.unsupported_features as string[] | undefined)?.join(', ') || '—'}
              </div>
            </div>
            <div className="settings-group">
              <h3>{tz('Logs and settings', '日志与设置')}</h3>
              <div className="caption mono">
                {tz('Logs', '日志')}: {paths?.logs}
                <br />
                {tz('Sidecars', '设置文件')}: {paths?.sidecars}
              </div>
              <div className="row" style={{ gap: 8 }}>
                <button className="btn" onClick={() => paths && void platform().reveal(paths.logs)}>
                  {tz('Show logs', '显示日志')}
                </button>
                <button className="btn" onClick={() => paths && void platform().reveal(paths.sidecars)}>
                  {tz('Show sidecars', '显示设置文件')}
                </button>
                <button className="btn" onClick={() => void host().restart()}>
                  {tz('Restart engine', '重启引擎')}
                </button>
              </div>
            </div>
            <div className="settings-group">
              <h3>{tz('Engine host', '引擎进程')}</h3>
              <div className="mono" style={{ maxHeight: 180, overflow: 'auto' }}>
                {diag}
              </div>
            </div>
          </>
        )}
        {resets[page]&&<button className="btn page-reset" onClick={async()=>{
         if(await platform().confirm('FrameMatter',tz('Reset this page?','恢复本页默认设置？'))){
           for(const k of resets[page]!){
             if(k==='previewLongEdge')updatePreviewSize(SETTINGS_DEFAULT.previewLongEdge);
             else set(k,SETTINGS_DEFAULT[k] as never);
           }
           if(page==='export')changeFolder(SETTINGS_DEFAULT.newFolder);
         }
        }}>{tz('Reset page','重置本页')}</button>}
      </div>
      </main>
      </div>
    </Frame>
  );
}

function useSessionGate() {
  return useSession((s) => s.gate);
}

export function AboutDialog() {
  const open = useSession((s) => s.aboutOpen);
  const [texts, setTexts] = useState<{ name: string; body: string }[]>([]);
  const [paths, setPaths] = useState<AppPaths | null>(null);
  useEffect(() => {
    if (!open) return;
    void platform().appPaths().then(setPaths);
    void Promise.all(
      ['FrameMatter-GPL-3.0.txt', 'Profiles-and-LUTs-CC-BY-SA-4.0.txt', 'README.txt'].map(async (name) => {
        try {
          const r = await fetch('assets/licenses/' + name);
          return { name, body: r.ok ? await r.text() : '' };
        } catch {
          return { name, body: '' };
        }
      }),
    ).then(setTexts);
  }, [open]);
  return (
    <Frame open={open} onClose={() => setPages({ aboutOpen: false })} title="FrameMatter" testId="about">
      <div className="dialog-body">
        <p>
          Windows Build 2 · {tz('Version', '版本')} {paths?.version ?? '0.2.0'} — {tz('film and print emulation built on the spektrafilm engine.', '基于 spektrafilm 引擎的胶片与相纸模拟。')}
        </p>
        <p className="caption">
          {tz(
            'Based on SpektraLab by Hanze Qiu, using the spektrafilm model and profiles by Andrea Volpato.',
            '基于 Hanze Qiu 的 SpektraLab，使用 Andrea Volpato 的 spektrafilm 模型与配置。',
          )}
        </p>
        <p className="caption">
          {tz(
            'FrameMatter is free software under the GNU GPL, version 3 or later. The film and paper profiles are licensed CC BY-SA 4.0; their attribution follows.',
            'FrameMatter 是依据 GNU GPL 第 3 版或更新版本发布的自由软件。胶片与相纸的特性数据依据 CC BY-SA 4.0 授权，署名如下。',
          )}
        </p>
        {texts.map((x) => (
          <details key={x.name}>
            <summary>{x.name}</summary>
            <div className="mono" style={{ maxHeight: 200, overflow: 'auto' }}>
              {x.body || tz('(not bundled in this build)', '（此版本未附带）')}
            </div>
          </details>
        ))}
      </div>
    </Frame>
  );
}

/** The engine failed to start or keeps dying: say so, in words, with the log tail. */
export function HostFailure() {
  const st = useSession((s) => s.hostState);
  const [detailOpen, setDetailOpen] = useState(false);
  const [tail, setTail] = useState<string>('');
  const failed = st.phase === 'failed';
  useEffect(() => {
    if (!failed) return;
    // The host's own stderr: where a driver says what it could not do.
    void host()
      .diagnostics()
      .then((d) => setTail(((d as { stderr_tail?: string[] }).stderr_tail ?? []).join('\n')))
      .catch(() => {});
  }, [failed]);
  if (st.phase === 'restarting')
    return (
      <div className="host-banner" role="status">
        {tz('The engine stopped and is being restarted…', '引擎已停止，正在重启…')}
      </div>
    );
  if (st.phase !== 'failed') return null;
  const detail = tail || st.detail || '';
  const vulkan = /vulkan|\bvk|no .*device|GPU/i.test(st.reason + ' ' + detail);
  return (
    <Dialog.Root open>
      <Dialog.Portal>
        <Dialog.Overlay className="dialog-overlay" />
        <Dialog.Content className="dialog" data-testid="host-failure" aria-describedby={undefined}>
          <Dialog.Title asChild>
            <h2>{tz('The render engine could not start', '渲染引擎无法启动')}</h2>
          </Dialog.Title>
          <div className="dialog-body">
            <p>{st.reason}</p>
            {vulkan && (
              <p className="caption">
                {tz(
                  'FrameMatter renders on the GPU through Vulkan. Make sure a Vulkan driver is installed for your graphics card (on Linux: mesa-vulkan-drivers or your vendor’s driver; on Windows: the latest driver from your GPU vendor), then restart the engine.',
                  'FrameMatter 通过 Vulkan 在 GPU 上渲染。请确认已为显卡安装 Vulkan 驱动（Linux：mesa-vulkan-drivers 或厂商驱动；Windows：显卡厂商的最新驱动），然后重启引擎。',
                )}
              </p>
            )}
            {detail && (
              <details open={detailOpen} onToggle={(e) => setDetailOpen((e.target as HTMLDetailsElement).open)}>
                <summary>{tz('Engine log', '引擎日志')}</summary>
                <div className="mono" style={{ maxHeight: 220, overflow: 'auto' }}>
                  {detail}
                </div>
              </details>
            )}
          </div>
          <div className="dialog-actions">
            <button className="btn" onClick={() => void platform().appPaths().then((p) => platform().reveal(p.logs))}>
              {tz('Show logs', '显示日志')}
            </button>
            <button className="btn primary" onClick={() => void host().restart()}>
              {tz('Restart engine', '重启引擎')}
            </button>
          </div>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}

import {project} from '../state/projects';
function LibraryUsage(){
 const [info,setInfo]=useState<{path:string;projects:number;backups:number;removed:number;logs:string}>();
 const [issue,fail]=useState('');
 useEffect(()=>{
  let stale=false;
  void Promise.all([project<{path:string;projects:number;backups:number;removed:number}>('usage'),workflowInvoke<{directory:string}>('trace_settings',{action:'read',options:{}})])
    .then(([data,log])=>{if(!stale)setInfo({...data,logs:log.directory})}).catch(e=>{if(!stale)fail(String(e))});
  return ()=>{stale=true};
 },[]);
 return <>
  {issue&&<div role="alert">{tz('Storage unavailable. Check the project folder.','容量暂不可用，请检查项目目录。')} {issue}</div>}
  {info&&<>
    <p data-testid="project-space">{tz('Projects','项目')} {info.projects.toLocaleString()} B · {tz('Backups','备份')} {info.backups.toLocaleString()} B · {tz('Removed','已移除')} {info.removed.toLocaleString()} B</p>
    {[info.path,info.logs].map(path=><button key={path} className="btn" style={{whiteSpace:'normal',overflowWrap:'anywhere'}} onClick={()=>void platform().reveal(path).catch(e=>fail(String(e)))}>{tz('Reveal','查看')} · {path}</button>)}
  </>}
 </>
}
function Covers(){
  const c=useSession(s=>s.catalog);
  const prefs=useSettings(s=>s);
  const [query,search]=useState(''),[brand,choose]=useState(''),[type,filter]=useState(''),[custom,only]=useState(false);
  const maker=(name:string)=>name.trim().split(/\s+/)[0]!;
  const rows=c.films.filter(f=>(!brand||maker(f.name)===brand)&&(!custom||!!prefs.artwork[f.id])&&
    (!type||type===(f.monochrome?'mono':f.use))&&f.name.toLowerCase().includes(query.trim().toLowerCase()));
  return <div className="settings-group cover-library">
    <div className="cover-filters">
      <input type="search" aria-label={tz('Find a film','搜索胶片名称')} data-testid="cover-search" placeholder={tz('Find a film','搜索胶片名称')} value={query} onChange={e=>search(e.target.value)}/>
      <select aria-label={tz('Brand','品牌')} value={brand} onChange={e=>choose(e.target.value)}><option value="">{tz('All brands','全部品牌')}</option>
        {[...new Set(c.films.map(f=>maker(f.name)))].sort().map(name=><option key={name}>{name}</option>)}</select>
      <select aria-label={tz('Type','类型')} value={type} onChange={e=>filter(e.target.value)}>
        <option value="">{tz('All types','全部类型')}</option><option value="still">{tz('Still','彩色摄影')}</option>
        <option value="cine">{tz('Cinema','电影')}</option><option value="mono">{tz('B&W','黑白')}</option></select>
    </div>
    <div className="cover-options">
      <label><input type="checkbox" data-testid="custom-covers" checked={custom} onChange={e=>only(e.target.checked)}/>{tz('Custom only','仅自定义')}</label>
      <label><input type="checkbox" checked={prefs.alternate} onChange={e=>prefs.set('alternate',e.target.checked)}/>{tz('Prefer alternate covers','优先使用第二版封面')}</label>
      <button className="btn" onClick={async()=>{if(await platform().confirm('FrameMatter',tz('Restore all covers?','恢复所有默认封面？'))){prefs.set('alternate',false);prefs.set('artwork',{})}}}>{tz('Restore cover defaults','恢复默认封面')}</button>
    </div>
    {!rows.length&&<p role="status" className="caption">{tz('No films match these filters.','没有符合筛选条件的胶片。')}</p>}
    {rows.map(f=><div key={f.id} className="cover-row">
      <img width="48" height="44" alt="" src={c.coverURL(f.id,prefs)??undefined}/><span>{f.name}</span>
      <select aria-label={f.name} value={prefs.artwork[f.id]??''} onChange={e=>prefs.set('artwork',{...prefs.artwork,[f.id]:e.target.value})}>
        <option value="">{tz('Follow default','跟随默认')}</option>
        {c.covers.get(f.id)?.map(v=><option key={v.id} value={v.id}>{v.title}</option>)}
      </select>
    </div>)}
  </div>;
}

function CardSettings(){
  const prefs=useSettings(s=>s);
  const limit=prefs.cardGB;
  const [stats,show]=useState<{used:number;capacity:number}|null>();
  const [busy,lock]=useState(false);
  useEffect(()=>{
    let live=true;
    const update=()=>cardUsage().then(r=>{if(live)show(r)}).catch(()=>{if(live)show(null)});
    void update();
    const clock=setInterval(()=>void update(),30000);
    return ()=>{live=false;clearInterval(clock)};
  },[limit]);
  return <div className="settings-group">
    <h3 data-anchor="cards" data-keywords="preset 预设 预览 磁盘 缓存">{tz('Preset previews','预设预览')}</h3>
    <PillMenu label={tz('Preset preview limit','预设预览上限')} value={limit}
      options={Array.from({length:10},(_,i)=>({value:i+1,label:(i+1)+' GB'}))}
      onChange={n=>prefs.set('cardGB',n)}/>
    <p role="status">{stats===null?tz('Cache unavailable','缓存不可用'):stats?
      tz('Used','已用')+' '+(stats.used/1e6).toFixed(2)+' MB · '+tz('Current limit','当前上限')+' '+(stats.capacity/1e9).toFixed(2)+' GB':'…'}</p>
    <p className="caption">{tz('Stored separately from filmstrip thumbnails. The limit is reduced automatically when free space is low.','与胶片条缩略图分开存储。磁盘剩余空间不足时，实际上限会自动降低。')}</p>
    <button type="button" className="btn" disabled={busy} onClick={async()=>{
      if(!await platform().confirm('FrameMatter',tz('Clear cached previews? Your presets and edits will be kept.','清空预设预览缓存？预设和编辑记录会保留。')))return;
      lock(true);
      try{show(await emptyCardDisk())}catch{show(null)}finally{lock(false)}
    }}>{tz('Clear preset previews','清空预设预览缓存')}</button>
  </div>;
}
