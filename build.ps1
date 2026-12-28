param([switch]$Release, [switch]$Debug, [switch]$Test, [switch]$Verbose, [switch]$Package, [switch]$BasicMarkdown)
$ErrorActionPreference = 'Stop'
if ($Release -and $Debug) { throw 'Choose either -Release or -Debug' }
if ($Package -and $Debug) { throw 'Use -Package without -Debug to build the optimized distribution' }
$odinVersion = & odin version
if ($LASTEXITCODE -ne 0) { throw 'Could not determine the Odin version' }
Write-Host "Using $odinVersion"
if ($odinVersion -match ' version dev-2026-10(?:[:-]|$)') {
    Write-Warning 'Odin dev-2026-10 is the minimum supported version. Support for it will be removed in a future Odviser release.'
}
Push-Location $PSScriptRoot
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
$packageWork = $null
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
    $ttfNotices = @(Get-ChildItem -LiteralPath (Join-Path $sdl 'ttf') -Filter 'LICENSE*.txt' -File)
    $ttfNotices | Copy-Item -Destination $notices
    Copy-Item -LiteralPath src/desktop/fonts/OFL.txt -Destination (Join-Path $notices 'NotoSans.txt')
    # The executable users launch must be optimized, including a plain build.
    # Keep unoptimized troubleshooting builds separate from that executable.
    $taskFlags = @('-o:speed')
    $diagramFlags = @()
    if (!$BasicMarkdown -and (Get-Command cargo -ErrorAction SilentlyContinue)) {
        Write-Host 'Building the offline Mermaid renderer...'
        & cargo build --locked --manifest-path tools/mermaid/Cargo.toml --target-dir build/mermaid --release
        if ($LASTEXITCODE -ne 0) { throw 'Mermaid renderer build failed' }
        Copy-Item -LiteralPath tools/mermaid/NOTICES.txt -Destination (Join-Path $notices 'Mermaid.txt')
        $diagramFlags = @('-define:ODVISER_MERMAID=true')
        $taskFlags += $diagramFlags
    } elseif ($Package -and !$BasicMarkdown) {
        throw 'Cargo is required for a Mermaid package. Use -BasicMarkdown for a basic package.'
    } elseif (!$BasicMarkdown) {
        Write-Warning 'Cargo unavailable. Building with basic Markdown diagrams only.'
    }
    $taskOutput = 'build/Odviser.exe'
    $taskMode = 'optimized'
    if ($Debug) {
        $taskFlags = @('-debug') + $diagramFlags
        $taskOutput = 'build/Odviser-debug.exe'
        $taskMode = 'debug'
    }
    if ($Verbose) {
        $taskFlags += '-show-debug-messages'
    }
    if ($Package) {
        $packageWork = New-Item -ItemType Directory -Path (Join-Path $buildTemp ('package-' + [guid]::NewGuid().ToString('N')))
        $packageFiles = New-Item -ItemType Directory -Path (Join-Path $packageWork 'files')
        $renderer = if ($BasicMarkdown) { 'basic' } else { 'mermaid' }
        $sourceDigest = & python tools/release/package_info.py --renderer $renderer
        if ($LASTEXITCODE -ne 0) { throw 'Could not fingerprint the package sources' }
        Set-Content -LiteralPath (Join-Path $packageFiles 'SOURCE.sha256') -Encoding ascii -Value $sourceDigest
        $taskOutput = Join-Path $packageFiles 'Odviser.exe'
        $taskFlags += @('-target:windows_amd64', '-define:ODVISER_PORTABLE=true')
        $taskMode = 'portable Windows x64'
    } else {
        $taskFlags += "-define:ODVISER_HOME=$PSScriptRoot"
    }
    # Odin places its compiled .res beside the .rc file.
    $iconResource = Join-Path $buildTemp.FullName 'Odviser.rc'
    Set-Content -LiteralPath $iconResource -Encoding ascii -Value '101 ICON "src/desktop/icons/Odviser.ico"'
    Write-Host "Compiling and linking $taskOutput ($taskMode)..."
    & odin build src/app "-out:$taskOutput" "-resource:$iconResource" @taskFlags
    if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
    Write-Host "Built $taskOutput"
    if ($Test) {
        $env:TEMP = $previousTemp
        $env:TMP = $previousTmp
        $testFlags = @()
        if ($env:GITHUB_ACTIONS -eq 'true') {
            $testFlags += '-define:ODIN_TEST_LOG_STATE_CHANGES=true'
        }
        Write-Host 'Running acceptance tests...'
        & odin test tests '-out:build/acceptance.exe' @testFlags
        if ($LASTEXITCODE -ne 0) { throw 'Acceptance tests failed' }
        Write-Host 'Running app tests...'
        & odin test src/app '-out:build/app-tests.exe' @diagramFlags @testFlags
        if ($LASTEXITCODE -ne 0) { throw 'App tests failed' }
        if ($diagramFlags.Count) {
            & cargo test --locked --manifest-path tools/mermaid/Cargo.toml --target-dir build/mermaid --release
            if ($LASTEXITCODE -ne 0) { throw 'Mermaid renderer tests failed' }
        }
        foreach ($testPackage in 'ui','desktop') {
            Write-Host "Running $testPackage tests..."
            & odin test "src/$testPackage" "-out:build/$testPackage-tests.exe" @testFlags
            if ($LASTEXITCODE -ne 0) { throw "$testPackage tests failed" }
        }
        Write-Host 'Checking static foreign contracts and running Memory semantic tests...'
        & odin check tests/fixtures/memory_semantic_foreign -no-entry-point
        if ($LASTEXITCODE -ne 0) { throw 'Foreign fixture check failed' }
        & odin test tools/memory_semantics '-out:build/memory-semantics.exe' @testFlags
        if ($LASTEXITCODE -ne 0) { throw 'Memory semantic tests failed' }
        Write-Host 'All test suites passed. Review any XFAIL lines for known Memory discrepancies.'
    }
    if ($Package) {
        Write-Host 'Assembling the Windows x64 ZIP...'
        Copy-Item -LiteralPath 'build/SDL3.dll','build/SDL3_ttf.dll','LICENSE' -Destination $packageFiles
        $packageLicenses = New-Item -ItemType Directory -Path (Join-Path $packageFiles 'licenses')
        $noticeNames = @('SDL3.txt', 'NotoSans.txt') + @($ttfNotices | Select-Object -ExpandProperty Name)
        if ($diagramFlags.Count) { $noticeNames += 'Mermaid.txt' }
        $noticePaths = $noticeNames | ForEach-Object { Join-Path $notices $_ }
        Copy-Item -LiteralPath $noticePaths -Destination $packageLicenses
        $demo = New-Item -ItemType Directory -Path (Join-Path $packageFiles 'examples/demo') -Force
        Copy-Item -LiteralPath 'examples/demo/helpers.odin','examples/demo/odviser_generated.odin' -Destination $demo
        Set-Content -LiteralPath (Join-Path $packageFiles 'README.txt') -Encoding ascii -Value @'
Odviser for Windows x64

Extract the ZIP to a writable folder and open Odviser.exe. The bundled demo
opens on first launch. Each project saves its data in its .odviser folder.
App preferences and Open Recent live in the OS user settings directory.

All projects open read-only while authoring is disabled.
'@
        Add-Content -LiteralPath (Join-Path $packageFiles 'README.txt') -Encoding ascii -Value "Markdown renderer is $renderer."
        $archiveName = 'Odviser-windows-x64.zip'
        $pendingArchive = Join-Path $packageWork $archiveName
        $members = Get-ChildItem -LiteralPath $packageFiles | Select-Object -ExpandProperty FullName
        Compress-Archive -LiteralPath $members -DestinationPath $pendingArchive
        if ($Test) {
            & python tools/release/verify_package.py $pendingArchive --renderer $renderer
            if ($LASTEXITCODE -ne 0) { throw 'Windows package verification failed' }
        }
        $archive = Join-Path $PSScriptRoot "build/$archiveName"
        Move-Item -LiteralPath $pendingArchive -Destination $archive -Force
        Write-Host "Packaged $archive"
    }
} finally {
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
    Pop-Location
    if ($packageWork) {
        $stage = Get-Item -LiteralPath $packageWork.FullName
        if ((Split-Path -LiteralPath $stage.FullName) -eq $buildTemp.FullName -and
            $stage.PSIsContainer -and -not ($stage.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Remove-Item -LiteralPath $stage.FullName -Recurse -Force
        }
    }
}
