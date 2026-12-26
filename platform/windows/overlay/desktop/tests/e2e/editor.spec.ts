// Layout and behaviour of the editor against the in-page mock host.

import { expect, test, type Page } from '@playwright/test';

async function openRoll(page: Page) {
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full', { timeout: 20_000 });
}

const state = (page: Page, expr: string) =>
  page.evaluate((e) => {
    const s = (window as unknown as { __spk: { sessionStore: { getState(): unknown } } }).__spk.sessionStore.getState();
    return new Function('s', `return ${e}`)(s);
  }, expr);

test('the window: right inspector, the bar, the canvas, the filmstrip', async ({ page }) => {
  await openRoll(page);
  await expect(page.getByTestId('tab-film')).toContainText('Film');
  await expect(page.getByTestId('right-rail')).toContainText('Film');
  await expect(page.locator('.thumb')).toHaveCount(8);
  await expect(page.getByTestId('histogram')).toBeVisible();
  await expect(page.getByTestId('navigator')).toHaveCount(0);
  await page.keyboard.press('Control+=');
  await expect(page.getByTestId('navigator').locator('canvas')).toBeVisible();
});

test('a film edit reaches the sidecar and the engine', async ({ page }) => {
  await openRoll(page);
  await page.locator('[data-section="film"] .disclosure').click();
  await page.locator('[data-stock="kodak_gold_200"]').click();
  expect(await state(page, 's.sidecar.params.filmStock')).toBe('kodak_gold_200');
  await expect(page.getByTestId('tier-badge')).toHaveText('full', { timeout: 20_000 });
  await page.keyboard.press('Control+z');
  expect(await state(page, 's.sidecar.params.filmStock')).toBe('kodak_portra_400');
});

test('trap 32: an arrow typed in a field does not change the frame', async ({ page }) => {
  await openRoll(page);
  const first = await state(page, 's.selection');
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  const field = page.getByRole('textbox', { name: 'Film Exposure value' });
  await field.click();
  await page.keyboard.press('ArrowLeft');
  await page.keyboard.press('ArrowRight');
  expect(await state(page, 's.selection')).toBe(first);
  await page.keyboard.press('Escape');
  await page.getByTestId('canvas').click();
  await page.keyboard.press('ArrowRight');
  await expect.poll(() => state(page, 's.selection')).not.toBe(first);
});

test('a quarter turn swaps the output size readout', async ({ page }) => {
  await openRoll(page);
  await page.getByTestId('tab-crop').click();
  const before = await page.getByTestId('crop-size').textContent();
  await page.getByTestId('rotate-right').click();
  const after = await page.getByTestId('crop-size').textContent();
  const [w, h] = before!.split(' · ')[0]!.split(' × ');
  expect(after!.startsWith(`${h} × ${w}`)).toBe(true);
});

test('the language switch renames the rails', async ({ page }) => {
  await openRoll(page);
  await page.evaluate(() => (window as unknown as { __spk: { settingsStore: { getState(): { set(k: string, v: string): void } } } }).__spk.settingsStore.getState().set('language', 'simplifiedChinese'));
  await expect(page.getByTestId('tab-film')).toContainText('胶片');
  await page.evaluate(() => (window as unknown as { __spk: { settingsStore: { getState(): { set(k: string, v: string): void } } } }).__spk.settingsStore.getState().set('language', 'english'));
  await expect(page.getByTestId('tab-film')).toContainText('Film');
});

test('the export page names the file and holds the frame while it runs', async ({ page }) => {
  await openRoll(page);
  await page.getByTestId('export-button').click();
  await expect(page.getByTestId('export-page')).toBeVisible();
  await page.locator('[data-section=exp-naming] .section-toggle[aria-expanded=false]').click();
  await expect(page.getByTestId('export-sample')).toContainText('DSC_0001_kodak_portra_400');
  await page.getByTestId('export-run').click();
  await expect.poll(() => state(page, 's.batchExporting')).toBe(false);
  await expect(page.getByTestId('export-page')).toContainText('DSC_0001');
});

