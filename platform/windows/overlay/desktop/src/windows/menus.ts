import { currentGrade,importPair,createPair,sessionStore,toggleInspector } from '../state/session';
// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// Native popup menus retain keyboard navigation without a second menu row.
import { LogicalPosition } from '@tauri-apps/api/dpi';
import { Menu, MenuItem, PredefinedMenuItem, Submenu } from '@tauri-apps/api/menu';
import { t, tz } from '../i18n';
import { openDialog, openExport, openFilesDialog, restartHost, revealSettings } from './actions';
import {
  copySettings,
  currentFitZoom,
  pasteSettings,
  redo,
  resetAdjustments,
  resetCrop,
  resetParams,
  selectAllFrames,
  selectRelative,
  setAdjustments,
  setGeometry,
  setPages,
  setTool,
  solveNow,
  syncSettings,
  toggleCompare,
  undo,
  zoomStep,
  zoomTo,
  zoomToFit,
} from '../state/session';
import { settingsStore } from '../state/settings';
import { turned } from '@shared/geometry';
import { platform } from '../platform';

let rootMenu: Menu | undefined;
let groups: Record<string, Submenu> = {};
let installing: Promise<void> | undefined;

export function showMenu(key?: string) {
  const anchor = document.getElementById('app-menu');
  const s = sessionStore.getState();
  if (!anchor || s.batchExporting || s.exportOpen || s.settingsOpen || s.aboutOpen) return;
  const rect = anchor.getBoundingClientRect();
  const at = new LogicalPosition(rect.left, rect.bottom + 3);
  void (installing ?? installMenu()).then(() => (key ? groups[key] : rootMenu)?.popup(at)).catch(console.error);
}

export function installMenu() {
  installing = buildMenu();
  return installing;
}

const item=(text:string,action:()=>void,shortcut?:string)=>{
  const label=shortcut?text+'\t'+shortcut.replace('CmdOrCtrl','Ctrl'):text;
  return MenuItem.new({text:label,action:()=>{
  const s=sessionStore.getState();
  if(s.batchExporting||s.exportOpen||s.settingsOpen||s.aboutOpen)return;
  if(document.activeElement?.matches('input,textarea,[contenteditable]')&&['CmdOrCtrl+A','CmdOrCtrl+Z','CmdOrCtrl+Shift+Z'].includes(shortcut??''))return;
  action();
} });
};
const sep = () => PredefinedMenuItem.new({ item: 'Separator' });

