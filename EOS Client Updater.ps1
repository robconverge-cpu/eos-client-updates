param(
	[string] $ManifestUrl = "",
	[string] $ManifestPath = "",
	[string] $SignatureUrl = "",
	[string] $SignaturePath = "",
	[string] $TrustedPublicKeyPath = "",
	[string] $VerifierPath = "",
	[string] $InstallDir = (Join-Path $env:LOCALAPPDATA "EOS Client"),
	[string] $SideloadDir = (Join-Path $env:USERPROFILE ".eosclient\sideloaded-plugins"),
	[switch] $DesktopShortcut,
	[switch] $SkipShortcuts,
	[switch] $RequireSignature,
	[switch] $Force
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($ManifestUrl) -and [string]::IsNullOrWhiteSpace($ManifestPath))
{
	throw "Provide either -ManifestUrl or -ManifestPath."
}

function New-EosShortcut
{
	param(
		[string] $ShortcutPath,
		[string] $TargetPath,
		[string] $WorkingDirectory,
		[string] $Arguments = ""
	)

	$wsh = New-Object -ComObject WScript.Shell
	$shortcut = $wsh.CreateShortcut($ShortcutPath)
	$shortcut.TargetPath = $TargetPath
	$shortcut.Arguments = $Arguments
	$shortcut.WorkingDirectory = $WorkingDirectory
	if ([System.IO.Path]::GetFileName($TargetPath) -ieq "cmd.exe")
	{
		$shortcut.WindowStyle = 7
	}
	$iconPath = Join-Path $WorkingDirectory "EOS Client.ico"
	if (Test-Path -LiteralPath $iconPath)
	{
		$shortcut.IconLocation = $iconPath
	}
	try
	{
		$shortcut.Save()
	}
	catch [System.UnauthorizedAccessException]
	{
		$fallbackPath = Join-Path (Split-Path -Parent $ShortcutPath) "EOS Client (Managed).lnk"
		if ($fallbackPath -eq $ShortcutPath)
		{
			throw
		}
		$fallback = $wsh.CreateShortcut($fallbackPath)
		$fallback.TargetPath = $TargetPath
		$fallback.Arguments = $Arguments
		$fallback.WorkingDirectory = $WorkingDirectory
		$fallback.WindowStyle = $shortcut.WindowStyle
		if (Test-Path -LiteralPath $iconPath)
		{
			$fallback.IconLocation = $iconPath
		}
		$fallback.Save()
		Write-Warning "Windows blocked the legacy shortcut name. Created '$fallbackPath' instead."
	}
}

function Test-InstalledFilesMatch
{
	param(
		[object] $Manifest,
		[string] $Directory
	)

	foreach ($file in $Manifest.files)
	{
		$name = [string] $file.file
		$target = Get-InstallTarget -File $file -InstallDirectory $Directory
		if (!(Test-Path -LiteralPath $target))
		{
			if ([bool] $file.optional)
			{
				continue
			}
			return $false
		}

		$expectedHash = ([string] $file.sha256).ToLowerInvariant()
		$actualHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
		if ($expectedHash -ne $actualHash)
		{
			return $false
		}
	}

	return $true
}

