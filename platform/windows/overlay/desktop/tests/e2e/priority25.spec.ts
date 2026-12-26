import {test,expect} from '@playwright/test';

test.beforeEach(async({page})=>{
 await page.goto('/?open=&allFeatures=1');
 await page.locator('.thumb').first().click();
 await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
});

test('PRESET-05 missing default and second photo do not break a new frame or override an existing edit',async({page})=>{
 const result=await page.evaluate(async()=>{
   const modules=['/src/state/session.ts','/src/state/settings.ts','/src/host/client.ts','/src/shared/sidecar.ts'];
   const [s,p,h,sc]=await Promise.all(modules.map(k=>import(k)));
   const get=s.sessionStore.getState,setting=p.settingsStore.getState();
   const [a,b,c,d]=get().frames.map((f:{path:string})=>f.path);
   s.setAdjustments((prev:object)=>({...prev,exposure:-1.125}));
   await s.flushSave();
   setting.set('preset','deleted');
   await s.select(b);
   const missing=get().lastError;
   const src=sc.newSidecar();
   src.params.doubleExposure={...src.params.doubleExposure,path:'missing.tif',active:true};
   src.adjustments={...src.adjustments,exposure:1.375};
   const probe=h.host().probe.bind(h.host());
   h.host().probe=(path:string)=>path==='missing.tif'?Promise.reject(Error('offline')):probe(path);
   localStorage.setItem('framematter.windows.looks.v1',JSON.stringify([{id:'new',name:'New',items:['exposure','second'],settings:src}]));
   setting.set('preset','new');
   await s.select(c);
   const state=()=>[get().sidecar.params.doubleExposure.active,get().sidecar.adjustments.exposure];
   const fresh=state(), warning=get().lastError;
   await s.select(a);const previous=state();
   await s.select(d);
   return {fresh,warning,previous,missing};
 });
 expect(result.missing).toContain('preset is missing');
 expect(result.warning).toContain('Second photo unavailable');
 expect(result.fresh).toEqual([false,1.375]);
 expect(result.previous).toEqual([false,-1.125]);
});

test('WIN-68 copy, paste, switch immediately, reopen and start export with the saved edit',async({page})=>{
 const b=await page.evaluate(async()=>{
   const module='/src/state/session.ts',s=await import(module),get=s.sessionStore.getState;
   const [a,b]=get().frames.map((f:{path:string})=>f.path);
   s.setAdjustments((prev:object)=>({...prev,exposure:.875}));
   s.setPages({clipboardGroups:['postDev']});s.copySettings();
   await s.select(b);await s.pasteSettings();await s.select(a);await s.select(b);
   if(get().sidecar.adjustments.exposure!==.875)throw Error('lost paste on first switch');
   return b;
 });
 await page.reload();
 await page.locator('.thumb').nth(1).click();
 await expect(page.getByTestId('tier-badge')).toHaveText('full');
 const current=await page.evaluate(async()=>{
   const module='/src/state/session.ts',s=await import(module),v=s.sessionStore.getState();
   return [v.selection,v.sidecar.adjustments.exposure];
 });
 expect(current).toEqual([b,.875]);
 await page.keyboard.press('Control+e');
 await page.getByTestId('export-run').click();
 await expect(page.getByTestId('batch-summary')).toContainText('Written 1');
});

