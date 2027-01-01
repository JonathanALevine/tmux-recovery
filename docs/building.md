# Building from source

The installer uses verified Linux binaries on compatible x86-64 and ARM64
systems. On macOS or older Linux systems it builds from source. To build
an available update locally, run `tmux-recovery update --source`. For a first
install from a clone, run `sh install.sh --source` to install the latest release.

The Linux archives target Ubuntu 24.04 (x86-64) and Ubuntu 22.04 (ARM64).
The x86-64 build requires a recent CPU
with AVX2, BMI1, BMI2 and related instructions. The installer checks the CPU
and glibc before choosing an archive. If you installed v0.5.0 from source on
an older CPU, use `tmux-recovery update --source` for the next upgrade.

Source builds need Git, opam, a C toolchain, pkg-config, SQLite development
headers, Python 3, curl, tmux, ps, and lsof. On macOS, install the Xcode
Command Line Tools and run `brew install tmux opam pkg-config`. On Debian
or Ubuntu, install `build-essential git opam pkg-config libsqlite3-dev
python3 curl tmux procps lsof`.

## Development checkout

The TUI uses the public OxCaml 5.2 toolchain required by `Bonsai_term`.
Use the same repository revisions and dependency lock as the release builds.
Newer OxCaml package patches can require a different compiler.

```sh
git clone https://github.com/JonathanALevine/tmux-recovery.git
cd tmux-recovery

opam init -y --bare
ox=git+https://github.com/oxcaml/opam-repository.git#c2662be9bcad3875554acccff7bd1e3fe8cb57bc
default=git+https://github.com/ocaml/opam-repository.git#112bb8313c7cf297f58fd62fe3ecab47898f39b3
opam switch create . 5.2.0+ox --repos "tr-ox=$ox,tr-default=$default"
opam install . --deps-only --with-test --locked -y
```

```sh
opam exec -- dune build @all
opam exec -- dune runtest --force
opam exec -- dune exec bin/main.exe
```

The updater builds a detached copy of the published tag, separate from
your checkout. It can use an existing local switch in
`~/dev/tmux-recovery`. Set `TMUX_RECOVERY_OPAM_SWITCH` to select a
prepared switch explicitly. Otherwise it creates a dedicated switch in
`$XDG_DATA_HOME/tmux-recovery/toolchain` with the pinned repositories
above. A prepared switch must already have the build and test dependencies.
