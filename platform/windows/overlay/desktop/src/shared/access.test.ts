import {expect,test} from 'vitest';
import {authorize} from './access';
for(const enabled of [false,true])for(const edit of [false,true])for(const output of [false,true]){
 test('access '+[enabled,edit,output],()=>{
  const s={enabled,edit,export:output};
  for(const [name,allowed] of Object.entries({get_edit:true,place_scene:edit,edit_image:edit,process_image:edit,reset_edit:edit,preview_image:output,export_image:output})){
   const run=()=>authorize(s,name);if(enabled&&allowed)expect(run).not.toThrow();else expect(run).toThrow();
  }
  const run=()=>authorize(s,'edit_image',true);if(enabled&&edit&&output)expect(run).not.toThrow();else expect(run).toThrow();
 });
}