test('IMAGE-03 WIN-11 hue seam, neutral patches and point-colour preview agree with the output',async({page})=>{
 const results=await page.evaluate(async()=>{
   const mods=['/src/canvas/glRenderer.ts','/src/shared/geometry.ts','/src/shared/adjustments.ts','/src/export/exporter.ts'];
   const [gl,geo,a,ex]=await Promise.all(mods.map(m=>import(m)));
   const renderer=new gl.GLRenderer(document.createElement('canvas'));
   const size={width:32,height:8};
   const data=new Uint8Array(1024);
   const wheel=(degrees:number)=>{
     const f=degrees/60,i=Math.floor(f),t=f-i;
     return [[1,t,0],[1-t,1,0],[0,1,t],[0,1-t,1],[t,0,1],[1,0,1-t]][i]!.map(x=>Math.round(32+190*x));
   };
   for(let i=0;i<256;i++){
     const rgb=i<240?wheel(i*1.5):[127,127,127];
     data.set([...rgb,255],4*i);
   }
   data.set(data.slice(0,4),4*241);
   renderer.setImage({data,...size});
   const sample=a.samplePoint([222/255,32/255,32/255],a.ADJUSTMENTS_DEFAULT,a.SRGB_MID_GREY);
   const pointColor={...sample,hue:15,saturation:-30};
   const repicked=a.samplePoint([.16,.3,.85],{...a.ADJUSTMENTS_DEFAULT,pointColor},a.SRGB_MID_GREY);
   const run=(raw:object)=>{
     const adjustments=a.decodeAdjustments(raw);
     const state={viewport:size,offset:{x:0,y:0},outSize:size,display:geo.GEOMETRY_DEFAULT,editingCrop:null,sourceSize:size,adjustments,compare:0,split:.5,surround:0,rangeOnly:true};
     const gpu=renderer.renderOutput(state,32,8) as Uint8Array;
     const cpu=ex.filePixels(Uint16Array.from(data,n=>n*257),size,geo.GEOMETRY_DEFAULT,adjustments,size,a.SRGB_MID_GREY);
     const px=(i:number)=>Array.from(gpu.slice(i*4,i*4+3));
     return {first:px(0),repeat:px(241),gray:px(255),max:Math.max(...Array.from(gpu,(v,i)=>Math.abs(v-Math.round(cpu[i]/257)))),
       seam:Math.max(...px(0).map((v,i)=>Math.abs(v-px(239)[i]!)))};
   };
   const bands=Object.fromEntries(['red','orange','yellow','green','aqua','blue','purple','magenta'].map((k,i)=>[k,{hue:i%2?12:-12,saturation:30,lightness:-10}]));
   return {repicked,point:run({pointColor}),bands:run({hsl:bands}),reset:run({pointColor:null}),off:run({enabled:false,pointColor})};
 });
 expect(results.repicked).toMatchObject({hue:15,saturation:-30});
 expect(results.point.first).toEqual(results.point.repeat);
 expect(results.point.first).not.toEqual(results.reset.first);
 expect(results.reset).toEqual(results.off);
 for(const result of [results.point,results.bands]){
  expect(result.max).toBeLessThanOrEqual(2);
  expect(result.seam).toBeLessThanOrEqual(14);
  expect(result.gray).toEqual([127,127,127]);
 }
});

test('OUT-08 OUT-12 freezes the recipe and privacy through a failed write and retry',async({page})=>{
 await page.keyboard.press('Control+a');
 await page.keyboard.press('Control+e');
 await page.evaluate(async()=>{
   const mods=['/src/host/client.ts','/src/state/settings.ts','/src/state/session.ts'];
   const [h,p,s]=await Promise.all(mods.map(k=>import(k)));
   const api=h.host(),write=api.exportImage.bind(api);
   const requests:object[]=[];
   Object.assign(window,{requests});
   api.exportImage=async(arg:{path:string;privacy:number})=>{
     requests.push([arg.path,arg.privacy]);
     if(requests.length===1){
       p.settingsStore.getState().set('gps',true);
       p.settingsStore.getState().set('newFolder','new-during-job');
     }
     if(requests.length===2)throw Error('temporary failure');
     return write(arg);
   };
   if(s.sessionStore.getState().picked.length!==8)throw Error('missing selection');
 });
 await page.getByTestId('export-run').click();
 await expect(page.getByTestId('batch-summary')).toContainText('Written 7',{timeout:20000});
 await page.getByTestId('retry').click();
 await expect(page.getByTestId('batch-summary')).toContainText('Written 8');
 const rows=await page.evaluate(()=>(window as unknown as {requests:[string,number][]}).requests);
 expect(rows.length).toBe(9);
 expect(rows.at(-1)).toEqual(rows[1]);
 expect(new Set(rows.map(x=>x[1]))).toEqual(new Set([7]));
 expect(rows.every(x=>!x[0].includes('new-during-job'))).toBe(true);
});

