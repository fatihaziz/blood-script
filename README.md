<div align="center">

<img src="assets/hero.png" alt="blood-script — Run Blood scripts WITHOUT Cargo. 4.7x faster JSON cold compile, 5.8x less CPU burn, 2.4x smaller release binary." width="960" />

<br />

[![CI](https://github.com/fatihaziz/blood-script/actions/workflows/ci.yml/badge.svg)](https://github.com/fatihaziz/blood-script/actions/workflows/ci.yml)
[![Blood](https://img.shields.io/badge/Blood-0.0.19%2B-dc1f3a.svg)](https://github.com/anomalyco/blood)
[![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-dc1f3a.svg)](LICENSE)

**A fast, zero-dependency single-file script runner and BLAKE3-cached build tool for [Blood](https://blood-lang.org), inspired by `rust-script`.**

[Install](#install) · [Usage](#usage) · [Inline Deps](#inline-manifest--dependencies) · [Benchmarks](#benchmarks) · [Build Cache](#build-cache)

</div>

Written in pure [Blood](https://github.com/anomalyco/blood) with zero FFI, zero external dependencies, and zero `blood lint` findings.

## Why `blood-script`?

Blood's compiler already includes `blood run <file.blood>`, which is great for quick one-offs. `blood-script` adds the persistent caching, inline dependency management, and scripting ergonomics you expect from `rust-script`:

| Capability | `blood-script` | `blood run` | `rust-script` |
|---|:---:|:---:|:---:|
| Persistent native binary cache (zero compiler spawn on warm hits) | **Yes (BLAKE3)** | No | Yes |
| Inline `//! ```blood` / `cargo` manifest with external `deps:` | **Yes (auto `blood pkg lock`)** | No | Yes |
| Line-preserving `#!/usr/bin/env` shebang stripping | **Yes** | Yes | Yes |
| Inline `-e` / `--expr` snippets & stdin (`-`) scripts | **Yes** | No | Yes |
| Standalone binary export (`-o <PATH>`) without running | **Yes** | Via `blood build` | No |
| Batteries-included `std.json` + `std.compress.gzip` (0 deps) | **Yes** | Yes | Needs crates |
| Written in pure Blood (`0` external deps, `0` unsafe) | **Yes** | Yes | Rust + Cargo |

Key design points:

- **Zero-wait repeat runs**: content-addressed `std.hash.Blake3` build cache skips `blood build` completely on unchanged scripts and executes the cached native binary directly.
- **Zero-subprocess toolchain check**: caches `blood --version` keyed by executable metadata (path, size, mtime, inode) so warm hits never spawn `blood` at all, while still invalidating immediately after a compiler upgrade.
- **Auto-locked inline dependencies**: declare Blood packages (`.Blood`), Git repos (`.Git`), or local `.Path` libraries inside a `//! ```blood` frontmatter block; `blood-script` rewrites relative `.Path` paths against the script's directory and runs `blood pkg lock` automatically on cache miss.
- **Line-preserving preprocessing**: shebangs and frontmatter blocks are blanked in place so compiler diagnostics report exact source line numbers.
- **Clean passthrough**: inherits stdin/stdout/stderr, preserves the caller's working directory, forwards all arguments after the script path verbatim, and propagates the exact child exit code.

## Install

Requires [Blood](https://github.com/anomalyco/blood) `0.0.19+` (`blood` on `PATH`).

```sh
git clone https://github.com/fatihaziz/blood-script.git
cd blood-script
blood check --all-errors
blood lint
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

### Inline manifest & dependencies

Declare capabilities or external packages right at the top of a single `.blood` file (see [examples/deps_csv.blood](examples/deps_csv.blood)):

```blood
#!/usr/bin/env blood-script
//! ```blood
//! Package {
//!     name: "deps_csv"
//!     caps: [.Stdio]
//!     deps: [Dep { name: "csv", source: .Blood }]
//! }
//! ```
namespace deps_csv;

pub fn main() {
    let data = std.bytes.of_str("lang,compile_s,cpu_s\nrust,12.21,30.4\nblood,2.61,5.2\n")
    let opts = csv.Options.rfc4180()
    let cur = csv.Cursor.new(csv.bom_len(data), 1u64)
    let rec = csv.OwnedRecord.new()
    let rows: u64 = 0u64
    let _ = try {
        while cur.next_record(data, opts, mut rec)? is .Some(_) {
            rows = rows + 1u64
        }
        true
    } catch {
        _ => false,
    }
    provide { std.sys.Host } {
        let _ = try {
            std.sys.Stdio.write_out(std.bytes.of_str("parsed_csv_rows=${rows}\n"))?
            true
        } catch {
            std.sys.IoError { .. } => false,
        }
    }
}
```

When a frontmatter block contains `deps:`, `blood-script` automatically runs `blood pkg lock` (honoring `--offline` if passed) inside the staging build directory before compiling. Relative `path: "..."` values in `.Path` dependencies are rewritten relative to the script's directory.

### Inline expression, stdin, and standalone export

```sh
# Evaluate an inline Blood expression
blood-script -e "20i64 + 22i64"
# 42

# Pipe a script over stdin
cat examples/hello.blood | blood-script -

# Compile a script into a standalone native binary without running it
blood-script --release --lto=thin -o ./my-tool examples/deps_csv.blood
```

### Options

```text
--dev                   Build with dev profile (default, fast compile)
--release, --opt        Build with release profile (optimized binary)
--opt-level <LEVEL>     Explicit opt level (0, 1, 2, 3, s, z)
--lto <MODE>            Link-time optimization (off, thin, full)
-o, --out <PATH>        Build and export standalone binary without running
-e, --expr <CODE>       Run an inline Blood expression or snippet
--offline               Pass --offline to 'blood pkg lock' for frontmatter deps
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

Cache keys are native `std.hash.Blake3` 256-bit digests over length-prefixed inputs:

- cache schema version (`blood-script-v2-blake3`)
- exact `blood --version` string
- build profile (`dev` / `release`), `--opt-level`, and `--lto`
- invocation mode (`file` / `expr` / `stdin`)
- resolved `package.blood` manifest
- preprocessed script source

Temporary build directories are staged inside `<cache>/builds/<key>-<pid>`, atomically published to `<cache>/bin/<key>[.exe]`, and removed after building unless `--keep-temp` is passed.

## Benchmarks

<div align="center">
  <img src="assets/benchmarks.png" alt="Blood vs Rust compile and run benchmarks: 4.7x faster JSON cold compile, 5.8x less CPU burn, 3.0x less RAM, 2.4x smaller binary, and faster warm cache hits." width="960" />
</div>

Measured on **Intel Core i9-14900HX (32 logical CPUs), 64 GB RAM, Windows 11** (`blood 0.0.19`, `rustc 1.100.1`, `rust-script 0.36.0`) using Windows Job Object kernel accounting (`TotalUserTime + TotalKernelTime`, peak committed/working-set memory, total spawned processes). Every workload is verified for byte-for-byte identical stdout before timing.

### 1. Batteries-included scripts (cold compile, CPU, RAM)

Blood ships `std.json` and `std.compress.gzip` in `std`, so everyday JSON/compression scripts need zero external dependencies, whereas Rust scripts pull `serde` + `serde_json` (+ proc-macro `serde_derive`) via Cargo:

| Workload | Tool / Toolchain | Wall Time | Total CPU | Peak RAM | Spawned Procs |
|---|---|---:|---:|---:|---:|
| JSON parse/encode (`std.json` vs `serde` + `serde_json`, dev, warm toolchain obj cache) | `blood` (0 deps) | **2.61 s** | **5.2 s** | **280 MiB** | **6** |
| JSON parse/encode (`serde` + `serde_json`, 11 crates, dev, `jobs=24`) | `cargo` / `rustc` | 12.21 s | 30.4 s | 837 MiB | 41 |
| Multi-format (JSON/Gzip/YAML/TOML/Regex/TAR/CSV/Walk/Time/Semver, release, cold) | `blood` (8 pkgs) | **20.17 s** | **136.0 s** | **1,139 MiB** | 118 |
| Multi-format (76 offline Cargo crates, release, cold, `jobs=24`) | `cargo` / `rustc` | 36.18 s | 432.6 s | 2,302 MiB | 84 |

### 2. Direct `blood-script` vs `rust-script` (warm cache hits & binary size)

| Workload (Release) | Metric | `blood-script` | `rust-script` 0.36.0 | Delta |
|---|---|---:|---:|---:|
| JSON + Gzip report (`d_json_report`) | Compiled binary size | **101 KiB** | 243 KiB | **2.4× smaller** |
| JSON + Gzip report (`d_json_report`, N=10) | Warm cache hit (median) | **148.5 ms** | 221.0 ms | **1.49× faster** |
| 10 MiB log scanner (97k lines, N=10) | Warm cache hit (median) | **273.2 ms** | 376.5 ms | **1.38× faster** |
| 25k CSV -> JSON report (N=10) | Warm cache hit (median) | **49.2 ms** (`39 ms` CPU) | 62.1 ms (`78 ms` CPU) | **2.0× less CPU** |
| `blood-script` v0.2.0 runner binary | Installed `.exe` size | **524 KiB** | — | Pure Blood, 0 deps |

### Honest trade-offs

- **Zero-dependency pure-stdlib cold compiles:** when a script imports zero crates and uses only `std`, `rustc` cold-compiles faster (`~1.0–1.6 s` vs `blood-script` `~2.6 s` with warm `BLOOD_OBJ_CACHE`, or `~5.0 s` with an empty object cache).
- **Pre-alpha toolchain note:** Blood is early pre-alpha (`0.0.19`–`0.0.23`) and Windows support is experimental; once compiled, `blood-script`'s BLAKE3 cache executes the native binary directly with `~5–7 ms` steady-state wrapper overhead (`~48–50 ms` total on `examples/hello.blood`) and zero `blood` subprocesses.

## Testing

Unit & lint checks (pure Blood):

```sh
blood check --all-errors
blood lint
blood test
```

End-to-end integration tests (PowerShell 7, 38 assertions covering cold/warm cache, frontmatter `deps:`, stdin `-`, `-o` binary export, `--lto`, shebang diagnostics, and arg forwarding):

```powershell
pwsh -File tests/integration.ps1
```

## License

GNU Affero General Public License v3.0 only (`AGPL-3.0-only`). See [LICENSE](LICENSE).
