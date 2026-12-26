import {expect,it} from 'vitest';
import {resets} from './resetPages';

it('resets each preference only on the page where it is edited',()=>{
 const keys=Object.values(resets).flat();
 expect(new Set(keys).size).toBe(keys.length);
 expect(resets.projects).toEqual(expect.arrayContaining(['resume','confirmRemoval']));
 expect(keys).not.toContain('stockList');
});
it('restores the rendering preview size with the rendering defaults',()=>{
 expect(resets.rendering).toContain('previewLongEdge');
});