test('IMAGE-09 import settings persist across reset, ordinary paste and reopening',async({page})=>{
 const result=await page.evaluate(async()=>{
   const modules=['/src/state/session.ts','/src/state/settings.ts','/src/shared/params.ts'];
   const [s,p,m]=await Promise.all(modules.map(k=>import(k)));
   const get=s.sessionStore.getState, prefs=p.settingsStore.getState();
   const [a,b,c]=get().frames.map((f:{path:string})=>f.path);
   const set=(value:boolean)=>{prefs.set('importBlue',value);prefs.set('importMapCrop',value)};
   const read=()=>{
    const v=get().sidecar.params;
    return [v.cropScaleOverride,v.blueOverride,
     m.fullDelta({...v,digitalIntermediate:true,scanFilm:false},m.featureGate([],!v.blueOverride)).digital_intermediate_blue_compensation];
   };
   set(true);await s.select(b);
   const initial=read();
   s.setParams((p:object)=>({...p,printBrightnessStops:.5}));
   await s.flushSave();
   set(false);
   s.resetParams();const reset=read();
   s.setGeometry((g:object)=>({...g,crop:{x:.25,y:.25,width:.5,height:.5}}));
   const size=get().sidecar.params.filmFormatMM;
   await s.select(c);const next=read();
   s.copySettings();await s.select(b);await s.pasteSettings();
   const pasted=read();
   await s.select(a);await s.select(b);
   return {initial,reset,next,pasted,reopened:read(),size};
 });
 for(const key of ['initial','reset','pasted','reopened'] as const)expect(result[key],key).toEqual([true,true,true]);
 expect(result.next).toEqual([false,false,false]);
 expect(result.size).toBeGreaterThan(36);
});

test('WIN-63 IME confirmation never commits numeric edits and Escape discards the buffer',async({page})=>{
 await page.keyboard.press('Control+e');
 const line=page.locator('.row').filter({hasText:'Long Edge'}).last();
 const edge=line.locator('input.unit-field');
 if(!await edge.count())await line.getByRole('checkbox').click();
 await expect(edge).toBeVisible();
 const initial=await edge.inputValue();
 await edge.fill('1600');
 await edge.dispatchEvent('keydown',{key:'Enter',isComposing:true});
 await expect(edge).toBeFocused();
 await edge.dispatchEvent('keydown',{key:'Enter',keyCode:229});
 await expect(edge).toBeFocused();
 await edge.press('Escape');
 await expect(edge).toHaveValue(initial);
 await edge.fill('１７００');await edge.blur();
 await expect(edge).toHaveValue('1700');
 const field=page.locator('.row').filter({hasText:'Output sharpening'}).last().locator('.value-field');
 await field.fill('１２');
 await field.dispatchEvent('keydown',{key:'ArrowUp',keyCode:229});
 await expect(field).toHaveValue('１２');
 await field.press('Enter');
 await expect(field).toHaveValue('12.00');
 await field.press('ArrowUp');await field.blur();
 await expect(field).toHaveValue('13.00');
 await field.dblclick();
 await expect(field).toHaveValue('0.00');
});

test('WIN-31 scale and language changes leave navigation reachable',async({page})=>{
 const cdp=await page.context().newCDPSession(page);
 for(const [scale,width,height,language,appScale] of [[1,1600,960,'english',100],[1.5,1100,680,'simplifiedChinese',125],[2,1280,800,'english',115]] as const){
  await cdp.send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:scale,mobile:false});
  await page.evaluate(async([lang,size])=>{
   const module='/src/state/settings.ts',s=(await import(module)).settingsStore.getState();
   s.set('language',lang);s.set('interfaceScale',size);
  },[language,appScale] as const);
  await expect.poll(()=>page.evaluate(()=>window.devicePixelRatio)).toBe(scale);
  for(const tab of ['effects','presets','crop','film']){
   const button=page.getByTestId('tab-'+tab);
   await button.click({timeout:3000});
   await expect(button).toHaveAttribute('aria-pressed','true');
   await expect(button).toBeInViewport();
  }
 }
});

