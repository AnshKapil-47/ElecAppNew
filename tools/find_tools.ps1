<#
.SYNOPSIS
  Finds Flutter, the Android SDK, Java, Python and Git on this PC (no PATH needed) and
  remembers what it found in builder_config.json (git-ignored).

.DESCRIPTION
  Used by build_customer.ps1, setup_builder.ps1 and the web builder.
    - dot-source it:      . .\tools\find_tools.ps1      then   $t = Get-BuilderTools
    - or run it:          powershell -File tools\find_tools.ps1 -Json [-Quick] [-Refresh]

  Every tool is checked, not just found: Flutter must answer "flutter --version" (not with -Quick),
  the Android SDK needs build-tools and platforms, Java must be 17 - 21, Python must be a real
  Python 3 with pip (the MSYS python is refused), the keystore must exist.
  The saved paths in builder_config.json are re-checked each time and searched again when a
  path no longer works.

  Keep this file ASCII (Windows PowerShell 5.1 reads it in the ANSI code page).
#>
[CmdletBinding()]
param(
    [switch]$Json,
    [switch]$Quick,
    [switch]$Refresh
)

$script:FindToolsRoot = Split-Path -Parent $PSScriptRoot
$script:ConfigPath = Join-Path $script:FindToolsRoot 'builder_config.json'

# ------------------------------------------------------------------ helpers
function Invoke-Quiet {
    # Runs a program, returns @{ Code; Text }. Never throws (PowerShell 5.1 treats stderr as errors).
    param([string]$Exe, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 120)
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = (($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill() } catch { }
            return @{ Code = -1; Text = 'timed out' }
        }
        $p.WaitForExit()
        return @{ Code = $p.ExitCode; Text = ($outTask.Result + "`n" + $errTask.Result).Trim() }
    } catch {
        return @{ Code = -1; Text = $_.Exception.Message }
    } finally { $ErrorActionPreference = $saved }
}

function Get-DriveRoots {
    $roots = @()
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -eq 'Fixed' -and $d.IsReady) { $roots += $d.RootDirectory.FullName }
    }
    return $roots
}

function Resolve-Wildcard([string]$pattern) {
    # Folders matching a path with * in it (newest last).
    $out = @()
    try { $out = @(Get-ChildItem -Path $pattern -Directory -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.FullName }) } catch { }
    return $out
}

function Add-Unique($list, [string]$value) {
    if ($value -and ($list -notcontains $value)) { [void]$list.Add($value) }
}

# ------------------------------------------------------------------ Flutter
function Get-FlutterCandidates {
    $c = New-Object System.Collections.ArrayList
    if ($env:FLUTTER_ROOT) { Add-Unique $c $env:FLUTTER_ROOT }
    $cmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) {
        Add-Unique $c (Split-Path -Parent (Split-Path -Parent $cmd.Source))
    }
    foreach ($p in @('C:\flutter', 'C:\src\flutter', 'D:\flutter',
            (Join-Path $env:USERPROFILE 'flutter'),
            (Join-Path $env:USERPROFILE 'Documents\flutter'),
            (Join-Path $env:USERPROFILE 'development\flutter'),
            (Join-Path $env:USERPROFILE 'Downloads\flutter'),
            (Join-Path $env:LOCALAPPDATA 'flutter'))) { Add-Unique $c $p }
    foreach ($r in (Get-DriveRoots)) {
        Add-Unique $c (Join-Path $r 'flutter')
        Add-Unique $c (Join-Path $r 'src\flutter')
    }
    return $c
}

function Test-FlutterRoot([string]$root, [switch]$Quick, [string]$GitDir) {
    # -> @{ Ok; Root; Bat; Version; Problem }
    $bat = Join-Path $root 'bin\flutter.bat'
    if (-not (Test-Path -LiteralPath $bat)) { return @{ Ok = $false; Root = $root; Bat = $bat; Version = ''; Problem = 'bin\flutter.bat not found' } }
    if ($Quick) { return @{ Ok = $true; Root = $root; Bat = $bat; Version = ''; Problem = '' } }
    $savedPath = $env:PATH
    try {
        if ($GitDir) { $env:PATH = "$GitDir;$env:PATH" }
        $r = Invoke-Quiet $bat @('--version') 600
    } finally { $env:PATH = $savedPath }
    $first = ($r.Text -split "`n" | Where-Object { $_ -match 'Flutter\s+\d' } | Select-Object -First 1)
    if ($r.Code -eq 0 -and $first) {
        return @{ Ok = $true; Root = $root; Bat = $bat; Version = $first.Trim(); Problem = '' }
    }
    return @{ Ok = $false; Root = $root; Bat = $bat; Version = ''; Problem = ('"flutter --version" failed: ' + (($r.Text -split "`n" | Select-Object -First 2) -join ' ')) }
}

