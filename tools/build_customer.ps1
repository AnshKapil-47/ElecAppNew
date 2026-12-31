<#
.SYNOPSIS
  Builds the encrypted, branded APK for ONE customer.

.DESCRIPTION
  customers\<CODE>\customer_input.json + data.db  ->  releases\<CODE>\ElecSarthi_<CODE>_v<N>.apk

  Steps (any failure stops the build and leaves nothing behind in assets\bundled\):
   1  check customer_input.json and that data.db is valid SQLite (voters, app_config, app_meta, dataset_id)
   2  refuse weak passwords (min 10 chars, letters + numbers); generate a strong one if none is given
   3  random salt, derive the key exactly like the app, encrypt data.db with SQLCipher 4
   4  VERIFY the encrypted copy (opens with the key, same rows, wrong key fails, no SQLite header)
   5  clear assets\bundled\ and copy in ONLY: dataset.enc, customer.json (no password), the logo
   6  raise the build number and build: flutter build apk --release --split-per-abi
        --obfuscate --split-debug-info=build\symbols\<CODE>   (existing release keystore)
   7  open every APK as a zip: the data is encrypted, no password / key / plain database anywhere
   8  copy the arm64-v8a APK and the 32-bit APK (_32bit.apk, old phones) to releases\<CODE>\
   9  clear assets\bundled\, android\customer.properties and the customer launcher icons again
  10  print a summary

  The tools (Flutter, Android SDK, Java 17, Python) are found by tools\find_tools.ps1 (no PATH needed;
  what it finds is saved in builder_config.json). On a new PC run setup_builder.bat first.

.PARAMETER Customer
  The customer code = the folder name under customers\.

.PARAMETER GeneratePassword
  Ignore any password in customer_input.json / credentials.txt and generate a new strong one.

.PARAMETER HidePassword
  Do not print the password in the summary (used by the web builder, which shows it itself).
  The password is still saved in credentials.txt.

.PARAMETER Clean
  Only clear assets\bundled\ and restore the default launcher icons (use after a crashed build).

.EXAMPLE
  .\tools\build_customer.ps1 -Customer RAMKUMAR
#>
[CmdletBinding()]
param(
    [string]$Customer,
    [switch]$GeneratePassword,
    [switch]$Clean,
    [switch]$HidePassword
)

$ErrorActionPreference = 'Stop'
# Any error ends as ONE plain line (the web builder shows it); no PowerShell stack trace.
trap { Write-Host ("ERROR: " + $_.Exception.Message) -ForegroundColor Red; exit 1 }
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
$env:PYTHONUTF8 = '1'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Tool = Join-Path $Root 'tools\customer_build.py'
. (Join-Path $PSScriptRoot 'find_tools.ps1')

function Stop-Setup([string]$what, [string]$fix) {
    # A short message in plain words (the web builder shows it as it is).
    throw "$what $fix"
}

function Invoke-Tool {
    # Runs tools\customer_build.py; stdout (JSON) is returned, errors stop the build.
    param([string[]]$ToolArgs)
    # PowerShell 5.1 turns any stderr text into a fatal error; the exit code is what counts.
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = & $script:PyExe $Tool @ToolArgs 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $saved }
    $stdout = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    foreach ($e in @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })) {
        Write-Host $e.ToString() -ForegroundColor Red
    }
    if ($code -ne 0) { throw "customer_build.py $($ToolArgs[0]) failed" }
    return $stdout
}

function Write-Step($n, $text) { Write-Host ("[{0}] {1}" -f $n, $text) -ForegroundColor Cyan }