test('monochrome pairing, history, comparison, sync and a two-frame export', async ({ page }) => {
  await openRoll(page);
  await page.locator('[data-section="film"] .disclosure').click();
  await page.locator('[data-stock="kodak_tri_x_400"]').click();
  expect(await state(page, 's.sidecar.params.printStock')).toBe('ilford_multigrade_iv_rc');
  await page.keyboard.press('Control+z');
  expect(await state(page, 's.sidecar.params.filmStock')).toBe('kodak_portra_400');
  await page.keyboard.press('Control+Shift+z');
  expect(await state(page, 's.sidecar.params.filmStock')).toBe('kodak_tri_x_400');
  await page.keyboard.press('y');
  await expect.poll(() => state(page, 's.comparing')).toBeTruthy();
  await page.keyboard.press('y');
  const second = page.locator('[data-path$="DSC_0002.NEF"]');
  await second.click({ modifiers: ['Meta'] });
  expect(await state(page,'s.picked.length')).toBe(2);
  await page.keyboard.press('Control+Shift+s');
  await expect.poll(() => state(page,'s.status')).toMatch(/Synced|已同步/);
  await page.getByTestId('export-button').click();
  await page.getByTestId('export-run').click();
  await expect(page.getByTestId('export-page')).toContainText('DSC_0002', {timeout:30000});
  await expect.poll(() => state(page,'s.batchExporting')).toBe(false);
  await page.keyboard.press('Escape');
  await second.click();
  await expect.poll(() => state(page, 's.sidecar.params.filmStock')).toBe('kodak_tri_x_400');
});

test('applies a scene fit and resets it', async ({ page }) => {
  await openRoll(page);
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  await page.locator('[data-section="scenePlacement"] .disclosure').click();
  await page.getByTestId('scene-auto').click();
  await expect.poll(() => state(page, 's.sidecar.params.sceneLatitude.active')).toBe(true);
  await page.getByTestId('scene-reset').click();
  await expect.poll(() => state(page, 's.sidecar.params.sceneLatitude.active')).toBe(false);
});

test('scoped photo preview, update, copy, filters, batch, undo, reload and delete',async({page})=>{
  await openRoll(page);
  await page.locator('[data-section="film"] .disclosure').click();
  await page.locator('[data-stock="kodak_gold_200"]').click();
  const tab=(name:string)=>page.getByTestId('tab-'+name).click();
  await tab('presets');
  await page.getByRole('button',{name:/New/}).click();
  await page.locator('[name=name]').fill('Warm');
  await page.locator('[name=category]').fill('Film');
  await page.locator('details').filter({has:page.locator('input[value=exposure]')}).locator('summary').click();
  await page.locator('input[value=exposure]').check();
  await page.locator('[type=submit]').click();
  await expect(page.locator('.look-image img')).toBeVisible();
  await page.locator('.star').click();
  await page.locator('.preset-filters select').selectOption('Film');
  await page.locator('.look-active button').first().click();
  await page.getByText('Save as new').click();
  await expect(page.locator('.apply-look')).toHaveCount(2);
  await page.getByRole('searchbox').fill('copy');
  await expect(page.locator('.apply-look')).toHaveCount(1);
  await page.locator('.apply-look').click({button:'right'});
  await page.getByText('Edit preset').click();
  await page.locator('[name=name]').fill('New look');
  await page.locator('[type=submit]').click();
  await page.locator('.look-more').last().click();
  await page.getByText('Delete',{exact:true}).click();
  await page.getByText('Confirm delete').click();
  await expect(page.locator('.apply-look')).toHaveCount(1);
  await tab('film');
  await page.locator('[data-stock="kodak_tri_x_400"]').click();
  await page.locator('[data-path$="DSC_0002.NEF"]').click({modifiers:['Meta']});
  await tab('presets');
  await page.locator('.apply-look').click();
  await page.keyboard.press('Control+z');
  expect(await state(page,'s.sidecar.params.filmStock')).toBe('kodak_tri_x_400');
  await page.getByText('Apply to 2 photos').click();
  await expect(page.locator('.presets [role=status]')).toContainText('2 photos');
  await page.locator('[data-path$="DSC_0002.NEF"]').click();
  await expect.poll(()=>state(page,'s.sidecar.params.filmStock')).toBe('kodak_gold_200');
  await page.reload();
  await expect(page.locator('.apply-look')).toContainText('New look');
});

