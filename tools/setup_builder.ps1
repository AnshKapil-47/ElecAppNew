<#
.SYNOPSIS
  One-click setup of a new Windows PC for the ElecSarthi web builder (run through setup_builder.bat).

.DESCRIPTION
  1. finds Git, Python 3, Java 17, Flutter and the Android SDK (tools\find_tools.ps1);
     for every MISSING one it explains what it is and offers (Y/N) to install it
  2. installs the Python packages (flask pillow openpyxl sqlcipher3-wheels)
  3. flutter pub get
  4. the signing keystore: copies YOUR existing official keystore to %USERPROFILE%\ElecSarthiKeys\
     and writes android\key.properties. It NEVER creates a keystore.
  5. flutter doctor and a green / red summary

  Safe to run again: whatever already works is skipped. The internet is needed only here; the
  builder itself and the app stay offline.

.PARAMETER Yes        answer Y to every install question (no questions asked)
.PARAMETER CheckOnly  change nothing, only report what is missing
.PARAMETER SkipTools  (tests) do not offer to install tools
.PARAMETER SkipPackages (tests) skip pip install and flutter pub get

  Keep this file ASCII (Windows PowerShell 5.1 reads it in the ANSI code page).
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$CheckOnly,
    [switch]$SkipTools,
    [switch]$SkipPackages
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
$env:PYTHONUTF8 = '1'
. (Join-Path $PSScriptRoot 'find_tools.ps1')

$script:Summary = New-Object System.Collections.ArrayList
$FlutterTarget = 'C:\flutter'
$CmdlineToolsUrl = 'https://dl.google.com/android/repository/commandlinetools-win-11076708_latest.zip'

function Say([string]$text, [string]$color = 'Gray') { Write-Host $text -ForegroundColor $color }
function Title([string]$text) { Write-Host ''; Write-Host ('== ' + $text) -ForegroundColor Cyan }

function Add-Result([string]$name, [bool]$ok, [string]$detail) {
    [void]$script:Summary.Add([pscustomobject]@{ Name = $name; Ok = $ok; Detail = $detail })
}

function Ask-YesNo([string]$question) {
    if ($CheckOnly) { return $false }
    if ($Yes) { Say "$question  -> Y (automatic)" 'DarkGray'; return $true }
    while ($true) {
        $a = Read-Host "$question [Y/N]"
        if ($null -eq $a) { return $false }          # no keyboard (redirected input): do not install
        if ($a -match '^\s*[Yy]') { return $true }
        if ($a -match '^\s*[Nn]') { return $false }
    }
}

function Run-Program([string]$exe, [string[]]$arguments, [string]$what) {
    # Runs a program, shows its output, returns the exit code. stderr text is not an error here.
    Say ("   > " + $what) 'DarkGray'
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $exe @arguments 2>&1 | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor DarkGray }
        return $LASTEXITCODE
    } finally { $ErrorActionPreference = $saved }
}

function Has-Winget { return [bool](Get-Command winget -ErrorAction SilentlyContinue) }

