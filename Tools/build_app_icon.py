"""Package a supplied icon master as a macOS Xcode app-icon asset catalog."""
import argparse,json,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('master');a=p.parse_args()
root=Path(__file__).resolve().parents[1]/'SkywaveSDR'/'Assets.xcassets'
target=root/'AppIcon.appiconset';target.mkdir(parents=True,exist_ok=True)
(root/'Contents.json').write_text(json.dumps({'info':{'author':'xcode','version':1}},indent=2))
images=[]
for size in [16,32,128,256,512]:
    for scale in [1,2]:
        filename=f'icon_{size}x{size}@{scale}x.png';pixels=size*scale
        subprocess.run(['sips','-z',str(pixels),str(pixels),a.master,'--out',str(target/filename)],check=True,capture_output=True)
        images.append({'filename':filename,'idiom':'mac','scale':f'{scale}x','size':f'{size}x{size}'})
(target/'Contents.json').write_text(json.dumps({'images':images,'info':{'author':'xcode','version':1}},indent=2))
