# davidau-27b.ps1 - DavidAU Qwen3.8-27B TurboFCFusion Heretic NEO-CODER MAX runner
#
# Decensored cold-fusion of Qwen/Qwen3.8-27B (arch: qwen35, 64 layers + 1 nextn block).
# All -MTP- files embed the MTP head (blk.64.nextn.*), no draft pack needed.
# Mainline llama.cpp supports qwen35 draft-mtp natively, no fork required.
#
# Vision uses this repo's own mmproj (~/models/davidau/...), NOT the Unsloth one.
#
# Defaults follow Unsloth Qwen3.8 guidance (same family as the vanilla runner):
#   coding  : thinking xhigh, temp=1.0, top_p=0.95, top_k=20, presence=0.0
#   agentic : instruct,       temp=0.7, top_p=0.80, top_k=20, presence=1.5
#
# Usage:
#   .\davidau-27b.ps1                          # MTP-Q5_K_M, MTP n_max=2, vision, port 8080
#   .\davidau-27b.ps1 --no-mtp                 # plain decode baseline
#   .\davidau-27b.ps1 -q iq4xs --port 9090     # smaller quant alongside q5
#   .\davidau-27b.ps1 --model-path C:\x\y.gguf # any other qwen35 GGUF
#
# Flags (new vs the vanilla qwen38.ps1):
#   -q/--quant q8|q6|q5|q5s|q4|q4s|iq4xs|iq3|iq2   MTP variants, default q5
#   --model-path PATH      explicit GGUF, overrides --quant
#   --fit-off              disable auto ctx shrink (default: --fit on)
#   --load-mode auto|mmap  default mmap (weights stay pageable, coexists with other servers)
#   --image-tokens N       visual tokens per image, default 1024 (0 = model default)
#   --kv-quant q8_0|none   default q8_0
#   --api-key KEY          require bearer key on all endpoints

$ErrorActionPreference = "Stop"

$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
$LLAMA_SERVER = Join-Path $env:USERPROFILE "llama.cpp\build\bin\Release\llama-server.exe"

$MODEL_DIR = Join-Path $env:USERPROFILE "models\davidau\Qwen3.8-27B-TurboFCFusion-MTP"
$PREFIX = "Qwen3.8-27B-TurboFCFusion-735-882-Here-Uncen-NEO-CODER-MAX-MTP"

# === Defaults ===
$Port = 8080
$ListenHost = "0.0.0.0"
$Quant = "q5"
$Ctx = 65536
$Temp = 1.0
$TopP = 0.95
$TopK = 20
$MinP = 0.0
$Presence = 0.0
$Repeat = 1.0
$EnableThinking = $true
$ReasoningBudget = -1
$ReasoningPreserve = $false
$Metrics = $false
$ThinkLevel = 3
$UseCase = ""
$MTPEnabled = $true
$SpecNMax = 2
$ImageTokens = 1024
$KvQuant = "q8_0"
$Fit = "on"
$LoadMode = "mmap"
$Apikey = $env:DAVIDAU_API_KEY
$MODEL = ""
$MMPROJ = Join-Path $MODEL_DIR "mmproj-F16.gguf"
$visionOff = $false

$quantMap = @{
    "q8"    = "Q8_0"
    "q6"    = "Q6_K"
    "q5"    = "Q5_K_M"
    "q5s"   = "Q5_K_S"
    "q4"    = "Q4_K_M"
    "q4s"   = "Q4_K_S"
    "iq4xs" = "IQ4_XS"
    "iq3"   = "IQ3_M"
    "iq2"   = "IQ2_M"
}

function Resolve-Model([string]$q) {
    if (-not $quantMap.ContainsKey($q)) { return $null }
    return (Join-Path $MODEL_DIR "$PREFIX-$($quantMap[$q]).gguf")
}

