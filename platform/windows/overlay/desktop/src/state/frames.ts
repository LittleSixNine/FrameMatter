// frames.ts — the pixels on the canvas, outside the reactive store (a 45 MP
// frame is 180 MB; the store carries a version number instead).

import type { RenderReply, RgbaImage } from '../host/client';

export const frameImages: {
  /** The engine's print at the tier it was rendered (sRGB-encoded rgba8). */
  print: RenderReply | null;
  /** The decode as the camera's embedded preview shows it (Original, Before). */
  original: RgbaImage | null;
} = { print: null, original: null };

export const THUMB_EDGE = 320;

/** rgba8 → a small JPEG object URL (for an <img>). */
export async function rgbaToURL(img: RgbaImage, longEdge = THUMB_EDGE,onBlob?:(blob:Blob)=>void): Promise<string | null> {
  try {
    const s = Math.min(1, longEdge / Math.max(img.width, img.height));
    const w = Math.max(1, Math.round(img.width * s));
    const h = Math.max(1, Math.round(img.height * s));
    const src = new ImageData(new Uint8ClampedArray(img.data.buffer as ArrayBuffer, img.data.byteOffset, img.width * img.height * 4), img.width, img.height);
    const bmp = await createImageBitmap(src, { resizeWidth: w, resizeHeight: h, resizeQuality: 'medium' });
    const canvas = new OffscreenCanvas(w, h);
    const ctx=canvas.getContext('2d')!;
    ctx.drawImage(bmp,0,0);
    if(img.displayLut){
      const small=ctx.getImageData(0,0,w,h);
      toDisplay(new Uint8Array(small.data.buffer),img.displayLut);
      ctx.putImageData(small,0,0);
    }
    bmp.close();
    const blob = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.85 });
    onBlob?.(blob);
    return URL.createObjectURL(blob);
  } catch {
    return null;
  }
}

export const makeThumbFromPrint = (img: RgbaImage) => rgbaToURL(img);

// Same trilinear transform as the canvas, only on downsampled thumbnails.
export function toDisplay(data:Uint8Array,lut?:Uint8Array){
  if(!lut)return data;
  for(let i=0;i<data.length;i+=4){
    const r=data[i]!*64/255,g=data[i+1]!*64/255,b=data[i+2]!*64/255;
    const x=Math.min(63,Math.floor(r)),y=Math.min(63,Math.floor(g)),z=Math.min(63,Math.floor(b));
    const off=4*(x+65*(y+65*z));
    for(let k=0;k<3;k++){
      let sum=0;
      for(let j=0;j<8;j++){
        const weight=(j&1?r-x:1-r+x)*(j&2?g-y:1-g+y)*(j&4?b-z:1-b+z);
        sum+=weight*lut[off+k+4*((j&1)+(j&2?65:0)+(j&4?4225:0))]!;
      }
      data[i+k]=Math.round(sum);
    }
  }
  return data;
}
