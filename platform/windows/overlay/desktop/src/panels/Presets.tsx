import {useMemo,useState} from 'react';
import {capture,changed,projectLook,readLooks,standard,type Look,type Scope} from '@shared/looks';
import {applyLook,useSession} from '../state/session';
import {useSettings} from '../state/settings';
import {tz} from '../i18n';
import {LookPreview} from './LookPreview';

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
const active=new Map<string,string>();
export function Presets({creating,onClose}:{creating:boolean;onClose:()=>void}){
  const [library,setLibrary]=useState(load);
  const looks=library.items;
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
  const sid=useSession(s=>s.engineSession);
  const gate=useSession(s=>s.gate);
  const catalog=useSession(s=>s.catalog);
  const prefs=useSettings(s=>s);
  const count=useSession(s=>s.picked.length);
  const busy=useSession(s=>s.batchExporting);
  const ready=!!path&&!!sid&&!busy;
  const current=looks.find(x=>x.id===(path?active.get(path):last));
  const categories=[...new Set(looks.map(x=>x.category).filter(Boolean))];
  const targets=useMemo(()=>new Map(looks.map(x=>[x.id,projectLook(x,sc)])),[looks,sc]);
  function save(next:Look[]){
    if(library.bad)return false;
    try{localStorage.setItem(storage,JSON.stringify(next));setLibrary({items:next,bad:false});say('');return true}
    catch{say(tz('Cannot save presets','无法保存预设'));return false}
  }
  function close(){edit(null);openMenu(null);remove(false);onClose();say('')}
  function choose(x:Look){if(path)active.set(path,x.id);mark(x.id)}
  async function apply(x:Look,batch=false){
    if(!ready)return;
    close();choose(x);say(await applyLook(x,batch));
  }
  function commit(form:HTMLFormElement,copy:boolean){
    const data=new FormData(form);
    let name=String(data.get('name')).trim();
    const groups=data.getAll('scope') as Scope[];
    const id=editing&&!copy?editing.id:crypto.randomUUID();
    if(copy&&name===editing?.name)name+=tz(' Copy',' 副本');
    if(!name||!groups.length||looks.some(x=>x.id!==id&&x.category.trim().toLowerCase()===String(data.get('category')).trim().toLowerCase()&&x.name.toLowerCase()===name.toLowerCase())){
      say(tz('Use a unique name and select at least one group.','请填写不重复的名称并至少选择一项。'));return;
    }
    const x:Look={name,id,category:String(data.get('category')).trim(),star:editing?.star??false,groups,settings:capture(sc,groups.includes('secondPhoto'))};
    if(!save(editing&&!copy?looks.map(v=>v.id===id?x:v):[x,...looks]))return;
    choose(x);setSearch('');setStar(false);setCategory('');close();
  }
  const shown=looks.filter(x=>(!star||x.star)&&(!category||category===x.category)&&
    (x.name+' '+x.category).toLowerCase().includes(search.trim().toLowerCase()));
  if(library.bad)return <p role="alert">{tz('Invalid library. Original data retained.','预设库读取失败，已保留原数据。')}</p>;
  return <div className="presets" onKeyDown={e=>{
    if(e.key==='Escape'&&(menu||creating||editing)){e.stopPropagation();e.preventDefault();close()}
  }}>
    <div className="clipboard-controls"><ClipboardSection/></div>
    <input type="search" placeholder={tz('Search presets','搜索预设')} value={search} onChange={e=>setSearch(e.target.value)}/>
    <div className="preset-filters">
      <button aria-pressed={!star} onClick={()=>setStar(false)}>{tz('All','全部')}</button>
      <button aria-pressed={star} onClick={()=>setStar(true)}>☆ {tz('Favorites','收藏')}</button>
      <select value={category} onChange={e=>setCategory(e.target.value)} aria-label={tz('Category','分类')}>
        <option value="">{tz('All categories','所有分类')}</option>
        {categories.map(c=><option key={c}>{c}</option>)}
      </select>
    </div>
    {current&&<div className="look-active"><span title={current.name}>{tz('Current preset','当前预设')} · {current.name}{changed(current,sc)&&tz(' · Modified',' · 已修改')}</span>
      <button className="btn" disabled={!ready} onClick={()=>{say('');edit(current)}}>{tz('Update','更新')}</button></div>}
    {!shown.length?<div className="empty-looks"><svg width="44" height="44" viewBox="0 0 44 44" fill="none" stroke="currentColor" strokeWidth="3" strokeLinecap="round"><path d="M10 10h24M15 5h14"/><rect x="6" y="15" width="32" height="26" rx="5"/></svg>
      <strong>{looks.length?tz('No matches','没有匹配的预设'):tz('No presets','暂无预设')}</strong>
      {!looks.length&&<span>{tz('Edit a photo, then choose New to save a preset.','调整好照片后，点击「新建」保存为预设。')}</span>}
    </div>:<div className="look-grid">{shown.map(x=>{
      const target=targets.get(x.id)!;
      return <div key={x.id} className={current===x?'chosen':''} onContextMenu={e=>{e.preventDefault();openMenu(x)}}>
        <button className="apply-look" disabled={!ready} onClick={()=>void apply(x)}>
          {path&&sid&&<LookPreview path={path} sc={target} gate={gate} session={sid}/>}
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
        <button disabled={!ready} onClick={()=>{edit(menu);openMenu(null)}}>{tz('Edit preset','编辑预设')}</button>
        <button disabled={!ready} onClick={()=>void apply(menu,true)}>{tz('Apply to selected photos','应用到选中照片')}</button>
        <button onClick={()=>remove(true)}>{tz('Delete','删除')}</button></>}
      <button onClick={close}>{tz('Cancel','取消')}</button></div>}
    {(creating||editing)&&<form className="look-dialog" role="dialog" onSubmit={e=>{e.preventDefault();commit(e.currentTarget,false)}}>
      <strong>{editing?tz('Edit preset','编辑预设'):tz('Save preset','保存预设')}</strong>
      <input name="name" autoFocus required defaultValue={editing?.name} placeholder={tz('Preset name','预设名称')}/>
      <input name="category" list="categories" defaultValue={editing?.category??category} placeholder={tz('Category','分类 · 可输入新分类')}/>
      <datalist id="categories">{categories.map(c=><option key={c} value={c}/>)}</datalist>
      <b>{tz('Include adjustments','保存范围')}</b>
      {(Object.keys(titles) as Scope[]).filter(g=>g!=='perspective'&&g!=='rawInterpretation').map(g=><label key={g}><input name="scope" type="checkbox" defaultChecked={(editing?.groups??standard).includes(g)} value={g}/>{tz(...titles[g])}</label>)}
      <div className="look-actions"><button type="button" onClick={close}>{tz('Cancel','取消')}</button>
        {editing&&<button type="button" disabled={!ready} onClick={e=>commit(e.currentTarget.form!,true)}>{tz('Save as new','另存为')}</button>}
        <button type="submit" disabled={!ready}>{editing?tz('Update preset','更新原预设'):tz('Save','保存')}</button></div>
      {message&&<div role="status">{message}</div>}
    </form>}
  </div>;
}
