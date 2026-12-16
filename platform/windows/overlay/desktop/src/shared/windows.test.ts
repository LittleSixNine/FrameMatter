import { describe, expect, it } from 'vitest';
import { decodeFilmParams, fullDelta, FILM_PARAMS_DEFAULT as p } from './params';
import { StockCatalog } from './stocks';
import catalog from '../../public/assets/StockCatalog.json';

describe('FrameMatter Windows', () => {
  it('lists four monochrome films separately and matches their paper', () => {
    const c = new StockCatalog(catalog.stocks);
    expect(c.filmGroups().find((g) => g.title === 'Monochrome')?.films).toHaveLength(4);
    const d = fullDelta({ ...p, filmStock: 'kodak_tri_x_400' });
    expect(d.print_stock).toBe('ilford_multigrade_iv_rc');
    expect(d.grain_sublayers_active).toBe(false);
    expect(d.y_filter_neutral).toBe(68);
  });
  it('preserves overlay settings without saving local paths', () => {
    const saved = decodeFilmParams({ ...p, leakIndex: 41, leakAmount: 0.65, ageAmount: 0.3, ageIndex: 4 });
    expect(fullDelta(saved)).toMatchObject({ wide_leak_texture: 'light-leak-041.spkleak', wide_leak_strength: 0.65, aging_texture: 'aging-004.spkleak' });
    expect(fullDelta({ ...saved, printEffects: false }).aging_active).toBe(false);
  });
  it('maps a neutral scene curve to an empty table', () => {
    expect(fullDelta(p).scene_curve).toBe('');
    expect(String(fullDelta({ ...p, sceneMid: 0.6 }).scene_curve).split(',')).toHaveLength(15);
  });
});

it('sends the particle area and blur on the shoot layer',()=>{
  const q=decodeFilmParams({...p,effects:{grainParticleAreaUM2:0.37,grainBlur:1.1}});
  expect(fullDelta(q)).toMatchObject({grain_particle_area_um2:0.37,grain_blur:1.1});
});

import {capture,projectLook,standard,readLooks,changed} from './looks';
import {newSidecar,decodeSidecar,encodeSidecar} from './sidecar';
it('enforces the stock rules for every available film and paper',()=>{
  const c=new StockCatalog(catalog.stocks);
  expect(c.films).toHaveLength(29);
  for(const film of c.films){
    const next=c.selectFilm(p,film.id);
    expect(next.scanFilm).toBe(c.isPositive(film.id));
    expect(next.printStock).toBe(film.targetPrint??p.printStock);
    for(const paper of c.papers){
      const q=c.selectPaper({...next,scanFilm:true},paper.id);
      expect(q.scanFilm).toBe(c.isPositive(film.id)||!!paper.monochrome!==!!film.monochrome);
    }
  }
});
it('restores a compatible paper when going from slide to negative, and persists the bypass flag',()=>{
  const c=new StockCatalog(catalog.stocks);
  const slide=c.selectFilm({...p,printStock:'kodak_2383'},'fujifilm_provia_100f');
  expect(slide.printStock).toBe('kodak_2383');
  expect(c.selectFilm(slide,'kodak_gold_200').scanFilm).toBe(false);
  const s=decodeSidecar({...encodeSidecar(newSidecar()),noFilm:true});
  expect(encodeSidecar(s).noFilm).toBe(true);
  expect(c.selectFilm(s.params,'kodak_gold_200').noFilm).toBe(false);
});
it('round-trips scoped looks and protects the target crop, frame number and seeds',()=>{
  const source=newSidecar(),target=newSidecar();
  source.params={...p,exposureCompensationEV:2,filmStock:'kodak_gold_200',ageAmount:0.4,filmEdge:{...p.filmEdge,active:true}};
  source.decode={...source.decode,temperature:3800};
  target.params={...p,filmEdge:{...p.filmEdge,frameNumber:19,frameSeed:97,edgeText:'local',framing:'original'}};
  target.geometry={...target.geometry,quarterTurns:1};
  const x=readLooks(JSON.stringify([{id:'first',name:'Test',settings:capture(source),groups:standard}]))[0]!;
  const result=projectLook(x,target);
  expect(result.params).toMatchObject({ageAmount:0.4,filmStock:'kodak_gold_200',exposureCompensationEV:0,filmEdge:{active:true,frameNumber:19,frameSeed:97,edgeText:'local',framing:'original'}});
  expect(result.decode).toEqual(target.decode);
  expect(result.geometry).toEqual(target.geometry);
  expect(changed(x,result)).toBe(false);
  const selective=projectLook({...x,groups:['exposure','whiteBalance']},target);
  expect(selective.decode.temperature).toBe(3800);
  expect(selective.params).toMatchObject({ageAmount:0,exposureCompensationEV:2,filmStock:p.filmStock});
});
it('imports r07 and rejects malformed data without replacing it',()=>{
  const [x]=readLooks(JSON.stringify([{id:'a',name:'r07',params:p,star:true}]));
  expect(x).toMatchObject({star:true,groups:standard,legacy:true});
  expect(()=>readLooks('[{}]')).toThrow();
});
