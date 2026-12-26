import {test,expect} from '@playwright/test';

test('DI outcomes preserve the dimensions returned by the writer',async({page})=>{
 await page.goto('/?open=&allFeatures=1');
 await page.locator('.thumb').first().click();
 await expect(page.getByTestId('tier-badge')).toHaveText('full',{timeout:20000});
 const sizes=await page.evaluate(async()=>{
  const session='/src/state/session.ts',file='/src/export/exporter.ts',recipes='/src/export/recipes.ts';
  const s=(await import(session)).sessionStore.getState();
  const recipe=(await import(recipes)).DEFAULT_RECIPES.find((r:{format:string})=>r.format==='di');
  const frame={...s.sidecar,path:s.selection,session:s.engineSession,native:s.nativeSize};
  const out=await (await import(file)).exportFrame(recipe,frame,s.catalog,s.hello.methods);
  return {out,native:s.nativeSize};
 });
 expect(sizes.out).toMatchObject({kind:'written',width:sizes.native.width,height:sizes.native.height,carriesEdits:false});
});
