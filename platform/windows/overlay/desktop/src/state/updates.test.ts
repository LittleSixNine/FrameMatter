import {expect,it,vi} from 'vitest';
import {pick,checkUpdate,useUpdate} from './updates';
vi.mock('../platform',()=>({platform:()=>({appPaths:async()=>({version:'0.1.1'})})}));
const name='FrameMatter-Windows-0.1.10-x64-Setup.exe';
const url='https://github.com/LittleSixNine/FrameMatter/releases/download/windows-v0.1.10/'+name;
const releases=[{tag_name:'build-99'},{tag_name:'windows-v0.1.9'},{tag_name:'windows-v1.2',prerelease:true},{tag_name:'windows-v9.0',draft:true},{tag_name:'windows-v0.1.10',assets:[{name,browser_download_url:url}]}];
it('only offers exact assets and still links a release lacking a match',()=>{
 expect(pick(releases,'0.1.1')).toMatchObject({version:'0.1.10',setup:url});
 expect(pick([{tag_name:'windows-v0.1.10',assets:[{name,browser_download_url:url+'.invalid'}]}],'0.1.1')?.setup).toBeUndefined();
 expect(()=>pick([],'0.1.1')).toThrow();
});
it('coalesces and remembers an offer after a failed manual request',async()=>{
 const fetch=vi.fn().mockResolvedValueOnce({ok:true,json:async()=>releases}).mockResolvedValue({ok:false});
 vi.stubGlobal('fetch',fetch);
 try{
  await Promise.all([checkUpdate(true),checkUpdate(),checkUpdate(true)]);
  expect(fetch).toHaveBeenCalledTimes(1);
  await checkUpdate(true);expect(fetch).toHaveBeenCalledTimes(1);
  await checkUpdate();expect(useUpdate.getState()).toMatchObject({status:'error',offer:{version:'0.1.10'}});
 }finally{vi.unstubAllGlobals()}
});
it('offers Windows Build 2 to older Windows installs and ignores Mac builds',()=>{
  const tag_name='windows-v0.2.0';
  const prefix='https://github.com/LittleSixNine/FrameMatter/releases/download/'+tag_name+'/';
  const assets=['-Setup.exe','.zip'].map(ext=>{
    const name='FrameMatter-Windows-0.2.0-x64'+ext;
    return {name,browser_download_url:prefix+name};
  });
  const list=[{tag_name:'build-6'},{tag_name,assets}];
  expect(pick(list,'0.1.1')).toMatchObject({version:'0.2.0',setup:prefix+'FrameMatter-Windows-0.2.0-x64-Setup.exe',zip:prefix+'FrameMatter-Windows-0.2.0-x64.zip'});
  expect(pick(list,'0.2.0')).toBeUndefined();
});
