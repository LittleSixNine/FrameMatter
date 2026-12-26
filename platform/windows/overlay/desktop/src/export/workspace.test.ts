import {describe,expect,it} from 'vitest';
import {exportRange,includedPhotos,proofZoomStep} from './workspace';

describe('export scope',()=>{
  const roll=['C','B','A'];
  it('preserves filmstrip order, independent of selection order and stale paths',()=>{
    expect(exportRange('selected',roll,'A',['A','removed','C'])).toEqual(['C','A']);
    expect(exportRange('current',roll,'A',['C'])).toEqual(['A']);
    expect(exportRange('current',roll,'removed',['C'])).toEqual([]);
  });
  it('excludes photos without modifying the range or the editor selection',()=>{
    const all=exportRange('all',roll,'A',['A']);
    expect(includedPhotos(all,['B'])).toEqual(['C','A']);
    expect(includedPhotos(all,all)).toEqual([]);
    expect(includedPhotos(all,[])).toEqual(roll);
  });
});

describe('soft proof zoom',()=>{
  const pane={clientWidth:900,clientHeight:600};
  const landscape={width:6000,height:4000};
  it('takes the first step from physical fit on a high-DPI display',()=>{
    expect(proofZoomStep(0,1.5,2,pane,landscape)).toBeCloseTo(.45);
    expect(proofZoomStep(0,1.5,2,pane,{width:4000,height:6000})).toBeCloseTo(.3);
  });
  it('preserves manual zoom and clamps extreme scales',()=>{
    expect(proofZoomStep(1,1.5,2,pane,landscape)).toBe(1.5);
    expect(proofZoomStep(7,1.5,1,pane,landscape)).toBe(8);
    expect(proofZoomStep(.01,1/1.5,1,pane,landscape)).toBe(.01);
    expect(proofZoomStep(0,1.5,1,{clientWidth:0,clientHeight:0},landscape)).toBe(0);
  });
});
