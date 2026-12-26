import {expect,test} from '@playwright/test';

test('canvas exposure, single crop and effect groups follow the Mac controls',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
  await page.getByTestId('tab-preDev').click();
  await page.getByTestId('simulate-capture').click();
  const button=page.getByTestId('canvas-latitude');
  const panel=page.getByTestId('latitude-overlay');
  if(!await panel.isVisible())await button.click({timeout:3000});
  await expect(panel.getByTestId('latitude-plot')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(button).toBeVisible();
  await button.click();
  await panel.getByRole('button',{name:'Collapse'}).click();
  await expect(button).toBeFocused();
  await page.getByTestId('tab-preDev').click();
  await expect(page.locator('[data-section= toneMask]')).toHaveCount(0);
  await page.getByTestId('tab-crop').click();
  await expect(page.locator('[data-section=half]')).toHaveCount(0);
  await page.getByTestId('tab-effects').click();
  const wear=page.locator('[data-section=wear]');
  await wear.locator(':scope > .section-header .disclosure').click();
  await expect(wear.locator('[data-section=aging]')).toHaveCount(1);
  const date=page.locator('[data-section=dateBack]');
  await date.locator('.disclosure').click();
  await expect(date.locator('input[type=datetime-local]')).toHaveCount(0);
  const faces=date.getByRole('tab');
  await expect(faces).toHaveCount(3);
  await faces.nth(1).click();
  await expect(date.getByText('LCD style')).toHaveCount(0);
  await faces.first().click();
  await expect(date.getByText('LCD style')).toBeVisible();
  await date.getByTestId('date-manual').click();
  await expect(date.locator('input[type=datetime-local]')).toBeVisible();
});

test('export offers exactly three actions and remembers the selection',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
  await page.keyboard.press('Control+e');
  const advanced=page.locator('[data-section=exp-advanced] .section-toggle');
  if(await advanced.getAttribute('aria-expanded')==='false') await advanced.click();
  const action=page.getByTestId('after-export');
  await expect(action).toHaveText('Do nothing');
  await action.click();
  const items=page.getByRole('menuitem');
  await expect(items).toHaveText([/Do nothing$/, /Open containing folder$/, /Open in default application$/]);
  await items.last().click();
  await page.getByTestId('save-recipe').click();
  await page.keyboard.press('Escape');
  await page.keyboard.press('Control+e');
  await expect(action).toHaveText('Open in default application');
  await expect(page.getByText('Choose application…')).toHaveCount(0);
});

test('date face options fit narrow rails and pills have breathing room',async({page})=>{
  await page.goto('/?open=&allFeatures=1');
  await page.locator('.thumb').first().click();
  await expect(page.getByTestId('tier-badge')).toHaveText('full');
  await page.getByTestId('tab-effects').click();
  const date=page.locator('[data-section=dateBack]');
  await date.locator('.disclosure').click();
  for(const language of ['simplifiedChinese','english']){
    for(const scale of [100,115,130]){
      await page.evaluate(({language,scale})=>{
        const prefs=(window as unknown as {__spk:{settingsStore:{getState():{set(k:string,v:string|number):void}}}}).__spk.settingsStore.getState();
        prefs.set('language',language);
        prefs.set('rightWidth',280);
        prefs.set('interfaceScale',scale);
      },{language,scale});
      const tabs=date.getByRole('tablist').first().getByRole('tab');
      await expect(tabs).toHaveCount(3);
      await expect.poll(()=>date.evaluate(section=>{
        const bounds=section.getBoundingClientRect();
        return [...section.querySelectorAll('[role=tab],.pill-menu,.value-field')].every(el=>{
          const r=el.getBoundingClientRect();
          return r.left>=bounds.left-1 && r.right<=bounds.right+1 && el.scrollWidth<=el.clientWidth+1;
        });
      }),{timeout:1500}).toBe(true);
      expect(await date.locator('.pill-menu').first().evaluate(el=>{
        const s=getComputedStyle(el);
        return parseFloat(s.paddingLeft)>=11 && parseFloat(s.paddingRight)>=11 && el.clientHeight>=18;
      })).toBe(true);
      for(const i of [1,2,0]){
        await tabs.nth(i).click();
        await expect(tabs.nth(i)).toHaveAttribute('aria-selected','true');
      }
    }
  }
});
