import { Projects } from './Projects';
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
  const home=useSession(s=>s.homeOpen);
  const exporting=useSession(s=>s.exportOpen);
  const width = useSettings(s => s.rightWidth);
  const batch = useSession(s => s.batchExporting);
  return <>
    <Projects/>
    <div className="editor" inert={home||exporting} hidden={home} style={{['--right-width' as string]:width+'px',pointerEvents:batch?'none':undefined}} data-testid="editor">
      <TopBar/>
      <div className="workspace">
        <div className="photo-column">
        <main className="centre">
          <Canvas/>
          <NavigatorSection/>
          <CanvasControls/>
          <HostFailure/>
        </main>
        <Filmstrip/>
        </div>
        <Inspector/>
      </div>
    </div>
    <SettingsDialog/>
    <AboutDialog/>
    <ExportPage/>
  </>;
}
