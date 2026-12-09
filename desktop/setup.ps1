# ClipForge for Windows: installs what's missing, then starts the app in your browser.
# Run it with "Start ClipForge.bat". Options: -NoLaunch (set up only), -NoGpu (skip NVIDIA libraries),
# -NoShortcut (don't create the desktop shortcut).
param([switch]$NoLaunch, [switch]$NoGpu, [switch]$NoShortcut)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
Set-Location $PSScriptRoot

function Say($msg) { Write-Host "  $msg" -ForegroundColor Yellow }
function Ok($msg) { Write-Host "  $msg" -ForegroundColor Green }
function Have($cmd) { [bool](Get-Command $cmd -ErrorAction SilentlyContinue) }

function Update-PathFromSystem {
    $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$machine;$user;$env:LOCALAPPDATA\Microsoft\WinGet\Links"
}

function Install-WithWinget($id, $name) {
    if (-not (Have "winget")) {
        throw "$name is not installed and winget (App Installer) is not available. Install $name yourself, then start ClipForge again."
    }
    Say "Installing $name (one time, this can take a few minutes)..."
    winget install --exact --id $id --accept-package-agreements --accept-source-agreements --silent --disable-interactivity
    Update-PathFromSystem
}

function Find-Python {
    # Returns the path of a Python 3.10-3.13 interpreter, or $null.
    $candidates = @()
    if (Have "py") {
        foreach ($v in @("3.12", "3.11", "3.13", "3.10")) {
            try {
                $exe = (& py "-$v" -c "import sys; print(sys.executable)" 2>$null)
                if ($LASTEXITCODE -eq 0 -and $exe) { $candidates += $exe.Trim() }
            } catch { }
        }
    }
    foreach ($v in @("312", "311", "313", "310")) {
        $candidates += "$env:LOCALAPPDATA\Programs\Python\Python$v\python.exe"
        $candidates += "$env:ProgramFiles\Python$v\python.exe"
    }
    if (Have "python") { $candidates += (Get-Command python).Source }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c) -and ($c -notlike "*WindowsApps*")) {
            $ver = & $c -c "import sys; print('%d.%d' % sys.version_info[:2])" 2>$null
            if ($LASTEXITCODE -eq 0 -and $ver -match '^3\.1[0-3]$') { return $c }
        }
    }
    return $null
}

Write-Host ""
Write-Host "  ClipForge" -ForegroundColor Yellow
Write-Host ""

# 1. Python
$python = Find-Python
if (-not $python) {
    Install-WithWinget "Python.Python.3.12" "Python 3.12"
    $python = Find-Python
    if (-not $python) { throw "Python was installed but can't be found yet. Close this window and start ClipForge again." }
}
Ok "Python: $python"

# 2. ffmpeg (video tools)
if (-not (Have "ffmpeg")) {
    Install-WithWinget "Gyan.FFmpeg" "ffmpeg"
    if (-not (Have "ffmpeg")) { throw "ffmpeg was installed but can't be found yet. Close this window and start ClipForge again." }
}
Ok "ffmpeg: found"

# 3. Deno: yt-dlp uses it to read YouTube pages. Optional.
if (-not (Have "deno")) {
    try { Install-WithWinget "DenoLand.Deno" "Deno (helps with YouTube downloads)" } catch { Say "Deno could not be installed; some YouTube videos may not download." }
}

# 4. Python packages in a private folder (.venv)
$venvPy = Join-Path $PSScriptRoot ".venv\Scripts\python.exe"
if (-not (Test-Path $venvPy)) {
    Say "Creating the app's Python environment..."
    & $python -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw "Could not create the Python environment." }
}

$useGpu = (-not $NoGpu) -and (Have "nvidia-smi")
$stamp = Join-Path $PSScriptRoot ".venv\installed.txt"
$wanted = (Get-FileHash (Join-Path $PSScriptRoot "requirements.txt")).Hash + "|gpu=$useGpu"
$installed = if (Test-Path $stamp) { Get-Content $stamp -Raw } else { "" }
if ($installed.Trim() -ne $wanted) {
    Say "Installing ClipForge's components (first start only, a few minutes)..."
    & $venvPy -m pip install --disable-pip-version-check --upgrade pip | Out-Null
    & $venvPy -m pip install --disable-pip-version-check -r requirements.txt
    if ($LASTEXITCODE -ne 0) { throw "Installing components failed. Check your internet connection and try again." }
    if ($useGpu) {
        Say "NVIDIA graphics card found: installing its libraries for fast transcription..."
        & $venvPy -m pip install --disable-pip-version-check "nvidia-cublas-cu12" "nvidia-cudnn-cu12==9.*"
        if ($LASTEXITCODE -ne 0) { Say "Could not install the NVIDIA libraries; transcription will use the processor." }
    }
    Set-Content -Path $stamp -Value $wanted
} else {
    # YouTube changes often; keep the downloader current.
    & $venvPy -m pip install --disable-pip-version-check --quiet --upgrade "yt-dlp[default]" 2>$null | Out-Null
}
Ok "Components: ready"

# 5. Desktop shortcut
if (-not $NoShortcut) {
    $lnk = Join-Path ([Environment]::GetFolderPath("Desktop")) "ClipForge.lnk"
    if (-not (Test-Path $lnk)) {
        try {
            $shell = New-Object -ComObject WScript.Shell
            $s = $shell.CreateShortcut($lnk)
            $s.TargetPath = Join-Path $PSScriptRoot "Start ClipForge.bat"
            $s.WorkingDirectory = $PSScriptRoot
            $s.Description = "Turn long videos into shorts"
            $s.Save()
            Ok "Added a ClipForge shortcut to your desktop"
        } catch { }
    }
}

if ($NoLaunch) { Ok "Setup finished."; exit 0 }

# 6. Start (or just open, if it's already running)
$port = 8000
$running = $false
try {
    $client = New-Object System.Net.Sockets.TcpClient
    $client.Connect("127.0.0.1", $port)
    $running = $client.Connected
    $client.Close()
} catch { }
if ($running) {
    Ok "ClipForge is already running; opening it."
    Start-Process "http://localhost:$port"
    exit 0
}
& $venvPy -m clipforge serve --port $port --open
exit $LASTEXITCODE
