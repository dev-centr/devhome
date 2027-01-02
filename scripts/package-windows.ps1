#Requires -Version 7
<#
.SYNOPSIS
  Stage DevHome Windows payload, emit update-config.kdl, then build setup.exe, portable zip, optional MSI, SHA256SUMS, and canonical latest.json.
#>
param(
    [string]$Version = "",
    [string]$RepoRoot = "",
    [string]$ExePath = "",
    [string]$RouterPath = "",
    [string]$HelpersdPath = "",
    [string]$ReloadPath = "",
    [string]$LicensePath = "",
    [string]$NsiPath = "",
    [string]$MsiGenerator = "",
    [string]$DistDir = ""
)

$ErrorActionPreference = "Stop"

function Resolve-RepoRoot([string]$hint) {
    if ($hint) { return (Resolve-Path $hint).Path }
    return (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
}

function Slant([string]$path) {
    return $path.Replace("\", "/")
}

function Require-File([string]$path, [string]$label) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "$label not found: $path"
    }
}

function Emit-UpdateConfigFromInstallerKdl([string]$repoRoot, [string]$outPath, [string]$ver) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $ibex = Get-Command ibex -ErrorAction SilentlyContinue
    if ($ibex) {
        & $ibex.Source emit-update-config $repoRoot "--out=$outPath" "--version=$ver"
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $outPath -PathType Leaf)) {
            return
        }
        Write-Warning "ibex emit-update-config exited with $LASTEXITCODE; using PowerShell fallback"
    }

    $kdlPath = Join-Path $repoRoot "installer.kdl"
    Require-File $kdlPath "installer.kdl"
    $text = [System.IO.File]::ReadAllText($kdlPath, $utf8NoBom)
    $appId = "org.devcentr.DevHome"
    $appName = "DevHome"
    $channel = "stable"
    $repo = ""
    $wingetId = ""
    $homebrewCask = ""
    $msStoreUrl = ""
    $policy = ""
    $feeds = New-Object System.Collections.Generic.List[string]
    $mirrors = New-Object System.Collections.Generic.List[string]

    $depth = 0
    $updatesDepth = -1
    $installerDepth = -1
    foreach ($raw in ($text -split "\r?\n")) {
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith("//") -or $line.StartsWith("#")) { continue }
        if ($line -match "^installer\s*\{$") { $depth++; $installerDepth = $depth; continue }
        if ($line -match "^updates\s*\{$") { $depth++; $updatesDepth = $depth; continue }
        if ($line.EndsWith("{")) { $depth++; continue }
        if ($line -eq "}" -or $line -eq "};") {
            if ($depth -eq $updatesDepth) { $updatesDepth = -1 }
            if ($depth -eq $installerDepth) { $installerDepth = -1 }
            if ($depth -gt 0) { $depth-- }
            continue
        }
        $m = [regex]::Match($line, '^([A-Za-z0-9_-]+)\s+"([^"]*)"')
        if (-not $m.Success) { continue }
        $k = $m.Groups[1].Value
        $v = $m.Groups[2].Value
        if ($depth -eq $updatesDepth) {
            switch ($k) {
                "channel" { $channel = $v }
                "repo" { $repo = $v }
                "feed" { $feeds.Add($v) }
                "mirror" { $mirrors.Add($v) }
                "winget-id" { $wingetId = $v }
                "homebrew-cask" { $homebrewCask = $v }
                "ms-store-url" { $msStoreUrl = $v }
                "policy" { $policy = $v }
            }
        } elseif ($depth -eq $installerDepth) {
            switch ($k) {
                "id" { $appId = $v }
                "name" { $appName = $v }
            }
        }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("update-config {")
    $lines.Add("    app-id `"$appId`"")
    $lines.Add("    app-name `"$appName`"")
    $lines.Add("    version `"$ver`"")
    $lines.Add("    channel `"$channel`"")
    if ($repo) { $lines.Add("    repo `"$repo`"") }
    foreach ($f in $feeds) { $lines.Add("    feed `"$f`"") }
    foreach ($mr in $mirrors) { $lines.Add("    mirror `"$mr`"") }
    if ($wingetId) { $lines.Add("    winget-id `"$wingetId`"") }
    if ($homebrewCask) { $lines.Add("    homebrew-cask `"$homebrewCask`"") }
    if ($msStoreUrl) { $lines.Add("    ms-store-url `"$msStoreUrl`"") }
    if ($policy) { $lines.Add("    policy `"$policy`"") }
    $lines.Add("}")
    $parent = Split-Path -Parent $outPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($outPath, (($lines -join "`n") + "`n"), $utf8NoBom)
}

if (-not $Version) {
    if ($env:GITHUB_REF_TYPE -eq "tag") {
        $Version = ($env:GITHUB_REF_NAME -replace "^v", "")
    } elseif ($env:GITHUB_REF_NAME -match "^v") {
        $Version = ($env:GITHUB_REF_NAME -replace "^v", "")
    } else {
        $Version = "0.0.0-ci"
    }
}

$root = Resolve-RepoRoot $RepoRoot
if (-not $ExePath) { $ExePath = Join-Path $root "app\DevHome.exe" }
if (-not $RouterPath) { $RouterPath = Join-Path $root "app\DevRouter.exe" }
if (-not $HelpersdPath) { $HelpersdPath = Join-Path $root "app\helpersd.exe" }
if (-not $ReloadPath) {
    $cand1 = Join-Path $root "app\reload.exe"
    $cand2 = Join-Path (Split-Path (Split-Path $root -Parent) -Parent) "freecli\reload\bin\reload.exe"
    if (Test-Path -LiteralPath $cand1 -PathType Leaf) { $ReloadPath = $cand1 }
    elseif (Test-Path -LiteralPath $cand2 -PathType Leaf) { $ReloadPath = $cand2 }
    else {
        $relCmd = Get-Command reload -ErrorAction SilentlyContinue
        if ($relCmd) { $ReloadPath = $relCmd.Source }
    }
}
if (-not $LicensePath) { $LicensePath = Join-Path $root "LICENSE" }
if (-not $NsiPath) { $NsiPath = Join-Path $root "packaging\windows\Vibrato.nsi" }
if (-not $DistDir) { $DistDir = Join-Path $root "dist" }
if (-not $MsiGenerator) {
    $candidate = Join-Path $root "msi-generator\msi-generator.exe"
    if (Test-Path -LiteralPath $candidate) { $MsiGenerator = $candidate }
}

Require-File $ExePath "DevHome.exe"
Require-File $HelpersdPath "helpersd.exe"
Require-File $LicensePath "LICENSE"
Require-File $NsiPath "NSIS script"

$icoPath = Join-Path $root "app\assets\icons\devhome.ico"
if (-not (Test-Path -LiteralPath $icoPath -PathType Leaf)) {
    $icoPath = Join-Path $root "app\assets\icons\vibrato.ico"
}
if (Test-Path -LiteralPath $icoPath -PathType Leaf) {
    & (Join-Path $PSScriptRoot "set-exe-icon.ps1") -ExePath $ExePath -IcoPath $icoPath
} else {
    Write-Warning "devhome.ico / vibrato.ico missing; shipping without embedded PE icon"
}

$payload = Join-Path $DistDir "payload"
$portableFolder = Join-Path $DistDir "DevHome-windows-x64"
$upload = Join-Path $DistDir "upload"
$setupName = "DevHome-windows-x64-setup.exe"
$zipName = "DevHome-windows-x64.zip"
$msiName = "DevHome-windows-x64.msi"
$setupPath = Join-Path $DistDir $setupName
$zipPath = Join-Path $DistDir $zipName
$msiPath = Join-Path $DistDir $msiName

foreach ($dir in @($payload, $portableFolder, $upload, $DistDir)) {
    if (Test-Path -LiteralPath $dir) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
New-Item -ItemType Directory -Force -Path $payload | Out-Null
New-Item -ItemType Directory -Force -Path $portableFolder | Out-Null
New-Item -ItemType Directory -Force -Path $upload | Out-Null

Copy-Item -LiteralPath $ExePath -Destination (Join-Path $payload "DevHome.exe")
if (Test-Path -LiteralPath $RouterPath -PathType Leaf) {
    Copy-Item -LiteralPath $RouterPath -Destination (Join-Path $payload "DevRouter.exe")
}
Copy-Item -LiteralPath $HelpersdPath -Destination (Join-Path $payload "helpersd.exe")
if ($ReloadPath -and (Test-Path -LiteralPath $ReloadPath -PathType Leaf)) {
    Copy-Item -LiteralPath $ReloadPath -Destination (Join-Path $payload "reload.exe")
} else {
    Write-Warning "reload.exe not found; shipping payload without bundled FreeCLI reload"
}
Copy-Item -LiteralPath $LicensePath -Destination (Join-Path $payload "LICENSE")

$updaterRoot = Join-Path (Split-Path -Parent $root) "app-updater"
$updaterExe = Join-Path $updaterRoot "bin\app-updater.exe"
$updaterKeys = Join-Path $updaterRoot "feed-keys.kdl"
$installedUpdater = Join-Path $env:LOCALAPPDATA "Programs\DevCentr App Updater"
if (-not (Test-Path -LiteralPath $updaterExe -PathType Leaf)) {
    $updaterExe = Join-Path $installedUpdater "app-updater.exe"
    $updaterKeys = Join-Path $installedUpdater "feed-keys.kdl"
}
if (Test-Path -LiteralPath $updaterExe -PathType Leaf) {
    Copy-Item -LiteralPath $updaterExe -Destination (Join-Path $payload "app-updater.exe")
    if (Test-Path -LiteralPath $updaterKeys -PathType Leaf) {
        Copy-Item -LiteralPath $updaterKeys -Destination (Join-Path $payload "feed-keys.kdl")
    }
} else {
    Write-Warning "app-updater.exe not found; DevHome first-run will not bundle the suite updater"
}

# Emit declarative runtime update-config.kdl from installer.kdl (loaded by AppEssentials at runtime).
$updateConfigOut = Join-Path $payload "update-config.kdl"
Emit-UpdateConfigFromInstallerKdl -repoRoot $root -outPath $updateConfigOut -ver $Version
Require-File $updateConfigOut "update-config.kdl"

# Bundled data the exe loads from its own folder (installed exe never depends on getcwd()).
# Keep in sync with installFiles in app/src/modules/infra/self_update.d and Vibrato.nsi.
$assetCopies = @(
    @{ Src = "app\assets\icons\devhome.ico"; Dest = "devhome.ico" },
    @{ Src = "app\assets\icons\history\devhome.ico"; Dest = "devhome-legacy.ico" },
    @{ Src = "app\assets\icons\vibrato.ico"; Dest = "vibrato.ico" },
    @{ Src = "app\src\modules\cli_tools\fallback-tools.json"; Dest = "fallback-tools.json" },
    @{ Src = "app\src\modules\toolchain_advisor\fallback-advisor.kdl"; Dest = "fallback-advisor.kdl" },
    @{ Src = "app\src\modules\toolchain_advisor\fallback-advisor.json"; Dest = "fallback-advisor.json" },
    @{ Src = "app\src\modules\wsl_manager\distro-guide.kdl"; Dest = "distro-guide.kdl" },
    @{ Src = "app\src\modules\content_create\content-types.kdl"; Dest = "content-types.kdl" },
    @{ Src = "app\assets\schemas\vibrato-settings.schema.json"; Dest = "schemas\vibrato-settings.schema.json" }
)
foreach ($a in $assetCopies) {
    $src = Join-Path $root $a.Src
    if (Test-Path -LiteralPath $src -PathType Leaf) {
        $destPath = Join-Path $payload $a.Dest
        $destParent = Split-Path -Parent $destPath
        if ($destParent -and -not (Test-Path -LiteralPath $destParent)) {
            New-Item -ItemType Directory -Force -Path $destParent | Out-Null
        }
        Copy-Item -LiteralPath $src -Destination $destPath
    } else {
        Write-Warning "Optional asset missing: $src"
    }
}
$langSrc = Join-Path $root "app\src\modules\languages"
$langDest = Join-Path $payload "languages"
New-Item -ItemType Directory -Force -Path $langDest | Out-Null
Get-ChildItem -LiteralPath $langSrc -Filter *.kdl -File | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $langDest $_.Name)
}
$layoutSrc = Join-Path $root "app\src\modules\project-visualizer\interaction-layouts"
if (Test-Path -LiteralPath $layoutSrc -PathType Container) {
    $layoutDest = Join-Path $payload "interaction-layouts"
    New-Item -ItemType Directory -Force -Path $layoutDest | Out-Null
    Get-ChildItem -LiteralPath $layoutSrc -Filter *.kdl -File | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $layoutDest $_.Name)
    }
}
$fontsSrc = Join-Path $root "app\assets\fonts"
if (Test-Path -LiteralPath $fontsSrc -PathType Container) {
    $fontsDest = Join-Path $payload "fonts"
    New-Item -ItemType Directory -Force -Path $fontsDest | Out-Null
    Get-ChildItem -LiteralPath $fontsSrc -File | Where-Object { $_.Extension -in ".ttf", ".txt" } | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $fontsDest $_.Name)
    }
}

$portableReadme = Join-Path $root "packaging\windows\portable-readme.txt"
Copy-Item -Path (Join-Path $payload "*") -Destination $portableFolder -Recurse
if (Test-Path -LiteralPath $portableReadme) {
    Copy-Item -LiteralPath $portableReadme -Destination (Join-Path $portableFolder "README.txt")
}

Write-Host "Payload:"
Get-ChildItem -LiteralPath $payload | Format-Table Name, Length -AutoSize | Out-String | Write-Host

$makensis = @(
    "$env:ProgramFiles\NSIS\makensis.exe",
    "${env:ProgramFiles(x86)}\NSIS\makensis.exe",
    "$env:LOCALAPPDATA\Programs\NSIS-portable\makensis.exe"
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $makensis) {
    $cmd = Get-Command makensis -ErrorAction SilentlyContinue
    if ($cmd) { $makensis = $cmd.Source }
}
if (-not $makensis) {
    throw "makensis not found. Install NSIS (choco install nsis)."
}

$payloadArg = (Resolve-Path $payload).Path
$outArg = $setupPath
$nsiArg = (Resolve-Path $NsiPath).Path
Write-Host "makensis PAYLOAD_DIR=$payloadArg OUT_FILE=$outArg"
& $makensis `
    "/DPAYLOAD_DIR=$payloadArg" `
    "/DOUT_FILE=$outArg" `
    "/DPRODUCT_VERSION=$Version" `
    $nsiArg
if ($LASTEXITCODE -ne 0) {
    throw "makensis failed with exit code $LASTEXITCODE"
}

# Bundle the built Ibex setup executable inside the portable folder (never inside $payload)
# so DevHome's portable Install button can launch the real installer directly.
Copy-Item -LiteralPath $setupPath -Destination (Join-Path $portableFolder $setupName) -Force
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path (Join-Path $portableFolder "*") -DestinationPath $zipPath -CompressionLevel Optimal

$fourPart = (($Version -replace "[^0-9.]", ".") -split "\." | Where-Object { $_ -ne "" })
while ($fourPart.Count -lt 4) { $fourPart += "0" }
$msiVersion = ($fourPart | Select-Object -First 4) -join "."

if ($MsiGenerator -and (Test-Path -LiteralPath $MsiGenerator)) {
    $specPath = Join-Path $DistDir "devhome-msi-spec.json"
    $exeUnix = Slant ((Join-Path $payload "DevHome.exe"))
    $helpersdUnix = Slant ((Join-Path $payload "helpersd.exe"))
    $reloadPayload = Join-Path $payload "reload.exe"
    $reloadEntry = if (Test-Path -LiteralPath $reloadPayload -PathType Leaf) {
        ",\n        { `"id`": `"ReloadExe`", `"sourcePath`": `"$(Slant $reloadPayload)`", `"targetName`": `"reload.exe`" }"
    } else { "" }
    $spec = @"
{
  "name": "DevHome",
  "manufacturer": "DevCentr",
  "productVersion": "$msiVersion",
  "productCode": "{C0DD4421-D590-471A-B708-0BCA094867CA}",
  "upgradeCode": "{82432E2B-9B94-4F7A-BF1A-CD6D9EEB81D1}",
  "rootFolder": {
    "id": "INSTALLDIR",
    "name": "DevCentr",
    "parentId": "",
    "subfolders": []
  },
  "components": [
    {
      "id": "MainComponent",
      "guid": "{D14A301E-7AC2-41AA-AB57-9C2796E98B7C}",
      "directoryId": "INSTALLDIR",
      "files": [
        { "id": "MainExe", "sourcePath": "$exeUnix", "targetName": "DevHome.exe" },
        { "id": "Helpersd", "sourcePath": "$helpersdUnix", "targetName": "helpersd.exe" }$reloadEntry
      ],
      "registryEntries": []
    }
  ],
  "features": [
    {
      "id": "Complete",
      "title": "DevHome",
      "description": "Development Orchestration Suite",
      "level": 1,
      "componentIds": ["MainComponent"]
    }
  ]
}
"@
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($specPath, $spec, $utf8NoBom)
    $msiOut = Slant $msiPath
    & $MsiGenerator --type=msi --spec="$specPath" --output="$msiOut"
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "msi-generator failed with exit code $LASTEXITCODE (setup.exe and zip still produced)"
        $global:LASTEXITCODE = 0
        if (Test-Path -LiteralPath $msiPath) { Remove-Item -LiteralPath $msiPath -Force }
    }
} else {
    Write-Warning "msi-generator not found; skipping MSI"
}

$sums = Join-Path $DistDir "SHA256SUMS"
$sumsTxt = Join-Path $DistDir "SHA256SUMS.txt"
$releaseFiles = @($setupPath, $zipPath)
if (Test-Path -LiteralPath $msiPath) { $releaseFiles += $msiPath }
$lines = New-Object System.Collections.Generic.List[string]
$artifacts = @()
foreach ($file in $releaseFiles) {
    $leaf = Split-Path $file -Leaf
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    $lines.Add("$hash  $leaf")
    $kind = if ($leaf.EndsWith(".msi")) { "msi" } elseif ($leaf.EndsWith("setup.exe")) { "nsis" } else { "zip" }
    $artifacts += [ordered]@{
        os = "windows"
        arch = "x64"
        kind = $kind
        name = $leaf
        url = "https://github.com/dev-centr/devhome/releases/download/v$Version/$leaf"
        sha256 = $hash
        size = [int64](Get-Item -LiteralPath $file).Length
    }
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($sums, (($lines -join "`n") + "`n"), $utf8NoBom)
[System.IO.File]::WriteAllText($sumsTxt, (($lines -join "`n") + "`n"), $utf8NoBom)

# Canonical devcentr.update-feed/v1 manifest (matches app-essentials emit-update-feed.ps1)
$cleanVersion = $Version.TrimStart("v")
$feedObj = [ordered]@{
    schema = "devcentr.update-feed/v1"
    app = "devhome"
    channel = "stable"
    version = $cleanVersion
    buildId = $cleanVersion
    publishedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    releaseNotesUrl = "https://github.com/dev-centr/devhome/releases/tag/v$cleanVersion"
    artifacts = $artifacts
}
$feedPath = Join-Path $DistDir "latest.json"
[System.IO.File]::WriteAllText($feedPath, (($feedObj | ConvertTo-Json -Depth 6) + "`n"), $utf8NoBom)

Copy-Item -LiteralPath $setupPath -Destination (Join-Path $upload $setupName)
Copy-Item -LiteralPath $zipPath -Destination (Join-Path $upload $zipName)
Copy-Item -LiteralPath $sums -Destination (Join-Path $upload "SHA256SUMS")
Copy-Item -LiteralPath $sumsTxt -Destination (Join-Path $upload "SHA256SUMS.txt")
Copy-Item -LiteralPath $feedPath -Destination (Join-Path $upload "latest.json")
if (Test-Path -LiteralPath $msiPath) {
    Copy-Item -LiteralPath $msiPath -Destination (Join-Path $upload $msiName)
}

Write-Host "Version $Version"
Get-ChildItem -LiteralPath $upload | Format-Table Name, Length -AutoSize
