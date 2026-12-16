// stocks.ts — the film and paper catalogue (`Model/StockCatalog.swift`),
// read from the Mac app's `StockCatalog.json` (copied to public/assets).

import type {FilmParams} from './params';
export interface Stock {
  id: string;
  name: string;
  stage: 'filming' | 'printing' | string;
  use: 'still' | 'cine' | string;
  monochrome?: boolean;
  type?: string | null;
  targetPrint?: string | null;
  hasPreviewLUT: boolean;
  pairedFilm?: string | null;
  cover?: string | null;
  formats?: string[] | null;
}

export class StockCatalog {
  readonly stocks: Stock[];
  constructor(stocks: Stock[], readonly covers = new Map<string,Array<{file:string;id:string;title:string}>>()) {
    this.stocks = stocks;
  }
  get films() {
    return this.stocks.filter((s) => s.stage === 'filming');
  }
  get papers() {
    return this.stocks.filter((s) => s.stage === 'printing');
  }
  stock(id: string) {
    return this.stocks.find((s) => s.id === id);
  }
  isPositive(id: string) {
    return this.stock(id)?.type === 'positive';
  }
  /** Still first, then cine, as the Mac picker orders them; then by polarity. */
  filmGroups(): { title: 'Positive' | 'Negative' | 'Monochrome'; films: Stock[] }[] {
    const ordered = [...this.films.filter((s) => s.use !== 'cine'), ...this.films.filter((s) => s.use === 'cine')];
    return [
      { title: 'Positive', films: ordered.filter((s) => s.type === 'positive') },
      { title: 'Negative', films: ordered.filter((s) => s.type !== 'positive' && !s.monochrome) },
      { title: 'Monochrome', films: ordered.filter((s) => s.monochrome) },
    ];
  }
  paperGroups(): { title: 'Still' | 'Cine'; papers: Stock[] }[] {
    return [
      { title: 'Still', papers: this.papers.filter((s) => s.use !== 'cine') },
      { title: 'Cine', papers: this.papers.filter((s) => s.use === 'cine') },
    ];
  }
  selectFilm(p:FilmParams,id:string,reset=false):FilmParams {
    const film=this.stock(id);
    if(film?.stage!=='filming')return p;
    const slide=this.isPositive(id);
    const compatible=!!film.monochrome===!!this.stock(p.printStock)?.monochrome;
    const fallback=film.monochrome?'ilford_multigrade_iv_rc':'kodak_supra_endura';
    const target=reset?null:film.targetPrint;
    return {...p,filmStock:id,noFilm:false,printStock:target??(compatible?p.printStock:fallback),
      scanFilm:slide || (!this.isPositive(p.filmStock)&&!film.monochrome&&p.scanFilm),
      digitalIntermediate:!slide&&!film.monochrome&&p.digitalIntermediate};
  }
  selectPaper(p:FilmParams,id:string):FilmParams {
    const paper=this.stock(id);
    if(paper?.stage!=='printing'||this.isPositive(p.filmStock)||
        !!paper.monochrome!==!!this.stock(p.filmStock)?.monochrome)return p;
    return {...p,printStock:id,scanFilm:false,digitalIntermediate:false};
  }
  coverURL(id: string, prefs?:{artwork:Record<string,string>;alternate:boolean}): string | null {
    const variants = this.covers.get(id)??[];
    const chosen=variants.find(v=>v.id===prefs?.artwork[id])??variants[prefs?.alternate&&variants.length>1?1:0];
    if (chosen) return 'assets/FilmArtwork/'+chosen.file;
    const c = this.stock(id)?.cover;
    return c ? `assets/FilmCovers/${c}` : null;
  }
}

export const EMPTY_CATALOG = new StockCatalog([]);

export async function loadCatalog(): Promise<StockCatalog> {
  try {
    const [r, artwork] = await Promise.all([
      fetch('assets/StockCatalog.json'),
      fetch('assets/FilmArtwork/catalog.json').then(r=>r.json() as Promise<Array<{stockID:string;file:string;id:string;title:string}>>).catch(()=>[]),
    ]);
    const covers = new Map<string,typeof artwork>();
    for (const entry of artwork) {
      covers.set(entry.stockID,[...(covers.get(entry.stockID)??[]),entry]);
    }
    const j = (await r.json()) as { stocks: Stock[] };
    return new StockCatalog(j.stocks ?? [],covers);
  } catch {
    return EMPTY_CATALOG;
  }
}
