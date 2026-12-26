import type {Settings} from './settings';
export const resets:Partial<Record<Settings['settingsPage'],(keyof Settings)[]>>={
 general:['language','automatic','skipVersion','laterVersion','laterUntil'],
 appearance:['rememberLayout','initialInspector','initialStripCollapsed','stripHeight','stripGap','stripTips','hud','exposureHUD','keepZoom','keepCenter','reverseWheel','interfaceScale','leftCollapsed','rightCollapsed','filmstripCollapsed','leftWidth','rightWidth','collapsedSections','sectionHeights'],
 projects:['resume','confirmRemoval','autoSave','recursive','warnDuplicate','first','selectNew'],rendering:['film','paper','preset','simulate','fastPaper','previewLongEdge','decoupleEffects','importMapCrop','importBlue'],
 export:['newFolder','gps','author','date','exif','stopOnError'],presets:['largePreviews','syncItems','presetItems'],
 shortcuts:['keys'],storage:['automaticCopies'],covers:['artwork','alternate']
};
