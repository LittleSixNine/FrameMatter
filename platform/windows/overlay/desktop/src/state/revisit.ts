import type { RenderReply } from '../host/client';
import type { FileMetadata } from '@shared/protocol';
import type { Size } from '@shared/geometry';

type DisplayFrame = {
  print: RenderReply;
  native: Size;
  metadata: FileMetadata | null;
  kind: string | null;
};

// Display only. Never substitute these bytes for a source, export or metering.
export class RevisitCache {
  private entries = new Map<string, DisplayFrame>();
  private bytes = 0;
  constructor(private readonly budget = 320 * 1024 * 1024) {}
  clear() {
    this.entries.clear();
    this.bytes = 0;
  }
  get(key: string) {
    const hit = this.entries.get(key);
    if (hit) {
      this.entries.delete(key);
      this.entries.set(key, hit);
    }
    return hit;
  }
  put(key: string, entry: DisplayFrame) {
    const cost = entry.print.data.buffer.byteLength;
    if (!key || !cost || cost > this.budget ||
        (entry.print.tier !== 'live' && !(entry.print.tier === 'full' && entry.print.printStamp))) return;
    const previous = this.entries.get(key);
    if (previous) {
      this.entries.delete(key);
      this.bytes -= previous.print.data.buffer.byteLength;
    }
    while (this.bytes + cost > this.budget || this.entries.size >= 24) {
      const oldest = this.entries.entries().next().value!;
      this.entries.delete(oldest[0]);
      this.bytes -= oldest[1].print.data.buffer.byteLength;
    }
    this.entries.set(key, entry);
    this.bytes += cost;
  }
}
