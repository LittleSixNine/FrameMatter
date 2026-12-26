// Read-only WebView2 mappings are transient. Only an owned, complete packet
// can reach the image cache. Missing APIs, bad sizes or missed acknowledgements
// leave the original host_request reply intact.
type BridgeEvent={
  additionalData?:{frameTicket?:string;size?:number};
  getBuffer():ArrayBuffer;
};
export type FrameBridge={
  addEventListener(name:'sharedbufferreceived',callback:(e:BridgeEvent)=>void):void;
  removeEventListener(name:'sharedbufferreceived',callback:(e:BridgeEvent)=>void):void;
  releaseBuffer(data:ArrayBuffer):void;
};
export function editorBridge():FrameBridge|undefined{
  const bridge=(globalThis as {chrome?:{webview?:FrameBridge}}).chrome?.webview;
  return typeof bridge?.releaseBuffer==='function' && typeof globalThis.crypto?.randomUUID==='function'
    ? bridge:undefined;
}
export async function receiveFrame(
  bridge:FrameBridge,ticket:string,request:(ticket:string)=>Promise<ArrayBuffer>,
  acknowledge:(ticket:string)=>Promise<unknown>
){
  let copy:ArrayBuffer|undefined;
  const onFrame=(e:BridgeEvent)=>{
    const tag=e.additionalData;
    if(tag?.frameTicket!==ticket || copy)return;
    let shared:ArrayBuffer|undefined;
    try {
      shared=e.getBuffer();
      if(shared.byteLength!==tag.size || shared.byteLength<8)return;
      const view=new DataView(shared);
      if(view.getUint32(0,true)+view.getUint32(4,true)+8!==shared.byteLength)return;
      copy=shared.slice(0);
      void acknowledge(ticket).catch(()=>{});
    } catch {
      // Without a confirmed copy the sender returns its standard packet.
    } finally {
      if(shared)bridge.releaseBuffer(shared);
    }
  };
  bridge.addEventListener('sharedbufferreceived',onFrame);
  try{
    const buf=await request(ticket);
    return buf.byteLength===1 && new Uint8Array(buf)[0]===0 && copy ? copy:buf;
  }finally{
    bridge.removeEventListener('sharedbufferreceived',onFrame);
  }
}
