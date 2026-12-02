[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$configPath = '.github/compat/package.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
$id = $config.InternalName
$version = $config.Version
$root = (Get-Location).Path
$changed = @(git diff --name-only $config.UpstreamBase --)
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect source changes.' }
foreach ($path in $changed) {
    if ($path -notin $config.ChangedOriginalFiles -and $path -notlike '.github/compat/*' -and $path -ne '.github/workflows/compatibility.yml' -and $path -ne 'COMPATIBILITY.md') {
        throw "Unexpected source change: $path"
    }
}
foreach ($path in $config.ConfigFiles) {
    git diff --exit-code $config.UpstreamBase -- $path | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Configuration or preserved behavior changed.' }
}
if ($config.ContainsKey('ECommonsCommit')) {
    $actual = (git -C ECommons rev-parse HEAD).Trim()
    if ($actual -cne $config.ECommonsCommit) { throw 'Unexpected ECommons revision.' }
    # Compatibility patch (2026-12-02): bind the original Lumina row type explicitly.
    $questPath = 'ECommons/ECommons/ExcelServices/Sheets/QuestDialogueText.cs'
    git -C ECommons diff --exit-code -- ECommons/ExcelServices/Sheets/QuestDialogueText.cs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Quest row source changed before its compatibility patch.' }
    $quest = [IO.File]::ReadAllText((Join-Path $root $questPath))
    if ($quest -notmatch 'using Lumina\.Excel;') { throw 'Expected Lumina Excel import.' }
    $quest = $quest.Replace('using Lumina.Excel;', "using Lumina.Excel;" + [char]10 + "using ExcelPage = Lumina.Excel.ExcelPage; // Compatibility patch: 2026-12-02.")
    [IO.File]::WriteAllText((Join-Path $root $questPath), $quest, [Text.UTF8Encoding]::new($false))
}
if ($config.ContainsKey('ECommonsMapPatch')) {
    git -C ECommons diff --exit-code -- ECommons/Hooks/MapEffect.cs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Dependency was changed before applying its reviewed patch.' }
    Copy-Item -LiteralPath $config.ECommonsMapPatch -Destination 'ECommons/ECommons/Hooks/MapEffect.cs' -Force
}
$sdkDir = Join-Path $env:RUNNER_TEMP 'compat-dalamud'
$sdkZip = Join-Path $env:RUNNER_TEMP 'compat-dalamud.zip'
Invoke-WebRequest 'https://goatcorp.github.io/dalamud-distrib/latest.zip' -OutFile $sdkZip
Expand-Archive -LiteralPath $sdkZip -DestinationPath $sdkDir
if ([Reflection.AssemblyName]::GetAssemblyName((Join-Path $sdkDir 'Dalamud.dll')).Version.Major -ne 15) { throw 'Expected Dalamud API 15.' }
$buildDir = Join-Path $env:RUNNER_TEMP 'compat-build'
$arguments = @(
    'build', $config.Project, '-c', 'Release', '-o', $buildDir,
    "-p:DalamudLibPath=$sdkDir/", '-p:DebugType=none', '-p:DebugSymbols=false',
    '-p:Deterministic=true', '-p:GenerateDocumentationFile=false',
    '-p:GeneratePackageOnBuild=false', '-p:IncludeSourceRevisionInInformationalVersion=false',
    '-p:EnableSourceLink=false', '-p:PublishRepositoryUrl=false', "-p:PathMap=$root=/_/source"
)
dotnet @arguments
if ($LASTEXITCODE -ne 0) { throw 'Plugin build failed.' }
dotnet run --project .github/compat/Verify-NativeHooks.csproj --configuration Release -- $configPath $buildDir $sdkDir
if ($LASTEXITCODE -ne 0) { throw 'Native hook verification failed.' }
$sourceSha = (git rev-parse HEAD).Trim()
$manifest = Get-Content -LiteralPath $config.Manifest -Raw | ConvertFrom-Json -AsHashtable
foreach ($key in @('TestingAssemblyVersion','TestingDalamudApiLevel','DownloadLinkTesting')) { [void]$manifest.Remove($key) }
$base = "https://raw.githubusercontent.com/$env:GITHUB_REPOSITORY/plugin-repo"
$download = "$base/plugins/$id/latest.zip"
$manifest.InternalName = $id
$manifest.Name = $config.Name
$manifest.AssemblyVersion = $version
$manifest.DalamudApiLevel = 15
$manifest.ApplicableVersion = 'any'
$manifest.IsTestingExclusive = $false
$manifest.DownloadLinkInstall = $download
$manifest.DownloadLinkUpdate = $download
$manifest.RepoUrl = "https://github.com/$env:GITHUB_REPOSITORY"
$manifest.LastUpdate = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$manifest.Changelog = 'Compatibility build: native hook declarations updated for API 15; existing settings and commands are retained.'
if ($id -eq 'DSREyeLocator') { $manifest.IconUrl = "https://raw.githubusercontent.com/$env:GITHUB_REPOSITORY/master/DSREyeLocator/images/icon.png" }
$utf8 = [Text.UTF8Encoding]::new($false)
$stage = Join-Path $env:RUNNER_TEMP 'compat-package'
$artifacts = Join-Path $root 'artifacts'
New-Item -ItemType Directory -Path $stage,$artifacts -Force | Out-Null
$hostAssemblies = @(Get-ChildItem -LiteralPath $sdkDir -Filter '*.dll' -File | ForEach-Object Name)
foreach ($file in Get-ChildItem -LiteralPath $buildDir -File -Filter '*.dll') {
    if ($file.Name -in $hostAssemblies) { throw "Unexpected host assembly in build output: $($file.Name)" }
    Copy-Item -LiteralPath $file.FullName -Destination $stage
}
if (-not (Test-Path -LiteralPath (Join-Path $stage "$id.dll"))) { throw 'Plugin DLL is missing.' }
if ($config.ContainsKey('Resources')) {
    foreach ($resource in $config.Resources) { Copy-Item -LiteralPath $resource -Destination $stage }
}
[IO.File]::WriteAllText((Join-Path $stage "$id.json"), (ConvertTo-Json $manifest -Depth 25) + [char]10, $utf8)
$notice = @(
    "$($config.Name) compatibility build $version",
    "Original authors: $($manifest.Author)",
    "Original source: https://github.com/$($config.Upstream)",
    'Modified native hook declarations: 2026-12-02.',
    'Plugin identity, configuration source and commands are retained.',
    'Automated build checks do not constitute an in-game test.'
) -join [char]10
[IO.File]::WriteAllText((Join-Path $stage 'NOTICE.txt'), $notice + [char]10, $utf8)
$sourceInfo = @(
    "Complete corresponding source: $base/source.zip",
    "Source revision: https://github.com/$env:GITHUB_REPOSITORY/tree/$sourceSha",
    "Pinned upstream revision: $($config.UpstreamBase)"
) -join [char]10
[IO.File]::WriteAllText((Join-Path $stage 'SOURCE.txt'), $sourceInfo + [char]10, $utf8)
foreach ($license in @('LICENSE','LICENSE.md','LICENSE.txt')) {
    if (Test-Path -LiteralPath $license) { Copy-Item -LiteralPath $license -Destination (Join-Path $stage 'LICENSE.txt'); break }
}
if ($config.ContainsKey('ECommonsCommit') -and (Test-Path -LiteralPath 'ECommons/LICENSE.md')) {
    Copy-Item -LiteralPath 'ECommons/LICENSE.md' -Destination (Join-Path $stage 'ECommons-LICENSE.txt')
}
if ($id -eq 'DSREyeLocator') {
    $nugetPackage = Join-Path $env:USERPROFILE '.nuget/packages/exposedobject/2.1.0'
    if (Test-Path -LiteralPath $nugetPackage) {
        $licenseFiles = @(Get-ChildItem -LiteralPath $nugetPackage -Recurse -File | Where-Object { $_.Name -match '^(LICENSE|NOTICE|COPYING)' })
        foreach ($file in $licenseFiles) { Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $stage ("ExposedObject-" + $file.Name)) }
    }
}
$zip = Join-Path $artifacts 'latest.zip'
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    if (@($archive.Entries | Where-Object { $_.FullName -match '\.(pdb|config)$|[/\\]' }).Count -gt 0) { throw 'Unexpected debug, configuration or nested package files.' }
    foreach ($entry in $archive.Entries) {
        if ($entry.FullName -notmatch '\.(dll|json|txt)$') { continue }
        $stream = $entry.Open(); $memory = [IO.MemoryStream]::new()
        try { $stream.CopyTo($memory); $bytes = $memory.ToArray() } finally { $stream.Dispose(); $memory.Dispose() }
        foreach ($encoding in @([Text.Encoding]::UTF8,[Text.Encoding]::Unicode)) {
            if ($encoding.GetString($bytes) -match '(?i)@gmail\.com|[A-Z]:\\Users\\') { throw 'Contact or local user path found in package.' }
        }
    }
} finally { $archive.Dispose() }
# Publish the exact build sources, including the pinned dependency and its applied patch.
$sourceZip = Join-Path $artifacts 'source.zip'
$sourceArchive = [IO.Compression.ZipFile]::Open($sourceZip, [IO.Compression.ZipArchiveMode]::Create)
try {
    $tracked = @(git ls-files)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate source files.' }
    foreach ($relative in $tracked) {
        $absolute = Join-Path $root $relative
        if (Test-Path -LiteralPath $absolute -PathType Leaf) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($sourceArchive, $absolute, $relative, [IO.Compression.CompressionLevel]::Optimal)
        }
    }
    if ($config.ContainsKey('ECommonsCommit')) {
        $dependencyFiles = @(git -C ECommons ls-files)
        if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate dependency sources.' }
        foreach ($relative in $dependencyFiles) {
            $absolute = Join-Path (Join-Path $root 'ECommons') $relative
            if (Test-Path -LiteralPath $absolute -PathType Leaf) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($sourceArchive, $absolute, "ECommons/$relative", [IO.Compression.CompressionLevel]::Optimal)
            }
        }
    }
} finally { $sourceArchive.Dispose() }
[IO.File]::WriteAllText((Join-Path $artifacts 'build-manifest.json'), (ConvertTo-Json -InputObject @($manifest) -Depth 25) + [char]10, $utf8)
$dll = Join-Path $stage "$id.dll"
$report = [ordered]@{
    Plugin = $id; Version = $version; DalamudApiLevel = 15
    SourceCommit = $sourceSha; UpstreamBase = $config.UpstreamBase
    DllSha256 = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant()
    ZipSha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    SourceZipSha256 = (Get-FileHash -LiteralPath $sourceZip -Algorithm SHA256).Hash.ToLowerInvariant()
    SdkSha256 = (Get-FileHash -LiteralPath $sdkZip -Algorithm SHA256).Hash.ToLowerInvariant()
    ConfigurationSourceUnchanged = $true; NativeHookSignaturesVerified = $true
    BinaryPrivacyCheckPassed = $true; InGameTested = $false
}
if ($config.ContainsKey('ECommonsCommit')) { $report.ECommonsCommit = $config.ECommonsCommit }
[IO.File]::WriteAllText((Join-Path $artifacts 'validation-report.json'), (ConvertTo-Json $report -Depth 20) + [char]10, $utf8)
Write-Output "Verified $id $version and prepared the installable package."
