# Generates interaction-layout *.kdl from _catalog.tsv
$ErrorActionPreference = "Stop"
$dir = $PSScriptRoot
$tsv = Join-Path $dir "_catalog.tsv"
$preserve = @("node", "npm", "pnpm", "vite", "next", "solid", "dub", "rust")

function Escape-Kdl([string]$s) {
    if ($null -eq $s) { return "" }
    return $s.Replace('\', '\\').Replace('"', '\"')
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

$($presetBlocks -join "`n")$extractBlock
}
"@
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText((Join-Path $dir "$id.kdl"), ($kdl.Trim() -replace "`r`n", "`n") + "`n", $utf8)
    $count++
}
Write-Host "Wrote $count profiles. TSV rows: $($rows.Count). Preserved: $($preserve -join ', ')."