test('slide, silver and colour use the intended papers in grid and list',async({page})=>{
  await openRoll(page);
  const stock=(id:string)=>page.locator('[data-stock="'+id+'"]');
  for(const name of ['film','print','grain'])await page.locator('[data-section="'+name+'"] .disclosure').click();
  await page.getByRole('button',{name:'List',exact:true}).click();
  await stock('fujifilm_provia_100f').click();
  await expect(stock('kodak_2383')).toBeDisabled();
  expect(await state(page,'s.sidecar.params.scanFilm')).toBe(true);
  await stock('ilford_hp5_plus_400').click();
  await expect(stock('ilford_multigrade_iv_rc')).toHaveAttribute('aria-selected','true');
  await expect(stock('kodak_2383')).toBeDisabled();
  await stock('kodak_vision3_500t').click();
  await expect(stock('kodak_2383')).toHaveAttribute('aria-selected','true');
  await stock('kodak_supra_endura').click();
  await page.keyboard.press('Control+z');
  await expect(stock('kodak_2383')).toHaveAttribute('aria-selected','true');
  await expect(page.getByTestId('grainBlur')).toBeVisible();
  await page.reload();
  await expect(page.getByRole('button',{name:'List',exact:true})).toHaveAttribute('aria-pressed','true');
});

for(const [film,paper] of [['kodak_gold_200','kodak_portra_endura'],['fujifilm_provia_100f','kodak_supra_endura'],['ilford_hp5_plus_400','ilford_multigrade_iv_rc']] as const){
  test('save and reopen a preset for '+film+' on two frames',async({page})=>{
    await openRoll(page);
    await page.locator('[data-section="film"] .disclosure').click();
    await page.locator('[data-stock="'+film+'"]').click();
    const values=()=>state(page,'[s.sidecar.params.filmStock,s.sidecar.params.printStock,s.sidecar.params.scanFilm]');
    const target=[film,paper,film.includes('provia')];
    expect(await values()).toEqual(target);
    await page.getByTestId('tab-presets').click();
    await page.getByRole('button',{name:/New/}).click();
    await page.locator('[name=name]').fill(film);
    await page.locator('[type=submit]').click();
    await expect(page.locator('.look-image img')).toBeVisible();
    await page.keyboard.press('Control+z');
    expect(await state(page,'s.sidecar.params.filmStock')).toBe('kodak_portra_400');
    await page.locator('[data-path$="DSC_0002.NEF"]').click({modifiers:['Meta']});
    await page.locator('.apply-look').click();
    await page.getByText('Apply to 2 photos').click();
    await expect(page.locator('.presets [role=status]')).toContainText('1 photos');
    await page.locator('[data-path$="DSC_0002.NEF"]').click();
    await expect.poll(values).toEqual(target);
    await page.locator('[data-path$="DSC_0001.NEF"]').click();
    await expect.poll(values).toEqual(target);
  });
}
test('custom covers, alternate and restore defaults',async({page})=>{
  await openRoll(page);
  await page.locator('[data-section="film"] .disclosure').click();
  const images=page.locator('.film-grid img');
  const sources=()=>images.evaluateAll(nodes=>nodes.map(e=>e.getAttribute('src')));
  const before=await sources();
  await page.keyboard.press('Control+,');
  await page.getByText('Film covers',{exact:true}).click();
  await page.getByLabel('Prefer alternate covers').check();
  expect(await sources()).not.toEqual(before);
  await page.getByText('Restore cover defaults').click();
  expect(await sources()).toEqual(before);
  await page.locator('.cover-row select').first().selectOption({index:1});
  await page.getByText('Restore cover defaults').click();
});

test('pre-film channel points, perspective undo and reopen',async({page})=>{
  await openRoll(page);
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  const open=async(id:string)=>page.locator('[data-section="'+id+'"] .disclosure').click();
  await open('perspective');
  await page.getByTestId('tilt-vertical').locator('input').fill('12');
  await page.getByTestId('tilt-vertical').locator('input').press('Enter');
  await page.getByTestId('tilt-vertical').locator('input').blur();
  await expect.poll(()=>state(page,'s.sidecar.decode.perspective?.vertical')).toBe(12);
  await page.keyboard.press('Control+z');
  await expect.poll(()=>state(page,'s.sidecar.decode.perspective?.vertical??0')).toBe(0);
  await page.keyboard.press('Control+Shift+z');
  await open('sceneCurve');
  await page.getByTestId('scene-curve-editor').click({position:{x:100,y:70}});
  await expect.poll(()=>state(page,'s.sidecar.params.sceneCurve.rgb.points.length')).toBe(3);
  await page.locator('[data-path$="DSC_0002.NEF"]').click();
  await page.locator('[data-path$="DSC_0001.NEF"]').click();
  await expect.poll(()=>state(page,'s.sidecar.params.sceneCurve.rgb.points.length')).toBe(3);
  await expect.poll(()=>state(page,'s.sidecar.decode.perspective?.vertical')).toBe(12);
  expect(await state(page,'s.sidecar.adjustments.curves.rgb.points.length')).toBe(2);
});

