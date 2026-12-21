import {it,expect} from 'vitest';
import {decodeFilmParams,fullDelta} from './params';
import {encodeSidecar,decodeSidecar,newSidecar} from './sidecar';
it('keeps diffusion and wear through save, disabling wear outside 135',()=>{
 const params=decodeFilmParams({filmEdge:{active:true,format:'135_half'},diffusion:{active:true,family:'pro_mist',strength:.67},scratches:{active:true,dustAmount:2.5,seed:538}});
 const frame=decodeSidecar(encodeSidecar({...newSidecar(),params}));
 expect(fullDelta(frame.params)).toMatchObject({diffusion_filter_active:true,diffusion_filter_family:'pro_mist',diffusion_filter_strength:.67,scratch_active:true,scratch_seed:538,scratch_dust_amount:2.5});
 expect(fullDelta({...params,filmEdge:{...params.filmEdge,format:'120_645'}}).scratch_active).toBe(false);
});
import {pageSize,photoRect,addPaper} from './paper';
import {sourceRequest,holeDefault} from './effects';
import {capture,readLooks} from './looks';
it('matches four paper exports and keeps clear and opaque texels',()=>{
 const photo={width:1616,height:1080};
 for(const [id,width,height] of [['ins-w',1077,1616],['ins-2',1293,1616],['ins-70',1337,1616],['120-sg',1616,1616]] as const){
   expect(pageSize(photo,id)).toEqual({width,height});
   const [x,y,w,h]=photoRect(photo,id);
   expect(x+w/2).toBeCloseTo(.5,1);expect(y+h/2).toBeGreaterThan(.4);
 }
 const c=[0,.5,1],paper={width:2,height:1,id:'',pixels:new Uint8Array([0,0,0,0,255,0,0,255])};
 addPaper(paper,0,.5,c);expect(c).toEqual([0,.5,1]);addPaper(paper,1,.5,c);expect(c).toEqual([1,0,0]);
});
it('reopens independent pairs and strips paths unless explicitly included',()=>{
 const sc=newSidecar();
 sc.params={...sc.params,paperBorder:'ins-70',pair:{turned:true,spacing:1,left:{...holeDefault,decode:sc.decode,path:'a.dng'},right:null},
 doubleExposure:{...sc.params.doubleExposure,active:true,path:'b.tif'}};
 const copy=decodeSidecar(encodeSidecar(sc));
 expect(copy.params.paperBorder).toBe('ins-70');
 expect(sourceRequest('virtual',copy)).toMatchObject({actual:'a.dng',decode:{composition:{overlay:{path:'b.tif'},pair:{turned:true,right:null}}}});
 expect(JSON.stringify(capture(copy))).not.toMatch(/a\.dng|b\.tif/);
 const [look]=readLooks(JSON.stringify([{id:'a',name:'a',groups:['secondPhoto'],settings:capture(copy,true)}]));
 expect(look!.settings.params.doubleExposure.path).toBe('b.tif');expect(look!.settings.params.pair).toBeNull();
});
import {trimEdit,finishPair} from './pairPrint';
it('prints one half without moving the other and persists the grade',async()=>{
 const sc=newSidecar();
 const h={...holeDefault,decode:sc.decode,path:'left.tif',printFilm:false};
 const p={...sc.params,pair:{turned:false,spacing:1,left:h,right:{...h,path:'right.tif'}}};
 sc.params=trimEdit(p,'left',v=>({...v,printBrightnessStops:1}));
 expect(sc.params.pair?.left?.trim?.printBrightnessStops).toBe(1);
 expect(sc.params.pair?.right?.trim?.printBrightnessStops).toBe(0);
 expect(sc.params.printBrightnessStops).toBe(0);
 sc.params.pair!.left={...h,grade:{...sc.adjustments,exposure:1}};
 const copy=decodeSidecar(encodeSidecar(sc));
 const data=new Uint8Array(37*24*4).fill(80);
 await finishPair('test',copy.params,copy.adjustments,data,37,24,.5,async()=>data);
 expect(data[0]).toBeGreaterThan(80);expect(data[4*18]).toBe(80);expect(data[4*25]).toBe(80);
});
