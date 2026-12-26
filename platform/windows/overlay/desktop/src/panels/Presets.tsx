import {useMemo,useState} from 'react';
import {invoke} from '@tauri-apps/api/core';
import {inTauri} from '../host/transport';
import {mergeArchive,capture,editedLook,changed,previewLook,readLooks,standard,type Look,type Scope} from '@shared/looks';
import {applyLook,useSession} from '../state/session';
import {useSettings,settingsStore} from '../state/settings';
import {tz} from '../i18n';
import {LookPreview} from './LookPreview';

import {type Item} from '@shared/fields';
import {FieldScope} from './FieldScope';
import {ClipboardSection} from './LeftRail';
const storage='framematter.windows.looks.v1';
const titles:Record<Scope,[string,string]>={
  filmAndPaper:['Film and paper','胶片与相纸'],exposure:['Exposure','曝光'],whiteBalance:['White balance','白平衡'],
  filmEffects:['Film effects','胶片效果'],printEffects:['Print effects','相纸效果'],scenePlacement:['Scene placement','场景置位'],
  perspective:['RAW perspective','RAW 透视'],rawInterpretation:['RAW interpretation','RAW 解释'],
  secondPhoto:['Include second photo path','包含双重曝光第二张照片路径'],postDev:['Post-development','后期调色'],effects:['Effects · edges, leaks and wear','效果 · 片边、漏光与做旧'],
};
function load(){
  try{return {items:readLooks(localStorage.getItem(storage)??'[]'),bad:false}}
  catch{return {items:[] as Look[],bad:true}}
}
import {isRawPath} from '@shared/whiteBalance';
const active=new Map<string,string>();
export function Presets({creating,onClose}:{creating:boolean;onClose:()=>void}){
  const [library,setLibrary]=useState(load);
  const looks=library.items;
  const [fields,chooseFields]=useState<Item[]>(()=>settingsStore.getState().presetItems);
  function editScope(x:Look){chooseFields(x.items??settingsStore.getState().presetItems);edit(x)}
  const [search,setSearch]=useState('');
  const [star,setStar]=useState(false);
  const [category,setCategory]=useState('');
  const [editing,edit]=useState<Look|null>(null);
  const [menu,openMenu]=useState<Look|null>(null);
  const [removal,remove]=useState(false);
  const [message,say]=useState('');
  const [last,mark]=useState('');
  const sc=useSession(s=>s.sidecar);
  const path=useSession(s=>s.selection);
  const project=useSession(s=>s.projectId);
  const identity=JSON.stringify([project,path]);
  const raw=!!path&&isRawPath(path);
  const sid=useSession(s=>s.engineSession);
  const gate=useSession(s=>s.gate);
  const catalog=useSession(s=>s.catalog);
  const prefs=useSettings(s=>s);
  const count=useSession(s=>s.picked.length);
  const busy=useSession(s=>s.batchExporting);
  const ready=!!path&&!!sid&&!busy;
  const current=looks.find(x=>x.id===(path?active.get(identity):last));
  const categories=[...new Set(looks.map(x=>x.category).filter(Boolean))];
  const targets=useMemo(()=>new Map(looks.map(x=>[x.id,previewLook(x,sc,raw,catalog)])),[looks,sc,raw,catalog]);
  function save(next:Look[]){
    if(library.bad)return false;
    try{localStorage.setItem(storage,JSON.stringify(next));setLibrary({items:next,bad:false});say('');return true}
    catch{say(tz('Cannot save presets','无法保存预设'));return false}
  }
  async function transfer(incoming:boolean){
    try{
      if(incoming){
        const data=await invoke('workflow_open',{kind:'presets'});
        if(data==null)return;
        const existing=load();
        if(existing.bad)throw Error('Invalid library');
        const next=mergeArchive(existing.items,data);
        if(save(next))say(tz('Imported ','已导入 ')+(next.length-existing.items.length));
      }else{
        const data={version:1,looks:looks.map(x=>({...x,settings:capture(x.settings)}))};
        if(await invoke('workflow_save',{kind:'presets',data}))say(tz('Saved','已保存'));
      }
    }catch(e){say(tz('Preset archive failed. ','预设包操作失败。')+String(e))}
  }
  function close(){chooseFields(settingsStore.getState().presetItems);edit(null);openMenu(null);remove(false);onClose();say('')}
  function choose(x:Look){if(path)active.set(identity,x.id);mark(x.id)}
  async function apply(x:Look,batch=false){
    if(!ready)return;
    close();choose(x);say(await applyLook(x,batch));
  }
  function commit(form:HTMLFormElement,copy:boolean){
    const data=new FormData(form);
    let name=String(data.get('name')).trim();
    const items=editing&&!editing.items?undefined:fields;
    const groups=items?[]:data.getAll('scope') as Scope[];
    const id=editing&&!copy?editing.id:crypto.randomUUID();
    if(copy&&name===editing?.name)name+=tz(' Copy',' 副本');
    if(!name||!(items??groups).length||looks.some(x=>x.id!==id&&x.category.trim().toLowerCase()===String(data.get('category')).trim().toLowerCase()&&x.name.toLowerCase()===name.toLowerCase())){
      say(tz('Use a unique name and select at least one group.','请填写不重复的名称并至少选择一项。'));return;
    }
    const x=editedLook({name,id,category:String(data.get('category')).trim(),items,groups},editing,sc,data.has('resample'));
    if(!save(editing&&!copy?looks.map(v=>v.id===id?x:v):[x,...looks]))return;
    choose(x);setSearch('');setStar(false);setCategory('');close();
  }
  const shown=looks.filter(x=>(!star||x.star)&&(!category||category===x.category)&&
    (x.name+' '+x.category).toLowerCase().includes(search.trim().toLowerCase()));
  if(library.bad)return <p role="alert">{tz('Invalid library. Original data retained.','预设库读取失败，已保留原数据。')}</p>;
  return <div className="presets" onKeyDown={e=>{
    if(e.nativeEvent.isComposing || e.nativeEvent.keyCode===229)return;
    if(e.key==='Escape'&&(menu||creating||editing)){e.stopPropagation();e.preventDefault();close()}
  }}>
    <div className="clipboard-controls"><ClipboardSection/></div>
    <input type="search" placeholder={tz('Search presets','搜索预设')} value={search} onChange={e=>setSearch(e.target.value)}/>
    {inTauri()&&<div className="preset-filters">
      <button onClick={()=>void transfer(true)}>{tz('Import presets…','导入预设…')}</button>
      <button disabled={!looks.length} title={tz('Second photo paths excluded','不包含第二张照片路径')} onClick={()=>void transfer(false)}>{tz('Export presets…','导出预设…')}</button>
    </div>}
    <div className="preset-filters">
      <button aria-pressed={!star} onClick={()=>setStar(false)}>{tz('All','全部')}</button>
      <button aria-pressed={star} onClick={()=>setStar(true)}>☆ {tz('Favorites','收藏')}</button>
      <select value={category} onChange={e=>setCategory(e.target.value)} aria-label={tz('Category','分类')}>
        <option value="">{tz('All categories','所有分类')}</option>
        {categories.map(c=><option key={c}>{c}</option>)}
      </select>
    </div>
    {current&&<div className="look-active"><span title={current.name}>{tz('Current preset','当前预设')} · {current.name}{changed(current,sc,raw,catalog)&&tz(' · Modified',' · 已修改')}</span>
      <button className="btn" disabled={!ready} onClick={()=>{say('');editScope(current)}}>{tz('Update','更新')}</button></div>}
    {!shown.length?<div className="empty-looks"><svg width="44" height="44" viewBox="0 0 44 44" fill="none" stroke="currentColor" strokeWidth="3" strokeLinecap="round"><path d="M10 10h24M15 5h14"/><rect x="6" y="15" width="32" height="26" rx="5"/></svg>
      <strong>{looks.length?tz('No matches','没有匹配的预设'):tz('No presets','暂无预设')}</strong>
      {!looks.length&&<span>{tz('Edit a photo, then choose New to save a preset.','调整好照片后，点击「新建」保存为预设。')}</span>}
    </div>:<div className="look-grid" style={prefs.largePreviews?{gridTemplateColumns:"1fr"}:undefined}>{shown.map(x=>{
      const target=targets.get(x.id)!;
      return <div key={x.id} className={current===x?'chosen':''} onContextMenu={e=>{e.preventDefault();openMenu(x)}}>
        <button className="apply-look" disabled={!ready} onClick={()=>void apply(x)}>
          {path&&(!target.params.pair||sid)&&<LookPreview path={path} sc={target} gate={gate} look={x} session={sid??''} scope={x.id+JSON.stringify(x.items??x.groups)}/>}
          <img className="look-badge" alt="" src={catalog.coverURL(target.params.filmStock,prefs)??undefined}/>
          <span>{x.name}</span>
        </button>
        <button className="star" aria-label={tz('Favorite ','收藏 ')+x.name} onClick={()=>save(looks.map(v=>v===x?{...v,star:!v.star}:v))}>{x.star?'★':'☆'}</button>
        <button className="look-more" aria-label={tz('Options ','选项 ')+x.name} onClick={()=>openMenu(x)}>•••</button>
      </div>})}</div>}
    <div className="look-active"><small>{tz(shown.length+' presets',shown.length+' 个预设')}</small>
      {count>1&&current&&<button className="btn" disabled={!ready} onClick={()=>void apply(current,true)}>{tz('Apply to '+count+' photos','应用到 '+count+' 张照片')}</button>}
    </div>
    {!editing&&!creating&&message&&<div role="status">{message}</div>}
    {menu&&!creating&&!editing&&<div className="look-dialog" role="dialog">
      <strong>{menu.name}</strong>
      {removal?<><span>{tz('Delete preset?','删除预设？')}</span><button onClick={()=>{if(save(looks.filter(v=>v!==menu)))close()}}>{tz('Confirm delete','确认删除')}</button></>:<>
        <button disabled={!ready} onClick={()=>{editScope(menu);openMenu(null)}}>{tz('Edit preset','编辑预设')}</button>
        <button disabled={!ready} onClick={()=>void apply(menu,true)}>{tz('Apply to selected photos','应用到选中照片')}</button>
        <button onClick={()=>remove(true)}>{tz('Delete','删除')}</button></>}
      <button onClick={close}>{tz('Cancel','取消')}</button></div>}
    {(creating||editing)&&<form className="look-dialog" role="dialog" onSubmit={e=>{e.preventDefault();commit(e.currentTarget,false)}}>
      <strong>{editing?tz('Edit preset','编辑预设'):tz('Save preset','保存预设')}</strong>
      <input name="name" autoFocus required defaultValue={editing?.name} placeholder={tz('Preset name','预设名称')}/>
      <input name="category" list="categories" defaultValue={editing?.category??category} placeholder={tz('Category','分类 · 可输入新分类')}/>
      <datalist id="categories">{categories.map(c=><option key={c} value={c}/>)}</datalist>
      {editing&&<label><input type="checkbox" name="resample"/>{tz('Replace settings with current adjustments','用当前照片的调整替换预设参数')}</label>}
      <b>{tz('Include adjustments','保存范围')}</b>
      {!editing||editing.items?<FieldScope value={fields} change={chooseFields}/>:(Object.keys(titles) as Scope[]).filter(g=>g!=='rawInterpretation'||editing.groups.includes(g)).map(g=><label key={g}><input name="scope" type="checkbox" defaultChecked={(editing?.groups??standard).includes(g)} value={g}/>{tz(...titles[g])}</label>)}
      <div className="look-actions"><button type="button" onClick={close}>{tz('Cancel','取消')}</button>
        {editing&&<button type="button" disabled={!ready} onClick={e=>commit(e.currentTarget.form!,true)}>{tz('Save as new','另存为')}</button>}
        <button type="submit" disabled={!ready}>{editing?tz('Update preset','更新原预设'):tz('Save','保存')}</button></div>
      {message&&<div role="status">{message}</div>}
    </form>}
  </div>;
}
