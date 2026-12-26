// exporter.ts — write the open frame through a recipe (`Export/Exporter.swift`).
//
// The file is the canvas's frame (trap 33): the engine's print, Layer 2, then
// the geometry. With the host's `write_image` the app
// renders `full` as rgba16 in the recipe's space, grades and crops it here —
// the same arithmetic as the canvas shader (`layer2Pixel`, `sourcePoint`) —
// and hands the pixels to the host, which embeds the ICC profile and lands
// the file whole. Without it, `export_image` writes the engine's print and the
// page says that the crop and the grade are not in the file.

import {tz} from '../i18n';
import {detail,sharpen} from '@shared/detail';
import { type Adjustments, PROPHOTO_MID_GREY, SRGB_MID_GREY, curveTables, isNeutral, layer2Pixel, layer2Uniforms } from '@shared/adjustments';
import { type Geometry, isIdentity, outputSize, sourcePoint } from '@shared/geometry';
import type { FilmParams } from '@shared/params';
import type { StockCatalog } from '@shared/stocks';
import { host } from '../host/client';
import {inTauri} from '../host/transport';
import { baseName, dirName, joinPath, platform } from '../platform';
import { component,pathKey,type ExportRecipe, extensionOf, hostFormat, resolveTarget, stem, stockToken } from './recipes';

export interface FrameToExport {
  path: string;
  session: string;
  privacy?:number;index?:number;date?:Date;project?:string;
  params: FilmParams;
  adjustments: Adjustments;
  geometry: Geometry;
  native: { width: number; height: number };
  dateTaken?: string;
  protectedPaths?:ReadonlySet<string>;
  writtenPaths?:Set<string>;
  requestedName?:string;
}

export type ExportOutcome =
  | { kind: 'written'; path: string; width: number; height: number; carriesEdits: boolean }
  | { kind: 'skipped'; path: string }
  | { kind: 'failed'; message: string };

export function hostWrites(methods: readonly string[] | undefined): boolean {
  return !!methods?.includes('write_image');
}

export async function targetFor(r: ExportRecipe, f: FrameToExport, catalog: StockCatalog) {
  if(r.folder.kind==='ask')throw Error('Choose a destination / 请选择导出目录');
  if(r.unsafeFolder||r.subfolder&&component(r.subfolder)!==r.subfolder)throw Error('Invalid subfolder / 子文件夹无效');
  if(r.folder.kind==='fixed'&&(!r.folder.path.trim()||r.folder.path.split(/[\\/]/).includes('..')))throw Error('Invalid output folder / 导出目录无效');
  const dir0 = r.folder.kind === 'fixed' ? r.folder.path : dirName(f.path);
  const dir = r.subfolder.trim() ? joinPath(dir0, component(r.subfolder)) : dir0;
  const name = baseName(f.path).replace(/\.[^.]+$/, '');
  const date = f.date??new Date();
  const base = stem(r, {
    originalName: name,index:f.index,project:f.project,capture:f.dateTaken??undefined,
    filmStock:r.naming.ids?f.params.filmStock:stockToken(catalog.stock(f.params.filmStock)?.name ?? f.params.filmStock),
    printStock: f.params.scanFilm ? 'Scan' : r.naming.ids?f.params.printStock:stockToken(catalog.stock(f.params.printStock)?.name ?? f.params.printStock),
    date: Number.isFinite(date.getTime()) ? date : new Date(),
  });
  return {dir,base:f.requestedName?component(f.requestedName):base};
}