function Find-Flutter([string]$Saved, [switch]$Quick, [string]$GitDir) {
    $tried = @()
    $list = New-Object System.Collections.ArrayList
    if ($Saved) { Add-Unique $list $Saved }
    foreach ($c in (Get-FlutterCandidates)) { Add-Unique $list $c }
    foreach ($root in $list) {
        $r = Test-FlutterRoot $root -Quick:$Quick -GitDir $GitDir
        if ($r.Ok) { return $r }
        if (Test-Path -LiteralPath (Join-Path $root 'bin\flutter.bat')) { $tried += "$root ($($r.Problem))" }
    }
    $msg = 'Flutter was not found.'
    if ($tried.Count -gt 0) { $msg = 'Flutter was found but does not work: ' + ($tried -join '; ') }
    return @{ Ok = $false; Root = ''; Bat = ''; Version = ''; Problem = $msg }
}

# ------------------------------------------------------------------ Android SDK
function Test-AndroidSdk([string]$dir) {
    # -> @{ Ok; Path; Problem; Sdkmanager; Missing }
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) {
        return @{ Ok = $false; Path = $dir; Problem = 'folder not found'; Sdkmanager = ''; Missing = @() }
    }
    $missing = @()
    foreach ($sub in @('build-tools', 'platforms')) {
        $p = Join-Path $dir $sub
        $has = (Test-Path -LiteralPath $p) -and @(Get-ChildItem -LiteralPath $p -Directory -ErrorAction SilentlyContinue).Count -gt 0
        if (-not $has) { $missing += $sub }
    }
    $mgr = ''
    foreach ($m in @('cmdline-tools\latest\bin\sdkmanager.bat')) {
        $p = Join-Path $dir $m
        if (Test-Path -LiteralPath $p) { $mgr = $p }
    }
    if (-not $mgr) {
        $any = @(Get-ChildItem -Path (Join-Path $dir 'cmdline-tools\*\bin\sdkmanager.bat') -ErrorAction SilentlyContinue)
        if ($any.Count -gt 0) { $mgr = $any[0].FullName }
    }
    if (-not $mgr -and (Test-Path -LiteralPath (Join-Path $dir 'tools\bin\sdkmanager.bat'))) { $mgr = (Join-Path $dir 'tools\bin\sdkmanager.bat') }
    $problem = ''
    if ($missing.Count -gt 0) { $problem = 'missing ' + ($missing -join ' and ') }
    return @{ Ok = ($missing.Count -eq 0); Path = $dir; Problem = $problem; Sdkmanager = $mgr; Missing = $missing }
}

function Find-AndroidSdk([string]$Saved) {
    $list = New-Object System.Collections.ArrayList
    if ($Saved) { Add-Unique $list $Saved }
    if ($env:ANDROID_HOME) { Add-Unique $list $env:ANDROID_HOME }
    if ($env:ANDROID_SDK_ROOT) { Add-Unique $list $env:ANDROID_SDK_ROOT }
    Add-Unique $list (Join-Path $env:LOCALAPPDATA 'Android\Sdk')
    Add-Unique $list 'C:\Android\Sdk'
    Add-Unique $list 'C:\Program Files (x86)\Android\android-sdk'
    foreach ($r in (Get-DriveRoots)) { Add-Unique $list (Join-Path $r 'Android\Sdk') }
    $firstProblem = $null
    foreach ($d in $list) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        $r = Test-AndroidSdk $d
        if ($r.Ok) { return $r }
        if (-not $firstProblem) { $firstProblem = $r }
    }
    if ($firstProblem) { return $firstProblem }
    return @{ Ok = $false; Path = ''; Problem = 'Android SDK was not found'; Sdkmanager = ''; Missing = @('build-tools', 'platforms') }
}

