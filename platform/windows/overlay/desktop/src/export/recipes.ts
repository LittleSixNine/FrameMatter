// recipes.ts — an export recipe (`Export/ExportRecipe.swift`): format, depth,
// colour space, size, naming, folder and what to do about an existing file.
// Pure; `recipes.test.ts` pins the naming.

export type ExportFormat = 'jpeg' | 'png' | 'tiff' | 'di';
export type ExportSpace = 'sRGB'|'display-p3'|'prophoto'|'adobe-rgb'|'rec2020'|`icc:${string}`;
export type NameToken = 'originalName' | 'filmStock' | 'printStock' | 'date'|'capture'|'project'|'number'|'custom';
export const NAME_TOKENS: NameToken[] = ['originalName', 'filmStock', 'printStock', 'date','capture','project','number','custom'];
export type ExistingPolicy = 'addSuffix' | 'overwrite' | 'skip' | 'ask';

export interface ExportRecipe {
  id: string;
  name: string;
  format: ExportFormat;
  bitDepth: 8 | 16;
  tiffCompression?:'lzw'|'none';
  embedsPreview?:boolean;
  openWith?:'none'|'folder'|'default';
  colorSpace: ExportSpace;
  sharpen?:number;
  quality: number;
  /** 0 = the frame's own size. */
  longEdge: number;
  folder: {kind:'ask'} | { kind: 'besideOriginal' } | { kind: 'fixed'; path: string };
  subfolder: string;
  existing: ExistingPolicy;
  unsafeFolder?:boolean;
  naming: { ids?:boolean; start?:number; digits?:number; text?:string; order: NameToken[]; tokens: NameToken[]; separator: string };
}

const naming = (): ExportRecipe['naming'] => ({ order: [...NAME_TOKENS], ids:true,tokens: ['originalName', 'filmStock'], separator: '_' });

