import {it,expect} from 'vitest';
import {decodeAdjustments,layer2Pixel,layer2Uniforms,isNeutral} from './adjustments';
import {decodeSidecar,encodeSidecar,newSidecar} from './sidecar';
import {fullDelta} from './params';
import {decodeWire} from './whiteBalance';
const pixel=(raw:unknown,c:[number,number,number])=>layer2Pixel(c,layer2Uniforms(decodeAdjustments(raw)),null,.5,.5);
it('orange shifts to yellow and the mixer reads HSL output',()=>{
  const hsl={orange:{hue:30}};
  expect(pixel({hsl},[1,.5,0])[1]).toBeCloseTo(1,5);
  expect(pixel({hsl,channelMixer:{red:{green:-50}}},[1,.5,0])[0]).toBeCloseTo(.5,5);
  expect(isNeutral(decodeAdjustments({vibrance:1}))).toBe(false);
});
it('serializes all five pre-film channels with 129 samples each',()=>{
  const sc=decodeSidecar({params:{sceneCurve:{blue:{points:[[0,0],[.5,.68],[1,1]]}}}});
  const wire=String(fullDelta(sc.params).scene_curve).split(',').map(Number);
  expect(wire).toHaveLength(645);
  expect(wire[580]).toBeCloseTo(.68,5);
  expect(wire[64]).toBe(.5);
  expect(fullDelta(decodeSidecar(encodeSidecar(sc)).params)).toEqual(fullDelta(sc.params));
});
it('limits perspective to RAW and separates old and new metering defaults',()=>{
  const s=decodeSidecar({decode:{perspective:{vertical:12,horizontal:-8}}});
  expect(decodeWire(s.decode,true)).toMatchObject({perspective:{vertical:12,horizontal:-8}});
  expect(decodeWire(s.decode,false)).toBeNull();
  expect(newSidecar().params.autoExposureMethod).toBe('adaptive');
  expect(s.params.autoExposureMethod).toBe('balanced');
});
it('selects the physical aperture with film edges and restores the custom size when disabled',()=>{
 const p=newSidecar().params;
 const active={...p,filmFormatMM:44,filmEdge:{...p.filmEdge,active:true,format:'120_6x7'}};
 expect(fullDelta(active).film_format_mm).toBe(69.5);
 expect(fullDelta({...active,filmEdge:p.filmEdge}).film_format_mm).toBe(44);
});
it('clamps extreme and malformed input without changing controls on older photos',()=>{
 const old=decodeSidecar({params:{sceneMid:.61},decode:{perspective:{horizontal:90}},adjustments:{vibrance:120,hsl:{red:{hue:-49}},channelMixer:{blue:{green:220}}}});
 expect(old.adjustments).toMatchObject({vibrance:100,hsl:{red:{hue:-30}},channelMixer:{blue:{green:100}}});
 expect(old.decode.perspective).toEqual({horizontal:30,vertical:0});
 expect(old.params.sceneCurve.rgb.points[1]).toEqual([.5,.61]);
});
