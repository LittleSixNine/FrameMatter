import type { sessionStore } from '../../src/state/session';
import { expect, test } from '@playwright/test';

test('latitude previews one drag without writing intermediate exposures', async ({page}) => {
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full', {timeout:20000});
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  const plot=page.getByTestId('latitude-plot');
  await expect(plot).toBeVisible();
  const exposure=()=>page.evaluate(()=> (window as unknown as Window & { __spk: { sessionStore: typeof sessionStore } }).__spk.sessionStore.getState().sidecar.params.exposureCompensationEV);
  const box=(await plot.boundingBox())!;
  const move=(fraction:number)=>page.mouse.move(box.x+box.width*fraction,box.y+box.height/2);
  const start=await exposure();
  await move(.5); await page.mouse.down(); await move(.5625);
  expect(await exposure()).toBe(start);
  await expect(plot).toHaveAttribute('data-ev',String(start-1));
  await page.keyboard.press('Escape'); await page.mouse.up();
  expect(await exposure()).toBe(start);
  await expect(plot).toHaveAttribute('data-ev',String(start));
  await move(.5); await page.mouse.down(); await move(.5625); await page.mouse.up();
  expect(await exposure()).toBe(start-1);
  await page.keyboard.press('Control+z');
  expect(await exposure()).toBe(start);
  await expect(page.getByTestId('latitude-exposure')).toBeVisible();
});
