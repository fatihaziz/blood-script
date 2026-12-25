#requires -Version 7.0
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$exe = if ($args.Count -gt 0) { $args[0] } else { Join-Path $repoRoot "blood-script.exe" }
if (-not (Test-Path $exe)) {
    throw "blood-script binary not found: $exe"
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("blood-script-it-" + [guid]::NewGuid().ToString("N"))
$cacheDir = Join-Path $tmpRoot "cache"
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null

$passed = 0
$failed = 0

function Assert-Eq($actual, $expected, $label) {
    if ($actual -ne $expected) {
        Write-Host "FAIL: $label`n  expected: [$expected]`n  actual:   [$actual]" -ForegroundColor Red
        $script:failed++
    } else {
        Write-Host "PASS: $label" -ForegroundColor Green
        $script:passed++
    }
}

function Assert-Contains($actual, $needle, $label) {
    if (-not ($actual -like "*$needle*")) {
        Write-Host "FAIL: $label`n  missing: [$needle]`n  actual:  [$actual]" -ForegroundColor Red
        $script:failed++
    } else {
        Write-Host "PASS: $label" -ForegroundColor Green
        $script:passed++
    }
}

try {
    # 1. --version and --help
    $ver = (& $exe --version 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "--version exit code"
    Assert-Contains $ver "blood-script 0.2.0" "--version output"

    $help = (& $exe --help 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "--help exit code"
    Assert-Contains $help "--clear-cache" "--help lists --clear-cache"
    Assert-Contains $help "--lto" "--help lists --lto"
    Assert-Contains $help "--out" "--help lists --out"

    # 2. Cold compile + run of hello.blood (shebang stripped)
    $hello = Join-Path $repoRoot "examples\hello.blood"
    $swCold = [System.Diagnostics.Stopwatch]::StartNew()
    $outCold = (& $exe --cache-dir $cacheDir -v $hello 2>&1) -join "`n"
    $swCold.Stop()
    Assert-Eq $LASTEXITCODE 0 "hello.blood cold exit code"
    Assert-Contains $outCold "cache miss" "hello.blood cold logs cache miss"
    Assert-Contains $outCold "Hello from blood-script!" "hello.blood cold output"

    # 3. Warm cache hit (must skip blood build)
    $swWarm = [System.Diagnostics.Stopwatch]::StartNew()
    $outWarm = (& $exe --cache-dir $cacheDir -v $hello 2>&1) -join "`n"
    $swWarm.Stop()
    Assert-Eq $LASTEXITCODE 0 "hello.blood warm exit code"
    Assert-Contains $outWarm "cache hit" "hello.blood warm logs cache hit"
    Assert-Contains $outWarm "Hello from blood-script!" "hello.blood warm output"
    Write-Host ("  timing: cold={0:N0}ms warm={1:N0}ms" -f $swCold.Elapsed.TotalMilliseconds, $swWarm.Elapsed.TotalMilliseconds)

    # 4. --print-cache-path
    $cp1 = (& $exe --cache-dir $cacheDir --print-cache-path $hello 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "--print-cache-path exit code"
    if (-not (Test-Path $cp1.Trim())) {
        Write-Host "FAIL: cached binary missing at $cp1" -ForegroundColor Red
        $failed++
    } else {
        Write-Host "PASS: --print-cache-path points to existing binary" -ForegroundColor Green
        $passed++
    }

    # 5. Cache invalidation on edit
    $mutScript = Join-Path $tmpRoot "mutable.blood"
    $bodyA = "#!/usr/bin/env blood-script`nnamespace m;`npub fn main() { provide { std.sys.Host } { let _ = try { std.sys.Stdio.write_out(std.bytes.of_str(`"v1\n`"))? } catch { std.sys.IoError { .. } => () } } }`n"
    $bodyB = "#!/usr/bin/env blood-script`nnamespace m;`npub fn main() { provide { std.sys.Host } { let _ = try { std.sys.Stdio.write_out(std.bytes.of_str(`"v2\n`"))? } catch { std.sys.IoError { .. } => () } } }`n"
    Set-Content -Path $mutScript -Value $bodyA -NoNewline
    $m1 = (& $exe --cache-dir $cacheDir $mutScript 2>&1) -join "`n"
    Assert-Eq $m1.Trim() "v1" "mutable script v1"
    $p1 = ((& $exe --cache-dir $cacheDir --print-cache-path $mutScript 2>&1) -join "").Trim()

    Set-Content -Path $mutScript -Value $bodyB -NoNewline
    $m2 = (& $exe --cache-dir $cacheDir $mutScript 2>&1) -join "`n"
    Assert-Eq $m2.Trim() "v2" "mutable script v2 after edit"
    $p2 = ((& $exe --cache-dir $cacheDir --print-cache-path $mutScript 2>&1) -join "").Trim()
    if ($p1 -eq $p2) {
        Write-Host "FAIL: cache key did not change after edit" -ForegroundColor Red
        $failed++
    } else {
        Write-Host "PASS: cache key changed after edit" -ForegroundColor Green
        $passed++
    }

    # 6. Shebang line number preservation in compiler diagnostics
    $badScript = Join-Path $tmpRoot "bad_line.blood"
    $badBody = "#!/usr/bin/env blood-script`nnamespace bad;`npub fn main() {`n    let x: i64 = `"oops`"`n}`n"
    Set-Content -Path $badScript -Value $badBody -NoNewline
    $badOut = (& $exe --cache-dir $cacheDir $badScript 2>&1) -join "`n"
    if ($LASTEXITCODE -eq 0) {
        Write-Host "FAIL: bad_line.blood should fail compilation" -ForegroundColor Red
        $failed++
    } else {
        Assert-Contains $badOut ":4:" "shebang preserves exact diagnostic line 4"
    }

    # 7. Argument forwarding verbatim (including flags matching blood-script options)
    $argsScript = Join-Path $repoRoot "examples\args.blood"
    $argsOut = (& $exe --cache-dir $cacheDir $argsScript --verbose "hello world" --force 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "args.blood exit code"
    Assert-Eq $argsOut.Trim() "count=3 [--verbose] [hello world] [--force]" "args forwarded verbatim"

    # 8. Non-zero exit code propagation
    $exitScript = Join-Path $tmpRoot "exit42.blood"
    Set-Content -Path $exitScript -Value "namespace e42;`npub fn main() { provide { std.sys.Host } { std.sys.Process.exit(42u8) } }`n" -NoNewline
    & $exe --cache-dir $cacheDir $exitScript | Out-Null
    Assert-Eq $LASTEXITCODE 42 "non-zero exit code propagated (42)"

    # 9. Inline expression mode (-e)
    $exprOut = (& $exe --cache-dir $cacheDir -e "20i64 + 22i64" 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "-e exit code"
    Assert-Eq $exprOut.Trim() "42" "-e evaluates expression"

    # 10. Frontmatter example (caps only)
    $fmScript = Join-Path $repoRoot "examples\frontmatter.blood"
    $fmOut = (& $exe --cache-dir $cacheDir $fmScript 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "frontmatter.blood exit code"
    Assert-Contains $fmOut "Inline package.blood frontmatter works!" "frontmatter.blood output"

    # 11. Frontmatter with external .Blood dependency (auto blood pkg lock)
    $depsScript = Join-Path $repoRoot "examples\deps_csv.blood"
    $depsOut = (& $exe --cache-dir $cacheDir -v $depsScript 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "deps_csv.blood exit code"
    Assert-Contains $depsOut "locking deps:" "deps_csv.blood runs blood pkg lock"
    Assert-Contains $depsOut "parsed_csv_rows=3" "deps_csv.blood parses CSV via pkg/csv"

    # 12. Stdin script mode (-)
    $stdinOut = (Get-Content -Raw $hello | & $exe --cache-dir $cacheDir - 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "stdin '-' exit code"
    Assert-Contains $stdinOut "Hello from blood-script!" "stdin '-' runs script"

    # 13. Build-only standalone export (-o)
    $exportedExe = Join-Path $tmpRoot "exported\hello-standalone.exe"
    $exportOut = (& $exe --cache-dir $cacheDir -o $exportedExe $hello 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "-o export exit code"
    Assert-Eq $exportOut.Trim() "" "-o does not execute the script"
    if (-not (Test-Path $exportedExe)) {
        Write-Host "FAIL: exported binary missing at $exportedExe" -ForegroundColor Red
        $failed++
    } else {
        $runExported = (& $exportedExe 2>&1) -join "`n"
        Assert-Eq $LASTEXITCODE 0 "exported binary exit code"
        Assert-Contains $runExported "Hello from blood-script!" "exported binary runs standalone"
    }

    # 14. --force rebuilds even on warm hit
    $forceOut = (& $exe --cache-dir $cacheDir --force -v $hello 2>&1) -join "`n"
    Assert-Eq $LASTEXITCODE 0 "--force exit code"
    Assert-Contains $forceOut "cache miss" "--force triggers rebuild"

    # 15. --clear-cache removes cached directory
    & $exe --cache-dir $cacheDir --clear-cache -v | Out-Null
    Assert-Eq $LASTEXITCODE 0 "--clear-cache exit code"
    if (Test-Path $cacheDir) {
        Write-Host "FAIL: cache directory still exists after --clear-cache" -ForegroundColor Red
        $failed++
    } else {
        Write-Host "PASS: --clear-cache deleted cache directory" -ForegroundColor Green
        $passed++
    }
} finally {
    if (Test-Path $tmpRoot) {
        Remove-Item -Recurse -Force $tmpRoot -ErrorAction SilentlyContinue
    }
}

Write-Host "`nIntegration results: $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