function Get-InstallTarget
{
	param(
		[object] $File,
		[string] $InstallDirectory
	)

	$name = [string] $File.file
	$targetKind = [string] $File.installTarget
	if ($targetKind -eq "sideload")
	{
		return Join-Path $SideloadDir $name
	}
	if ([string]::IsNullOrWhiteSpace($targetKind) -or $targetKind -eq "app")
	{
		return Join-Path $InstallDirectory $name
	}
	throw "Unsupported manifest install target '$targetKind' for $name."
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("eos-update-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null

try
{
	$manifestFile = Join-Path $tempRoot "manifest.json"
	$signatureFile = Join-Path $tempRoot "manifest.json.sig"
	$manifestBaseUrl = ""
	$manifestBasePath = ""

	if (![string]::IsNullOrWhiteSpace($ManifestUrl))
	{
		Invoke-WebRequest -Uri $ManifestUrl -OutFile $manifestFile -UseBasicParsing
		$lastSlash = $ManifestUrl.LastIndexOf("/")
		if ($lastSlash -lt 0)
		{
			throw "Manifest URL must include a file name."
		}
		$manifestBaseUrl = $ManifestUrl.Substring(0, $lastSlash + 1)
	}
	else
	{
		$resolvedManifest = (Resolve-Path -LiteralPath $ManifestPath).Path
		Copy-Item -LiteralPath $resolvedManifest -Destination $manifestFile -Force
		$manifestBasePath = Split-Path -Parent $resolvedManifest
	}

	if ([string]::IsNullOrWhiteSpace($TrustedPublicKeyPath))
	{
		$TrustedPublicKeyPath = Join-Path $InstallDir "release-public-key.xml"
	}
	$hasSignatureInput = ![string]::IsNullOrWhiteSpace($SignatureUrl) `
		-or ![string]::IsNullOrWhiteSpace($SignaturePath)
	if ($RequireSignature -or $hasSignatureInput)
	{
		if (![string]::IsNullOrWhiteSpace($SignatureUrl))
		{
			Invoke-WebRequest -Uri $SignatureUrl -OutFile $signatureFile -UseBasicParsing
		}
		elseif (![string]::IsNullOrWhiteSpace($SignaturePath))
		{
			Copy-Item -LiteralPath (Resolve-Path -LiteralPath $SignaturePath).Path `
				-Destination $signatureFile -Force
		}
		elseif (![string]::IsNullOrWhiteSpace($ManifestUrl))
		{
			Invoke-WebRequest -Uri ($ManifestUrl + ".sig") -OutFile $signatureFile -UseBasicParsing
		}
		else
		{
			Copy-Item -LiteralPath ($resolvedManifest + ".sig") -Destination $signatureFile -Force
		}

		if ([string]::IsNullOrWhiteSpace($VerifierPath))
		{
			$VerifierPath = Join-Path $PSScriptRoot "EOS Release Verifier.exe"
		}
		if (!(Test-Path -LiteralPath $VerifierPath))
		{
			throw "The trusted EOS release verifier is missing: $VerifierPath"
		}
		$verificationOutput = & $VerifierPath $manifestFile $signatureFile $TrustedPublicKeyPath 2>&1
		if ($LASTEXITCODE -ne 0)
		{
			$detail = (($verificationOutput | Out-String).Trim())
			throw "EOS release-manifest signature verification failed. No files were installed. $detail"
		}
	}

	$manifest = Get-Content -Raw -LiteralPath $manifestFile | ConvertFrom-Json
	if ($null -eq $manifest.files -or $manifest.files.Count -eq 0)
	{
		throw "Manifest does not contain any files."
	}

	$installedManifestPath = Join-Path $InstallDir "manifest.json"
	if (!$Force -and (Test-Path -LiteralPath $installedManifestPath))
	{
		try
		{
			$installedManifest = Get-Content -Raw -LiteralPath $installedManifestPath | ConvertFrom-Json
			if ($installedManifest.commit -eq $manifest.commit -and (Test-InstalledFilesMatch -Manifest $manifest -Directory $InstallDir))
			{
				Write-Host "EOS Client is already current at commit $($manifest.commit)."
				return
			}
		}
		catch
		{
			Write-Host "Installed manifest could not be read; continuing with update."
		}
	}

	New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
	New-Item -ItemType Directory -Force -Path $SideloadDir | Out-Null

	$stagedFiles = @()
	foreach ($file in $manifest.files)
	{
		$name = [string] $file.file
		if ($name -ne [System.IO.Path]::GetFileName($name))
		{
			throw "Manifest file entries must be file names only: $name"
		}

		$downloadPath = Join-Path $tempRoot $name
		$fileUrl = [string] $file.url

		if (![string]::IsNullOrWhiteSpace($manifestBasePath) -and `
			(Test-Path -LiteralPath (Join-Path $manifestBasePath $name)))
		{
			Copy-Item -LiteralPath (Join-Path $manifestBasePath $name) -Destination $downloadPath -Force
		}
		elseif (![string]::IsNullOrWhiteSpace($fileUrl))
		{
			Invoke-WebRequest -Uri $fileUrl -OutFile $downloadPath -UseBasicParsing
		}
		else
		{
			Invoke-WebRequest -Uri ($manifestBaseUrl + [Uri]::EscapeDataString($name)) -OutFile $downloadPath -UseBasicParsing
		}

		$expectedHash = ([string] $file.sha256).ToLowerInvariant()
		$actualHash = (Get-FileHash -LiteralPath $downloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
		if ($expectedHash -ne $actualHash)
		{
			throw "Hash mismatch for $name. Expected $expectedHash, got $actualHash."
		}

		if ($null -ne $file.size)
		{
			$expectedSize = [int64] $file.size
			$actualSize = (Get-Item -LiteralPath $downloadPath).Length
			if ($expectedSize -ne $actualSize)
			{
				throw "Size mismatch for $name. Expected $expectedSize, got $actualSize."
			}
		}

		$stagedFiles += [pscustomobject] @{
			name = $name
			source = $downloadPath
			target = (Get-InstallTarget -File $file -InstallDirectory $InstallDir)
			installTarget = [string] $file.installTarget
			optional = [bool] $file.optional
		}
	}

	$commitLabel = ([string] $manifest.commit) -replace "[^A-Za-z0-9._-]", "_"
	$backupName = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ") + "-" + $commitLabel
	$backupRoot = Join-Path (Join-Path $InstallDir "rollback") $backupName
	$rollbackEntries = @()
	foreach ($staged in $stagedFiles)
	{
		$kind = if ($staged.installTarget -eq "sideload") { "sideload" } else { "app" }
		$backup = Join-Path (Join-Path $backupRoot $kind) $staged.name
		$existed = Test-Path -LiteralPath $staged.target
		if ($existed)
		{
			New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backup) | Out-Null
			Copy-Item -LiteralPath $staged.target -Destination $backup -Force
		}
		$rollbackEntries += [ordered] @{
			target = $staged.target
			backup = $backup
			existed = [bool] $existed
		}
	}
	$manifestBackup = Join-Path (Join-Path $backupRoot "app") "manifest.json"
	$manifestExisted = Test-Path -LiteralPath $installedManifestPath
	if ($manifestExisted)
	{
		New-Item -ItemType Directory -Force -Path (Split-Path -Parent $manifestBackup) | Out-Null
		Copy-Item -LiteralPath $installedManifestPath -Destination $manifestBackup -Force
	}
	$rollbackEntries += [ordered] @{
		target = $installedManifestPath
		backup = $manifestBackup
		existed = [bool] $manifestExisted
	}

	try
	{
		foreach ($staged in $stagedFiles)
		{
			New-Item -ItemType Directory -Force -Path (Split-Path -Parent $staged.target) | Out-Null
			try
			{
				Copy-Item -LiteralPath $staged.source -Destination $staged.target -Force
			}
			catch
			{
				if ($staged.optional)
				{
					Write-Warning "Optional EOS file could not be installed: $($staged.name). The command bridge will be used."
					continue
				}
				throw
			}
		}
		Copy-Item -LiteralPath $manifestFile -Destination $installedManifestPath -Force
	}
	catch
	{
		foreach ($entry in $rollbackEntries)
		{
			if ($entry.existed -and (Test-Path -LiteralPath $entry.backup))
			{
				Copy-Item -LiteralPath $entry.backup -Destination $entry.target -Force
			}
			elseif (!$entry.existed -and (Test-Path -LiteralPath $entry.target))
			{
				Remove-Item -LiteralPath $entry.target -Force
			}
		}
		throw "EOS update installation failed and the prior files were restored. $($_.Exception.Message)"
	}

	New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
	$rollback = [ordered] @{
		schema = 1
		createdAt = (Get-Date).ToUniversalTime().ToString("o")
		fromManifest = if ($manifestExisted) { $manifestBackup } else { "" }
		toVersion = $manifest.version
		toCommit = $manifest.commit
		files = $rollbackEntries
	}
	$rollback | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $backupRoot "rollback.json")
	Get-ChildItem -LiteralPath (Join-Path $InstallDir "rollback") -Directory |
		Sort-Object Name -Descending |
		Select-Object -Skip 3 |
		Remove-Item -Recurse -Force

	if ($SkipShortcuts)
	{
		return
	}

	$programs = [Environment]::GetFolderPath("Programs")
	$launcherExe = Join-Path $InstallDir "EOS Client.exe"
	$launcherScript = Join-Path $InstallDir "eos-launch.ps1"
	$shortcutTarget = $launcherExe
	$shortcutArguments = ""
	if (!(Test-Path -LiteralPath $launcherExe))
	{
		if (!(Test-Path -LiteralPath $launcherScript))
		{
			throw "eos-launch.ps1 is missing from the installed package."
		}
		$shortcutTarget = Join-Path $env:SystemRoot "System32\cmd.exe"
		$shortcutArguments = "/d /c start `"`" /min powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$launcherScript`""
	}
	New-EosShortcut `
		-ShortcutPath (Join-Path $programs "EOS Client.lnk") `
		-TargetPath $shortcutTarget `
		-WorkingDirectory $InstallDir `
		-Arguments $shortcutArguments

	if ($DesktopShortcut)
	{
		New-EosShortcut `
			-ShortcutPath (Join-Path ([Environment]::GetFolderPath("Desktop")) "EOS Client.lnk") `
			-TargetPath $shortcutTarget `
			-WorkingDirectory $InstallDir `
			-Arguments $shortcutArguments
	}

	Write-Host "Updated EOS Client to $($manifest.version) commit $($manifest.commit) at $InstallDir"
}
finally
{
	Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}
