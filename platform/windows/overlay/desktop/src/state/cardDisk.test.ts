import {expect,it,vi} from 'vitest';
import * as client from '../host/client';
import {newSidecar} from '@shared/sidecar';
import {cardBudget,limitGB} from './cardDisk';
import {SETTINGS_DEFAULT} from './settings';
import {nextCardPath,sessionStore} from './session';
import {previewPixels,cardCanvasReady,contractPixels,expandPixels} from '../panels/LookPreview';
import {clearCards,put,cards} from './cardCache';

it('defaults to its own 2 GB budget, preserving the two existing limits',()=>{
  expect(SETTINGS_DEFAULT).toMatchObject({cardGB:2,developGB:8,diskMB:512});
  for(let n=1;n<=10;n++)expect(limitGB(n)).toBe(n);
  for(const n of [0,-1,1.5,11,Infinity,NaN])expect(limitGB(n)).toBe(2);
});
it('uses Mac Build 6 free plus reclaimable space, capped by the user limit',()=>{
  expect(cardBudget(2,null,7e8)).toBe(2e9);
  expect(cardBudget(1,95e9,0)).toBe(1e9);
  expect(cardBudget(10,5e9,1e9)).toBe(6e8);
  expect(cardBudget(10,5.4e9,6e8)).toBe(6e8);
  expect(cardBudget(2,0,0)).toBe(0);
  expect(cardBudget(2,199,50)).toBe(24);
});
it('uses exactly the old rounding at every sample value',()=>{
  const byte=Uint8Array.from({length:256},(_,i)=>i);
  const wide=Uint16Array.from({length:65536},(_,i)=>i);
  expect(expandPixels(byte)).toEqual(Uint16Array.from(byte,n=>257*n));
  const out=contractPixels(wide);
  expect(out.every((v,i)=>v===Math.round(i/257))).toBe(true);
  expect(contractPixels(expandPixels(byte))).toEqual(byte);
});
it('uses one visible neighbour in either direction, no speculation on jumps',()=>{
  const paths=['a.nef','c.png','b.jpg','d.tif'];
  expect(nextCardPath(paths,'a.nef',null)).toBe('c.png');
  expect(nextCardPath(paths,'c.png','a.nef')).toBe('b.jpg');
  expect(nextCardPath(paths,'b.jpg','d.tif')).toBe('c.png');
  expect(nextCardPath(paths,'a.nef','c.png')).toBeUndefined();
  expect(nextCardPath(paths,'b.jpg','a.nef')).toBeUndefined();
  expect(nextCardPath(paths,'other',null)).toBeUndefined();
});
it('fences in-flight RAM cards on clear',()=>{
  put('card:a','alpha');clearCards();expect(cards.size).toBe(0);
});

it('waits for the main photo even if all four disk cards arrived before open',()=>{
  const ready={engineSession:'s1',badge:'full',developing:false,printActivity:null} as const;
  expect(cardCanvasReady({...ready,engineSession:null,badge:null})).toBe(false);
  expect(cardCanvasReady({...ready,developing:true})).toBe(false);
  expect(cardCanvasReady({...ready,badge:'live'})).toBe(false);
  expect(cardCanvasReady(ready)).toBe(true);
});

it('returns finished pixels before the comparison image releases the host queue',async()=>{
  let release!:()=>void;
  const ack=new Promise<void>(resolve=>{release=resolve});
  const close=vi.fn(()=>ack);
  const host=vi.spyOn(client,'host').mockReturnValue({
    open:async()=>({session:'card-1'}),
    render:async()=>({width:3,height:2,data:new Uint8Array(24).fill(255)}),close
  } as unknown as client.Host);
  try{
    const sc=newSidecar();
    sc.placementNeedsFit=false;
    const pixels=previewPixels('a.jpg',sc,sessionStore.getState().gate);
    const result=await Promise.race([pixels,new Promise<null>(r=>setTimeout(()=>r(null),180))]);
    expect(close).toHaveBeenCalledWith('card-1');
    expect(result?.width).toBe(360);
    expect(result?.height).toBe(240);
    expect(result?.data[3]).toBe(255);
  }finally{release();host.mockRestore()}
});
