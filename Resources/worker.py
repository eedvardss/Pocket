#!/usr/bin/env python3
"""Pocket's local workers. No shell interpolation; originals are never overwritten."""
import sys, os, json, subprocess, pathlib, tempfile, shutil, time, uuid, urllib.parse
from pathlib import Path
os.umask(0o077)
ROOT = Path(__file__).resolve().parent
STATE = Path(os.environ.get('POCKET_STATE', str(Path.home() / 'Library/Application Support/Pocket')))

def run(args, **kwargs):
    p = subprocess.run([str(x) for x in args], capture_output=True, text=True, **kwargs)
    if p.returncode: raise RuntimeError((p.stderr or p.stdout or 'Command failed')[-3000:])
    return p.stdout

def unique(path):
    p=Path(path); i=2
    while p.exists():
        p=Path(path).with_name(f'{Path(path).stem} {i}{Path(path).suffix}'); i+=1
    return p

def prepare(src, dest):
    import pymupdf as fitz
    from PIL import Image, ImageOps
    dest=Path(dest); dest.mkdir(parents=True,exist_ok=True)
    pages=[]
    if Path(src).suffix.lower()=='.pdf':
        with fitz.open(src) as doc:
            if doc.needs_pass: raise ValueError('Unlock this PDF before opening it.')
            for i,page in enumerate(doc):
                pix=page.get_pixmap(matrix=fitz.Matrix(1.5,1.5),alpha=False)
                p=dest/f'{i}.png';pix.save(p);pages.append(str(p))
    else:
        with Image.open(src) as img:
            img=ImageOps.exif_transpose(img).convert('RGB'); p=dest/'0.png';img.save(p);pages.append(str(p))
    return {'pages':pages}

def burn(img, rects):
    from PIL import ImageDraw
    import math
    draw=ImageDraw.Draw(img)
    for r in rects:
        if len(r)!=4 or any(not isinstance(x,(float,int)) for x in r): raise ValueError('Invalid rectangle')
        x,y,w,h=r
        if w<=0 or h<=0: continue
        box=(max(0,math.floor(x*img.width)),max(0,math.floor(y*img.height)),min(img.width-1,math.ceil((x+w)*img.width)-1),min(img.height-1,math.ceil((y+h)*img.height)-1))
        if box[2]>=box[0] and box[3]>=box[1]: draw.rectangle(box,fill=(0,0,0))
    return img

def redact(src, dest, boxes):
    import pymupdf as fitz, io
    from PIL import Image, ImageOps
    dest=Path(dest)
    if Path(src).resolve()==dest.resolve(): raise ValueError('Choose a new file to preserve the original.')
    if Path(src).suffix.lower()=='.pdf':
        out=fitz.open()
        with fitz.open(src) as doc:
            for i,page in enumerate(doc):
                pix=page.get_pixmap(matrix=fitz.Matrix(3,3),alpha=False,colorspace=fitz.csRGB)
                img=burn(Image.frombytes('RGB',(pix.width,pix.height),pix.samples),boxes.get(str(i),[]))
                b=io.BytesIO();img.save(b,format='PNG')
                fresh=out.new_page(width=page.rect.width,height=page.rect.height)
                fresh.insert_image(fresh.rect,stream=b.getvalue())
        out.set_metadata({});out.save(dest,garbage=4,deflate=True);out.close()
        with fitz.open(dest) as check:
            if any(p.get_text() or list(p.annots() or []) or p.get_links() for p in check):
                dest.unlink();raise RuntimeError('Export verification failed')
    else:
        with Image.open(src) as original:
            img=burn(ImageOps.exif_transpose(original).convert('RGB'),boxes.get('0',[]))
            clean=Image.new('RGB',img.size);clean.paste(img);clean.save(dest,format='PNG')
    return {'path':str(dest)}

