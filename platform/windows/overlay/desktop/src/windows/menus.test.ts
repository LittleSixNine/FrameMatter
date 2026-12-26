import {afterEach,describe,expect,it} from 'vitest';
import {editorMenu} from './menus';
import {currentGrade,sessionStore,setTool,toggleInspector} from '../state/session';
import {settingsStore} from '../state/settings';
import {newSidecar} from '@shared/sidecar';
import {holeDefault} from '@shared/effects';

const initial=sessionStore.getState();
const prefs=settingsStore.getState();
afterEach(()=>{
  sessionStore.setState(initial,true);
  settingsStore.setState(prefs,true);
});
function pair(){
  const sidecar=newSidecar();
  const grade={...sidecar.adjustments,enabled:!sidecar.adjustments.enabled};
  const left={...holeDefault,path:'A.tif',decode:sidecar.decode,grade};
  sidecar.params.pair={left,right:null,turned:false,spacing:1};
  sessionStore.setState({selection:'Pair.spektrapair',sidecar});
  return sidecar;
}

describe('editor command groups',()=>{
  it('exposes the seven Alt access keys, settings and quit through a single menu',()=>{
    const menu=editorMenu();
    expect(menu.groups.map(g=>g.key)).toEqual(['f','e','v','r','c','t','h']);
    expect(menu.settings.hint).toBeTruthy();
    expect(menu.quit.hint).toBeTruthy();
    for(const group of menu.groups)expect(group.items.some(c=>c?.action)).toBe(true);
  });
  it('runs the Edit command against the visible photographs',()=>{
    const frames=['A.tif','B.tif'].map(path=>({path,name:path,size:1,mtime_ms:0}));
    sessionStore.setState({selection:'A.tif',picked:['A.tif'],frames});
    const edit=editorMenu().groups.find(group=>group.key==='e')!;
    const selectAll=edit.items.find(c=>c?.hint==='Ctrl+A')!;
    expect(selectAll.disabled).toBe(false);
    selectAll.action();
    expect(sessionStore.getState().picked).toEqual(['A.tif','B.tif']);
    expect(sessionStore.getState().selection).toBe('A.tif');
  });
  it('checks the current selection before exporting or creating another pair',()=>{
    const commands=()=>editorMenu().groups.flatMap(g=>g.items);
    const disabled=(key:string)=>commands().find(c=>c?.hint?.toLowerCase().endsWith(key))?.disabled;
    sessionStore.setState({selection:null});
    expect(disabled('+e')).toBe(true);
    sessionStore.setState({selection:'A.tif',folder:'D:/test'});
    expect(disabled('+j')).toBe(false);
    expect(disabled('+e')).toBe(false);
    pair();
    expect(disabled('+j')).toBe(true);
  });
});

describe('half frame inspector',()=>{
  it('opens half-frame layers without entering the whole-photo crop tool',()=>{
    pair();
    settingsStore.setState({inspector:'film',rightCollapsed:true,collapsedSections:{half:true}});
    setTool('crop');
    expect(settingsStore.getState()).toMatchObject({inspector:'crop',rightCollapsed:false});
    expect(settingsStore.getState().collapsedSections.half).toBeFalsy();
    expect(sessionStore.getState().tool).toBe('select');
    expect(sessionStore.getState().undo).toHaveLength(0);
  });
  it('retains the selected photo grade across tabs and drops an empty slot',()=>{
    const sc=pair();
    setTool('crop');
    sessionStore.setState({hole:'left'});
    toggleInspector('postDev');
    expect(currentGrade(sessionStore.getState())).toBe(sc.params.pair!.left!.grade);
    toggleInspector('crop');
    expect(sessionStore.getState().hole).toBe('left');
    sessionStore.setState({hole:'right'});
    toggleInspector('film');
    expect(sessionStore.getState().hole).toBeUndefined();
    expect(currentGrade(sessionStore.getState())).toBe(sc.adjustments);
  });
});
