import {expect,it} from 'vitest';
import {newSidecar,decodeSidecar,encodeSidecar} from './sidecar';
import {applyClip} from './clipboard';
import {defaults} from './fields';
import {type Look,projectLook,previewLook,readLooks} from './looks';
import {StockCatalog} from './stocks';
import catalog from '../../public/assets/StockCatalog.json';
const stocks=new StockCatalog(catalog.stocks);
const look=(src:ReturnType<typeof newSidecar>,items:Look['items']):Look=>({id:'a',category:'',star:false,name:'A',items,groups:[],settings:src});
it('IMAGE-07 film-only switches clear forced slide scan but respect an explicit scan',()=>{
 const src=newSidecar(),dst=newSidecar();
 src.params.filmStock='fujifilm_provia_100f';
 const slide=projectLook(look(src,['film']),dst,true,stocks);
 expect(slide.params.scanFilm).toBe(true);
 expect(previewLook(look(src,['film']),dst,true,stocks).params.scanFilm).toBe(true);
 src.params.filmStock='kodak_portra_400';
 const neg=projectLook(look(src,['film']),slide,true,stocks);
 expect(neg.params.scanFilm).toBe(false);
 src.params.scanFilm=true;
 expect(projectLook(look(src,['film','scan']),slide,true,stocks).params.scanFilm).toBe(true);
 src.params.filmStock='ilford_hp5_plus_400';
 const mono=previewLook(look(src,['film']),dst,true,stocks);
 expect(mono.params.printStock).toBe('ilford_multigrade_iv_rc');
 expect(projectLook(look(src,['film']),slide,true,stocks).params.scanFilm).toBe(false);
 src.params.printStock='kodak_portra_endura';
 expect(projectLook(look(src,['paper']),mono,true,stocks).params.printStock).toBe('ilford_multigrade_iv_rc');
 expect(dst.params.scanFilm).toBe(false);
});
it('PRESET-04 legacy filmEffects distinguishes absent, false and true through library round trips',()=>{
 const settings=newSidecar(), target=newSidecar();
 settings.params.doubleExposure={...settings.params.doubleExposure,active:true,path:'other.tif'};
 settings.params.diffusion.active=true;settings.params.filmEdge.active=true;
 settings.params.filmEdge.independentLetteringHalation=true;
 for(const include of [undefined,false,true]){
   const raw={id:'a',name:'a',includedGroups:['filmEffects'],includesEffects:include,includesSecondPhoto:include,settings};
   const entry=readLooks(JSON.stringify([raw]))[0]!;
   const other=readLooks(JSON.stringify([{...entry,name:'renamed',star:true}]))[0]!;
   for(const x of [entry,other]){
     const p=projectLook(x,target).params;
     expect(p.diffusion.active).toBe(include!==false);
     expect(p.doubleExposure.path).toBe(include===false?'':'other.tif');
     expect(p.filmEdge.active).toBe(include===true);
     expect(p.filmEdge.independentLetteringHalation).toBe(true);
   }
 }
});
it('WIN-15 WIN-45 selected borders are order independent, survive reopening and retain local identity',()=>{
 const src=newSidecar(), dst=newSidecar();
 src.params.filmEdge.active=true;src.params.paperBorder='ins-w';
 dst.params.filmEdge.frameNumber=37;
 expect(previewLook(look(src,['film']),dst).params.filmEdge.active).toBe(false);
 expect(projectLook(look(src,['film']),dst).params.filmEdge.active).toBe(false);
 dst.params.filmEdge.active=true;
 expect(projectLook(look(src,['film']),dst).params.filmEdge.active).toBe(true);
 for(const items of [['edge','paperBorder'],['paperBorder','edge'],['edge'],['paperBorder']] as const){
   const out=projectLook(look(src,[...items]),dst);
   const again=decodeSidecar(encodeSidecar(out));
   expect(again.params.filmEdge.active).toBe(items[0]!=='paperBorder'||items.length>1);
   expect(again.params.paperBorder).toBe(again.params.filmEdge.active?'':'ins-w');
   expect(again.params.filmEdge.frameNumber).toBe(37);
 }
});
it('IMAGE-09 default sync keeps target RAW interpretation and geometry',()=>{
 const dst=newSidecar(),src=newSidecar();
 dst.decode.rawInterpretation='legacy';
 const out=applyClip({settings:src,sourceName:'A',groups:[],items:defaults('sync')},dst,true);
 expect(out.decode.rawInterpretation).toBe('legacy');
 expect(out.geometry).toEqual(dst.geometry);
});
