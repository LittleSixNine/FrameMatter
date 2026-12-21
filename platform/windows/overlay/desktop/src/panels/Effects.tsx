import {switchLeak} from '@shared/effects';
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
function PairPicker({pair,path,paths,change}:{pair:Pair;path:string;paths:string[];change:(v:string)=>void}){
  const [query,filter]=useState('');
  const saved=useSession(s=>s.savedGeometry);
  useThumbUpdates();
  const visible=paths.filter(p=>baseName(p).toLocaleLowerCase().includes(query.trim().toLocaleLowerCase()));
  const label=tz('Filter by name','按文件名筛选');
  return <div className="pair-picker">
    <input type="search" value={query} placeholder={label} aria-label={label} onChange={e=>filter(e.target.value)}
      onKeyDown={e=>{if(e.key==='Escape'&&query){e.preventDefault();e.stopPropagation();filter('')}}}/>
    <div className="pair-photos">
      {visible.map(p=><button key={p} title={p} type="button" aria-pressed={p===path}
        data-used={p===pair.left?.path||p===pair.right?.path} onClick={()=>change(p)}>
        <Thumb path={p} geometry={saved[p]??GEOMETRY_DEFAULT} height={64}/>
        <span>{baseName(p)}</span>
      </button>)}
      {!visible.length&&<span className="caption">{tz('No matching photos','没有匹配的照片')}</span>}
    </div>
    {path&&pair.left&&pair.right&&<button className="btn" onClick={()=>change('')}>{tz('Clear frame','清空这一格')}</button>}
  </div>;
}
function Photo({path,change,pair}:{path:string;change:(v:string)=>void;pair?:Pair}){
  const frames=useSession(s=>s.frames);
  const selection=useSession(s=>s.selection);
  const paths=frames.filter(f=>f.path!==selection&&!f.path.endsWith('.spektrapair')).map(f=>f.path);
  if(path&&!paths.includes(path))paths.unshift(path);
  return <>
    {pair?<PairPicker pair={pair} paths={paths} path={path} change={change}/>:
      <PillMenu value={path} label={tz('Photo','照片')} options={[{value:'',label:tz('None','无')},...paths.map(value=>({value,label:baseName(value)}))]} onChange={change}/>}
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
    <ScrubSlider snap={0.05} label={tz('Scale','缩放')} value={p.scale} range={[1,4]} zero={1} onChange={scale=>set({scale})}/>
    <ScrubSlider snap={0.05} label={tz('Horizontal','水平')} value={p.x} range={[-1,1]} onChange={x=>set({x})}/>
    <ScrubSlider snap={0.05} label={tz('Vertical','垂直')} value={p.y} range={[-1,1]} onChange={y=>set({y})}/>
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
      <ScrubSlider snap={0.01} testId="mist" label={tz('Strength','强度')} value={d.strength} range={[0,1]} zero={.5} onChange={strength=>diff({active:true,strength})}/>
      <ScrubSlider snap={0.05} label={tz('Radius','范围')} value={d.spatialScale} range={[.25,4]} zero={1} onChange={spatialScale=>diff({active:true,spatialScale})}/>
    </Section>
    <Section id="double" title={tz('Double exposure','双重曝光')} unsupported={reason} onReset={()=>mix(doubleDefault)}
      trailing={<Checkbox disabled={noFilm||!b.path} on={b.active} onChange={active=>mix({active})}/>}>
      <Photo path={b.path} change={path=>mix({...placement,path,active:!!path})}/>
      {b.path&&<>
        <button className="btn" onClick={()=>mix(doubleDefault)}>{tz('Remove','移除')}</button>
        <ScrubSlider snap={0.01} testId="balance" label={tz('Second exposure','第二张占比')} range={[.1,.9]} zero={.5} value={b.balance} onChange={balance=>mix({balance})}/>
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
  const slider=(k:keyof typeof w,en:string,zh:string)=><ScrubSlider snap={0.01} label={tz(en,zh)} value={Number(w[k])} range={[0,k==='dustAmount'?4:1]} zero={Number(wearDefault[k])} onChange={v=>set({[k]:v})}/>;
  return <Section id="wear" title={tz('Scratches & dust','划痕与灰尘')} onReset={()=>set(wearDefault)}
    trailing={<Checkbox disabled={!ready} on={w.active} onChange={active=>set({active})}/>}>
    {!ready?<button className="btn" disabled={noFilm} onClick={()=>setParams(p=>({...p,filmEdge:{...fe,format:pair?'135_half':'135',active:true},scratches:{...w,active:true}}))}>{tz('Enable 135 film edge','启用 135 片边及划痕')}</button>:<>
      <ToggleRow testId="wear" label={tz('Wear','划痕与灰尘')} on={w.active} onChange={active=>set({active})}/>
      {slider('longLines','Long scratches','长划痕')}{slider('strength','Strength','划痕强度')}{slider('edgeMarks','Edge marks','边缘磨痕')}
      {slider('dustAmount','Dust','灰尘数量')}{slider('dustSize','Size','大小')}{slider('dustStrength','Opacity','灰尘强度')}{slider('dustFiberRatio','Fibres','纤维比例')}
      <ToggleRow label={tz('Full frame','覆盖全画面')} on={w.dustFullFrame} onChange={dustFullFrame=>set({dustFullFrame})}/>
      <button className="btn" onClick={()=>set({seed:seed()})}>{tz('Shuffle','换一组')}</button>

    </>}
    <Aging/>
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
import {Thumb,useThumbUpdates} from '../windows/Filmstrip';
import {GEOMETRY_DEFAULT} from '@shared/geometry';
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
      <ScrubSlider snap={0.1} disabled={filmEdge.active} label={tz('Gap (mm)','间距 (mm)')} range={[.5,2]} value={filmEdge.active?1:pair.spacing} zero={1} onChange={spacing=>set({spacing})}/>
      <PillMenu label={tz('Edit','编辑')} testId="slot" value={key} options={[{value:'left',label:pair.turned?tz('Top','上格'):tz('Left','左格')},{value:'right',label:pair.turned?tz('Bottom','下格'):tz('Right','右格')}]} onChange={hole=>sessionStore.setState({hole})}/>
      <Photo key={selection} pair={pair} path={h?.path??''} change={async path=>{
        if(!path&&!(key==='left'?pair.right:pair.left))return;
        const replacement=path?await makeHole(path):null;
        const active=sessionStore.getState();
        if(active.selection===selection&&active.sidecar.params.pair===pair)set({[key]:replacement});
      }}/>
      {h&&<>
        <ToggleRow label={tz('Print also affects film','放大机同步到片边')} on={h.printFilm!==false} onChange={printFilm=>update({printFilm})}/>
        <ToggleRow label={tz('Exposure also affects film','曝光同步到整卷')} on={!!h.exposureFilm} onChange={exposureFilm=>update({exposureFilm})}/>
        {(h.grade||h.trim)&&<button className="btn" onClick={()=>update({grade:undefined,trim:undefined})}>{tz('Use strip print and grade','恢复整卷放大与调色')}</button>}
        <Position p={h} set={update}/>
        <ToggleRow label={tz('Meter','自动测光')} on={h.auto} onChange={auto=>update({auto})}/>
        {h.auto&&<PillMenu value={h.meter} options={opts(['adaptive','balanced','center','protect_highlights','protect_shadows'])} onChange={meter=>update({meter})}/>}
        <ScrubSlider snap={0.3333333333333333} label={tz('Exposure','曝光补偿')} range={[-5,5]} value={h.ev} onChange={ev=>{
          if(!h.exposureFilm){update({ev});return}
          setParams(p=>{
            const keep=(slot:Hole|null)=>slot&&({...slot,trim:slot.trim??trimOf(p)});
            return {...p,printBrightnessStops:Math.max(-3,Math.min(3,p.printBrightnessStops+ev-h.ev)),
              pair:{...pair,left:keep(pair.left),right:keep(pair.right),[key]:keep({...h,ev})}};
          });
        }}/>
        {isRawPath(h.path)&&<>
          <PillMenu label={tz('White balance','白平衡')} value={modeOf(h.decode)} options={WB_MODES.map(value=>({value,label:value}))} onChange={v=>update({decode:withPreset(h.decode,null,v)})}/>
          <ScrubSlider snap={100} label={tz('Temperature','色温')} range={[2000,50000]} zero={5500} value={h.decode.temperature} onChange={v=>update({decode:withTemperature(h.decode,null,v)})}/>
          <ScrubSlider snap={5} label={tz('Tint','色调')} range={[-150,150]} value={h.decode.tint} onChange={v=>update({decode:withTint(h.decode,null,v)})}/>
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

const leakGroups=[
  ['Fine edges','细边漏光',[11,12,13,14,15,16,17,18,20,21,31]],
  ['Wide edges','宽边漏光',[1,2,3,4,5,23,24,25,29,32,34,38]],
  ['Coloured mist','彩色光雾',[9,10,19,33,39,40,41]],
  ['White edges','白色边缘',[8,22,26,28,30]],
  ['Light streaks','线状光带',[7,27,35,36,37]],
  ['Local glow','局部光斑',[6]]
] as const;
const leakNames=[["Amber haze edge", "琥珀雾边"], ["Red-orange gradient", "橙红渐变"], ["Pale gold gradient", "浅金渐边"], ["Layered red-orange edge", "橙红叠层"], ["Golden wash", "金黄漫边"], ["Blue-white flare", "蓝白光斑"], ["Soft orange streak", "橙色柔光带"], ["Diffuse white glow", "白色漫光"], ["Turquoise haze", "青绿光雾"], ["Indigo haze", "蓝紫光雾"], ["Fiery orange fine edge", "火橙细边"], ["Soft red-orange edge", "橙红柔边"], ["Rose-red fine edge", "玫红细边"], ["Bright orange edge", "橙色亮边"], ["Violet-red frayed edge", "紫红毛边"], ["Pale orange fade", "浅橙渐边"], ["Golden fine edge", "金黄细边"], ["Sharp red-orange edge", "橙红硬边"], ["Cyan and gold haze", "青金光雾"], ["Violet-gold fine edge", "紫金细边"], ["Soft orange-white edge", "橙白柔边"], ["Clean white edge", "平直白边"], ["Rust-orange glow", "锈橙漫边"], ["Gold-violet transition", "金紫过渡"], ["Honey-gold glow", "蜜金光晕"], ["Wispy white edge", "丝状白边"], ["Icy white filament", "冷白细线"], ["Wavy white edge", "波浪白边"], ["Lemon-yellow glow", "柠黄亮边"], ["Feathered white edge", "羽状白边"], ["Vermilion fine edge", "朱红细边"], ["Soft yellow wash", "柔黄漫边"], ["Mottled green haze", "斑驳绿雾"], ["Lavender curved edge", "淡紫弧边"], ["Orange-cyan twin streaks", "橙青双光带"], ["Fiery orange streak", "火橙光带"], ["Cyan filament", "青色细线"], ["Pink wash edge", "粉红宽边"], ["Diffuse red haze", "红色弥散光雾"], ["Coral glow", "珊瑚红光晕"], ["Rose and violet haze", "玫红紫雾"]] as const;
export function Leaks(){
  const p=useSession(s=>s.sidecar.params);
  const w=p.scratches, a=p.wide;
  const set=(v:Partial<typeof w>)=>setParams(q=>({...q,scratches:{...q.scratches,...v}}));
  const wide=(v:Partial<typeof a>)=>setParams(q=>({...q,wide:{...q.wide,...v}}));
  const slider=(k:keyof typeof w,en:string,zh:string)=><ScrubSlider snap={0.01} label={tz(en,zh)} value={Number(w[k])} range={[0,1]} onChange={n=>set({[k]:n})}/>;
  const ready=p.filmEdge.active&&!p.noFilm&&(p.pair||wearFormats.includes(p.filmEdge.format));
  const anchored=p.leakIndex>=38;
  function shuffle(){
    const choices=leakGroups.find(([, ,ids])=>ids.some(n=>n===p.leakIndex))?.[2].filter(n=>n!==p.leakIndex)??[];
    const leakIndex=choices[Math.floor(Math.random()*choices.length)]??p.leakIndex;
    const transform=leakIndex>=38?{flip:(a.flip+1+seed()%3)%4}:{direction:(a.direction+1+seed()%3)%4};
    setParams(q=>({...q,leakIndex,wide:{...q.wide,...transform,seed:seed()}}));
  }
  const amount=(leakAmount:number)=>setParams(q=>({...q,leakAmount,leaksEnabled:true,wideEnabled:true}));
  return <Section trailing={<Checkbox on={p.leaksEnabled} onChange={leaksEnabled=>setParams(q=>({...q,leaksEnabled}))}/>} id="textures" title={tz('Light leaks','漏光')} onReset={()=>setParams(q=>({...q,leakIndex:1,leakAmount:0,wide:{scale:1.2,depth:.28,softness:0,direction:0,flip:0,seed:1},scratches:{...q.scratches,leakEnabled:false}}))}>
    <fieldset disabled={!p.leaksEnabled} style={{border:0,padding:0,margin:0,minWidth:0}} inert={!p.leaksEnabled}>
    {ready?<>
      <ToggleRow label={tz('Sprocket leaks','齿孔漏光')} disabled={!p.leaksEnabled} on={w.leakEnabled} onChange={leakEnabled=>set({leakEnabled})}/>
      {w.leakEnabled&&<>
        <PillMenu label={tz('Style','样式')} value={w.leakStyle} options={opts(['rim','halo'])} onChange={leakStyle=>set(switchLeak(w,leakStyle))}/>
        {slider('leakStrength','Intensity','漏光强度')}{slider('leakSpread','Spread','扩散')}{w.leakStyle==='rim'&&<>{slider('leakSoftness','Softness','柔和度')}{slider('leakCoverage','Coverage','覆盖')}</>}
        <button className="btn" onClick={()=>set({leakSeed:seed()})}>{tz('Shuffle leaks','更换漏光')}</button>
      </>}
    </>:<div className="caption">{tz('Sprocket leaks need a 135 edge','齿孔漏光需开启 135 片边')}</div>}
    <ToggleRow label={tz('Wide leak','大面积漏光')} disabled={!p.leaksEnabled||p.digitalIntermediate} on={p.wideEnabled&&p.leakAmount>0&&!p.digitalIntermediate} onChange={wideEnabled=>setParams(q=>({...q,wideEnabled,leaksEnabled:true,leakAmount:q.leakAmount||.7}))}/>
    <PillMenu label={tz('Pattern','图案')} value={p.leakIndex} options={leakGroups.flatMap(([title,cn,ids])=>ids.map(value=>({value,group:tz(title,cn),label:tz(...leakNames[value-1]! as [string,string])})))} onChange={leakIndex=>setParams(q=>({...q,leakIndex,leaksEnabled:true,wideEnabled:true,leakAmount:q.leakAmount||.7}))}/>
    <ScrubSlider snap={0.01} label={tz('Strength','强度')} value={p.leakAmount} range={[0,1]} zero={.7} onChange={amount}/>
    {anchored?<PillMenu label={tz('Mirror','镜像')} value={a.flip} options={flips()} onChange={flip=>wide({flip})}/>:<>
      <PillMenu label={tz('Direction','方向')} value={a.direction} options={['Left','Right','Top','Bottom'].map((en,value)=>({value,label:tz(en,['左','右','上','下'][value]!)}))} onChange={direction=>wide({direction})}/>
      <ScrubSlider snap={0.01} label={tz('Softness','柔化')} range={[0,1]} value={a.softness} onChange={softness=>wide({softness})}/>
    </>}
    {!anchored&&<ScrubSlider snap={0.01} disabled={[6,7,9,10,27,33,35,36,37].includes(p.leakIndex)} label={tz('Intrusion','侵入范围')} value={a.depth} range={[0,1]} zero={.28} onChange={depth=>wide({depth})}/>}<ScrubSlider snap={0.01} label={tz('Size','大小')} value={a.scale} range={[.5,3]} zero={1.2} onChange={scale=>wide({scale})}/>
    <button className="btn" onClick={shuffle}>{tz('Shuffle','换一组')}</button>
    </fieldset>
  </Section>;
}
function flips(){return ['Original','Horizontal','Vertical','Both'].map((en,value)=>({value,label:tz(en,['原始','左右翻转','上下翻转','双向翻转'][value]!)}))}
export function Aging(){
  const p=useSession(s=>s.sidecar.params);
  const amount=(ageAmount:number)=>setParams(q=>({...q,ageAmount,ageEnabled:true}));
  return <Section id="aging" title={tz('Aging textures','做旧纹理')} onReset={()=>setParams(q=>({...q,ageIndex:1,ageAmount:0,ageBorder:false,ageFlip:0,ageRotation:0}))}
    trailing={<Checkbox on={p.ageEnabled&&p.ageAmount>0&&!p.digitalIntermediate} onChange={ageEnabled=>setParams(q=>({...q,ageEnabled,ageAmount:q.ageAmount||.5}))}/>}>
    <PillMenu label={tz('Style','款式')} value={p.ageIndex} options={[1,2,3,4,5].map(value=>({value,label:String(value)}))} onChange={ageIndex=>setParams(q=>({...q,ageIndex}))}/>
    <ScrubSlider snap={0.01} label={tz('Strength','强度')} value={p.ageAmount} range={[0,1]} zero={.5} onChange={amount}/>
    <ToggleRow label={tz('Border only','仅片边')} on={p.ageBorder} onChange={ageBorder=>setParams(q=>({...q,ageBorder}))}/>
    <PillMenu label={tz('Mirror','镜像')} value={p.ageFlip} options={flips()} onChange={ageFlip=>setParams(q=>({...q,ageFlip}))}/>
    <PillMenu label={tz('Rotation','旋转')} value={p.ageRotation} options={[0,1,2,3].map(value=>({value,label:value*90+'°'}))} onChange={ageRotation=>setParams(q=>({...q,ageRotation}))}/>
  </Section>;
}
