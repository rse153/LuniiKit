import os, sys, json, struct, subprocess, zipfile, shutil, random, binascii
sys.path.insert(0, os.path.dirname(__file__))
import qtstub, xxtea
from PIL import Image
out = sys.argv[1]; ref = sys.argv[2]
sys.path.insert(0, ref)
from pkg.api.constants import lunii_generic_key, lunii_tea_rounds
from pkg.api.convert_image import image_to_bitmap_rle4
random.seed(42)
rb = lambda n: bytes(random.getrandbits(8) for _ in range(n))
shutil.rmtree(out, ignore_errors=True); os.makedirs(out)

def sd(name): p=os.path.join(out,"sd",name); os.makedirs(p); return p
# Lunii v2 (.md v3, 512 bytes)
p=sd("v2"); md=bytearray(512); md[0:2]=struct.pack("<H",3); md[6:10]=struct.pack("<HH",2,22)
md[10:18]=bytes.fromhex("0023000012345678"); md[18:22]=struct.pack("<HH",0x0483,0xA341)
md[0x100:0x200]=xxtea.encrypt(rb(256), lunii_generic_key, padding=False, rounds=lunii_tea_rounds(bytes(256)))
open(p+"/.md","wb").write(md)
# Lunii v3 (.md v7 and v6, 128 bytes)
for v in (6,7):
    p=sd(f"v3md{v}"); md=bytearray(128); md[0]=v; md[2:7]=b"3.2.2"[0:1]+b"."+b"2"+b"."+b"2"
    md[2]=ord('3'); md[4]=ord('2'); md[6]=ord('2'); md[0x1A:0x28]=b"23023030303132"; md[0x40:0x60]=rb(32)
    open(p+"/.md","wb").write(md)
# Flam fw 2
p=sd("flam"); mdf=bytearray(0x80); txt=b"main: 2.1.3-abc\ncomm: 1.0.9-def"; mdf[2:2+len(txt)]=txt
mdf[0x32:0x32+14]=b"30a1b2c3d4e5f6"; mdf[0x4A:0x4E]=struct.pack("<HH",0x303A,0x819E); mdf[0x4E:0x6E]=rb(32)
open(p+"/.mdf","wb").write(mdf)

# STUdio pack
pk=os.path.join(out,"studio_src"); os.makedirs(pk+"/assets")
for i,(c1,c2) in enumerate([((255,255,255),(0,0,0)),((30,120,200),(250,200,10))]):
    im=Image.new("RGB",(320,240),c1)
    for x in range(0,320,40):
        for y in range(120,240): im.putpixel((x+(y%13),y),c2)
    buf=f"{pk}/src{i}.png"; im.save(buf)
    open(f"{pk}/assets/0000000{i}.bmp","wb").write(image_to_bitmap_rle4(open(buf,"rb").read()))
    os.remove(buf)
for i,f in enumerate([440,660,880]):
    subprocess.run(["ffmpeg","-loglevel","error","-y","-f","lavfi","-i",f"sine=frequency={f}:duration=1","-ar","44100","-ac","1","-c:a","libmp3lame","-q:a","5",
                    "-metadata","title=t%d"%i,"-id3v2_version","3",f"{pk}/assets/0000000{i}.mp3"],check=True)
# a non-MP3 sound to exercise transcoding (separate pack)
Image.new("RGB",(64,48),(200,40,40)).save(pk+"/thumbnail.png")
s1="c9d3b1a2-0000-4000-8000-00000000aa01"; s2="c9d3b1a2-0000-4000-8000-00000000aa02"; s3="c9d3b1a2-0000-4000-8000-00000000aa03"
story={"format":"v1","version":2,"title":"Histoire de test éàü","description":"Une description","nightModeAvailable":True,
 "stageNodes":[
  {"uuid":s1,"squareOne":True,"image":"00000000.bmp","audio":"00000000.mp3","okTransition":{"actionNode":"a1","optionIndex":0},"homeTransition":None,
   "controlSettings":{"wheel":False,"ok":True,"home":False,"pause":False,"autoplay":False}},
  {"uuid":s2,"image":"00000001.bmp","audio":"00000001.mp3","okTransition":{"actionNode":"a2","optionIndex":0},"homeTransition":{"actionNode":"a1","optionIndex":1},
   "controlSettings":{"wheel":True,"ok":True,"home":True,"pause":False,"autoplay":False}},
  {"uuid":s3,"image":None,"audio":"00000002.mp3","okTransition":None,"homeTransition":None,
   "controlSettings":{"wheel":False,"ok":False,"home":True,"pause":True,"autoplay":True}}],
 "actionNodes":[{"id":"a1","options":[s2,s3]},{"id":"a2","options":[s3]}]}
json.dump(story,open(pk+"/story.json","w"),ensure_ascii=False)
os.makedirs(out+"/packs")
with zipfile.ZipFile(out+"/packs/studio.zip","w") as z:
    for root,_,files in os.walk(pk):
        for f in files: z.write(os.path.join(root,f), os.path.relpath(os.path.join(root,f),pk))
subprocess.run(["7zz","a","-t7z",os.path.abspath(out+"/packs/studio.7z"),"."],cwd=pk,check=True,stdout=subprocess.DEVNULL)
print("fixtures ok")
