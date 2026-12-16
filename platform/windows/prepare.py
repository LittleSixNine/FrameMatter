"""Create a new isolated checkout of the Windows sources. Never overwrite an existing tree."""
from pathlib import Path
import hashlib,json,shutil,sys
here=Path(__file__).resolve().parent
repo=here.parents[1]
lab=repo/'build/win-lab'
lab.mkdir(parents=True,exist_ok=True)
name=sys.argv[1] if len(sys.argv)>1 else 'snapshot'
if name.startswith('.') or not name.replace('-','').isalnum():raise SystemExit('Expected a new directory name under build/win-lab')
dst=lab/name
dst.mkdir()
def copy(source,target=None):
    a=repo/source
    b=dst/(target or source)
    b.parent.mkdir(parents=True,exist_ok=True)
    if a.is_dir():
        shutil.copytree(a,b,dirs_exist_ok=True,ignore=shutil.ignore_patterns('.DS_Store','node_modules','dist','target','test-results','playwright-report','gen','.git','*.log','__pycache__'))
    else:shutil.copy2(a,b)
for rel in ['CMakeLists.txt','license','desktop','engine/CMakeLists.txt','engine/cmake','engine/src','engine/include','engine/third_party','engine/tools','engine/host','engine/tests/host_smoke.py']:
    copy(rel)
for name in ['cam16','io','fonts','profiles','textures','neutral_print_filters.json','print_luts.json','spektrafilm_constants.bin']:
    copy('engine/resources/'+name)
for name in ['profiles','neutral_print_filters_colour.json','paper_grades.json']:
    copy('engine/resources_product/'+name,'engine/resources/'+name)
copy('license/Effect-Textures-NOTICE.txt','engine/resources/textures/Effect-Textures-NOTICE.txt')
copy('engine/resources_product/NOTICE.md','engine/resources/PRODUCT_PROFILES_NOTICE.md')
copy('modern_UI/Spektrafilm/Spektrafilm/Assets.xcassets/BootTitle.imageset/BootTitle@2x.png',
     'modern_UI/Spektrafilm/Spektrafilm/Resources/BootTitle.png')
for name in ['StockCatalog.json','FilmCovers','Licenses','FilmArtwork']:
    copy('modern_UI/Spektrafilm/Spektrafilm/Resources/'+name)
shutil.copytree(here/'overlay',dst,dirs_exist_ok=True)
for group in ('aging','light-leaks'):
    path=dst/'engine/resources/textures'/group
    for asset in json.loads((path/'manifest.json').read_text())['materials']:
        if hashlib.sha256((path/asset['file']).read_bytes()).hexdigest()!=asset['sha256']:raise SystemExit('Texture mismatch')
print('Verified texture hashes in',dst)
