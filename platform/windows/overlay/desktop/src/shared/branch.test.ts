import {it,expect} from 'vitest';
import {applyClip,type ClipboardGroup} from './clipboard';
import {newSidecar} from './sidecar';
import {newerWindows} from '../panels/Services';

const original=newSidecar();
const edited={...original,adjustments:{...original.adjustments,exposure:1.25},
  decode:{...original.decode,perspective:{vertical:5,horizontal:-2},rawInterpretation:'legacy' as const}};
const paste=(groups:ClipboardGroup[],raw=true)=>applyClip({groups,settings:edited,sourceName:'x'},original,raw);
it('05.03 post only',()=>{
  const p=paste(['postDev'],false);
  expect(p.adjustments.exposure).toBe(1.25);
  expect(p.decode).toEqual(original.decode);
});
it('05.03 perspective only',()=>{
  expect(paste(['perspective']).decode).toEqual({...original.decode,perspective:edited.decode.perspective});
});
it('05.03 interpretation only',()=>{
  expect(paste(['rawInterpretation']).decode).toEqual({...original.decode,rawInterpretation:'legacy'});
});
it('05.03 no RAW changes on JPEG or when empty',()=>{
  expect(paste(['perspective','rawInterpretation'],false)).toEqual(original);
  expect(paste([])).toEqual(original);
});
const release=(v:string)=>({tag_name:v,assets:[{name:'x.zip'}]});
it('25.05 ignore Mac, drafts, previews, no binaries, equal and older',()=>{
  expect(newerWindows([release('v80'),release('windows-v0.2'),release('windows-v0.1'),
    {...release('windows-v0.3'),draft:true},{...release('windows-v0.3'),prerelease:true},
    {...release('windows-v4.0'),assets:[]}],'0.2.0')).toBeUndefined();
});
it('25.05 numeric highest eligible version',()=>{
  expect(newerWindows(['windows-v0.9','windows-v0.10.2','windows-v0.10'].map(release),'0.2')).toBe('0.10.2');
});
