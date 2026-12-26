import {loadSettings,parseSettingsRecord} from './settings';
import {readLooks} from '../shared/looks';
export const oldSettings='ui2.settings',oldLooks='framematter.windows.looks.v1';
type Profile={settings:string|null;looks:string|null};
export async function migrateStorage(storage:Pick<Storage,'getItem'|'setItem'>,previousProfile:()=>Promise<Profile|null>){
  const marker='framematter.migration.01';
  if(storage.getItem(marker)==='done')return;
  const previous=await previousProfile();
  let accepted:ReturnType<typeof loadSettings>|undefined;
  const existing=storage.getItem(oldSettings);
  if(existing!==null)parseSettingsRecord(existing);
  if(previous?.settings!=null && existing===null){
    parseSettingsRecord(previous.settings);
    accepted=loadSettings({getItem:()=>previous.settings});
    accepted.lastFolder=null;
    accepted.lastProject='';
  }
  // A missing source library cannot establish the identity of a preset,
  // even if the destination contains an entry with the same ID.
  if(accepted && previous?.looks==null)accepted.preset='';
  if(previous?.looks!=null){
    const fresh=storage.getItem(oldLooks)??'[]';
    const current=readLooks(fresh),old=readLooks(previous.looks);
    const unique=old.filter(p=>!current.some(q=>p.id===q.id||
      p.category.toLowerCase()===q.category.toLowerCase()&&p.name.toLowerCase()===q.name.toLowerCase()));
    // Never point an imported default at an unrelated preset with a matching ID.
    if(accepted?.preset&&!unique.some(u=>u.id===accepted?.preset)){
      const match=current.find(x=>x.id===accepted?.preset);
      if(!match||JSON.stringify(match)!==JSON.stringify(old.find(x=>x.id===match.id)))accepted.preset='';
    }
    if(unique.length)storage.setItem(oldLooks,JSON.stringify([...JSON.parse(fresh),...JSON.parse(previous.looks).filter((x:{id:string})=>unique.some(u=>u.id===x.id))]));
  }
  if(accepted)storage.setItem(oldSettings,JSON.stringify(accepted));
  storage.setItem(marker,'done');
  return accepted;
}
