import {createSettingsStore} from './settings';
import {expect,it} from 'vitest';
import {migrateStorage,oldLooks,oldSettings} from './migrateStorage';
import {newSidecar} from '../shared/sidecar';
import {capture,readLooks} from '../shared/looks';

const marker='framematter.migration.01';
const preset=(name:string)=>({id:'same',category:'film',name,settings:capture(newSidecar())});
const settings=JSON.stringify({preset:'same',autoSave:15});
const source=async()=>({settings,looks:JSON.stringify([preset('legacy')])});

function store(){
  const data=new Map<string,string>();
  return {getItem:(k:string)=>data.get(k)??null,setItem:(k:string,v:string)=>{data.set(k,v)}};
}

it('never applies an unrelated preset when the legacy profile has no library',async()=>{
  const storage=store();
  const newer=JSON.stringify([preset('newer')]);
  storage.setItem(oldLooks,newer);
  await migrateStorage(storage,async()=>({settings,looks:null}));
  expect(JSON.parse(storage.getItem(oldSettings)!)).toMatchObject({autoSave:15,preset:''});
  expect(storage.getItem(oldLooks)).toBe(newer);
});

it('does not claim success or overwrite damaged destination preferences',async()=>{
  const storage=store();
  storage.setItem(oldSettings,'{');
  await expect(migrateStorage(storage,source)).rejects.toThrow();
  expect(storage.getItem(oldSettings)).toBe('{');
  expect(storage.getItem(marker)).toBeNull();
});

it.each([oldLooks,oldSettings,marker])('retries after a failed write of %s without replacing newer data',async stop=>{
  const storage=store();
  const broken={...storage,setItem(k:string,v:string){
    if(k===stop)throw Error('interruption');
    storage.setItem(k,v);
  }};
  await expect(migrateStorage(broken,source)).rejects.toThrow('interruption');
  expect(storage.getItem(marker)).toBeNull();
  const newer=JSON.stringify([preset('newer')]);
  storage.setItem(oldLooks,newer);
  storage.setItem(oldSettings,'{"autoSave":30}');
  for(let i=0;i<2;i++)await migrateStorage(storage,source);
  expect(readLooks(storage.getItem(oldLooks)!).map(x=>x.name)).toEqual(['newer']);
  expect(storage.getItem(oldSettings)).toBe('{"autoSave":30}');
  expect(storage.getItem(marker)).toBe('done');
});

it.each(['{','', 'null','[]'])('preserves a damaged record %j when startup changes the active project',async(raw)=>{
  const storage=store();
  storage.setItem(oldSettings,raw);
  const live=createSettingsStore(storage);
  live.getState().set('lastProject','new');
  await Promise.resolve();
  expect(storage.getItem(oldSettings)).toBe(raw);
});

it('ignores an incomplete marker and keeps a valid matching preset on retry',async()=>{
  const storage=store();
  storage.setItem(marker,'pending');
  storage.setItem(oldLooks,(await source()).looks);
  await migrateStorage(storage,source);
  expect(JSON.parse(storage.getItem(oldSettings)!)).toMatchObject({preset:'same'});
  expect(storage.getItem(marker)).toBe('done');
});
