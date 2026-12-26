type Pixels=Uint8Array|Uint16Array;
const clamp=(x:number,max:number)=>Math.min(max,Math.max(0,x));
const smooth=(a:number,b:number,v:number)=>{const x=clamp((v-a)/(b-a),1);return x*x*(3-2*x)};
function luminance(src:Pixels,w:number,h:number){
 const max=src.BYTES_PER_ELEMENT===1?255:65535;
 return (x:number,y:number)=>{
  const i=4*(clamp(y,h-1)*w+clamp(x,w-1));
  return (.2126*src[i]!+.7152*src[i+1]!+.0722*src[i+2]!)/max;
 };
}
export function detail(src:Pixels,w:number,h:number,clarity:number,texture:number){
 const read=luminance(src,w,h);
 const taps=(radius:number)=>{
  const step=Math.max(1,Math.max(w,h)*radius/3000);
  const list:number[][]=[];
  for(let j=-2;j<=2;j++)for(let i=-2;i<=2;i++)if(i||j)
   list.push([Math.sign(i)*Math.round(Math.abs(i)*step),Math.sign(j)*Math.round(Math.abs(j)*step),-.55*(i*i+j*j)]);
  return list;
 };
 const wide=taps(18),fine=taps(2);
 function high(x:number,y:number,l:number,kernel:number[][],amount:number,limit:number){
  if(!amount)return 0;
  let sum=0,total=1;
  for(const tap of kernel){
   const d=l-read(x+tap[0]!,y+tap[1]!),weight=2**(tap[2]!-64*d*d);
   sum+=weight*d;total+=weight;
  }
  const hp=sum/total;
  return amount/100*limit*Math.tanh(hp/limit)*smooth(.002,.018,Math.abs(hp));
 }
 return (x:number,y:number,l:number)=>l<=0||l>=1?1:1+4*(1-l)*(high(x,y,l,wide,clarity,.08)+high(x,y,l,fine,texture,.04));
}
export function sharpen(src:Uint16Array,w:number,h:number,amount:number){
 if(!amount)return src;
 const read=luminance(src,w,h),out=src.slice();
 for(let y=0;y<h;y++)for(let x=0;x<w;x++){
  let blur=0,gx=0,gy=0;
  for(let j=-1;j<=1;j++)for(let i=-1;i<=1;i++){
    const v=(2-Math.abs(i))*(2-Math.abs(j))*read(x+i,y+j);
    blur+=v;gx+=i*v;gy+=j*v;
  }
  const l=read(x,y),d=clamp(amount,100)/100*Math.max(-.04,Math.min(.04,l-blur/16))*smooth(.025,.14,Math.hypot(gx,gy)/4)*4*l*(1-l);
  for(let c=0;c<3;c++){const i=(y*w+x)*4+c;out[i]=Math.round(clamp(src[i]!+65535*d,65535))}
 }
 return out;
}
