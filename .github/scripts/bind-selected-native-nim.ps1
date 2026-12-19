$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64') { throw 'Native x64 Nim binding does not qualify ARM64.' }
$root = [System.IO.Path]::GetFullPath($env:GITHUB_WORKSPACE)
$head = (& git -C $root rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $head -ne $env:GITHUB_SHA) { throw 'Native Nim source HEAD is not the current tested checkout.' }
$before = [ordered]@{}
foreach ($relative in @('repro.nim', 'repro.lock', 'flake.lock', 'config.nims', 'Justfile', '.github/scripts/bind-selected-native-nim.ps1')) {
  $before[$relative] = (Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash
}
$proof = [ordered]@{ sourceHead=$head; sourceFiles=$before; scope='Same action-selected acquired native x64 Nim for original crosschecks; no historical compiler transfer' }
$directory = Join-Path $root '.repro/windows-native-provenance'
try {
  $census = Get-Content -Raw -LiteralPath (Join-Path $directory 'ambient-executables.json') | ConvertFrom-Json
  if ($census.sourceHead -ne $head) { throw 'Prior source-bound census is stale.' }
  foreach ($file in $census.sourceFiles) {
    if (-not $before.Contains($file.path) -or $before[$file.path] -ne $file.sha256) { throw 'Current source differs from pre-typed census.' }
  }
  # Read the keyed tool-identity entries, not the stable
  # `path-only-tool-identities.inspect.json`: the stable file holds whichever
  # resolution in this checkout ran LAST, and `repro test` (whose target
  # closure names no declared tool) runs after `repro build` and rewrites it
  # with `"profiles": []` (keyedToolIdentityPaths in repro_cli_support.nim
  # documents the stable files as non-authoritative). Each keyed entry is the
  # identity resolved for one key; the selected Nim must be one and the same
  # in every entry that names a Nim.
  $cacheDirectory = Join-Path $root '.repro/build/repro/tool-identity-cache'
  $selected = @{}
  $fingerprints = @{}
  $entryCount = 0
  foreach ($entry in @(Get-ChildItem -LiteralPath $cacheDirectory -Filter '*.inspect.json' -File)) {
    $candidate = Get-Content -Raw -LiteralPath $entry.FullName | ConvertFrom-Json
    $entryCount++
    if ($candidate.projectName -ne 'nim_libvterm') { throw 'Foreign selected tool inspection.' }
    # Every entry in this checkout must come from the same project interface
    # (the same repro.nim); an entry left by another interface is not evidence
    # about the Nim that built these tests.
    $fingerprints[[string]$candidate.interfaceFingerprint] = $true
    $found = @($candidate.profiles | Where-Object { $_.packageSelector -eq 'nim' -or $_.executableName -eq 'nim' })
    if ($found.Count -eq 0) { continue }
    if ($found.Count -ne 1) { throw 'Missing or ambiguous selected Nim profile.' }
    $identity = ($found[0].installMethod, $found[0].packageId, $found[0].resolvedExecutablePath, $found[0].resolvedExecutableDigest, $found[0].selectedStorePath, $found[0].tarballSha256) -join '|'
    if (-not $selected.ContainsKey($identity)) { $selected[$identity] = [pscustomobject]@{ path = $entry.FullName; profile = $found[0] } }
  }
  if ($fingerprints.Count -ne 1 -or $fingerprints.ContainsKey('')) { throw 'Foreign selected tool inspection.' }
  if ($selected.Count -ne 1) { throw 'Missing or ambiguous selected Nim profile.' }
  $chosen = @($selected.Values)[0]
  $inspectionPath = $chosen.path
  $profiles = @($chosen.profile)
  $profile = $profiles[0]
  $expectedVersion = '2.2.10'
  if ($profile.installMethod -eq 'path') {
    # REVIEWED IDENTITY, re-reviewed 2026-11-18 for the fleet-pinned engine
    # (operator decision on isonim-pm issues/2026-11-18-nim-libvterm-windows-
    # x64-native-nim-binding-rejects-the-nim-the-fleet-pinned-engine-selects.md,
    # which holds the review evidence). The engine provisions Nim 2.2.8 from
    # https://nim-lang.org/download/nim-2.2.8_x64.zip, archive sha256
    # 11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c
    # (windows/toolchain-versions.env NIM_WIN_X64_SHA256), into
    # %LOCALAPPDATA%\reprobuild\toolchains\nim\2.2.8\prebuilt\nim-2.2.8.
    # That archive's bin/nim.exe has SHA-256 6179EC4B...; reprobuild's
    # windows/raise-nim-stack.ps1 patches SizeOfStackReserve to 128 MiB in place
    # on hosts that ran a reprobuild release job (observed on win-ci-bare-001),
    # giving 1670A23F... (verified: the archive's nim.exe with that one field
    # set to 134217728 hashes to exactly that). These two exact identities are
    # the whole review; there is no pattern.
    #
    # The review binds to the Reprobuild commit whose engine provisions the
    # Nim, keyed by that commit. CI runs the fleet pin, `pins/reprobuild.json`
    # in metacraft-labs/metacraft-github-actions, which setup-dev-env reports
    # as `repro-commit` (REPRO_COMMIT here, with its origin in REPRO_ORIGIN).
    # A pin bump therefore needs a new entry from someone who re-reviewed the
    # Nim the new engine provisions. An entry is copied forward under a new key
    # only when the provisioning files are byte-identical to a reviewed
    # commit's, and it then names that commit and who verified it (manager
    # answer (1) of 2026-11-27, metacraft-pm
    # milestones/Single-Tool-Pins.milestones.org). A commit with no entry
    # fails closed.
    $reviewedPathNim = @{
      # d1bf1f06 (v0.2.34). Re-reviewed in cdcb85d (2026-11-25): the same
      # Nim 2.2.8 x64 archive into the same prefix, and a byte-identical
      # windows/raise-nim-stack.ps1, so both identities above still hold.
      'd1bf1f065aca01b90c3bbdddc57d14e977f49e1a' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # e6c41d0a (v0.2.38): carried forward from reviewed rev d1bf1f06,
      # byte-identical (verified by tool-pins agent, 2026-11-27). The Nim
      # provisioning is the same at both commits: windows/ensure-nim.ps1 and
      # windows/raise-nim-stack.ps1 are byte-identical, toolchain-versions.env
      # keeps NIM_VERSION=2.2.8 and NIM_WIN_X64_SHA256, and the
      # toolchain-utils.ps1 changes touch only the PE import / DLL closure
      # audit, which ensure-nim.ps1 does not call. The version, the archive
      # sha256 and both nim.exe identities below were recomputed from
      # nim-lang.org's nim-2.2.8_x64.zip (unpatched, and with
      # SizeOfStackReserve set to 134217728) and equal the d1bf1f06 entry.
      'e6c41d0ab7b5f85cb41059064320c787bc14ca6c' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 89a3b0f5 (v0.2.38): carried forward from reviewed rev e6c41d0a,
      # byte-identical (verified by the ct-review agent, 2026-11-30).
      # windows/ensure-nim.ps1, raise-nim-stack.ps1, toolchain-utils.ps1 and
      # toolchain-versions.env have the same git blobs at both commits, and
      # no file under windows/ or any Nim package recipe changes between
      # them, so the Nim the engine provisions is the same.
      '89a3b0f57f7a95a832aff040c38c5ef065545d87' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 44152a6d (v0.2.38): carried forward from reviewed rev 89a3b0f5,
      # byte-identical (verified by the ct-review agent, 2026-12-01).
      # windows/ensure-nim.ps1, raise-nim-stack.ps1, toolchain-utils.ps1 and
      # toolchain-versions.env have the same git blobs at both commits, and
      # no file under windows/ or any Nim package recipe changes between
      # them, so the Nim the engine provisions is the same.
      '44152a6de092454d28de1e37192adced0329362b' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # bfcb795f (v0.2.38): carried forward from reviewed rev 44152a6d,
      # byte-identical (verified by the ct-review agent, 2026-12-02).
      # windows/ensure-nim.ps1, raise-nim-stack.ps1, toolchain-utils.ps1 and
      # toolchain-versions.env have the same git blobs at both commits, and
      # no file under windows/ or any Nim package recipe changes between
      # them, so the Nim the engine provisions is the same.
      'bfcb795f7272b1c3fb878ebea1da044ce154f722' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 3e219067 (v0.2.38): carried forward from reviewed rev bfcb795f
      # (reviewed by the ct-review agent, 2026-12-03). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1 and toolchain-versions.env
      # have the same git blobs at both commits and nothing under windows/
      # changes, so the Nim the engine provisions (version, archive, nim.exe)
      # is the same. The Nim package recipe did change (eec0aacecb, nim.nim
      # +64/-25): it only chooses the debug-information flags of `nim c`
      # edges (-g0 and -Wl,-S for the gcc family, --debugger:native for
      # debugInfo=full) and does not touch provisioning.
      '3e219067023a25db49132c427de19227ef2be12c' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 7c1fa573 (v0.2.38): carried forward from reviewed rev 3e219067
      # (reviewed by the ct-review agent, 2026-12-04). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 3e219067..7c1fa573, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '7c1fa573fbc9349c979669fb8c20e5d6ca071cc5' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 966f1503 (v0.2.38): carried forward from reviewed rev 7c1fa573
      # (reviewed by the ct-review agent, 2026-12-05). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 7c1fa573..966f1503, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '966f1503976a41df11c0e693142eb0e971e43058' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # d525c28b (v0.2.38): carried forward from reviewed rev 966f1503
      # (reviewed by the ct-review agent, 2026-12-06). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 966f1503..d525c28b, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      'd525c28bd5422b41ab669c34ce90ec506b563d38' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # f4029128 (v0.2.38): carried forward from reviewed rev d525c28b
      # (reviewed by the ct-review agent, 2026-12-07). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1 and toolchain-versions.env
      # are unchanged in d525c28b..f4029128, and so are two of the three
      # nim.nim recipes. The third, repro_dsl_stdlib packages/nim.nim
      # (3d63c082 -> 819ba04a, 3656759f1), differs in comments only, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      'f4029128638e6016995b8da1f9ec25810c4eaf15' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 630863ad (v0.2.38): carried forward from reviewed rev f4029128
      # (reviewed by the ct-review agent, 2026-12-09). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in f4029128..630863ad, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '630863ad0a64d8e3a0f750f19adcf1332c5c3c3f' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 988974bf (v0.2.38): carried forward from reviewed rev 630863ad
      # (reviewed by the ct-review agent, 2026-12-09). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 630863ad..988974bf, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '988974bf740dde6612312a72fcc62b3e6a97b764' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 2075be95 (v0.2.38): carried forward from reviewed rev 988974bf
      # (reviewed by the ct-review agent, 2026-12-10). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 988974bf..2075be95, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '2075be954a7872f4a9edea8f3e150e6837586170' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 7925def1 (v0.2.38): carried forward from reviewed rev 2075be95
      # (reviewed by the ct-review agent, 2026-12-11). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env and
      # the three nim.nim recipes are unchanged in 2075be95..7925def1, so the
      # Nim the engine provisions (version, archive, nim.exe) is the same.
      '7925def1228c7e617739424128fcfb6afc125a5f' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # 59bfc5b7 (v0.2.38): owner-reviewed by the ct-review agent, 2026-12-19
      # (an automated agent review, not a human one). In 7925def1..59bfc5b7
      # the Nim fork flake input moves 7f04ee8e -> 10fef47b (std/unittest's
      # test-only protocol) and reprobuild 4a85aa645 adds the
      # nim-exec-protocols source; both feed the Nix-built Nim and the
      # engine's own build, not the native PATH Nim. windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1, toolchain-versions.env,
      # the three nim.nim recipes and the catalog's Nim recipes
      # (reprobuild-packages bd86595b..fa2b609f only adds packages) are
      # unchanged, so the engine still provisions nim-lang.org's
      # nim-2.2.8_x64.zip. Recomputed from that archive: its sha256, and
      # bin/nim.exe's sha256 and blake3 unpatched and with
      # SizeOfStackReserve set to 134217728, equal the values below.
      '59bfc5b74efd5fcc373a90f371a210c67c36664f' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
      # b2b722ef (v0.2.38): owner-reviewed by the ct-review agent, 2026-12-19
      # (an automated agent review, not a human one). windows/ensure-nim.ps1,
      # raise-nim-stack.ps1, toolchain-utils.ps1 and toolchain-versions.env
      # have the same git blobs at both commits, and nothing under windows/
      # changes in 59bfc5b7..b2b722ef. The Nim fork stays at 10fef47b. Two of
      # the three nim.nim recipes are unchanged; the stdlib recipe changes in
      # 8bf5fbc3c in its Nix (Linux) arm only (nixpkgs#nim from eec3e392 ->
      # the stdlib expression nix/nim-2.2.10), and its Scoop arm is
      # unchanged. The native PATH Nim is still nim-lang.org's
      # nim-2.2.8_x64.zip, whose sha256 and nim.exe identities were
      # recomputed for 59bfc5b7 and equal the values below.
      'b2b722ef02fbdb65daa045a0eaea39d749b0ffea' = @{
        version = '2.2.8'
        archiveSha256 = '11fe2415a64a791b899cc78e2eeacdde93b5f122f2fabc447db36d38002bfb8c'
        identities = @(
          @{ blake3 = 'blake3:8d42d677439c59b4c4ab37ac62b8f5a707aca621f9e15ada89b81321b28c166a'; sha256 = '6179EC4B30EE26F6352E55B915603554E2C86F1D38895698156EFB54A5438A84' },
          @{ blake3 = 'blake3:36b62021a40c9e0101b7f8017478534a151cee6e4c7ce3af5b4fd18ad1946fa8'; sha256 = '1670A23F7292F271C667447C754BBE0EF04756776992672ED8E3DE40EF94B8D9' }
        )
      }
    }
    if ($env:REPRO_ORIGIN -ne 'pin') { throw "The reviewed native Nim follows the fleet Reprobuild pin; setup-dev-env reported origin '$($env:REPRO_ORIGIN)'." }
    $engine = "$env:REPRO_COMMIT"
    if ($engine -notmatch '^[0-9a-f]{40}$') { throw "setup-dev-env reported no full Reprobuild commit (REPRO_COMMIT='$engine')." }
    if (-not $reviewedPathNim.ContainsKey($engine)) { throw "No reviewed native Nim entry for reprobuild $engine; re-review the Nim that engine provisions and add it, with who reviewed it, to `$reviewedPathNim in .github/scripts/bind-selected-native-nim.ps1." }
    $review = $reviewedPathNim[$engine]
    $expectedVersion = $review.version
    if ([string]::IsNullOrEmpty($env:LOCALAPPDATA)) { throw 'LOCALAPPDATA is unset; cannot locate the engine-provisioned Nim.' }
    $reviewedPrefix = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA "reprobuild\toolchains\nim\$expectedVersion\prebuilt\nim-$expectedVersion"))
    $reviewedArchiveSha = $review.archiveSha256
    $reviewedIdentities = $review.identities
    $nim = [System.IO.Path]::GetFullPath($profile.resolvedExecutablePath)
    $reviewed = @($reviewedIdentities | Where-Object { $_.blake3 -eq $profile.resolvedExecutableDigest })
    if ($reviewed.Count -ne 1 -or $profile.packageSelector -ne 'nim' -or $profile.packageId -ne 'nim' -or $profile.executableName -ne 'nim' -or $profile.declaredExecutablePath -ne 'nim' -or $nim -ne (Join-Path $reviewedPrefix 'bin\nim.exe') -or $profile.selectedStorePath -ne '' -or $profile.lockIdentity -ne '' -or @($profile.realizedStorePaths).Count -ne 0 -or $profile.tarballUrl -ne '' -or $profile.tarballSha256 -ne '') { throw 'Unreviewed native PATH Nim profile.' }
    $archiveMarker = (Get-Content -LiteralPath (Join-Path (Split-Path $reviewedPrefix -Parent) 'nim.archive.sha256') -ErrorAction Stop | Select-Object -First 1).Trim().ToLowerInvariant()
    if ($archiveMarker -ne $reviewedArchiveSha) { throw 'Engine-provisioned Nim was not installed from the reviewed archive.' }
    # Later steps see the selected compiler first (it is added to GITHUB_PATH
    # below); make this step see the same PATH before checking the lookup.
    $env:PATH = (Join-Path ([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($nim))) 'bin') + [System.IO.Path]::PathSeparator + $env:PATH
    $applications = @(@(Get-Command nim -CommandType Application -All -ErrorAction Stop).Source | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
    if ($applications.Count -lt 1 -or $applications[0] -ne $nim) { throw 'Native PATH lookup differs from the selected action.' }
    $candidates = @(@(@($census.executables | Where-Object name -eq 'nim').executableCandidates) | Where-Object { [System.IO.Path]::GetFullPath($_.path) -eq $nim })
    if ($candidates.Count -ne 1 -or $candidates[0].sha256 -ne $reviewed[0].sha256) { throw 'Selected native PATH compiler differs from the source-bound census.' }
    if ((Get-FileHash -LiteralPath $nim -Algorithm SHA256).Hash -ne $candidates[0].sha256) { throw 'Selected native PATH executable bytes changed.' }
    $prefix = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($nim))
    foreach ($path in @($nim, (Join-Path $prefix 'bin'), (Join-Path $prefix 'config'), (Join-Path $prefix 'lib'))) {
      if ((Get-Item -LiteralPath $path).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Native PATH compiler member is a reparse alias.' }
    }
    $cursor = $prefix
      # -Force: AppData and similar profile directories carry the Hidden attribute, which Get-Item refuses without it.
    while ($cursor) {
      if ((Get-Item -Force -LiteralPath $cursor).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Native PATH prefix traverses a reparse alias.' }
      $cursor = [System.IO.Path]::GetDirectoryName($cursor)
    }
    $files = [ordered]@{ 'bin/nim.exe'=$candidates[0].sha256 }
    foreach ($subdir in @('config','lib')) {
      foreach ($item in Get-ChildItem -LiteralPath (Join-Path $prefix $subdir) -Recurse -Force) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Native PATH compiler closure includes a reparse alias.' }
        if ($item.PSIsContainer) { continue }
        $relative = $item.FullName.Substring($prefix.Length + 1).Replace('\','/')
        if ($files.Contains($relative)) { throw 'Duplicate native PATH closure member.' }
        $files[$relative] = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
      }
    }
    $configExpected = @{ 'config/nim.cfg'='AE2B00FCF124E9692C497E4520EB24C2B1F871236F4D7DEF5078191548B49DF0'; 'config/config.nims'='4374064E561486E481427F3077F6670354874A69F2CAD04F2663753B8753E8B9'; 'lib/nimbase.h'='28491D05916EAB446DE054370808030B33B63FD5623DCD454212ADEC27EE934D' }
    foreach ($relative in $configExpected.Keys) {
      if (-not $files.Contains($relative) -or $files[$relative] -ne $configExpected[$relative]) { throw "Unreviewed native PATH compiler configuration: $relative" }
    }
    foreach ($required in @('lib/system.nim','lib/pure/times.nim','lib/std/monotimes.nim','lib/pure/asyncdispatch.nim')) {
      if (-not $files.Contains($required)) { throw "Missing native PATH standard library: $required" }
    }
    $proof.nativePathMatchedFiles = $files
    $proof.bindingVariant = "already-selected-native-path-$expectedVersion"
    $proof.reviewedEngine = $engine
  } else {
  $archiveSha = 'e6eaf87df71f83629a8877ac496bcd8cdb7755f9e860b982bb0b886e38eac1c3'
  # Ordered [name, actual, expected] comparisons: the same conjuncts as before,
  # but a refusal now names every field that differs (values are hashes, URLs
  # and ids only) and which keyed inspection entry supplied the profile.
  $acquisitionChecks = @(
    ,@('packageSelector', $profile.packageSelector, 'nim')
    ,@('executableName', $profile.executableName, 'nim')
    ,@('packageId', $profile.packageId, 'nim@2.2.10')
    ,@('installMethod', $profile.installMethod, 'tarball')
    ,@('archiveType', $profile.archiveType, 'zip')
    ,@('stripComponents', $profile.stripComponents, 1)
    ,@('tarballSha256', $profile.tarballSha256, $archiveSha)
    ,@('tarballUrl', $profile.tarballUrl, 'https://github.com/metacraft-labs/nim/releases/download/nim-2.2.10-vccexe-8910b50d2d21ca1a3e982fe8b8b9bf0d8832e633/nim-2.2.10-vccexe-8910b50d2d21ca1a3e982fe8b8b9bf0d8832e633-windows-x64.zip')
    ,@('tarballSelectedUrl', $profile.tarballSelectedUrl, $profile.tarballUrl)
    ,@('declaredExecutablePath', $profile.declaredExecutablePath, 'bin/nim.exe')
    ,@('resolvedExecutableDigest', $profile.resolvedExecutableDigest, 'blake3:b5e0e2d606410f1a0b64c4d29d6638e844ac0183f040cc09e7c325405b6870f7')
  )
  $acquisitionMismatches = @($acquisitionChecks | Where-Object { $_[1] -ne $_[2] } | ForEach-Object { "$($_[0]): actual=<$($_[1])> expected=<$($_[2])>" })
  if ($acquisitionMismatches.Count -ne 0) {
    throw ('Selected Nim acquisition identity differs from the reviewed current profile.' + [Environment]::NewLine + ($acquisitionMismatches -join [Environment]::NewLine) + [Environment]::NewLine + "chosen inspection entry: $inspectionPath" + [Environment]::NewLine + "keyed entries seen: $($entryCount); distinct Nim identities: $($selected.Count)")
  }
  $prefix = [System.IO.Path]::GetFullPath($profile.selectedStorePath)
  $prefixParent = [System.IO.Path]::GetFullPath((Join-Path $root '.repro/build/repro/tool-store/prefixes/nim'))
  if ([System.IO.Path]::GetDirectoryName($prefix) -ne $prefixParent -or $profile.lockIdentity -ne "tarball:nim@2.2.10:sha256:$archiveSha" -or $profile.realizationBoundary -ne $profile.selectedStorePath -or @($profile.realizedStorePaths).Count -ne 1 -or $profile.realizedStorePaths[0] -ne $profile.selectedStorePath) { throw 'Foreign or ambiguous Nim prefix.' }
  $cursor = $prefix
  while ($cursor.Length -gt $root.Length) {
    if ((Get-Item -LiteralPath $cursor).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Selected Nim prefix traverses a reparse-point alias.' }
    $cursor = [System.IO.Path]::GetDirectoryName($cursor)
  }
  if ($cursor -ne $root) { throw 'Selected Nim prefix is not within the owning source root.' }
  $nim = Join-Path $prefix 'bin/nim.exe'
  if ([System.IO.Path]::GetFullPath($profile.resolvedExecutablePath) -ne [System.IO.Path]::GetFullPath($nim)) { throw 'Selected Nim executable does not match its acquired prefix.' }
  $archive = Join-Path $root ".repro/build/repro/tool-store/downloads/$archiveSha.archive"
  if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -ne $archiveSha) { throw 'Missing or wrong acquired Nim archive.' }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($archive)
  $files = [ordered]@{}
  try {
    $nimEntries = @($zip.Entries | Where-Object { $_.FullName -match '^[^/]+/bin/nim.exe$' })
    if ($nimEntries.Count -ne 1) { throw 'Missing or ambiguous archive Nim executable.' }
    $archiveRoot = $nimEntries[0].FullName.Substring(0, $nimEntries[0].FullName.Length - 'bin/nim.exe'.Length)
    $entries = @($zip.Entries | Where-Object { $_.FullName -eq $nimEntries[0].FullName -or $_.FullName.StartsWith($archiveRoot + 'config/') -or $_.FullName.StartsWith($archiveRoot + 'lib/') })
    foreach ($entry in $entries) {
      if ($entry.FullName.EndsWith('/')) { continue }
      $relative = $entry.FullName.Substring($archiveRoot.Length)
      if ($relative -match '(^|/)\.\.(/|$)' -or $files.Contains($relative)) { throw 'Unsafe or duplicate Nim archive member.' }
      $path = [System.IO.Path]::GetFullPath((Join-Path $prefix $relative))
      if (-not $path.StartsWith($prefix + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { throw 'Nim archive member escapes prefix.' }
      $item = Get-Item -LiteralPath $path
      if ($item.PSIsContainer -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { throw 'Nim member is not a regular acquired file.' }
      $stream = $entry.Open()
      $algorithm = [System.Security.Cryptography.SHA256]::Create()
      try { $archiveFileSha = ([BitConverter]::ToString($algorithm.ComputeHash($stream))).Replace('-', '') }
      finally { $stream.Dispose(); $algorithm.Dispose() }
      $fileSha = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
      if ($fileSha -ne $archiveFileSha) { throw "Selected Nim differs from acquired archive: $relative" }
      $files[$relative] = $fileSha
    }
  } finally { $zip.Dispose() }
  foreach ($required in @('bin/nim.exe', 'config/nim.cfg', 'lib/system.nim', 'lib/pure/times.nim', 'lib/std/monotimes.nim', 'lib/pure/asyncdispatch.nim')) {
    if (-not $files.Contains($required)) { throw "Missing acquired Nim closure member: $required" }
  }
  }
  $bytes = [System.IO.File]::ReadAllBytes($nim)
  if ($bytes.Length -lt 64 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw 'Invalid native Nim PE.' }
  $offset = [BitConverter]::ToInt32($bytes, 60)
  if ($offset -lt 0 -or $offset + 6 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes, $offset) -ne 17744 -or [BitConverter]::ToUInt16($bytes, $offset + 4) -ne 34404) { throw 'Nim is not native AMD64.' }
  $version = (& $nim --version | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $version -notmatch ('^Nim Compiler Version ' + [regex]::Escape($expectedVersion) + ' \[Windows: amd64\]')) { throw 'Wrong selected native Nim version.' }
  $proof.inspectionSha256 = (Get-FileHash -LiteralPath $inspectionPath -Algorithm SHA256).Hash
  $proof.profile = $profile
  if ($profile.installMethod -eq 'tarball') { $proof.archiveSha256 = $archiveSha }
  $proof.nimPath = $nim
  $proof.peMachine = '0x8664'
  $proof.version = $version
  if ($profile.installMethod -eq 'tarball') { $proof.archiveMatchedFiles = $files }
} catch { $proof.failure = $_.Exception.Message }
finally {
  $proof.finalHead = (& git -C $root rev-parse HEAD).Trim()
  $proof.sourceUnchanged = $proof.finalHead -eq $head
  foreach ($relative in $before.Keys) {
    if ((Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash -ne $before[$relative]) { $proof.sourceUnchanged = $false }
  }
  if ($proof.Contains('nativePathMatchedFiles')) {
    try {
      $cursor = $prefix
      while ($cursor) {
        if ((Get-Item -Force -LiteralPath $cursor).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Native PATH ancestry changed to a reparse alias.' }
        $cursor = [System.IO.Path]::GetDirectoryName($cursor)
      }
      $bin = Get-Item -LiteralPath (Join-Path $prefix 'bin')
      if (-not $bin.PSIsContainer -or ($bin.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { throw 'Final native PATH bin is not a plain directory.' }
      $current = [ordered]@{}
      $members = @((Get-Item -LiteralPath $nim))
      foreach ($subdir in @('config','lib')) {
        $parent = Get-Item -LiteralPath (Join-Path $prefix $subdir)
        if (-not $parent.PSIsContainer -or ($parent.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { throw 'Native PATH closure directory changed.' }
        $members += @(Get-ChildItem -LiteralPath $parent.FullName -Recurse -Force)
      }
      foreach ($item in $members) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'Native PATH closure now includes a reparse alias.' }
        if ($item.PSIsContainer) { continue }
        $relative = $item.FullName.Substring($prefix.Length + 1).Replace('\','/')
        if ($current.Contains($relative)) { throw 'Duplicate final native PATH closure member.' }
        $current[$relative] = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
      }
      if ($current.Count -ne $proof.nativePathMatchedFiles.Count) { throw 'Native PATH closure member census changed.' }
      foreach ($relative in $proof.nativePathMatchedFiles.Keys) {
        if (-not $current.Contains($relative) -or $current[$relative] -ne $proof.nativePathMatchedFiles[$relative]) { throw 'Native PATH compiler closure changed during binding.' }
      }
      $applications = @(@(Get-Command nim -CommandType Application -All -ErrorAction Stop).Source | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
      if ($applications.Count -lt 1 -or $applications[0] -ne $nim) { throw 'Final native PATH lookup differs from selected compiler.' }
      $proof.finalNativePathMatchedFiles = $current
    } catch { $proof.failure = $_.Exception.Message }
  }
  if (-not $proof.sourceUnchanged) { $proof.failure = 'Source changed during native Nim binding.' }
  $proof | ConvertTo-Json -Depth 12 | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $directory 'selected-native-nim.json')
}
if ($proof.Contains('failure')) { throw $proof.failure }
Add-Content -LiteralPath $env:GITHUB_PATH -Value (Join-Path $prefix 'bin')
