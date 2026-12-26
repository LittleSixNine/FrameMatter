// StockList.tsx — the film and paper lists: group headers, a rounded white
// selection, the orange CINE pill, a cover where the catalogue has one.

export interface StockRow {
  id: string;
  name: string;
  subtitle?:string;
  header?: boolean;
  cine?: boolean;
  cover?: string | null;
  disabled?: boolean;
  reason?: string | null;
}

export function StockList({ rows, selected, onSelect, testId, list }: { list?:boolean; rows: StockRow[]; selected: string; onSelect: (id: string) => void; testId?: string }) {
  if (testId === 'film-list' && !list) return (
    <div className="film-grid" role="listbox" data-testid={testId}>
      {rows.map(r=>r.header ? <strong key={r.id}>{r.name}</strong> :
        <button type="button" role="option" aria-selected={r.id===selected} key={r.id} data-stock={r.id}
          title={r.name} onClick={()=>onSelect(r.id)}>
          {r.cover && <img loading="lazy" alt="" src={r.cover}/>}
          <span>{r.name}</span>
        </button>)}
    </div>
  );
  return (
    <div className="stock-well" role="listbox" data-testid={testId}>
      {rows.map((r) =>
        r.header ? (
          <div key={r.id} className="stock-group">
            {r.name}
          </div>
        ) : (
          <button type="button" disabled={r.disabled}
            key={r.id}
            role="option"
            aria-selected={r.id === selected}
            aria-disabled={r.disabled}
            className={'stock-row' + (r.id === selected ? ' selected' : '') + (r.disabled ? ' disabled' : '')}
            title={r.disabled ? (r.reason ?? undefined) : r.name}
            onClick={() => !r.disabled && onSelect(r.id)}
            data-stock={r.id}
          >
            <span className="name">{r.name}{r.subtitle&&<small>{r.subtitle}</small>}</span>

            {r.cine && <span className="cine-pill">CINE</span>}
          </button>
        ),
      )}
    </div>
  );
}
