$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64') {
  throw 'This immutable WinLibs provider requires native Windows x64; ARM64 requires a separate native provider.'
}
if (-not (Get-Command Get-FileHash -ErrorAction SilentlyContinue)) {
  throw 'The pinned supported installer requires the native PowerShell Get-FileHash cmdlet.'
}
# The toolchain files come from the Reprobuild commit CI runs: the fleet pin,
# `pins/reprobuild.json` in metacraft-labs/metacraft-github-actions, which
# setup-dev-env installs and reports as its `repro-commit` output. The workflow
# passes that output in REPRO_COMMIT and the pin/override origin in
# REPRO_ORIGIN.
#
# Each file is executed (dot-sourced) or trusted as the compiler pin, so its
# sha256 is bound by a review of that commit's file, keyed by the commit. A
# pin bump therefore needs a new entry from someone who read the three files
# at the new commit. An entry is copied forward under a new key only when
# all three files are byte-identical to a reviewed commit's, and it then
# names that commit and who verified it (manager answer (1) of 2026-11-27,
# metacraft-pm milestones/Single-Tool-Pins.milestones.org). A commit
# with no entry fails closed here, before anything is downloaded.
$reviewedToolchainSources = @{
  # d1bf1f06 (v0.2.34). Bound in cdcb85d (2026-11-25) as those files' sha256
  # at that commit; no separate reviewer was recorded.
  'd1bf1f065aca01b90c3bbdddc57d14e977f49e1a' = [ordered]@{
    'toolchain-utils.ps1' = '48fe021dfdd7fe16de7d9f9ea74a65f69fe5a67a01b9a9fce31638edcf52e6b2'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '1f2fcb73e2704e78ed150c6703fa99ce4a386ebb78205f74678065da783ace92'
  }
  # 37a109c4 (v0.2.36). Reviewed 2026-11-27 by the agents-to-dev-2026-11-27
  # promotion: `git diff d1bf1f06 37a109c4 -- windows/` touches only
  # windows/tests/HttpsDownloadFixture.cs, so the three files are
  # byte-identical to the d1bf1f06 entry (same blob ids); toolchain-utils.ps1
  # was re-read (function definitions and one constant at top level, nothing
  # that runs on dot-sourcing), ensure-gcc.ps1 was re-read, and
  # toolchain-versions.env still pins WinLibs GCC 16.1.0
  # (16.1.0posix-14.0.0-ucrt-r2, sha256 78eff1e2...). The values below are the
  # sha256 of the files raw.githubusercontent.com serves at 37a109c4, computed
  # from those bytes, not copied from the entry above.
  '37a109c4e1cf650e6eb79b11d9fadf6e49e64614' = [ordered]@{
    'toolchain-utils.ps1' = '48fe021dfdd7fe16de7d9f9ea74a65f69fe5a67a01b9a9fce31638edcf52e6b2'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '1f2fcb73e2704e78ed150c6703fa99ce4a386ebb78205f74678065da783ace92'
  }
  # e6c41d0a (v0.2.38). The ct-review agent (an automated agent review, not a
  # human one) read windows/toolchain-utils.ps1, windows/ensure-gcc.ps1 and
  # windows/toolchain-versions.env in full at this commit on 2026-11-29, and
  # the diff from d1bf1f06. ensure-gcc.ps1 is byte-identical. toolchain-utils.ps1
  # adds and rewrites only PE import / delay-import and DLL-closure-audit
  # functions: no new load-time statement, and Read-KeyValueFile, Assert-FileSha256, Get-WindowsTarExe
  # and the helpers Ensure-Gcc reaches are unchanged. toolchain-versions.env
  # only adds windows-aarch64, WiX and SDK BuildTools pins; the GCC_* pin this
  # script checks is unchanged. No new download or execution on this path.
  'e6c41d0ab7b5f85cb41059064320c787bc14ca6c' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 89a3b0f5 (v0.2.38): carried forward from reviewed rev e6c41d0a,
  # byte-identical (verified by the ct-review agent, 2026-11-30). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901), and the raw.githubusercontent bytes at 89a3b0f5 hash to the
  # values below.
  '89a3b0f57f7a95a832aff040c38c5ef065545d87' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 44152a6d (v0.2.38): carried forward from reviewed rev 89a3b0f5,
  # byte-identical (verified by the ct-review agent, 2026-12-01). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901), and the raw.githubusercontent bytes at 44152a6d hash to the
  # values below.
  '44152a6de092454d28de1e37192adced0329362b' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # bfcb795f (v0.2.38): carried forward from reviewed rev 44152a6d,
  # byte-identical (verified by the ct-review agent, 2026-12-02). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901), and the raw.githubusercontent bytes at bfcb795f hash to the
  # values below.
  'bfcb795f7272b1c3fb878ebea1da044ce154f722' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 3e219067 (v0.2.38): carried forward from reviewed rev bfcb795f,
  # byte-identical (verified by the ct-review agent, 2026-12-03). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901), and the raw.githubusercontent bytes at 3e219067 hash to the
  # values below.
  '3e219067023a25db49132c427de19227ef2be12c' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 7c1fa573 (v0.2.38): carried forward from reviewed rev 3e219067,
  # byte-identical (verified by the ct-review agent, 2026-12-04). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 3e219067..7c1fa573.
  '7c1fa573fbc9349c979669fb8c20e5d6ca071cc5' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 966f1503 (v0.2.38): carried forward from reviewed rev 7c1fa573,
  # byte-identical (verified by the ct-review agent, 2026-12-05). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 7c1fa573..966f1503.
  '966f1503976a41df11c0e693142eb0e971e43058' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # d525c28b (v0.2.38): carried forward from reviewed rev 966f1503,
  # byte-identical (verified by the ct-review agent, 2026-12-06). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 966f1503..d525c28b.
  'd525c28bd5422b41ab669c34ce90ec506b563d38' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # f4029128 (v0.2.38): carried forward from reviewed rev d525c28b,
  # byte-identical (verified by the ct-review agent, 2026-12-07). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in d525c28b..f4029128.
  'f4029128638e6016995b8da1f9ec25810c4eaf15' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 630863ad (v0.2.38): carried forward from reviewed rev f4029128,
  # byte-identical (verified by the ct-review agent, 2026-12-09). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in f4029128..630863ad.
  '630863ad0a64d8e3a0f750f19adcf1332c5c3c3f' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 988974bf (v0.2.38): carried forward from reviewed rev 630863ad,
  # byte-identical (verified by the ct-review agent, 2026-12-09). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 630863ad..988974bf.
  '988974bf740dde6612312a72fcc62b3e6a97b764' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 2075be95 (v0.2.38): carried forward from reviewed rev 988974bf,
  # byte-identical (verified by the ct-review agent, 2026-12-10). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 988974bf..2075be95.
  '2075be954a7872f4a9edea8f3e150e6837586170' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 7925def1 (v0.2.38): carried forward from reviewed rev 2075be95,
  # byte-identical (verified by the ct-review agent, 2026-12-11). The three
  # files have the same git blobs at both commits (48a3c7f1, fd8d61fe,
  # d069e901) and nothing under windows/ changes in 2075be95..7925def1.
  '7925def1228c7e617739424128fcfb6afc125a5f' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # 59bfc5b7 (v0.2.38): carried forward from reviewed rev 7925def1,
  # byte-identical (verified by the promotion's implementation sub-agent,
  # an automated agent review, 2026-12-16). The three files have the same
  # git blobs at both commits (48a3c7f1, fd8d61fe, d069e901), nothing under
  # windows/ changes in 7925def1..59bfc5b7, and the raw.githubusercontent
  # bytes at 59bfc5b7 hash to the values below.
  '59bfc5b74efd5fcc373a90f371a210c67c36664f' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # b2b722ef (v0.2.38): carried forward from reviewed rev 59bfc5b7,
  # byte-identical (verified by the ct-review agent, 2026-12-25). 59bfc5b7
  # is an ancestor of b2b722ef, nothing under windows/ changes between them,
  # the three files have the same git blobs at both commits (48a3c7f1,
  # fd8d61fe, d069e901), and the raw.githubusercontent bytes at b2b722ef
  # hash to the values below (recomputed, not copied).
  'b2b722ef02fbdb65daa045a0eaea39d749b0ffea' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
  # f1c24c41 (v0.2.38): carried forward from reviewed rev b2b722ef,
  # byte-identical (checked by an automated review, 2026-12-27). b2b722ef is
  # an ancestor of f1c24c41, the whole windows/ directory has the same git
  # tree at both commits, and the raw.githubusercontent bytes of the three
  # files at f1c24c41 hash to the values below.
  'f1c24c41522dd38686986afa07ae3935d246eb3b' = [ordered]@{
    'toolchain-utils.ps1' = 'ce7d25f4f564afbfd8a111167e2ca39596792805fd5ee3ca6bd91b3de6bd6e76'
    'ensure-gcc.ps1' = '844f3d6ad5d7d8156159ea9bef021f60c142b45e6900bb114c07e31ec4b42005'
    'toolchain-versions.env' = '2c34f01b54638f386c12a041f0cd50dc49222cc0cb1019492e34a6a7e778aa79'
  }
}
if ($env:REPRO_ORIGIN -ne 'pin') {
  throw "The native SDK sources follow the fleet Reprobuild pin; setup-dev-env reported origin '$($env:REPRO_ORIGIN)'."
}
$revision = "$env:REPRO_COMMIT"
if ($revision -notmatch '^[0-9a-f]{40}$') {
  throw "setup-dev-env reported no full Reprobuild commit (REPRO_COMMIT='$revision')."
}
if (-not $reviewedToolchainSources.ContainsKey($revision)) {
  throw "No reviewed entry for Reprobuild $revision. Review windows/toolchain-utils.ps1, windows/ensure-gcc.ps1 and windows/toolchain-versions.env at that commit and add their sha256 values, with who reviewed them, to `$reviewedToolchainSources in .github/scripts/windows-native-compiler-sdk.ps1."
}
$files = $reviewedToolchainSources[$revision]
$root = Join-Path $env:RUNNER_TEMP ('libvterm-native-sdk-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
foreach ($entry in $files.GetEnumerator()) {
  $path = Join-Path $root $entry.Key
  $url = "https://raw.githubusercontent.com/metacraft-labs/reprobuild/$revision/windows/$($entry.Key)"
  Invoke-WebRequest -Uri $url -OutFile $path
  if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.Value) {
    throw "Immutable compiler source hash mismatch: $($entry.Key)"
  }
}
. (Join-Path $root 'toolchain-utils.ps1')
. (Join-Path $root 'ensure-gcc.ps1')
$pin = Read-KeyValueFile -Path (Join-Path $root 'toolchain-versions.env')
if ($pin['GCC_VERSION'] -ne '16.1.0' -or $pin['GCC_WINLIBS_RELEASE'] -ne '16.1.0posix-14.0.0-ucrt-r2' -or $pin['GCC_WINLIBS_SHA256'] -ne '78eff1e2e804b6a6320c713f084b8f820c662104a24cea6a3bfcab82032bdd60') {
  throw 'Immutable compiler pin mismatch'
}
$installRoot = Join-Path $root 'installed'
Ensure-Gcc -Root $installRoot -Arch 'x64' -Toolchain $pin | Out-Null
$bin = Join-Path $installRoot 'gcc\16.1.0\bin'
$records = @()
foreach ($name in @('gcc.exe', 'g++.exe')) {
  $path = Join-Path $bin $name
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing native compiler: $name" }
  $bytes = [System.IO.File]::ReadAllBytes($path)
  if ($bytes.Length -lt 64 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw "Invalid PE: $name" }
  $offset = [BitConverter]::ToInt32($bytes, 60)
  if ($offset -lt 0 -or $offset + 6 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes, $offset) -ne 17744 -or [BitConverter]::ToUInt16($bytes, $offset + 4) -ne 34404) { throw "Non-AMD64 compiler: $name" }
  $version = (& $path -dumpfullversion).Trim()
  if ($LASTEXITCODE -ne 0 -or $version -ne '16.1.0') { throw "Wrong native compiler version: $name" }
  $target = (& $path -dumpmachine).Trim()
  if ($LASTEXITCODE -ne 0 -or $target -ne 'x86_64-w64-mingw32') { throw "Wrong compiler target: $name" }
  $include = (& $path -print-file-name=include).Trim()
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $include 'stdarg.h'))) { throw "Missing native compiler headers: $name" }
  $records += [ordered]@{ path=$path; sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash; peMachine='0x8664'; version=$version; target=$target; include=$include }
}
$env:PATH = "$bin;$env:PATH"
$probe = Join-Path $root 'native_header_link_probe.c'
$binary = Join-Path $root 'native_header_link_probe.exe'
[System.IO.File]::WriteAllText($probe, "#include <stdio.h>`n#include <stdarg.h>`nint main(void) { puts(`"native-sdk-ok`"); return 0; }`n")
& (Join-Path $bin 'gcc.exe') $probe -o $binary
if ($LASTEXITCODE -ne 0) { throw 'Native SDK header/link probe failed' }
$output = (& $binary).Trim()
if ($LASTEXITCODE -ne 0 -or $output -ne 'native-sdk-ok') { throw 'Native SDK runtime probe failed' }
$justArchive = Join-Path $root 'just-1.51.0-windows-x64.zip'
$justArchiveSha256 = '09d1138b6845e73f04bff5e26be3f57663bddca25e36fe6241d28a5aa310b64e'
Invoke-WebRequest -Uri 'https://github.com/casey/just/releases/download/1.51.0/just-1.51.0-x86_64-pc-windows-msvc.zip' -OutFile $justArchive
Assert-FileSha256 -Path $justArchive -Expected $justArchiveSha256
$justRoot = Join-Path $root 'just'
Expand-Archive -LiteralPath $justArchive -DestinationPath $justRoot
$justExe = Join-Path $justRoot 'just.exe'
$justBytes = [System.IO.File]::ReadAllBytes($justExe)
if ($justBytes.Length -lt 64 -or $justBytes[0] -ne 77 -or $justBytes[1] -ne 90) { throw 'Invalid native just PE' }
$justOffset = [BitConverter]::ToInt32($justBytes, 60)
if ($justOffset -lt 0 -or $justOffset + 6 -gt $justBytes.Length -or [BitConverter]::ToUInt32($justBytes, $justOffset) -ne 17744 -or [BitConverter]::ToUInt16($justBytes, $justOffset + 4) -ne 34404) { throw 'Non-AMD64 just executable' }
$justVersion = (& $justExe --version).Trim()
if ($LASTEXITCODE -ne 0 -or $justVersion -ne 'just 1.51.0') { throw 'Wrong native just version' }
$justIdentity = [ordered]@{ path=$justExe; sha256=(Get-FileHash -LiteralPath $justExe -Algorithm SHA256).Hash; peMachine='0x8664'; version=$justVersion; archiveSha256=$justArchiveSha256 }
# Build the owning locked Zlib source with the same verified native compiler.
$zlibArchive = Join-Path $root 'zlib-1.3.2.tar.gz'
Invoke-WebRequest -Uri 'https://github.com/madler/zlib/releases/download/v1.3.2/zlib-1.3.2.tar.gz' -OutFile $zlibArchive
Assert-FileSha256 -Path $zlibArchive -Expected 'bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16'
$zlibSourceRoot = Join-Path $root 'zlib-source'
New-Item -ItemType Directory -Path $zlibSourceRoot | Out-Null
$tarExe = Get-WindowsTarExe
& $tarExe -xzf $zlibArchive -C $zlibSourceRoot
if ($LASTEXITCODE -ne 0) { throw 'Owning Zlib source extraction failed' }
$zlibSource = Join-Path $zlibSourceRoot 'zlib-1.3.2'
$makeExe = Join-Path $bin 'mingw32-make.exe'
$arExe = Join-Path $bin 'ar.exe'
$objdumpExe = Join-Path $bin 'objdump.exe'
foreach ($tool in @($makeExe, $arExe, $objdumpExe)) {
  if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Missing native Zlib build tool: $tool" }
  $bytes = [System.IO.File]::ReadAllBytes($tool)
  if ($bytes.Length -lt 64 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw "Invalid Zlib build tool PE: $tool" }
  $offset = [BitConverter]::ToInt32($bytes, 60)
  if ($offset -lt 0 -or $offset + 6 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes, $offset) -ne 17744 -or [BitConverter]::ToUInt16($bytes, $offset + 4) -ne 34404) { throw "Non-AMD64 Zlib build tool: $tool" }
}
$makeVersion = (& $makeExe '--version' | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $makeVersion -notmatch '^GNU Make ') { throw 'Invalid native GNU make version identity' }
$arVersion = (& $arExe '--version' | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $arVersion -notmatch '^GNU ar ') { throw 'Invalid native GNU ar version identity' }
Assert-FileSha256 -Path (Join-Path $zlibSource 'win32/Makefile.gcc') -Expected '71135ef48a9fcea23c3946b5b7f41ae866e248b1c1e20fd580045a593054c39f'
Push-Location $zlibSource
try {
  & $makeExe '-f' 'win32/Makefile.gcc' 'libz.a' ('CC="' + (Join-Path $bin 'gcc.exe').Replace('\', '/') + '"') ('AR="' + $arExe.Replace('\', '/') + '"')
  if ($LASTEXITCODE -ne 0) { throw 'Original upstream Zlib static target failed' }
} finally { Pop-Location }
$zlibSdk = Join-Path $env:GITHUB_WORKSPACE 'build/windows-zlib-sdk'
if (Test-Path -LiteralPath $zlibSdk) { throw 'Refusing to replace an existing Zlib SDK output' }
$zlibInclude = Join-Path $zlibSdk 'include'
$zlibLibrary = Join-Path $zlibSdk 'lib'
New-Item -ItemType Directory -Path $zlibInclude, $zlibLibrary | Out-Null
Copy-Item -LiteralPath (Join-Path $zlibSource 'zlib.h'), (Join-Path $zlibSource 'zconf.h') -Destination $zlibInclude
Copy-Item -LiteralPath (Join-Path $zlibSource 'libz.a') -Destination $zlibLibrary
$objectFormats = (& $objdumpExe '-f' (Join-Path $zlibLibrary 'libz.a') | Out-String)
if ($LASTEXITCODE -ne 0) { throw 'Owning Zlib static object inspection failed' }
$formats = [regex]::Matches($objectFormats, 'file format ([^\s]+)')
if ($formats.Count -eq 0) { throw 'Owning Zlib static archive contains no verified objects' }
foreach ($format in $formats) { if ($format.Groups[1].Value -ne 'pe-x86-64') { throw 'Non-AMD64 Zlib static object' } }
$zlibProbe = Join-Path $root 'zlib_probe.c'
$zlibBinary = Join-Path $root 'zlib_probe.exe'
[System.IO.File]::WriteAllText($zlibProbe, "#include <zlib.h>`n#include <string.h>`nint main(void) { unsigned char out[128], back[128]; uLongf n=128, m=128; const unsigned char text[]=`"own-zlib-roundtrip`"; if(strcmp(zlibVersion(),`"1.3.2`")) return 1; if(compress(out,&n,text,sizeof(text))) return 2; if(uncompress(back,&m,out,n)) return 3; return m!=sizeof(text)||memcmp(text,back,m); }`n")
& (Join-Path $bin 'gcc.exe') $zlibProbe "-I$zlibInclude" "-L$zlibLibrary" '-lz' '-o' $zlibBinary
if ($LASTEXITCODE -ne 0) { throw 'Owning Zlib header/link probe failed' }
& $zlibBinary
if ($LASTEXITCODE -ne 0) { throw 'Owning Zlib native roundtrip failed' }
$zlibFiles = [ordered]@{}
foreach ($relative in @('include/zlib.h', 'include/zconf.h', 'lib/libz.a')) {
  $zlibFiles[$relative] = (Get-FileHash -LiteralPath (Join-Path $zlibSdk $relative) -Algorithm SHA256).Hash
}
$zlibIdentity = [ordered]@{ sourceSha256='bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16'; sourceVersion='1.3.2'; files=$zlibFiles; makePath=$makeExe; makeVersion=$makeVersion; arVersion=$arVersion; makeSha256=(Get-FileHash -LiteralPath $makeExe -Algorithm SHA256).Hash; arPath=$arExe; arSha256=(Get-FileHash -LiteralPath $arExe -Algorithm SHA256).Hash; objectFormats=$objectFormats; objdumpPath=$objdumpExe; objdumpSha256=(Get-FileHash -LiteralPath $objdumpExe -Algorithm SHA256).Hash; tarPath=$tarExe; tarSha256=(Get-FileHash -LiteralPath $tarExe -Algorithm SHA256).Hash; probeSha256=(Get-FileHash -LiteralPath $zlibBinary -Algorithm SHA256).Hash }
$zlibIdentity | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $zlibSdk 'identity.json')
Add-Content -LiteralPath $env:GITHUB_ENV -Value "NIM_LIBVTERM_ZLIB_INCLUDE=$zlibInclude"
Add-Content -LiteralPath $env:GITHUB_ENV -Value "NIM_LIBVTERM_ZLIB_LIB=$zlibLibrary"
$proof = [ordered]@{ immutableSource=$revision; sourceHashes=$files; root=$root; archiveSha256=$pin['GCC_WINLIBS_SHA256']; compilers=$records; just=$justIdentity; nativeProbeSha256=(Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash; nativeProbeOutput=$output; scope='Native compiler provisioning; original monitored actions remain required' }
$proof['zlib'] = $zlibIdentity
$directory = Join-Path $env:GITHUB_WORKSPACE '.repro\windows-native-provenance'
New-Item -ItemType Directory -Force -Path $directory | Out-Null
$proof | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $directory 'native-compiler-sdk.json')
Add-Content -LiteralPath $env:GITHUB_PATH -Value $bin
Add-Content -LiteralPath $env:GITHUB_PATH -Value $justRoot
