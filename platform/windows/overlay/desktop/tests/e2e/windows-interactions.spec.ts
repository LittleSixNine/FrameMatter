import { expect, test } from '@playwright/test';

test.beforeEach(async ({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
});

test('half-frame search ignores case, Escape clears only the filter',async({page})=>{
  await page.keyboard.press('Control+j');
  const half=page.locator('[data-section=half]');
  await expect(half).toBeVisible();
  const search=half.locator('input[type=search]');
  if(!await search.isVisible())await half.locator('.disclosure').click();
  const photos=half.locator('.pair-photos button');
  await expect(photos.first()).toBeVisible();
  const name=await photos.last().innerText();
  const n=await photos.count();
  expect(n).toBeGreaterThan(1);
  await search.fill(name.toUpperCase());
  await expect(photos).toHaveCount(1);
  await search.press('Escape');
  await expect(search).toHaveValue('');
  await expect(photos).toHaveCount(n);
  await photos.last().click();
  await expect(photos.last()).toHaveAttribute('data-used','true');
});

test('new and duplicate have distinct names and rename selects the name',async({page})=>{
  await page.keyboard.press('Control+e');
  const section=page.locator('[data-section=exp-recipes]');
  const rows=section.locator('.recipe-list .stock-row');
  await expect(rows.nth(1)).toBeVisible();
  await rows.nth(1).click();
  const name=section.locator('input').first();
  const old=await name.inputValue();
  await page.getByTestId('duplicate-recipe').click();
  await expect(name).toHaveValue(old+' copy');
  await page.getByTestId('rename-recipe').click();
  await expect(name).toBeFocused();
  expect(await name.evaluate((el:HTMLInputElement)=>el.selectionEnd===el.value.length&&el.selectionStart===0)).toBe(true);
  await section.locator('[title="Add a recipe"]').click();
  await expect(name).toHaveValue('New recipe');
  await expect(rows).toHaveCount(6);
});

test('the delayed spinner follows the latest frame and clears on completion',async({page})=>{
  await page.goto('/?open=&allFeatures=1&renderDelay=1600');
  const busy=page.getByTestId('processing-spinner'),status=page.getByTestId('status');
  await page.locator('.thumb').first().click();
  await expect(busy).toBeVisible({timeout:4000});
  await expect(status).toContainText('DSC_0001.NEF');
  await page.locator('.thumb').nth(1).click();
  await expect(status).toContainText('DSC_0002.NEF');
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:13000});
  await expect(status).toContainText('DSC_0002.NEF');
  await expect(status).toContainText('1800×1200');
  await expect(busy).toHaveCount(0);
  await page.getByTestId('tab-preDev').click();
  const field=page.getByRole('textbox',{name:'Film Exposure value'});
  await field.fill('0.3');
  await field.press('Enter');
  await expect(busy).toBeVisible();
  await expect(status).toContainText('Applying effects');
  await expect(busy).toHaveCount(0,{timeout:13000});
});

test('short activity does not flash and the busy indicator works without system animations', async ({page})=>{
  await page.emulateMedia({reducedMotion:'reduce'});
  await page.clock.install();
  await page.clock.pauseAt(new Date(Date.now()+2000));
  const busy=page.getByTestId('processing-spinner');
  const active=(developing:boolean)=>page.evaluate(on=>{
    (window as unknown as {__spk:{sessionStore: {setState:(v:{developing:boolean})=>void}}}).__spk.sessionStore.setState({developing:on});
  },developing);
  await active(true);
  await page.clock.runFor(175);
  await active(false);
  await page.clock.runFor(300);
  expect(await busy.count()).toBe(0);
  await active(true);
  await page.clock.runFor(199);
  expect(await busy.count()).toBe(0);
  await page.clock.runFor(10);
  await expect(busy).toHaveCSS('animation-name','processing-turn');
  await active(false);
  await expect(busy).toHaveCount(0);
});

test('single title strip keeps export and the window controls separate',async({page})=>{
  const bar=page.getByTestId('topbar');
  const brand=page.getByTestId('app-menu');
  await expect(brand).toBeVisible({timeout:1200});
  for(const width of [1100,1600]){
    await page.setViewportSize({width,height:800});
    const rect=await bar.evaluate(el=>[el,...el.querySelectorAll('[data-testid=app-menu],[data-testid=status],[data-testid=export-button],.caption-buttons button')].map(x=>x.getBoundingClientRect().toJSON()));
    expect(rect).toHaveLength(7);
    expect(rect[0].height).toBe(44);
    expect(rect[3].right+10).toBeLessThanOrEqual(rect[4].left);
    expect(rect[6].left-rect[3].right).toBeGreaterThan(96);
    expect(rect[6].right).toBeCloseTo(rect[0].right, 0);
    expect(await bar.evaluate(el=>Array.from(el.childNodes).filter(n=>n.nodeType===Node.TEXT_NODE&&n.textContent?.trim()).length)).toBe(0);
    expect(rect[2].right).toBeLessThanOrEqual(rect[3].left);
  }
  const maximize=bar.locator('.caption-buttons button').nth(1);
  await maximize.hover();
  await page.mouse.down();
  await page.mouse.move(500,150);
  await page.mouse.up();
  await page.keyboard.press('Shift');
  await expect(maximize).not.toBeFocused();
  await bar.locator('.caption-buttons button').first().focus();
  await page.keyboard.press('Tab');
  await expect(maximize).toBeFocused();
  expect(await maximize.evaluate(el=>el.matches(':focus-visible'))).toBe(true);
  await page.getByTestId('export-button').click();
  await expect(page.getByTestId('export-page')).toBeVisible();
  await expect(page.locator('.export-page .caption-buttons button')).toHaveCount(3);
  await page.setViewportSize({width:1100,height:680});
  expect(await page.locator('.export-page .topbar').evaluate(el=>el.scrollWidth-el.clientWidth)).toBeLessThanOrEqual(1);
  await page.keyboard.press('Escape');
  await expect(page.getByTestId('export-page')).toHaveCount(0);
});

test('filmstrip uses compact icons and a single direction indicator',async({page})=>{
  const strip=page.locator('.strip-controls');
  const icons=strip.locator('[data-testid=open-button] svg, label > svg:first-child');
  await expect(icons).toHaveCount(3);
  for (const icon of await icons.all()) {
    const box=await icon.boundingBox();
    expect(box!.width).toBeLessThanOrEqual(14);
    expect(box!.height).toBe(box!.width);
  }
  const sort=strip.locator('select').nth(1);
  for(const value of ['desc','manual','asc']){
    await sort.selectOption(value);
    await expect(strip.locator('[data-order]')).toHaveAttribute('data-order',value);
    await expect(strip).not.toContainText(/[↑↓]/);
  }
});