# ---- prerequisites: find the tools (no PATH needed), then check them --------
$tools = Get-BuilderTools
if (-not $tools.Python.Ok) { Stop-Setup "Python 3 is missing ($($tools.Python.Problem))." 'Run setup_builder.bat to install it.' }
$script:PyExe = $tools.Python.Exe
if ($Clean) {
    # clearing needs only Python
} else {
    if (-not $tools.Flutter.Ok) { Stop-Setup "Flutter is missing ($($tools.Flutter.Problem))." 'Run setup_builder.bat to install it.' }
    if (-not $tools.Java.Ok) { Stop-Setup "Java 17 is missing ($($tools.Java.Problem))." 'Run setup_builder.bat to install it.' }
    if (-not $tools.Sdk.Ok) { Stop-Setup "The Android SDK is not ready ($($tools.Sdk.Problem))." 'Run setup_builder.bat to install it.' }
    if (-not $tools.Keystore.Ok) {
        Stop-Setup "The signing key is not set up ($($tools.Keystore.Problem))." 'Run setup_builder.bat, and get the official ElecSarthi keystore from the owner. Do NOT create a new one. An APK signed with the debug key must never go to a customer.'
    }
    if ((Invoke-Quiet $script:PyExe @('-c', 'import sqlcipher3, PIL') 60).Code -ne 0) {
        Stop-Setup 'Some Python packages are missing (sqlcipher3, pillow).' 'Run setup_builder.bat to install them.'
    }
    Set-BuilderEnvironment $tools          # JAVA_HOME / ANDROID_HOME / PATH for this build only
    $env:ELECSARTHI_CUSTOMER_BUILD = '1'   # gradle refuses the debug key for customer builds
}
if ($Clean) {
    Invoke-Tool @('clear') | Out-Null
    Write-Host 'assets\bundled\ cleared, default launcher icons restored.' -ForegroundColor Green
    return
}
if (-not $Customer) { throw 'Give a customer code:  .\tools\build_customer.ps1 -Customer <CODE>' }
$CustomerDir = Join-Path $Root "customers\$Customer"
if (-not (Test-Path $CustomerDir)) { throw "Customer folder not found: $CustomerDir" }

