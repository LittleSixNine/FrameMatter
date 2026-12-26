import type * as projects from './projects';
import type * as platformModule from '../platform';
import {expect,it,vi} from 'vitest';
import {createFromSelection,sessionStore,switchProject,createPair,resetOtherFrame,checkpoint} from './session';
import {project} from './projects';

vi.mock('./projects',async importOriginal=>({
  ...await importOriginal<typeof projects>(),project:vi.fn()
}));
vi.mock('../platform',async importOriginal=>({...await importOriginal<typeof platformModule>(),platform:()=>({expandPaths:async()=>[],log:vi.fn(),setTitle:async()=>{},storeRead:async()=>null}),inTauri:()=>false}));
const doc=(title:string)=>({title,frames:[],offline:[],picked:[],selection:null});
it('keeps the most recently requested project when reads finish backwards',async()=>{
  let done!:(v:ReturnType<typeof doc>)=>void;
  const a={promise:new Promise(resolve=>{done=resolve}),resolve:done};
  vi.mocked(project).mockImplementation(async(op,id)=>op==='open'&&id==='A'?a.promise:doc(id??''));
  const first=switchProject('A',true);
  await switchProject('B',true);
  a.resolve(doc('A'));
  await first;
  expect(sessionStore.getState().projectId).toBe('B');
});
it('never writes a half frame into another project sharing the folder',async()=>{
  let done!:(v:null)=>void;
  const pending={promise:new Promise(resolve=>{done=resolve}),resolve:done};
  const folder='C:/test',selection=folder+'/a.tif';
  sessionStore.setState({projectId:'A',folder,selection});
  vi.mocked(project).mockReset().mockImplementation(async(op)=>op==='load'?pending.promise:null);
  const creating=createPair();
  await vi.waitFor(()=>expect(project).toHaveBeenCalledWith('load','A',selection));
  sessionStore.setState({projectId:'B',selection:null});
  pending.resolve(null);
  await creating;
  expect(vi.mocked(project).mock.calls.filter(([op])=>op==='edit')).toEqual([]);
  expect(sessionStore.getState().lastError).toBeNull();
});

it('cancels a pending off-canvas reset after a project switch even for the same image',async()=>{
  const folder='C:/test',path=folder+'/other.tif';
  const frames=[{path,name:'other.tif',size:1,mtime_ms:1}];
  sessionStore.setState({projectId:'A',folder,selection:null,frames,lastError:null});
  let done!:(raw:object)=>void;
  const read=new Promise<object>(resolve=>{done=resolve});
  vi.mocked(project).mockReset().mockImplementation(async(op)=>op==='load'?read:null);
  const resetting=resetOtherFrame(path);
  expect(project).toHaveBeenCalledWith('load','A',path);
  sessionStore.setState({projectId:'B',folder,frames});
  done({});await resetting;
  expect(vi.mocked(project).mock.calls.filter(([op])=>op==='edit')).toEqual([]);
  expect(sessionStore.getState().lastError).toBeNull();
});

it('distinguishes manual backup from automatic retention and never backs up a failed save',async()=>{
  sessionStore.setState({projectId:'A',frames:[],selection:null,picked:[],lastError:null});
  const db=vi.mocked(project).mockReset().mockResolvedValue(null);
  await checkpoint(0);
  expect(db.mock.calls.map(([op])=>op)).toEqual(['queue']);
  db.mockClear();await checkpoint(true);
  expect(db.mock.calls.map(([op])=>op)).toEqual(['queue','backup']);
  db.mockClear().mockRejectedValueOnce(Error('write failed'));
  await expect(checkpoint(5)).rejects.toThrow('write failed');
  expect(db.mock.calls.map(([op])=>op)).toEqual(['queue']);
  db.mockClear().mockResolvedValueOnce(null).mockRejectedValueOnce(Error('locked'));
  await checkpoint(3);
  expect(db).toHaveBeenLastCalledWith('auto_backup','A',3);
  expect(sessionStore.getState().lastError).toContain('locked');
});
it('migrates the earlier Windows backup toggle without accepting unknown retention counts',async()=>{
  const {loadSettings}=await import('./settings');
  const copies=(v:object)=>loadSettings({getItem:()=>JSON.stringify(v)}).automaticCopies;
  expect(copies({})).toBe(0);
  expect(copies({backupOnExit:true})).toBe(3);
  expect(copies({backupOnExit:true,automaticCopies:0})).toBe(0);
  expect(copies({automaticCopies:2})).toBe(0);
  for(const n of [1,3,5,10,30])expect(copies({automaticCopies:n})).toBe(n);
});

it('does not leave or modify the active project for a cancelled or empty import',async()=>{
  sessionStore.setState({projectId:'active',selection:null,batchExporting:false});
  vi.mocked(project).mockClear();
  await createFromSelection([]);
  await expect(createFromSelection(['missing.tif'])).rejects.toThrow();
  expect(sessionStore.getState().projectId).toBe('active');
  expect(project).not.toHaveBeenCalled();
});
