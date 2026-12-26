// The same application serves one CLI call or a serial MCP stdio session.
// The native preference is re-read before each operation, including long-lived servers.
import {invoke} from '@tauri-apps/api/core';
import * as S from './state/session';
import {platform,joinPath,dirName,baseName} from './platform';
import {decodeSidecar,encodeSidecar,newSidecar} from './shared/sidecar';
import {host} from './host/client';
import {decodeRecipes,DEFAULT_RECIPES} from './export/recipes';
import {printGeometry} from './shared/effects';
import {exportFrame} from './export/exporter';

type Options={path?:string;patch?:Record<string,unknown>;highlight?:number;shadow?:number;output?:string;long_edge?:number;recipe?:string;to?:string;preview?:boolean};
type Request={id?:string|number;method:string;params?:{name?:string;arguments?:Options;protocolVersion?:string}};
const tools=[
 ['schema','get_schema','Inspect editable fields and wire ranges',''],
 ['stocks','list_stocks','List available films and papers',''],
 ['recipes','list_recipes','List export recipes',''],
 ['info','describe_image','Read the image dimensions and EXIF','path'],
 ['get','get_edit','Read the saved edit document','path'],
 ['edit','edit_image','Merge an edit into the sidecar','path patch preview?'],
 ['reset','reset_edit','Reset the image settings','path preview?'],
 ['process','process_image','Develop a photograph','path preview?'],
 ['latitude','measure_latitude','Measure film and paper latitude','path'],
 ['place','place_scene','Fit the highlight and shadow pullbacks','path highlight shadow preview?'],
 ['preview','preview_image','Render a small sRGB JPEG','path long_edge? output?'],
 ['export','export_image','Export a print without overwriting originals','path recipe? to?']
] as const;
const list=tools.map(([,name,description,args])=>{
 const fields=args?args.split(' '):[];
 return {name,description,inputSchema:{type:'object',additionalProperties:false,required:fields.filter(x=>!x.endsWith('?')),
   properties:Object.fromEntries(fields.map(x=>{
    const k=x.replace('?','');
    return [k,k==='patch'?{type:'object'}:k==='preview'?{type:'boolean'}:k==='long_edge'?{type:'integer',minimum:64,maximum:4096}:['highlight','shadow'].includes(k)?{type:'number',minimum:0,maximum:6}:{type:'string'}];
   }))}};
});
import {authorize,type Rights} from './shared/access';
const settings=()=>invoke<Rights&{exe:string}>('agent_settings');
const state=S.sessionStore.getState;
const delay=()=>new Promise<void>(r=>setTimeout(r,80));
let started=false;
async function ready(test:()=>boolean){
 if(!started){started=true;await S.boot(false)}
 const until=Date.now()+120000;
 while(!test()){if(Date.now()>until||state().sourceError)throw Error(state().lastError||'Frame not ready');await delay()}
}
function merge(base:unknown,patch:unknown,depth=0):unknown{
 if(depth>24)throw Error('Patch too deep');
 if(!patch||typeof patch!=='object'||Array.isArray(patch))return patch;
 const out:Record<string,unknown>={...(base as Record<string,unknown>)};
 for(const [key,value] of Object.entries(patch)){
   if(['__proto__','prototype','constructor'].includes(key))throw Error('Invalid field');
   if(value===null)delete out[key];else out[key]=merge(out[key],value,depth+1);
 }
 return out;
}
async function execute(name:string,a:Options){
 const check=async()=>authorize(await settings(),name,!!a.preview);
 await check();
 if(!tools.some(t=>t[1]===name))throw Error('Unknown tool');
 await ready(()=>!!state().hello&&state().catalog.stocks.length>0);
 if(name==='list_stocks')return state().catalog.stocks;
 if(name==='get_schema')return {defaults:encodeSidecar(newSidecar()),engine:await host().paramsSchema()};
 const p=platform();
 if(name==='list_recipes')return decodeRecipes(await p.storeRead('Export','recipes.json')).map(r=>r.name);
 const path=a.path;
 if(typeof path!=='string'||!/^[A-Za-z]:[\\/]/.test(path)||!(await p.expandPaths([path])).some(f=>f.path.toLowerCase()===path.toLowerCase().replaceAll('/','\\')))throw Error('Use an absolute local photograph path');
 if(name==='describe_image')return host().probe(path);
 const wantsPreview=name==='preview_image'||!!a.preview;
 let previewDirectory:string|undefined;
 if(wantsPreview){
   const edge=a.long_edge??1024;
   if(!Number.isInteger(edge)||edge<64||edge>4096)throw Error('Invalid preview size');
   if(a.output&&!/\.jpg$/i.test(a.output))throw Error('Preview output must be .jpg');
   previewDirectory=a.output?dirName(a.output):joinPath((await p.appPaths()).appData,'Previews');
   if(!/^[A-Za-z]:[\\/]/.test(previewDirectory)||previewDirectory.split(/[\\/]/).includes('..'))throw Error('Use an absolute output directory');
   await check();
   // Only the application's own preview folder is created automatically.
   if(!a.output)await p.ensureDir(previewDirectory);
   else if(!await p.pathExists(previewDirectory))throw Error('Output folder is offline / 导出文件夹不可用');
 }
 const raw=await p.sidecarLoad(path);
 const current=raw?decodeSidecar(raw):newSidecar();
 if(name==='get_edit')return encodeSidecar(current);
 if(name==='edit_image'||name==='reset_edit'){
   if(name==='edit_image'&&(!a.patch||typeof a.patch!=='object'||Array.isArray(a.patch)||Object.keys(a.patch).some(k=>!['params','decode','geometry','adjustments','paperBorder'].includes(k))))throw Error('Invalid patch');
   const next=name==='reset_edit'?newSidecar():decodeSidecar(merge(encodeSidecar(current),a.patch));
   next.state='stale';
   if(next.params.pair)throw Error('Use the editor for half-frame projects');
   await check();await p.sidecarSave(path,encodeSidecar(next));
   if(!a.preview)return encodeSidecar(next);
 }
 await S.openPaths([path]);
 await ready(()=>!!state().engineSession&&S.sourceReady()&&!state().developing&&!!state().nativeSize);
 if(state().selection?.toLowerCase()!==path.replaceAll('/','\\').toLowerCase())throw Error('Selection changed');
 if(name==='measure_latitude')return host().sceneLatitude(state().engineSession!,{});
 if(name==='place_scene'){
   for(const n of [a.highlight,a.shadow])if(typeof n!=='number'||!Number.isFinite(n)||n<0||n>6)throw Error('Use 0 to 6 stops');
   await check();
   S.setParams(v=>({...v,sceneLatitude:{...v.sceneLatitude,highlightPullBack:a.highlight!,shadowPullBack:a.shadow!}}));
   await ready(()=>S.sourceReady());
 }
 if(name==='place_scene'||name==='process_image'){await check();await p.sidecarSave(path,encodeSidecar(state().sidecar))}
 const s=state();
 if(name!=='export_image'&&name!=='preview_image'&&!a.preview)return encodeSidecar(s.sidecar);
 const preview=name!=='export_image';
 const recipes=decodeRecipes(await p.storeRead('Export','recipes.json'));
 let recipe=preview?DEFAULT_RECIPES.find(r=>r.format==='jpeg'):a.recipe?recipes.find(r=>r.name===a.recipe):recipes[0];
 if(!recipe)throw Error('Recipe unavailable');
 const edge=a.long_edge??1024;
 const directory=preview?previewDirectory:a.to;
 if(directory&&!/^[A-Za-z]:[\\/]/.test(directory))throw Error('Use an absolute output directory');
 if(directory)recipe={...recipe,folder:{kind:'fixed',path:directory},subfolder:''};
 if(preview)recipe={...recipe,longEdge:edge,colorSpace:'sRGB',quality:90,naming:{...recipe.naming,order:['originalName'],tokens:['originalName']}};
 await check();
 const result=await exportFrame({...recipe,existing:'addSuffix'},{path,session:s.engineSession!,native:s.nativeSize!,params:s.sidecar.params,geometry:printGeometry(s.sidecar),requestedName:preview&&a.output?baseName(a.output).slice(0,-4):undefined,adjustments:s.sidecar.adjustments,dateTaken:s.metadata?.datetime_original},s.catalog,s.hello?.methods);
 if(result.kind!=='written')throw Error(result.kind==='failed'?result.message:'Skipped');
 return {files:[result.path],width:result.width,height:result.height};
}
async function rpc(request:Request){
 const {id,method,params}=request;
 if(id==null)return;
 const envelope={jsonrpc:'2.0',id};
 try{
   let result:unknown;
   if(method==='initialize')result={protocolVersion:params?.protocolVersion??'2024-11-05',capabilities:{tools:{}},serverInfo:{name:'FrameMatter',version:'0.2.0'}};
   else if(method==='ping')result={};
   else if(method==='tools/list')result={tools:list};
   else if(method==='tools/call'){
     try{const data=await execute(params?.name??'',params?.arguments??{});result={content:[{type:'text',text:JSON.stringify(data)}]}}
     catch(e){result={isError:true,content:[{type:'text',text:String(e)}]}}
   }else return {...envelope,error:{code:-32601,message:'Unknown method'}};
   return {...envelope,result};
 }catch(e){return {...envelope,error:{code:-32603,message:String(e)}}}
}
async function cli(argv:string[]){
 const [command,path,...flags]=argv;
 if(!command||['--help','help','-h'].includes(command))return {usage:'FrameMatter.exe cli <command> [file] [--patch JSON] [--recipe NAME] [--to DIR] | FrameMatter.exe mcp',commands:['status',...tools.map(t=>t[0])]};
 if(command==='status')return settings();
 const name=tools.find(t=>t[0]===command)?.[1];
 if(!name)throw Error('Unknown command');
 const args:Options={path};
 for(let i=0;i<flags.length;i+=2){
   const v=flags[i+1];if(v==null)throw Error('Missing option value');
   switch(flags[i]){
     case '--patch':args.patch=JSON.parse(v);break;
     case '--recipe':args.recipe=v;break;
     case '--to':args.to=v;break;
     case '--long-edge':args.long_edge=Number(v);break;
     case '-o':case '--output':args.output=v;break;
     case '--highlight':args.highlight=Number(v);break;
     case '--shadow':args.shadow=Number(v);break;
     case '--preview':args.preview=true;args.output=v;break;
     default:throw Error('Unsupported option');
   }
 }
 return execute(name,args);
}
export async function runAgent(){
 try{
  while(true){
   const msg=await invoke<{argv?:string[];line?:string}|null>('agent_read');
   if(!msg){await invoke('agent_reply',{exit:0});break}
   if(msg.argv){const data=await cli(msg.argv);await invoke('agent_reply',{reply:data,exit:0});break}
   let reply;
   try{reply=await rpc(JSON.parse(msg.line!))}catch{reply={jsonrpc:'2.0',id:null,error:{code:-32700,message:'Invalid JSON'}}}
   if(reply)await invoke('agent_reply',{reply})
  }
 }catch(e){await invoke('agent_reply',{reply:{error:String(e)},exit:1})}
}
