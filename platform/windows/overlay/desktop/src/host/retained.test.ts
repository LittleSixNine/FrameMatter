import {expect,it,vi} from 'vitest';
import {Host,type RenderReply} from './client';
import type {Transport} from './transport';

it('only accepts missing pixel bodies for the exact retained display record',async()=>{
  const retained:RenderReply={tier:'full',colorSpace:'prophoto',width:2,height:1,ms:1,
    reprinted:false,data:new Uint8Array(8),printStamp:'correct'};
  const image={width:2,height:1,row_bytes:8,format:'rgba8',color_space:'prophoto'};
  const result={image,print_stamp:'correct',same_print:true};
  const request=vi.fn(async()=>({result,payload:new Uint8Array()}));
  const h=new Host({request} as unknown as Transport);
  expect(await h.render('A','full',{retained})).toBe(retained);
  await expect(h.render('A','full')).rejects.toThrow('Retained');
  await expect(h.render('A','live',{retained})).rejects.toThrow('Retained');
  result.print_stamp='other';
  await expect(h.render('A','full',{retained})).rejects.toThrow('Retained');
  result.same_print=false;
  request.mockResolvedValueOnce({result,payload:new Uint8Array(8).fill(44)});
  const frame=await h.render('A','full',{retained});
  expect(frame.data[0]).toBe(44);
  expect(frame.printStamp).toBe('other');
});