function Install-Winget([string]$id, [string]$name) {
    if (-not (Has-Winget)) { return $false }
    $code = Run-Program 'winget' @('install', '--id', $id, '-e', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements') "winget install $name"
    return ($code -eq 0)
}

function Show-Manual([string]$name, [string]$link, [string[]]$steps) {
    Say ("   Automatic install is not possible for " + $name + ". Do it by hand:") 'Yellow'
    Say ("   Download : " + $link) 'Yellow'
    foreach ($s in $steps) { Say ("   - " + $s) 'Yellow' }
    Say '   Then run setup_builder.bat again.' 'Yellow'
}

# ------------------------------------------------------------------ header
Write-Host ''
Write-Host '=============================================' -ForegroundColor Green
Write-Host ' ElecSarthi web builder - setup of this PC' -ForegroundColor Green
Write-Host '=============================================' -ForegroundColor Green
Say 'Needs the internet only while this setup runs. The builder and the app stay offline.'
if ($CheckOnly) { Say 'CHECK ONLY: nothing will be installed or changed.' 'Yellow' }

Title '1. Looking for the tools'
$t = Get-BuilderTools -Refresh
function Show-Tools($t) {
    Say ("  Git      : " + $(if ($t.Git.Ok) { $t.Git.Exe } else { 'missing (needed only to install Flutter)' }))
    Say ("  Python 3 : " + $(if ($t.Python.Ok) { "$($t.Python.Exe) ($($t.Python.Version))" } else { 'missing - ' + $t.Python.Problem }))
    Say ("  Java 17  : " + $(if ($t.Java.Ok) { "$($t.Java.Home) (Java $($t.Java.Major))" } else { 'missing - ' + $t.Java.Problem }))
    Say ("  Flutter  : " + $(if ($t.Flutter.Ok) { "$($t.Flutter.Root) $($t.Flutter.Version)" } else { 'missing - ' + $t.Flutter.Problem }))
    Say ("  Android  : " + $(if ($t.Sdk.Ok) { $t.Sdk.Path } else { 'missing - ' + $t.Sdk.Problem }))
}
Show-Tools $t

if (-not $SkipTools -and -not $CheckOnly) {
    # ---------------------------------------------------------------- Git
    if (-not $t.Git.Ok) {
        Title 'Git is missing'
        Say '  Git downloads Flutter. It is only needed by this setup (and by Flutter itself).'
        if (Ask-YesNo '  Install Git now with winget?') {
            if (-not (Install-Winget 'Git.Git' 'Git')) {
                Show-Manual 'Git' 'https://git-scm.com/download/win' @('Run the installer, keep the default options.')
            }
            $t = Get-BuilderTools -Refresh
        } elseif (-not (Has-Winget)) {
            Show-Manual 'Git' 'https://git-scm.com/download/win' @('Run the installer, keep the default options.')
        }
    }
    # ---------------------------------------------------------------- Python
    if (-not $t.Python.Ok) {
        Title 'Python 3 is missing'
        Say '  Python runs the builder page and the encryption tools.'
        if (-not (Ask-YesNo '  Install Python 3.12 now with winget?') -or -not (Install-Winget 'Python.Python.3.12' 'Python 3.12')) {
            if ($t.Python.Problem -notmatch 'MSYS') { }
            Show-Manual 'Python 3' 'https://www.python.org/downloads/windows/' @(
                'Run the installer and tick "Add python.exe to PATH" (and keep "py launcher").')
        }
        $t = Get-BuilderTools -Refresh
    }
    # ---------------------------------------------------------------- Java
    if (-not $t.Java.Ok) {
        Title 'Java 17 is missing'
        Say '  Android builds need a JDK (Java 17). Android Studio brings one too; any of them is found.'
        if (-not (Ask-YesNo '  Install Java 17 (Eclipse Temurin) now with winget?') -or -not (Install-Winget 'EclipseAdoptium.Temurin.17.JDK' 'Java 17')) {
            Show-Manual 'Java 17' 'https://adoptium.net/temurin/releases/?version=17' @(
                'Choose Windows x64, JDK 17, .msi.',
                'In the installer enable "Set JAVA_HOME variable" (not required: the builder finds it anyway).')
        }
        $t = Get-BuilderTools -Refresh
    }
    # ---------------------------------------------------------------- Flutter
    if (-not $t.Flutter.Ok) {
        Title 'Flutter is missing'
        Say '  Flutter builds the Android app.'
        if (-not $t.Git.Ok) {
            Say '  Git is needed first to download Flutter.' 'Yellow'
            Show-Manual 'Flutter' 'https://docs.flutter.dev/get-started/install/windows/mobile' @(
                "Download the Flutter SDK zip, unzip it so that $FlutterTarget\bin\flutter.bat exists.",
                'Do not put it inside "Program Files" or a folder with spaces.')
        } elseif (Test-Path -LiteralPath $FlutterTarget) {
            Say "  $FlutterTarget already exists but does not work. Rename or delete that folder, then run this setup again." 'Yellow'
        } elseif (Ask-YesNo "  Download Flutter (stable) into $FlutterTarget now? (about 1.5 GB, several minutes)") {
            $code = Run-Program $t.Git.Exe @('clone', 'https://github.com/flutter/flutter.git', '-b', 'stable', $FlutterTarget) "git clone flutter (stable) -> $FlutterTarget"
            if ($code -ne 0) {
                Show-Manual 'Flutter' 'https://docs.flutter.dev/get-started/install/windows/mobile' @(
                    "Download the Flutter SDK zip, unzip it so that $FlutterTarget\bin\flutter.bat exists.")
            }
        } else {
            Show-Manual 'Flutter' 'https://docs.flutter.dev/get-started/install/windows/mobile' @(
                "Download the Flutter SDK zip, unzip it so that $FlutterTarget\bin\flutter.bat exists.")
        }
        $t = Get-BuilderTools -Refresh
    }
    if ($t.Flutter.Ok) {
        Set-BuilderEnvironment $t
        Title 'Downloading the Flutter parts for Android (flutter precache)'
        [void](Run-Program $t.Flutter.Bat @('precache', '--android') 'flutter precache --android')
    }
    # ---------------------------------------------------------------- Android SDK
    if (-not $t.Sdk.Ok -and $t.Flutter.Ok -and $t.Java.Ok) {
        Title 'The Android SDK is missing or incomplete'
        Say '  The Android SDK holds the build-tools and platform the app is compiled with.'
        $sdk = $t.Sdk.Path
        if (-not $sdk) { $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
        $req = Get-FlutterAndroidRequirements $t.Flutter.Root
        $packages = @('platform-tools', ("build-tools;{0}.0.0" -f $req.CompileSdk), ("platforms;android-{0}" -f $req.CompileSdk))
        if ($req.Ndk) { $packages += ("ndk;" + $req.Ndk) }
        Say ("  Will install into $sdk : " + ($packages -join ', '))
        if (Ask-YesNo '  Install the Android SDK parts now? (about 2 GB)') {
            $mgr = $t.Sdk.Sdkmanager
            if (-not $mgr) {
                $zip = Join-Path $env:TEMP 'elecsarthi_cmdline_tools.zip'
                $tmp = Join-Path $env:TEMP 'elecsarthi_cmdline_tools'
                try {
                    Say '   > downloading the Android command-line tools' 'DarkGray'
                    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                    Invoke-WebRequest -Uri $CmdlineToolsUrl -OutFile $zip -UseBasicParsing
                    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
                    Expand-Archive -Path $zip -DestinationPath $tmp -Force
                    $dest = Join-Path $sdk 'cmdline-tools\latest'
                    New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
                    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
                    Move-Item (Join-Path $tmp 'cmdline-tools') $dest
                    $mgr = Join-Path $dest 'bin\sdkmanager.bat'
                } catch {
                    Say ("   Download failed: " + $_.Exception.Message) 'Red'
                    Show-Manual 'the Android command-line tools' 'https://developer.android.com/studio#command-line-tools-only' @(
                        "Download 'Command line tools only' for Windows and unzip it.",
                        "Move the unzipped 'cmdline-tools' folder to $sdk\cmdline-tools\latest (so that ...\latest\bin\sdkmanager.bat exists).")
                }
            }
            if ($mgr -and (Test-Path -LiteralPath $mgr)) {
                $args2 = @("--sdk_root=$sdk") + $packages
                [void](Run-Program $mgr $args2 'sdkmanager (platform-tools, build-tools, platform, NDK)')
            }
        } else {
            Show-Manual 'the Android SDK' 'https://developer.android.com/studio' @(
                'Easiest: install Android Studio and open it once (it downloads the SDK).',
                'Or install the command-line tools and run:  sdkmanager "platform-tools" "build-tools;36.0.0" "platforms;android-36"')
        }
        $t = Get-BuilderTools -Refresh
    }
    if ($t.Sdk.Ok -and $t.Flutter.Ok) {
        Set-BuilderEnvironment $t
        Title 'Telling Flutter where the Android SDK is and accepting the Android licences'
        [void](Run-Program $t.Flutter.Bat @('config', '--android-sdk', $t.Sdk.Path) 'flutter config --android-sdk')
        $saved = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            Say '   > flutter doctor --android-licenses (answering y to every licence)' 'DarkGray'
            (1..60 | ForEach-Object { 'y' }) | & $t.Flutter.Bat doctor --android-licenses 2>&1 |
                Select-Object -Last 6 | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor DarkGray }
        } finally { $ErrorActionPreference = $saved }
    }
}