test('OUT-08 stops at the first failed file and retries the unfinished queue once',async({page})=>{
 await page.evaluate(async()=>{
   const mods=['/src/host/client.ts','/src/state/settings.ts'];
   const [h,p]=await Promise.all(mods.map(k=>import(k)));
   p.settingsStore.getState().set('stopOnError',true);
   const api=h.host(),write=api.exportImage.bind(api);
   const calls:string[]=[];Object.assign(window,{calls});
   api.exportImage=async(arg:{path:string})=>{
    calls.push(arg.path);if(calls.length===2)throw Error('test failure');
    return write(arg);
   };
 });
 await page.keyboard.press('Control+a');await page.keyboard.press('Control+e');
 await page.getByTestId('export-run').click();
 const summary=page.getByTestId('batch-summary');
 await expect(summary).toContainText('Written 1 · Skipped 0 · Failed 1 · Stopped',{timeout:16000});
 await page.getByTestId('retry').click();
 await expect(summary).toContainText('Written 8',{timeout:20000});
 const calls=await page.evaluate(()=>(window as unknown as {calls:string[]}).calls);
 expect(calls).toHaveLength(9);
 expect(new Set(calls)).toHaveProperty('size',8);
 expect(calls[2]).toBe(calls[1]);
});

test('WIN-60 card session isolates five compositions and closes on rendering failure',async({page})=>{
 const data=await page.evaluate(async()=>{
  const mods=['/src/panels/LookPreview.tsx','/src/state/session.ts','/src/shared/sidecar.ts','/src/shared/params.ts','/src/shared/effects.ts','/src/host/client.ts'];
  const [view,s,sc,m,fx,h]=await Promise.all(mods.map(k=>import(k)));
  const api=h.host(),open=api.open.bind(api),close=api.close.bind(api);
  const before=s.sessionStore.getState().selection;
  const captures:unknown[]=[],opened:string[]=[],closed:string[]=[],sizes:number[][]=[];
  api.open=async(path:string,p:object,d:object)=>{
    captures.push([path,d]);
    const out=await open(path,p,d);opened.push(out.session);return out;
  };
  api.close=async(id:string)=>{closed.push(id);return close(id)};
  for(const op of ['raw','perspective','crop','pair','overlay','fail']){
   const item=sc.newSidecar();
   if(op==='perspective')item.decode.perspective={vertical:5,horizontal:3};
   if(op==='crop')item.geometry={...item.geometry,crop:{x:.25,y:0,width:.5,height:1}};
   if(op==='pair'){
    const hole={...fx.holeDefault,decode:item.decode};
    item.params.pair={left:{...hole,path:'left.dng'},right:{...hole,path:'right.dng'},turned:false,spacing:1};
   }
   if(op==='overlay')item.params.doubleExposure={...item.params.doubleExposure,path:'second.dng',active:true};
   if(op==='fail')api.render=async()=>{throw Error('card aborted')};
   try{
    const card=await view.previewPixels('main.dng',item,m.featureGate([]));
    sizes.push([card.width,card.height,card.data.length]);
   }catch(e){if(op!=='fail'||!String(e).includes('card aborted'))throw e}
  }
  return {captures,opened,closed,sizes,unchanged:before===s.sessionStore.getState().selection};
 });
 expect(data.unchanged).toBe(true);
 expect(data.sizes).toHaveLength(5);
 expect(data.opened).toHaveLength(6);
 expect(data.closed).toEqual(data.opened);
 expect(data.captures[1]).toMatchObject(['main.dng',{perspective:{vertical:5,horizontal:3}}]);
 expect(data.captures[3]).toMatchObject(['left.dng',{composition:{pair:{right:{path:'right.dng'}}}}]);
 expect(data.captures[4]).toMatchObject(['main.dng',{composition:{overlay:{path:'second.dng'}}}]);
 for(const [w,h,bytes] of data.sizes){
  expect(w).toBeLessThanOrEqual(360);expect(h).toBeLessThanOrEqual(270);expect(bytes).toBe(w!*h!*4);
 }
 expect(data.sizes[0]).not.toEqual(data.sizes[2]);
});

