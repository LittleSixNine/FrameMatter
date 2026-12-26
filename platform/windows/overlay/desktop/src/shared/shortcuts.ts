// IDs stay stable across keyboard layouts and preferences exports.
export const commands:Record<string,[string,string,string]>={
 newProject:['ctrl+n','New project','新建项目'],home:['ctrl+shift+p','All projects','返回项目列表'],
 add:['ctrl+o','Add photos','添加照片'],export:['ctrl+e','Export','导出'],
 zoomIn:['ctrl+=','Zoom in','放大'],zoomOut:['ctrl+-','Zoom out','缩小'],
 fit:[',','Zoom to fit','适合窗口'],actual:['.','Zoom to 100%','缩放到 100%'],
 inspector:['ctrl+b','Toggle inspector','显示／隐藏侧栏'],strip:['ctrl+shift+f','Toggle filmstrip','显示／隐藏胶片条'],
 bypass:['ctrl+shift+b','Bypass adjustments','暂时停用调整'],compare:['y','Before / after','原图与效果对比'],
 restart:['ctrl+alt+r','Restart render service','重新启动渲染引擎'],pair:['ctrl+j','New half frame','新建半格拼接'],
 left:['ctrl+alt+[','Rotate left','向左旋转'],right:['ctrl+alt+]','Rotate right','向右旋转'],
 select:['v','Select','选择'],hand:['h','Hand','抓手'],crop:['c','Crop','裁剪'],zoom:['z','Toggle zoom','切换缩放'],
};
const original=new Map(Object.entries(commands).map(([id,[key]])=>[key,id]));
const reserved=new Set(['ctrl+q','ctrl+c','ctrl+v','ctrl+x','ctrl+z','ctrl+y','ctrl+a','ctrl+w','ctrl+t','ctrl+f','ctrl+r',
 'ctrl+shift+z','ctrl+shift+c','ctrl+shift+v','ctrl+shift+s','ctrl+shift+o','ctrl+shift+i','ctrl+shift+j','ctrl+alt+delete','ctrl+0','ctrl+,','ctrl++']);
type Bindings=Record<string,string>;
export function normalizeKeys(input:unknown):Bindings{
 if(!input||typeof input!=='object'||Array.isArray(input))throw Error('Invalid shortcuts');
 const out:Bindings={},seen=new Set<string>(),used=new Set<string>();
 for(const [k,v] of Object.entries(input)){
  const id=/^[vhczy]$/.test(k)?original.get(k)!:k;
  const key=typeof v==='string'?v.toLowerCase():'';
  if(!Object.hasOwn(commands,id)||seen.has(id)||used.has(key)||reserved.has(key)||
     (original.has(key)&&original.get(key)!==id)||
     !/^(?:(?:ctrl\+(?:alt\+)?)?(?:shift\+)?[a-z]|(?:ctrl\+(?:alt\+)?)?[0-9]|(?:ctrl\+)?[,.\-=]|ctrl\+alt\+[[\]])$/.test(key))
   throw Error('Invalid or duplicate shortcut');
  seen.add(id);used.add(key);
  if(key!==commands[id]![0])out[id]=key;
 }
 return out;
}
export function binding(key:string,values:Bindings){
 return values[original.get(key)??'']??key;
}
export function labelFor(key:string,values:Bindings){
 return binding(key.replace('CmdOrCtrl','Ctrl').toLowerCase(),values)
  .toUpperCase().replace('CTRL+','Ctrl+').replace('ALT+','Alt+').replace('SHIFT+','Shift+');
}
export function resolveKey(key:string,values:Bindings){
 const c=key==='ctrl++'?'ctrl+=':key;
 const id=Object.keys(values).find(id=>values[id]===c);
 return id?commands[id]![0]:binding(c,values)===c?c:'';
}
