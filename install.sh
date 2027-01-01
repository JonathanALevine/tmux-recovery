#!/bin/sh
# This complete installer is also embedded in both executables by Dune.
set -eu
exec python3 -I - "$@" <<'PYTHON'
from __future__ import annotations

import argparse, fcntl, hashlib, json, os, platform, re, shutil, subprocess, sys, tarfile, tempfile
from pathlib import Path

REPO = "JonathanALevine/tmux-recovery"
API = f"https://api.github.com/repos/{REPO}/releases/latest"
URL = f"https://github.com/{REPO}"
OX = "git+https://github.com/oxcaml/opam-repository.git#c2662be9bcad3875554acccff7bd1e3fe8cb57bc"
DEFAULT = "git+https://github.com/ocaml/opam-repository.git#112bb8313c7cf297f58fd62fe3ecab47898f39b3"
HOME = Path.home()
DATA = Path(os.environ.get("XDG_DATA_HOME") or HOME/".local/share")/"tmux-recovery"
BIN = DATA/"bin"
CURRENT = BIN/"current"
APP = "tmux-recovery"
EXES = (APP, APP+"-headless")

def require(ok:bool, message:str):
  if not ok: raise RuntimeError(message)

def output(*args, **kwargs) -> str: return subprocess.check_output(args, text=True, **kwargs).strip()

def run(*args, **kwargs): subprocess.run(args, check=True, stdin=subprocess.DEVNULL, **kwargs)

def version_number(value:str) -> tuple:
  require(bool(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value)), f"Invalid stable version {value!r}")
  return tuple(map(int, value.split(".")))

def latest() -> dict:
  result = json.loads(output("curl", "-qfsSL", "--proto", "=https", "--max-time", "30", "--retry", "2", API))
  require(result["draft"] is False and result["prerelease"] is False, "Expected a published stable release")
  require(result["tag_name"].startswith("v"), "Expected a v-prefixed tag")
  version_number(result["tag_name"][1:])
  return result

def installed() -> str|None:
  if not CURRENT.is_symlink():
    require(not CURRENT.exists(), f"Unexpected runtime directory at {CURRENT}")
    return None
  version = output(CURRENT/APP, "--version").split("+", 1)[0]
  require(version == os.readlink(CURRENT), "Installed version and runtime pointer disagree")
  return version

def binary_compatible() -> bool:
  if sys.platform != "linux": return False
  arch = platform.machine()
  libc, version = platform.libc_ver()
  minimum = {"x86_64":(2, 39), "aarch64":(2, 35)}
  if arch not in minimum or libc != "glibc" or not re.fullmatch(r"\d+\.\d+(?:\.\d+)*", version): return False
  if tuple(map(int, version.split(".")[:2])) < minimum[arch]: return False
  if arch == "aarch64": return True
  # OxCaml selects instruction sets when the compiler is built. Check every CPU before running the release archive.
  try: info = Path("/proc/cpuinfo").read_text()
  except OSError: return False
  flags = [set(line.split(":", 1)[1].split()) for line in info.splitlines() if line.startswith("flags") and ":" in line]
  required = {"avx2", "bmi1", "bmi2", "f16c", "fma", "pclmulqdq", "popcnt", "sse4_2"}
  return bool(flags) and all(required <= cpu and bool(cpu & {"abm", "lzcnt"}) for cpu in flags)