def convert(src, ext, directory):
    ext=ext.lower().lstrip('.')
    if not ext.isalnum() or len(ext)>12: raise ValueError('Enter a file extension, such as mp4 or png.')
    dest=unique(Path(directory)/(Path(src).stem+'.'+ext))
    if ext in ['png','jpg','jpeg','tiff','bmp','gif','webp','ico','avif']:
        from PIL import Image, ImageOps
        try:
            with Image.open(src) as img:
                img=ImageOps.exif_transpose(img)
                if ext in ('jpg','jpeg','bmp'):img=img.convert('RGB')
                img.save(dest)
            return {'path':str(dest)}
        except Exception:
            if dest.exists():dest.unlink()
    if ext in ['png','jpeg','jpg','tiff','bmp','gif','heic','jp2']:
        fmt={'jpg':'jpeg'}.get(ext,ext)
        try:
            run(['/usr/bin/sips','-s','format',fmt,src,'--out',dest]);return {'path':str(dest)}
        except RuntimeError:
            if dest.exists():dest.unlink()
    if ext in ['mp4','mov','mkv','webm','avi','mp3','wav','flac','aac','m4a','ogg','opus','gif']:
        args=['/opt/homebrew/bin/ffmpeg','-hide_banner','-loglevel','error','-nostdin','-n','-i',src]
        if ext in ('mp4','mov'):args+=['-c:v','h264_videotoolbox','-b:v','8M','-c:a','aac','-movflags','+faststart']
        if ext in ('mp3','wav','flac','aac','m4a','ogg','opus'):args+=['-vn']
        try:run(args+[dest])
        except Exception:
            if dest.exists():dest.unlink()
            raise
        return {'path':str(dest)}
    raise ValueError('Use More formats for this conversion.')

def video_format(quality):
    if quality == 'Best': return 'bv*+ba/b'
    if quality not in ('2160p','1440p','1080p','720p','480p'): raise ValueError('Unknown video quality')
    height=int(quality[:-1])
    return f'bv*[height<={height}]+ba/b[height<={height}]'

def download(url, directory, kind='Video', browser='', quality='Best'):
    host=(urllib.parse.urlparse(url).hostname or '').lower()
    if not any(host==h or host.endswith('.'+h) for h in ['youtube.com','youtu.be','twitter.com','x.com','instagram.com']):
        raise ValueError('Paste a YouTube, X, or Instagram link.')
    out=Path(directory);out.mkdir(parents=True,exist_ok=True)
    if kind=='Pictures' and ('youtube.com' in host or host=='youtu.be'):
        args=[sys.executable,'-m','yt_dlp','--ignore-config','--js-runtimes','node:/Users/edvards/.local/bin/node','--no-playlist','--skip-download','--write-thumbnail','--convert-thumbnails','png','--ffmpeg-location','/opt/homebrew/bin','-P',str(out),'-o','%(title).160B [%(id)s].%(ext)s']
        if browser:args+=['--cookies-from-browser',browser]
        args += ['--',url]
    elif kind=='Pictures':
        args=[sys.executable,'-m','gallery_dl','--config-ignore','--no-input','--filter',"extension not in ('mp4','webm','mov','mkv')",'-d',str(out)]
        if browser:args+=['--cookies-from-browser',browser]
        args += ['--',url]
    else:
        args=[sys.executable,'-m','yt_dlp','--ignore-config','--js-runtimes','node:/Users/edvards/.local/bin/node','--no-playlist','--no-overwrites','--no-progress','--ffmpeg-location','/opt/homebrew/bin','-P',str(out),'-o','%(title).160B [%(id)s] [%(height)sp].%(ext)s','--merge-output-format','mp4','-f',video_format(quality)]
        if browser:args+=['--cookies-from-browser',browser]
        args += ['--',url]
    run(args,timeout=1800)
    return {'path':str(out)}

def main():
    cmd=sys.argv[1]; data=json.load(sys.stdin)
    if cmd=='prepare': result=prepare(**data)
    elif cmd=='redact': result=redact(**data)
    elif cmd=='convert': result=convert(**data)
    elif cmd=='download': result=download(**data)
    elif cmd=='organize':
        from organizer import organize
        result=organize(**data)
    else: raise ValueError('Unknown action')
    print(json.dumps(result))
if __name__=='__main__':
    try:main()
    except Exception as e:
        print(json.dumps({'error':str(e)}));sys.exit(1)
