import {it,expect} from 'vitest';
import {nativePrintEligible, filePixels} from './exporter';
import {DEFAULT_RECIPES} from './recipes';
import {newSidecar} from '@shared/sidecar';
import {PROPHOTO_MID_GREY} from '@shared/adjustments';

const recipe=DEFAULT_RECIPES[0]!;
const frame={...newSidecar(),session:'s',path:'x.raw',native:{width:381,height:253}};
const methods=['display_lut','native_print_output'];
it('only takes the native path for an unmodified output layer',()=>{
  expect(nativePrintEligible(recipe,frame,methods)).toBe(true);
  expect(nativePrintEligible(recipe,frame,['display_lut'])).toBe(false);
  for(const r of [{longEdge:120},{sharpen:1},{format:'di' as const}])
    expect(nativePrintEligible({...recipe,...r},frame,methods)).toBe(false);
  for(const f of [
    {geometry:{...frame.geometry,flipV:true}},
    {geometry:{...frame.geometry,angle:.001}},
    {params:{...frame.params,paperBorder:'paper'}},
    {adjustments:{...frame.adjustments,temperature:.01}},
    {adjustments:{...frame.adjustments,texture:1}},
    {adjustments:{...frame.adjustments,shadowTemp:2}},
  ])expect(nativePrintEligible(recipe,{...frame,...f},methods)).toBe(false);
});
it('a neutral identity file pass preserves every 16 bit code at an odd size',()=>{
  const n=frame.native;
  const input=Uint16Array.from({length:n.width*n.height*4},(_,i)=>i%4===3?65535:Math.floor(i/4)*(i%4*12+1));
  const px=filePixels(input,n,frame.geometry,frame.adjustments,n,PROPHOTO_MID_GREY);
  expect(px.every((value,i)=>input[i]===value)).toBe(true);
});
