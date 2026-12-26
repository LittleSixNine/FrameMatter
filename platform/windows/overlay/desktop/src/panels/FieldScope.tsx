import {fields,items,type Item} from '@shared/fields';
import {tz} from '../i18n';
export function FieldScope({value,change}:{value:Item[];change:(v:Item[])=>void}){
 const groups=new Set(items.map(k=>fields[k].group));
 function toggle(list:Item[],on:boolean){
  change(items.filter(k=>list.includes(k)?on:value.includes(k)));
 }
 return <div className="field-scope">
  <button type="button" onClick={()=>change([...items])}>{tz('All','全选')}</button>
  <button type="button" onClick={()=>change([])}>{tz('None','清空')}</button>
  {[...groups].map(g=>{
   const list=items.filter(k=>fields[k].group===g),n=list.filter(k=>value.includes(k)).length;
   return <details key={g}><summary><input type="checkbox" aria-label={g} ref={el=>{if(el)el.indeterminate=!!n&&n!==list.length}} checked={n===list.length} onChange={e=>toggle(list,e.target.checked)}/>
     {tz(g,fields[list[0]!].zh)} · {n}/{list.length}</summary>
     {list.map(k=><label key={k}><input type="checkbox" value={k} checked={value.includes(k)} onChange={e=>toggle([k],e.target.checked)}/>{tz(k.replace(/([A-Z])/g,' $1'),fields[k].zh)}</label>)}
   </details>;
  })}
 </div>
}
