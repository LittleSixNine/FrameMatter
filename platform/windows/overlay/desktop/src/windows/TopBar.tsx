import * as DropdownMenu from '@radix-ui/react-dropdown-menu';
import { BeforeAfter, ZoomIn, ZoomOut } from '../controls/icons';
import { t, tz } from '../i18n';
import { cancelCrop, currentFitZoom, setOriginal, setPages, setTool, toggleCompare, useSession, zoomStep, zoomTo, zoomToFit } from '../state/session';
import { baseName } from '../platform';

export function TransferGlyph({ down = false }: { down?: boolean }) {
  return <svg width={down ? 18 : 24} height={down ? 18 : 24} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" aria-hidden>
    <path d="M3.5 13.6v4.9Q3.5 20 5 20h14q1.5 0 1.5-1.5v-4.9" />
    <path d={down ? 'M12 3.5v11M8.25 10.75 12 14.5l3.75-3.75' : 'M12 14.5v-11M8.25 7.25 12 3.5l3.75 3.75'} />
  </svg>;
}

export function TopBar() {
  const crop = useSession(s => s.tool === 'crop');
  const selection = useSession(s => s.selection);
  const status = useSession(s => s.status);
  const native = useSession(s => s.nativeSize);
  const proPhoto=useSession(s=>s.proPhoto);
  const info = selection ? [baseName(selection),native && native.width+'×'+native.height,proPhoto?'ProPhoto RGB → sRGB':'sRGB'].filter(Boolean).join('  ·  ') : '';
  return <header className="topbar" data-testid="topbar">
    <div className="identity">
      <img src="assets/BootTitle.png" alt="FrameMatter" width="132" height="24" />
      <span className="bar-status" data-testid="status" title={status || info}>{status || info}</span>
    </div>
    {crop && <div className="crop-actions">
      <button className="btn" onClick={cancelCrop}>{tz('Cancel','取消')}</button>
      <button className="btn primary" onClick={() => setTool('select')}>{tz('Apply crop','确认裁剪')}</button>
    </div>}
    <button className="transfer" title={t('helpExport')+' (Ctrl+E)'} disabled={!selection} onClick={() => setPages({exportOpen:true})} data-testid="export-button">
      <TransferGlyph/>{tz('Export','导出')}
    </button>
  </header>;
}

export function CanvasControls() {
  const view = useSession(s => s.view);
  const selection = useSession(s => s.selection);
  const comparing = useSession(s => s.comparing);
  const original = useSession(s => s.showingOriginal);
  const zoomLocked = useSession(s => s.tool === 'crop');
  const fit = useSession(s => s.fitZoom);
  const pct = Math.round((view.fit ? fit : view.zoom)*100);
  if (!selection || zoomLocked) return null;
  return <>
    <div className="view-controls">
      <DropdownMenu.Root>
        <DropdownMenu.Trigger asChild disabled={zoomLocked}>
          <button className="zoom-pill" title={view.fit ? tz('Fitted to the window (,)', '适合窗口（,）') : tz('Zoom', '缩放')} data-testid="zoom-pill">
            {selection ? `${pct} %` : '—'}
          </button>
        </DropdownMenu.Trigger>
        <DropdownMenu.Portal>
          <DropdownMenu.Content className="menu" sideOffset={4}>
            <DropdownMenu.Item className="menu-item" onSelect={zoomToFit}>
              <span className="check">{view.fit ? '✓' : ''}</span>
              {t('helpFit')}
            </DropdownMenu.Item>
            {[0.25, 0.5, 1, 2, 4].map((f) => (
              <DropdownMenu.Item key={f} className="menu-item" onSelect={() => zoomTo(f)}>
                <span className="check">{!view.fit && view.zoom === f ? '✓' : ''}</span>
                {f * 100} %
              </DropdownMenu.Item>
            ))}
          </DropdownMenu.Content>
        </DropdownMenu.Portal>
      </DropdownMenu.Root>

      <button className="icon-btn" disabled={zoomLocked || !selection} title={t('helpZoomOut') + ' (Ctrl+−)'} onClick={() => zoomStep(-1, currentFitZoom)}>
        <ZoomOut />
      </button>
      <button className="icon-btn" disabled={zoomLocked || !selection} title={t('helpZoomIn') + ' (Ctrl++)'} onClick={() => zoomStep(1, currentFitZoom)}>
        <ZoomIn />
      </button>

      <button className={'icon-btn compare-button'+(comparing?' active':'')} onClick={toggleCompare} title={t('helpBeforeAfter')+' (Y)'}>
        <BeforeAfter/>
      </button>
    </div>
    <button className="hold-original" data-testid="hold-original" aria-pressed={original} title={tz('Hold for original (Space)', '按住查看原图（空格）')}
      onPointerDown={e=>{e.currentTarget.setPointerCapture(e.pointerId);setOriginal(true)}}
      onLostPointerCapture={()=>setOriginal(false)} onPointerUp={()=>setOriginal(false)} onBlur={()=>setOriginal(false)}
      onKeyDown={e=>{if(e.key==='Enter'||e.key===' ')setOriginal(true)}} onKeyUp={()=>setOriginal(false)}>
      <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"><path d="M2 12Q12-2 22 12Q12 26 2 12Z"/><circle cx="12" cy="12" r="3"/></svg>
      {t('actionOriginal')}
    </button>
  </>;
}
