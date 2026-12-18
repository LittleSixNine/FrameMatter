import {it,expect} from 'vitest';
import {encodeSidecar,decodeSidecar} from './sidecar';
import {fullDelta} from './params';
it('honours Mac nested effects and retains inactive controls and unknown fields',()=>{
 const params={lightLeaks:{active:true,perforationActive:true,wideActive:true,wideMaterial:'onetake_035_v1',
   wideStrength:.35,wideFlip:'both',wideDirection:'bottom',style:'halo',haloSeed:32,haloStrength:.6,rimSeed:53},
   agingTextures:{active:false,strength:.77,material:'dust05',flip:'vertical',rotation:3,borderOnly:true},
   diffusion:{active:true,scale:1.8},filmEdge:{active:true,gateSampleDivisor:4,future:42},future:{keep:true}};
 const sc=decodeSidecar({params});
 expect(sc.params).toMatchObject({wide:{flip:3,direction:3},leakIndex:39,leakAmount:.35,ageEnabled:false,ageAmount:.77,
  ageIndex:5,ageFlip:2,ageRotation:3,ageBorder:true,diffusion:{spatialScale:1.8},scratches:{leakStyle:'halo',leakSeed:32,leakStrength:.6}});
 expect(fullDelta(sc.params)).toMatchObject({overscan_gate_sample_divisor:4,aging_active:false});
 sc.params.leakIndex=2;sc.params.scratches.leakSeed=54;
 const result=encodeSidecar(sc);
 expect(result.params).toMatchObject({...params,lightLeaks:{...params.lightLeaks,wideMaterial:'14',haloSeed:54}});
 expect(decodeSidecar(result).params).toMatchObject({leakIndex:2,scratches:{leakSeed:54}});
});
import {advanceGate,madeIn,leakIds,FILM_EDGE_DEFAULT} from './params';
it('keeps all material raw identifiers stable',()=>{
 expect(new Set(leakIds).size).toBe(41);
 for(const [i,wideMaterial] of leakIds.entries()){
  const sc=decodeSidecar({params:{lightLeaks:{active:false,wideMaterial,wideActive:true}}});
  expect(sc.params.leakIndex).toBe(i+1);
  expect(fullDelta(sc.params).wide_leak_active).toBe(false);
  expect(encodeSidecar(sc)).toMatchObject({params:{lightLeaks:{wideMaterial,active:false}}});
 }
});
it('advances without changing body or numbering and respects stock gauges',()=>{
 for(let i=-4;i<4;i++){
  const edge={...FILM_EDGE_DEFAULT,gate:'square',rollOffset:i,frameNumber:31};
  const next=advanceGate(edge,true);
  expect(next).toMatchObject({cameraSeed:edge.cameraSeed,frameNumber:31,gate:'auto'});
  expect(next.frameSeed).not.toBe(edge.frameSeed);
  expect(next.rollOffset).not.toBe(i);
  expect(advanceGate({...edge,format:'120_645'},true).rollOffset).toBe(i);
  expect(next.gateSampleDivisor).toBeGreaterThanOrEqual(1);
  expect(next.gateSampleDivisor).toBeLessThanOrEqual(4);
 }
 expect(madeIn('135_full_67',['35mm_motion'])).toBe(true);
 expect(madeIn('120_6x7',['135'])).toBe(false);
 expect(madeIn('65_15perf',['135'])).toBe(true);
});

import {switchLeak,wearDefault} from './effects';
it('stores rim and halo independently',()=>{
 const rim={...wearDefault,leakStrength:.62,leakSeed:71};
 const halo={...switchLeak(rim,'halo'),leakSeed:18,leakStrength:.39};
 const back=switchLeak(halo,'rim');
 expect(back).toMatchObject({leakStrength:.62,leakSeed:71});
 expect(switchLeak(back,'halo')).toMatchObject({leakStrength:.39,leakSeed:18});
});
