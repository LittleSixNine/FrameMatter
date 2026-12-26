import {useCallback,useEffect,useLayoutEffect,useRef,useState} from 'react';
import {createPortal} from 'react-dom';
import {tz} from '../i18n';
import {useSession} from '../state/session';
import {useSettings} from '../state/settings';
import {editorMenu,menuEvent,type Command} from './menus';

const paths:Record<string,string>={
  "file": "M3 6V5h7l2 2h9v12H3zM3 10h18",
  "edit": "M4 16L17 3l4 4-13 13H4zM14 6l4 4",
  "view": "M2 12Q12-2 22 12 12 26 2 12M9 12a3 3 0 1 0 6 0 3 3 0 1 0-6 0",
  "photo": "M3 4h18v16H3zM3 17l6-6 4 4 3-3 5 5M15 8h1",
  "crop": "M2 6h16v16M6 2v16h16",
  "tools": "M13 8a5 5 0 0 1 6-5l-3 3 2 2 3-3a5 5 0 0 1-6 6L6 21l-3-3z",
  "help": "M3 12a9 9 0 1 0 18 0 9 9 0 1 0-18 0M9 9q0-2.5 3-2.5t3 2.5c0 2-3 2.5-3 4.5M12 17h.1",
  "settings": "M3 7h4m5 0h9M3 17h10m5 0h3M7 7a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0M13 17a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0",
  "quit": "M11 4H4v16h7M9 12h12l-5-5m5 5-5 5",
  "down": "M5 9l7 7 7-7",
  "tick": "M5 12l4 4 10-10",
  "right": "M9 5l7 7-7 7"
};
function Glyph({id}:{id:string}){
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d={paths[id]}/></svg>;
}

export function BrandMenu({icon}:{icon:string}){
  const trigger=useRef<HTMLButtonElement>(null);
  const menu=useRef<HTMLDivElement>(null);
  const hover=useRef<number|undefined>(undefined);
  const [active,setActive]=useState<string>();
  const blocked=useSession(s=>s.homeOpen||s.batchExporting||s.exportOpen||s.settingsOpen||s.aboutOpen||s.discardPending);
  const open=!!active&&!blocked;
  const label=tz('FrameMatter main menu (F10)','FrameMatter 主菜单 (F10)');
  const focusGroup=()=>menu.current?.querySelector<HTMLButtonElement>('.fm-category.active')?.focus();
  const cancelHover=useCallback(()=>clearTimeout(hover.current),[]);
  const close=useCallback((restore=true)=>{
    cancelHover();
    setActive(undefined);
    if(restore)trigger.current?.focus({preventScroll:true});
  },[cancelHover]);
  useEffect(()=>{
    if(blocked){setActive(undefined);return}
    const show=(e:Event)=>{
      if(document.querySelector('dialog[open]'))return;
      const key=(e as CustomEvent<string|null>).detail;
      cancelHover();
      if(key===active)focusGroup();
      else if(!key&&active)close();
      else setActive(key||'f');
    };
    window.addEventListener(menuEvent,show);
    return ()=>window.removeEventListener(menuEvent,show);
  },[blocked,active,cancelHover,close]);
  useLayoutEffect(()=>{
    if(!open)return;
    focusGroup();
    const away=(e:PointerEvent)=>{
      const target=e.target as Node;
      if(!trigger.current?.contains(target)&&!menu.current?.contains(target))close(false);
    };
    const blur=()=>close(false);
    document.addEventListener('pointerdown',away,true);
    window.addEventListener('blur',blur);
    return ()=>{
      cancelHover();
      document.removeEventListener('pointerdown',away,true);
      window.removeEventListener('blur',blur);
    };
  },[open,cancelHover,close]);
  useLayoutEffect(()=>{
    const focused=document.activeElement;
    if(open&&(focused===document.body||focused?.matches('.fm-category:not(.active)')))focusGroup();
  },[open,active]);
  return <>
    <button id="app-menu" ref={trigger} data-testid="app-menu" aria-haspopup="menu"
      aria-label={label} title={label} aria-expanded={open} disabled={!!blocked}
      onKeyDown={e=>{if(e.key==='ArrowDown'){e.preventDefault();e.stopPropagation();setActive('f')}}}
      onClick={()=>open?close():setActive('f')}>
      <img src={icon} width="23" height="23" alt="" draggable={false}/>
      <img src="assets/BootTitle.png" alt="FrameMatter" width="130" height="24" draggable={false}/>
      <Glyph id="down"/>
    </button>
    {open&&createPortal(<div className="fm-menu" ref={menu} data-testid="brand-menu"
      onPointerLeave={cancelHover} onContextMenu={e=>e.preventDefault()}
      onKeyDown={e=>{
        if(e.nativeEvent.isComposing||e.nativeEvent.keyCode===229)return;
        cancelHover();
        const el=e.target as HTMLElement;
        const column=el.closest<HTMLElement>('[role=menu]');
        if(!column)return;
        const entries=Array.from(column.querySelectorAll<HTMLButtonElement>('button:not(:disabled)'));
        const index=entries.findIndex(b=>b===el);
        const next=(offset:number)=>entries[(index+offset+entries.length)%entries.length]?.focus();
        if(e.key==='Enter'||e.key===' '){e.stopPropagation();return}
        if(e.key==='Escape')close();
        else if(e.key==='ArrowLeft')focusGroup();
        else if(e.key==='ArrowRight'&&el.classList.contains('fm-category'))menu.current?.querySelector<HTMLButtonElement>('.fm-commands button:not(:disabled)')?.focus();
        else if(e.key==='Tab'){
          if(column.classList.contains('fm-commands'))focusGroup();
          else {
            const commands=menu.current?.querySelectorAll<HTMLButtonElement>('.fm-commands button:not(:disabled)');
            commands?.[e.shiftKey?commands.length-1:0]?.focus();
          }
        }else if(e.key==='ArrowDown')next(1);
        else if(e.key==='ArrowUp')next(-1);
        else if(e.key==='Home')entries[0]?.focus();
        else if(e.key==='End')entries.at(-1)?.focus();
        else {if(e.ctrlKey||e.metaKey)close(false);else e.stopPropagation();return}
        e.preventDefault();e.stopPropagation();
      }}>
      <MenuContents active={active!} choose={key=>{cancelHover();setActive(key)}}
        hover={key=>{cancelHover();hover.current=window.setTimeout(()=>setActive(key),90)}}
        cancel={cancelHover} run={entry=>{close();entry.action()}}/>
    </div>,document.body)}
  </>;
}