test('WIN-45 sync retries only failed inactive targets and exports after reopening',async({page})=>{
 const v=await page.evaluate(async()=>{
  const mods=['/src/state/session.ts','/src/platform/index.ts','/src/shared/sidecar.ts'];
  const [s,p,sc]=await Promise.all(mods.map(k=>import(k)));
  const get=s.sessionStore.getState,api=p.platform();
  const [a,b,c]=get().frames.map((f:{path:string})=>f.path);
  s.setParams((v:{filmEdge:object})=>({...v,filmEdge:{...v.filmEdge,active:true}}));
  await s.flushSave();
  const save=api.sidecarSave.bind(api),calls:string[]=[];
  api.sidecarSave=async(path:string,value:unknown)=>{
   if(path!==a)calls.push(path);
   if(path===c&&calls.length===2)throw Error('offline');
   return save(path,value);
  };
  s.togglePick(b);s.togglePick(c);
  await s.syncSettings(['edge','paperBorder']);
  const failed=get().failedSync?.failed;
  await s.retrySync();
  const stored=await Promise.all([b,c].map(async path=>sc.decodeSidecar(await api.sidecarLoad(path)).params));
  await s.select(c);
  return {b,c,calls,failed,total:get().picked.length,retry:get().failedSync?.failed,stored:stored.map(x=>[x.filmEdge.active,x.paperBorder]),active:get().sidecar.params.filmEdge.active};
 });
 expect(v.calls).toEqual([v.b,v.c,v.c]);
 expect(v.failed).toEqual([v.c]);
 expect(v.retry).toBeUndefined();
 expect(v.stored).toEqual([[true,''],[true,'']]);
 expect(v.active).toBe(true);
 expect(v.total).toBe(3);
 await page.keyboard.press('Control+e');await page.getByTestId('export-run').click();
 await expect(page.getByTestId('batch-summary')).toContainText('3/3 · Written 3 · Skipped 0 · Failed 0',{timeout:15000});
});

test('PROJ-04 retry a failed save without changing selection, keep the latest edit',async({page})=>{
 await page.setViewportSize({width:1100,height:680});
 const path=await page.evaluate(async()=>{
  const mods=['/src/state/session.ts','/src/platform/index.ts','/src/state/settings.ts'];
  const [s,p,k]=await Promise.all(mods.map(m=>import(m)));
  k.settingsStore.getState().set('autoSave',30);
  const api=p.platform(),original=api.sidecarSave.bind(api);
  let left=2;
  api.sidecarSave=(...args:unknown[])=>{
   if(left-->0)throw Error('locked test project');
   return original(...args);
  };
  s.setAdjustments((a:object)=>({...a,exposure:.375}));
  if(await s.flushSave())throw Error('unexpected success');
  return s.sessionStore.getState().selection;
 });
 const retry=page.getByRole('button',{name:'Retry save',exact:true});
 await expect(retry).toBeInViewport();
 await retry.click();
 await expect(page.getByTestId('status')).toContainText('locked test project');
 await page.evaluate(async()=>{
  const m='/src/state/session.ts',s=await import(m);
  s.setAdjustments((a:object)=>({...a,exposure:1.125}));
 });
 await retry.click();
 await expect(retry).toHaveCount(0);
 const saved=await page.evaluate(async()=>{
  const mods=['/src/state/session.ts','/src/platform/index.ts'];
  const [s,p]=await Promise.all(mods.map(m=>import(m)));
  const a=s.sessionStore.getState(),raw=await p.platform().sidecarLoad(a.selection);
  return [a.selection,a.lastError,raw.adjustments.exposure];
 });
 expect(saved).toEqual([path,null,1.125]);
});
