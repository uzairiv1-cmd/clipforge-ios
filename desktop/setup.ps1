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

$Tools = Join-Path $PSScriptRoot "tools"     # ffmpeg and Deno are kept here, no installer needed

function Update-PathFromSystem {
    $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$Tools\ffmpeg\bin;$Tools\deno;$machine;$user;$env:LOCALAPPDATA\Microsoft\WinGet\Links"
}

function Get-File($urls, $dest) {
    # Downloads the first URL that works. Uses Windows' own curl.exe when present (faster).
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    foreach ($u in $urls) {
        try {
            if (Test-Path "$env:SystemRoot\System32\curl.exe") {
                & "$env:SystemRoot\System32\curl.exe" -fL --retry 3 -s -o $dest $u
                if ($LASTEXITCODE -eq 0 -and (Test-Path $dest)) { return }
            } else {
                Invoke-WebRequest -Uri $u -OutFile $dest -UseBasicParsing
                return
            }
        } catch { }
    }
    throw "Could not download $(Split-Path $dest -Leaf). Check your internet connection and start ClipForge again."
}

function Install-Zip($urls, $name, $exe, $target) {
    # Unpacks a zip into tools\<target>, keeping only the folder that holds $exe.
    Say "Downloading $name (one time)..."
    New-Item -ItemType Directory -Force -Path $Tools | Out-Null
    $zip = Join-Path $Tools "$target.zip"
    $tmp = Join-Path $Tools "$target-unpack"
    Get-File $urls $zip
    if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $found = Get-ChildItem -Path $tmp -Recurse -Filter $exe | Select-Object -First 1
    if (-not $found) { throw "The $name download didn't contain $exe." }
    $dest = if ($target -eq "ffmpeg") { Join-Path $Tools "ffmpeg\bin" } else { Join-Path $Tools $target }
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
    Move-Item -Path $found.DirectoryName -Destination $dest
    Remove-Item -Recurse -Force $tmp, $zip -ErrorAction SilentlyContinue
    Update-PathFromSystem
}

function Install-Python {
    # Python's official "nuget" package: a complete Python in a zip. Nothing is installed in Windows, so
    # it can't clash with a broken or half-removed Python (the installer then fails with code 1603).
    Say "Downloading Python 3.12 (one time, a few minutes)..."
    New-Item -ItemType Directory -Force -Path $Tools | Out-Null
    $zip = Join-Path $Tools "python.zip"
    $tmp = Join-Path $Tools "python-unpack"
    Get-File @("https://www.nuget.org/api/v2/package/python/3.12.10",
               "https://globalcdn.nuget.org/packages/python.3.12.10.nupkg") $zip
    if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $dest = Join-Path $Tools "python"
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    Move-Item -Path (Join-Path $tmp "tools") -Destination $dest
    Remove-Item -Recurse -Force $tmp, $zip -ErrorAction SilentlyContinue
    if (-not (Test-Path "$dest\python.exe")) { throw "The Python download didn't contain python.exe." }
}

function Find-Python {
    $ErrorActionPreference = "Continue"
    # Returns the path of a Python 3.10-3.13 interpreter, or $null.
    $candidates = @()
    $own = Join-Path $Tools "python\python.exe"
    if (Test-Path $own) { return $own }
    if ($env:CLIPFORGE_TEST_FRESH_PC) { return $null }   # the Windows test pretends no Python is installed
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

Update-PathFromSystem

# 1. Python
$python = Find-Python
if (-not $python) {
    Install-Python
    $python = Find-Python
    if (-not $python) { throw "Python was installed but can't be found yet. Close this window and start ClipForge again." }
}
Ok "Python: $python"

# 2. ffmpeg (video tools)
if ($env:CLIPFORGE_TEST_FRESH_PC -or -not (Have "ffmpeg")) {
    if (-not (Test-Path "$Tools\ffmpeg\bin\ffmpeg.exe")) {
        Install-Zip @("https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip",
                      "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip") `
                    "ffmpeg (video tools)" "ffmpeg.exe" "ffmpeg"
    }
}
if (-not (Have "ffmpeg")) { throw "ffmpeg could not be set up." }
Ok "ffmpeg: $((Get-Command ffmpeg).Source)"

# 3. Deno: yt-dlp uses it to read YouTube pages. Optional.
if (-not (Have "deno")) {
    try {
        Install-Zip @("https://github.com/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip") `
                    "Deno (helps with YouTube downloads)" "deno.exe" "deno"
    } catch { Say "Deno could not be set up; some YouTube videos may not download." }
}

# 4. Python packages in a private folder (.venv)
$venvPy = Join-Path $PSScriptRoot ".venv\Scripts\python.exe"
if (-not (Test-Path $venvPy)) {
    Say "Creating the app's Python environment..."
    $ErrorActionPreference = "Continue"
    & $python -m venv .venv 2>&1 | Out-Host
    $ErrorActionPreference = "Stop"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $venvPy)) {
        if ($python -like "$Tools\*") {
            # ClipForge's own Python copy: use it directly, it's private to ClipForge anyway.
            Remove-Item -Recurse -Force .venv -ErrorAction SilentlyContinue
            $venvPy = $python
        } else {
            throw "Could not create the Python environment."
        }
    }
}
$ErrorActionPreference = "Continue"   # programs below may print warnings; their exit codes are checked
if ($venvPy -eq $python) {
    & $venvPy -m pip --version 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { & $venvPy -m ensurepip --upgrade 2>&1 | Out-Host }
}

$useGpu = (-not $NoGpu) -and (Have "nvidia-smi")
$stamp = Join-Path $PSScriptRoot "tools\installed.txt"
New-Item -ItemType Directory -Force -Path $Tools | Out-Null
$wanted = (Get-FileHash (Join-Path $PSScriptRoot "requirements.txt")).Hash + "|gpu=$useGpu"
$installed = if (Test-Path $stamp) { Get-Content $stamp -Raw } else { "" }
if ($installed.Trim() -ne "$wanted|$venvPy") {
    Say "Installing ClipForge's components (first start only, a few minutes)..."
    & $venvPy -m pip install --disable-pip-version-check --upgrade pip | Out-Null
    & $venvPy -m pip install --disable-pip-version-check -r requirements.txt
    if ($LASTEXITCODE -ne 0) { throw "Installing components failed. Check your internet connection and try again." }
    if ($useGpu) {
        Say "NVIDIA graphics card found: installing its libraries for fast transcription..."
        & $venvPy -m pip install --disable-pip-version-check "nvidia-cublas-cu12" "nvidia-cudnn-cu12==9.*"
        if ($LASTEXITCODE -ne 0) { Say "Could not install the NVIDIA libraries; transcription will use the processor." }
    }
    Set-Content -Path $stamp -Value "$wanted|$venvPy"
} else {
    # YouTube changes often; keep the downloader current.
    & $venvPy -m pip install --disable-pip-version-check --quiet --upgrade "yt-dlp[default]" 2>$null | Out-Null
}
$ErrorActionPreference = "Stop"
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
# --host 0.0.0.0: the ClipForge iPhone app can reach it over your Wi-Fi (only with the pairing code).
# The first time, Windows may ask whether to allow Python on networks: choose Allow (private networks).
& $venvPy -m clipforge serve --host 0.0.0.0 --port $port --open
exit $LASTEXITCODE
