import {expect,it} from 'vitest';
import {SETTINGS_DEFAULT} from './settings';
import {validatePrefs,portable,validFolder} from './workflow';
it('round trips portable fields without permissions, local paths or history',()=>{
 const file=portable({...SETTINGS_DEFAULT,lastFolder:'private',lastProject:'private'});
 expect(JSON.stringify(file)).not.toContain('private');
 expect(validatePrefs(file)).toMatchObject({gps:false,autoSave:0,simulate:false});
 for(const values of [{enabled:true},{keys:{v:'a',c:'a'}},{autoSave:1},{syncItems:['not-a-field']},{newFolder:'..'}])
  expect(()=>validatePrefs({version:1,values})).toThrow();
 for(const path of ['.','..','CON','A/B','x:','trailing.','A\\B','字'.repeat(86)])expect(validFolder(path)).toBe(false);
});
it('imports legacy keys, command IDs and rejects conflicting or reserved shortcuts',()=>{
 const read=(keys:unknown)=>validatePrefs({version:1,values:{keys}}).keys;
 expect(read({v:'a',compare:'CTRL+SHIFT+K'})).toEqual({select:'a',compare:'ctrl+shift+k'});
 expect(read({crop:'C'})).toEqual({});
 for(const keys of [{home:'ctrl+q'},{compare:'ctrl+shift+e',crop:'CTRL+Shift+E'},{select:'ctrl+e'},
  {select:'ctrl+z'},{v:'a',select:'b'},{crop:'alt+f4'},{hand:'f11'},{cut:'a'},{hand:'ctrl+c'}])
  expect(()=>read(keys)).toThrow();
});

import {createSettingsStore,parseLocation} from './settings';
it('keeps cache locations local and validates the directory identity on reload',()=>{
 // A missing localStorage entry returns null. An empty string is a damaged record.
 let saved:string|null=null;
 const storage={getItem:()=>saved,setItem:(_:string,s:string)=>{saved=s}};
 const location={path:'E:\\照片\\FrameMatterCache-'+'a'.repeat(32),identity:'b'.repeat(64)};
 const original=createSettingsStore(storage);
 original.getState().set('developFolder',JSON.stringify(location));
 return Promise.resolve().then(()=>{
  const recovered=createSettingsStore(storage).getState();
  expect(parseLocation(recovered.developFolder)).toEqual(location);
  expect(JSON.stringify(portable(recovered))).not.toContain('FrameMatterCache');
  expect(()=>validatePrefs({version:1,values:{developFolder:JSON.stringify(location)}})).toThrow();
  for(const value of ['broken','{}',JSON.stringify({...location,path:'C:\\photos'}),JSON.stringify({...location,identity:'123'})])
   expect(parseLocation(value)).toBeNull();
 });
});