# === Parse args ===
$params = $null
for ($i = 0; $i -lt $args.Count; $i++) {
    switch ($args[$i]) {
        "--coding" {
            $UseCase = "coding"
            $EnableThinking = $true
            $ThinkLevel = 3
            $Temp = 1.0
            $TopP = 0.95
            $Presence = 0.0
        }
        "--agentic" {
            $UseCase = "agentic"
            $EnableThinking = $false
            $ThinkLevel = 0
            $Temp = 0.7
            $TopP = 0.8
            $Presence = 1.5
        }
        "--no-thinking" { $EnableThinking = $false }
        "--thinking" { $EnableThinking = $true }
        "--think" { $EnableThinking = $true }
        "--think-level" { $i++; $ThinkLevel = [int]$args[$i] }
        "--tl" { $i++; $ThinkLevel = [int]$args[$i] }
        "--reasoning-budget" { $i++; $ReasoningBudget = [int]$args[$i] }
        "--rb" { $i++; $ReasoningBudget = [int]$args[$i] }
        "--reasoning-preserve" { $ReasoningPreserve = $true }
        "--no-reasoning-preserve" { $ReasoningPreserve = $false }
        "--temp" { $i++; $Temp = [double]$args[$i] }
        "--t" { $i++; $Temp = [double]$args[$i] }
        "--top-p" { $i++; $TopP = [double]$args[$i] }
        "--top-k" { $i++; $TopK = [int]$args[$i] }
        "--k" { $i++; $TopK = [int]$args[$i] }
        "--min-p" { $i++; $MinP = [double]$args[$i] }
        "--presence-penalty" { $i++; $Presence = [double]$args[$i] }
        "--repeat-penalty" { $i++; $Repeat = [double]$args[$i] }
        "--ctx-size" { $i++; $Ctx = [int]$args[$i] }
        "--c" { $i++; $Ctx = [int]$args[$i] }
        "--port" { $i++; $Port = [int]$args[$i] }
        "--host" { $i++; $ListenHost = $args[$i] }
        "--model-path" { $i++; $MODEL = $args[$i] }
        "--quant" {
            $i++
            $Quant = $args[$i]
            $resolved = Resolve-Model $Quant
            if (-not $resolved) {
                Write-Error "Unknown quant: $Quant. Available: $($quantMap.Keys -join ', ') (or use --model-path)"
                exit 1
            }
            $MODEL = $resolved
        }
        "--q" {
            $i++
            $Quant = $args[$i]
            $resolved = Resolve-Model $Quant
            if (-not $resolved) {
                Write-Error "Unknown quant: $Quant. Available: $($quantMap.Keys -join ', ') (or use --model-path)"
                exit 1
            }
            $MODEL = $resolved
        }
        "--mmproj-path" { $i++; $MMPROJ = $args[$i]; $visionOff = $false }
        "--no-mmproj" { $visionOff = $true }
        "--text-only" { $visionOff = $true }
        "--metrics" { $Metrics = $true }
        "--no-metrics" { $Metrics = $false }
        "--mtp" { $MTPEnabled = $true }
        "--enable-mtp" { $MTPEnabled = $true }
        "--no-mtp" { $MTPEnabled = $false }
        "--spec-n-max" { $i++; $SpecNMax = [int]$args[$i] }
        "--sn" { $i++; $SpecNMax = [int]$args[$i] }
        "--image-tokens" { $i++; $ImageTokens = [int]$args[$i] }
        "--kv-quant" { $i++; $KvQuant = $args[$i] }
        "--fit-off" { $Fit = "off" }
        "--load-mode" { $i++; $LoadMode = $args[$i] }
        "--api-key" { $i++; $Apikey = $args[$i] }
        "--" { $i++; $params = $args[$i..($args.Count-1)] -join " "; break }
        default { Write-Error "Unknown arg: $($args[$i])"; exit 1 }
    }
}

if (-not $UseCase) {
    $UseCase = "coding"
    $EnableThinking = $true
    $ThinkLevel = 3
    $Temp = 1.0
    $TopP = 0.95
    $Presence = 0.0
}

if (-not $MODEL) { $MODEL = Resolve-Model $Quant }

$visionOn = (-not $visionOff) -and $MMPROJ -and (Test-Path $MMPROJ)

$chatKwargsLow = '{\"reasoning_effort\":\"low\"}'
$chatKwargsMedium = '{\"reasoning_effort\":\"medium\"}'
$chatKwargsXhigh = '{\"reasoning_effort\":\"xhigh\"}'