# ------------------------------------------------------------------ Java
function Get-JavaMajor([string]$javaHome, [switch]$Quick) {
    # -> major version number, or 0 when this is not a working JDK
    $exe = Join-Path $javaHome 'bin\java.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return 0 }
    $release = Join-Path $javaHome 'release'
    if ($Quick -and (Test-Path -LiteralPath $release)) {
        $line = Get-Content -LiteralPath $release -ErrorAction SilentlyContinue | Where-Object { $_ -match '^JAVA_VERSION=' } | Select-Object -First 1
        if ($line -match '"(\d+)(?:\.(\d+))?') {
            if ($Matches[1] -eq '1' -and $Matches[2]) { return [int]$Matches[2] }
            return [int]$Matches[1]
        }
    }
    $r = Invoke-Quiet $exe @('-version') 30
    if ($r.Text -match 'version "(\d+)(?:\.(\d+))?') {
        if ($Matches[1] -eq '1' -and $Matches[2]) { return [int]$Matches[2] }   # "1.8.0" = Java 8
        return [int]$Matches[1]
    }
    return 0
}

function Get-JavaCandidates {
    $c = New-Object System.Collections.ArrayList
    if ($env:JAVA_HOME) { Add-Unique $c $env:JAVA_HOME }
    foreach ($p in @('C:\Program Files\Android\Android Studio\jbr',
            'C:\Program Files\Android\Android Studio Preview\jbr',
            (Join-Path $env:LOCALAPPDATA 'Programs\Android Studio\jbr'))) { Add-Unique $c $p }
    foreach ($pat in @(
            (Join-Path $env:LOCALAPPDATA 'JetBrains\Toolbox\apps\AndroidStudio\*\*\jbr'),
            (Join-Path $env:LOCALAPPDATA 'JetBrains\Toolbox\apps\android-studio\*\*\jbr'),
            (Join-Path $env:LOCALAPPDATA 'JetBrains\Toolbox\apps\AndroidStudio\*\*\*\jbr'),
            'C:\Program Files\Eclipse Adoptium\jdk-*',
            'C:\Program Files\Microsoft\jdk-*',
            'C:\Program Files\Java\jdk-*',
            'C:\Program Files\Zulu\zulu-*',
            'C:\Program Files\Amazon Corretto\jdk*',
            'C:\Program Files\OpenJDK\jdk-*')) {
        foreach ($p in (Resolve-Wildcard $pat)) { Add-Unique $c $p }
    }
    $cmd = Get-Command java -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) {
        # "java.exe" on PATH may be a launcher stub: ask it where its home is.
        $r = Invoke-Quiet $cmd.Source @('-XshowSettings:properties', '-version') 30
        if ($r.Text -match 'java\.home\s*=\s*(.+)') { Add-Unique $c $Matches[1].Trim() }
        Add-Unique $c (Split-Path -Parent (Split-Path -Parent $cmd.Source))
    }
    return $c
}

function Find-Java([string]$Saved, [switch]$Quick) {
    $list = New-Object System.Collections.ArrayList
    if ($Saved) { Add-Unique $list $Saved }
    foreach ($c in (Get-JavaCandidates)) { Add-Unique $list $c }
    $best = $null
    $wrong = @()
    foreach ($h in $list) {
        $major = Get-JavaMajor $h -Quick:$Quick
        if ($major -eq 0) { continue }
        if ($major -ge 17 -and $major -le 21) {
            $r = @{ Ok = $true; Home = $h; Major = $major; Problem = '' }
            if ($major -eq 17) { return $r }          # exactly what Android builds are tested with
            if (-not $best) { $best = $r }
        } else { $wrong += "Java $major at $h" }
    }
    if ($best) { return $best }
    $msg = 'Java 17 was not found.'
    if ($wrong.Count -gt 0) { $msg = 'Java 17 (or 21) is needed, only found: ' + ($wrong -join '; ') }
    return @{ Ok = $false; Home = ''; Major = 0; Problem = $msg }
}

