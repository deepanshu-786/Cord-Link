#!/usr/bin/env python3
"""Fixture only: an isolated simulated Android shared-storage tree."""
import os,sys,shutil,subprocess,time
from pathlib import Path
a=sys.argv[1:]
root=Path(os.environ["CORD_FIXTURE_ROOT"])
if a==["devices","-l"]:
 print("List of devices attached\nfixtureUSB device usb:1-1 product:fixture model:Android_Test device:fixture\nemulator-5554 device product:sdk model:Emulator\n192.168.0.2:5555 device product:network model:Network")
 sys.exit(0)
if a[:2]!=["-s","fixtureUSB"]: sys.exit(2)
a=a[2:]
if a==["get-devpath"]:
 print("usb:1-1");sys.exit(0)
if a[:2]==["shell","-T"]:
 script=a[2].replace("/sdcard",str(root))
 if sys.platform=="darwin":
  # Translate Android toybox stat to BSD stat only in the host test fixture.
  script='sha256sum() { /usr/bin/shasum -a 256 "$@"; }; stat() { if [ "$1" = "-c" ] && [ "$2" = "%s" ]; then shift 2; /usr/bin/stat -f %z "$@"; else /usr/bin/stat "$@"; fi; }; '+script
 p=subprocess.run(["/bin/sh","-c",script],capture_output=True)
 # replace fixture root only on stdout (mktemp returns remote path)
 sys.stdout.buffer.write(p.stdout.replace(str(root).encode(),b"/sdcard"));sys.stderr.buffer.write(p.stderr);sys.exit(p.returncode)
if a[:2] in (["pull","-Z"],["push","-Z"]):
 mode=a[0]
 def remote(p):
  if not p.startswith("/sdcard/"): raise ValueError(p)
  q=root/p.removeprefix("/sdcard/")
  assert q.resolve().is_relative_to(root.resolve())
  return q
 src,dst=(remote(a[2]),Path(a[3])) if mode=="pull" else (Path(a[2]),remote(a[3]))
 if (mode=="pull" and os.environ.get("CORD_FIXTURE_SLOW")=="1") or (mode=="push" and os.environ.get("CORD_FIXTURE_STALL_PUSH")=="1"):
  with open(dst,"wb") as f:
   f.write(b"partial");f.flush();time.sleep(60)
 elif (mode=="push" and os.environ.get("CORD_FIXTURE_SLOW_PUSH")=="1") or (mode=="pull" and os.environ.get("CORD_FIXTURE_CHUNKED_PULL")=="1"):
  with open(src,"rb") as r,open(dst,"wb") as w:
   while True:
    block=r.read(256*1024)
    if not block: break
    w.write(block);w.flush();time.sleep(.35)
 elif mode=="pull" and os.environ.get("CORD_FIXTURE_DISCONNECT")=="1":
  dst.write_bytes(b"partial");print("device disconnected",file=sys.stderr);sys.exit(1)
 elif os.environ.get("CORD_FIXTURE_TRUNCATE")=="1":
  dst.write_bytes(src.read_bytes()[:3])
 else:
  shutil.copyfile(src,dst)
  if os.environ.get("CORD_FIXTURE_CORRUPT")=="1" and dst.stat().st_size>0:
   with open(dst,"r+b") as f:
    original=f.read(1);f.seek(0);f.write(bytes([original[0]^255]))
 print("1 file transferred")
 sys.exit(0)
sys.exit(3)
