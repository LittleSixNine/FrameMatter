import { Canvas } from '../canvas/Canvas';
import { NavigatorSection } from '../panels/LeftRail';
import { useSettings } from '../state/settings';
import { useSession } from '../state/session';
import { Filmstrip } from './Filmstrip';
import { CanvasControls, TopBar } from './TopBar';
import { Inspector } from './Inspector';
import { AboutDialog, HostFailure, SettingsDialog } from './Dialogs';
import { ExportPage } from '../export/ExportPage';

export function EditorWindow() {
  const width = useSettings(s => s.rightWidth);
  const batch = useSession(s => s.batchExporting);
  return <>
    <div className="editor" style={{['--right-width' as string]:width+'px',pointerEvents:batch?'none':undefined}} data-testid="editor">
      <TopBar/>
      <div className="workspace">
        <main className="centre">
          <Canvas/>
          <NavigatorSection/>
          <CanvasControls/>
          <HostFailure/>
        </main>
        <Inspector/>
      </div>
      <Filmstrip/>
    </div>
    <SettingsDialog/>
    <AboutDialog/>
    <ExportPage/>
  </>;
}
