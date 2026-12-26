import {it,expect} from 'vitest';
import {DEFAULT_RECIPES,decodeRecipes,resolveTarget} from '../export/recipes';
import {readLooks,editedLook} from './looks';
import {newSidecar} from './sidecar';

it('OUT-03 ask only for existing output and default to skipping without consent',async()=>{
 const r=decodeRecipes([{...DEFAULT_RECIPES[0]!,existing:'ask'}])[0]!;
 expect(r.existing).toBe('ask');
 const asked:string[]=[];
 const run=(exists:boolean,allow:boolean)=>resolveTarget('d','a','png',r.existing,async()=>exists,(d,p)=>d+'/'+p,async p=>{asked.push(p);return allow});
 expect(await run(false,false)).toEqual({path:'d/a.png',overwrite:false});
 expect(asked).toHaveLength(0);
 expect(await run(true,false)).toBeNull();
 expect(await run(true,true)).toEqual({path:'d/a.png',overwrite:true});
 expect(asked).toEqual(['d/a.png','d/a.png']);
 expect(await resolveTarget('d','a','png','ask',async()=>true,(d,p)=>d+'/'+p)).toBeNull();
});

it('PRESET-04 retain legacy settings and implied effects on rename and duplicate',()=>{
 const settings=newSidecar(),current=newSidecar();
 settings.adjustments.exposure=1.25;current.adjustments.exposure=-2;
 const original=readLooks(JSON.stringify([{id:'old',name:'Old',settings,implicitDiffusion:true,legacy:true,groups:['filmEffects','postDev','rawInterpretation']}]))[0]!;
 for(const id of ['old','copy']){
  const next=editedLook({id,name:'New',category:'A',groups:original.groups},original,current,false);
  expect(next.settings).toEqual(original.settings);
  expect(next.implicitDiffusion).toBe(true);
  expect(next.legacy).toBe(true);
  expect(next.id).toBe(id);
  expect(editedLook(next,original,current,true).settings.adjustments.exposure).toBe(-2);
 }
});

import {remainingSelection} from '../state/projects';
it('SOAK-03 removal keeps an open photo in the saved selection',()=>{
 expect(remainingSelection('2',['3'],['3'])).toEqual({selection:'2',picked:['2']});
 expect(remainingSelection('2',['2','3'],['2'])).toEqual({selection:null,picked:['3']});
 expect(remainingSelection(null,['2'],['2'])).toEqual({selection:null,picked:[]});
});

import {normalizeKeys,resolveKey,labelFor} from './shortcuts';
it('ACCESS-01/02 keeps numeric shortcut labels, old bindings and reserved commands consistent',()=>{
 const keys=normalizeKeys({add:'ctrl+alt+9',export:'ctrl+8',crop:'7',inspector:'ctrl+6'});
 expect(labelFor('CmdOrCtrl+O',keys)).toBe('Ctrl+Alt+9');
 expect(resolveKey('ctrl+o',keys)).toBe('');
 expect(resolveKey('ctrl+8',keys)).toBe('ctrl+e');
 expect(resolveKey('7',keys)).toBe('c');
 expect(resolveKey('ctrl+6',keys)).toBe('ctrl+b');
 for(const v of ['ctrl+0','shift+7','ctrl+q','ctrl+alt+delete'])expect(()=>normalizeKeys({add:v})).toThrow();
});
