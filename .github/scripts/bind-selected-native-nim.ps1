$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Binds the Windows x64 lane to the Nim `repro build` / `repro test` selected,
# and refuses any Nim that is not the reprobuild `nim` package's pinned
# Windows x64 tarball.
#
# Where that Nim comes from. repro.nim imports the canonical `nim` package on
# Windows, and the committed repro-tool-provisioning.toml overrides `nim` to
# `tarball` on x86_64-windows (reprobuild-pm
# spec/Per-Tool-Provisioning-Overrides.md §4.1). So the engine realizes the
# package's `tarball` arm (packages/nim.nim in repro_dsl_stdlib) instead of
# taking whatever `nim.exe` is first on PATH. The arm pins its archive by
# sha256, so this script binds to that archive. It no longer keeps a review
# keyed by the Reprobuild commit: the per-pin table of reviewed PATH Nims and
# its `installMethod == 'path'` branch are gone. A PATH-resolved Nim is now
# refused.
#
# Where the prefix lives. An overridden tarball tool realizes into the shared
# `<store root>\tool-store` (reprobuild repro_cli_support `buildToolStoreRoot`
# / `overriddenToolStoreRoot`; spec §6), and the store root is
# $REPRO_STORE_ROOT, else %LOCALAPPDATA%\repro\store, else
# %USERPROFILE%\AppData\Local\repro\store (repro_core/store_root
# `userStoreRootOrEmpty`). With no resolvable store root the engine keeps the
# checkout's own `.repro\build\repro\tool-store`, so both parents are
# accepted and nothing else is. A prefix substituted from the binary cache
# comes with no archive in the store's `downloads\`, so the members are
# compared against a fresh download of the pinned zip, checked against the
# pinned sha256, instead of against a file the engine may never have written.
# The prefix's `.repro-cache-identity.json` (reprobuild
# repro_tool_profiles/prefix_portability.nim) must record the complete cache
# key the prefix was sealed under.
#
# The script runs on the Windows x64 leg only (the workflow's `if:` and the
# architecture check below). The ARM64 leg takes its native Nim from the
# ARM64 SDK step, not from this script.

$NimArchiveSha256 = 'e6eaf87df71f83629a8877ac496bcd8cdb7755f9e860b982bb0b886e38eac1c3'
$NimArchiveUrl = 'https://github.com/metacraft-labs/nim/releases/download/nim-2.2.10-vccexe-8910b50d2d21ca1a3e982fe8b8b9bf0d8832e633/nim-2.2.10-vccexe-8910b50d2d21ca1a3e982fe8b8b9bf0d8832e633-windows-x64.zip'
$NimVersion = '2.2.10'
$NimExecutableDigest = 'blake3:b5e0e2d606410f1a0b64c4d29d6638e844ac0183f040cc09e7c325405b6870f7'
$NimPrefixIdentitySchema = 'reprobuild.tool-prefix-identity.v1'

function Get-NimStoreRoot {
  # The engine's per-user store root on Windows, in its order.
  if (-not [string]::IsNullOrEmpty($env:REPRO_STORE_ROOT)) { return [System.IO.Path]::GetFullPath($env:REPRO_STORE_ROOT) }
  if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) { return [System.IO.Path]::GetFullPath((Join-Path (Join-Path $env:LOCALAPPDATA 'repro') 'store')) }
  if (-not [string]::IsNullOrEmpty($env:USERPROFILE)) { return [System.IO.Path]::GetFullPath((Join-Path $env:USERPROFILE 'AppData\Local\repro\store')) }
  return ''
}

function Get-NimToolStores([string]$SourceRoot) {
  # The tool stores a tarball Nim prefix may be realized in: the shared one
  # under the store root, and the checkout's own when no store root resolves.
  $stores = @()
  $storeRoot = Get-NimStoreRoot
  if ($storeRoot) { $stores += ,@([System.IO.Path]::GetFullPath((Join-Path $storeRoot 'tool-store')), $storeRoot) }
  $stores += ,@([System.IO.Path]::GetFullPath((Join-Path $SourceRoot '.repro/build/repro/tool-store')), [System.IO.Path]::GetFullPath($SourceRoot))
  return ,$stores
}

