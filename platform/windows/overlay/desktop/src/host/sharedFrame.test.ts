import {it,expect,vi} from 'vitest';
import {receiveFrame,type FrameBridge} from './sharedFrame';
import {encodeFrame} from '@shared/framing';

function mockBridge(){
  let listener:Parameters<FrameBridge['addEventListener']>[1]|undefined;
  const release=vi.fn((buffer:ArrayBuffer)=>{new Uint8Array(buffer).fill(0)});
  const bridge:FrameBridge={
    addEventListener:(_,callback)=>{listener=callback},
    removeEventListener:(_,callback)=>{if(callback===listener)listener=undefined},
    releaseBuffer:release
  };
  const send=(data:Uint8Array,ticket='ours',size=data.byteLength)=>{
    listener?.({additionalData:{frameTicket:ticket,size},getBuffer:()=>data.buffer as ArrayBuffer});
  };
  return {bridge,release,send,attached:()=>!!listener};
}

it('copies only its own complete mapping, then relinquishes it before display',async()=>{
  const f=mockBridge(),ack=vi.fn(async()=>true);
  const original=encodeFrame({ok:true},new Uint8Array([1,7,9,255]));
  const received=await receiveFrame(f.bridge,'ours',async()=>{
    f.send(original,'unrelated');
    f.send(original.slice());
    return new ArrayBuffer(1);
  },ack);
  expect(new Uint8Array(received)).toEqual(original);
  expect(ack).toHaveBeenCalledExactlyOnceWith('ours');
  expect(f.release).toHaveBeenCalledTimes(1);
  expect(f.attached()).toBe(false);
});

it('keeps the native response for truncated or wrong-sized frames',async()=>{
  const f=mockBridge(),ack=vi.fn(async()=>true);
  const original=encodeFrame({ok:true},new Uint8Array([2,5,8,255]));
  const received=await receiveFrame(f.bridge,'ours',async()=>{
    f.send(original.slice(0,-1));
    f.send(original.slice(),'ours',2000);
    return original.buffer as ArrayBuffer;
  },ack);
  expect(received).toBe(original.buffer);
  expect(f.release).toHaveBeenCalledTimes(2);
  expect(ack).not.toHaveBeenCalled();
  expect(f.attached()).toBe(false);
});

it('honours a fallback response after a late acknowledgement and cleans up on error',async()=>{
  const f=mockBridge();
  const original=encodeFrame({ok:true},new Uint8Array([4,1,2,3]));
  const received=await receiveFrame(f.bridge,'ours',async()=>{
    f.send(original.slice());
    return original.buffer as ArrayBuffer;
  },async()=>{throw Error('late')});
  expect(received).toBe(original.buffer);
  await expect(receiveFrame(f.bridge,'ours',async()=>{throw Error('cancelled')},async()=>{})).rejects.toThrow('cancelled');
  expect(f.attached()).toBe(false);
});
