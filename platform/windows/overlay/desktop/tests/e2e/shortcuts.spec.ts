import {test,expect} from '@playwright/test';

test('command shortcuts reject collisions, respect IME, persist and reset',async({page})=>{
 await page.goto('/');
 const open=async()=>page.evaluate(async()=>{
  const src='/src/state/settings.ts', state='/src/state/session.ts';
  (await import(src)).settingsStore.getState().set('settingsPage','shortcuts');
  (await import(state)).setPages({settingsOpen:true});
 });
 await open();
 const input=page.locator('[data-command=hand]');
 await expect(input).toHaveValue('H');
 await input.press('Control+e');
 await expect(input).toHaveValue('H');
 await input.press('Control+Shift+k');
 await expect(input).toHaveValue('Ctrl+Shift+K');
 await page.reload();
 await open();
 await expect(input).toHaveValue('Ctrl+Shift+K');
 const tool=()=>page.evaluate(async()=>{
  const state='/src/state/session.ts';
  return (await import(state)).sessionStore.getState().tool;
 });
 await page.evaluate(async()=>{
  const state='/src/state/session.ts';
  (await import(state)).setPages({settingsOpen:false});
 });
 await expect(input).toBeHidden();
 await page.keyboard.press('v');
 await page.keyboard.press('h');
 await page.evaluate(()=>window.dispatchEvent(new KeyboardEvent('keydown',{key:'K',ctrlKey:true,shiftKey:true,isComposing:true})));
 expect(await tool()).toBe('select');
 await page.keyboard.press('Control+Shift+k');
 expect(await tool()).toBe('hand');
 await open();await input.press('Backspace');await expect(input).toHaveValue('H');
});
