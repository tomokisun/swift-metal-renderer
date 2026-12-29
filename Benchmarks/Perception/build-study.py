"""Package the standalone, offline macOS observer. No photo is bundled with the renderer."""
import csv
import html
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

here = Path(__file__).resolve().parent
study, app = (Path(a).resolve() for a in sys.argv[1:])
contents = app / 'Contents'
resources = contents / 'Resources'
binary = contents / 'MacOS/PhotoStudy'
binary.parent.mkdir(parents=True,exist_ok=True)
shutil.copytree(study / 'Deck', resources / 'Deck', dirs_exist_ok=True)
shutil.copyfile(study / 'key.json', resources / 'key.json')
credits = ['<!doctype html><meta charset=utf-8><title>写真の出典</title>',
           '<style>body{font:16px/1.65 system-ui;max-width:860px;margin:60px auto;padding:0 24px}li{margin-bottom:15px}</style>',
           '<h1>写真の出典</h1><p>Wikimedia Commons より。写真は sRGB に変換し、中央を16対9に切り抜き、960×540のJPEGに統一しました。',
           '各写真の著作者、原版、利用条件は以下のとおりです。変換後の各写真にも記載のライセンスを適用します。</p><ol>']
with ((study/'sources.csv') if (study/'sources.csv').is_file() else (here/'Photographs.csv')).open() as stream:
    for row in csv.DictReader(stream):
        r = {k:html.escape(v) for k,v in row.items()}
        credits.append(f'<li><a href="{r["page"]}">{r["page"].split("File:")[-1]}</a> · {r["author"]} · <a href="{r["licenseURL"]}">{r["license"]}</a></li>')
(resources / 'Credits.html').write_text('\n'.join(credits + ['</ol>']))
info = dict(CFBundleExecutable='PhotoStudy',CFBundleIdentifier='com.tomokisun.MetalRenderer.'+app.stem,
            CFBundleName='PhotoStudy',CFBundleDisplayName='実写識別試験',CFBundlePackageType='APPL',
            NSHighResolutionCapable=True,CFBundleVersion='1',LSMinimumSystemVersion='27.0')
(contents / 'Info.plist').write_bytes(plistlib.dumps(info))
subprocess.run(['swiftc','-O','-swift-version','6','-parse-as-library',here/'Study.swift','-o',binary],check=True)
subprocess.run(['codesign','--force','--sign','-',app], check=True)
subprocess.run([binary,'--validate'],check=True)
