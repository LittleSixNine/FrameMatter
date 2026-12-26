import {test,expect,type Page} from '@playwright/test';

const settings=async(page:Page)=>{
 await page.keyboard.press('Control+,');
 const dialog=page.getByTestId('settings');
 await expect(dialog).toBeVisible();
 await dialog.locator('.tabs button').filter({hasText:/^General$/}).click();
 return dialog;
};
const checkStartup=(page:Page)=>page.evaluate(async()=>{
 const src='/src/state/updates.ts';
 const updates=await import(src);
 await Promise.all([updates.checkUpdate(true),updates.checkUpdate(true)]);
});
test('page reset leaves other settings and shortcuts alone, cancel makes no change',async({page})=>{
 await page.goto('/');
 await page.evaluate(async()=>{
  const src='/src/state/settings.ts';
  const st=(await import(src)).settingsStore.getState();
  st.set('keys',{hand:'k'});st.set('gps',true);st.set('automatic',false);
 });
 const dialog=await settings(page);
 const reset=dialog.getByRole('button',{name:'Reset page',exact:true});
 const values=()=>page.evaluate(async()=>{
  const src='/src/state/settings.ts';
  const {keys,gps,automatic}=(await import(src)).settingsStore.getState();
  return {keys,gps,automatic};
 });
 page.once('dialog',d=>d.dismiss());await reset.click();
 expect(await values()).toEqual({keys:{hand:'k'},gps:true,automatic:false});
 page.once('dialog',d=>d.accept());await reset.click();
 await page.reload();
 expect(await values()).toEqual({keys:{hand:'k'},gps:true,automatic:true});
});

test('one update check per launch, deferred and skipped offers persist across reloads',async({page})=>{
 let requests=0,version='90.1.10';
 await page.route('https://api.github.com/**',async route=>{
  requests++;
  await route.fulfill({json:[{tag_name:'build-99'},{tag_name:'windows-v90.1.9'},{tag_name:'windows-v'+version}]});
 });
 await page.goto('/');
 await checkStartup(page);await checkStartup(page);expect(requests).toBe(1);
 const dot=(v:string)=>page.locator('span[title="'+v+'"]');
 await expect(dot(version).first()).toBeVisible();
 let dialog=await settings(page);
 await dialog.getByRole('button',{name:'Later',exact:true}).click();
 await expect(dot(version)).toHaveCount(0);
 await page.reload();await checkStartup(page);expect(requests).toBe(2);
 await expect(dot(version)).toHaveCount(0);
 await page.evaluate(async()=>{
  const src='/src/state/settings.ts';
  (await import(src)).settingsStore.getState().set('laterUntil',Date.now()+200);
 });
 await expect(dot(version).first()).toBeVisible();
 dialog=await settings(page);
 await dialog.getByRole('button',{name:'Skip',exact:true}).click();
 await page.reload();await checkStartup(page);await expect(dot(version)).toHaveCount(0);
 version='90.1.11';await page.reload();await checkStartup(page);
 await expect(dot(version).first()).toBeVisible();
 expect(requests).toBe(4);
 await page.evaluate(async()=>{
  const src='/src/state/settings.ts';
  (await import(src)).settingsStore.getState().set('automatic',false);
 });
 await page.reload();await checkStartup(page);expect(requests).toBe(4);
 dialog=await settings(page);
 await dialog.getByRole('button',{name:'Check for updates',exact:true}).click();
 await expect.poll(()=>requests).toBe(5);
});
