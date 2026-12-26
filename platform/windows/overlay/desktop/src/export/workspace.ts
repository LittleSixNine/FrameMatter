// The export range is captured from the editor once. Browsing a proof does
// not change what "current" and "selected" mean until the next export page.
export type RangeMode='current'|'selected'|'all';

export function exportRange(mode:RangeMode,ordered:readonly string[],current:string|null,selected:readonly string[]){
  if(mode==='current')return current&&ordered.includes(current)?[current]:[];
  if(mode==='all')return [...ordered];
  const initial=new Set(selected);
  return ordered.filter(path=>initial.has(path));
}

export function includedPhotos(paths:readonly string[],excluded:readonly string[]){
  const removed=new Set(excluded);
  return paths.filter(path=>!removed.has(path));
}

// Fit is encoded as 0. The viewer measures its pane in logical pixels,
// while zoom 1 is one physical display pixel per output pixel.
export function proofZoomStep(zoom:number,factor:number,dpr:number,pane:{clientWidth:number;clientHeight:number},image:{width:number;height:number}){
  const fit=dpr*Math.min(pane.clientWidth/image.width,pane.clientHeight/image.height);
  const next=(zoom||fit)*factor;
  if(!Number.isFinite(next)||next<=0)return zoom;
  return Math.min(8,Math.max(.01,next));
}
