import {expect,test} from '@playwright/test';
test('effects order, sixteen gates, crop cancel, and return to effects',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
  await page.getByTestId('tab-effects').click();
  const rail=page.getByTestId('right-rail');
  expect(await rail.locator('section[data-section]').evaluateAll(nodes=>nodes.map(n=>n.getAttribute('data-section')))).toEqual(['diffusion','double','filmEdge','border','textures','dateBack','wear']);
  const gate=page.getByTestId('film-gate');
  if(!await gate.isVisible())await rail.locator('[data-section=filmEdge] .disclosure').click();
  await gate.click();
  await expect(page.locator('.menu-item:visible')).toHaveCount(16);
  await page.locator('.menu-item').filter({hasText:'6×17'}).click();
  await expect(gate).toContainText('6×17');
  await page.getByTestId('tab-crop').click();
  await expect(page.getByTestId('crop-aspect')).toHaveCount(0);
  await page.keyboard.press('Escape');
  await expect(gate).toContainText('6×17');
});
test('gate buttons divide the available width and the imprint editor fills its column',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
  await page.getByTestId('tab-effects').click();
  const section=page.locator('[data-section=filmEdge]');
  if(!await page.getByTestId('film-gate').isVisible())await section.locator('.disclosure').click();
  const row=section.locator('.row:has(> button.btn + button.btn)').first();
  for(const width of [1280,1600]){
    await page.setViewportSize({width,height:900});
    const r=await row.evaluate(el=>{
      const [a,b]=Array.from(el.querySelectorAll('button'),e=>e.getBoundingClientRect());
      return [a!.width-b!.width,a!.top-b!.top,b!.right-el.getBoundingClientRect().right];
    });
    for(const n of r)expect(Math.abs(n)).toBeLessThan(1);
    const input=section.locator('input[maxlength="32"]');
    expect(await input.evaluate(e=>Math.abs(e.parentElement!.getBoundingClientRect().right-e.getBoundingClientRect().right))).toBeLessThan(1);
  }
});
