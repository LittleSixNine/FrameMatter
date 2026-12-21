import {it,expect} from 'vitest';
import {gates,printGeometry,sourceRequest} from './effects';
import {newSidecar,encodeSidecar,decodeSidecar} from './sidecar';
import {FILM_EDGE_FORMATS,fullDelta} from './params';
import {GEOMETRY_DEFAULT} from './geometry';

it('frames before film and preserves the unframed crop on save, rotate and disable',()=>{
  expect(FILM_EDGE_FORMATS).toHaveLength(16);
  for(const format of FILM_EDGE_FORMATS){
    const sc=newSidecar();
    sc.geometry={...sc.geometry,angle:4,quarterTurns:1};
    const gateCrop={...sc.geometry,crop:{x:.1,y:.2,width:.7,height:.6}};
    sc.params.filmEdge={...sc.params.filmEdge,active:true,format,gateCrop};
    const copy=decodeSidecar(encodeSidecar(sc));
    const [a,b]=gates[format]!;
    expect(sourceRequest('a.tif',copy).decode?.composition).toMatchObject({gate:{ratio:a/b,geometry:{angle:4,quarterTurns:1,crop:gateCrop.crop}}});
    expect(printGeometry(copy)).toEqual(GEOMETRY_DEFAULT);
    expect(fullDelta(copy.params)).toMatchObject({overscan_format:format,film_format_mm:a});
    copy.params.filmEdge.active=false;
    expect(printGeometry(copy)).toEqual(sc.geometry);
    expect(sourceRequest('a.tif',copy).decode?.composition).toBeUndefined();
  }
});
it('keeps leak, date and damage controls independent and migrates 0.1 dates',()=>{
  const sc=newSidecar(),p=sc.params;
  p.filmEdge.active=true;p.printEffects=true;
  Object.assign(p.dateBack,{active:true,stamp:'2026-12-16T18:10:14',order:'dayTime',underline:true,size:3});
  Object.assign(p,{leakAmount:.8,leakIndex:38,ageAmount:.6,ageRotation:2,ageBorder:true});
  p.wide.flip=3;
  const copy=decodeSidecar(encodeSidecar(sc));
  expect(fullDelta(copy.params)).toMatchObject({date_imprint_text:'16 18 10',date_imprint_time_underline:true,date_imprint_size:1,aging_rotation:2,aging_border_only:true,wide_leak_active:true,wide_leak_anchor_x:.27,wide_leak_flip:3});
  copy.params.leaksEnabled=false;
  expect(fullDelta(copy.params)).toMatchObject({wide_leak_active:false,aging_active:true});
});

it('routes date-only geometry through the negative and selects stock markings by gauge',()=>{
  const sc=newSidecar();
  sc.geometry={...sc.geometry,angle:3};
  sc.params.dateBack.active=true;
  expect(sourceRequest('frame.tif',sc).decode?.composition).toMatchObject({gate:{ratio:0,geometry:{angle:3}}});
  expect(printGeometry(sc)).toEqual(GEOMETRY_DEFAULT);
  sc.params.filmStock='kodak_gold_200';
  sc.params.filmEdge={...sc.params.filmEdge,active:true,format:'120_6x17',orientation:-1};
  expect(sourceRequest('frame.tif',sc).decode?.composition).toMatchObject({gate:{ratio:3,orientation:-1}});
  expect(fullDelta(sc.params).overscan_edge_text).toBe('KODAK 200');
  sc.params.filmEdge.format='135';
  expect(fullDelta(sc.params).overscan_edge_text).toBe('KODAK GB 200-7');
});

it('limits dates to 135 frames and medium-format margins',()=>{
  for(const format of FILM_EDGE_FORMATS){
    const p=newSidecar().params;
    Object.assign(p.filmEdge,{active:true,format});
    Object.assign(p.dateBack,{active:true,placement:'frame'});
    const out=fullDelta(p);
    if(['135','135_half'].includes(format))expect(out.date_imprint_placement).toBe('frame');
    else if(['120_645','120_6x6','120_6x7','120_6x8','120_6x9'].includes(format))
      expect(out.date_imprint_placement).toBe('rebate');
    else expect(out.date_imprint_active).toBe(false);
  }
});

it('keeps the Mac date face, leap day, margin and time marks across a roundtrip',()=>{
 const sc=decodeSidecar({params:{dateBack:{active:true,face:'lcd',lcdStyle:'classicMiniItalic',timeMark:'underline',
  marginPercent:17,customDateTime:'2024:02:29 08:07:06',order:'dayTime'}}});
 const encoded=encodeSidecar(sc);
 expect(encoded.params).toMatchObject({dateBack:{face:'lcd',lcdStyle:'classicMiniItalic',timeMark:'underline',
  marginPercent:17,customDateTime:'2024:02:29 08:07:06'}});
 expect(fullDelta(decodeSidecar(encoded).params)).toMatchObject({date_imprint_style:'dseg_mini_italic',
  date_imprint_text:'29 08 07',date_imprint_margin:17,date_imprint_time_underline:true});
 expect(decodeSidecar({params:{dateBack:{face:'dots'}}}).params.dateBack.margin).toBe(-1);
});

it('only sends enabled lens corrections with a RAW decode',()=>{
 const sc=newSidecar();
 sc.decode.lensCorrection=true;
 expect(sourceRequest('photo.ARW',sc).decode?.lens_correction).toBe(true);
 expect(sourceRequest('photo.png',sc).decode?.lens_correction).toBeUndefined();
});