# ------------------------------------------------------------------ Python
function Test-PythonExe([string]$exe) {
    # -> @{ Ok; Exe; Version; Problem }
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { return @{ Ok = $false; Exe = $exe; Version = ''; Problem = 'not found' } }
    $r = Invoke-Quiet $exe @('-c', 'import sys; print(sys.version_info[0], sys.version_info[1]); print(sys.executable)') 30
    if ($r.Code -ne 0 -or $r.Text -notmatch '^(\d+) (\d+)') { return @{ Ok = $false; Exe = $exe; Version = ''; Problem = 'does not run' } }
    $major = [int]$Matches[1]; $minor = [int]$Matches[2]
    if ($major -ne 3 -or $minor -lt 9) { return @{ Ok = $false; Exe = $exe; Version = "$major.$minor"; Problem = "Python $major.$minor is too old (need 3.9+)" } }
    if ($exe -match 'msys|mingw|cygwin' -or $r.Text -match 'msys|mingw|cygwin') {
        return @{ Ok = $false; Exe = $exe; Version = "$major.$minor"; Problem = 'this is the MSYS Python (no pip); install Python from python.org' }
    }
    $pip = Invoke-Quiet $exe @('-m', 'pip', '--version') 60
    if ($pip.Code -ne 0) { return @{ Ok = $false; Exe = $exe; Version = "$major.$minor"; Problem = 'pip is missing' } }
    return @{ Ok = $true; Exe = $exe; Version = "$major.$minor"; Problem = '' }
}

function Find-Python([string]$Saved) {
    $list = New-Object System.Collections.ArrayList
    if ($Saved) { Add-Unique $list $Saved }
    # the Windows launcher first: "py -3" knows every installed Python 3
    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($py) {
        $r = Invoke-Quiet $py.Source @('-3', '-c', 'import sys; print(sys.executable)') 30
        if ($r.Code -eq 0 -and $r.Text) { Add-Unique $list ($r.Text -split "`n" | Select-Object -Last 1).Trim() }
    }
    foreach ($name in @('python', 'python3')) {
        foreach ($cmd in @(Get-Command $name -All -ErrorAction SilentlyContinue)) {
            if ($cmd.Source -and $cmd.Source -notmatch 'WindowsApps') { Add-Unique $list $cmd.Source }
        }
    }
    foreach ($pat in @((Join-Path $env:LOCALAPPDATA 'Programs\Python\Python3*'), 'C:\Python3*',
            'C:\Program Files\Python3*', 'C:\Program Files (x86)\Python3*')) {
        foreach ($d in (Resolve-Wildcard $pat)) { Add-Unique $list (Join-Path $d 'python.exe') }
    }
    $first = $null
    foreach ($e in $list) {
        $r = Test-PythonExe $e
        if ($r.Ok) { return $r }
        if (-not $first -and (Test-Path -LiteralPath $e)) { $first = $r }
    }
    if ($first) { return $first }
    return @{ Ok = $false; Exe = ''; Version = ''; Problem = 'Python 3 was not found' }
}