def download(release:dict, dest:Path):
  tag = release["tag_name"]
  arch = platform.machine()
  require(sys.platform == "linux" and arch in ("aarch64", "x86_64"), "No binary for this platform. Use --source.")
  package = f"{APP}-{tag}-linux-{arch}"
  name = package+".tar.gz"
  assets = {a["name"]:a for a in release["assets"]}
  for file in ("SHA256SUMS", name):
    asset = assets[file]
    run("curl", "-qfsSL", "--proto", "=https", "--max-time", "300", "--retry", "2", "-o", dest/file, f"{URL}/releases/download/{tag}/{file}")
    with (dest/file).open("rb") as stream:
      digest = hashlib.sha256()
      for block in iter(lambda: stream.read(1024*1024), b""): digest.update(block)
    require("sha256:"+digest.hexdigest() == asset["digest"], f"Release digest mismatch for {file}")
  require(f"{digest.hexdigest()}  {name}" in (dest/"SHA256SUMS").read_text().splitlines(), "Archive checksum mismatch")
  with tarfile.open(dest/name, "r:gz") as archive:
    for exe in EXES:
      member = archive.getmember(f"{package}/bin/{exe}")
      require(member.isfile(), f"Invalid archive entry for {exe}")
      with archive.extractfile(member) as src, (dest/exe).open("xb") as dst: shutil.copyfileobj(src, dst)
      (dest/exe).chmod(0o700)

def build(tag:str, dest:Path, switch:str|None):
  require(shutil.which("opam") and shutil.which("git"), "Building from source requires opam and git")
  src = dest/"src"
  env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
  for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "OPAMSWITCH", "DUNE_BUILD_DIR", "INSIDE_DUNE"): env.pop(key, None)
  run("git", "init", "-q", src, env=env)
  run("git", "fetch", "-q", "--depth=1", URL+".git", f"refs/tags/{tag}:refs/tags/{tag}", cwd=src, env=env)
  run("git", "checkout", "-q", "--detach", f"refs/tags/{tag}", cwd=src, env=env)
  if not switch:
    toolchain = DATA/"toolchain"
    toolchain.mkdir(exist_ok=True)
    if not (toolchain/"_opam").exists():
      run("opam", "init", "--bare", "--no-setup", "-y", cwd=toolchain, env=env)
      run("opam", "switch", "create", ".", "5.2.0+ox", "--repos", f"tr-ox={OX},tr-default={DEFAULT}", "-y", cwd=toolchain, env=env)
    env["OPAMSWITCH"] = str(toolchain)
    run("opam", "install", ".", "--deps-only", "--locked", "-y", cwd=src, env=env)
  else: env["OPAMSWITCH"] = switch
  run("opam", "exec", "--", "dune", "build", "@all", cwd=src, env=env)
  with tempfile.TemporaryDirectory(prefix="tr-test-", dir="/tmp") as tmp:
    env.pop("TMUX", None)
    env.pop("TMUX_PANE", None)
    env.update(TMUX_TMPDIR=tmp, XDG_STATE_HOME=tmp+"/state", XDG_DATA_HOME=tmp+"/data", XDG_RUNTIME_DIR=tmp+"/run", CODEX_HOME=tmp+"/codex")
    run("opam", "exec", "--", "dune", "runtest", "--force", "-j", "2", cwd=src, env=env)
  for exe, name in zip(EXES, ("main", "headless")):
    shutil.copyfile(src/"_build/default/bin"/(name+".exe"), dest/exe)
    (dest/exe).chmod(0o700)

def verify(folder:Path, version:str):
  for exe in EXES:
    actual = output(folder/exe, "--version").split("+", 1)[0]
    require(actual == version, f"Expected {exe} {version}, got {actual}")
    if sys.platform == "darwin": run("/usr/bin/codesign", "--verify", "--strict", folder/exe)

def launch_agents() -> list:
  if sys.platform != "darwin": return []
  # Keep the login-only restore agent untouched. Bootstrapping it would run restore.
  agents = []
  for kind in ("save", "autonomy"):
    label = f"org.tmux-recovery.{kind}"
    plist = HOME/"Library/LaunchAgents"/(label+".plist")
    if not plist.is_file() or str(CURRENT/APP) not in plist.read_text(): continue
    domain = f"gui/{os.getuid()}"
    info = subprocess.run(["launchctl", "print", f"{domain}/{label}"], capture_output=True, text=True)
    if info.returncode: continue
    state = next((line.strip() for line in info.stdout.splitlines() if line.strip().startswith("state = ")), "")
    require(state != "state = running", f"{label} is running. Retry after it finishes.")
    agents.append((domain, label, plist))
  return agents

