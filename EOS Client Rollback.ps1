param(
	[string] $InstallDir = (Join-Path $env:LOCALAPPDATA "EOS Client")
)

$ErrorActionPreference = "Stop"
$rollbackRoot = Join-Path $InstallDir "rollback"
$latest = Get-ChildItem -LiteralPath $rollbackRoot -Directory -ErrorAction SilentlyContinue |
	Sort-Object Name -Descending |
	Select-Object -First 1

if ($null -eq $latest)
{
	throw "No EOS rollback snapshot exists under $rollbackRoot."
}

$metadataPath = Join-Path $latest.FullName "rollback.json"
if (!(Test-Path -LiteralPath $metadataPath))
{
	throw "Rollback metadata is missing from $($latest.FullName)."
}

$metadata = Get-Content -Raw -LiteralPath $metadataPath | ConvertFrom-Json
foreach ($entry in $metadata.files)
{
	$target = [string] $entry.target
	$backup = [string] $entry.backup
	if ([bool] $entry.existed)
	{
		if (!(Test-Path -LiteralPath $backup))
		{
			throw "Rollback file is missing: $backup"
		}
		New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
		Copy-Item -LiteralPath $backup -Destination $target -Force
	}
	elseif (Test-Path -LiteralPath $target)
	{
		Remove-Item -LiteralPath $target -Force
	}
}

Write-Host "Rolled EOS Client back using $($latest.Name)."
