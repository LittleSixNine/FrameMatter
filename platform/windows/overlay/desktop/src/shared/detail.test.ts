import {expect,it} from 'vitest';
import {detail,sharpen} from './detail';
import {ADJUSTMENTS_DEFAULT as base,layer2Uniforms,layer2Pixel,PROPHOTO_MID_GREY as mid} from './adjustments';
it('preserves uniform detail, gray pivot and disabled wheels',()=>{
 const pixels=new Uint16Array(100).fill(32768);
 expect(sharpen(pixels,5,5,100)).toEqual(pixels);
 expect(detail(pixels,5,5,100,100)(2,2,32768/65535)).toBeCloseTo(1,7);
 const u=layer2Uniforms({...base,shadowTemp:100,highlightTint:-100,wheelStrength:0,colorBalance:{...base.colorBalance,master:{hue:45,saturation:1,luminance:1}}},mid);
 expect(layer2Pixel([mid,mid,mid],u,null,.5,.5)).toEqual([mid,mid,mid]);
 pixels[0]=0;
 expect(sharpen(pixels,5,5,100)).not.toEqual(pixels);
});
it('red saturation 0.10 becomes 0.19',()=>{
 const u=layer2Uniforms({...base,hsl:{...base.hsl,red:{hue:0,saturation:100,lightness:0}}});
 expect(layer2Pixel([.55,.45,.45],u,null,.5,.5)[0]).toBeCloseTo(.595,6);
});