export const DEFAULT_RECIPES: ExportRecipe[] = [
  { id: 'jpeg-p3', name: 'JPEG — Display P3', format: 'jpeg', bitDepth: 8, colorSpace: 'display-p3', quality: 95, longEdge: 0, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
  { id: 'tiff-prophoto', tiffCompression:'lzw', name: 'TIFF 16-bit — ProPhoto', format: 'tiff', bitDepth: 16, colorSpace: 'prophoto', quality: 100, longEdge: 0, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
  { id: 'png-srgb', name: 'PNG 8-bit — sRGB', format: 'png', bitDepth: 8, colorSpace: 'sRGB', quality: 100, longEdge: 0, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
  { id: 'di', name: 'Digital Intermediate', format: 'di', bitDepth: 16, colorSpace: 'display-p3', quality: 100, longEdge: 0, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
  { id: 'jpeg-srgb', name: 'JPEG — sRGB', format: 'jpeg', bitDepth: 8, colorSpace: 'sRGB', quality: 90, longEdge: 0, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
  { id: 'jpeg-srgb-web', name: 'JPEG — sRGB 2048', format: 'jpeg', bitDepth: 8, colorSpace: 'sRGB', quality: 90, longEdge: 2048, folder: { kind: 'besideOriginal' }, subfolder: '_prints', existing: 'addSuffix', naming: naming() },
];

export const extensionOf = (r: ExportRecipe) => (r.format === 'jpeg' ? 'jpg' : r.format === 'png' ? 'png' : 'tif');

/** The host's `format` for a recipe. PNG is 8-bit only on this host. */
export function hostFormat(r: Pick<ExportRecipe,'format'|'bitDepth'>): 'tiff16' | 'tiff8' | 'jpeg' | 'png' {
  if (r.format === 'jpeg') return 'jpeg';
  if (r.format === 'png') return 'png';
  return r.bitDepth === 8 ? 'tiff8' : 'tiff16';
}

export interface NameContext {
  originalName: string;
  filmStock: string;
  printStock: string;
  date: Date;
  project?:string;capture?:string;index?:number;
}

const pad = (n: number) => String(n).padStart(2, '0');

/** The filename stem; every token empty falls back to the original name. */
export function component(text:string){
  const safe=text.replace(/[<>:"/\\|?*\p{Cc}]/gu,'-').trim().replace(/[. ]+$/,'');
  return /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(safe)?'_'+safe:safe;
}
export function pathKey(path:string){
  return path.normalize("NFC").replaceAll('\\','/').split('/').map(s=>s.replace(/[. ]+$/,'')).join('/').toLowerCase();
}
export function stem(r: ExportRecipe, c: NameContext): string {
  const chosen = r.naming.order.filter((t) => r.naming.tokens.includes(t));
  const parts = chosen
    .map((t) => {
      switch (t) {
        case 'originalName':
          return c.originalName;
        case 'filmStock':
          return c.filmStock;
        case 'printStock':
          return c.printStock;
        case 'project':return c.project??'';
        case 'custom':return r.naming.text?.trim()??'';
        case 'capture':return /^(\d{4})[:-](\d\d)[:-](\d\d)/.exec(c.capture??'')?.slice(1).join('-')??'';
        case 'number':return String((r.naming.start??1)+(c.index??0)).padStart(Math.min(9,r.naming.digits??3),'0');
        case 'date':
          return `${c.date.getFullYear()}-${pad(c.date.getMonth() + 1)}-${pad(c.date.getDate())}`;
      }
    })
    .filter((s) => s.length > 0);
  const joined = parts.join(r.naming.separator);
  const safe=component(joined)||component(c.originalName)||'FrameMatter';
  return safe+(r.format==='di'&&!safe.endsWith('_DI')?'_DI':'');
}

/** A stock's name as it goes into a file name: spaces to underscores, no maker prefix doubled. */
export const stockToken = (name: string) => name.replace(/^(Kodak|Fujifilm|Fuji)\s+(Professional\s+)?/, '').replace(/\s+/g, '_');

/** The next free name under the policy: `x.jpg`, `x-1.jpg`, `x-2.jpg`… */
export async function resolveTarget(
  dir: string,
  base: string,
  ext: string,
  policy: ExistingPolicy,
  exists: (p: string) => Promise<boolean>,
  join: (d: string, n: string) => string,
  confirm?: (path:string)=>Promise<boolean>,
): Promise<{ path: string; overwrite: boolean } | null> {
  const first = join(dir, `${base}.${ext}`);
  if (!(await exists(first))) return { path: first, overwrite: false };
  if (policy === 'ask') return await confirm?.(first) ? {path:first,overwrite:true} : null;
  if (policy === 'overwrite') return { path: first, overwrite: true };
  if (policy === 'skip') return null;
  for (let i = 1; i < 10000; i++) {
    const p = join(dir, `${base}-${i}.${ext}`);
    if (!(await exists(p))) return { path: p, overwrite: false };
  }
  throw Error('No free filename / 找不到可用文件名');
}

export function decodeRecipes(raw: unknown): ExportRecipe[] {
  if (!Array.isArray(raw)) return DEFAULT_RECIPES;
  const out: ExportRecipe[] = [];
  for (const r of raw) {
    if (!r || typeof r !== 'object') continue;
    const o = r as Partial<ExportRecipe>;
    const base = DEFAULT_RECIPES.find((d) => d.format === o.format) ?? DEFAULT_RECIPES[0]!;
    const n = o.naming;
    out.push({
      ...base,
      format:base.format,
      openWith:o.openWith==='folder'||o.openWith==='default'?o.openWith:'none',
      name:typeof o.name==='string'&&o.name.trim()?o.name:base.name,
      sharpen:Number.isFinite(o.sharpen)?Math.max(0,Math.min(100,o.sharpen!)):0,
      quality:Number.isFinite(o.quality)?Math.max(10,Math.min(100,Math.round(o.quality!))):base.quality,
      longEdge:o.longEdge&&Number.isFinite(o.longEdge)?Math.max(16,Math.min(60000,Math.round(o.longEdge))):0,
      bitDepth:base.format==='tiff'&&o.bitDepth===8?8:base.bitDepth,
      tiffCompression:o.tiffCompression==='lzw'?'lzw':'none',embedsPreview:o.embedsPreview===true,
      colorSpace:typeof o.colorSpace==='string'&&(['sRGB','prophoto','display-p3','adobe-rgb','rec2020'].includes(o.colorSpace)||o.colorSpace.startsWith('icc:'))?o.colorSpace:base.colorSpace,
      existing:o.existing==='ask'||o.existing==='skip'||o.existing==='overwrite'?o.existing:'addSuffix',
      folder:o.folder?.kind==='ask'?{kind:'ask'}:o.folder?.kind==='fixed'&&typeof o.folder.path==='string'&&o.folder.path.trim()?o.folder:base.folder,
      unsafeFolder:!!o.unsafeFolder||!!(typeof o.subfolder==='string'&&o.subfolder&&component(o.subfolder)!==o.subfolder)||!!(o.folder?.kind==='fixed'&&!o.folder.path?.trim?.()),
      subfolder:typeof o.subfolder==='string'?component(o.subfolder):base.subfolder,
      id: typeof o.id === 'string' ? o.id : `r${out.length}`,
      naming: {
        ids:n?.ids===true,text:typeof n?.text==='string'?n.text:'',
        start:Number.isSafeInteger(n?.start)?Math.max(0,n!.start!):1,
        digits:Number.isSafeInteger(n?.digits)?Math.max(1,Math.min(9,n!.digits!)):3,
        order: Array.isArray(n?.order) ? [...new Set([...n.order.filter((t) => NAME_TOKENS.includes(t)), ...NAME_TOKENS])] : [...NAME_TOKENS],
        tokens: (() => {
          const on = Array.isArray(n?.tokens) ? n.tokens.filter((t) => NAME_TOKENS.includes(t)) : [];
          return on.length ? on : (['originalName'] as NameToken[]);
        })(),
        separator: typeof n?.separator === 'string' ? n.separator : '_',
      },
    } as ExportRecipe);
  }
  return out.length ? out : DEFAULT_RECIPES;
}

export function parseLongEdge(input:string,ceiling=60000){
  // A partially composed string is not a size, even when it starts with digits.
  const digits=input.normalize('NFKC').trim();
  if(!/^\d+$/.test(digits))return NaN;
  const n=Number(digits);
  if(!Number.isSafeInteger(n))return NaN;
  return Math.max(16,Math.min(60000,ceiling,n));
}

// Templates are output-only drafts. Preserve the recipe's identity and all path policy.
export function applyOutputTemplate(current:ExportRecipe,template:ExportRecipe):ExportRecipe {
  const {id,name,folder,subfolder,unsafeFolder,existing,naming}=current;
  return {...template,id,name,folder,subfolder,unsafeFolder,existing,naming};
}