test('eight bands and three output rows stay independent, persist in a preset and reset',async({page})=>{
  await openRoll(page);
  await page.getByTestId('tab-postDev').click();
  const section=(id:string)=>page.locator('[data-section="'+id+'"]');
  for(const id of ['hsl','channelMixer','exposure2'])await section(id).locator('.disclosure').click();
  const change=async(id:string,v:number)=>{
    const e=page.getByTestId(id).locator('input');
    await e.fill(String(v)); await e.press('Enter');await e.blur();
  };
  await change('adj-vibrance',40);
  for(const [i,name] of ['red','orange','yellow','green','aqua','blue','purple','magenta'].entries()){
    await page.getByTestId('hsl-'+name).click();
    await change('band-hue',i+1);
  }
  for(const name of ['red','green','blue']){
    await page.getByTestId('output-'+name).click();
    await change('input-'+name,-30);
  }
  expect(await state(page,'s.sidecar.adjustments.hsl.orange.hue')).toBe(2);
  expect(await state(page,'s.sidecar.adjustments.channelMixer.blue.blue')).toBe(-30);
  await page.getByTestId('tab-presets').click();
  await page.getByRole('button',{name:/New/}).click();
  await page.getByPlaceholder('Preset name').fill('Mixer');
  await page.getByPlaceholder('Preset name').press('Enter');
  await expect(page.locator('.look-image img')).toBeVisible();
  await page.getByTestId('tab-postDev').click();
  for(const id of ['hsl','channelMixer','exposure2'])await section(id).locator('.icon-btn').first().click();
  expect(await state(page,'s.sidecar.adjustments.hsl.magenta.hue')).toBe(0);
  expect(await state(page,'s.sidecar.adjustments.channelMixer.blue.blue')).toBe(0);
  await page.getByTestId('tab-presets').click();
  await page.locator('.apply-look').click();
  expect(await state(page,'s.sidecar.adjustments.vibrance')).toBe(40);
  expect(await state(page,'s.sidecar.adjustments.hsl.magenta.hue')).toBe(8);
  expect(await state(page,'s.sidecar.adjustments.channelMixer.red.red')).toBe(-30);
});

test('GPU preview follows the file grade for a 256-patch colour chart',async({page})=>{
  await openRoll(page);
  const errors=await page.evaluate(async()=>{
    const modules=['/src/canvas/glRenderer.ts','/src/shared/geometry.ts','/src/shared/adjustments.ts','/src/export/exporter.ts'];
    const [gl,geo,a,ex]=await Promise.all(modules.map(m=>import(m)));
    const renderer=new gl.GLRenderer(document.createElement('canvas'));
    const width=16,height=16,size={width,height};
    const data=Uint8Array.from({length:1024},(_,i)=>i%4===3?255:(i*73+Math.floor(i/16)*11)%256);
    renderer.setImage({data,...size});
    const cases=[{vibrance:80},{channelMixer:{red:{green:-23},blue:{red:42}}},{hsl:{red:{hue:30},green:{saturation:-70},purple:{lightness:42}}},{vibrance:-40,hsl:{aqua:{hue:-20,lightness:17}},channelMixer:{blue:{red:10}},curves:{rgb:{points:[[0,0],[.5,.6],[1,1]]}},colorBalance:{master:{saturation:.2,hue:25}}}];
    return cases.map(raw=>{
      const adjustments=a.decodeAdjustments(raw);
      const state={viewport:size,offset:{x:0,y:0},outSize:size,display:geo.GEOMETRY_DEFAULT,editingCrop:null,sourceSize:size,adjustments,compare:0,split:.5,surround:0};
      const gpu=renderer.renderOutput(state,width,height);
      const cpu=ex.filePixels(Uint16Array.from(data,n=>n*257),size,geo.GEOMETRY_DEFAULT,adjustments,size,a.SRGB_MID_GREY);
      return Math.max(...Array.from(gpu as Uint8Array,(v,i)=>Math.abs(v-Math.round(cpu[i]/257))));
    });
  });
  console.log('preview minus file (max 8-bit steps)',errors);
  expect(Math.max(...errors)).toBeLessThanOrEqual(2);
});

