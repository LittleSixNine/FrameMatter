// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

import { t, tz } from '../i18n';
import { openDialog, openExport, openFilesDialog, restartHost, revealSettings } from './actions';
import {
  copySettings,
  currentGrade,
  importPair,
  createPair,
  sessionStore,
  toggleInspector,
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
import {labelFor} from '@shared/shortcuts';
import { settingsStore } from '../state/settings';
import { turned } from '@shared/geometry';
import { platform } from '../platform';

export const menuEvent = 'framematter-menu';
export function showMenu(key?: string) {
  window.dispatchEvent(new CustomEvent(menuEvent,{detail:key}));
}

export interface Command {
  label:string;
  action:()=>void;
  hint?:string;
  disabled?:boolean;
  checked?:boolean;
}
export type Group = {key:string; title:string; icon:string; items:(Command|null)[]};
export function editorMenu() {
  const s=sessionStore.getState(), prefs=settingsStore.getState();
  const item=(label:string,action:()=>void,key?:string,disabled=false,checked?:boolean):Command=>
    ({label,action,disabled,checked,hint:key?labelFor(key,prefs.keys):undefined});
  const fire=(event:string)=>()=>{window.dispatchEvent(new Event('framematter-'+event))};
  const empty=!s.selection;
  const pair=!!s.sidecar.params.pair;
  const lockZoom=empty||s.tool==='crop';
  const groups:Group[]=[
    {key:'f',title:tz('File','文件'),icon:'file',items:[
      item(tz('New project…','新建项目…'),fire('new'),'ctrl+n'),
      item(tz('All projects','返回项目列表'),fire('home'),'ctrl+shift+p'),
      item(tz('Manage current project…','管理当前项目…'),fire('manage'),undefined,!s.projectId),
      null,
      item(tz('Add photos…','添加照片…'),fire('import'),'ctrl+o'),
      item(tz('Open folder…','打开文件夹…'),()=>void openDialog()),
      item(tz('Open photographs…','打开照片…'),()=>void openFilesDialog(),'ctrl+shift+o'),
      null,item(tz('Export…','导出…'),openExport,'ctrl+e',empty)
    ]},
    {key:'e',title:tz('Edit','编辑'),icon:'edit',items:[
      item(tz('Undo','撤销'),undo,'ctrl+z',!s.undo.length),
      item(tz('Redo','重做'),redo,'ctrl+shift+z',!s.redo.length),
      null,item(tz('Copy settings','拷贝设置'),copySettings,'ctrl+shift+c',empty),
      item(tz('Paste settings','粘贴设置'),()=>void pasteSettings(),'ctrl+shift+v',empty||!s.clipboard),
      item(tz('Sync settings','同步设置'),()=>void syncSettings(),undefined,empty||s.picked.length<2),
      item(tz('Select all photos','选择全部照片'),selectAllFrames,'ctrl+a',!s.frames.length),
      null,item(t('actionSolve'),()=>void solveNow(),undefined,empty)
    ]},
    {key:'v',title:tz('View','显示'),icon:'view',items:[
      item(tz('Zoom in','放大'),()=>zoomStep(1,currentFitZoom),'ctrl+=',lockZoom),
      item(tz('Zoom out','缩小'),()=>zoomStep(-1,currentFitZoom),'ctrl+-',lockZoom),
      item(tz('Zoom to fit','适合窗口'),zoomToFit,',',lockZoom),
      item(tz('Zoom to 100%','缩放到 100%'),()=>zoomTo(1),'.',lockZoom),
      null,item(tz('Side panel','侧栏'),()=>toggleInspector(prefs.inspector),'ctrl+b',false,!prefs.rightCollapsed),
      item(tz('Filmstrip','胶片条'),()=>prefs.set('filmstripCollapsed',!prefs.filmstripCollapsed),'ctrl+shift+f',false,!prefs.filmstripCollapsed),
      item(tz('Full screen','全屏'),()=>void platform().toggleFullscreen(),'F11'),
      null,item(currentGrade(s).enabled?tz('Bypass adjustments','暂时停用调整'):tz('Restore adjustments','恢复调整'),
        ()=>setAdjustments(a=>({...a,enabled:!a.enabled})),'ctrl+shift+b',empty),
      item(tz('Before / after','原图与效果对比'),toggleCompare,'y',empty,s.comparing)
    ]},
    {key:'r',title:tz('Photos','照片'),icon:'photo',items:[
      item(tz('Previous','上一张'),()=>selectRelative(-1),'←',empty),
      item(tz('Next','下一张'),()=>selectRelative(1),'→',empty),
      null,item(tz('Import half frame…','导入半格文件…'),()=>void importPair()),
      item(tz('New half-frame pair','新建半格拼接'),()=>void createPair(),'ctrl+j',empty||pair),
      null,item(tz('Reset film, paper, camera and enlarger','重置胶片、相纸、相机与放大机'),resetParams,undefined,empty),
      item(tz('Reset adjustments','重置调整'),resetAdjustments,undefined,empty),
      item(tz('Reveal settings in Explorer','在文件管理器中显示设置'),()=>void revealSettings(),undefined,empty)
    ]},
    {key:'c',title:tz('Crop','裁剪'),icon:'crop',items:[
      item(tz('Rotate left','向左旋转'),()=>setGeometry(g=>turned(g,-1)),'ctrl+alt+[',empty),
      item(tz('Rotate right','向右旋转'),()=>setGeometry(g=>turned(g,1)),'ctrl+alt+]',empty),
      item(tz('Flip horizontally','水平翻转'),()=>setGeometry(g=>({...g,flipH:!g.flipH})),undefined,empty),
      item(tz('Flip vertically','垂直翻转'),()=>setGeometry(g=>({...g,flipV:!g.flipV})),undefined,empty),
      null,item(tz('Reset crop','重置裁剪'),resetCrop,undefined,empty)
    ]},
    {key:'t',title:tz('Tools','工具'),icon:'tools',items:[
      item(tz('Select','选择'),()=>setTool('select'),'v',false,s.tool==='select'),
      item(tz('Hand','抓手'),()=>setTool('hand'),'h',false,s.tool==='hand'),
      item(pair?tz('Half-frame pair','半格拼接'):tz('Crop','裁剪'),()=>setTool('crop'),'c',empty,pair?prefs.inspector==='crop'&&!prefs.rightCollapsed:s.tool==='crop'),
      null,item(tz('Restart render service','重启渲染服务'),()=>void restartHost(),'ctrl+alt+r')
    ]},
    {key:'h',title:tz('Help','帮助'),icon:'help',items:[
      item(tz('About FrameMatter','关于 FrameMatter'),()=>setPages({aboutOpen:true})),
      item(tz('Show logs','显示日志'),()=>void platform().appPaths().then(p=>platform().reveal(p.logs)))
    ]}
  ];
  return {groups,settings:item(tz('Settings…','设置…'),()=>setPages({settingsOpen:true}),'ctrl+,'),
    quit:item(tz('Quit','退出'),()=>void import('@tauri-apps/api/window').then(w=>w.getCurrentWindow().close()),'ctrl+q')};
}
