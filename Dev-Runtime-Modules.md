# Runtime modules

The package [`src/fsbpyr/runtime/`](https://github.com/devitops-com/fsbpyr/tree/v0.26.0/src/fsbpyr/runtime)
is the build-time side that obtains a runtime, caches it and cleans the cache. A runtime is
what every executable for one Python version and target has in common: the native stub (the
[launcher](Dev-Launcher) statically linked with CPython from python-build-standalone) and the
compiled standard library. This page explains what a runtime is, where its parts come from,
how it is cached, held and collected, and how the runtime embedded in a released fsbpyr differs
from a cached one; then it describes each module. `fsbpyr runtime build`, `fsbpyr runtime list`
and `fsbpyr cache gc` are implemented here (their command-line side is in `cli.py`,
[Build modules](Dev-Build-Modules)).

## What a runtime is

`registry.Runtime` holds one runtime:

| Field | Content |
|---|---|
| `tag` | the PBS distribution's Python tag and the target triple, `<tag>-<triple>`; it seeds every app's native cache generation |
| `runtime_id` | `cp<XY>-<triple>-<12 hex digits>`, with `-sanitized` for the test variant (below) |
| `python_version`, `hexversion`, `bytecode_magic` | of the PBS interpreter, from its `PYTHON.json` |
| `extension_suffixes` | the suffixes the PBS interpreter imports extension modules by, asked of the interpreter itself |
| `stub` | the linked launcher's bytes |
| `modules`, `files` | the standard library as payload specs ([Payload modules](Dev-Payload-Modules)), with the licence notices as files |
| `toolchain` | the first `--version` line of the clang and lld that linked the stub (information only) |
| `inputs` | the PBS release, name and SHA-256, the sysroot's identity and the layout version; every app records them in `build_info` as `runtime_inputs` |
| `components` | the versions of OpenSSL, SQLite, zlib, expat and libmpdec the interpreter reports; every app records them as `runtime_components` |
| `baseline` | the glibc baseline the stub is linked for: `2.34`, from the Debian 12 sysroot (`pins.DEFAULT_BASELINE`; the other baseline, `2.28`, serves builds for EL8, which this wiki does not cover yet) |

The runtime id is the first 12 hex digits of a SHA-256 over the launcher digest (the launcher's
sources and its compiler and linker flags, `stub.launcher_digest`), the PBS archive's name and
SHA-256, the sysroot's identity and `LAYOUT_VERSION` (9 in v0.26.0; the comment beside it lists
what each bump changed). A change to any of them gives a new id, so an old runtime is never
reused for new inputs. The clang and lld versions are not part of the id.

Every stub records the id it was linked as. `build_runtime` passes the id to `stub.build_stub`,
which compiles it in (`-DFSBPYR_RUNTIME_ID`, a define kept out of the flags the launcher digest
hashes, so the id does not depend on itself), and the launcher's `main.c` holds it as the string
`fsbpyr-stub-identity=<id>`, which LTO and stripping keep and nothing reads at run time.
`stub.stub_identity` reads it back out of a stub's bytes (`None` for a file without it). A build
that is handed a stub it did not link compares that id with the one it computes from its own
launcher sources, pins and sysroot, and refuses a stub whose id differs; in this release that
applies to the glibc 2.28 (EL8) stubs only, which this wiki does not cover yet. A stub from the
cache or from the running fsbpyr executable is not checked this way: the cache's runtime
directory is named by the id and its files are checked against `runtime.json`'s digests, and
`Runtime.from_executable` verifies the running executable's whole-file digest first.

## Where its parts come from

![Building a runtime: pins name the PBS archive and the Debian packages, which are downloaded, verified and extracted; clang and lld link the launcher sources against PBS's static libpython and the sysroot into the stub, with the runtime id compiled in; PBS's interpreter compiles the standard library; Runtime.save writes stub, stdlib.fsbp and runtime.json into runtimes/<id>](images/runtime-build.svg)

`registry.build_runtime(python)` does the whole job, cached under the runtime id; it is what
`fsbpyr runtime build --python X.Y [--clang PATH]` runs:

1. **Pins.** `pins.pin_for(python, host triple)` names the python-build-standalone archive (URL
   and SHA-256); `pins.sysroot_for(triple)` names the Debian packages of the glibc sysroot,
   before anything is downloaded. If `runtimes/<id>/runtime.json` exists already, the runtime
   is held and loaded instead.
2. **PBS.** `pbs.fetch` downloads the archive into `downloads/` (HTTPS only, checked against the
   pinned SHA-256 before it is renamed into place), extracts it with `tarfile`'s `data` filter
   into a staging directory, and renames that to `pbs/<name>`.
