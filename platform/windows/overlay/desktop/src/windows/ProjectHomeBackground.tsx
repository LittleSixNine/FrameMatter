import { useEffect, useRef } from 'react';

// Keep a single immutable frame across project switches, language and DPI changes.
let artwork: Promise<ImageBitmap | null> | undefined;
export function projectArtwork() {
  return artwork ??= new Promise<ImageBitmap>((resolve, reject) => {
    const worker = new Worker(new URL('./projectEmulsion.worker.ts', import.meta.url), { type: 'module' });
    worker.onmessage = ({ data }: MessageEvent<ImageBitmap | string>) => {
      worker.terminate();
      if (typeof data === 'string') reject(Error(data));
      else resolve(data);
    };
    worker.onerror = event => {
      worker.terminate();
      reject(Error(event.message));
    };
  }).catch(error => {
    // The home page remains fully interactive on the same dark ground as macOS.
    console.warn('FrameMatter project background', error);
    return null;
  });
}

export function ProjectHomeBackground() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current;
    if (!canvas) return;
    let active = true;
    let observer: ResizeObserver | undefined;
    void projectArtwork().then(image => {
      if (!active || !image) return;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;
      observer = new ResizeObserver(([entry]) => {
        if (!entry) return;
        const px = entry.devicePixelContentBoxSize?.[0];
        const w = px?.inlineSize ?? Math.round(entry.contentRect.width * window.devicePixelRatio);
        const h = px?.blockSize ?? Math.round(entry.contentRect.height * window.devicePixelRatio);
        if (!w || !h) return;
        // Map both axes independently so the crest doesn't move when the window widens.
        canvas.width = w;
        canvas.height = h;
        ctx.imageSmoothingQuality = 'high';
        ctx.drawImage(image, 0, 0, w, h);
      });
      observer.observe(canvas, { box: 'device-pixel-content-box' });
    });
    return () => { active = false; observer?.disconnect(); };
  }, []);
  return <canvas ref={ref} className="project-emulsion" aria-hidden="true" />;
}
