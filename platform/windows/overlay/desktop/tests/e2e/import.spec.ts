import { test, expect, type Page } from '@playwright/test';

import type { sessionStore } from '../../src/state/session';
import type { frameImages } from '../../src/state/frames';

type ImportWindow = Window & {
  __spk: { sessionStore: typeof sessionStore; frameImages: typeof frameImages };
  __spkDropPaths(paths: string[]): Promise<unknown>;
  __spkOpenPaths(paths: string[]): Promise<unknown>;
};

const roll = '/mock/Roll 01';
const a = roll + '/DSC_0001.NEF', b = roll + '/DSC_0002.NEF';
const state = (page: Page) => page.evaluate(() => {
  const { sessionStore, frameImages } = (window as unknown as ImportWindow).__spk;
  const s = sessionStore.getState();
  return [s.frames.map((f: {path:string}) => f.path), s.selection, s.picked,
    !!(s.engineSession || s.developing || s.nativeSize || s.metadata || s.badge ||
       frameImages.print || frameImages.original)] as const;
});
const send = (page: Page, paths: string[], drop = false) => page.evaluate(async ({paths, drop}) => {
  await (window as unknown as ImportWindow)[drop ? '__spkDropPaths' : '__spkOpenPaths'](paths);
}, {paths, drop});

test('one launch file never expands its parent', async ({page}) => {
  await page.goto('/?open=' + encodeURIComponent(b));
  await expect(page.locator('.thumb.open')).toHaveCount(1);
  expect(await state(page)).toEqual([[b], b, [b], true]);
});

test('folder waits for a click, known drops preserve the list, a fresh drop appends', async ({page}) => {
  await page.goto('/?open=');
  await expect(page.locator('.thumb')).toHaveCount(8);
  const [files] = await state(page);
  expect(await state(page)).toEqual([files,null,[],false]);
  await send(page,[b],true);
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await send(page,[a,b],true);
  expect(await state(page)).toEqual([files,b,[b],true]);
  const fresh = '/other/new.jpg';
  await send(page,[fresh],true);
  expect(await state(page)).toEqual([[...files,fresh],fresh,[fresh],true]);
});

test('explicit selections replace even a known subset and reset the canvas', async ({page}) => {
  await page.goto('/?open=');
  await expect(page.locator('.thumb')).toHaveCount(8);
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await send(page,[b,a,b]);
  expect(await state(page)).toEqual([[b,a],null,[],false]);
  await send(page,[a]);
  expect(await state(page)).toEqual([[a],a,[a],true]);
  await send(page,[]);
  expect(await state(page)).toEqual([[a],a,[a],true]);
});

test('Import offers both file and folder pickers', async ({page}) => {
  await page.goto('/');
  await page.getByTestId('open-button').click();
  await page.getByRole('menuitem', {name:/Open Photographs/}).click();
  await expect(page.locator('.thumb')).toHaveCount(3);
  expect((await state(page)).slice(1)).toEqual([null,[],false]);
  await page.keyboard.press('Control+o');
  await page.getByRole('menuitem', {name:/Open Folder/}).click();
  await expect(page.locator('.thumb')).toHaveCount(8);
  expect((await state(page)).slice(1)).toEqual([null,[],false]);
});

test('new neighbours follow moved files and mixed folders ignore saved order', async ({page}) => {
  await page.addInitScript(({roll,a,b}) => localStorage.setItem('frameOrder:'+roll,JSON.stringify([b,a])),{roll,a,b});
  await page.goto('/?open=');
  await expect(page.locator('.thumb')).toHaveCount(8);
  const [files] = await state(page);
  expect(files[0]).toBe(b);
  expect(files[1]).toBe(roll+'/DSC_0003.NEF');
  expect(files[7]).toBe(a);
  await send(page,[a,'/other/1.jpg',b]);
  expect(await state(page)).toEqual([[a,'/other/1.jpg',b],null,[],false]);
});

test('overlapping batches append once in arrival order and keep the current edit', async ({page}) => {
  await page.goto('/?open='+encodeURIComponent(b));
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  const c='/other/DSC_0001.NEF', d='/other/d.jpg';
  await Promise.all([send(page,[a,b],true),send(page,[c,d],true)]);
  expect(await state(page)).toEqual([[b,a,c,d],b,[b],true]);
  await expect(page.locator('.thumb')).toHaveCount(4);
  await send(page,[a],true);
  await expect(page.locator('.thumb.open')).toHaveAttribute('data-path',a);
  await send(page,[b],false);
  expect(await state(page)).toEqual([[b],b,[b],true]);
});

test('toolbar centres, export glyph and readable gate dimensions', async ({page}) => {
  await page.goto('/?allFeatures=1&open=' + encodeURIComponent(a));
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  if(await page.getByTestId('latitude-overlay').isVisible())await page.keyboard.press('Escape');
  await expect(page.getByTestId('canvas-latitude')).toBeVisible();
  const delta = await page.locator('.view-controls').evaluate(el=>{
    const centre=(e:Element)=>{const r=e.getBoundingClientRect();return r.y+r.height/2};
    return Math.max(...Array.from(el.querySelectorAll('svg,.zoom-pill,.exposure-button'),e=>Math.abs(centre(e)-centre(el))));
  });
  expect(delta).toBeLessThanOrEqual(.6);
  const ratio=await page.getByTestId('export-button').evaluate(el=>el.querySelector('svg')!.getBoundingClientRect().height/parseFloat(getComputedStyle(el).fontSize));
  expect(ratio).toBeLessThanOrEqual(1.35);
  await page.getByTestId('tab-effects').click();
  const gate=page.getByTestId('film-gate');
  if(!await gate.isVisible())await page.locator('[data-section=filmEdge] .disclosure').click();
  await gate.click();
  const pills=page.locator('.menu-item .cine-pill');
  await expect(pills).toHaveCount(16);
  expect(await pills.evaluateAll(nodes=>nodes.every(p=>{
    const row=p.parentElement!, r=row.getBoundingClientRect(), b=p.getBoundingClientRect();
    return parseFloat(getComputedStyle(p).fontSize)>=10 && Math.abs(r.y+r.height/2-b.y-b.height/2)<.6 && row.scrollWidth<=row.clientWidth && p.scrollHeight<=p.clientHeight;
  }))).toBe(true);
});

for (const locale of ['zh-CN','en-US']) {
  test.describe('empty canvas ' + locale, () => {
    test.use({locale});
    test('shows the localized hint only before import', async ({page}) => {
      await page.goto('/');
      const hint=page.getByTestId('empty-canvas');
      const zh=locale==='zh-CN';
      await expect(hint).toHaveText(zh?'将照片拖放至此':'Drop photos here',{timeout:3000});
      await expect(hint).toHaveCSS('color','rgba(255, 255, 255, 0.1)');
      await expect(hint).toHaveCSS('letter-spacing',zh?'3.38px':'1.32px');
      expect(await hint.evaluate(async el=>{
        const image=new Image();
        image.src=getComputedStyle(el).backgroundImage.slice(5,-2);
        await image.decode();
        await document.fonts.ready;
        return [image.naturalWidth,document.fonts.check(getComputedStyle(el).font,el.textContent!)];
      })).toEqual([2304,true]);
      await send(page,[a,b]);
      await expect(hint).toHaveCount(0);
      await expect(page.locator('.canvas-message')).toHaveText(zh?'请在下方选择一张照片。':'Select a photograph below.');
      await send(page,[a],true);
      await expect(page.getByTestId('tier-badge')).toHaveText('full');
      await expect(page.locator('.canvas-message')).toHaveCount(0);
    });
  });
}