3. **Toolchain.** `toolchain.find_toolchain` finds a clang whose major version is at least the
   LLVM version of PBS's bitcode objects (read from `PYTHON.json`), with an `ld.lld` beside it,
   or checks the one given with `--clang`.
4. **Sysroot.** `sysroot.fetch_sysroot` downloads the pinned Debian 12 packages into
   `downloads/`, checks each against its SHA-256, extracts their `data.tar` members into
   `sysroots/<identity>`, and marks the tree complete with `.fsbpyr-sysroot`.
5. **Stub.** `stub.build_stub` copies the launcher's C sources out of the installed package and
   links them with clang (full LTO) and lld against PBS's `libpython.a`, the objects of the
   built-in extension modules that the archive lacks, PBS's static libraries and the sysroot,
   with the runtime id compiled in.
6. **Standard library.** `stdlib.fragment` compiles the standard library with PBS's own
   interpreter, finds the modules CPython imports at startup, and makes payload specs of
   modules, sources and data files; `notices.files` adds the licence notices.
7. **Save.** `Runtime.save` writes `stub`, `stdlib.fsbp` and `runtime.json` into a staging
   directory beside the target and renames it into place; then the new runtime is held.

[docs/performance.md, Building a runtime](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/docs/performance.md#building-a-runtime)
gives the cost of step 5. A test variant built with AddressSanitizer and
UndefinedBehaviorSanitizer (`sanitize=True`) has its own id with the suffix `-sanitized`; only
the tests build it.

## How it is cached

The tool's cache root is `$FSBPYR_CACHE_DIR`, else `${XDG_CACHE_HOME:-~/.cache}/fsbpyr` (a
relative `XDG_CACHE_HOME` is ignored). The home directory `~` is `$HOME` when that is an
absolute path; when `HOME` is unset, empty or relative it is the home directory of the user's
passwd entry, so a service started without `HOME` still finds the cache. With no absolute path
there either, `registry.cache_home` fails with
`cannot find the home directory; set HOME, XDG_CACHE_HOME or FSBPYR_CACHE_DIR`, and the
collection at a command's start (below) skips the cache. The boot code
(`native.home_directory`) and the launcher (`due.c`) find an app's cache root by the same rule
([Boot modules](Dev-Boot-Modules#native-code-and-the-cache)).

`registry.secure_directory` creates the cache root with mode 0700, or checks that it is owned
by the user, removes group and other permissions from it, and checks the whole way to it from
`/` with the same rule the app caches use (`gc.way_problem`: every directory on the way owned
by root or the user and writable by no other user unless sticky, symlinks root's or the
user's). A cached stub ends up inside every executable built from it, so a cache another user
could write to would let them plant code.

| Under the cache root | Content | Complete when it holds |
|---|---|---|
| `runtimes/<runtime id>/` | `stub` (mode 0755), `stdlib.fsbp`, `runtime.json` | `runtime.json` |
| `pbs/<archive name>/` | the extracted PBS distribution | `python/PYTHON.json` |
| `sysroots/<identity>/` | the extracted sysroot packages | `.fsbpyr-sysroot` |
| `downloads/` | PBS archives and the sysroots' packages | |
| `.fsbpyr-cache` | the marker that allows collection | |
| `.gc-tool`, `.trash-tool` | the collection's stamp and trash | |

`stdlib.fsbp` is a bare payload in the executable format (header, tables, blob data; no stub
and no trailer) with block packing off, so the zstd frames are kept as built and every app
build packs them into its own blocks. `runtime.json` records the fields above, the fsbpyr
version that built the runtime, and the integrity digests of `stub` and `stdlib.fsbp`.
`Runtime.load` refuses a runtime whose files are missing, whose layout version differs, or
whose files do not match those digests; a `runtime.json` without `baseline` counts as the
default, 2.34.

Each item (a runtime, a PBS distribution, a sysroot) is written into a staging directory and
renamed into place, so it appears complete or not at all; when two processes race, a complete
item that appeared first wins and is kept.

## Held and collected

The tool's cache follows the rules of the app caches' collector,
[`_fsbpyr_rt.gc`](Dev-Boot-Modules#gc), which `hold`, `collect` and `registry` import from
`src/fsbpyr/boot/_fsbpyr_rt/gc.py`: that module uses the standard library only, so the tool can
run it outside an executable.

- **Held.** `hold.hold(directory)` takes an item for the life of the process: it opens the
  item's `.lock`, holds it with a shared `flock`, and touches its modification time when it is
  a day old (or dated in the future), so the lock's time is when the item was last used. It
  also writes the marker into a root that holds nothing but fsbpyr's names (`gc.mark`). An
  item that was collected while the lock was waited for is reported as gone, and the caller
  makes it again; an item that cannot be locked (a read-only cache, a file system without
  locks) is used unheld. `build_runtime` and `find_runtime` hold the runtime they use,
  `pbs.fetch` the PBS distribution and `sysroot.fetch_sysroot` the sysroot; downloads are not
  held.
- **Collected.** `collect.collect_tool(root)` runs `gc.run` with the stamp `.gc-tool` and the
  trash `.trash-tool`. The app collector's are `.gc` and `.trash`: the tool's cache shares its
  root with the app cache of the fsbpyr executable itself, whose app name is `fsbpyr`, so
  `gc.py` counts the tool's names as its own too (`gc.TOOL`). Only a root with the marker is
  collected. Nothing the running fsbpyr builds with is removed (`collect.needed`: the runtime
  ids every pin gives, for each glibc baseline, sanitized ones included, the PBS names, the
  sysroot identities and their downloads). Every other item whose name is one fsbpyr gives is
  taken with an exclusive lock and renamed into the trash if nobody holds it and it was unused
  for 7 days, or, when the file system has less than 10% free, if nobody holds it at all;
  downloads go under the same rule, their modification time standing for their last use.
  Staging directories and partial downloads a day old are a killed process's and go too. The
  trash is emptied at the end.
- **When.** `fsbpyr build`, `fsbpyr inspect`, `fsbpyr runtime build` and `fsbpyr runtime list`
  call `collect.collect_when_due` at their start: it collects a day after the last run (an
  hour when the file system has less than 10% free, at once when the last run's stamp is in
  the future), and never when `FSBPYR_GC` is set. Its failure never stops the command
  (`cli._collect_when_due`): without a home directory, on a read-only file system or with a
  cache it may not write nothing is collected, and another `OSError` is printed.
  `fsbpyr cache gc` collects the tool's cache and then every app cache `collect.app_caches`
  finds, printing a report for each, and exits 1 if anything could not be removed.

## Embedded and cached runtimes

A released fsbpyr is itself a single-file executable built by fsbpyr: its stub and its
standard library are a runtime. `registry.running_executable` returns `/proc/self/exe` when
`_fsbpyr` is a built-in module, that is, when the code runs inside such an executable, and
`None` otherwise.

- **Embedded.** `Runtime.from_executable(path)` opens the executable with the payload reader,
  verifies its whole-file digest first (what goes into every app it builds must be what was
  built), and takes from it the stub prefix (the stub with its zero padding), the modules and
  files that belong to no distribution, minus the boot packages `_fsbpyr_boot` and
  `_fsbpyr_rt` (regenerated for every build), and the runtime's identity, suffixes, inputs and
  components from its `build_info`; its baseline is that of the pinned sysroot whose identity
  `runtime_inputs` names (the default for an identity no pin has). Stored zstd frames are copied
  verbatim and block members come back as content that the next build packs again: no
  compiler, no download, no cache.
- **Cached.** `find_runtime(python)` looks in `runtimes/` under the runtime id of the pin for
  this host, holds the directory and loads it. It never builds: without a cached runtime it
  fails with a message that names `fsbpyr runtime build --python X.Y` and the release binary,
  which carries its own.
- **Choice.** `select_runtime(python)` takes the embedded runtime when its Python version and
  its glibc baseline match, else the cache. `fsbpyr build` calls it with the Python fsbpyr
  itself runs on; a project that needs another Python is handed to the matching fsbpyr release
  ([Build modules](Dev-Build-Modules)). For the glibc 2.28 baseline it can also pair the
  embedded standard library with a separate stub (`stubs.py`), which serves builds for EL8 and
  is not covered here.
- **Listing.** `list_runtimes` (`fsbpyr runtime list`) gives the embedded runtime first, if
  any, then every runtime in the cache that has a `runtime.json`, each as its id, its Python
  version and its glibc baseline; the command prints one line per runtime,
  `<id>  Python <version>  glibc <baseline>`.

## Modules

### `pins`

[`src/fsbpyr/runtime/pins.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/pins.py)

The pinned inputs of every runtime. `PINS` lists one python-build-standalone archive per
Python version and target: CPython 3.12.15, 3.13.17, 3.14.9 and 3.15.1 for
`x86_64-unknown-linux-gnu` and `aarch64-unknown-linux-gnu`, release 20261021, flavour
`pgo+lto-full`, each with its SHA-256. `SYSROOTS` names, per target, the Debian 12 packages
whose glibc 2.36 the stub links against (`libc6`, `libc6-dev`, `libgcc-s1`, `libgcc-12-dev`,
`linux-libc-dev`), downloaded from Debian's own pool, each with its SHA-256; the apps are built
for glibc 2.34 (`manylinux` in the pin), the newest symbol version the stub needs. That is
`DEFAULT_BASELINE`, `"2.34"`; `BASELINES` lists it with `"2.28"`, whose sysroot pins
(`EL8_SYSROOTS`) serve builds for glibc 2.28 (EL8), which this wiki does not cover yet. The
triples and flavours are those of `targets.py`, and a test compares them (the comment above
`PINS`).

Classes:

- `PbsPin(python, version, release, triple, flavor, sha256)`: one PBS archive; properties
  `name` (`cpython-<version>+<release>-<triple>-<flavor>`) and `url`.
- `SysrootPin(name, glibc, manylinux, packages, packaging="deb", layout="multiarch")`: the
  packages of one sysroot, Debian packages in Debian's multiarch layout for the default pins
  (the other values of `packaging` and `layout` belong to the EL8 pins); `identity` is the name
  plus 12 hex digits of a digest over the packages' SHA-256 values, so a changed pin never
  reuses an old sysroot or runtime; `baseline` is the glibc the apps are built for, as a
  tuple.

Public functions:

- `pin_for(python, triple)`: the pin of a Python version for a target; `LookupError` for a
  target without pins, or a version without one (the message lists the supported ones).
- `sysroot_for(triple, baseline=DEFAULT_BASELINE)`: the sysroot pin of a target for a glibc
  baseline; `ValueError` for a baseline not in `BASELINES` (the message lists them) or a
  target without a pin.

Rules it enforces: only pinned versions, targets and baselines are built.

Imports: none inside fsbpyr.
Imported by: `fsbpyr.build`, `fsbpyr.config`, `fsbpyr.inspection`, `fsbpyr.natives`,
`fsbpyr.pyversion`, `fsbpyr.runtime.collect`, `fsbpyr.runtime.pbs`, `fsbpyr.runtime.registry`,
`fsbpyr.runtime.stubs`, `fsbpyr.runtime.sysroot`, `fsbpyr.system`.

### `pbs`

[`src/fsbpyr/runtime/pbs.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/pbs.py)

python-build-standalone distributions: verified download, safe extraction, and what the link
needs. `fetch` downloads an archive once into `downloads/`, checks a cached archive against its
pin again before it uses it, extracts it with `tarfile`'s `data` filter (zstd-compressed tar,
through `fsbpyr.compat`), and requires `python/PYTHON.json`. `download` retries after a network
failure (four attempts, pausing 2, 5 and 10 seconds), never after an HTTP error, writes a
`.part` file and renames it only once its SHA-256 matches. `PbsDist` reads the distribution's
`PYTHON.json`; `link_inputs` turns its build information into what the stub's link needs, and
the interpreter itself is asked for its extension suffixes and library versions.

Classes:

- `PbsError`: a download, verification or layout problem.
- `LinkInputs(libpython, extra_objects, static_libs, system_libs)`: what to link besides the
  launcher's own sources.
- `PbsDist(root, info)`: an extracted distribution (the directory holding `PYTHON.json`), with
  `load(root)` and the properties `version`, `python`, `tag`, `triple`, `hexversion`,
  `bytecode_magic`, `llvm_major` (from `object_file_format`; a flavour whose objects are not
  LLVM bitcode is a `PbsError`), `interpreter`, `stdlib` and `include`; `builtin_modules()`
  lists the modules of the inittab that PBS compiled into libpython.

Public functions:

- `link_inputs(dist, archive_members)`: `libpython.a`, the object files of built-in extension
  modules that are not members of the archive, the static libraries they link, the system
  libraries, and PBS's `libzstd.a` when the archive has it (the launcher decodes zstd itself,
  and 3.12 and 3.13 have no `_zstd` module that would name it).
- `component_versions(interpreter)`: OpenSSL, SQLite, zlib, expat and libmpdec versions, as the
  interpreter reports them (run with `-I -c`, 60 s timeout).
- `extension_suffixes(interpreter)`: `importlib.machinery.EXTENSION_SUFFIXES` of the
  interpreter, in its order; the docstring explains why `PYTHON.json`'s list is not used.
- `sha256_of(path)`: a file's SHA-256, read 1 MiB at a time.
- `download(url, sha256, target)`: the verified, atomic download above.
- `fetch(pin, cache)`: download (once), verify, extract and hold the pinned distribution.

Rules it enforces: only `https://` URLs are downloaded; a download or a cached archive that does
not match the pinned SHA-256 is refused; the archive must contain `python/PYTHON.json`;
extraction applies the standard library's `data` filter.

Imports: `fsbpyr.compat`, `fsbpyr.runtime.hold`, `fsbpyr.runtime.pins` (all top).
Imported by: `fsbpyr.build`, `fsbpyr.cli`, `fsbpyr.runtime.notices`, `fsbpyr.runtime.registry`,
`fsbpyr.runtime.stdlib`, `fsbpyr.runtime.stub`, `fsbpyr.runtime.sysroot`.

### `toolchain`

[`src/fsbpyr/runtime/toolchain.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/toolchain.py)

Finds a clang and lld able to link PBS's static libpython, whose objects are LLVM bitcode. The
search tries `clang-N` to `clang-(N+9)` and then `clang` on `PATH`, where N is the LLVM major of
the PBS objects, and takes the first whose `--version` reports a major of at least N and that
has `ld.lld-<major>` or `ld.lld` on `PATH` or in its own directory. A clang given with
`--clang` is checked the same way.

Classes:

- `ToolchainError`: no suitable compiler or linker; the message suggests installing LLVM N or
  passing `--clang`.
- `Toolchain(clang, lld, major, sysroot=None)`: the programs, and the sysroot to link against
  (filled in by `build_runtime`).

Public functions:

- `clang_major(version_text)`: the major version in `clang --version` output, or `None`.
- `find_toolchain(min_major, explicit=None, search_path=None)`: the search above.
- `describe(toolchain)`: the first `--version` line of clang and of lld, for `runtime.json`.

Rules it enforces: clang at least as new as the LLVM that produced the bitcode, with a matching
lld.

Imports: none inside fsbpyr.
Imported by: `fsbpyr.cli`, `fsbpyr.runtime.registry`, `fsbpyr.runtime.stub`.

### `sysroot`

[`src/fsbpyr/runtime/sysroot.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/sysroot.py)

The glibc sysroot the stub links against, so that the stub depends on the pinned Debian 12
glibc rather than the build host's (the module docstring: linking against the host's glibc
ties every app to it). The sysroot is extracted from the pinned packages, needs no container,
and the same pins always give the same tree. Each package is read once and checked against its
SHA-256, so what is verified is what gets extracted; Debian's absolute symlinks are rewritten
relative to the sysroot before the standard library's `data` filter is applied. The app build
uses the same sysroot when dependencies built from their sdists on the build host need a newer
glibc than the baseline: `build_flags` points the host's C compiler at it to build them again
(`build.rebuild_on_baseline`). The module also extracts and lays out the EL8 sysroot from its
RPM packages (`extract_rpm`, through `rpm.py`, and the `layout` argument of `build_flags`),
which serves builds for glibc 2.28 (EL8), not covered by this wiki yet.

Classes:

- `SysrootError`: the sysroot cannot be downloaded or extracted.

Public functions:

- `extract_deb(data, target, name)`: extract the `data.tar` member of a Debian package (an `ar`
  archive) into `target`.
- `extract_rpm(data, target, name)`: the same for an RPM package (EL8 sysroot only).
- `fetch_sysroot(pin, cache)`: download (once), verify, extract into
  `sysroots/<identity>`, write `.fsbpyr-sysroot` last, rename into place, and hold.
- `build_flags(root, env, layout="multiarch")`: `CFLAGS` and `LDFLAGS` that point gcc or clang
  at the sysroot, in Debian's multiarch layout by default, followed by the environment's own;
  not `CC` (build probes run it as a bare command) and not C++ (the sysroot has no
  libstdc++).

Rules it enforces: every package matches its pinned SHA-256; a package without a data archive
is an error; symlinks cannot point outside the sysroot; a sysroot without `.fsbpyr-sysroot` is
incomplete.

Imports: `fsbpyr.targets`, `fsbpyr.runtime.ar`, `fsbpyr.runtime.rpm`, `fsbpyr.runtime.hold`,
`fsbpyr.runtime.pbs`, `fsbpyr.runtime.pins` (all top).
Imported by: `fsbpyr.build`, `fsbpyr.cli`, `fsbpyr.runtime.registry`.

### `ar`

[`src/fsbpyr/runtime/ar.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/ar.py)

A reader of Unix `ar` archives in the GNU long-name variant that llvm-ar writes. `stub` uses it
to list the members of PBS's `libpython.a` (so that only the built-in modules' objects missing
from it are added to the link), and `sysroot` to take the `data.tar` member out of a `.deb`.
The symbol tables (`/`, `/SYM64/`) are skipped and the long-name table (`//`) resolves names.

Classes:

- `ArError` (a `ValueError`): not a readable ar archive.

Public functions:

- `members(path)`: the regular members' names, in archive order.
- `read(path)`: `(name, content)` of the regular members.
- `parse(data, label)`: the same for an archive held in memory.

Rules it enforces: the archive magic, well-formed member headers (the terminator, a decimal
size), members inside the archive, valid long-name references, UTF-8 names.

Imports: none inside fsbpyr.
Imported by: `fsbpyr.runtime.stub`, `fsbpyr.runtime.sysroot`.

### `stub`

[`src/fsbpyr/runtime/stub.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/stub.py)

Compiles the launcher and statically links it against a PBS distribution. The launcher's files
(`LAUNCHER_FILES`: the C sources listed in `LAUNCHER_SOURCES`, ten files, their headers and the
vendored zstd headers) are read through `importlib.resources`, because they may live inside an
fsbpyr executable, and written into a temporary directory; clang runs there on relative paths,
and `-ffile-prefix-map` maps the PBS and sysroot directories to fixed names, so that neither the
temporary directory nor the cache's location reaches the binary. The fixed flags
(`COMPILE_FLAGS`, `LINK_FLAGS`) build with full LTO, stack protection and `_FORTIFY_SOURCE`,
warn about variable-length arrays (`-Wvla`) and stack frames over 8192 bytes
(`-Wframe-larger-than=8192`), and link with a non-executable stack, `-z relro -z now` and
stripping; they export only the `Py*` and `_Py*` symbols that extension modules link against,
link libgcc statically, and wrap `hypot` and `_dl_find_object` (in `glibc.c`) to keep the stub
within the glibc baseline. The bytecode magic is compiled in (`-DFSBPYR_BYTECODE_MAGIC`), and
so is the runtime id the stub is linked as (`-DFSBPYR_RUNTIME_ID`, see
[What a runtime is](#what-a-runtime-is)), which is not one of the fixed flags and so not part of
the launcher digest. On aarch64 clang's compiler-rt builtins are linked for the outlined atomics
PBS's objects call.

Classes:

- `StubBuildError`: the compiler or linker failed, or a stack frame is over the limit.

Public functions:

- `compile_flags(sanitize=False)` and `link_flags(sanitize=False)`: the fixed flags; the
  sanitized variant drops `-O2`, LTO, `_FORTIFY_SOURCE` and stripping, and adds `-O1`, ASan,
  UBSan (every undefined behaviour fatal), frame pointers and `-g`.
- `outlined_atomics(toolchain, triple)`: the compiler-rt builtins library on aarch64 (a
  `StubBuildError` naming `libclang-rt-<N>-dev` when clang has none), `None` on x86-64.
- `launcher_digest(sanitize=False)`: SHA-256 over every launcher file and the flags; part of
  the runtime id.
- `stub_identity(data)`: the runtime id a stub's bytes record (the text between
  `IDENTITY_MARKER`, `fsbpyr-stub-identity=`, and the next NUL), or `None` for a file that
  records none.
- `stub_command(dist, inputs, toolchain, sources, out, sanitize=False, atomics=None,
  identity=None)`: the clang command line; `identity` adds the `FSBPYR_RUNTIME_ID` define.
- `build_stub(dist, toolchain, out, sanitize=False, identity=None)`: link the stub into `out`,
  recording `identity`; returns every line the compiler and linker printed, which
  `build_runtime` shows. Without `identity` the launcher's own default, `none`, is recorded.

Rules it enforces: a failed link, or any "stack frame size" warning (LTO sizes frames again at
the link, where only a warning reports it), is a `StubBuildError`.

Imports: `fsbpyr.runtime.ar`, `fsbpyr.runtime.pbs`, `fsbpyr.runtime.toolchain` (all top).
Imported by: `fsbpyr.cli`, `fsbpyr.runtime.registry`, `fsbpyr.runtime.stubs`.

### `stdlib`

[`src/fsbpyr/runtime/stdlib.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/stdlib.py)

Selects the standard library, compiles it with the target interpreter and finds the startup
modules. Everything under PBS's stdlib directory is taken except the directories in
`EXCLUDED_DIRS` (`test`, `idlelib`, `tkinter`, `turtledemo`, `ensurepip`, `__pycache__`,
`site-packages`, `lib-dynload`, `__phello__`) and `config-*`; `.py` files with valid module
names become modules, other files resources. The startup modules are those CPython imports
during initialization (`-X importtime` of an empty run) that are neither built-in nor frozen;
they get the STARTUP flag, which makes the launcher put them in CPython's frozen-module table,
and a `<frozen NAME>` file name. Compilation runs PBS's own interpreter (`-I -S`) in up to
`THREADS` worker processes, each given every `THREADS`-th file, so the bytecode is that of the
exact target CPython; the marshalled code is then canonicalized (`fsbpyr.bytecode`) and
compressed, on a worker pool when there are many modules. A file that does not compile for
this Python version is kept as a plain resource, with a warning.

Classes:

- `StdlibError`: the standard library could not be compiled or analysed.
- `StdlibTree(modules, resources)`: `(name, relative path, is package)` of each module, and the
  relative paths of the other files.

Public functions:

- `collect(stdlib)`: the `StdlibTree` of a stdlib directory.
- `parse_importtime(stderr)`: the module names in `-X importtime` output, without its header
  line.
- `decode_compiled(stream, rels)`: the compile worker's output (a length word and marshal data
  per file, or a failure marker) as a mapping.
- `compile_files(interpreter, root, rels, filenames=None, warn=None)`: marshalled code of each
  file compiled by `interpreter`, in the order given; what the workers print goes to `warn`.
- `startup_names(interpreter)`: the startup modules.
- `fragment(dist, warn=...)`: the standard library as `Module`s (code with `Blob.code`, source
  with `Blob.zstd`) and `File`s (each module's source as a SOURCE file, other files as
  RESOURCE).

Rules it enforces: every startup module must be in the selection, else `StdlibError`; a worker
that fails, or output that is truncated or has trailing bytes, is an error.

Imports: `fsbpyr.bytecode`, `fsbpyr.compiler`, `fsbpyr.payload.format`, `fsbpyr.payload.spec`,
`fsbpyr.runtime.pbs` (all top).
Imported by: `fsbpyr.cli`, `fsbpyr.runtime.registry`.

### `notices` and `licenses/`

[`src/fsbpyr/runtime/notices.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/notices.py),
[`src/fsbpyr/runtime/licenses/`](https://github.com/devitops-com/fsbpyr/tree/v0.26.0/src/fsbpyr/runtime/licenses)

The third-party licence notices of what a runtime links. The names come from `PYTHON.json`:
the distribution's own licence and the `license_paths` of every built-in module's libraries.
Each is taken from PBS's `licenses/` directory; where PBS ships none, fsbpyr supplies the text
for zstd (from `launcher/vendor/zstd/LICENSE`) and HACL\* (from `runtime/licenses/`).
`LICENSE.zlib-ng.txt` is left out (`NOT_LINKED`): the comment explains that `libz.a` is classic
zlib. The HACL\* text is added whenever a built-in module's objects come from HACL\*, which
carries no licence entry of its own. With fsbpyr's own `LICENSE` (from the installed
distribution, else the source checkout) the texts become RESOURCE files under
`_fsbpyr_licenses/` in the standard-library fragment, and so in every app, where
`fsbpyr inspect --licenses` reads them (`licensing.py`).

The data directory `licenses/` holds one file, `LICENSE.hacl.txt`, the MIT licence of HACL\*.

Classes:

- `Notices(texts, unshipped)`: file name to text, and the names PBS lists but does not ship.

Public functions:

- `collect(dist)`: the `Notices` of a distribution.
- `files(dist)`: the notices and fsbpyr's `LICENSE.fsbpyr.txt` as `File`s under
  `_fsbpyr_licenses/`.

Rules it enforces: fsbpyr's own licence must be found, else `PbsError`.

Imports: `fsbpyr.payload.format`, `fsbpyr.payload.spec`, `fsbpyr.runtime.pbs` (all top).
Imported by: `fsbpyr.licensing`, `fsbpyr.runtime.registry`.

### `registry`

[`src/fsbpyr/runtime/registry.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/registry.py)

The runtime cache: build, save, load, locate and list runtimes, and the tool's cache root with
its checks. Everything in [What a runtime is](#what-a-runtime-is),
[How it is cached](#how-it-is-cached) and [Embedded and cached runtimes](#embedded-and-cached-runtimes)
above is implemented here. `BOOT_PACKAGES` (`_fsbpyr_boot`, `_fsbpyr_rt`) names the boot code
that every build regenerates and that is never runtime content.

Classes:

- `RuntimeCacheError`: no usable runtime (missing, incomplete, of an old layout, corrupt, or a
  cache directory that fails the checks).
- `Runtime`: the dataclass above, with `save(directory)`, `load(directory)` and
  `from_executable(path)`.

Public functions:

- `check_owner(path, owner, euid)`: refuse a directory owned by another user.
- `secure_directory(path)`: create or verify a cache directory (mode 0700, owned by the user,
  no group or other permissions, the way from `/` trusted, a symlink at `path` root's or the
  user's).
- `cache_home()`: `${XDG_CACHE_HOME:-~/.cache}`, with `~` found as described in
  [How it is cached](#how-it-is-cached).
- `cache_root()`: `$FSBPYR_CACHE_DIR`, else `cache_home()/fsbpyr`.
- `host_triple()`: the host target's triple, or `RuntimeCacheError` on an unsupported host.
- `runtime_id(pin, sanitize=False, baseline=DEFAULT_BASELINE)`: the id above, over the sysroot
  pin of `baseline`.
- `runtime_inputs(pin, baseline=DEFAULT_BASELINE)`: the `runtime_inputs` record.
- `running_executable()`: `/proc/self/exe` inside an fsbpyr executable, else `None`.
- `select_runtime(python, cache=None, baseline=DEFAULT_BASELINE)`: the embedded runtime if its
  Python and baseline match, else `find_runtime`.
- `find_runtime(python, cache=None, sanitize=False, baseline=DEFAULT_BASELINE)`: the cached
  runtime, held and loaded.
- `build_runtime(python, cache=None, clang=None, log=print, sanitize=False,
  baseline=DEFAULT_BASELINE)`: the steps above.
- `list_runtimes(cache=None)`: `(runtime id, Python version, glibc baseline)` of the embedded
  and the cached runtimes.

The `baseline` arguments other than the default serve builds for glibc 2.28 (EL8), which this
wiki does not cover yet.

Rules it enforces: the cache directory checks; a runtime's files must match the digests in its
`runtime.json` and its layout version must be the current one; an embedded runtime is taken
only from an executable that passes its integrity check, has the current format version and
records its runtime.

Imports: `fsbpyr`, `fsbpyr.targets`, `fsbpyr.boot._fsbpyr_rt.gc`, `fsbpyr.payload.convert`,
`fsbpyr.payload.format`, `fsbpyr.payload.reader`, `fsbpyr.payload.spec`,
`fsbpyr.payload.writer`, `fsbpyr.runtime.notices`, `fsbpyr.runtime.pbs`, `fsbpyr.runtime.pins`,
`fsbpyr.runtime.stdlib`, `fsbpyr.runtime.stub`, `fsbpyr.runtime.sysroot`,
`fsbpyr.runtime.hold`, `fsbpyr.runtime.toolchain` (all top); `fsbpyr.runtime.stubs` (lazy).
Imported by: `fsbpyr.assemble`, `fsbpyr.build`, `fsbpyr.cli`, `fsbpyr.dispatch`,
`fsbpyr.runtime.collect`, `fsbpyr.runtime.stubs`.

### `hold`

[`src/fsbpyr/runtime/hold.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/hold.py)

Marks items of the tool's cache as in use, as described in [Held and collected](#held-and-collected).
The locks are kept in a module-level table until the process ends; a second `hold` of the same
item in the process returns at once.

Public functions:

- `hold(directory)`: take `<root>/<kind>/<name>` for this process; `False` if it is gone or was
  collected while the lock was waited for.

Rules it enforces: the lock file is opened without following symlinks; an item renamed away
while the lock was waited for (the lock path no longer names the locked file) is not taken.

Imports: `fsbpyr.boot._fsbpyr_rt.gc` (top).
Imported by: `fsbpyr.runtime.pbs`, `fsbpyr.runtime.registry`, `fsbpyr.runtime.sysroot`.

### `collect`

[`src/fsbpyr/runtime/collect.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/collect.py)

Collects the tool's cache under the app collector's rules, finds the app caches for
`fsbpyr cache gc`, and decides when a collection is due, as described in
[Held and collected](#held-and-collected). `NAMES` holds, per subtree, a pattern of the names
fsbpyr gives (runtime ids, PBS names, sysroot identities, archive, package and partial download
names); nothing else there is ever removed, since a directory of the user's may hold nothing
but names like fsbpyr's and so be marked.

Public functions:

- `needed()`: what the running fsbpyr builds with, by subtree; never collected.
- `collect_tool(root, now=None, pressure=None)`: one collection of the tool's cache; returns
  a `gc.Report`.
- `app_caches()`: directories in `${XDG_CACHE_HOME:-~/.cache}` that have the marker, or that
  may be given it (`gc.mark`: a cache an app of an earlier version made), owned by the user
  and on a trusted way, plus `$FSBPYR_CACHE_DIR` if it has the marker.
- `collect_when_due(root)`: the daily check at a command's start.

Rules it enforces: only marked roots, only names fsbpyr gives, only directories and files the
user owns, never what `needed()` lists, never an item someone holds.

Imports: `fsbpyr.targets`, `fsbpyr.boot._fsbpyr_rt.gc`, `fsbpyr.runtime.pins`,
`fsbpyr.runtime.registry` (all top).
Imported by: `fsbpyr.cli`.

### `rpm` and `stubs`

[`src/fsbpyr/runtime/rpm.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/rpm.py),
[`src/fsbpyr/runtime/stubs.py`](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/src/fsbpyr/runtime/stubs.py)

Both serve builds for glibc 2.28 (EL8), which this wiki does not cover yet.

## Tests

The package's tests are in
[`tests/unit/runtime/`](https://github.com/devitops-com/fsbpyr/tree/v0.26.0/tests/unit/runtime);
[Testing](Dev-Testing) describes the suite.

## See also

- [Launcher](Dev-Launcher): the C program the stub is.
- [Payload modules](Dev-Payload-Modules): the format of `stdlib.fsbp` and of the executables a
  runtime is read from.
- [Boot modules](Dev-Boot-Modules): the collector that `hold` and `collect` share with every
  app.
- [Compatibility](Dev-Compatibility): what the glibc baseline means for the targets.