$prepared = $null
$ok = $false
try {
    # ---- 1-5: validate, encrypt, verify, branding, fill assets\bundled ------
    Write-Step '1-5' "Checking inputs, encrypting and verifying data for $Customer ..."
    $toolArgs = @('prepare', '--customer', $Customer)
    if ($GeneratePassword) { $toolArgs += '--generate-password' }
    $prepared = (Invoke-Tool $toolArgs) | ConvertFrom-Json
    foreach ($c in $prepared.checks) { Write-Host "    ok  $c" -ForegroundColor DarkGreen }
    if ($prepared.language_warning) { Write-Host "    WARNING: $($prepared.language_warning)" -ForegroundColor Yellow }

    # ---- 6: build -------------------------------------------------------------
    $build = [int]$prepared.build_number
    $vcode = [int]$prepared.version_code
    Write-Step 6 "Building release APKs (v$build, obfuscated) ..."
    $symbols = "build\symbols\$Customer"
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # flutter prints harmless warnings on stderr
    try {
        & $tools.Flutter.Bat build apk --release --split-per-abi --obfuscate "--split-debug-info=$symbols" `
            "--build-name=1.0.$build" "--build-number=$vcode" 2>&1 |
            Where-Object { "$_" -notmatch 'Kotlin Gradle Plugin|Future versions of Flutter|Built-in Kotlin|migrate-to-built-in|issue against a plugin|If no such version|unobfuscated DWARF|use --strip|\[options\]|^\d+ warnings?$|RemoteException|^\s*$' } |
            ForEach-Object { Write-Host "$_" }
        $flutterCode = $LASTEXITCODE
    } finally { $ErrorActionPreference = $saved }
    if ($flutterCode -ne 0) { throw 'flutter build failed' }

    # ---- 7: verify every APK as a zip ----------------------------------------
    Write-Step 7 'Opening the APKs as zip files and checking for leaks ...'
    $outDir = Join-Path $Root 'build\app\outputs\flutter-apk'
    $apks = Get-ChildItem $outDir -Filter 'app-*-release.apk'
    if ($apks.Count -eq 0) { throw "No APKs found in $outDir" }
    $logoName = [string]$prepared.photo2_file
    $photo1Name = [string]$prepared.photo1_file
    $slipFiles = (@($prepared.slip_files) -join ',')
    foreach ($apk in $apks) {
        # an empty value would be dropped by PowerShell and break the option, so add only real ones
        $verifyArgs = @('verify-apk', '--customer', $Customer, '--apk', $apk.FullName,
                '--mobile', $prepared.mobile, '--salt-hex', $prepared.salt, '--expires-at', $prepared.expires_at,
                '--sha256', $prepared.encrypted_sha256, '--rows', "$($prepared.voters)")
        if ($logoName) { $verifyArgs += @('--logo', $logoName) }
        if ($photo1Name) { $verifyArgs += @('--photo1', $photo1Name) }
        if ($slipFiles) { $verifyArgs += @('--slip-files', $slipFiles) }
        $res = (Invoke-Tool $verifyArgs) | ConvertFrom-Json
        Write-Host "    $($apk.Name)" -ForegroundColor Gray
        foreach ($c in $res.checks) { Write-Host "      ok  $c" -ForegroundColor DarkGreen }
    }

    # ---- 8: copy the arm64 APK ------------------------------------------------
    Write-Step 8 'Copying the 64-bit and 32-bit APKs to releases\ ...'
    $arm = Join-Path $outDir 'app-arm64-v8a-release.apk'
    if (-not (Test-Path $arm)) { throw 'app-arm64-v8a-release.apk was not produced' }
    $relDir = Join-Path $Root "releases\$Customer"
    New-Item -ItemType Directory -Force $relDir | Out-Null
    $final = Join-Path $relDir ("ElecSarthi_{0}_v{1}.apk" -f $Customer, $build)
    Copy-Item $arm $final -Force

    # the 32-bit build for old phones: same app, same data, same login
    $arm32 = Join-Path $outDir 'app-armeabi-v7a-release.apk'
    if (-not (Test-Path $arm32)) { throw 'app-armeabi-v7a-release.apk was not produced' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function Get-NativeLibs([string]$apkPath, [string]$abi) {
        $z = [IO.Compression.ZipFile]::OpenRead($apkPath)
        try { return @($z.Entries | Where-Object { $_.FullName -like "lib/$abi/*" } | ForEach-Object { $_.Name } | Sort-Object) }
        finally { $z.Dispose() }
    }
    $libs64 = Get-NativeLibs $arm 'arm64-v8a'
    $libs32 = Get-NativeLibs $arm32 'armeabi-v7a'
    $missing = @($libs64 | Where-Object { $libs32 -notcontains $_ })
    if ($missing.Count -gt 0) { throw ("the 32-bit APK is missing native libraries: " + ($missing -join ', ')) }
    Write-Host ("    32-bit APK has all {0} native libraries of the 64-bit one ({1})" -f $libs32.Count, ($libs32 -join ', ')) -ForegroundColor DarkGreen
    $final32 = Join-Path $relDir ("ElecSarthi_{0}_v{1}_32bit.apk" -f $Customer, $build)
    Copy-Item $arm32 $final32 -Force
    $ok = $true
}
finally {
    # ---- 9: never leave a customer's data behind ------------------------------
    Write-Step 9 'Clearing assets\bundled\, customer settings and launcher icons ...'
    try { Invoke-Tool @('clear') | Out-Null } catch { Write-Warning "Cleanup failed: $_ . Run:  .\tools\build_customer.ps1 -Clean" }
}

# ---- 10: summary --------------------------------------------------------------
if ($ok) {
    $size = '{0:N1} MB' -f ((Get-Item $final).Length / 1MB)
    # Machine-readable result for the web builder (never contains the password).
    $result = [ordered]@{
        customer_code = $prepared.customer_code; display_name = $prepared.display_name
        app_label = $prepared.app_label; mobile = $prepared.mobile
        dataset_id = $prepared.dataset_id; dataset_name = $prepared.dataset_name
        dataset_version = $prepared.dataset_version; voters = $prepared.voters
        language = $prepared.language; language_name = $prepared.language_name
        language_warning = [string]$prepared.language_warning
        theme_color = $prepared.theme_color; build_number = $prepared.build_number; version_code = $prepared.version_code
        valid_until = $prepared.valid_until; valid_till = $prepared.valid_till
        expires_at = $prepared.expires_at; built_at = $prepared.built_at
        password_generated = [bool]$prepared.password_generated
        photo1 = [string]$prepared.photo1_file; photo1_fit = [string]$prepared.photo1_fit
        photo2 = [string]$prepared.photo2_file
        slip_texts = $prepared.slip_texts
        slip_leader_photo = [bool]$prepared.slip_leader; slip_symbol = [bool]$prepared.slip_symbol
        apk_path = $final; apk_name = (Split-Path $final -Leaf)
        apk_bytes = (Get-Item $final).Length
        apk32_path = $final32; apk32_name = (Split-Path $final32 -Leaf)
        apk32_bytes = (Get-Item $final32).Length
    }
    [IO.File]::WriteAllText((Join-Path $relDir 'last_build.json'),
        ($result | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
    Write-Host ''
    Write-Host '=============== BUILD SUMMARY ===============' -ForegroundColor Green
    Write-Host ("Customer code : {0}" -f $prepared.customer_code)
    Write-Host ("Display name  : {0}" -f $prepared.display_name)
    Write-Host ("App label     : {0}" -f $prepared.app_label)
    Write-Host ("Mobile        : {0}" -f $prepared.mobile)
    Write-Host ("Dataset       : {0}  v{1}" -f $prepared.dataset_id, $prepared.dataset_version)
    Write-Host ("Dataset name  : {0}" -f $prepared.dataset_name)
    Write-Host ("Voters        : {0:N0}" -f $prepared.voters)
    Write-Host ("Valid till    : {0}  (23:59:59 IST)" -f $prepared.valid_till)
    Write-Host ("App language  : {0}" -f $prepared.language_name)
    if ($prepared.language_warning) { Write-Host ("  WARNING     : {0}" -f $prepared.language_warning) -ForegroundColor Yellow }
    Write-Host ("Theme colour  : {0}" -f $prepared.theme_color)
    if ($prepared.logo) {
        Write-Host ("Logo          : {0}  ({1}x{2}, {3:N0} KB, was {4:N0} KB)" -f $prepared.logo.file,
            $prepared.logo.final_size[0], $prepared.logo.final_size[1],
            ($prepared.logo.final_bytes / 1KB), ($prepared.logo.original_bytes / 1KB))
    } else { Write-Host 'Photo 2 (login): none (initial letter shown)' }
    if ($prepared.photo1) {
        Write-Host ("Photo 1 splash: {0}  ({1}x{2}, {3:N0} KB, was {4:N0} KB), {5}" -f $prepared.photo1.file,
            $prepared.photo1.final_size[0], $prepared.photo1.final_size[1],
            ($prepared.photo1.final_bytes / 1KB), ($prepared.photo1.original_bytes / 1KB), $prepared.photo1_fit)
    } else { Write-Host 'Photo 1 splash: none (no splash screen)' }
    $st = $prepared.slip_texts
    if ($st -and @($st.PSObject.Properties).Count -gt 0) {
        Write-Host ("Slip design   : party '{0}', election '{1}', title '{2}', footer '{3}'" -f $st.slip_party, $st.slip_election, $st.slip_title, $st.slip_footer)
        Write-Host ("                leader '{0}', voting text '{1}'" -f $st.slip_leader_name, ($st.slip_vote_time -replace "`n", ' / '))
    } else { Write-Host 'Slip design   : none (old style: dataset header/footer, no images)' }
    if ($prepared.slip_leader) {
        Write-Host ("Slip leader   : {0}  ({1}x{2}, {3:N0} KB)" -f $prepared.slip_leader.file,
            $prepared.slip_leader.final_size[0], $prepared.slip_leader.final_size[1], ($prepared.slip_leader.final_bytes / 1KB))
    }
    if ($prepared.slip_symbol) {
        Write-Host ("Slip symbol   : {0}  ({1}x{2}, {3:N0} KB)" -f $prepared.slip_symbol.file,
            $prepared.slip_symbol.final_size[0], $prepared.slip_symbol.final_size[1], ($prepared.slip_symbol.final_bytes / 1KB))
    }
    Write-Host ("Launcher icon : {0}" -f $prepared.icon)
    Write-Host ("Version       : v{0}  (app version 1.0.{0}, Android code {1})" -f $prepared.build_number, $prepared.version_code)
    Write-Host ("APK           : {0}" -f $final)
    Write-Host ("APK size      : {0}" -f $size)
    Write-Host ("APK 32-bit    : {0}" -f $final32)
    Write-Host ("APK 32 size   : {0:N1} MB  (only for old phones that say 'App not installed')" -f ((Get-Item $final32).Length / 1MB))
    # The login is read from credentials.txt (written by the build) and shown here, once.
    $pw = ''
    foreach ($line in Get-Content (Join-Path $CustomerDir 'credentials.txt') -Encoding UTF8) {
        if ($line -match '^Password\s*:\s*(.+)$') { $pw = $Matches[1].Trim() }
    }
    Write-Host ''
    if ($HidePassword) {
        Write-Host ("  Mobile   : {0}" -f $prepared.mobile) -ForegroundColor Yellow
        Write-Host '  Password : (hidden; saved in credentials.txt)' -ForegroundColor Yellow
    } else {
        if ($prepared.password_generated) {
            Write-Host '  NEW GENERATED PASSWORD (also saved in credentials.txt):' -ForegroundColor Yellow
        } else {
            Write-Host '  LOGIN (unchanged since the last build):' -ForegroundColor Yellow
        }
        Write-Host ("  Mobile   : {0}" -f $prepared.mobile) -ForegroundColor Yellow
        Write-Host ("  Password : {0}" -f $pw) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host ("Credentials   : customers\{0}\credentials.txt (git-ignored, give to the agent)" -f $Customer)
    Write-Host '=============================================' -ForegroundColor Green
} else {
    Write-Host 'BUILD FAILED. Nothing was left in assets\bundled\.' -ForegroundColor Red
    exit 1
}
