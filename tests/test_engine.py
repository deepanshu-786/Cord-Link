import hashlib,json,os,subprocess,tempfile,unittest,signal,time
from pathlib import Path
ENGINE=os.environ.get("CORD_ENGINE",str(Path(__file__).parents[1]/"build/cord-engine"))
FAKE=str(Path(__file__).resolve().parent/"fake_adb.py")
class EngineTests(unittest.TestCase):
 def setUp(self):
  self.t=tempfile.TemporaryDirectory()
  self.base=Path(self.t.name);self.phone=self.base/"phone";self.phone.mkdir()
  self.mac=self.base/"mac";self.mac.mkdir()
  self.env=dict(os.environ,CORD_LINK_ADB=FAKE,CORD_FIXTURE_ROOT=str(self.phone))
 def tearDown(self): self.t.cleanup()
 def cmd(self,*a,ok=True,env=None):
  p=subprocess.run([ENGINE,*map(str,a)],capture_output=True,text=True,env=env or self.env,timeout=20)
  events=[json.loads(x) for x in p.stdout.splitlines()]
  self.assertEqual(p.returncode==0,ok,p.stdout+p.stderr)
  return events[-1]
 def test_usb_only(self):
  d=self.cmd("devices")["devices"]
  self.assertEqual([x["serial"] for x in d],["fixtureUSB"])
 def test_transport_child_exit_not_inherited_pipe(self):
  # A descendant may hold stdout open even after the invoked transport
  # exits. Cord Link must finish on that transport's exit, not daemon EOF.
  fake=self.base/"daemon-adb"
  fake.write_text("#!/bin/sh\nprintf 'List of devices attached\\nfixtureUSB device usb:1-1 model:Android_Test\\n'\n(sleep 4) &\nexit 0\n")
  fake.chmod(0o700)
  start=time.monotonic()
  reply=self.cmd("devices",env=dict(self.env,CORD_LINK_ADB=str(fake)))
  self.assertEqual(reply["devices"][0]["serial"],"fixtureUSB")
  self.assertLess(time.monotonic()-start,2.5)
 def test_listing_special_names(self):
  for n in ["hello world.txt","'quote.txt","new\nline.txt",".hidden"]:
   (self.phone/n).write_bytes(b"abc")
  (self.phone/"folder").mkdir()
  items=self.cmd("adb-list","fixtureUSB","/sdcard")["items"]
  self.assertEqual({i["name"] for i in items},{"hello world.txt","'quote.txt","new\nline.txt",".hidden","folder"})
  self.assertEqual(next(i["size"] for i in items if i["name"]=="'quote.txt"),3)
 def test_roundtrip_and_hash(self):
  src=self.mac/"data.bin";src.write_bytes(os.urandom(2*1024*1024))
  expected=hashlib.sha256(src.read_bytes()).hexdigest()
  target="/sdcard/name 'quoted'.bin"
  self.assertEqual(self.cmd("adb-push","fixtureUSB",src,target)["bytes"],src.stat().st_size)
  dst=self.mac/"download.bin"
  self.cmd("adb-pull","fixtureUSB",target,dst)
  self.assertEqual(hashlib.sha256(dst.read_bytes()).hexdigest(),expected)
  self.assertFalse(list(self.phone.glob(".cord-link-*")))
 def test_verified_copy_and_same_size_corruption(self):
  src=self.mac/"verified.bin";src.write_bytes(os.urandom(250000))
  env=dict(self.env,CORD_LINK_VERIFY_SHA256="1")
  self.cmd("adb-push","fixtureUSB",src,"/sdcard/verified.bin",env=env)
  dst=self.mac/"checked.bin"
  self.cmd("adb-pull","fixtureUSB","/sdcard/verified.bin",dst,env=env)
  self.assertEqual(dst.read_bytes(),src.read_bytes())
  bad=dict(env,CORD_FIXTURE_CORRUPT="1")
  err=self.cmd("adb-push","fixtureUSB",src,"/sdcard/bad.bin",env=bad,ok=False)
  self.assertIn("SHA-256 mismatch",err["message"])
  self.assertFalse((self.phone/"bad.bin").exists())
  err=self.cmd("adb-pull","fixtureUSB","/sdcard/verified.bin",self.mac/"bad.bin",env=bad,ok=False)
  self.assertIn("SHA-256 mismatch",err["message"])
  self.assertFalse((self.mac/"bad.bin").exists())
  self.assertFalse(list(self.phone.glob(".cord-link-*")))
  self.assertFalse(list(self.mac.glob(".cord-link-*")))
 def test_upload_reports_real_intermediate_progress(self):
  src=self.mac/"slow.bin";src.write_bytes(os.urandom(2*1024*1024))
  p=subprocess.run([ENGINE,"adb-push","fixtureUSB",str(src),"/sdcard/slow.bin"],capture_output=True,text=True,env=dict(self.env,CORD_FIXTURE_SLOW_PUSH="1"),timeout=20)
  self.assertEqual(p.returncode,0,p.stdout+p.stderr)
  events=[json.loads(line) for line in p.stdout.splitlines()]
  self.assertTrue(any(e["event"]=="progress" and 0<e["bytes"]<e["total"] for e in events),events)
  self.assertEqual((self.phone/"slow.bin").read_bytes(),src.read_bytes())
 def test_no_overwrite(self):
  x=self.mac/"asset.bin";x.write_bytes(b"new")
  (self.phone/"asset.bin").write_bytes(b"old")
  self.cmd("adb-push","fixtureUSB",x,"/sdcard/asset.bin",ok=False)
  self.assertEqual((self.phone/"asset.bin").read_bytes(),b"old")
  self.cmd("adb-pull","fixtureUSB","/sdcard/asset.bin",x,ok=False)
  self.assertEqual(x.read_bytes(),b"new")
 def test_truncated_download(self):
  (self.phone/"broken").write_bytes(b"123456")
  x=self.mac/"broken"
  self.cmd("adb-pull","fixtureUSB","/sdcard/broken",x,ok=False,env=dict(self.env,CORD_FIXTURE_TRUNCATE="1"))
  self.assertFalse(x.exists());self.assertFalse(list(self.mac.glob(".cord-link-*")))
 def test_remote_path_validation(self):
  self.cmd("adb-list","fixtureUSB","/data",ok=False)
  self.cmd("adb-list","fixtureUSB","/sdcard/../data",ok=False)
 def test_remote_root_alias_and_symlink_guards(self):
  self.cmd("adb-remove","fixtureUSB","/sdcard/","folder",ok=False)
  self.cmd("adb-remove","fixtureUSB","/sdcard//","folder",ok=False)
  self.assertTrue(self.phone.is_dir())
  self.cmd("adb-rename","fixtureUSB","/sdcard/","renamed",ok=False)
  outside=self.base/"outside";outside.mkdir()
  sentinel=outside/"sentinel.txt";sentinel.write_text("disposable fixture")
  (self.phone/"link").symlink_to(outside,target_is_directory=True)
  self.cmd("adb-list","fixtureUSB","/sdcard/link",ok=False)
  self.cmd("adb-remove","fixtureUSB","/sdcard/link/sentinel.txt","file",ok=False)
  self.cmd("adb-mkdir","fixtureUSB","/sdcard/link","new",ok=False)
  self.cmd("adb-rename","fixtureUSB","/sdcard/link/sentinel.txt","changed",ok=False)
  self.cmd("adb-pull","fixtureUSB","/sdcard/link/sentinel.txt",self.mac/"outside.txt",ok=False)
  source=self.mac/"upload.txt";source.write_text("test")
  self.cmd("adb-push","fixtureUSB",source,"/sdcard/link/new.txt",ok=False)
  self.assertEqual(sentinel.read_text(),"disposable fixture")
  self.assertEqual(list(outside.iterdir()),[sentinel])
  # In the real device /sdcard may itself be an alias; a trailing separator
  # and normal nested directory paths must still enumerate correctly.
  (self.phone/"normal").mkdir()
  (self.phone/"normal"/"ok").write_text("ok")
  items=self.cmd("adb-list","fixtureUSB","/sdcard/normal/")["items"]
  self.assertEqual([x["name"] for x in items],["ok"])
 def test_local_copy_size_integrity(self):
  src=self.phone/"blob";src.write_bytes(os.urandom(64*1024*1024))
  dst=self.mac/"blob";r=self.cmd("volume-pull",self.phone,src,dst)
  self.assertEqual(r["bytes"],src.stat().st_size)
  self.assertEqual(hashlib.sha256(src.read_bytes()).digest(),hashlib.sha256(dst.read_bytes()).digest())
  self.cmd("volume-pull",self.phone,src,dst,ok=False)
 def test_cancelled_download_no_partial_final(self):
  (self.phone/"large").write_bytes(b"x"*1024)
  dst=self.mac/"large"
  p=subprocess.Popen([ENGINE,"adb-pull","fixtureUSB","/sdcard/large",str(dst)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=dict(self.env,CORD_FIXTURE_SLOW="1"))
  try:
   deadline=time.monotonic()+5
   while not list(self.mac.glob(".cord-link-*")) and time.monotonic()<deadline: time.sleep(.02)
   self.assertTrue(list(self.mac.glob(".cord-link-*")))
   p.send_signal(signal.SIGTERM);out,err=p.communicate(timeout=8)
   self.assertEqual(p.returncode,130,out+err)
   self.assertFalse(dst.exists())
   self.assertFalse(list(self.mac.glob(".cord-link-*")))
  finally:
   if p.poll() is None: p.kill();p.wait()
 def test_stalled_transfers_exit_without_final_commit(self):
  data=self.phone/"source";data.write_bytes(b"x"*1024)
  dst=self.mac/"dest"
  err=self.cmd("adb-pull","fixtureUSB","/sdcard/source",dst,ok=False,env=dict(self.env,CORD_FIXTURE_SLOW="1",CORD_LINK_ADB_IDLE_SECONDS="1"))
  self.assertIn("Transfer stalled",err["message"])
  self.assertFalse(dst.exists());self.assertFalse(list(self.mac.glob(".cord-link-*")))
  src=self.mac/"source";src.write_bytes(b"y"*1024)
  err=self.cmd("adb-push","fixtureUSB",src,"/sdcard/dest",ok=False,env=dict(self.env,CORD_FIXTURE_STALL_PUSH="1",CORD_LINK_ADB_IDLE_SECONDS="1"))
  self.assertIn("Transfer stalled",err["message"])
  self.assertFalse((self.phone/"dest").exists());self.assertFalse(list(self.phone.glob(".cord-link-*")))
  self.assertEqual(src.read_bytes(),b"y"*1024)
 def test_idle_timeout_not_overall_transfer_limit(self):
  src=self.mac/"source";value=os.urandom(2*1024*1024);src.write_bytes(value)
  start=time.monotonic()
  self.cmd("adb-push","fixtureUSB",src,"/sdcard/slow",env=dict(self.env,CORD_FIXTURE_SLOW_PUSH="1",CORD_LINK_ADB_IDLE_SECONDS="1"))
  self.assertGreater(time.monotonic()-start,1)
  dst=self.mac/"dest"
  start=time.monotonic()
  self.cmd("adb-pull","fixtureUSB","/sdcard/slow",dst,env=dict(self.env,CORD_FIXTURE_CHUNKED_PULL="1",CORD_LINK_ADB_IDLE_SECONDS="1"))
  self.assertGreater(time.monotonic()-start,1)
  self.assertEqual(dst.read_bytes(),value)
 def test_disconnected_download_no_partial_final(self):
  (self.phone/"large").write_bytes(b"x"*1024)
  dst=self.mac/"large"
  self.cmd("adb-pull","fixtureUSB","/sdcard/large",dst,ok=False,env=dict(self.env,CORD_FIXTURE_DISCONNECT="1"))
  self.assertFalse(dst.exists());self.assertFalse(list(self.mac.glob(".cord-link-*")))
 def test_mkdir_and_rename_no_overwrite(self):
  self.assertEqual(self.cmd("adb-mkdir","fixtureUSB","/sdcard","new folder")["path"],"/sdcard/new folder")
  self.assertTrue((self.phone/"new folder").is_dir())
  self.cmd("adb-rename","fixtureUSB","/sdcard/new folder","renamed")
  self.assertTrue((self.phone/"renamed").is_dir())
  (self.phone/"existing").mkdir()
  self.cmd("adb-rename","fixtureUSB","/sdcard/renamed","existing",ok=False)
  self.assertTrue((self.phone/"renamed").is_dir())
 def test_storage_and_safe_removal(self):
  space=self.cmd("adb-storage","fixtureUSB","/sdcard")
  self.assertGreater(space["capacity"],0);self.assertGreaterEqual(space["available"],0)
  folder=self.phone/"test folder";folder.mkdir();f=folder/"test.txt";f.write_text("safe fixture")
  self.cmd("adb-remove","fixtureUSB","/sdcard/test folder","folder",ok=False)
  self.assertTrue(f.exists())
  self.cmd("adb-remove","fixtureUSB","/sdcard/test folder/test.txt","file")
  self.cmd("adb-remove","fixtureUSB","/sdcard/test folder","folder")
  self.assertFalse(folder.exists())
  self.cmd("adb-remove","fixtureUSB","/sdcard","folder",ok=False)
 def test_volume_outside_root(self):
  x=self.mac/"private";x.write_text("fixture")
  self.cmd("volume-list",self.phone,self.mac,ok=False)
  self.cmd("volume-pull",self.phone,x,self.base/"oops",ok=False)
 def test_symlink_not_followed(self):
  x=self.mac/"private";x.write_text("fixture")
  (self.phone/"link").symlink_to(x)
  listed=self.cmd("volume-list",self.phone,self.phone)["items"]
  self.assertFalse(any(i["name"]=="link" for i in listed))
  self.cmd("volume-pull",self.phone,self.phone/"link",self.base/"oops",ok=False)
if __name__=="__main__":unittest.main(verbosity=2)