test('the desktop handshake loads the ProPhoto display transform before first render',async({page})=>{
  await openRoll(page);
  const result=await page.evaluate(async()=>{
    const src='/src/host/client.ts';
    const {Host}=await import(src);
    const calls:string[]=[];
    const h=new Host({request:async(method:string,params:Record<string,unknown>)=>{
      if(method==='display_lut'){
        calls.push(method);
        await new Promise(r=>setTimeout(r,15));
        return {result:{size:65},payload:new Uint8Array(65**3*4)};
      }
      calls.push(String(params.display));
      return {result:{image:{format:'rgba8',width:1,height:1,color_space:'ProPhoto RGB'}},payload:new Uint8Array(4)};
    }});
    h.configureDisplay({methods:['display_lut'],backend:{available:true}});
    const image=await h.render('test','live');
    return [calls,image.displayLut.length];
  });
  expect(result).toEqual([['display_lut','prophoto'],65**3*4]);
});

test('drag latitude and bypass or restore a grade without losing slider values',async({page})=>{
  await openRoll(page);
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  const plot=page.getByTestId('latitude-plot');
  await expect(plot).toBeVisible();
  const box=(await plot.boundingBox())!;
  await page.mouse.move(box.x+box.width/2,box.y+30);
  await page.mouse.down();await page.mouse.move(box.x+box.width*.55,box.y+30);await page.mouse.up();
  expect(await state(page,'s.sidecar.params.exposureCompensationEV')).toBeLessThan(0);
  await page.getByTestId('tab-postDev').click();
  await page.locator('[data-section="wb2"] .disclosure').click();
  const temp=page.locator('[data-section="wb2"] input').first();
  await temp.fill('35');await temp.press('Enter');
  await page.keyboard.press('Control+Shift+b');
  expect(await state(page,'s.sidecar.adjustments.enabled')).toBe(false);
  await page.keyboard.press('Control+Shift+b');
  expect(await state(page,'s.sidecar.adjustments.temperature')).toBe(35);
});

test('new effects, paper assets and independent half frame',async({page})=>{
  await openRoll(page);
  await page.getByTestId('tab-effects').click();
  await page.getByRole('button',{name:'Diffusion',exact:true}).first().click();
  await expect(page.getByTestId('mist')).toBeVisible();
  await page.getByRole('button',{name:'Double exposure',exact:true}).first().click();
  await page.getByText('Browse…',{exact:true}).click();
  await expect(page.getByTestId('balance')).toBeVisible();
  await expect.poll(()=>state(page,'s.sidecar.params.doubleExposure.active')).toBe(true);
  await page.getByRole('button',{name:'Paper border',exact:true}).first().click();
  await page.getByTestId('border').click();
  await page.getByText('INS W',{exact:true}).last().click();
  await expect.poll(()=>state(page,'s.sidecar.params.paperBorder')).toEqual('ins-w');
  const masks=await page.evaluate(async()=>{
    const mod='/src/shared/paper.ts';
    const {loadPaper,sheets}=await import(mod);
    return Promise.all(Object.keys(sheets).map(async id=>{
      const {width,height,pixels}=await loadPaper(id);
      return [pixels[3],pixels[4*(Math.floor(height/2)*width+Math.floor(width/2))+3]];
    }));
  });
  for(const [edge,centre] of masks){expect(edge).toBeGreaterThan(250);expect(centre).toBeLessThan(10)}
  await page.getByTestId('pair').click();
  await expect(page.locator('.thumb')).toHaveCount(9);
  const layers=page.getByTestId('slot').locator('.pair-layer');
  await expect(layers).toHaveCount(3);
  await page.getByTestId('pair-left').click();
  await expect(page.getByTestId('pair-left')).toHaveAttribute('aria-pressed','true');
  await page.getByTestId('tab-film').click();
  await page.locator('.pair-scope').click();
  await expect(page.getByTestId('pair-left')).toHaveAttribute('aria-pressed','true');
  await layers.first().click();
  await expect(layers.first()).toHaveAttribute('aria-pressed','true');
  await page.getByText('Stack',{exact:true}).click();
  await expect(page.getByTestId('pair-left')).toContainText('Top frame');
  await expect.poll(()=>state(page,'s.sidecar.params.pair.turned')).toBe(true);
  await page.locator('.thumb').first().click();
  await expect.poll(()=>state(page,'s.sidecar.params.pair')).toBeNull();
  await page.locator('.thumb').filter({hasText:'Half-frame'}).click();
  await expect.poll(()=>state(page,'s.sidecar.params.pair?.turned')).toBe(true);
  expect(await state(page,'s.sourceError')).toBeFalsy();
});

