import {it,expect} from 'vitest';
import {remap,timing} from './interaction';
it('round trips each side including non-centred pivots',()=>{
 for(const pivot of [0,.2,.5,1])for(const x of [0,.1,.2,.25,.5,.75,.9,1])
  expect(remap(remap(x,pivot,true),pivot,false)).toBeCloseTo(x,10);
 expect(remap(.75,.5,false)).toBe(.625);
});
it('uses the exposure priority and exact processing thresholds',()=>{
 expect([499,500,2999,3000].map(v=>timing(v,600,false))).toEqual(['none','brief','brief','detail']);
 expect(timing(5000,599,false)).toBe('none');
 expect(timing(0,0,true)).toBe('brief');
});
