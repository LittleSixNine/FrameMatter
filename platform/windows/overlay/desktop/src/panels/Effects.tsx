import {trimOf} from '@shared/pairPrint';
import {Checkbox,PillMenu,ScrubSlider,Section,ToggleRow} from '../controls/controls';
import {tz} from '../i18n';
import {baseName,platform} from '../platform';
import {setParams,useSession,sessionStore,createPair,forgetPair,makeHole} from '../state/session';
import {placement,diffusionDefault,doubleDefault,wearDefault,wearFormats,type Hole,type Pair} from '@shared/effects';
import {sheets} from '@shared/paper';
import {isRawPath,WB_MODES,modeOf,withPreset,withTemperature,withTint} from '@shared/whiteBalance';

const seed=()=>1+Math.floor(Math.random()*2147483647);
const opts=(a:string[])=>a.map(value=>({value,label:value}));
function Photo({path,change}:{path:string,change:(v:string)=>void}){
  const frames=useSession(s=>s.frames);
  const selection=useSession(s=>s.selection);
  const paths=frames.filter(f=>f.path!==selection&&!f.path.endsWith('.spektrapair')).map(f=>f.path);
  if(path&&!paths.includes(path))paths.unshift(path);
  return <>
    <PillMenu value={path} label={tz('Photo','照片')} options={[{value:'',label:tz('None','无')},...paths.map(value=>({value,label:baseName(value)}))]} onChange={change}/>
    <button className="btn" onClick={async()=>{
      const file=(await platform().pickFiles(tz('Choose a photo','选择照片')))[0];
      if(file&&selection===sessionStore.getState().selection)change(file);
    }}>{tz('Browse…','浏览…')}</button>
  </>;
}
function Position({p,set}:{p:typeof placement,set:(v:Partial<typeof placement>)=>void}){
  return <>
    <button className="btn" onClick={()=>set({turns:(p.turns+1)%4})}>↻ 90°</button>
    <button className="btn" aria-pressed={p.flipped} onClick={()=>set({flipped:!p.flipped})}>{tz('Flip','水平翻转')}</button>
    <button className="btn" onClick={()=>set(placement)}>{tz('Reset','复位')}</button>
    <ScrubSlider label={tz('Scale','缩放')} value={p.scale} range={[1,4]} zero={1} onChange={scale=>set({scale})}/>
    <ScrubSlider label={tz('Horizontal','水平')} value={p.x} range={[-1,1]} onChange={x=>set({x})}/>
    <ScrubSlider label={tz('Vertical','垂直')} value={p.y} range={[-1,1]} onChange={y=>set({y})}/>
  </>;
}
export function Optics(){
  const {diffusion:d,doubleExposure:b,noFilm}=useSession(s=>s.sidecar.params);
  const diff=(v:Partial<typeof d>)=>setParams(p=>({...p,diffusion:{...p.diffusion,...v}}));
  const mix=(v:Partial<typeof b>)=>setParams(p=>({...p,doubleExposure:{...p.doubleExposure,...v}}));
  const reason=noFilm?tz('Select a film first','请先选择胶片'):undefined;
  return <>
    <Section id="diffusion" title={tz('Diffusion','柔光镜')} unsupported={reason} onReset={()=>diff(diffusionDefault)}
      trailing={<Checkbox disabled={noFilm} on={d.active} onChange={active=>diff({active})}/>}>
      <PillMenu label={tz('Filter','镜片')} value={d.family} options={[{value:'black_pro_mist',label:tz('Black Pro-Mist','黑柔')},{value:'pro_mist',label:tz('Pro-Mist','白柔')}]} onChange={family=>diff({active:true,family})}/>
      <ScrubSlider testId="mist" label={tz('Strength','强度')} value={d.strength} range={[0,1]} zero={.5} onChange={strength=>diff({active:true,strength})}/>
      <ScrubSlider label={tz('Radius','范围')} value={d.spatialScale} range={[.25,4]} zero={1} onChange={spatialScale=>diff({active:true,spatialScale})}/>
    </Section>
    <Section id="double" title={tz('Double exposure','双重曝光')} unsupported={reason} onReset={()=>mix(doubleDefault)}
      trailing={<Checkbox disabled={noFilm||!b.path} on={b.active} onChange={active=>mix({active})}/>}>
      <Photo path={b.path} change={path=>mix({...placement,path,active:!!path})}/>
      {b.path&&<>
        <button className="btn" onClick={()=>mix(doubleDefault)}>{tz('Remove','移除')}</button>
        <ScrubSlider testId="balance" label={tz('Second exposure','第二张占比')} range={[.1,.9]} zero={.5} value={b.balance} onChange={balance=>mix({balance})}/>
        <Position p={b} set={mix}/>
      </>}
    </Section>
  </>;
}
export function PaperBorder(){
  const id=useSession(s=>s.sidecar.params.paperBorder);
  const choose=(paperBorder:string)=>setParams(p=>({...p,paperBorder}));
  return <Section id="border" title={tz('Paper border','相纸边框')} onReset={()=>choose('')}
    trailing={<Checkbox on={!!id} onChange={v=>choose(v?'ins-w':'')}/>}>
    <PillMenu testId="border" label={tz('Paper','相纸')} value={id} onChange={choose} options={[{value:'',label:tz('None','无')},...Object.keys(sheets).map(value=>({value,label:value.toUpperCase().replace('-',' ')}))]}/>
  </Section>;
}
export function Wear(){
  const {scratches:w,filmEdge:fe,pair,noFilm}=useSession(s=>s.sidecar.params);
  const set=(v:Partial<typeof w>)=>setParams(p=>({...p,scratches:{...p.scratches,...v}}));
  const ready=!noFilm&&fe.active&&(pair||wearFormats.includes(fe.format));
  const slider=(k:keyof typeof w,en:string,zh:string)=><ScrubSlider label={tz(en,zh)} value={Number(w[k])} range={[0,k==='dustAmount'?4:1]} zero={Number(wearDefault[k])} onChange={v=>set({[k]:v})}/>;
  return <Section id="wear" title={tz('Scratches & dust','划痕与灰尘')} onReset={()=>set(wearDefault)}
    trailing={<Checkbox disabled={!ready} on={w.active} onChange={active=>set({active})}/>}>
    {!ready?<button className="btn" disabled={noFilm} onClick={()=>setParams(p=>({...p,filmEdge:{...fe,format:pair?'135_half':'135',active:true},scratches:{...w,active:true}}))}>{tz('Enable 135 film edge','启用 135 片边及划痕')}</button>:<>
      <ToggleRow testId="wear" label={tz('Wear','划痕与灰尘')} on={w.active} onChange={active=>set({active})}/>
      {slider('longLines','Long scratches','长划痕')}{slider('strength','Strength','划痕强度')}{slider('edgeMarks','Edge marks','边缘磨痕')}
      {slider('dustAmount','Dust','灰尘数量')}{slider('dustSize','Size','大小')}{slider('dustStrength','Opacity','灰尘强度')}{slider('dustFiberRatio','Fibres','纤维比例')}
      <ToggleRow label={tz('Full frame','覆盖全画面')} on={w.dustFullFrame} onChange={dustFullFrame=>set({dustFullFrame})}/>
      <button className="btn" onClick={()=>set({seed:seed()})}>{tz('Shuffle','换一组')}</button>
      <ToggleRow label={tz('Sprocket leaks','齿孔漏光')} on={w.leakEnabled} onChange={leakEnabled=>set({leakEnabled})}/>
      {w.leakEnabled&&<>
        <PillMenu label={tz('Style','样式')} value={w.leakStyle} options={opts(['rim','halo','shadow','band','streak','burn'])} onChange={leakStyle=>set({leakStyle})}/>
        {slider('leakStrength','Intensity','漏光强度')}{slider('leakSpread','Spread','扩散')}{slider('leakSoftness','Softness','柔和度')}{slider('leakCoverage','Coverage','覆盖')}
        <button className="btn" onClick={()=>set({leakSeed:seed()})}>{tz('Shuffle leaks','更换漏光')}</button>
      </>}
    </>}
  </Section>;
}
export function Layer(){
  const pair=useSession(s=>s.sidecar.params.pair),key=useSession(s=>s.hole);
  if(!pair)return null;
  return <PillMenu label={tz('Edit','编辑')} value={key??'film'} options={[
    {value:'film',label:tz('Whole strip','整卷')},
    {value:'left',label:pair.turned?tz('Top','上格'):tz('Left','左格')},
    {value:'right',label:pair.turned?tz('Bottom','下格'):tz('Right','右格')}
  ]} onChange={v=>sessionStore.setState({hole:v==='left'||v==='right'?v:undefined})}/>;
}
import {useState} from 'react';
import {importPair,exportPair} from '../state/session';
export function HalfFrame(){
  const [macFolder,setMacFolder]=useState('');
  const {pair,filmEdge}=useSession(s=>s.sidecar.params);
  const selected=useSession(s=>s.hole);
  const selection=useSession(s=>s.selection);
  const key=selected??'right',h=pair?.[key];
  const set=(v:Partial<Pair>)=>setParams(p=>p.pair?{...p,pair:{...p.pair,...v}}:p);
  const update=(v:Partial<Hole>)=>h&&set({[key]:{...h,...v}});
  return <Section id="half" title={tz('Half frame','半格')}>
    {platform().kind==='tauri'&&<button className="btn" onClick={()=>void importPair()}>{tz('Import .spektrapair','导入半格文件')}</button>}
    {!pair?<button className="btn" disabled={!selection} onClick={()=>void createPair()}>{tz('Create half frame','新建半格')}</button>:<>
      <button className="btn" onClick={()=>set({left:pair.right,right:pair.left})}>⇄ {tz('Swap','换位')}</button>
      <button className="btn" onClick={()=>set({turned:!pair.turned})}>{pair.turned?tz('Side by side','左右排列'):tz('Stack','上下排列')}</button>
      <ToggleRow label={tz('Film strip','连片')} on={filmEdge.active} onChange={active=>setParams(p=>({...p,filmEdge:{...p.filmEdge,active,format:'135_half',pair:true}}))}/>
      <ScrubSlider disabled={filmEdge.active} label={tz('Gap (mm)','间距 (mm)')} range={[.5,2]} value={filmEdge.active?1:pair.spacing} zero={1} onChange={spacing=>set({spacing})}/>
      <PillMenu label={tz('Edit','编辑')} testId="slot" value={key} options={[{value:'left',label:pair.turned?tz('Top','上格'):tz('Left','左格')},{value:'right',label:pair.turned?tz('Bottom','下格'):tz('Right','右格')}]} onChange={hole=>sessionStore.setState({hole})}/>
      <Photo path={h?.path??''} change={async path=>{
        if(!path&&!(key==='left'?pair.right:pair.left))return;
        const replacement=path?await makeHole(path):null;
        if(selection===sessionStore.getState().selection)set({[key]:replacement});
      }}/>
      {h&&<>
        <ToggleRow label={tz('Print also affects film','放大机同步到片边')} on={h.printFilm!==false} onChange={printFilm=>update({printFilm})}/>
        <ToggleRow label={tz('Exposure also affects film','曝光同步到整卷')} on={!!h.exposureFilm} onChange={exposureFilm=>update({exposureFilm})}/>
        {(h.grade||h.trim)&&<button className="btn" onClick={()=>update({grade:undefined,trim:undefined})}>{tz('Use strip print and grade','恢复整卷放大与调色')}</button>}
        <Position p={h} set={update}/>
        <ToggleRow label={tz('Meter','自动测光')} on={h.auto} onChange={auto=>update({auto})}/>
        {h.auto&&<PillMenu value={h.meter} options={opts(['adaptive','balanced','center','protect_highlights','protect_shadows'])} onChange={meter=>update({meter})}/>}
        <ScrubSlider label={tz('Exposure','曝光补偿')} range={[-5,5]} value={h.ev} onChange={ev=>{
          if(!h.exposureFilm){update({ev});return}
          setParams(p=>{
            const keep=(slot:Hole|null)=>slot&&({...slot,trim:slot.trim??trimOf(p)});
            return {...p,printBrightnessStops:Math.max(-3,Math.min(3,p.printBrightnessStops+ev-h.ev)),
              pair:{...pair,left:keep(pair.left),right:keep(pair.right),[key]:keep({...h,ev})}};
          });
        }}/>
        {isRawPath(h.path)&&<>
          <PillMenu label={tz('White balance','白平衡')} value={modeOf(h.decode)} options={WB_MODES.map(value=>({value,label:value}))} onChange={v=>update({decode:withPreset(h.decode,null,v)})}/>
          <ScrubSlider label={tz('Temperature','色温')} range={[2000,50000]} zero={5500} value={h.decode.temperature} onChange={v=>update({decode:withTemperature(h.decode,null,v)})}/>
          <ScrubSlider label={tz('Tint','色调')} range={[-150,150]} value={h.decode.tint} onChange={v=>update({decode:withTint(h.decode,null,v)})}/>
        </>}
      </>}
      {platform().kind==='tauri'&&<>
        <label className="row"><span>Mac {tz('folder','原图目录')}</span><input className="unit-field" style={{flex:1,minWidth:0}} placeholder="/Users/…" value={macFolder} onChange={e=>setMacFolder(e.target.value)}/></label>
        <button className="btn" onClick={()=>void exportPair(macFolder)}>{tz('Export .spektrapair','导出半格文件')}</button>
        <p className="caption">{tz('References originals. Set the destination Mac folder for Mac use.','文件不含原图。传到 Mac 前填写原图在 Mac 上的目录。')}</p>
      </>}
      <button className="btn" onClick={()=>{if(confirm(tz('Remove pair and keep both originals?','移除半格并保留两张原图？')))void forgetPair()}}>{tz('Remove pair','移除半格')}</button>
    </>}
  </Section>;
}