function MenuContents({active,choose,hover,cancel,run}:{
  active:string;choose:(key:string)=>void;hover:(key:string)=>void;cancel:()=>void;run:(command:Command)=>void
}){
  // Subscribe only while the popup is mounted.
  useSession(s=>s);
  useSettings(s=>s);
  const {groups,settings,quit}=editorMenu();
  const group=groups.find(g=>g.key===active)??groups[0]!;
  return <>
    <div role="menu" aria-label="FrameMatter" className="fm-groups">
      {groups.map(g=><button key={g.key} id={'menu-'+g.key} role="menuitem" aria-haspopup="menu"
        className={'fm-category'+(g===group?' active':'')} aria-expanded={g===group}
        onFocus={()=>choose(g.key)} onPointerEnter={()=>hover(g.key)} onPointerLeave={cancel}
        onClick={e=>{
          choose(g.key);
          const fly=e.currentTarget.closest('.fm-menu');
          if(!e.detail)requestAnimationFrame(()=>fly?.querySelector<HTMLButtonElement>('.fm-commands button:not(:disabled)')?.focus());
        }}>
        <Glyph id={g.icon}/><span>{g.title}</span><Glyph id="right"/>
      </button>)}
      <hr role="separator"/>
      {[settings,quit].map((item,i)=><button key={i} role="menuitem" title={item.hint} onClick={()=>run(item)}>
        <Glyph id={i?'quit':'settings'}/>{item.label}
      </button>)}
    </div>
    <div className="fm-commands" key={group.key} role="menu" aria-label={group.title} onPointerEnter={cancel}>
      {group.items.map((item,i)=>item?<button key={i} role={item.checked===undefined?'menuitem':'menuitemcheckbox'}
        aria-checked={item.checked} disabled={item.disabled} onClick={()=>run(item)}>
        <span className="fm-mark">{item.checked&&<Glyph id="tick"/>}</span>
        <span>{item.label}</span>{item.hint&&<kbd>{item.hint}</kbd>}
      </button>:<hr role="separator" key={i}/>)}
    </div>
  </>;
}
