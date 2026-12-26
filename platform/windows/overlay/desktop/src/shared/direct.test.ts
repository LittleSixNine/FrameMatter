import {expect,it} from 'vitest';
import {newSidecar,decodeSidecar,encodeSidecar,effective} from './sidecar';
import {sourceRequest} from './effects';
import {resume} from '../state/projects';
it('separates new, old and explicit capture and never erases the dormant exposure',()=>{
 const s=newSidecar();
 expect(s.params.simulateCapture).toBe(false);
 expect(decodeSidecar({params:{}}).params.simulateCapture).toBe(true);
 s.params.exposureCompensationEV=2;
 s.decode.manualInput={brightness:99};
 s.decode.inputBalance={tint:-40};
 expect(effective(s.params).exposureCompensationEV).toBe(0);
 expect(sourceRequest('x.png',s).decode).toEqual({direct:true,input:{brightness:50}});
 const copy=decodeSidecar(encodeSidecar(s));expect(copy.params.simulateCapture).toBe(false);
 copy.params.simulateCapture=true;
 expect(sourceRequest('x.png',copy).decode).toEqual({input:{tint:-40}});
 expect(effective(copy.params).exposureCompensationEV).toBe(2);
});
it('does not expand an offline selection on reopen',()=>{
 const doc={title:'test',selection:'b',picked:['b'],offline:['b'],frames:['a','b'].map(path=>({path,name:path,size:1,mtime_ms:1}))};
 expect(resume(doc)).toEqual({selection:'a',picked:['a']});
 expect(resume({...doc,offline:[]},true)).toEqual({selection:'a',picked:['a']});
 expect(resume({...doc,offline:['a','b']})).toEqual({selection:null,picked:[]});
});

it('preserves framing and drops a conflicting paper on save and reopen',()=>{
 const s=newSidecar();
 const both={...s,params:{...s.params,filmEdge:{...s.params.filmEdge,active:true},paperBorder:'ins-w'}};
 const edit=decodeSidecar({...encodeSidecar(both),paperBorder:'ins-w'});
 expect(edit.params.paperBorder).toBe('');
 expect(edit.params.filmEdge.active).toBe(true);
 expect(decodeSidecar(encodeSidecar(edit)).geometry).toEqual(s.geometry);
});

it('restores visible online picks in project order and honours the first-frame preference',()=>{
 const doc={title:'roll',selection:'a',picked:['a','b','c'],offline:['c'],frames:['a','b','c','d'].map(path=>({path,name:path,size:1,mtime_ms:1})),processed:['b','c','d'],sort:'desc' as const,filter:'processed' as const};
 expect(resume(doc)).toEqual({selection:'d',picked:['d']});
 expect(resume({...doc,selection:'b'})).toEqual({selection:'b',picked:['b']});
 expect(resume({...doc,selection:'b'},true)).toEqual({selection:'d',picked:['d']});
});
