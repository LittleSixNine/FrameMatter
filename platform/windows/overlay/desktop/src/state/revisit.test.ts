import { expect, it } from 'vitest';
import { RevisitCache } from './revisit';
import type {RenderReply} from '../host/client';
function entry(size:number,tier:RenderReply['tier']='live'){
  const print:RenderReply={width:1,height:1,colorSpace:'srgb',tier,reprinted:false,ms:0,data:new Uint8Array(size)};
  return {print,kind:null,native:{width:1,height:1},metadata:null};
}
it('keeps live prints with a trustworthy key, evicts by bytes and touches on access',()=>{
  const cache=new RevisitCache(12);
  cache.put('',entry(1));
  cache.put('full',entry(3,'full'));
  cache.put('huge',entry(13));
  for(const key of ['','full','huge'])expect(cache.get(key)).toBeUndefined();
  const first=entry(4);
  cache.put('A',first);cache.put('B',entry(8));
  expect(cache.get('A')).toBe(first);
  cache.put('C',entry(5));
  expect(cache.get('B')).toBeUndefined();
  expect(cache.get('A')).toBe(first);
  cache.put('A',entry(8));
  expect(cache.get('C')).toBeUndefined();
  cache.clear();
  expect(cache.get('A')).toBeUndefined();
});

it('replaces a preview with its stamped full print and accounts for retained buffers',()=>{
  const cache=new RevisitCache(12);
  const full=entry(8,'full');
  full.print.printStamp='verified';
  cache.put('A',entry(3));
  cache.put('A',full);
  cache.put('B',entry(4));
  expect(cache.get('A')).toBe(full);
  cache.put('C',entry(5));
  expect(cache.get('A')).toBeUndefined();
});
