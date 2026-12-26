import {expect,it} from 'vitest';
import {GLRenderer, type DrawState} from './glRenderer';
import {ADJUSTMENTS_DEFAULT} from '@shared/adjustments';
import {GEOMETRY_DEFAULT} from '@shared/geometry';

// Command count only. A real WebView is still required for pixel checks.
it('sends just viewport changes during a pan, then refreshes the grade on edit, compare and output',()=>{
  const commands:string[]=[];
  const gl=new Proxy({
    getParameter:()=>16384,
    OUT_OF_MEMORY:1285,
    getError:()=>0,
    getUniformLocation:(_program:unknown,name:string)=>name,
    getProgramParameter:()=>true,
    getShaderParameter:()=>true,
  },{get(obj,key){
    if(key in obj)return Reflect.get(obj,key);
    return (arg:string)=>{
      if(String(key).startsWith('uniform'))commands.push(arg);
      if(key==='drawArrays')commands.push('draw');
      if(key==='texImage2D')commands.push('upload');
      return {};
    };
  }});
  const r=new GLRenderer({getContext:()=>gl} as unknown as HTMLCanvasElement);
  const size={width:30,height:20};
  const state:DrawState={viewport:size,outSize:size,sourceSize:size,display:GEOMETRY_DEFAULT,
    adjustments:ADJUSTMENTS_DEFAULT,compare:0,offset:{x:0,y:0},editingCrop:null,split:.5,surround:.5};
  r.setImage({...size,data:new Uint8Array(30*20*4)});
  r.draw(state);
  for(let i=1;i<=30;i++)r.draw({...state,offset:{x:i,y:0}});
  const count=(name:string)=>commands.filter(v=>v===name).length;
  expect(count('draw')).toBe(31);
  expect(count('uOffset')).toBe(31);
  expect(count('lExposure')).toBe(1);
  const edit={...state,adjustments:{...ADJUSTMENTS_DEFAULT,exposure:.75}};
  r.draw(edit);
  expect(count('lExposure')).toBe(2);
  r.draw({...edit,rangeOnly:true});
  expect(count('rangeOnly')).toBe(3);
  r.renderOutput(edit,30,20);
  expect(count('rangeOnly')).toBe(4);
  r.releaseFrames();
  r.draw(edit);
  expect(count('lExposure')).toBe(5);
  const a={...size,tier:'full',printStamp:'a',data:new Uint8Array(30*20*4)};
  const b={...a,printStamp:'b',data:new Uint8Array(a.data.length).fill(4)};
  const before=count('upload');
  r.setImage(a);r.setImage(b);
  for(let i=0;i<15;i++){r.setImage(a);r.setImage(b)}
  expect(count('upload')-before).toBe(2);
  r.setImage({...a,data:a.data.slice()});
  expect(count('upload')-before).toBe(3);
  r.releaseFrames();
  const cleared=count('upload');
  r.setImage(b);
  expect(count('upload')-cleared).toBe(1);
});

// Emulate allocation failure in WebGL, without asking a machine to exhaust
// its graphics memory. Assert the identity and dimensions of every retry.
it('releases the spare texture under GPU pressure and retries the exact pixels',()=>{
  const uploads:unknown[][]=[];
  let released=0;
  let error=0;
  const gl=new Proxy({
    getParameter:()=>16384,
    OUT_OF_MEMORY:1285,
    getError:()=>{const last=error;error=0;return last},
    getProgramParameter:()=>true,
    getShaderParameter:()=>true,
    texImage2D:(...args:unknown[])=>uploads.push(args),
    deleteTexture:()=>released++,
  },{get(obj,key){return key in obj ? Reflect.get(obj,key) : ()=>({})}});
  const r=new GLRenderer({getContext:()=>gl} as unknown as HTMLCanvasElement);
  const frame=(value:number)=>({width:12,height:6,tier:'full',printStamp:String(value),data:new Uint8Array(12*6*4).fill(value)});
  const a=frame(1),b=frame(2);
  r.setImage(a);
  const initial=uploads.length;
  error=gl.OUT_OF_MEMORY;
  r.setImage(b);
  expect(released).toBe(1);
  expect(uploads.length).toBe(initial+2);
  for(const args of uploads.slice(initial)){
    expect(args.slice(3,5)).toEqual([12,6]);
    expect(args[8]).toBe(b.data);
  }
  r.setImage(a);
  expect(uploads.length).toBe(initial+3);
  expect(uploads.at(-1)?.[8]).toBe(a.data);
  r.setImage(b);
  expect(uploads.length).toBe(initial+3);
  // Never treat two separate images with an identical stamp as one texture.
  const copy=frame(2);
  r.setImage(copy);
  expect(uploads.at(-1)?.[8]).toBe(copy.data);
});
