from __future__ import annotations
import hashlib, io, json, os, subprocess, tarfile, tempfile, types, unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT/"install.sh"
SCRIPT = INSTALLER.read_text().split("<<'PYTHON'\n", 1)[1].rsplit("\nPYTHON", 1)[0]
RELEASE = {"draft":False, "prerelease":False, "tag_name":"v1.10.0"}

class UpdateTest(unittest.TestCase):
  def setUp(self):
    tmp = tempfile.TemporaryDirectory()
    self.addCleanup(tmp.cleanup)
    self.home = Path(tmp.name)
    env = patch.dict(os.environ, HOME=tmp.name, XDG_DATA_HOME=tmp.name+"/data", PATH=tmp.name+":"+os.environ["PATH"])
    env.start()
    self.addCleanup(env.stop)
    self.app = types.ModuleType("installer")
    exec(compile(SCRIPT, "install.sh", "exec"), self.app.__dict__)
    self.bin = self.app.BIN
    self.current = self.app.CURRENT

  def previous(self, version:str="1.9.0"):
    folder = self.bin/version
    folder.mkdir(parents=True)
    exe = folder/self.app.APP
    exe.write_text(f"#!/bin/sh\necho {version}+built-test\n")
    exe.chmod(0o700)
    self.current.symlink_to(version)

  def test_check_never_installs(self):
    curl = self.home/"curl"
    curl.write_text(f"#!/bin/sh\necho '{json.dumps(RELEASE)}'\n")
    curl.chmod(0o700)
    for args in (["sh", INSTALLER], [ROOT/"bin/headless.exe", "update"]):
      out = subprocess.check_output([*args, "--check"], text=True)
      self.assertIn("not installed -> 1.10.0", out)
      self.assertFalse(self.bin.exists())

  def test_stable_only(self):
    for fields in ({"draft":True}, {"prerelease":True}, {"tag_name":"v1.2.3-dev"}, {"tag_name":"v../bad"}, {"tag_name":"1.2.3"}):
      with patch.object(self.app, "output", return_value=json.dumps({**RELEASE, **fields})), self.assertRaises(RuntimeError): self.app.latest()

  def test_no_downgrade_or_rebuild(self):
    self.previous("1.10.0")
    with patch.object(self.app, "build") as build, patch.object(self.app, "activate") as activate:
      for tag in ("v1.10.0", "v1.9.0"): self.app.install({**RELEASE, "tag_name":tag}, False, True)
      build.assert_not_called()
      activate.assert_not_called()

  def test_failed_tests_preserve_current(self):
    self.previous()
    def fail_tests(*args, **kwargs):
      if "runtest" in args: raise subprocess.CalledProcessError(1, args)
    with patch.object(self.app, "run", side_effect=fail_tests) as run, patch("shutil.which", return_value="/fixture"):
      with patch.dict(os.environ, TMUX_RECOVERY_OPAM_SWITCH="fixture"), self.assertRaises(subprocess.CalledProcessError):
        self.app.install(RELEASE, False, True)
      self.assertIn("refs/tags/v1.10.0:refs/tags/v1.10.0", run.call_args_list[1].args)
      self.assertIn("runtest", run.call_args.args)
    self.assertEqual(os.readlink(self.current), "1.9.0")
    self.assertFalse((self.bin/"1.10.0").exists())

  def test_activation_failure_rolls_back(self):
    self.previous()
    def sync(*args, **kwargs):
      self.current.unlink()
      self.current.symlink_to("1.9.0" if "rollback" in args else "1.10.0")
    with patch.object(self.app, "run", side_effect=sync), patch.object(self.app, "verify"), patch.object(self.app, "launch_agents", return_value=[]):
      with patch.object(self.app, "reload_agents", side_effect=[RuntimeError("reload failed"), None]), self.assertRaises(RuntimeError):
        self.app.activate(self.bin/"1.10.0", "1.10.0", "1.9.0", [self.home/"tmux-recovery"])
    self.assertEqual(os.readlink(self.current), "1.9.0")
    self.assertFalse((self.home/"tmux-recovery").is_symlink())

  def test_linux_archive_compatibility(self):
    flags = "flags : avx2 bmi1 bmi2 f16c fma pclmulqdq popcnt sse4_2 abm"
    with patch("sys.platform", "linux"), patch("platform.machine", return_value="x86_64"), patch("platform.libc_ver", return_value=("glibc", "2.39")):
      with patch.object(Path, "read_text", return_value=flags): self.assertTrue(self.app.binary_compatible())
      for info in ("", flags.replace("bmi1", ""), flags.replace("abm", ""), flags+"\nflags : sse4_2"):
        with patch.object(Path, "read_text", return_value=info): self.assertFalse(self.app.binary_compatible())
      with patch("platform.libc_ver", return_value=("glibc", "2.28")), patch.object(Path, "read_text", return_value=flags):
        self.assertFalse(self.app.binary_compatible())
    with patch("sys.platform", "linux"), patch("platform.machine", return_value="aarch64"):
      with patch("platform.libc_ver", return_value=("glibc", "2.35")): self.assertTrue(self.app.binary_compatible())

  def test_arm_download_verifies_both_digests(self):
    package = "tmux-recovery-v1.10.0-linux-aarch64"
    archive, sums = self.home/(package+".tar.gz"), self.home/"SHA256SUMS"
    with tarfile.open(archive, "w:gz") as tar:
      for exe in self.app.EXES:
        entry = tarfile.TarInfo(f"{package}/bin/{exe}")
        entry.size = 4
        tar.addfile(entry, io.BytesIO(b"test"))
    def digest(path:Path): return hashlib.sha256(path.read_bytes()).hexdigest()
    sums.write_text(f"{digest(archive)}  {archive.name}\n")
    release = {**RELEASE, "assets":[{"name":p.name, "digest":"sha256:"+digest(p)} for p in (archive, sums)]}
    with patch.object(self.app, "run"), patch("sys.platform", "linux"), patch("platform.machine", return_value="aarch64"):
      for asset in release["assets"]:
        with patch.dict(asset, digest="sha256:bad"), self.assertRaisesRegex(RuntimeError, "digest mismatch"): self.app.download(release, self.home)
        self.assertFalse((self.home/self.app.APP).exists())
      self.app.download(release, self.home)
    for exe in self.app.EXES: self.assertEqual((self.home/exe).read_bytes(), b"test")

if __name__ == "__main__": unittest.main()