# ------------------------------------------------------------------ Python packages
$t = Get-BuilderTools -Refresh
Title '2. Python packages'
$pkgOk = $false
if ($t.Python.Ok) {
    $check = { return ((Invoke-Quiet $t.Python.Exe @('-c', 'import flask, PIL, openpyxl, sqlcipher3') 60).Code -eq 0) }
    $pkgOk = & $check
    if ($pkgOk) { Say '  flask, pillow, openpyxl, sqlcipher3-wheels: already installed.' 'Green' }
    elseif ($SkipPackages -or $CheckOnly) { Say '  Missing: flask pillow openpyxl sqlcipher3-wheels' 'Yellow' }
    else {
        [void](Run-Program $t.Python.Exe @('-m', 'pip', 'install', 'flask', 'pillow', 'openpyxl', 'sqlcipher3-wheels') 'pip install flask pillow openpyxl sqlcipher3-wheels')
        $pkgOk = & $check
    }
} else { Say '  Skipped: Python is missing.' 'Yellow' }

# ------------------------------------------------------------------ flutter pub get
Title '3. Project packages (flutter pub get)'
$pubOk = $false
if ($t.Flutter.Ok) {
    Set-BuilderEnvironment $t
    if ($SkipPackages -or $CheckOnly) {
        $pubOk = (Test-Path (Join-Path $Root '.dart_tool\package_config.json'))
        Say ($(if ($pubOk) { '  Already done.' } else { '  Not done yet.' })) 'Gray'
    } else {
        $pubOk = ((Run-Program $t.Flutter.Bat @('pub', 'get') 'flutter pub get') -eq 0)
    }
} else { Say '  Skipped: Flutter is missing.' 'Yellow' }

