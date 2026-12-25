# blood-script

[![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue.svg)](LICENSE)
[![Written in Blood](https://img.shields.io/badge/written%20in-Blood%200.0.19-8a2be2.svg)](https://github.com/blood-lang/blood)

A fast, zero-dependency single-file script runner and content-addressed build cache for [Blood](https://github.com/blood-lang/blood), inspired by `rust-script`.

Written in pure Blood with no FFI and no external dependencies.

## Why `blood-script`?

Blood compiles cleanly to native binaries, and standalone scripts benefit from a runner that handles caching, frontmatter, and ergonomics automatically:

- **Zero-wait repeat runs**: content-addressed SHA-256 build cache skips `blood build` completely on unchanged scripts and executes the cached native binary directly.
- **Zero-subprocess toolchain check**: caches `blood --version` keyed by executable metadata (path, size, mtime, inode) so warm hits never spawn `blood` at all, while still invalidating immediately after a compiler upgrade.
- **Line-preserving shebang stripping**: `#!/usr/bin/env blood-script` is blanked in place so compiler diagnostics report exact source line numbers.
- **Inline `package.blood` frontmatter**: declare capabilities or dependencies inside a `//! ```blood` block, similar to `rust-script`'s `//! ```cargo` block. Relative `.Path` dependencies are resolved relative to the script's directory.
- **Inline expressions**: evaluate quick snippets with `-e` / `--expr`.
- **Clean passthrough**: inherits stdin/stdout/stderr, preserves the caller's working directory, forwards all arguments after the script path verbatim, and propagates the exact child exit code.

## Install

Requires Blood 0.0.19+ (`blood` on `PATH`).

```sh
git clone https://github.com/fatihaziz/blood-script.git
cd blood-script
blood test
blood build --release -o blood-script
```

Move the compiled binary (`blood-script.exe` on Windows, `blood-script` on Unix) to a directory on your `PATH` (for example `~/.local/bin`).

## Usage

### Run a standalone script

```sh
blood-script examples/hello.blood
blood-script examples/args.blood --verbose "hello world" --force
```

Arguments appearing after `<file.blood>` are forwarded verbatim to the script, including flags with the same names as `blood-script` options.

### Shebang support

```blood
#!/usr/bin/env blood-script
namespace hello;

pub fn main() {
    provide { std.sys.Host } {
        let _ = try {
            std.sys.Stdio.write_out(std.bytes.of_str("Hello from blood-script!\n"))?
        } catch {
            std.sys.IoError { .. } => (),
        }
    }
}
```

### Inline manifest frontmatter

```blood
#!/usr/bin/env blood-script
//! ```blood
//! Package {
//!     name: "frontmatter_demo"
//!     caps: [.Stdio, .Env]
//! }
//! ```
namespace frontmatter_demo;

pub fn main() {
    provide { std.sys.Host } {
        let _ = try {
            std.sys.Stdio.write_out(std.bytes.of_str("Inline package.blood frontmatter works!\n"))?
        } catch {
            std.sys.IoError { .. } => (),
        }
    }
}
```

Frontmatter lines are replaced with blank lines before compilation so line numbers in diagnostics still match your file. Relative `path: "..."` values in `.Path` dependencies are rewritten relative to the script's directory.

### Inline expression mode

```sh
blood-script -e "20i64 + 22i64"
# 42

blood-script -e 'let msg = "hi"; let _ = try { std.sys.Stdio.write_out(std.bytes.of_str("${msg}\n"))? } catch { std.sys.IoError { .. } => () }'
# hi
```

### Options

```text
--dev                   Build with dev profile (default, fast compile)
--release, --opt        Build with release profile (optimized binary)
--opt-level <LEVEL>     Explicit opt level (0, 1, 2, 3, s, z)
-e, --expr <CODE>       Run an inline Blood expression or snippet
--force                 Ignore cached binary and force a rebuild
--clear-cache           Remove all cached binaries and staging files
--cache-dir <DIR>       Override cache directory (beats BLOOD_SCRIPT_CACHE_DIR)
--print-cache-path      Print resolved cache binary path and exit
--keep-temp             Keep generated staging project directory
-v, --verbose           Log cache hits, keys, and build commands to stderr
-V, --version           Print version and exit
-h, --help              Print help and exit
```

## Build cache

Cache location (in order of precedence):

1. `--cache-dir <DIR>`
2. `BLOOD_SCRIPT_CACHE_DIR`
3. Platform default:
   - Windows: `%LOCALAPPDATA%\blood-script`
   - Unix: `$XDG_CACHE_HOME/blood-script` or `~/.cache/blood-script`

Cache keys are pure-Blood FIPS 180-4 SHA-256 digests over length-prefixed inputs:

- cache schema version
- exact `blood --version` string
- build profile (`dev` / `release`) and optional `--opt-level`
- invocation mode (`file` / `expr`)
- resolved `package.blood` manifest
- preprocessed script source

Temporary build directories are staged inside `<cache>/builds/<key>-<pid>`, atomically published to `<cache>/bin/<key>[.exe]`, and removed after building unless `--keep-temp` is passed.

## Benchmarks

Measured on **Intel Core i9-14900HX (32 logical CPUs), 64 GB RAM, Windows 11** (`blood 0.0.19`, `blood-script 0.1.0`, `rustc 1.100.1`, `rust-script 0.36.0`) using Windows Job Object kernel accounting (`TotalUserTime + TotalKernelTime`, peak committed/working-set memory, total spawned processes). Every workload is verified for byte-for-byte identical stdout before timing.

### 1. Batteries-included scripts (cold compile, CPU, RAM)

Blood ships `std.json` and `std.compress.gzip` in `std`, so everyday JSON/compression scripts need zero external dependencies, whereas Rust scripts pull `serde` + `serde_json` (+ proc-macro `serde_derive`) via Cargo:

| Workload | Tool / Toolchain | Wall Time | Total CPU | Peak RAM | Spawned Procs |
|---|---|---:|---:|---:|---:|
| JSON parse/encode (`std.json` vs `serde` + `serde_json`, dev, warm toolchain obj cache) | `blood` (0 deps) | **2.61 s** | **5.2 s** | **280 MiB** | **6** |
| JSON parse/encode (`serde` + `serde_json`, 11 crates, dev, `jobs=24`) | `cargo` / `rustc` | 12.21 s | 30.4 s | 837 MiB | 41 |
| Multi-format (JSON/Gzip/YAML/TOML/Regex/TAR/CSV/Walk/Time/Semver, release, cold) | `blood` (8 pkgs) | **20.17 s** | **136.0 s** | **1,139 MiB** | 118 |
| Multi-format (76 offline Cargo crates, release, cold, `jobs=24`) | `cargo` / `rustc` | 36.18 s | 432.6 s | 2,302 MiB | 84 |

### 2. Direct `blood-script` vs `rust-script` (warm cache hits & binary size)

| Workload (Release) | Metric | `blood-script` 0.1.0 | `rust-script` 0.36.0 | Delta |
|---|---|---:|---:|---:|
| JSON + Gzip report (`d_json_report`) | Compiled binary size | **101 KiB** | 243 KiB | **2.4× smaller** |
| JSON + Gzip report (`d_json_report`, N=10) | Warm cache hit (median) | **148.5 ms** | 221.0 ms | **1.49× faster** |
| 10 MiB log scanner (97k lines, N=10) | Warm cache hit (median) | **273.2 ms** | 376.5 ms | **1.38× faster** |
| 25k CSV -> JSON report (N=10) | Warm cache hit (median) | **49.2 ms** (`39 ms` CPU) | 62.1 ms (`78 ms` CPU) | **2.0× less CPU** |
| `blood-script` runner binary | Installed `.exe` size | **433 KiB** | — | Pure Blood, 0 deps |

### Honest trade-offs

- **Zero-dependency pure-stdlib cold compiles:** when a script imports zero crates and uses only `std`, `rustc` cold-compiles faster (`~1.0–1.6 s` vs `blood-script` `~2.6 s` with warm `BLOOD_OBJ_CACHE`, or `~5.0 s` with an empty object cache).
- **Pre-alpha toolchain note:** Blood 0.0.19 is pre-alpha and Windows support is experimental; once compiled, `blood-script`'s SHA-256 cache executes the native binary directly with `~5–7 ms` steady-state wrapper overhead (`~48–50 ms` total on `examples/hello.blood`) and zero `blood` subprocesses.

## Testing

Unit tests (pure Blood):

```sh
blood test
```

End-to-end integration tests (PowerShell 7):

```powershell
pwsh -File tests/integration.ps1
```

## License

GNU Affero General Public License v3.0 only (`AGPL-3.0-only`). See [LICENSE](LICENSE).
