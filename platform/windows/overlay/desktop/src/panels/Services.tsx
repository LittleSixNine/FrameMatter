import {useEffect,useState} from 'react';
import {invoke} from '@tauri-apps/api/core';
import {PillMenu,ToggleRow,NumberField} from '../controls/controls';
import {tz} from '../i18n';
import {host} from '../host/client';
import {platform,baseName} from '../platform';
import {useSession} from '../state/session';
import {useSettings,settingsStore} from '../state/settings';

interface Cache {
  path:string;bytes:number;resident:number;available:number;peak:number;decodeHits:number;printHits:number;
  misses:number;writes:number;corrupt:number;skipped:number;decodeMs:number;renderMs:number
}
interface Prefs{days:number;mb:number;files:number;level:string}
interface Trace{prefs:Partial<Prefs>;file:string;directory:string;previous:boolean|null;events:number;logs:unknown[]}
const defaults:Prefs={days:14,mb:100,files:30,level:'info'};
const trace=(action:string,options:Partial<Prefs>={})=>invoke<Trace>('trace_settings',{action,options});
const mb=(bytes:number)=>(bytes/1048576).toFixed(1)+' MB';
const settings=()=>settingsStore.getState();
async function report(clear=false){
  const s=settings();
  return (await host().transport.request('develop_cache',{gb:s.developGB,reserve:s.reserveMB,limit:s.workingMB,exceed:s.exceed,clear})).result as unknown as Cache;
}
export function Memory(){
  const st=useSettings(s=>s);
  const supported=useSession(s=>s.hello?.methods?.includes('develop_cache'));
  const [data,setData]=useState<Cache>();
  const [error,setError]=useState('');
  const refresh=(clear=false)=>report(clear).then(d=>{setData(d);setError('')}).catch(e=>setError(String(e)));
  useEffect(()=>{
    if(!supported)return;
    void refresh();
    const timer=setInterval(()=>void refresh(),2000);
    return ()=>clearInterval(timer);
  },[supported,st.developGB,st.reserveMB,st.workingMB,st.exceed]);
  if(!supported)return null;
  const field=(k:'developGB'|'reserveMB'|'workingMB',name:string,max:number)=>
    <label className="row"><span className="row-label">{name}</span><NumberField decimals={0} value={st[k]} onCommit={n=>st.set(k,Math.max(0,Math.min(max,Math.round(n))))}/></label>;
  return <div className="settings-group">
    <h3>{tz('Develop cache','显影缓存')}</h3>
    {error}
    {data&&<>
      <p>{tz('Engine','引擎')} {mb(data.resident)} · {tz('Peak','峰值')} {mb(data.peak)} · {tz('Free','可用')} {mb(data.available)}</p>
      <p>{tz('Disk','磁盘')} {mb(data.bytes)} · {tz('Decode hits','解码命中')} {data.decodeHits} · {tz('Print hits','显影命中')} {data.printHits}</p>
      <p>{tz('Misses','未命中')} {data.misses} · {tz('Writes','写入')} {data.writes} · {tz('Skipped','跳过')} {data.skipped} · {tz('Damaged','损坏')} {data.corrupt}</p>
      <p>{tz('Last decode / render','最近解码 / 渲染')} {data.decodeMs.toFixed(1)} / {data.renderMs.toFixed(1)} ms</p>
    </>}
    {field('developGB',tz('Disk limit (GB)','磁盘上限 (GB)'),500)}
    {field('reserveMB',tz('Reserve (MB)','预留 (MB)'),32768)}
    {field('workingMB',tz('Working set (MB)','工作集上限 (MB)'),262144)}
    <div className="caption">{tz('Zero disk space disables and empties this cache. Zero working limit is unlimited. Limits govern cache allocations.','磁盘上限为零会停用并清空显影缓存。工作集为零表示不限制。内存限制用于判断是否分配缓存。')}</div>
    <ToggleRow label={tz('Allow cache to exceed reserve','允许缓存超出预留')} on={st.exceed} onChange={v=>st.set('exceed',v)}/>
    <button className="btn" disabled={!data?.bytes} onClick={()=>data&&void platform().reveal(data.path)}>{tz('Show cache','查看缓存')}</button>
    <button className="btn" disabled={!data?.bytes} onClick={async()=>{if(await platform().confirm('FrameMatter',tz('Clear cached images?','清空解码和显影缓存？原图与编辑记录会保留。')))await refresh(true)}}>{tz('Empty cache','清空显影缓存')}</button>
  </div>;
}
type Timing = {supported:boolean;enabled:boolean;nodes:{calls:number;name:string;ms:number}[]};
async function timings(enabled?:boolean){
  const reply=await host().transport.request('gpu_timings',enabled===undefined?{}:{enabled});
  return reply.result as unknown as Timing;
}
export function Diagnostics(){
  const [gpu,setGpu]=useState<Timing>();
  async function refresh(enabled?:boolean){
    try{
      const result=await timings(enabled);
      if(enabled!==undefined)settingsStore.getState().set('gpuTimings',result.enabled);
      setGpu(result);
    }catch(e){setStatus(String(e))}
  }
  const [info,setInfo]=useState<Trace>();
  const [status,setStatus]=useState('');
  const [include,setInclude]=useState(false);
  const selection=useSession(s=>s.selection);
  const hello=useSession(s=>s.hello);
  useEffect(()=>{if(hello?.methods?.includes('gpu_timings'))void refresh()},[hello]);
  const prefs={...defaults,...info?.prefs};
  const update=(action:string,patch:Partial<Prefs>={})=>trace(action,patch).then(setInfo).catch(e=>setStatus(String(e)));
  useEffect(()=>{if(platform().kind==='tauri')void update('read')},[]);
  if(platform().kind!=='tauri')return null;
  async function save(){
    try{
      const [bundle,cache,memory,paths]=await Promise.all([trace('bundle'),report(),host().transport.request('memory_report',{}),platform().appPaths()]);
      const file=await invoke<string|null>('workflow_save',{kind:'report',data:{
        version:paths.version,os:paths.os,backend:hello?.backend,engine:hello?.host_version,
        gpu_timings:gpu?.enabled?await timings():undefined,
        cache:{...cache,path:undefined},memory:memory.result,previous:bundle.previous,
        image:include&&selection?baseName(selection):undefined,events:bundle.logs
      }});
      if(file)setStatus(tz('Saved ','已保存 ')+file);
    }catch(e){setStatus(String(e))}
  }
  const row=(key:'days'|'mb'|'files',label:string,min:number,max:number)=>
    <label className="row"><span className="row-label">{label}</span><NumberField value={prefs[key]} decimals={0} onCommit={n=>void update('save',{[key]:Math.max(min,Math.min(max,Math.round(n)))})}/></label>;
  return <div className="settings-group">
    {gpu&&<>
      <ToggleRow label={tz('GPU node timings','GPU 逐节点计时')} on={gpu.enabled} disabled={!gpu.supported}
        reason={tz('No Vulkan timestamps','显卡不支持时间戳')} onChange={v=>void refresh(v)}/>
      {gpu.enabled&&<>
        <button className="btn" onClick={()=>void refresh()}>{tz('Refresh','刷新')}</button>
        <button className="btn" onClick={()=>void refresh(true)}>{tz('Reset timings','清零计时')}</button>
        <div className="caption mono">{gpu.nodes.reduce((sum,row)=>sum+row.ms,0).toFixed(2)} ms</div>
        {gpu.nodes.map(row=><div className="caption mono" key={row.name}>{row.name} × {row.calls} · {row.ms.toFixed(3)} ms</div>)}
      </>}
    </>}
    <h3>{tz('Session logs','会话日志')}</h3>
    {info&&<>
      <div className="caption mono" style={{overflowWrap:'anywhere'}}>{info.directory} / {info.file}</div>
      <p>{tz('Previous session','上次会话')} · {info.previous==null?'—':info.previous?tz('Closed normally','正常退出'):tz('No shutdown record','没有退出记录')}</p>
      <PillMenu label={tz('Level','日志级别')} value={prefs.level} onChange={level=>void update('save',{level})}
        options={['error','info','debug'].map(value=>({value,label:value}))}/>
      {row('days',tz('Days','保留天数'),1,365)}{row('mb',tz('Limit (MB)','容量上限 (MB)'),10,10000)}{row('files',tz('File limit','最多文件数'),1,500)}
      <button className="btn" onClick={()=>void update('choose')}>{tz('Folder…','选择目录…')}</button>
      <button className="btn" onClick={()=>void platform().reveal(info.directory)}>{tz('Reveal','查看目录')}</button>
      <button className="btn" onClick={async()=>{if(await platform().confirm('FrameMatter',tz('Clear session logs?','清空会话日志？')))await update('clear')}}>{tz('Clear','清空日志')}</button>
      <ToggleRow label={tz('Include current filename','诊断包包含当前图片文件名')} on={include} onChange={setInclude}/>
      <button className="btn" onClick={()=>void save()}>{tz('Save diagnostic bundle…','保存诊断包…')}</button>
      <div className="caption">{tz('Local JSON, up to five sessions. No automatic upload.','本地 JSON，最多包含五次会话，不自动上传。')}</div>
    </>}
    <div role="status">{status}</div>
  </div>;
}

