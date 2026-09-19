# download-davidau-27b.ps1 - Download DavidAU Qwen3.8-27B TurboFCFusion MTP GGUFs
#
# Repo: DavidAU/Qwen3.8-27B-TURBO-Fable-Cold-Fusion-735-882-Heretic-Uncensored-NEO-CODER-MAX-MTP-GGUF
# All -MTP- files embed the MTP head (blk.64.nextn.*), same qwen35 arch as vanilla Qwen3.8-27B.
# The mmproj here is this repo's own vision file, NOT the Unsloth one.
#
# Usage: .\download-davidau-27b.ps1 [q8|q6|q5|q5s|q4|q4s|iq4xs|iq3|iq2|mmproj|all]  (default: q5)
#   all = q8 + mmproj

param(
    [string]$Variant = "q5"
)

$ErrorActionPreference = "Stop"

$env:HF_HUB_DISABLE_XET = "1"

$repo = "DavidAU/Qwen3.8-27B-TURBO-Fable-Cold-Fusion-735-882-Heretic-Uncensored-NEO-CODER-MAX-MTP-GGUF"
$base = Join-Path $env:USERPROFILE "models\davidau"
$target = Join-Path $base "Qwen3.8-27B-TurboFCFusion-MTP"

New-Item -ItemType Directory -Force -Path $target | Out-Null

$P = "Qwen3.8-27B-TurboFCFusion-735-882-Here-Uncen-NEO-CODER-MAX-"

$models = @{
    "q8"    = @{ file = "${P}MTP-Q8_0.gguf";   size = "30.2 GB" }
    "q6"    = @{ file = "${P}MTP-Q6_K.gguf";   size = "24.0 GB" }
    "q5"    = @{ file = "${P}MTP-Q5_K_M.gguf"; size = "21.2 GB" }
    "q5s"   = @{ file = "${P}MTP-Q5_K_S.gguf"; size = "20.6 GB" }
    "q4"    = @{ file = "${P}MTP-Q4_K_M.gguf"; size = "18.5 GB" }
    "q4s"   = @{ file = "${P}MTP-Q4_K_S.gguf"; size = "17.5 GB" }
    "iq4xs" = @{ file = "${P}MTP-IQ4_XS.gguf"; size = "17.0 GB" }
    "iq3"   = @{ file = "${P}MTP-IQ3_M.gguf";  size = "14.5 GB" }
    "iq2"   = @{ file = "${P}MTP-IQ2_M.gguf";  size = "12.1 GB" }
}

Switch ($Variant.ToLower()) {
    { $models.ContainsKey($_) } {
        $cfg = $models[$Variant.ToLower()]
        $modelFile = Join-Path $target $cfg.file
        if (Test-Path $modelFile) {
            Write-Host "[SKIP] davidau $($cfg.file) already at $modelFile"
            exit 0
        }
        Write-Host "=== Downloading DavidAU TurboFCFusion $($cfg.file) ($($cfg.size)) ==="
        Write-Host "Target: $modelFile"
        huggingface-cli download $repo --include $cfg.file --local-dir $target
    }
    "mmproj" {
        $mmprojFile = Join-Path $target "mmproj-F16.gguf"
        if (Test-Path $mmprojFile) {
            Write-Host "[SKIP] mmproj-F16 already at $mmprojFile"
            exit 0
        }
        Write-Host "=== Downloading mmproj-F16 (~0.93 GB) ==="
        Write-Host "Target: $mmprojFile"
        huggingface-cli download $repo --include "mmproj-F16.gguf" --local-dir $target
    }
    "all" {
        $modelFile = Join-Path $target "${P}MTP-Q8_0.gguf"
        $mmprojFile = Join-Path $target "mmproj-F16.gguf"
        if ((Test-Path $modelFile) -and (Test-Path $mmprojFile)) {
            Write-Host "[SKIP] davidau (q8 + mmproj) already fully downloaded at $target"
            exit 0
        }
        Write-Host "=== Downloading DavidAU TurboFCFusion q8 + mmproj (~31 GB total) ==="
        Write-Host "Target: $target"

        $cacheDir = Join-Path $target ".cache"
        if (Test-Path $cacheDir) {
            Remove-Item -Recurse -Force $cacheDir
            Write-Host "Cleaned partial cache at $cacheDir (will resume)"
        }

        if (-not (Test-Path $modelFile)) {
            Write-Host "`nDownloading ${P}MTP-Q8_0.gguf"
            huggingface-cli download $repo --include "${P}MTP-Q8_0.gguf" --local-dir $target
        }

        if (-not (Test-Path $mmprojFile)) {
            Write-Host "`nDownloading mmproj-F16.gguf"
            huggingface-cli download $repo --include "mmproj-F16.gguf" --local-dir $target
        }

        if (Test-Path $cacheDir) {
            Remove-Item -Recurse -Force $cacheDir
            Write-Host "`nCleaned cache at $cacheDir"
        }
    }
    default {
        Write-Error "Usage: $MyInvocation.MyCommand.Name [q8|q6|q5|q5s|q4|q4s|iq4xs|iq3|iq2|mmproj|all]"
        exit 1
    }
}

Write-Host "`nDone:"
$ggufFiles = Get-ChildItem -Path $target -Filter "*.gguf"
foreach ($f in $ggufFiles) {
    $sizeGB = $f.Length / 1e9
    Write-Host "  $($f.Name) ($($sizeGB.ToString('0.0')) GB)"
}