let stopMenuUpdates: (()=>void) | undefined;
async function buildMenu(): Promise<void> {
  const file = await Submenu.new({
    text: tz('&File', '文件(&F)'),
    items: [
      await item(tz('Import…', '导入…'), () => window.dispatchEvent(new Event('framematter-import')), 'CmdOrCtrl+O'),
      await item(tz('Open Folder…', '打开文件夹…'), () => void openDialog()),
      await item(tz('Open Photographs…', '打开照片…'), () => void openFilesDialog(), 'CmdOrCtrl+Shift+O'),
      await item(tz('Import half frame…','导入半格文件…'),()=>void importPair()),
      await item(tz('Create half frame','新建半格'),()=>void createPair(),'CmdOrCtrl+J'),
      await item(tz('Export…', '导出…'), openExport, 'CmdOrCtrl+E'),
      await sep(),
      await item(tz('Settings…', '设置…'), () => setPages({ settingsOpen: true }), 'CmdOrCtrl+,'),
      await sep(),
      await item(tz('Quit', '退出'), () => void import('@tauri-apps/api/window').then((w) => w.getCurrentWindow().close()), 'CmdOrCtrl+Q'),
    ],
  });
  const edit = await Submenu.new({
    text: tz('&Edit', '编辑(&E)'),
    items: [
      await item(t('actionSolve'), () => void solveNow()),
      await item(tz('Undo', '撤销'), undo, 'CmdOrCtrl+Z'),
      await item(tz('Redo', '重做'), redo, 'CmdOrCtrl+Shift+Z'),
      await sep(),
      await item(tz('Copy Settings', '拷贝设置'), copySettings, 'CmdOrCtrl+Shift+C'),
      await item(tz('Paste Settings', '粘贴设置'), () => void pasteSettings(), 'CmdOrCtrl+Shift+V'),
      await sep(),
      await item(tz('Select All Photos', '选择全部照片'), selectAllFrames, 'CmdOrCtrl+A'),
      await item(tz('Sync Settings', '同步设置'), () => void syncSettings()),
    ],
  });
  const zoomItems = [
      await item(tz('Zoom In', '放大'), () => zoomStep(1, currentFitZoom), 'CmdOrCtrl+='),
      await item(tz('Zoom Out', '缩小'), () => zoomStep(-1, currentFitZoom), 'CmdOrCtrl+-'),
      await item(tz('Zoom to Fit  ( , )', '适合窗口  ( , )'), zoomToFit, 'CmdOrCtrl+0'),
      await item(tz('Zoom to 100 %  ( . )', '缩放到 100 %  ( . )'), () => zoomTo(1)),
  ];
  const bypassLabel = (on:boolean) => on ? tz('Bypass Adjustments','暂时停用调整') : tz('Restore Adjustments','恢复调整');
  const compareLabel = (on:boolean) => on ? tz('Hide Before / After  (Y)','隐藏原图／效果对比  (Y)') : tz('Before / After  (Y)','原图／效果对比  (Y)');
  const initial=sessionStore.getState();
  const bypass = await item(bypassLabel(currentGrade(initial).enabled),()=>setAdjustments(a=>({...a,enabled:!a.enabled})),'CmdOrCtrl+Shift+B');
  const comparison = await item(compareLabel(initial.comparing),toggleCompare);
  const view = await Submenu.new({
    text: tz('&View', '显示(&V)'),
    items: [
      ...zoomItems,
      await sep(),
      await item(
        tz('Toggle Side Panels', '显示/隐藏侧栏'),
        () => {
          const s = settingsStore.getState();
          toggleInspector(s.inspector);
        },
        'CmdOrCtrl+B',
      ),
      await item(tz('Toggle Filmstrip', '显示/隐藏胶片条'), () => settingsStore.getState().set('filmstripCollapsed', !settingsStore.getState().filmstripCollapsed), 'CmdOrCtrl+Shift+F'),
      await item(tz('Full Screen', '全屏'), () => void platform().toggleFullscreen(), 'F11'),
      await sep(),
      bypass, comparison,
      await sep(),
      await item(tz('Restart Render Service', '重启渲染服务'), () => void restartHost(), 'CmdOrCtrl+Alt+R'),
    ],
  });
  const frame = await Submenu.new({
    text: tz('F&rame', '照片(&R)'),
    items: [
      await item(tz('Previous  (←)', '上一张  (←)'), () => selectRelative(-1)),
      await item(tz('Next  (→)', '下一张  (→)'), () => selectRelative(1)),
      await sep(),
      await item(tz('Reset Film, Paper, Camera and Enlarger', '重置胶片、相纸、相机与放大机'), resetParams),
      await item(tz('Reset Adjustments', '重置调整'), resetAdjustments),
      await item(tz('Reveal Settings in File Manager', '在文件管理器中显示设置'), () => void revealSettings()),
    ],
  });
  const crop = await Submenu.new({
    text: tz('&Crop', '裁剪(&C)'),
    items: [
      await item(tz('Rotate Left', '向左旋转'), () => setGeometry((g) => turned(g, -1)), 'CmdOrCtrl+Alt+['),
      await item(tz('Rotate Right', '向右旋转'), () => setGeometry((g) => turned(g, 1)), 'CmdOrCtrl+Alt+]'),
      await item(tz('Flip Horizontally', '水平翻转'), () => setGeometry((g) => ({ ...g, flipH: !g.flipH }))),
      await item(tz('Flip Vertically', '垂直翻转'), () => setGeometry((g) => ({ ...g, flipV: !g.flipV }))),
      await sep(),
      await item(tz('Reset Crop', '重置裁剪'), resetCrop),
    ],
  });
  const tool = await Submenu.new({
    text: tz('&Tool', '工具(&T)'),
    items: [
      await item(tz('Select  (V)', '选择  (V)'), () => setTool('select')),
      await item(tz('Hand  (H)', '抓手  (H)'), () => setTool('hand')),
      await item(tz('Crop  (C)', '裁剪  (C)'), () => setTool('crop')),
    ],
  });
  const help = await Submenu.new({
    text: tz('&Help', '帮助(&H)'),
    items: [
      await item(tz('About FrameMatter', '关于 FrameMatter'), () => setPages({ aboutOpen: true })),
      await item(tz('Show Logs', '显示日志'), () => void platform().appPaths().then((p) => platform().reveal(p.logs))),
    ],
  });
  const menu = await Menu.new({ items: [file, edit, view, frame, crop, tool, help] });
  rootMenu = menu;
  groups = { f:file, e:edit, v:view, r:frame, c:crop, t:tool, h:help };
  stopMenuUpdates?.();
  let locked:boolean|undefined;
  let enabled=currentGrade(initial).enabled;
  let comparing=initial.comparing;
  const updateMenu = (s:ReturnType<typeof sessionStore.getState>)=>{
    const crop=s.tool==='crop';
    if(locked!==crop){
      locked=crop;
      for(const entry of zoomItems)void entry.setEnabled(!crop).catch(console.error);
    }
    const grade=currentGrade(s).enabled;
    if(enabled!==grade){
      enabled=grade;
      void bypass.setText(bypassLabel(enabled)+'\tCtrl+Shift+B').catch(console.error);
    }
    if(comparing!==s.comparing){
      comparing=s.comparing;
      void comparison.setText(compareLabel(comparing)).catch(console.error);
    }
  };
  stopMenuUpdates=sessionStore.subscribe(updateMenu);
  updateMenu(sessionStore.getState());
}
