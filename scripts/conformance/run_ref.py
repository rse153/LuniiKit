# Runs Lunii.QT's own import/export code on fixture SD cards (HOME is sandboxed by the caller).
import os, sys, shutil, zipfile
sys.path.insert(0, os.path.dirname(__file__))
import qtstub
fx, ref, out = sys.argv[1:4]
sys.path.insert(0, ref)
os.makedirs(os.path.join(os.environ["HOME"], ".lunii-qt", "cache"), exist_ok=True)
from pkg.api.device_lunii import LuniiDevice
from pkg.api.device_flam import FlamDevice
shutil.rmtree(out, ignore_errors=True)

def fresh(dev, case):
    p = os.path.join(out, dev, case); shutil.copytree(os.path.join(fx, "sd", dev), p); return p
def open_dev(dev, p): return FlamDevice(p) if dev == "flam" else LuniiDevice(p)

results = {}
for dev in ["v2", "v3md6", "v3md7", "flam"]:
    for case, pack in [("studio_zip", "studio.zip"), ("studio_7z", "studio.7z")]:
        p = fresh(dev, case); d = open_dev(dev, p)
        results[(dev, case)] = d.import_story(os.path.join(fx, "packs", pack))

# Plain export from the v2 device, and an encrypted v2 zip of the story directory.
d = LuniiDevice(os.path.join(out, "v2", "studio_zip"))
os.makedirs(os.path.join(out, "exports"), exist_ok=True)
plain = d.export_story(str(d.stories[0].uuid)[28:], os.path.join(out, "exports"))
shutil.copy(plain, os.path.join(fx, "packs", "story.plain.pk"))
uuid = d.stories[0].uuid
with zipfile.ZipFile(os.path.join(fx, "packs", "story.v2.zip"), "w") as z:
    sdir = os.path.join(out, "v2", "studio_zip", ".content", uuid.hex[24:].upper())
    for root, _, files in os.walk(sdir):
        for f in sorted(files):
            full = os.path.join(root, f)
            z.write(full, str(uuid) + "/" + os.path.relpath(full, sdir))
for dev in ["v2", "v3md6", "v3md7", "flam"]:
    for case, pack in [("plain", "story.plain.pk"), ("v2zip", "story.v2.zip")]:
        p = fresh(dev, case); d = open_dev(dev, p)
        results[(dev, case)] = d.import_story(os.path.join(fx, "packs", pack))
for k, v in sorted(results.items()): print(k, v)