if (-not (Test-Path $MODEL)) {
    Write-Host ""
    Write-Host "Model not found: $MODEL" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Download with:" -ForegroundColor Yellow
    Write-Host "  .\download-davidau-27b.ps1 $Quant" -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

# single -c; --fit shrinks ctx to fit VRAM when on
$serverArgs = @(
    "-m", $MODEL,
    "--jinja",
    "-np", "1",
    "-fa", "on",
    "-ngl", "99",
    "-c", "$Ctx",
    "--top-k", "$TopK",
    "--top-p", "$TopP",
    "--min-p", "$MinP",
    "--temp", "$Temp",
    "--presence-penalty", "$Presence",
    "--repeat-penalty", "$Repeat",
    "--load-mode", "$LoadMode",
    "--fit", "$Fit",
    "--host", $ListenHost,
    "--port", "$Port"
)

if ($visionOn) {
    $serverArgs += @("--mmproj", $MMPROJ)
    if ($ImageTokens -ne 0) {
        $serverArgs += @("--image-min-tokens", "$ImageTokens")
    }
}

if (-not $EnableThinking) {
    $serverArgs += @("--reasoning", "off")
} elseif ($ThinkLevel -eq 1) {
    $serverArgs += @("--reasoning", "on", "--chat-template-kwargs", $chatKwargsLow)
} elseif ($ThinkLevel -eq 2) {
    $serverArgs += @("--reasoning", "on", "--chat-template-kwargs", $chatKwargsMedium)
} elseif ($ThinkLevel -eq 3) {
    $serverArgs += @("--reasoning", "on", "--chat-template-kwargs", $chatKwargsXhigh)
}

$serverArgs += @("--reasoning-budget", "$ReasoningBudget")

if ($ReasoningPreserve) {
    $serverArgs += "--reasoning-preserve"
}

if ($KvQuant -ne "none") {
    $serverArgs += @("--cache-type-k", "$KvQuant", "--cache-type-v", "$KvQuant")
}

if ($Metrics) {
    $serverArgs += "--metrics"
}

if ($Apikey) {
    $serverArgs += @("--api-key", "$Apikey")
}

# MTP head is embedded in the target file itself - no -md draft pack
if ($MTPEnabled) {
    $serverArgs += @("--spec-type", "draft-mtp", "--spec-draft-n-max", "$SpecNMax")
}

if ($params) {
    $serverArgs += $params.Split(' ')
}

$thinkStr = if ($EnableThinking) { "ON (level: $ThinkLevel, 0=off, 1=low, 2=medium, 3=xhigh)" } else { "OFF" }
$visionStr = if ($visionOn) { "ON" } else { "OFF" }
$mtpStr = if ($MTPEnabled) { "ON (n_max=$SpecNMax, head embedded in file)" } else { "OFF" }
$preserveStr = if ($ReasoningPreserve) { "ON" } else { "OFF" }
$metricsStr = if ($Metrics) { "ON" } else { "OFF" }

Write-Host ""
Write-Host "=== DavidAU Qwen3.8-27B TurboFCFusion Runner ===" -ForegroundColor Cyan
Write-Host "use-case: $UseCase"
Write-Host "model:    $MODEL"
Write-Host "quant:    $Quant"
Write-Host "mmproj:   $(if ($visionOn) { $MMPROJ } else { 'none' })"
Write-Host "ctx:      $Ctx (fit: $Fit)"
Write-Host "port:     $Port"
Write-Host "temp:     $Temp  top_p: $TopP  top_k: $TopK"
Write-Host "think:    $thinkStr"
Write-Host "budget:   $ReasoningBudget tokens (0=skip, >N=max, -1=unlimited)"
Write-Host "preserve: $preserveStr"
Write-Host "metrics:  $metricsStr"
Write-Host "kv-quant: $KvQuant  load-mode: $LoadMode  img-tokens: $ImageTokens"
Write-Host "mtp:      $mtpStr"
Write-Host "vision:   $visionStr"
Write-Host "presence: $Presence  repeat: $Repeat"
Write-Host ""
Write-Host "Args: $($serverArgs -join ' ')"
Write-Host ""

& $LLAMA_SERVER @serverArgs
