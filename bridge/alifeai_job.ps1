# A-Life NPC Overhaul 0.8.12: one long job for the game's AI tab, started by the helper (alifeai_watcher.ps1).
#   pull <model>   download a model through Ollama's web API, with progress
#   test <model>   load the model and ask for one line: time taken, load time, words a second, share on the graphics card
#   warm <model>   load the model only
#   get_ollama     install Ollama with winget (Windows asks once: Yes). No winget: open the download page.
#   voice_install  pre-1.0: NPC voices: private Python + Piper + the voice model (LOCALAPPDATA), progress, resume, sha256
#   voice_install_hd  HD voices (Chatterbox, NVIDIA only): GPU check, private Python + PyTorch CUDA + Chatterbox +
#                  the model (~9 GB) in LOCALAPPDATA\ALifeNPCOverhaul\voice_hd, then a real test line (sample.wav)
#   voice_sample_hd   plays that sample.wav (no GPU work while you play)
# Writes Zomboid\Lua\alifeai_setup_status.txt (no BOM: the game reads it). Only these actions; the model name is
# checked again here and only ever goes into a JSON body for Ollama.
param([string]$Action, [string]$Arg = "", [string]$Id = "0", [string]$LuaDir = "")
$ErrorActionPreference = "Continue"
$lua = if ($LuaDir) { $LuaDir } else { Join-Path $env:USERPROFILE "Zomboid\Lua" }
$here = $PSScriptRoot
$Ollama = if ($env:ALIFEAI_OLLAMA_TEST) { $env:ALIFEAI_OLLAMA_TEST } else { "http://127.0.0.1:11434" }  # test harness only
$utf8 = New-Object System.Text.UTF8Encoding($false)
function NowMs { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function ValidModel([string]$m) { return ($m -match '^[A-Za-z0-9._:/\-]{1,120}$') -and ($m -notmatch '\.\.') -and ($m -notmatch '^[-/]') }
function Say([string]$state, [int]$pct, [string]$msg, $extra = $null) {
  $t = "id=$Id`naction=$Action`narg=$Arg`nstate=$state`nprogress=$pct`nmsg=" + ($msg -replace "[\r\n]", " ") + "`nt=" + (NowMs) + "`n"
  if ($extra) { foreach ($k in $extra.Keys) { $t += $k + "=" + (([string]$extra[$k]) -replace "[\r\n]", " ") + "`n" } }
  try { $tmp = Join-Path $lua "alifeai_setup_status.job.tmp"; [IO.File]::WriteAllText($tmp, $t, $utf8); Move-Item $tmp (Join-Path $lua "alifeai_setup_status.txt") -Force } catch {}
}
# the AI tab's choices first, then model.txt
function Setting([string]$key, $default) {
  foreach ($f in @((Join-Path $lua "alifeai_setup.txt"), (Join-Path $here "model.txt"))) {
    if (-not (Test-Path -LiteralPath $f)) { continue }
    try { foreach ($l in (Get-Content -LiteralPath $f -Encoding UTF8)) { if ($l -match ('^\s*' + [regex]::Escape($key) + '\s*=\s*(\S+)')) { return $Matches[1] } } } catch {}
  }
  return $default
}
function PostJson([string]$path, $obj, [int]$timeoutMs) {
  $req = [System.Net.HttpWebRequest]::Create($Ollama + $path)
  $req.Method = "POST"; $req.ContentType = "application/json"; $req.Timeout = $timeoutMs; $req.ReadWriteTimeout = $timeoutMs
  $b = $utf8.GetBytes(($obj | ConvertTo-Json -Compress -Depth 5))
  $s = $req.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close()
  return $req.GetResponse()
}

if (@("pull", "test", "warm", "get_ollama", "voice_install", "voice_sample", "voice_install_hd", "voice_sample_hd") -notcontains $Action) { Say "failed" 0 "unknown action"; exit 1 }
if (@("get_ollama", "voice_install", "voice_sample", "voice_install_hd", "voice_sample_hd") -notcontains $Action -and -not (ValidModel $Arg)) { Say "failed" 0 "bad model name"; exit 1 }

# ===== pre-1.0: NPC VOICES (docs/PLAN-VOICE.md) ===============================================================
# A private Python (venv) + piper-tts + ONE voice model (libritts_r, 904 speakers, CC BY 4.0) in
# %LOCALAPPDATA%\ALifeNPCOverhaul\voice: not the Workshop folder (Steam updates can wipe it), not your own Python.
# Downloads resume after a break and are checked (sha256 = Hugging Face's own hash). No admin, no window.
$VoiceDir = Join-Path $env:LOCALAPPDATA "ALifeNPCOverhaul\voice"
$VoiceFiles = @(
  @{ name = "en_US-libritts_r-medium.onnx"; size = 78580914; sha = "10bb85e071d616fcf4071f369f1799d0491492ab3c5d552ec19fb548fac13195" },
  @{ name = "en_US-libritts_r-medium.onnx.json"; size = 20123; sha = "b471dc60d2d8335e819c393d196d6fbf792817f40051257b269878505bc9afb3" }
)
$VoiceUrls = @("https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/libritts_r/medium/")
$PiperPin = "piper-tts==1.8.0"
function Sha([string]$f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower() }
# a Python the voice packages have wheels for: 3.12 / 3.11 / 3.13 / 3.10 first, then any 3 (3.14: unverified)
function VoicePython {
  foreach ($v in @("-3.12", "-3.11", "-3.13", "-3.10")) {
    try { $o = (& py $v --version 2>&1 | Out-String); if ($LASTEXITCODE -eq 0 -and $o -match 'Python 3') { return ,@("py", $v) } } catch {}
  }
  foreach ($c in @(@("py", "-3"), @("python"))) {
    try { $a = @($c | Select-Object -Skip 1) + @("--version"); $o = (& $c[0] @a 2>&1 | Out-String); if ($LASTEXITCODE -eq 0 -and $o -match 'Python 3') { return ,$c } } catch {}
  }
  return $null
}
function Fetch($file, [int]$p0, [int]$p1) {
  $dst = Join-Path $VoiceDir $file.name
  if ((Test-Path -LiteralPath $dst) -and (Get-Item -LiteralPath $dst).Length -eq $file.size -and (Sha $dst) -eq $file.sha) { return $true }
  $part = $dst + ".part"
  foreach ($base in $VoiceUrls) {
    for ($try = 0; $try -lt 3; $try++) {
      try {
        $have = 0; if (Test-Path -LiteralPath $part) { $have = (Get-Item -LiteralPath $part).Length }
        if ($have -ge $file.size) { Remove-Item -LiteralPath $part -Force; $have = 0 }
        $req = [System.Net.HttpWebRequest]::Create($base + $file.name)
        $req.Timeout = 30000; $req.ReadWriteTimeout = 60000; $req.UserAgent = "ALifeNPCOverhaul-voice"
        if ($have -gt 0) { $req.AddRange([int64]$have) }
        $resp = $req.GetResponse()
        if ($have -gt 0 -and [int]$resp.StatusCode -ne 206) { $have = 0; Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
        $in = $resp.GetResponseStream()
        $out = New-Object System.IO.FileStream($part, ([System.IO.FileMode]::Append), ([System.IO.FileAccess]::Write))
        $buf = New-Object byte[] 262144; $done = $have; $last = 0
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
          $out.Write($buf, 0, $n); $done += $n
          if ((NowMs) - $last -gt 700) {
            $last = NowMs
            $pct = $p0 + [int][math]::Floor(($p1 - $p0) * $done / $file.size)
            Say "running" $pct "downloading voices" @{ done_mb = [int]($done / 1MB); total_mb = [int]($file.size / 1MB) }
          }
        }
        $out.Close(); $in.Close(); $resp.Close()
        if ((Get-Item -LiteralPath $part).Length -ne $file.size -or (Sha $part) -ne $file.sha) {
          Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
          throw "the download was damaged (checksum)"
        }
        Move-Item -LiteralPath $part $dst -Force
        return $true
      } catch {
        try { if ($out) { $out.Close() } } catch {}
        $script:fetchErr = $_.Exception.Message
        Start-Sleep 2
      }
    }
  }
  return $false
}
if ($Action -eq "voice_sample") {
  $vpy = Join-Path $VoiceDir "venv\Scripts\python.exe"
  if (-not (Test-Path -LiteralPath $vpy)) { Say "failed" 0 "NPC voices aren't installed yet"; exit 1 }
  $vol = Setting "voice_volume" "80"; if ($vol -notmatch '^\d{1,3}$') { $vol = "80" }
  Say "running" 50 "playing a sample"
  $o = (& $vpy -I (Join-Path $here "alifetalk_voice_sample.py") $VoiceDir $vol 2>&1 | Out-String)
  if ($o -match 'OK') { Say "done" 100 "sample played" } else { Say "failed" 0 ("no sample: " + ($o.Trim() -split "`n" | Select-Object -Last 1)) }
  exit 0
}
if ($Action -eq "voice_install") {
  try {
    New-Item -ItemType Directory -Force -Path $VoiceDir | Out-Null
    $vpy = Join-Path $VoiceDir "venv\Scripts\python.exe"
    if (-not (Test-Path -LiteralPath $vpy)) {
      Say "running" 2 "making a private Python for voices"
      $py = VoicePython
      if ($py -eq $null) { Say "failed" 0 "Python is missing. Run Setup.cmd again (it installs Python), then press Turn on again."; exit 1 }
      $a = @($py | Select-Object -Skip 1) + @("-I", "-m", "venv", (Join-Path $VoiceDir "venv"))
      & $py[0] @a 2>&1 | Out-Null
      if (-not (Test-Path -LiteralPath $vpy)) { Say "failed" 0 "could not make the private Python (venv)"; exit 1 }
    }
    Say "running" 8 "installing the voice engine (Piper)"
    $o = (& $vpy -I -m pip install --disable-pip-version-check --no-input -q $PiperPin 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { Say "failed" 0 ("could not install Piper: " + ($o.Trim() -split "`n" | Select-Object -Last 1)); exit 1 }
    $o = (& $vpy -I -c "import piper, onnxruntime, numpy; print('ok')" 2>&1 | Out-String)
    if ($o -notmatch 'ok') { Say "failed" 0 ("Piper installed but won't load: " + ($o.Trim() -split "`n" | Select-Object -Last 1)); exit 1 }
    if (-not (Fetch $VoiceFiles[1] 40 41)) { Say "failed" 0 ("could not download the voices: " + $script:fetchErr); exit 1 }
    if (-not (Fetch $VoiceFiles[0] 41 98)) { Say "failed" 0 ("could not download the voices: " + $script:fetchErr); exit 1 }
    [IO.File]::WriteAllText((Join-Path $VoiceDir "ready.txt"), ("piper=" + $PiperPin + "`nmodel=libritts_r`nt=" + (NowMs) + "`n"), $utf8)
    Say "done" 100 "NPC voices installed"
  } catch { Say "failed" 0 ("voice install failed: " + $_.Exception.Message); exit 1 }
  exit 0
}

# ===== HD VOICES (docs/PLAN-VOICE-HD.md H7) =====================================================================
# Chatterbox (Resemble AI, MIT) on the graphics card. NVIDIA only (no AMD/Intel path on Windows), 6 GB+ video memory,
# RTX 20 or newer. Own folder, own Python; nothing shared with the Piper voices or your own Python.
$HdDir = Join-Path $env:LOCALAPPDATA "ALifeNPCOverhaul\voice_hd"
$TorchPin = @("torch==2.11.0", "torchaudio==2.11.0")       # tested Nov 28 (cu128: RTX 20 to RTX 50)
$TorchIndex = "https://download.pytorch.org/whl/cu128"
# chatterbox-tts pins torch 2.6 on Python < 3.14 (no RTX 50 support): installed WITHOUT its pins, deps by hand
# (English only: no gradio / pykakasi / pkuseg - those are for its web demo and other languages).
$HdNoDeps = @("chatterbox-tts==0.1.7", "s3tokenizer==0.3.0")
$HdDeps = @("librosa==0.11.0", "transformers==5.2.0", "diffusers==0.29.0", "resemble-perth>=1.0.0", "conformer==0.3.2",
  "safetensors==0.5.3", "pyloudnorm", "omegaconf", "onnx", "tqdm", "einops", "huggingface_hub", "scipy", "soundfile", "sounddevice")
function HdPython {
  foreach ($v in @("-3.12", "-3.13", "-3.11", "-3.14", "-3.10")) {   # 3.14 + 3.12 tested; torch 2.11 has all of these
    try { $o = (& py $v --version 2>&1 | Out-String); if ($LASTEXITCODE -eq 0 -and $o -match 'Python 3\.1[0-4]') { return ,@("py", $v) } } catch {}
  }
  foreach ($c in @(@("python"))) {
    try { $o = (& $c[0] --version 2>&1 | Out-String); if ($LASTEXITCODE -eq 0 -and $o -match 'Python 3\.1[0-4]') { return ,$c } } catch {}
  }
  return $null
}
function DirBytes([string]$d) {
  if (-not (Test-Path -LiteralPath $d)) { return 0 }
  try { return [int64](Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch { return 0 }
}
# run a hidden process; progress = how much a folder has grown toward what we expect. Returns @(exitcode, last line)
function RunGrow([string]$exe, [string[]]$argv, [string]$dir, [int64]$expect, [int]$p0, [int]$p1, [string]$msg) {
  $log = Join-Path $HdDir ("job_" + $p0 + ".log")
  $q = $argv | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }
  $start = DirBytes $dir
  $p = Start-Process -FilePath $exe -ArgumentList ($q -join " ") -WindowStyle Hidden -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + ".err")
  $null = $p.Handle  # without this, ExitCode is $null after the process ends (PowerShell 5.1) and every step "fails"
  try {
    while (-not $p.HasExited) {
      Start-Sleep 3
      $grown = [math]::Max([int64]0, [int64]((DirBytes $dir) - $start))
      $pct = $p0 + [int][math]::Min($p1 - $p0, [math]::Floor(($p1 - $p0) * $grown / [math]::Max([double]1, [double]$expect)))
      Say "running" $pct $msg @{ done_mb = [int]($grown / 1MB); total_mb = [int]($expect / 1MB) }
    }
  } finally {
    # this job failing must not leave pip running on its own (a Retry would race it)
    if (-not $p.HasExited) { try { & taskkill /PID $p.Id /T /F 2>&1 | Out-Null } catch {} }
  }
  $p.WaitForExit()
  # last line: stdout when it worked (warnings go to stderr), stderr first when it failed
  $files = if ($p.ExitCode -eq 0) { @($log, ($log + ".err")) } else { @(($log + ".err"), $log) }
  $last = ""
  foreach ($f in $files) {
    if ($last -or -not (Test-Path -LiteralPath $f)) { continue }
    $t = (Get-Content -LiteralPath $f -Tail 5 -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' } | Select-Object -Last 1)
    if ($t) { $last = [string]$t }
  }
  return @($p.ExitCode, $last)
}
if ($Action -eq "voice_sample_hd") {
  $wav = Join-Path $HdDir "sample.wav"
  if (-not (Test-Path -LiteralPath $wav)) { Say "failed" 0 "HD voices aren't installed yet"; exit 1 }
  Say "running" 50 "playing a sample"
  try { $sp = New-Object System.Media.SoundPlayer $wav; $sp.PlaySync(); Say "done" 100 "sample played" }
  catch { Say "failed" 0 ("no sample: " + $_.Exception.Message) }
  exit 0
}
if ($Action -eq "voice_install_hd") {
  try {
    # 1. the graphics card: NVIDIA, 6 GB+, RTX 20 or newer
    Say "running" 1 "checking the graphics card"
    $smi = $null
    foreach ($c in @("nvidia-smi", (Join-Path $env:SystemRoot "System32\nvidia-smi.exe"))) {
      try { $smi = (& $c --query-gpu=name,memory.total,compute_cap --format=csv,noheader,nounits 2>$null | Select-Object -First 1); if ($smi) { break } } catch {}
    }
    if (-not $smi) { Say "failed" 0 "HD voices need an NVIDIA graphics card (none found). Standard voices work on any PC."; exit 1 }
    $g = $smi -split ',\s*'
    $gname = $g[0].Trim(); $vram = [int]($g[1].Trim()); $cc = [double]::Parse($g[2].Trim(), [Globalization.CultureInfo]::InvariantCulture)
    if ($cc -lt 7.5) { Say "failed" 0 ("HD voices need an RTX 20 series card or newer (found " + $gname + "). Standard voices work fine."); exit 1 }
    if ($vram -lt 5800) { Say "failed" 0 ("HD voices need 6 GB of video memory (" + $gname + " has " + [math]::Round($vram / 1024, 1) + " GB). Standard voices work fine."); exit 1 }
    $warn = if ($vram -lt 7800) { " (6 GB card: use a small AI model, 3-4B)" } else { "" }
    $free = (Get-PSDrive -Name ($env:LOCALAPPDATA.Substring(0, 1))).Free
    if ($free -lt 11GB) { Say "failed" 0 ("HD voices need about 10 GB of free disk space on " + $env:LOCALAPPDATA.Substring(0, 2) + " (" + [math]::Round($free / 1GB, 1) + " GB free)."); exit 1 }
    New-Item -ItemType Directory -Force -Path $HdDir | Out-Null
    [IO.File]::WriteAllText((Join-Path $HdDir "gpu.txt"), ("name=" + $gname + "`nvram_mb=" + $vram + "`ncc=" + $cc + "`n"), $utf8)
    # 2. private Python
    $vpy = Join-Path $HdDir "venv\Scripts\python.exe"
    if (-not (Test-Path -LiteralPath $vpy)) {
      Say "running" 2 ("making a private Python for HD voices" + $warn)
      $py = HdPython
      if ($py -eq $null) { Say "failed" 0 "Python 3.10-3.14 is missing. Run Setup.cmd again (it installs Python), then press Retry."; exit 1 }
      $a = @($py | Select-Object -Skip 1) + @("-I", "-m", "venv", (Join-Path $HdDir "venv"))
      & $py[0] @a 2>&1 | Out-Null
      if (-not (Test-Path -LiteralPath $vpy)) { Say "failed" 0 "could not make the private Python (venv)"; exit 1 }
    }
    $venv = Join-Path $HdDir "venv"
    $pipBase = @("-I", "-m", "pip", "install", "--disable-pip-version-check", "--no-input", "--no-cache-dir", "--progress-bar", "off")
    # 3. PyTorch with CUDA (the big one: ~3 GB download, ~5 GB on disk). Skipped if a CUDA build is there (resume).
    # Whole-line match: Python 3.13+ echoes the -c source in a traceback, so a bare 'cuda' match lies.
    $tq = "import torch; print('TORCH=' + ('gpu' if torch.version.cuda else 'cpu'))"
    $o = (& $vpy -I -c $tq 2>&1 | Out-String)
    if ($o -notmatch '(?m)^TORCH=gpu\s*$') {
      $force = if ($o -match '(?m)^TORCH=cpu\s*$') { @("--force-reinstall") } else { @() }  # a CPU build sneaked in
      $r = RunGrow $vpy ($pipBase + $force + $TorchPin + @("--index-url", $TorchIndex)) $venv 4800MB 3 60 ("downloading PyTorch for your " + $gname + " (about 3 GB)" + $warn)
      if ($r[0] -ne 0) {
        # pinned version gone from the index: newest cu128 build instead
        $r = RunGrow $vpy ($pipBase + $force + @("torch", "torchaudio", "--index-url", $TorchIndex)) $venv 4800MB 3 60 "downloading PyTorch (about 3 GB)"
        if ($r[0] -ne 0) { Say "failed" 0 ("could not install PyTorch: " + $r[1]); exit 1 }
      }
      $o = (& $vpy -I -c $tq 2>&1 | Out-String)
      if ($o -notmatch '(?m)^TORCH=gpu\s*$') { Say "failed" 0 "PyTorch installed without graphics card support. Press Retry."; exit 1 }
    }
    # the rest must never swap PyTorch for the plain (CPU-only) one from PyPI: pin what's installed
    $cons = Join-Path $HdDir "constraints.txt"
    $o = (& $vpy -I -c "import torch, torchaudio; print('PIN=torch==' + torch.__version__); print('PIN=torchaudio==' + torchaudio.__version__)" 2>&1 | Out-String)
    $pins = @([regex]::Matches($o, '(?m)^PIN=(\S+)') | ForEach-Object { $_.Groups[1].Value })
    [IO.File]::WriteAllText($cons, (($pins -join "`n") + "`n"), $utf8)
    $pipBase += @("-c", $cons)
    # 4. Chatterbox + what it needs (English)
    $r = RunGrow $vpy ($pipBase + $HdDeps) $venv 700MB 60 70 "installing the HD voice engine"
    if ($r[0] -ne 0) { Say "failed" 0 ("could not install the HD voice engine: " + $r[1]); exit 1 }
    $r = RunGrow $vpy ($pipBase + @("--no-deps") + $HdNoDeps) $venv 5MB 70 71 "installing Chatterbox"
    if ($r[0] -ne 0) { Say "failed" 0 ("could not install Chatterbox: " + $r[1]); exit 1 }
    # Piper inside the HD Python too: it covers background chatter and the first seconds (optional)
    $r = RunGrow $vpy ($pipBase + @($PiperPin)) $venv 40MB 71 72 "installing the light voices for background talk"
    $o = (& $vpy -I -c "import torch, torchaudio, chatterbox.tts, sounddevice, perth; print('LOAD=' + str(torch.cuda.is_available()))" 2>&1 | Out-String)
    if ($o -notmatch '(?m)^LOAD=True\s*$') {
      if ($o -match '(?m)^LOAD=False\s*$') { Say "failed" 0 "PyTorch can't use the graphics card. Update the NVIDIA driver, then press Retry."; exit 1 }
      Say "failed" 0 ("HD engine installed but won't load: " + ($o.Trim() -split "`n" | Select-Object -Last 1)); exit 1
    }
    # 5. the model (~3 GB, Hugging Face cache in voice_hd\hf; resumes)
    $env:HF_HOME = Join-Path $HdDir "hf"
    $env:HF_HUB_DISABLE_TELEMETRY = "1"
    Remove-Item Env:HF_HUB_OFFLINE -ErrorAction SilentlyContinue
    $r = RunGrow $vpy @("-I", (Join-Path $here "alifetalk_hd_check.py"), "fetch", $HdDir) (Join-Path $HdDir "hf") 3200MB 72 95 "downloading the HD voice model (about 3 GB)"
    if ($r[1] -notmatch '^OK') { Say "failed" 0 ("could not download the HD model: " + $r[1]); exit 1 }
    # 6. a real line on the graphics card (catches driver / memory problems now, not mid-game)
    Say "running" 96 "testing a voice on the graphics card"
    $env:HF_HUB_OFFLINE = "1"
    $o = (& $vpy -I (Join-Path $here "alifetalk_hd_check.py") smoke $HdDir (Join-Path $here "voices\hd_refs") 2>$null | Out-String)
    $last = ($o.Trim() -split "`n" | Select-Object -Last 1)
    if ($last -notmatch '^OK') { Say "failed" 0 $last; exit 1 }
    [IO.File]::WriteAllText((Join-Path $HdDir "ready.txt"), ("engine=chatterbox-tts 0.1.7`ncheck=" + $last + "`nt=" + (NowMs) + "`n"), $utf8)
    Get-ChildItem -LiteralPath $HdDir -Filter "job_*.log*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Say "done" 100 ("HD voices installed: " + ($last -replace '^OK\s*', ''))
  } catch { Say "failed" 0 ("HD voice install failed: " + $_.Exception.Message); exit 1 }
  exit 0
}

if ($Action -eq "pull") {
  Say "running" 0 "connecting"
  try {
    $resp = PostJson "/api/pull" @{ model = $Arg; name = $Arg; stream = $true } 3600000
    $rd = New-Object System.IO.StreamReader($resp.GetResponseStream())
    $last = 0; $pct = 0
    while ($null -ne ($line = $rd.ReadLine())) {
      $j = $null; try { $j = $line | ConvertFrom-Json } catch { continue }
      if ($j.error) { Say "failed" $pct ([string]$j.error); $rd.Close(); exit 1 }
      $extra = @{}
      if ($j.total -and $j.completed) {
        $pct = [int][math]::Floor(100.0 * $j.completed / $j.total)
        $extra["done_mb"] = [int]($j.completed / 1MB); $extra["total_mb"] = [int]($j.total / 1MB)
      }
      if ((NowMs) - $last -gt 700) { $last = NowMs; Say "running" $pct ([string]$j.status) $extra }
    }
    $rd.Close()
    Say "done" 100 ("downloaded " + $Arg)
  } catch { Say "failed" 0 ("download failed: " + $_.Exception.Message); exit 1 }
  exit 0
}

if ($Action -eq "test" -or $Action -eq "warm") {
  $ctx = 4096; try { $ctx = [int](Setting "num_ctx" 4096) } catch {}
  $wait = 180; try { $wait = [int](Setting "warmup" 180) } catch {}
  $prompt = if ($Action -eq "test") { "You are a tired survivor in a zombie apocalypse in Kentucky. A stranger walks up. Greet them in one short sentence, in character." } else { "" }
  Say "running" 10 ("loading " + $Arg)
  try {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $resp = PostJson "/api/generate" @{ model = $Arg; prompt = $prompt; stream = $false; keep_alive = "60m"; options = @{ num_ctx = $ctx; num_predict = 40 } } (1000 * ($wait + 60))
    $rd = New-Object System.IO.StreamReader($resp.GetResponseStream()); $body = $rd.ReadToEnd(); $rd.Close()
    $ms = $sw.ElapsedMilliseconds
    $r = $body | ConvertFrom-Json
    if ($r.error) { Say "failed" 0 ([string]$r.error); exit 1 }
    $extra = @{ model = $Arg; ms = $ms; load_ms = [int64]([double]$r.load_duration / 1e6) }
    if ([double]$r.eval_duration -gt 0) { $extra["tps"] = [math]::Round([double]$r.eval_count / ([double]$r.eval_duration / 1e9), 1) }
    $reply = ([string]$r.response).Trim()
    if ($reply.Length -gt 180) { $reply = $reply.Substring(0, 180) }
    $extra["reply"] = $reply
    try {
      $ps = Invoke-RestMethod ($Ollama + "/api/ps") -TimeoutSec 5
      $e = $ps.models | Where-Object { $_.name -eq $Arg -or $_.model -eq $Arg -or $_.name -eq ($Arg + ":latest") } | Select-Object -First 1
      if ($e -and [double]$e.size -gt 0) { $extra["gpu"] = [int][math]::Floor(100.0 * [double]$e.size_vram / [double]$e.size) }
    } catch {}
    Say "done" 100 ("answered in " + [math]::Round($ms / 1000, 1) + " s") $extra
  } catch { Say "failed" 0 ("no answer: " + $_.Exception.Message); exit 1 }
  exit 0
}

if ($Action -eq "get_ollama") {
  if (Get-Command ollama -ErrorAction SilentlyContinue) { Say "done" 100 "Ollama is already installed"; exit 0 }
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Start-Process "https://ollama.com/download"
    Say "failed" 0 "no winget on this PC: the download page opened in your browser. Install it, then come back."
    exit 1
  }
  Say "running" 20 "installing with winget (Windows may ask: click Yes)"
  try {
    $p = Start-Process winget -ArgumentList "install --id Ollama.Ollama -e --accept-source-agreements --accept-package-agreements" -WindowStyle Hidden -PassThru -Wait
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
    if (Get-Command ollama -ErrorAction SilentlyContinue) { Say "done" 100 "Ollama installed"; exit 0 }
    $local = Join-Path $env:LOCALAPPDATA "Programs\Ollama\ollama.exe"
    if (Test-Path -LiteralPath $local) { Say "done" 100 "Ollama installed"; exit 0 }
    Say "failed" 0 ("winget finished (code " + $p.ExitCode + ") but Ollama isn't there. Get it from ollama.com/download.")
  } catch { Say "failed" 0 ("could not run winget: " + $_.Exception.Message) }
  exit 1
}