test('real paper textures on GPU match the exported crop and turn',async({page})=>{
  await openRoll(page);
  const errors=await page.evaluate(async()=>{
    const modules=['/src/canvas/glRenderer.ts','/src/shared/geometry.ts','/src/shared/adjustments.ts','/src/export/exporter.ts','/src/shared/paper.ts'];
    const [gl,geo,a,ex,p]=await Promise.all(modules.map(m=>import(m)));
    const renderer=new gl.GLRenderer(document.createElement('canvas'));
    const size={width:180,height:120};
    const data=Uint8Array.from({length:180*120*4},(_,i)=>i%4===3?255:Math.floor(i/4)%180);
    renderer.setImage({data,...size});
    const adjustments=a.decodeAdjustments({contrast:10});
    const display={...geo.GEOMETRY_DEFAULT,quarterTurns:1,flipH:true};
    const errors=[];
    for(const id of Object.keys(p.sheets)){
      const paper=await p.loadPaper(id);
      const out=p.pageSize(geo.outputSize(display,size),id);
      const state={viewport:out,offset:{x:0,y:0},outSize:out,display,editingCrop:null,sourceSize:size,adjustments,compare:0,split:.5,surround:0,paper};
      const gpu=renderer.renderOutput(state,out.width,out.height);
      const cpu=ex.filePixels(Uint16Array.from(data,n=>n*257),size,display,adjustments,out,a.SRGB_MID_GREY,paper);
      const diff=Array.from(gpu as Uint8Array,(v,i)=>Math.abs(v-Math.round(cpu[i]/257)));
      errors.push([diff.reduce((m,n)=>Math.max(m,n),0),diff.reduce((a,b)=>a+b,0)/diff.length]);
    }
    return errors;
  });
  console.log('Paper max and mean deviation',errors);
  for(const [maximum,mean] of errors){expect(maximum).toBeLessThanOrEqual(3);expect(mean).toBeLessThan(.6)}
});

test('range, manual order, restart and half frame keyboard shortcut',async({page})=>{
  await openRoll(page);
  const frames=page.locator('.thumb');
  await frames.nth(3).click({modifiers:['Shift']});
  expect(await state(page,'s.picked.length')).toBe(4);
  const name=await frames.first().getAttribute('data-path');
  await frames.first().dragTo(frames.nth(2));
  await expect(frames.nth(2)).toHaveAttribute('data-path',name!);
  await page.reload();
  await expect(page.locator('.thumb.open')).toHaveCount(0);
  await frames.first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await expect(frames.nth(2)).toHaveAttribute('data-path',name!);
  await page.keyboard.press('Control+j');
  await expect(frames).toHaveCount(9);
});
test('export can stop, retry only failures and leave the selection intact',async({page})=>{
  await openRoll(page);
  await page.keyboard.press('Control+a');
  const first=await state(page,'s.selection');
  await page.keyboard.press('Control+e');
  await page.evaluate(async()=>{
    const mod='/src/host/client.ts';
    const h=(await import(mod)).host(),write=h.exportImage.bind(h);
    let n=0;
    h.exportImage=async(p:unknown)=>{
      await new Promise(resolve=>setTimeout(resolve,180));
      if(++n===2)throw Error('Simulated disk failure');
      return write(p);
    };
  });
  await page.getByTestId('export-run').click();
  await expect(page.getByTestId('batch-summary')).toContainText('Failed 1');
  await page.getByTestId('stop').click();
  await expect(page.getByTestId('batch-summary')).toContainText('Stopped');
  await page.getByTestId('retry').click();
  await expect(page.getByTestId('batch-summary')).toContainText('Written 8',{timeout:18000});
  await expect.poll(()=>state(page,'s.batchExporting')).toBe(false);
  expect(await state(page,'s.selection')).toBe(first);
  expect(await state(page,'s.picked.length')).toBe(8);
  await page.keyboard.press('Escape');
  await page.keyboard.press('Control+e');
  await expect(page.getByTestId('batch-summary')).toContainText('Written 8');
});