/** The file's pixels: the print (rgba16) → geometry → Layer 2, at `out` size. */
import {finishPair,finalGrade} from '@shared/pairPrint';
import {type Paper,addPaper,loadPaper,pageSize,photoRect} from '@shared/paper';
export function filePixels(
  src: Uint16Array,
  srcSize: { width: number; height: number },
  g: Geometry,
  a: Adjustments,
  out: { width: number; height: number },
  midGrey: number,paper?:Paper,
): Uint16Array {
  const [ox,oy,pw,ph]=paper?photoRect(outputSize(g,srcSize),paper.id):[0,0,1,1] as const;
  const u = layer2Uniforms(a, midGrey);
  const tables = u.curvesActive ? curveTables(a.curves) : null;
  const { width: W, height: H } = srcSize;
  const local=a.enabled&&(a.clarity||a.texture)?detail(src,W,H,a.clarity,a.texture):null;
  const res = new Uint16Array(out.width * out.height * 4);
  const k = 1 / 65535;
  // For an unrotated crop the two axes are independent. Run the same
  // geometry code per column/row, preserving the original double precision
  // and order of all interpolation and grading operations.
  const columns=g.angle===0 && g.quarterTurns===0 ? new Float64Array(out.width) : null;
  const normalizedX=(u:number)=>Math.min(1,Math.max(0,(u-ox)/pw));
  if(columns)for(let x=0;x<out.width;x++)
    columns[x]=sourcePoint(g,{x:normalizedX((x+.5)/out.width),y:0},srcSize).x;
  for (let y = 0; y < out.height; y++) {
    const vv=(y+.5)/out.height;
    const normalY=Math.min(1,Math.max(0,(vv-oy)/ph));
    const row=columns?sourcePoint(g,{x:0,y:normalY},srcSize).y:0;
    for (let x = 0; x < out.width; x++) {
      const uu=(x+.5)/out.width;
      const s=columns?{x:columns[x]!,y:row}:sourcePoint(g,{x:normalizedX(uu),y:normalY},srcSize);
      const fx = Math.min(Math.max(s.x * W - 0.5, 0), W - 1);
      const fy = Math.min(Math.max(s.y * H - 0.5, 0), H - 1);
      const x0 = Math.floor(fx);
      const y0 = Math.floor(fy);
      const x1 = Math.min(x0 + 1, W - 1);
      const y1 = Math.min(y0 + 1, H - 1);
      const tx = fx - x0;
      const ty = fy - y0;
      const c: [number, number, number] = [0, 0, 0];
      for (let ch = 0; ch < 3; ch++) {
        const p00 = src[(y0 * W + x0) * 4 + ch]!;
        const p01 = src[(y0 * W + x1) * 4 + ch]!;
        const p10 = src[(y1 * W + x0) * 4 + ch]!;
        const p11 = src[(y1 * W + x1) * 4 + ch]!;
        c[ch] = ((p00 * (1 - tx) + p01 * tx) * (1 - ty) + (p10 * (1 - tx) + p11 * tx) * ty) * k;
      }
      if(local){
        const gain=local(Math.round(fx),Math.round(fy),.2126*c[0]+.7152*c[1]+.0722*c[2]);
        c[0]*=gain;c[1]*=gain;c[2]*=gain;
      }
      const graded=layer2Pixel(c,u,tables,s.x,s.y);
      if(paper)addPaper(paper,uu,vv,graded);
      const [r,gg,b]=graded;
      const o = (y * out.width + x) * 4;
      res[o] = Math.round(r * 65535);
      res[o + 1] = Math.round(gg * 65535);
      res[o + 2] = Math.round(b * 65535);
      res[o + 3] = 65535;
    }
  }
  return res;
}

export function outputFor(r: ExportRecipe, g: Geometry, native: { width: number; height: number },id='') {
  return fitOutput(r.longEdge,pageSize(outputSize(g,native),id));
}

function fitOutput(longEdge:number,o:{width:number;height:number}) {
  if (!longEdge || longEdge >= Math.max(o.width, o.height)) return o;
  const k = longEdge / Math.max(o.width, o.height);
  return { width: Math.max(1, Math.round(o.width * k)), height: Math.max(1, Math.round(o.height * k)) };
}