function Assert-SelectedNimProfile($NimProfile, [string]$SourceRoot) {
  # Checks the selected Nim profile against the package's pinned Windows x64
  # tarball arm and returns @(prefix, boundary): the realized prefix and the
  # directory its reparse-point walk stops at.
  if ($NimProfile.installMethod -ne 'tarball') {
    throw "Selected Nim was not realized from the reprobuild nim package's tarball arm (installMethod=<$($NimProfile.installMethod)>, path=<$($NimProfile.resolvedExecutablePath)>). The Windows x64 lane takes Nim from that arm through repro-tool-provisioning.toml; a PATH Nim is refused."
  }
  # Ordered [name, actual, expected] comparisons: a refusal names every field
  # that differs (values are hashes, URLs and ids only).
  $checks = @(
    ,@('packageSelector', $NimProfile.packageSelector, 'nim')
    ,@('executableName', $NimProfile.executableName, 'nim')
    ,@('packageId', $NimProfile.packageId, "nim@$NimVersion")
    ,@('installMethod', $NimProfile.installMethod, 'tarball')
    ,@('archiveType', $NimProfile.archiveType, 'zip')
    ,@('stripComponents', $NimProfile.stripComponents, 1)
    ,@('tarballSha256', $NimProfile.tarballSha256, $NimArchiveSha256)
    ,@('tarballUrl', $NimProfile.tarballUrl, $NimArchiveUrl)
    ,@('lockIdentity', $NimProfile.lockIdentity, "tarball:nim@${NimVersion}:sha256:$NimArchiveSha256")
    ,@('declaredExecutablePath', $NimProfile.declaredExecutablePath, 'bin/nim.exe')
    ,@('resolvedExecutableDigest', $NimProfile.resolvedExecutableDigest, $NimExecutableDigest)
  )
  $mismatches = @($checks | Where-Object { $_[1] -cne $_[2] } | ForEach-Object { "$($_[0]): actual=<$($_[1])> expected=<$($_[2])>" })
  # `tarballSelectedUrl` is not identity: it records how THIS host obtained
  # the archive. The engine sets it to the URL it downloaded from, to `cache`
  # when the archive was already in `<store>\downloads` and re-hashed to the
  # pin (`verifiedDownload` in reprobuild
  # libs/repro_tool_profiles/src/repro_tool_profiles.nim), or to `existing`
  # for a reused prefix with no recorded URL (`selectedUrlFromReceipt`,
  # same file). reprobuild's own receipt digest leaves it out for that reason
  # (`TarballProvisionReceiptHostFields` in
  # libs/repro_local_store/src/repro_local_store/portable_fingerprint.nim).
  # On a warm persistent runner `cache` and `existing` are the normal values.
  # The archive's identity is bound above (tarballUrl, tarballSha256,
  # lockIdentity, resolvedExecutableDigest) and below (the sealed
  # .repro-cache-identity.json and the member-by-member comparison with a
  # fresh, hash-checked download of the pinned zip). The pinned arm declares
  # no mirror, so any other value, including an empty one, is refused.
  $acceptedSelectedUrls = @($NimArchiveUrl, 'cache', 'existing')
  if ($acceptedSelectedUrls -cnotcontains [string]$NimProfile.tarballSelectedUrl -or [string]::IsNullOrEmpty($NimProfile.tarballSelectedUrl)) {
    $mismatches += "tarballSelectedUrl: actual=<$($NimProfile.tarballSelectedUrl)> expected one of <$($acceptedSelectedUrls -join '> <')>"
  }
  if ($mismatches.Count -ne 0) {
    throw ('Selected Nim acquisition identity differs from the pinned Windows x64 tarball arm.' + [Environment]::NewLine + ($mismatches -join [Environment]::NewLine))
  }
  if ([string]::IsNullOrEmpty($NimProfile.selectedStorePath)) { throw 'Selected Nim profile names no realized prefix.' }
  $prefix = [System.IO.Path]::GetFullPath($NimProfile.selectedStorePath)
  if ($NimProfile.realizationBoundary -ne $NimProfile.selectedStorePath -or @($NimProfile.realizedStorePaths).Count -ne 1 -or $NimProfile.realizedStorePaths[0] -ne $NimProfile.selectedStorePath) {
    throw "Ambiguous Nim prefix: realizationBoundary=<$($NimProfile.realizationBoundary)> realizedStorePaths=<$(@($NimProfile.realizedStorePaths) -join ';')> selectedStorePath=<$($NimProfile.selectedStorePath)>."
  }
  if ([System.IO.Path]::GetFileName($prefix) -notmatch ('^' + [regex]::Escape($NimVersion) + '-[0-9a-f]{16}([0-9a-f]{24})?$')) {
    throw "Nim prefix directory is not a $NimVersion realization: $prefix"
  }
  $parent = [System.IO.Path]::GetDirectoryName($prefix)
  $boundary = $null
  foreach ($store in (Get-NimToolStores $SourceRoot)) {
    if ([string]::Equals($parent, (Join-Path (Join-Path $store[0] 'prefixes') 'nim'), [System.StringComparison]::OrdinalIgnoreCase)) { $boundary = $store[1]; break }
  }
  if ($null -eq $boundary) {
    throw "Nim prefix is in no tool store this checkout's engine realizes into: $prefix (accepted: $(@((Get-NimToolStores $SourceRoot) | ForEach-Object { Join-Path (Join-Path $_[0] 'prefixes') 'nim' }) -join '; '))."
  }
  $nim = Join-Path $prefix 'bin\nim.exe'
  if (-not [string]::Equals([System.IO.Path]::GetFullPath($NimProfile.resolvedExecutablePath), $nim, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Selected Nim executable does not match its realized prefix: $($NimProfile.resolvedExecutablePath)"
  }
  return ,@($prefix, $boundary)
}

function Assert-NoReparseBetween([string]$Path, [string]$Boundary) {
  # Every directory from $Path up to (not including) $Boundary is a plain
  # directory. -Force: AppData carries the Hidden attribute.
  $cursor = $Path
  while ($cursor -and $cursor.Length -gt $Boundary.Length) {
    if ((Get-Item -Force -LiteralPath $cursor).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "Selected Nim prefix traverses a reparse-point alias: $cursor" }
    $cursor = [System.IO.Path]::GetDirectoryName($cursor)
  }
  if (-not [string]::Equals($cursor, $Boundary, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Selected Nim prefix is not within its tool store: $Path" }
}

function Read-NimPrefixIdentity([string]$Prefix) {
  # The cache identity the prefix was sealed under. A prefix without one, or
  # with an incomplete one, is not one the engine sealed for this arm.
  $path = Join-Path $Prefix '.repro-cache-identity.json'
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Nim prefix has no cache identity record: $path" }
  if ((Get-Item -Force -LiteralPath $path).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "Nim prefix cache identity record is a reparse-point alias: $path" }
  try { $identity = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json } catch { throw "Nim prefix cache identity record is not JSON: $path" }
  $schema = if ($identity.PSObject.Properties['schema']) { [string]$identity.schema } else { '' }
  $key = if ($identity.PSObject.Properties['key']) { [string]$identity.key } else { '' }
  $incomplete = if ($identity.PSObject.Properties['incomplete']) { [string]$identity.incomplete } else { '' }
  if ($schema -cne $NimPrefixIdentitySchema) { throw "Nim prefix cache identity record has schema <$schema>, expected <$NimPrefixIdentitySchema>: $path" }
  if ($incomplete -ne '' -or $key -cnotmatch '^[0-9a-f]{64}$') { throw "Nim prefix cache identity is incomplete (key=<$key> incomplete=<$incomplete>): $path" }
  return $key
}

function Get-PinnedNimArchive([string]$Directory) {
  # A fresh download of the pinned zip into $Directory, refused unless it
  # hashes to the pinned sha256.
  $archive = Join-Path $Directory ('nim-libvterm-pinned-nim-' + [guid]::NewGuid().ToString('N') + '.zip')
  $previous = $ProgressPreference
  $ProgressPreference = 'SilentlyContinue'
  try { Invoke-WebRequest -UseBasicParsing -Uri $NimArchiveUrl -OutFile $archive } finally { $ProgressPreference = $previous }
  $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($actual -ne $NimArchiveSha256) {
    Remove-Item -Force -LiteralPath $archive -ErrorAction SilentlyContinue
    throw "Downloaded Nim archive does not match its pin: sha256 <$actual>, expected <$NimArchiveSha256>."
  }
  return $archive
}

function Compare-NimPrefixWithArchive([string]$Prefix, [string]$Archive) {
  # Every bin/nim.exe, config/ and lib/ member of the archive is a regular
  # file of the prefix with the same bytes. Returns relative path -> SHA-256.
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($Archive)
  $files = [ordered]@{}
  try {
    $nimEntries = @($zip.Entries | Where-Object { $_.FullName -match '^[^/]+/bin/nim.exe$' })
    if ($nimEntries.Count -ne 1) { throw 'Missing or ambiguous archive Nim executable.' }
    $archiveRoot = $nimEntries[0].FullName.Substring(0, $nimEntries[0].FullName.Length - 'bin/nim.exe'.Length)
    $entries = @($zip.Entries | Where-Object { $_.FullName -eq $nimEntries[0].FullName -or $_.FullName.StartsWith($archiveRoot + 'config/') -or $_.FullName.StartsWith($archiveRoot + 'lib/') })
    foreach ($entry in $entries) {
      if ($entry.FullName.EndsWith('/')) { continue }
      $relative = $entry.FullName.Substring($archiveRoot.Length)
      if ($relative -match '(^|/)\.\.(/|$)' -or $files.Contains($relative)) { throw "Unsafe or duplicate Nim archive member: $relative" }
      $path = [System.IO.Path]::GetFullPath((Join-Path $Prefix $relative))
      if (-not $path.StartsWith($Prefix + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Nim archive member escapes prefix: $relative" }
      if (-not (Test-Path -LiteralPath $path)) { throw "Selected Nim prefix lacks archive member: $relative" }
      $item = Get-Item -Force -LiteralPath $path
      if ($item.PSIsContainer -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { throw "Nim member is not a regular realized file: $relative" }
      $stream = $entry.Open()
      $algorithm = [System.Security.Cryptography.SHA256]::Create()
      try { $archiveFileSha = ([BitConverter]::ToString($algorithm.ComputeHash($stream))).Replace('-', '') }
      finally { $stream.Dispose(); $algorithm.Dispose() }
      $fileSha = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
      if ($fileSha -ne $archiveFileSha) { throw "Selected Nim differs from the pinned archive: $relative" }
      $files[$relative] = $fileSha
    }
  } finally { $zip.Dispose() }
  foreach ($required in @('bin/nim.exe', 'config/nim.cfg', 'lib/system.nim', 'lib/pure/times.nim', 'lib/std/monotimes.nim', 'lib/pure/asyncdispatch.nim')) {
    if (-not $files.Contains($required)) { throw "Missing realized Nim closure member: $required" }
  }
  return $files
}

if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64') { throw 'Native x64 Nim binding does not qualify ARM64.' }
$root = [System.IO.Path]::GetFullPath($env:GITHUB_WORKSPACE)
$head = (& git -C $root rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $head -ne $env:GITHUB_SHA) { throw 'Native Nim source HEAD is not the current tested checkout.' }
$before = [ordered]@{}
foreach ($relative in @('repro.nim', 'repro.lock', 'repro-tool-provisioning.toml', 'flake.lock', 'config.nims', 'Justfile', '.github/scripts/bind-selected-native-nim.ps1')) {
  $before[$relative] = (Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash
}
$proof = [ordered]@{ sourceHead=$head; sourceFiles=$before; scope='Same action-selected native x64 Nim, the reprobuild nim package tarball arm; no historical compiler transfer' }
$directory = Join-Path $root '.repro/windows-native-provenance'
$prefix = $null
$download = $null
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
  if ($selected.Count -ne 1) { throw "Missing or ambiguous selected Nim profile (keyed entries seen: $entryCount; distinct Nim identities: $($selected.Count))." }
  $chosen = @($selected.Values)[0]
  $inspectionPath = $chosen.path
  $nimProfile = $chosen.profile
  try { $placement = Assert-SelectedNimProfile $nimProfile $root }
  catch { throw ($_.Exception.Message + [Environment]::NewLine + "chosen inspection entry: $inspectionPath") }
  $prefix = $placement[0]
  Assert-NoReparseBetween $prefix $placement[1]
  $nim = Join-Path $prefix 'bin\nim.exe'
  $proof.prefixCacheKey = Read-NimPrefixIdentity $prefix
  $temp = if (-not [string]::IsNullOrEmpty($env:RUNNER_TEMP)) { $env:RUNNER_TEMP } else { [System.IO.Path]::GetTempPath() }
  $download = Get-PinnedNimArchive $temp
  $files = Compare-NimPrefixWithArchive $prefix $download
  $bytes = [System.IO.File]::ReadAllBytes($nim)
  if ($bytes.Length -lt 64 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw 'Invalid native Nim PE.' }
  $offset = [BitConverter]::ToInt32($bytes, 60)
  if ($offset -lt 0 -or $offset + 6 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes, $offset) -ne 17744 -or [BitConverter]::ToUInt16($bytes, $offset + 4) -ne 34404) { throw 'Nim is not native AMD64.' }
  $version = (& $nim --version | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $version -notmatch ('^Nim Compiler Version ' + [regex]::Escape($NimVersion) + ' \[Windows: amd64\]')) { throw "Wrong selected native Nim version: $version" }
  $proof.inspectionSha256 = (Get-FileHash -LiteralPath $inspectionPath -Algorithm SHA256).Hash
  $proof.profile = $nimProfile
  $proof.archiveSha256 = $NimArchiveSha256
  $proof.nimPath = $nim
  $proof.peMachine = '0x8664'
  $proof.version = $version
  $proof.archiveMatchedFiles = $files
} catch { $proof.failure = $_.Exception.Message }
finally {
  if ($download) { Remove-Item -Force -LiteralPath $download -ErrorAction SilentlyContinue }
  $proof.finalHead = (& git -C $root rev-parse HEAD).Trim()
  $proof.sourceUnchanged = $proof.finalHead -eq $head
  foreach ($relative in $before.Keys) {
    if ((Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash -ne $before[$relative]) { $proof.sourceUnchanged = $false }
  }
  if (-not $proof.sourceUnchanged) { $proof.failure = 'Source changed during native Nim binding.' }
  $proof | ConvertTo-Json -Depth 12 | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $directory 'selected-native-nim.json')
}
if ($proof.Contains('failure')) { throw $proof.failure }
Add-Content -LiteralPath $env:GITHUB_PATH -Value (Join-Path $prefix 'bin')
