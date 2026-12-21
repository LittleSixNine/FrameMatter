import {it,expect} from 'vitest';
import {decodePair,encodePair,pairSources} from './pairFile';
import {decodeSidecar,encodeSidecar,newSidecar} from './sidecar';
import {holeDefault} from './effects';
import {GEOMETRY_DEFAULT} from './geometry';

const project=()=>{
 const s=newSidecar();
 const h={...holeDefault,path:'D:/测试/A.dng',decode:{...s.decode,whiteBalance:'Custom',temperature:4600},geometry:{...GEOMETRY_DEFAULT,flipV:true}};
 s.params={...s.params,pair:{spacing:1.25,turned:true,
 left:{...h,turns:1,grade:{...s.adjustments,exposure:1},x:.3,ev:1.4},
 right:{...h,path:'D:/测试/B.tif',trim:{printBrightnessStops:.7,yFilterShift:0,mFilterShift:0,preflashExposure:.01}}}};
 return s;
};
it('maps folder, crop, print, adjustments and decode in both directions',async()=>{
 const sc=project(),file=encodePair(sc,'D:/测试','/Volumes/Photos/测试');
 expect(file.left?.path).toBe('/Volumes/Photos/测试/A.dng');
 const result=decodeSidecar(encodeSidecar(decodePair(file,{left:'C:/A.dng',right:'C:/B.tif'})));
 expect(result.params.pair).toMatchObject({spacing:1.25,turned:true,left:{turns:1,x:.3,geometry:{flipV:true},grade:{exposure:1},decode:{temperature:4600}},right:{trim:{printBrightnessStops:.7}}});
 expect(()=>pairSources({...file,schemaVersion:2})).toThrow();
 if(!import.meta.env.VITE_PAIR_TEST)return;
 const fs='node:fs';const {readFileSync,writeFileSync}=await import(fs);
 if(import.meta.env.VITE_PAIR_TEST==='write')writeFileSync('../../r14/from-win.spektrapair',JSON.stringify(file));
 if(import.meta.env.VITE_PAIR_TEST==='read'){
   const roundtrip=decodePair(JSON.parse(readFileSync('../../r14/from-mac.spektrapair','utf8')));
   expect(roundtrip.params.pair).toMatchObject({left:{turns:1,grade:{exposure:1},decode:{temperature:4600}},right:{trim:{printBrightnessStops:.7}}});
 }
});
