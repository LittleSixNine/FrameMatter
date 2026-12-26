// thumbs.ts — the filmstrip's pictures: the host's `thumbnail` (the embedded
// preview) until the frame has been printed in this session, then the print.
// Uncropped on purpose (ARCHITECTURE §7.7): each surface applies geometry.

import { host } from '../host/client';
import { rgbaToURL } from './frames';

interface Entry {
  url: string;
  print: boolean;
}

const MAX_CONCURRENT = 2;

import {settingsStore} from './settings';
import {invoke} from '@tauri-apps/api/core';
import {inTauri} from '../host/transport';
import {cached,remember,cacheGeneration} from './thumbDisk';
import type {FileEntry} from '../platform';
class ThumbCache {
  private keys=new Map<string,string>();
  private generation=0;
  private build='';
  setBuild(build:string){
    if(this.build===build)return;
    this.build=build;
    this.reset();
    this.emit();
  }
  index(files:FileEntry[]){
    this.keys=new Map(files.map(f=>[f.path,JSON.stringify([f.path,f.mtime_ms,f.size])]));
  }
  get count(){return this.map.size}
  trim(){
    while(this.map.size>settingsStore.getState().thumbLimit){
      const first=this.map.keys().next().value!;
      URL.revokeObjectURL(this.map.get(first)!.url);
      this.map.delete(first);
    }
  }
  private map = new Map<string, Entry>();
  private queue: string[] = [];
  private pending = new Set<string>();
  private running = 0;
  private listeners = new Set<() => void>();
  private failed = new Set<string>();

  get(path: string): string | null {
    const e = this.map.get(path);
    if(e){this.map.delete(path);this.map.set(path,e);return e.url}
    if(path.endsWith('.spektrapair'))return null;
    if (!this.pending.has(path) && !this.failed.has(path)) {
      this.pending.add(path);
      this.queue.push(path);
      this.pump();
    }
    return null;
  }

  setPrint(path: string, url: string) {
    const old = this.map.get(path);
    if (old) URL.revokeObjectURL(old.url);
    this.map.set(path, { url, print: true });this.trim();
    this.emit();
  }

  forgetPrint(path:string) {
    const entry=this.map.get(path);
    if(!entry?.print)return;
    URL.revokeObjectURL(entry.url);
    this.map.delete(path);
    this.emit();
  }

  reset() {
    this.generation++;this.keys.clear();
    for (const e of this.map.values()) URL.revokeObjectURL(e.url);
    this.map.clear();
    this.queue = [];
    this.pending.clear();
    this.failed.clear();
  }

  onChange(cb: () => void) {
    this.listeners.add(cb);
    return () => this.listeners.delete(cb);
  }

  private emit() {
    for (const l of this.listeners) l();
  }

  private pump() {
    while (this.running < MAX_CONCURRENT && this.queue.length) {
      const path = this.queue.shift()!;
      const generation=this.generation,diskGeneration=cacheGeneration();
      this.running++;
      void (async () => {
        try {
          const stamp=inTauri()?await invoke('preview_identity',{image:path}).catch(()=>null):null;
          const key=stamp&&this.build?'photo:'+JSON.stringify([this.build,320,stamp]):inTauri()?'':this.keys.get(path)??'';
          if(generation!==this.generation)return;
          const url=await cached(key).catch(()=>null)??await rgbaToURL(await host().thumbnail(path,320),undefined,
            blob=>void remember(key,blob,diskGeneration).catch(()=>{}));
          if(generation!==this.generation||this.map.get(path)?.print){if(url)URL.revokeObjectURL(url);return}
          if (url && !this.map.get(path)?.print) this.map.set(path, { url, print: false });
          else if (!url) this.failed.add(path);
        } catch {
          if(generation===this.generation)this.failed.add(path);
        } finally {
          this.trim();
          if(generation===this.generation)this.pending.delete(path);
          this.running--;
          this.emit();
          this.pump();
        }
      })();
    }
  }
}

export const thumbs = new ThumbCache();
