import { describe, expect, it } from 'vitest';
import { applyOutputTemplate,DEFAULT_RECIPES, parseLongEdge, decodeRecipes, hostFormat, resolveTarget, stem, stockToken } from './recipes';

const ctx = { originalName: 'image_1', filmStock: 'Portra_400', printStock: 'Vision_2383', date: new Date(2026, 9, 6) };

describe('export recipes', () => {
  it('names a file from the chosen tokens in the row order', () => {
    const r = DEFAULT_RECIPES[0]!;
    expect(stem(r, ctx)).toBe('image_1_Portra_400');
    const dated = { ...r, naming: { ...r.naming, tokens: ['date', 'originalName'] as const, order: ['date', 'originalName', 'filmStock', 'printStock'] as const } };
    expect(stem(dated as never, ctx)).toBe('2026-10-06_image_1');
    expect(stem({ ...r, naming: { ...r.naming, tokens: ['filmStock'] } }, { ...ctx, filmStock: '' })).toBe('image_1');
    expect(stem(r, { ...ctx, originalName: 'a/b:c' })).toContain('a-b-c');
  });

  it('a stock name becomes a token', () => {
    expect(stockToken('Kodak Portra 400')).toBe('Portra_400');
    expect(stockToken('Kodak Professional Portra Endura')).toBe('Portra_Endura');
  });

  it('existing files: suffix, overwrite, skip', async () => {
    const taken = new Set(['/o/x.jpg', '/o/x-2.jpg']);
    const exists = async (p: string) => taken.has(p);
    const join = (d: string, n: string) => `${d}/${n}`;
    expect(await resolveTarget('/o', 'x', 'jpg', 'addSuffix', exists, join)).toEqual({ path: '/o/x-1.jpg', overwrite: false });
    expect(await resolveTarget('/o', 'x', 'jpg', 'overwrite', exists, join)).toEqual({ path: '/o/x.jpg', overwrite: true });
    expect(await resolveTarget('/o', 'x', 'jpg', 'skip', exists, join)).toBeNull();
    expect(await resolveTarget('/o', 'y', 'jpg', 'skip', exists, join)).toEqual({ path: '/o/y.jpg', overwrite: false });
  });

  it('host formats', () => {
    expect(DEFAULT_RECIPES.map(hostFormat)).toEqual(['jpeg', 'tiff16', 'png', 'tiff16','jpeg','jpeg']);
  });

  it('reads a hand-edited file leniently', () => {
    expect(decodeRecipes('nonsense')).toBe(DEFAULT_RECIPES);
    const r = decodeRecipes([{ name: 'Mine', format: 'png', naming: { tokens: ['bogus'] } }]);
    expect(r[0]!.name).toBe('Mine');
    expect(r[0]!.naming.order).toHaveLength(8);
  });
});

it('rejects unsafe folder data and keeps old recipes readable',()=>{
 const [r]=decodeRecipes([{name:'旧配方',existing:'bad',format:'tiff',folder:null,subfolder:'..',quality:-1}]);
 expect(r!.existing).toBe('addSuffix');
 expect(r!.folder.kind).toBe('besideOriginal');
 expect(r!.subfolder).not.toBe('..');
 expect(r!.bitDepth).toBe(16);
});

it('keeps ICC but never launches an app from a retired recipe',()=>{
 const [r]=decodeRecipes([{name:'印样',format:'tiff',colorSpace:'icc:sample.icm',openWith:'chosen',application:'proof.exe'}]);
 expect(r).toMatchObject({colorSpace:'icc:sample.icm',openWith:'none'});
 expect(r).not.toHaveProperty('application');
});

it('only accepts the three supported post-export actions',()=>{
 const actions=['none','folder','default','other',undefined];
 const recipes=decodeRecipes(actions.map(openWith=>({format:'jpeg',openWith,application:'old.exe'})));
 expect(recipes.map(r=>r.openWith)).toEqual(['none','folder','default','none','none']);
 expect(JSON.stringify(recipes)).not.toContain('old.exe');
});

it('preserves the old order and keeps an existing library intact',()=>{
 const old=decodeRecipes([{id:'old',format:'jpeg',naming:{order:['printStock','originalName'],tokens:['originalName','printStock'],separator:'-'}}]);
 expect(old).toHaveLength(1);
 expect(old[0]!.id).toBe('old');
 expect(stem(old[0]!,ctx)).toBe('Vision_2383-image_1');
 expect(stem(DEFAULT_RECIPES[3]!,ctx)).toBe('image_1_Portra_400_DI');
});

it('does not commit a partial long edge after IME composition',()=>{
  for(const text of ['240中文','中文','', '2 40','240px','2e3','24.5'])
    expect(parseLongEdge(text),text).toBeNaN();
  expect(parseLongEdge(' ３００ ')).toBe(300);
  expect(parseLongEdge('240')).toBe(240);
})
it('bounds a single long edge by the actual print but keeps the batch ceiling',()=>{
  expect(parseLongEdge('500',384)).toBe(384);
  expect(parseLongEdge('500')).toBe(500);
  expect(parseLongEdge('192240')).toBe(60000);
  expect(parseLongEdge('0',384)).toBe(16);
})

it('changes output settings only, retaining warnings, naming and collision rules',()=>{
  const original={...DEFAULT_RECIPES[1]!,name:'Album',id:'album',unsafeFolder:true,subfolder:'share',
    existing:'skip' as const,folder:{kind:'fixed' as const,path:'C:/test'},naming:{...DEFAULT_RECIPES[1]!.naming,separator:'-'}};
  const web=applyOutputTemplate(original,DEFAULT_RECIPES[5]!);
  expect(web).toMatchObject({name:'Album',id:'album',format:'jpeg',longEdge:2048,existing:'skip',unsafeFolder:true,
    folder:original.folder,subfolder:'share',naming:original.naming});
  expect(web.tiffCompression).toBeUndefined();
  expect(original.format).toBe('tiff');
});