type Access={enabled:boolean;exe:string};
export function Agents(){
  const [state,show]=useState<Access>();
  const [note,say]=useState('');
  const update=(enabled?:boolean)=>invoke<Access>('agent_settings',{enabled}).then(show).catch(e=>say(String(e)));
  useEffect(()=>{if(platform().kind==='tauri')void update()},[]);
  const config=JSON.stringify({mcpServers:{FrameMatter:{command:state?.exe,args:['mcp']}}},null,2);
  return <div className="settings-group">
    <h3>{tz('Local automation','本地自动化')}</h3>
    <ToggleRow label={tz('Enable CLI and MCP','允许命令行和 MCP 访问')} on={!!state?.enabled} disabled={!state} onChange={v=>void update(v)}/>
    <p>{tz('Local programs can read and edit photographs and export files. Switching off blocks the next operation.','开启后，本地程序可读取、编辑照片并导出文件。关闭后从下一次调用起拒绝访问。')}</p>
    {state&&<>
      <p>{tz('Command Prompt','命令提示符')}</p><code style={{userSelect:'text',overflowWrap:'anywhere'}}>"{state.exe}" cli --help</code>
      <pre style={{whiteSpace:'pre-wrap',overflowWrap:'anywhere',userSelect:'text'}}>{config}</pre>
      <button className="btn" onClick={()=>void navigator.clipboard.writeText(config).then(()=>say(tz('Copied','已复制'))).catch(()=>say(tz('Select the configuration above to copy','请选中上方配置复制')))}>{tz('Copy MCP configuration','复制 MCP 配置')}</button>
    </>}
    <p role="status">{note}</p>
  </div>
}

