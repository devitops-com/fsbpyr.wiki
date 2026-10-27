# Troubleshooting

What you may see when building or running an app, why, and what to do. Most rows come from
fsbpyr's [compatibility notes](Dev-Compatibility); the rest from running the
[corpus examples](User-Examples).

## At build time

| Symptom | Cause | Fix |
|---|---|---|
| `native files need libraries that are neither bundled nor standard system libraries: ... needs libX.so.N` | A native file links a library no wheel bundles | Add the line the build prints, `allow-system-libs = [...]`, if the target provides it; or bundle it (`auditwheel repair`) ([Settings](User-Settings#allow-system-libs)) |
| `smoke test of the new ... failed`, ending in `_fsbpyr.CacheError: cannot extract native code for <pkg> ... No such file or directory: '.../site/<pkg2>/<file>'; set FSBPYR_CACHE_DIR to a writable directory` | A package compiled to native code (mypyc, as black's) reads a data file next to its `__file__`; the file is not in the cache | Add the package named in the path (`<pkg2>`) to `fs-packages`; the cache directory is not at fault ([example](User-Examples#6-a-developer-tool-compiled-with-mypyc-black)) |
| `smoke test of the new ... failed` with `NotADirectoryError` on a path below the executable | A package reads files next to its `__file__` at import time | `--fs-package <package>` |
| `warning: these may start helper interpreters through sys.executable: ...` | A dependency may start Python helper processes | If the app uses that feature, build with `--interpreter-reexec` ([Settings](User-Settings#interpreter-reexec)) |
| `this project builds with Python X.Y, and this fsbpyr (..., a developer build) ...` | A source-built fsbpyr never downloads a variant for another Python | Build that variant from the checkout (`make build PYTHON=X.Y`), or use a released fsbpyr |
| `...: uv failed (exit ...)`, and uv's output says a dependency `doesn't have a source distribution or wheel for the current platform` (often on 3.15) | A dependency publishes nothing for this Python and glibc 2.34 | Build for 3.14 (`--python 3.14`) ([Python 3.15](User-Building#which-python)) |
| `built on this host from sdists, not reproducible elsewhere: ...` | Those distributions had no usable wheel, so uv built them here | Information only: the build machine needed their compilers and headers. `--strict` does not fail on it |
| A warning that a native file needs a newer `GLIBC`, `GLIBCXX`, `CXXABI`, `GCC` or `ZLIB` than `manylinux_2_34` | The file needs more than `manylinux_2_34` systems provide: usually a dependency built from source on this machine | Use a `manylinux_2_34` wheel of it (for example built with cibuildwheel), or deploy only to newer systems |
| `unknown [tool.fsbpyr] key ...; supported: ...` | A typo or an option that exists only on the command line (`offline`, `hints`, `smoke`) | Use a key from [the list](User-Settings#every-key) |
| `best-compression and fast-compression exclude each other` | Both set | Keep one |
| A build with `--strict` exits 1 listing warnings | `--strict` turns warnings, and an unlocked build, into errors | Fix the warnings, lock the project (`uv lock`), or build without `--strict` |
| `command X skipped: not in the executable: x.py:3: import requests. declare it in requirements.txt, or in a '# /// script' block of the script ...` | A script imports something that neither the directory, its dependencies nor the standard library provides | Declare the dependency (`requirements.txt`, a PEP 723 block); with a venv beside the scripts, the warning gives the `uv pip freeze` line that declares what it holds ([Scripts and tools](User-Scripts#imports-are-checked)) |
| `<name>: no command can run in the executable, each imports what it does not hold` | Every script command was skipped by the import check (for a single script, its one command) | Declare the dependencies, as in the row above |
| `smoke test of the new ... failed`, ending in `ModuleNotFoundError: No module named 'x'` | The project imports a package it does not declare in its dependencies | Add it to `[project.dependencies]` and lock again (`uv lock`) |
| `... import cgi. cgi was removed in Python 3.13; build with --python 3.12` | The script uses a standard library module that the build's Python removed | Build with the `--python` it names, or port the script |
| `x.py is not packaged: git does not track it; ...` | In a git work tree only tracked Python files are packaged | `git add` the file, or ignore it if it must stay out (a `secrets.py`) |
| `x.py:4: reads a file next to its own __file__, which is read next to the executable ...` | A script reads a data file beside itself; the executable holds only Python files | Deploy the file beside the executable ([Scripts and tools](User-Scripts#files-next-to-a-script)) |
| `cannot link command 'x': .../dist/x exists and is not a symlink; remove it or build with another -o` | A regular file or directory is where a command's link must go | Move it away, or build to another `-o`; the build replaces only symlinks |
| `poetry.lock is out of date: its content hash is not pyproject.toml's ...` (or `pdm.lock`), or `Pipfile.lock is out of date: its _meta hash is not the Pipfile's ...` | The dependencies changed after locking | Lock again (`poetry lock`, `pdm lock`, `pipenv lock`); the build installs the lock as it is, and fails with `--strict` |
| `... has a setup.cfg but no pyproject.toml or setup.py; setup.cfg alone does not say how to build it` | A directory with only `setup.cfg` | Add a `pyproject.toml` with a `[build-system]` |
| `no requirements.txt, but requirements/ holds base.txt, prod.txt; ...` | No lock and no `requirements.txt`, only files in `requirements/`, so the build is unlocked | Name one with `--requirements requirements/<file>` |
| `<project> has console scripts: none; choose one with --entry (a script name, 'module' or 'module:function'); found: ...` | No console script, and no single `__main__` package or guarded module to choose | Pass `--entry` ([Building](User-Building#a-project-without-console-scripts)) |

## At run time

| Symptom | Cause | Fix |
|---|---|---|
| `NotADirectoryError: [Errno 20] Not a directory: '<exe>/<pkg>/data.json'`, often with `fsbpyr: <path> is inside the executable; <package> reads files next to its __file__: rebuild with --fs-package <package>` | A package reads files next to its `__file__` | `--fs-package <package>` ([Settings](User-Settings#fs-packages)) |
| A template, data file or plugin is not found (`TemplateNotFound`, an empty plugin list, an HTTP 500) | Same cause, but the app or library catches the error | Same fix; `fsbpyr build --hints` lists likely packages (guesses) |
| `fsbpyr: refusing to run <what> as Python: the app started itself as a helper interpreter`, exit 70; joblib's `TerminatedWorkerError` | A child started as `sys.executable -m/-c/<script>` | `--interpreter-reexec` ([Settings](User-Settings#interpreter-reexec)) |
| `fsbpyr: refusing to start: <N> copies of this app are running already, as many as this machine allows at once`, exit 70 | The instance limit was reached | Find what keeps starting the app (`ps -f`); or raise `FSBPYR_MAX_INSTANCES` |
| `fsbpyr: cannot start ...: integrity check failed: the file was modified or damaged` | The file changed after the build | Copy or download it again; check it with `fsbpyr inspect --verify` |
| `refusing cache directory <path>: owned by another user`, or `... other users may write to it` (common in CI containers) | A directory on the way to the cache belongs to another user or is writable by others | Set `FSBPYR_CACHE_DIR` (or `XDG_CACHE_HOME`) to a directory in the user's own tree |
| `_fsbpyr.CacheError: ...; the native cache <path> is on a noexec mount, set FSBPYR_CACHE_DIR to another directory` | The cache is on a `noexec` file system | Point `FSBPYR_CACHE_DIR` at a file system that allows execution |
| ``ImportError: ... version `GLIBC_2.xx' not found ...; the build requires glibc ..., this system has ...`` | A native file needs a newer glibc, libstdc++ or libgcc_s than the target has | Build with `manylinux_2_34` wheels, or run on a newer system; check targets first with `FSBPYR_SELFTEST=natives` |
| The shell says the executable is "not found", though the file exists | No glibc loader at the path the executable names (musl, such as Alpine) | Run it on a glibc system |
| `ModuleNotFoundError` for `tkinter`, `idlelib`, `ensurepip`, `turtledemo` or `test`; `dbm.ndbm` and `dbm.gnu` missing | Left out of the standard library | Do not import them; `dbm.sqlite3` and `dbm.dumb` work |
| `ValueError: payload resources are read-only; invalid mode ...` | Resources are served from the file and cannot be written | Write to a path of your own |
| `PYTHONPATH` and similar variables have no effect | The interpreter runs isolated; only `PYTHONUNBUFFERED` is read | Use the app's own options or `FSBPYR_*` variables ([Running](User-Running#environment-variables)) |
| `usage: app COMMAND [ARGUMENT...]` and a list of commands, exit 2 | An executable of several commands was started under its own name with no command, or an unknown one | Start it through a command's link, or as `app COMMAND` ([Building](User-Building#several-commands-in-one-executable)) |
| A crontab, unit or monitoring line `python3 /opt/tools/x.py` fails with a `SyntaxError` about null bytes | `x.py` is now a link to the executable, which is no Python file | Run `/opt/tools/x` (or `/opt/tools/x.py` directly); `FSBPYR_INSTALL_LINKS=/opt/tools app` makes both links |
| `fsbpyr: .../settings.json is missing; the files a script reads next to its __file__ are read next to the executable, from ...: deploy it there` | A script's data file is not beside the executable | Deploy it there ([Scripts and tools](User-Scripts#files-next-to-a-script)) |
| The app does not run but prints `linked ...` or `present ...` lines | `FSBPYR_INSTALL_LINKS` is set | Unset it ([Running](User-Running#making-the-command-links-on-the-target)) |
| Monitoring checks or cron jobs exit 70 under load | All the links of an executable share one instance limit | Raise `FSBPYR_MAX_INSTANCES` ([Scripts and tools](User-Scripts#monitoring-plugins-and-cron-fleets)) |
| Ansible on `localhost` fails with `unknown command` | Ansible runs a module file of the host through `sys.executable`, which the executable does not run as Python | Give Ansible a real interpreter: `-e ansible_python_interpreter=/usr/bin/python3` |
| On Python 3.15: `fsbpyr: X is not in the executable: add it to the project's dependencies and rebuild` | An import of something that was not packaged | Add the distribution that provides it to the project's dependencies |
| Exit 70 at start for a set-uid, set-gid or file-capability copy | Refused: the cache location comes from the caller's environment | Do not make built apps set-uid or set-gid, or give them file capabilities |

## Reporting a problem

Open an issue at <https://github.com/devitops-com/fsbpyr/issues> with the build output, the
output of `fsbpyr inspect BINARY`, and the failing command. A vulnerability goes to a private
report as [SECURITY.md](https://github.com/devitops-com/fsbpyr/blob/v0.26.0/SECURITY.md)
describes, not to an issue.
