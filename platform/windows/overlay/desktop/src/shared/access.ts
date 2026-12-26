export interface Rights {enabled:boolean;edit:boolean;export:boolean}
export function authorize(s:Rights,name:string,writesPreview=false){
 if(!s.enabled)throw Error('Access disabled. Use FrameMatter > Settings > Agents.');
 if(!s.edit&&['edit_image','reset_edit','place_scene','process_image'].includes(name))throw Error('Editing disabled');
 if(!s.export&&(name==='export_image'||name==='preview_image'||writesPreview))throw Error('File output disabled');
}
