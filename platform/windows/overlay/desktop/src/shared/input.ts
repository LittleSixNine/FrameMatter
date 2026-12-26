export const inputLimits={exposure:5,brightness:50,contrast:50,highlights:100,shadows:100,warmth:100,tint:100,saturation:100};
export type Input=Partial<Record<keyof typeof inputLimits,number>>;
export function cleanInput(raw:unknown):Input{
 const input:Input={};
 if(raw&&typeof raw==='object')for(const k of Object.keys(inputLimits) as (keyof Input)[]){
   const v=(raw as Input)[k],limit=inputLimits[k];
   if(typeof v==='number'&&Number.isFinite(v))input[k]=Math.max(-limit,Math.min(limit,v));
 }
 return input;
}