export function newerWindows(releases:{tag_name:string;draft?:boolean;prerelease?:boolean;assets?:{name:string}[]}[],current:string){
  const parts=(v:string)=>v.split('.').map(Number);
  const compare=(a:string,b:string)=>{const left=parts(a),right=parts(b);for(let i=0;i<3;i++){const d=(left[i]??0)-(right[i]??0);if(d)return d}return 0};
  return releases.flatMap(r=>{
    const version=/^windows-v(\d+\.\d+(?:\.\d+)?)$/i.exec(r.tag_name)?.[1];
    return version&&!r.draft&&!r.prerelease&&r.assets?.some(x=>/\.(zip|exe|msi)$/i.test(x.name))&&compare(version,current)>0?[version]:[];
  }).sort((a,b)=>compare(b,a))[0];
}
export function Update(){
  const [result,show]=useState(''),[latest,setLatest]=useState(''),[busy,setBusy]=useState(false);
  async function check(){
    setBusy(true);setLatest('');show('');
    try{
      const res=await fetch('https://api.github.com/repos/LittleSixNine/FrameMatter/releases?per_page=100',{credentials:'omit',signal:AbortSignal.timeout(13000)});
      if(!res.ok)throw Error(res.statusText);
      const version=newerWindows(await res.json(),(await platform().appPaths()).version);
      if(version)setLatest(version);else show(tz('No newer Windows release found.','没有找到更新的 Windows 发布版。'));
    }catch{show(tz('Could not check for updates. Try again later.','未能检查更新，请稍后重试。'))}
    finally{setBusy(false)}
  }
  return <div className="settings-group"><h3>{tz('Windows updates','Windows 版本更新')}</h3>
    <button className="btn" disabled={busy} onClick={()=>void check()}>{busy?tz('Checking…','正在检查…'):tz('Check for updates','检查更新')}</button>
    {latest&&<button className="btn" onClick={()=>void platform().openUrl('https://github.com/LittleSixNine/FrameMatter/releases/tag/windows-v'+latest)}>{tz('View release','查看发布页')} {latest}</button>}
    <div role="status">{result}</div>
  </div>
}