# ------------------------------------------------------------------ keystore
Title '4. Signing key (keystore)'
function Read-Secret([string]$prompt) {
    $s = Read-Host $prompt -AsSecureString
    if ($null -eq $s) { return '' }
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringAuto($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

$noKeyMessage = @(
    'This PC has no signing key.',
    'Get the official ElecSarthi keystore from the owner.',
    'Do NOT create a new one, or customers'' apps can''t be updated.'
)

function Show-NoKey {
    Write-Host ''
    foreach ($l in $noKeyMessage) { Write-Host ('  ' + $l) -ForegroundColor Red }
    Write-Host '  Then run setup_builder.bat again.' -ForegroundColor Red
}

$ks = Test-Keystore
$keyOk = $ks.Ok
if ($ks.Ok) {
    Say ("  Already set up: " + $ks.Path) 'Green'
} elseif ($CheckOnly) {
    Say ("  Not set up: " + $ks.Problem) 'Yellow'
    Show-NoKey
} else {
    Say ("  " + $ks.Problem)
    Say '  Copy the official ElecSarthi keystore file (.jks or .keystore) from the owner to this PC first.'
    $path = Read-Host '  Full path of the keystore file (just press Enter if you do not have one)'
    if ($null -ne $path) { $path = $path.Trim().Trim('"') }
    if (-not $path) {
        Show-NoKey
    } elseif (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Write-Host ("  That file does not exist: $path") -ForegroundColor Red
        Show-NoKey
    } else {
        $storePw = Read-Secret '  Keystore password (typing is hidden)'
        $keyPw = Read-Secret '  Key password (hidden; just press Enter if it is the same)'
        if (-not $keyPw) { $keyPw = $storePw }
        $alias = Read-Host '  Key alias (press Enter for "elecsarthi")'
        if (-not $alias) { $alias = 'elecsarthi' }
        # check the password and alias with Java's keytool before anything is written
        $keytool = $null
        if ($t.Java.Ok) { $keytool = Join-Path $t.Java.Home 'bin\keytool.exe' }
        $valid = $true
        if ($keytool -and (Test-Path $keytool)) {
            $r = Invoke-Quiet $keytool @('-list', '-keystore', $path, '-storepass', $storePw, '-alias', $alias) 60
            if ($r.Code -ne 0) {
                $valid = $false
                $msg = ($r.Text -split "`n" | Select-Object -First 1)
                $msg = $msg -replace [regex]::Escape($storePw), '********'
                Write-Host ("  The keystore did not open with that password / alias: " + $msg) -ForegroundColor Red
            }
        } else { Say '  (Java was not found, so the password could not be checked now.)' 'Yellow' }
        if ($valid) {
            $keyDir = Join-Path $env:USERPROFILE 'ElecSarthiKeys'
            New-Item -ItemType Directory -Force $keyDir | Out-Null
            $dest = Join-Path $keyDir (Split-Path $path -Leaf)
            if ((Resolve-Path $path).Path -ne $dest) {
                if (Test-Path $dest) {
                    $same = (Get-FileHash $dest).Hash -eq (Get-FileHash $path).Hash
                    if (-not $same) { $dest = Join-Path $keyDir ((Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + (Split-Path $path -Leaf)) }
                }
                if (-not (Test-Path $dest)) { Copy-Item -LiteralPath $path -Destination $dest }
            }
            function Esc([string]$v) { return ($v -replace '\\', '\\') }
            $lines = @(
                '# Written by setup_builder.bat. Never commit or share this file.',
                ('storePassword=' + (Esc $storePw)),
                ('keyPassword=' + (Esc $keyPw)),
                ('keyAlias=' + $alias),
                ('storeFile=' + ($dest -replace '\\', '/'))
            )
            [IO.File]::WriteAllLines((Join-Path $Root 'android\key.properties'), $lines, (New-Object System.Text.UTF8Encoding $false))
            Say ("  Keystore copied to $dest and android\key.properties written.") 'Green'
            $ks = Test-Keystore
            $keyOk = $ks.Ok
        } else { Show-NoKey }
    }
}

# ------------------------------------------------------------------ doctor + summary
if ($t.Flutter.Ok -and -not $CheckOnly -and -not $SkipPackages) {
    Title '5. flutter doctor'
    [void](Run-Program $t.Flutter.Bat @('doctor') 'flutter doctor')
}

$t = Get-BuilderTools -Refresh
Add-Result 'Python 3' $t.Python.Ok $(if ($t.Python.Ok) { "$($t.Python.Exe) ($($t.Python.Version))" } else { $t.Python.Problem })
Add-Result 'Python packages' $pkgOk $(if ($pkgOk) { 'flask pillow openpyxl sqlcipher3' } else { 'run setup_builder.bat (needs internet)' })
Add-Result 'Java 17' $t.Java.Ok $(if ($t.Java.Ok) { "$($t.Java.Home) (Java $($t.Java.Major))" } else { $t.Java.Problem })
Add-Result 'Flutter' $t.Flutter.Ok $(if ($t.Flutter.Ok) { "$($t.Flutter.Root)" } else { $t.Flutter.Problem })
Add-Result 'Android SDK' $t.Sdk.Ok $(if ($t.Sdk.Ok) { $t.Sdk.Path } else { $t.Sdk.Problem })
Add-Result 'Project packages' $pubOk $(if ($pubOk) { 'flutter pub get done' } else { 'flutter pub get not done' })
Add-Result 'Signing keystore' $keyOk $(if ($keyOk) { $t.Keystore.Path } else { 'missing - get the official keystore from the owner' })

Write-Host ''
Write-Host '================ SUMMARY ================' -ForegroundColor Cyan
foreach ($r in $script:Summary) {
    $mark = if ($r.Ok) { '[ OK ]' } else { '[ !! ]' }
    $color = if ($r.Ok) { 'Green' } else { 'Red' }
    Write-Host ("{0} {1,-17} {2}" -f $mark, $r.Name, $r.Detail) -ForegroundColor $color
}
$allOk = -not ($script:Summary | Where-Object { -not $_.Ok })
Write-Host ''
if ($allOk) {
    Write-Host 'All ready. Double-click start_builder.bat to open the builder.' -ForegroundColor Green
    exit 0
}
Write-Host 'Something is still missing (red lines above). Fix it, then run setup_builder.bat again.' -ForegroundColor Red
exit 1