// Only these recipe fields can affect the proof pixels. File management
// changes must not enqueue another full-resolution render.
type ProofRecipe=Pick<ExportRecipe,'format'|'bitDepth'|'colorSpace'|'longEdge'|'quality'|'sharpen'>;
// Only an untouched 1:1 Layer 2 can be forwarded. A resize, even of a
// neutral image, uses the existing bilinear sampling and rounding.
export function nativePrintEligible(r:ProofRecipe,f:FrameToExport,methods:readonly string[]|undefined){
  return !!methods?.includes('native_print_output') && methods.includes('display_lut') &&
    r.format!=='di' && !r.longEdge && !r.sharpen && !f.params.pair &&
    !f.params.paperBorder && isIdentity(f.geometry) &&
    (!f.adjustments.enabled || isNeutral(f.adjustments));
}
function printRequest(f:FrameToExport,methods:readonly string[]|undefined){
  return {native_print:true,session:f.session,cache:!!methods?.includes('develop_cache'),no_film:!!f.params.noFilm};
}
function printPixels(payload:Uint8Array){
  // Each binary response owns its backing buffer. Odd header lengths need
  // one alignment copy. Never include the protocol header in the upload.
  if (payload.byteLength%2) throw Error('Truncated 16-bit print');
  return payload.byteOffset%2 ? new Uint16Array(payload.slice().buffer)
    : new Uint16Array(payload.buffer,payload.byteOffset,payload.byteLength/2);
}

