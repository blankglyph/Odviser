param([switch]$Release, [switch]$Debug, [switch]$Test, [switch]$Verbose)
$ErrorActionPreference = 'Stop'
if ($Release -and $Debug) { throw 'Choose either -Release or -Debug' }
$odinVersion = & odin version
if ($LASTEXITCODE -ne 0) { throw 'Could not determine the Odin version' }
Write-Host "Using $odinVersion"
if ($odinVersion -match ' version dev-2026-10(?:[:-]|$)') {
    Write-Warning 'Odin dev-2026-10 is the minimum supported version. Support for it will be removed in a future Odviser release.'
}
Push-Location $PSScriptRoot
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
try {
    Write-Host 'Preparing build files and SDL libraries...'
    $buildTemp = New-Item -ItemType Directory -Path build/temp -Force
    $env:TEMP = $buildTemp.FullName
    $env:TMP = $buildTemp.FullName
    $sdl = Join-Path ((& odin root).Trim()) 'vendor/sdl3'
    foreach ($relative in 'SDL3.dll','ttf/SDL3_ttf.dll') {
        $library = Get-Item -LiteralPath (Join-Path $sdl $relative)
        $destination = Join-Path build $library.Name
        if (!(Test-Path -LiteralPath $destination) -or (Get-FileHash -LiteralPath $destination).Hash -ne (Get-FileHash -LiteralPath $library.FullName).Hash) {
            Copy-Item -LiteralPath $library.FullName -Destination $destination
        }
    }
    $notices = New-Item -ItemType Directory -Path build/licenses -Force
    Copy-Item -LiteralPath (Join-Path $sdl 'LICENSE.txt') -Destination (Join-Path $notices 'SDL3.txt')
    Get-ChildItem -LiteralPath (Join-Path $sdl 'ttf') -Filter 'LICENSE*.txt' | Copy-Item -Destination $notices
    Copy-Item -LiteralPath src/desktop/fonts/OFL.txt -Destination (Join-Path $notices 'NotoSans.txt')
    # The executable users launch must be optimized, including a plain build.
    # Keep unoptimized troubleshooting builds separate from that executable.
    $taskFlags = @('-o:speed')
    $taskOutput = 'build/Odviser.exe'
    $taskMode = 'optimized'
    if ($Debug) {
        $taskFlags = @('-debug')
        $taskOutput = 'build/Odviser-debug.exe'
        $taskMode = 'debug'
    }
    if ($Verbose) {
        $taskFlags += '-show-debug-messages'
    }
    # Odin places its compiled .res beside the .rc file.
    $iconResource = Join-Path $buildTemp.FullName 'Odviser.rc'
    Set-Content -LiteralPath $iconResource -Encoding ascii -Value '101 ICON "src/desktop/icons/Odviser.ico"'
    Write-Host "Compiling and linking $taskOutput ($taskMode)..."
    & odin build src/app "-out:$taskOutput" "-resource:$iconResource" "-define:ODVISER_HOME=$PSScriptRoot" @taskFlags
    if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
    Write-Host "Built $taskOutput"
    if ($Test) {
        Write-Host 'Running acceptance tests...'
        & odin test tests '-out:build/acceptance.exe'
        if ($LASTEXITCODE -ne 0) { throw 'Acceptance tests failed' }
        Write-Host 'Running app tests...'
        & odin test src/app '-out:build/app-tests.exe'
        if ($LASTEXITCODE -ne 0) { throw 'App tests failed' }
        foreach ($package in 'ui','desktop') {
            Write-Host "Running $package tests..."
            & odin test "src/$package" "-out:build/$package-tests.exe"
            if ($LASTEXITCODE -ne 0) { throw "$package tests failed" }
        }
        Write-Host 'All test suites passed.'
    }
} finally {
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
    Pop-Location
}
