# Generates interaction-layout *.kdl from _catalog.tsv
$ErrorActionPreference = "Stop"
$dir = $PSScriptRoot
$tsv = Join-Path $dir "_catalog.tsv"
$storageTsv = Join-Path $dir "_storage-catalog.tsv"
$preserve = @("node", "npm", "pnpm", "vite", "next", "solid", "dub", "rust")

$storageById = @{}
if (Test-Path -LiteralPath $storageTsv) {
    foreach ($sr in (Import-Csv -Path $storageTsv -Delimiter "`t")) {
        $sid = $sr.id.Trim()
        if ($sid) { $storageById[$sid] = $sr }
    }
}

function Escape-Kdl([string]$s) {
    if ($null -eq $s) { return "" }
    return $s.Replace('\', '\\').Replace('"', '\"')
}

function Format-KdlBool([string]$s) {
    if ($s -and $s.Trim().ToLower() -eq "true") { return "#true" }
    return "#false"
}

function Build-StorageBlock($sr) {
    if ($null -eq $sr) { return "" }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("")
    $lines.Add("    storage {")
    $lines.Add("        dedupModel `"$(Escape-Kdl $sr.dedupModel)`"")
    $lines.Add("        dedupNotes `"$(Escape-Kdl $sr.dedupNotes)`"")

    if ($sr.artifacts) {
        foreach ($entry in ($sr.artifacts -split '\s*\|\|\s*')) {
            if (-not $entry.Trim()) { continue }
            $f = $entry -split ';'
            if ($f.Count -lt 12) { continue }
            $lines.Add("")
            $lines.Add("        artifact {")
            $lines.Add("            id `"$(Escape-Kdl $f[0])`"")
            $lines.Add("            label `"$(Escape-Kdl $f[1])`"")
            $lines.Add("            kind `"$(Escape-Kdl $f[2])`"")
            $lines.Add("            path `"$(Escape-Kdl $f[3])`"")
            $lines.Add("            detectBy `"$(Escape-Kdl $f[4])`"")
            $lines.Add("            recursive $(Format-KdlBool $f[5])")
            $lines.Add("            reclaimable $(Format-KdlBool $f[6])")
            $lines.Add("            rebuildsAutomatically $(Format-KdlBool $f[7])")
            $lines.Add("            deduped $(Format-KdlBool $f[8])")
            $lines.Add("            cleanCommand `"$(Escape-Kdl $f[9])`"")
            $lines.Add("            warnSizeMb $($f[10].Trim())")
            $lines.Add("            warnStaleDays $($f[11].Trim())")
            $note = if ($f.Count -gt 12) { $f[12] } else { "" }
            $lines.Add("            notes `"$(Escape-Kdl $note)`"")
            $lines.Add("        }")
        }
    }

    if ($sr.stores) {
        foreach ($entry in ($sr.stores -split '\s*\|\|\s*')) {
            if (-not $entry.Trim()) { continue }
            $f = $entry -split ';'
            if ($f.Count -lt 8) { continue }
            $lines.Add("")
            $lines.Add("        store {")
            $lines.Add("            id `"$(Escape-Kdl $f[0])`"")
            $lines.Add("            label `"$(Escape-Kdl $f[1])`"")
            $lines.Add("            scope `"$(Escape-Kdl $f[2])`"")
            $lines.Add("            pathPattern `"$(Escape-Kdl $f[3])`"")
            $lines.Add("            multiVersionCheck $(Format-KdlBool $f[4])")
            $lines.Add("            pruneCommand `"$(Escape-Kdl $f[5])`"")
            $lines.Add("            warnSizeMb $($f[6].Trim())")
            $lines.Add("            warnStaleDays $($f[7].Trim())")
            $note = if ($f.Count -gt 8) { $f[8] } else { "" }
            $lines.Add("            notes `"$(Escape-Kdl $note)`"")
            $lines.Add("        }")
        }
    }

    $lines.Add("    }")
    return ($lines -join "`n")
}

$rows = Import-Csv -Path $tsv -Delimiter "`t"
$count = 0
foreach ($r in $rows) {
    $id = $r.id.Trim()
    if ($preserve -contains $id) { continue }
    $anchors = ($r.anchors -split '\s+' | Where-Object { $_ -and $_ -ne '.' } | ForEach-Object { "`"$(Escape-Kdl $_)`"" }) -join " "
    if (-not $anchors) { $anchors = '".git"' }

    $presetBlocks = New-Object System.Collections.Generic.List[string]
    foreach ($p in ($r.presets -split '\|')) {
        if (-not $p) { continue }
        $eq = $p.IndexOf("=")
        if ($eq -lt 1) { continue }
        $presetId = Escape-Kdl $p.Substring(0, $eq)
        $cmd = Escape-Kdl $p.Substring($eq + 1)
        $presetBlocks.Add(@"
    preset {
        id "$presetId"
        label "$presetId"
        command "$cmd"
        cwd "$(Escape-Kdl $r.zoneId)"
    }
"@)
    }

    $extractLines = New-Object System.Collections.Generic.List[string]
    if ($r.extract) {
        $colon = $r.extract.IndexOf(":")
        if ($colon -ge 0) {
            $man = $r.extract.Substring(0, $colon)
            $fields = $r.extract.Substring($colon + 1)
            if ($man -and $man -ne ".") {
                $manEsc = Escape-Kdl $man
                if ($fields) {
                    $fquoted = ($fields -split ',' | ForEach-Object { "`"$(Escape-Kdl ($_.Trim()))`"" }) -join " "
                    $extractLines.Add("        manifest `"$manEsc`" {`n            fields $fquoted`n        }")
                } else {
                    $extractLines.Add("        manifest `"$manEsc`"")
                }
            }
        }
    }

    $parentLine = ""
    if ($r.parent) { $parentLine = "    parentTool `"$(Escape-Kdl $r.parent)`"`n" }

    $extractBlock = ""
    if ($extractLines.Count) {
        $extractBlock = @"

    extract {
$($extractLines -join "`n")
    }
"@
    }

    $storageBlock = ""
    if ($storageById.ContainsKey($id)) {
        $storageBlock = Build-StorageBlock $storageById[$id]
    }

    $kdl = @"
// $($r.name) - interaction layout profile (Project Visualizer).
interactionLayout {
    id "$(Escape-Kdl $id)"
    name "$(Escape-Kdl $r.name)"
    stackRef "$(Escape-Kdl $r.stack)"
    profileVersion "0.1.0"
$parentLine
    summary "$(Escape-Kdl $r.summary)"

    layout "zone" {
        id "$(Escape-Kdl $r.zoneId)"
        title "$(Escape-Kdl $r.zoneTitle)"
        order 1
        memoryBin "$(Escape-Kdl $r.mem)"
        anchorFiles $anchors
    }

    grammar {
        id "primary"
        shape "$(Escape-Kdl $r.shape)"
        scriptSource "$(Escape-Kdl $r.scriptSrc)"
        notes "$(Escape-Kdl $r.notes)"
    }

$($presetBlocks -join "`n")$extractBlock$storageBlock
}
"@
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText((Join-Path $dir "$id.kdl"), ($kdl.Trim() -replace "`r`n", "`n") + "`n", $utf8)
    $count++
}
Write-Host "Wrote $count profiles. TSV rows: $($rows.Count). Preserved: $($preserve -join ', ')."