def reload_agents(agents:list):
  for domain, label, plist in agents:
    job = f"{domain}/{label}"
    if subprocess.run(["launchctl", "print", job], capture_output=True).returncode == 0: run("launchctl", "bootout", job)
    run("launchctl", "bootstrap", domain, plist)

def entry_points() -> list:
  paths = os.get_exec_path()
  local = HOME/".local/bin"
  prefix = next((p for p in (local, HOME/"bin") if str(p) in paths), local)
  links = []
  for exe in EXES:
    path = prefix/exe
    if path.is_symlink() and os.readlink(path) == str(CURRENT/exe): continue
    require(not os.path.lexists(path), f"Refusing to replace {path}")
    links.append(path)
  return links

def activate(folder:Path, version:str, old:str|None, links:list):
  agents = launch_agents() if old else []
  created = []
  try:
    run(folder/APP, "service", "sync", "--json", stdout=subprocess.DEVNULL)
    verify(CURRENT, version)
    for path in links:
      path.parent.mkdir(exist_ok=True, parents=True)
      path.symlink_to(CURRENT/path.name)
      created.append(path)
    reload_agents(agents)
  except BaseException:
    for path in created: path.unlink()
    if CURRENT.is_symlink() and os.readlink(CURRENT) == version:
      if old:
        run(folder/APP, "service", "rollback")
        reload_agents(agents)
      else: CURRENT.unlink()
    raise

def install(release:dict, check:bool, source:bool):
  version = release["tag_name"][1:]
  old = installed()
  if old:
    base = old.split("-", 1)[0]
    if version_number(base) > version_number(version) or old == version:
      print(f"{APP} {old} is up to date.")
      return
  print(f"{APP} {old or 'not installed'} -> {version}", flush=True)
  if check: return
  require(shutil.which(os.getenv("TMUX_RECOVERY_TMUX") or "tmux") is not None, "Install tmux first")
  links = entry_points()
  folder = BIN/version
  require(not folder.is_symlink(), f"Unexpected symlink at {folder}")
  if not folder.exists():
    switch = os.getenv("TMUX_RECOVERY_OPAM_SWITCH")
    local = HOME/"dev"/APP
    if not switch and (local/"_opam").is_dir(): switch = str(local)
    with tempfile.TemporaryDirectory(prefix=".install-", dir=BIN) as tmp:
      work = Path(tmp)
      if source or not binary_compatible() or (switch and platform.machine() == "x86_64"):
        print(f"Building v{version} from source.", flush=True)
        build("v"+version, work, switch)
      else: download(release, work)
      verify(work, version)
      ready = work/"ready"
      ready.mkdir()
      for exe in EXES: (work/exe).rename(ready/exe)
      ready.rename(folder)
  else: verify(folder, version)
  activate(folder, version, old, links)
  print(f"Installed {APP} {version}.")
  resolved = shutil.which(APP)
  if not resolved or Path(resolved).resolve() != (CURRENT/APP).resolve(): print(f"Put {CURRENT} first in PATH to run {APP}.")

def main():
  parser = argparse.ArgumentParser(prog="tmux-recovery update")
  parser.add_argument("--check", action="store_true")
  parser.add_argument("--source", action="store_true")
  args = parser.parse_args()
  os.umask(0o077)
  require(DATA.is_absolute(), "XDG_DATA_HOME must be absolute")
  os.environ["XDG_DATA_HOME"] = str(DATA.parent)
  release = latest()
  if args.check: return install(release, True, args.source)
  BIN.mkdir(parents=True, exist_ok=True)
  with (BIN/"update.lock").open("a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    install(release, False, args.source)

if __name__ == "__main__":
  try: main()
  except (OSError, KeyError, ValueError, RuntimeError, subprocess.CalledProcessError, tarfile.TarError) as e:
    sys.exit(f"tmux-recovery update failed: {e}")
PYTHON
