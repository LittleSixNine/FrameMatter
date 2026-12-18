import { expect, test } from '@playwright/test';
test('one workspace, six inspectors, full-width strip and reversible crop', async ({ page }) => {
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
  await expect(page.getByTestId('left-rail')).toHaveCount(0);
  await expect(page.locator('.inspector-tabs button')).toHaveCount(6);
  expect((await page.getByTestId('filmstrip').boundingBox())!.width).toBe(1600);
  await page.getByTestId('tab-film').click();
  await expect(page.getByTestId('right-rail')).toBeHidden();
  await page.getByTestId('tab-preDev').click();
  await expect(page.getByTestId('right-rail')).toBeVisible();
  await page.keyboard.press('c');
  const before = await page.getByTestId('crop-size').innerText();
  await page.getByTestId('rotate-right').click();
  await page.keyboard.press('Escape');
  await expect(page.getByTestId('tab-preDev')).toHaveAttribute('aria-pressed','true');
  await page.keyboard.press('c');
  await expect(page.getByTestId('crop-size')).toHaveText(before);
  await page.keyboard.press('Enter');
  await expect(page.getByTestId('tab-preDev')).toHaveAttribute('aria-pressed','true');
});

test('panel width, hold original, preset save and recall, grid and filmstrip survive a reload',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  const grip=page.getByRole('separator').first();
  const pos=(await grip.boundingBox())!;
  await page.mouse.move(pos.x+2,pos.y+90);
  await page.mouse.down();
  await page.mouse.move(pos.x-120,pos.y+90);
  await page.mouse.up();
  await expect(grip).toHaveAttribute('aria-valuenow','364');
  await page.getByTestId('fold-strip').click();
  await expect(page.locator('.thumb')).toHaveCount(0);
  await page.reload();
  await expect(page.locator('.thumb.open')).toHaveCount(0);
  await expect(grip).toHaveAttribute('aria-valuenow','364');
  await expect(page.locator('.thumb')).toHaveCount(0);
  await page.getByTestId('fold-strip').click();
  await expect(page.locator('.thumb')).toHaveCount(8);
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await page.keyboard.down('Space');
  await expect(page.getByTestId('hold-original')).toHaveAttribute('aria-pressed','true');
  await page.keyboard.up('Space');
  await expect(page.getByTestId('hold-original')).toHaveAttribute('aria-pressed','false');
  await page.locator('[data-section="film"] .disclosure').click();
  await expect(page.locator('.film-grid img')).toHaveCount(29);
  await page.locator('[data-stock="kodak_gold_200"]').click();
  await page.getByTestId('tab-presets').click();
  await page.getByRole('button',{name:/New/}).click();
  await page.getByPlaceholder('Preset name').fill('Gold test');
  await page.getByPlaceholder('Preset name').press('Enter');
  await expect(page.locator('.apply-look').getByText('Gold test')).toBeVisible();
  await page.getByTestId('tab-film').click();
  await page.locator('[data-stock="kodak_portra_400"]').click();
  await page.getByTestId('tab-presets').click();
  await page.locator('.apply-look').getByText('Gold test').click();
  await page.getByTestId('tab-film').click();
  await expect(page.locator('[data-stock="kodak_gold_200"]')).toHaveAttribute('aria-selected','true');
});

test('layout matrix, six tabs and narrow windows',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await page.evaluate(()=> (window as unknown as {__spk:{settingsStore:{getState():{set(k:string,v:string):void}}}}).__spk.settingsStore.getState().set('language','simplifiedChinese'));
  const tabs=['film','preDev','postDev','effects','presets','crop'];
  for (const [width,height] of [[1600,960],[1100,680],[1280,800]] as const) {
    await page.setViewportSize({width,height});
    for (const tab of tabs){
      const el=page.getByTestId('tab-'+tab);
      if(await el.getAttribute('aria-pressed')!=='true') await el.click();
      await expect(el).toHaveAttribute('aria-pressed','true');
      const sizes=await page.evaluate(()=>['.editor','.topbar','.inspector-tabs','.rail','.strip-controls'].map(k=>{
        const n=document.querySelector(k)!;return [k,n.scrollWidth-n.clientWidth] as const;
      }));
      for(const [name,overflow] of sizes)expect(overflow,name).toBeLessThanOrEqual(1);
      if(width===1600 && process.env.FM_LAYOUT_DIR)await page.screenshot({path:process.env.FM_LAYOUT_DIR+'/'+tab+'.png'});
    }
  }
});