async function preparePixels(r:ProofRecipe,f:FrameToExport,methods:readonly string[]|undefined){
      const working=!!methods?.includes('display_lut');
      const display = working?'prophoto':r.colorSpace === 'sRGB' ? 'srgb' : r.colorSpace;
      const rr = await host().transport.request(
        'render',
        { session: f.session,cache:!!methods?.includes("develop_cache"), no_film: !!f.params.noFilm, tier: 'full', format: 'rgba16', display },
        { timeoutMs: 1_800_000 },
      );
      const info = rr.result.image as { width: number; height: number; row_bytes: number };
      if(info.row_bytes!==info.width*8||rr.payload.byteLength!==info.width*info.height*8)
        throw Error('Unexpected print stride');
      const src = printPixels(rr.payload);
      const original = pageSize(outputSize(f.geometry,{width:info.width,height:info.height}),f.params.paperBorder);
      const out = fitOutput(r.longEdge,original);
      const midGrey = working||r.colorSpace === 'prophoto' ? PROPHOTO_MID_GREY : SRGB_MID_GREY;
      await finishPair(f.session,f.params,f.adjustments,src,info.width,info.height,midGrey,async()=>{
        const r=await host().transport.request('render',{session:f.session,tier:'full',format:'rgba16',display,reprint:true,cache:!!methods?.includes('develop_cache')},{timeoutMs:1800000});
        return printPixels(r.payload);
      });
      const px = filePixels(src, { width: info.width, height: info.height }, f.geometry, finalGrade(f.params,f.adjustments), out, midGrey,await loadPaper(f.params.paperBorder));
      const skip=f.params.filmEdge.active||f.params.dateBack.active||f.params.paperBorder||r.format==='di';
      return {original,out,px:skip?px:sharpen(px,out.width,out.height,r.sharpen??0),working};
}
export async function softProof(r:ProofRecipe,f:FrameToExport,methods:readonly string[],actual=false,compression=false){
  const prepared=nativePrintEligible(r,f,methods)?null:await preparePixels(r,f,methods);
  const source=prepared
    ? {width:prepared.out.width,height:prepared.out.height,working_prophoto:prepared.working}
    : printRequest(f,methods);
  const {result,payload}=await host().transport.request('soft_proof',{
    ...source,color_space:r.colorSpace,format:hostFormat(r),actual_size:actual,quality:r.quality,compression
  },prepared?{payload:new Uint8Array(prepared.px.buffer),timeoutMs:600000}:{timeoutMs:1800000});
  const original=prepared?.original??{width:Number(result.print_width),height:Number(result.print_height)};
  return {original,out:prepared?.out??original,width:Number(result.width),height:Number(result.height),data:payload,clipped:Number(result.clipped)};
}
export async function exportFrame(r: ExportRecipe, f: FrameToExport, catalog: StockCatalog, methods: readonly string[] | undefined): Promise<ExportOutcome> {
  try {
    const {pair,doubleExposure,noFilm}=f.params;
    if(inTauri()){
      const sources=[pair?null:f.path,pair?.left?.path,pair?.right?.path,!noFilm&&doubleExposure.active?doubleExposure.path:null];
      await Promise.all(sources.map(async path=>{
        if(path&&!await platform().pathExists(path))throw Error('Missing source / 缺少原图 '+baseName(path));
      }));
    }
    const { dir, base } = await targetFor(r, f, catalog);
    if(r.folder.kind==='fixed'&&inTauri()&&!await platform().pathExists(r.folder.path))
      throw Error('Output folder is offline / 导出文件夹不可用');
    await platform().ensureDir(dir);
    const inputs=[f.path,pair?.left?.path,pair?.right?.path,doubleExposure.path];
    const reserved=(path:string)=>inputs.some(x=>x&&pathKey(x)===pathKey(path))||
      f.protectedPaths?.has(pathKey(path))||f.writtenPaths?.has(pathKey(path));
    const first=joinPath(dir,base+'.'+extensionOf(r));
    const policy=(r.existing==='overwrite'||r.existing==='ask')&&reserved(first)?'addSuffix':r.existing;
    const target=await resolveTarget(dir,base,extensionOf(r),policy,async path=>!!reserved(path)||await platform().pathExists(path),joinPath,
      path=>platform().confirm('FrameMatter',tz('Replace this output? Choose No to skip it.','覆盖此输出文件？选择“否”将跳过。')+'\n'+path));
    if (!target) return { kind: 'skipped', path: joinPath(dir, `${base}.${extensionOf(r)}`) };
    if (r.format === 'di') {
      const res = await host().exportDi(f.session, f.params.printStock, target.path,target.overwrite,f.privacy);
      return { kind: 'written', path: res.path, width: res.width, height: res.height, carriesEdits: false };
    }
    const edited = !!f.params.paperBorder || !isIdentity(f.geometry) || (f.adjustments.enabled && !isNeutral(f.adjustments));
    if (hostWrites(methods)) {
      const prepared=nativePrintEligible(r,f,methods)?null:await preparePixels(r,f,methods);
      const source=prepared
        ? {width:prepared.out.width,height:prepared.out.height,working_prophoto:prepared.working}
        : printRequest(f,methods);
      const w = await host().transport.request(
        'write_image',
        {
          path: target.path,
          format: hostFormat(r),
          quality: r.format === 'jpeg' ? r.quality : undefined,
          color_space: r.colorSpace,
          ...source,
          privacy:f.privacy??7,overwrite: target.overwrite,lzw:r.tiffCompression==='lzw',preview_page:!!r.embedsPreview,
          source_path: f.params.pair?.left?.path??f.params.pair?.right?.path??f.path,
        },
        prepared?{ payload: new Uint8Array(prepared.px.buffer), timeoutMs: 600_000 }:{timeoutMs:1800000},
      );
      return { kind: 'written', path: String(w.result.path), width: prepared?.out.width??Number(w.result.width), height: prepared?.out.height??Number(w.result.height), carriesEdits: true };
    }
    const res = await host().exportImage({
      session: f.session,
      path: target.path,
      format: hostFormat(r),
      quality: r.format === 'jpeg' ? r.quality : undefined,
      color_space: r.colorSpace,
      long_edge: r.longEdge || undefined,
      privacy:f.privacy??7,overwrite: target.overwrite,
    });
    return { kind: 'written', path: res.path, width: res.width, height: res.height, carriesEdits: !edited };
  } catch (e) {
    return { kind: 'failed', message: (e as Error).message };
  }
}

export async function exportCube(printStock: string, suggested: string): Promise<string | null> {
  const p = await platform().pickSave('Export .cube', suggested, 'cube');
  if (!p) return null;
  const r = await host().exportCube(printStock, p);
  return r.path;
}
