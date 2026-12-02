[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_REF -cne 'refs/heads/master') { throw 'Only main may publish.' }
$config = Get-Content -LiteralPath '.github/compat/package.json' -Raw | ConvertFrom-Json
$id = $config.InternalName
$version = $config.Version
if ([string]::IsNullOrEmpty($env:GH_TOKEN)) { throw 'Missing workflow token.' }
$api = "https://api.github.com/repos/$env:GITHUB_REPOSITORY"
$headers = @{ Authorization = "Bearer $env:GH_TOKEN"; Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
function Invoke-Api([string]$method, [string]$endpoint, $body = $null) {
    if ($null -eq $body) { return Invoke-RestMethod -Uri "$api/$endpoint" -Headers $headers -Method $method }
    $json = ConvertTo-Json -InputObject $body -Depth 30 -Compress
    return Invoke-RestMethod -Uri "$api/$endpoint" -Headers $headers -Method $method -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($json))
}
$oldRef = $null
try { $oldRef = Invoke-Api 'Get' 'git/ref/heads/plugin-repo' } catch {
    if ([int]$_.Exception.Response.StatusCode -ne 404) { throw 'Cannot inspect distribution branch.' }
}
$baseTree = $null
$parents = @()
if ($oldRef) {
    $oldCommit = Invoke-Api 'Get' "git/commits/$($oldRef.object.sha)"
    $baseTree = $oldCommit.tree.sha
    $parents = @($oldRef.object.sha)
}
$files = @(
    @{ local = 'artifacts/latest.zip'; remote = "plugins/$id/latest.zip" },
    @{ local = 'artifacts/build-manifest.json'; remote = 'build-manifest.json' },
    @{ local = 'artifacts/validation-report.json'; remote = 'validation-report.json' },
    @{ local = 'artifacts/source.zip'; remote = 'source.zip' }
)
$elements = @()
foreach ($file in $files) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $env:GITHUB_WORKSPACE $file.local))
    $blob = Invoke-Api 'Post' 'git/blobs' @{ encoding = 'base64'; content = [Convert]::ToBase64String($bytes) }
    $elements += @{ path = $file.remote; mode = '100644'; type = 'blob'; sha = $blob.sha }
}
$body = @{ tree = $elements }
if ($baseTree) { $body.base_tree = $baseTree }
$tree = Invoke-Api 'Post' 'git/trees' $body
if ($tree.sha -ceq $baseTree) { Write-Output 'Published files are already current.'; exit 0 }
$identity = @{ name = 'Plugin Maintainer'; email = 'plugin-maintainer@users.noreply.github.com' }
$commit = Invoke-Api 'Post' 'git/commits' @{ message = "Publish verified $id $version"; tree = $tree.sha; parents = $parents; author = $identity; committer = $identity }
if ($oldRef) {
    $current = Invoke-Api 'Get' 'git/ref/heads/plugin-repo'
    if ($current.object.sha -cne $oldRef.object.sha) { throw 'Distribution branch changed; rerun before publishing.' }
    $null = Invoke-Api 'Patch' 'git/refs/heads/plugin-repo' @{ sha = $commit.sha; force = $false }
} else {
    $null = Invoke-Api 'Post' 'git/refs' @{ ref = 'refs/heads/plugin-repo'; sha = $commit.sha }
}
$final = Invoke-Api 'Get' 'git/ref/heads/plugin-repo'
if ($final.object.sha -cne $commit.sha) { throw 'Publication verification failed.' }
Write-Output "Published $id $version using a noreply address."
