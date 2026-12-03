<#
.SYNOPSIS
  Installs or updates the Task graph plugin from its GitHub releases.

.DESCRIPTION
  Rune does not update plugins; it only updates the app. This script downloads the latest release asset
  (taskgraph-<version>.zip), backs up the installed folder, and replaces it. The plugin keeps its settings in Rune's
  plugin store, outside the plugin folder, so they are never touched.

  It refuses to replace a junction (the development setup); update that checkout with git instead.

.PARAMETER PluginsDir
  The Rune plugins folder. Default: %APPDATA%\rune-opencode\plugins

.PARAMETER Repo
  GitHub repository. Default: anak1n-twelf/rune-taskgraph

.PARAMETER Check
  Only print the installed and latest versions.

.PARAMETER Force
  Replace even when the installed version looks current, or when the target is a junction.

.PARAMETER Token
  GitHub token for a private repository. Defaults to $env:GITHUB_TOKEN. Public releases need no token.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File dev/update.ps1 -Check

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File dev/update.ps1
#>
param(
  [string]$PluginsDir = "$env:APPDATA\rune-opencode\plugins",
  [string]$Repo = "anak1n-twelf/rune-taskgraph",
  [switch]$Check,
  [switch]$Force,
  [string]$Token = $env:GITHUB_TOKEN
)

$ErrorActionPreference = "Stop"
$id = "taskgraph"
$target = Join-Path $PluginsDir $id
$headers = @{ "User-Agent" = "rune-taskgraph-updater"; "Accept" = "application/vnd.github+json" }
if ($Token) { $headers["Authorization"] = "Bearer $Token" }

function Get-InstalledVersion {
  $manifest = Join-Path $target "plugin.toml"
  if (-not (Test-Path $manifest)) { return $null }
  $m = Select-String -Path $manifest -Pattern '^\s*version\s*=\s*"([^"]+)"' | Select-Object -First 1
  if ($m) { return $m.Matches[0].Groups[1].Value }
  return "unknown"
}

Write-Host "Querying https://github.com/$Repo/releases/latest ..."
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
$asset = $release.assets | Where-Object { $_.name -match "^$id-.*\.zip$" } | Select-Object -First 1
if (-not $asset) { throw "The latest release ($($release.tag_name)) has no $id-*.zip asset." }

$installed = Get-InstalledVersion
Write-Host "Installed: $(if ($installed) { $installed } else { 'none' })"
Write-Host "Latest:    $($release.tag_name)  ($($asset.name), $([math]::Round($asset.size / 1KB)) KB)"

if ($Check) { return }

if ($installed -eq $release.tag_name.TrimStart("v") -and -not $Force) {
  Write-Host "Already up to date. Use -Force to reinstall."
  return
}

if (Test-Path $target) {
  $item = Get-Item $target -Force
  if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and -not $Force) {
    throw "$target is a junction (development setup). Update that checkout with git, or pass -Force to replace the junction with a copy."
  }
}

$tmp = Join-Path $env:TEMP ("rune-$id-update-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force $tmp | Out-Null
$zip = Join-Path $tmp $asset.name
Write-Host "Downloading $($release.tag_name) ..."
Invoke-WebRequest -Uri $asset.browser_download_url -Headers $headers -OutFile $zip
Expand-Archive -Path $zip -DestinationPath $tmp -Force

$staged = Join-Path $tmp $id
if (-not (Test-Path (Join-Path $staged "plugin.toml"))) { throw "The release does not contain $id/plugin.toml." }
if (-not (Test-Path (Join-Path $staged "init.luau"))) { throw "The release does not contain $id/init.luau." }

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$backups = Join-Path (Split-Path $PluginsDir -Parent) "plugin-backups"
if (Test-Path $target) {
  New-Item -ItemType Directory -Force $backups | Out-Null
  $backup = Join-Path $backups ("$id-" + $stamp)
  Copy-Item $target $backup -Recurse -Force
  Write-Host "Backup: $backup"
  if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    Remove-Item $target -Recurse -Force
  } else {
    # Remove the junction itself, not its contents.
    cmd /c rmdir "$target" | Out-Null
  }
}

New-Item -ItemType Directory -Force $PluginsDir | Out-Null
Move-Item $staged $target
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "Installed $($release.tag_name) at $target"
Write-Host "Reload it in Rune: Settings > Extensions > Plugins > Task graph > Reload, or restart Rune."
