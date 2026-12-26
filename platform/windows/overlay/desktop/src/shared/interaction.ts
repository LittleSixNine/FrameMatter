// Normalised distances on either side of a control's neutral position.
export function remap(x:number,pivot:number,toTrack:boolean){
 const sign=x<pivot?-1:1;
 const span=sign<0?pivot:1-pivot;
 if(!span)return pivot;
 const t=Math.min(1,Math.abs(x-pivot)/span);
 return pivot+sign*span*(toTrack?3*t/(1+2*t):t/(3-2*t));
}
export function timing(elapsed:number,quiet:number,exposure:boolean){
 if(exposure)return 'brief';
 if(quiet<600||elapsed<500)return 'none';
 return elapsed>=3000?'detail':'brief';
}