# ------------------------------------------------------------------ Git / winget (setup only)
function Find-Git([string]$Saved) {
    $list = New-Object System.Collections.ArrayList
    if ($Saved) { Add-Unique $list $Saved }
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { Add-Unique $list $cmd.Source }
    foreach ($p in @('C:\Program Files\Git\cmd\git.exe', 'C:\Program Files (x86)\Git\cmd\git.exe',
            (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe'))) { Add-Unique $list $p }
    foreach ($g in $list) {
        if (Test-Path -LiteralPath $g) { return @{ Ok = $true; Exe = $g; Problem = '' } }
    }
    return @{ Ok = $false; Exe = ''; Problem = 'Git was not found' }
}

# ------------------------------------------------------------------ keystore
function Read-KeyProperties {
    $file = Join-Path $script:FindToolsRoot 'android\key.properties'
    $props = @{}
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    foreach ($line in Get-Content -LiteralPath $file -Encoding UTF8) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $i = $line.IndexOf('=')
        $props[$line.Substring(0, $i).Trim()] = $line.Substring($i + 1).Trim()
    }
    return $props
}

function Test-Keystore {
    # -> @{ Ok; Path; Problem }   (key.properties exists, all keys present, the keystore file exists)
    $props = Read-KeyProperties
    if ($null -eq $props) { return @{ Ok = $false; Path = ''; Problem = 'android\key.properties is missing' } }
    foreach ($k in @('storeFile', 'storePassword', 'keyPassword', 'keyAlias')) {
        if (-not $props[$k] -or $props[$k] -match '^YOUR_|^C:/Users/you/') {
            return @{ Ok = $false; Path = ''; Problem = "android\key.properties has no real value for $k" }
        }
    }
    $store = $props['storeFile']
    if (-not [System.IO.Path]::IsPathRooted($store)) { $store = Join-Path (Join-Path $script:FindToolsRoot 'android\app') $store }
    $store = $store -replace '/', '\'
    if (-not (Test-Path -LiteralPath $store)) { return @{ Ok = $false; Path = $store; Problem = "the keystore file is missing: $store" } }
    return @{ Ok = $true; Path = $store; Problem = '' }
}

# ------------------------------------------------------------------ saved config
function Read-BuilderConfig {
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try { return (Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { }
    }
    return $null
}

function Save-BuilderConfig($t) {
    $obj = [ordered]@{
        flutter_root = $t.Flutter.Root
        android_sdk  = $t.Sdk.Path
        java_home    = $t.Java.Home
        python       = $t.Python.Exe
        git          = $t.Git.Exe
        saved_at     = (Get-Date).ToString('s')
    }
    [IO.File]::WriteAllText($script:ConfigPath, ($obj | ConvertTo-Json), (New-Object System.Text.UTF8Encoding $false))
}

function Get-BuilderTools {
    <#
      Finds every tool (re-using builder_config.json while its paths still work) and returns
      @{ Flutter; Sdk; Java; Python; Git; Keystore; AllOk; Problems }.
    #>
    param([switch]$Quick, [switch]$Refresh, [switch]$NoSave)
    $cfg = $null
    if (-not $Refresh) { $cfg = Read-BuilderConfig }
    $sv = @{ flutter = ''; sdk = ''; java = ''; python = ''; git = '' }
    if ($cfg) {
        $sv.flutter = [string]$cfg.flutter_root; $sv.sdk = [string]$cfg.android_sdk
        $sv.java = [string]$cfg.java_home; $sv.python = [string]$cfg.python; $sv.git = [string]$cfg.git
    }
    $git = Find-Git $sv.git
    $gitDir = ''
    if ($git.Ok) { $gitDir = Split-Path -Parent $git.Exe }
    $t = [ordered]@{
        Git      = $git
        Flutter  = (Find-Flutter $sv.flutter -Quick:$Quick -GitDir $gitDir)
        Sdk      = (Find-AndroidSdk $sv.sdk)
        Java     = (Find-Java $sv.java -Quick:$Quick)
        Python   = (Find-Python $sv.python)
        Keystore = (Test-Keystore)
    }
    $problems = @()
    if (-not $t.Flutter.Ok) { $problems += 'Flutter: ' + $t.Flutter.Problem }
    if (-not $t.Sdk.Ok) { $problems += 'Android SDK: ' + $t.Sdk.Problem }
    if (-not $t.Java.Ok) { $problems += 'Java: ' + $t.Java.Problem }
    if (-not $t.Python.Ok) { $problems += 'Python: ' + $t.Python.Problem }
    if (-not $t.Keystore.Ok) { $problems += 'Keystore: ' + $t.Keystore.Problem }
    $t.Problems = $problems
    $t.AllOk = ($problems.Count -eq 0)
    # remember what works (only when it differs from what is saved)
    if (-not $NoSave -and ($t.Flutter.Ok -or $t.Sdk.Ok -or $t.Java.Ok -or $t.Python.Ok)) {
        $changed = ($t.Flutter.Root -ne $sv.flutter) -or ($t.Sdk.Path -ne $sv.sdk) -or ($t.Java.Home -ne $sv.java) -or
            ($t.Python.Exe -ne $sv.python) -or ($t.Git.Exe -ne $sv.git)
        if ($changed -or -not $cfg) {
            try { Save-BuilderConfig $t } catch { }
        }
    }
    return $t
}

function Set-BuilderEnvironment($t) {
    # Sets JAVA_HOME / ANDROID_HOME / FLUTTER_ROOT and puts the tools first in PATH for THIS process only.
    $paths = @()
    if ($t.Java.Ok) { $env:JAVA_HOME = $t.Java.Home; $paths += (Join-Path $t.Java.Home 'bin') }
    if ($t.Sdk.Path) {
        $env:ANDROID_HOME = $t.Sdk.Path
        $env:ANDROID_SDK_ROOT = $t.Sdk.Path
        $paths += (Join-Path $t.Sdk.Path 'platform-tools')
    }
    if ($t.Flutter.Ok) { $env:FLUTTER_ROOT = $t.Flutter.Root; $paths += (Join-Path $t.Flutter.Root 'bin') }
    if ($t.Git.Ok) { $paths += (Split-Path -Parent $t.Git.Exe) }
    if ($paths.Count -gt 0) { $env:PATH = (($paths -join ';') + ';' + $env:PATH) }
}

function Get-FlutterAndroidRequirements($flutterRoot) {
    # The Android platform and NDK this Flutter version builds with (read from its own gradle plugin).
    $file = Join-Path $flutterRoot 'packages\flutter_tools\gradle\src\main\kotlin\FlutterExtension.kt'
    $r = @{ CompileSdk = 36; Ndk = ''; BuildTools = '' }
    if (Test-Path -LiteralPath $file) {
        $text = Get-Content -LiteralPath $file -Raw
        if ($text -match 'compileSdkVersion\s*:\s*Int\s*=\s*(\d+)') { $r.CompileSdk = [int]$Matches[1] }
        if ($text -match 'ndkVersion\s*:\s*String\s*=\s*"([^"]+)"') { $r.Ndk = $Matches[1] }
    }
    return $r
}

# ------------------------------------------------------------------ run as a script
if ($MyInvocation.InvocationName -ne '.') {
    $tools = Get-BuilderTools -Quick:$Quick -Refresh:$Refresh
    if ($Json) {
        $out = [ordered]@{
            all_ok   = $tools.AllOk
            flutter  = [ordered]@{ ok = $tools.Flutter.Ok; path = $tools.Flutter.Root; version = $tools.Flutter.Version; problem = $tools.Flutter.Problem }
            sdk      = [ordered]@{ ok = $tools.Sdk.Ok; path = $tools.Sdk.Path; problem = $tools.Sdk.Problem; sdkmanager = $tools.Sdk.Sdkmanager }
            java     = [ordered]@{ ok = $tools.Java.Ok; path = $tools.Java.Home; version = $tools.Java.Major; problem = $tools.Java.Problem }
            python   = [ordered]@{ ok = $tools.Python.Ok; path = $tools.Python.Exe; version = $tools.Python.Version; problem = $tools.Python.Problem }
            git      = [ordered]@{ ok = $tools.Git.Ok; path = $tools.Git.Exe }
            keystore = [ordered]@{ ok = $tools.Keystore.Ok; path = $tools.Keystore.Path; problem = $tools.Keystore.Problem }
            problems = @($tools.Problems)
        }
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $out | ConvertTo-Json -Depth 4
    } else {
        function Show($name, $ok, $detail) {
            $mark = if ($ok) { '[ OK ]' } else { '[MISSING]' }
            $color = if ($ok) { 'Green' } else { 'Red' }
            Write-Host ("{0,-10} {1,-9} {2}" -f $name, $mark, $detail) -ForegroundColor $color
        }
        Show 'Flutter' $tools.Flutter.Ok ($(if ($tools.Flutter.Ok) { "$($tools.Flutter.Root) $($tools.Flutter.Version)" } else { $tools.Flutter.Problem }))
        Show 'Android' $tools.Sdk.Ok ($(if ($tools.Sdk.Ok) { $tools.Sdk.Path } else { $tools.Sdk.Problem }))
        Show 'Java' $tools.Java.Ok ($(if ($tools.Java.Ok) { "$($tools.Java.Home) (Java $($tools.Java.Major))" } else { $tools.Java.Problem }))
        Show 'Python' $tools.Python.Ok ($(if ($tools.Python.Ok) { "$($tools.Python.Exe) ($($tools.Python.Version))" } else { $tools.Python.Problem }))
        Show 'Git' $tools.Git.Ok ($(if ($tools.Git.Ok) { $tools.Git.Exe } else { '(only needed by setup_builder.bat)' }))
        Show 'Keystore' $tools.Keystore.Ok ($(if ($tools.Keystore.Ok) { $tools.Keystore.Path } else { $tools.Keystore.Problem }))
    }
    if ($tools.AllOk) { exit 0 } else { exit 1 }
}
