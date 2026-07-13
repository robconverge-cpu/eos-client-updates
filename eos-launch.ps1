param(
	[Parameter(ValueFromRemainingArguments = $true)]
	[string[]] $ClientArguments
)

$ErrorActionPreference = "Stop"
$appDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$channelPath = Join-Path $appDir "update-channel.json"
$updaterPath = Join-Path $appDir "EOS Client Updater.ps1"
$jarPath = Join-Path $appDir "EOS Client.jar"

function Show-LaunchError
{
	param([string] $Message)

	try
	{
		Add-Type -AssemblyName System.Windows.Forms
		[System.Windows.Forms.MessageBox]::Show(
			$Message,
			"EOS Client update required",
			[System.Windows.Forms.MessageBoxButtons]::OK,
			[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
	}
	catch
	{
		Write-Error $Message
	}
}

function Find-Java
{
	if ($env:JAVA_HOME)
	{
		foreach ($name in @("javaw.exe", "java.exe"))
		{
			$candidate = Join-Path $env:JAVA_HOME "bin\$name"
			if (Test-Path -LiteralPath $candidate)
			{
				return $candidate
			}
		}
	}

	foreach ($name in @("javaw.exe", "java.exe"))
	{
		$command = Get-Command $name -ErrorAction SilentlyContinue
		if ($null -ne $command)
		{
			return $command.Source
		}
	}

	return $null
}

try
{
	if (Test-Path -LiteralPath $channelPath)
	{
		$channel = Get-Content -Raw -LiteralPath $channelPath | ConvertFrom-Json
		$manifestUrl = [string] $channel.manifestUrl
		$signatureUrl = [string] $channel.manifestSignatureUrl
		$publicKeyFile = [string] $channel.trustedPublicKeyFile
		$requireSignature = [bool] $channel.requireSignature
		$requireOnline = [bool] $channel.requireOnline

		if (![string]::IsNullOrWhiteSpace($manifestUrl))
		{
			if (!(Test-Path -LiteralPath $updaterPath))
			{
				throw "The managed updater is missing. Reinstall EOS Client."
			}

			try
			{
				$trustedKeyPath = if ([string]::IsNullOrWhiteSpace($publicKeyFile)) { "" }
					else { Join-Path $appDir $publicKeyFile }
				& $updaterPath -ManifestUrl $manifestUrl -SignatureUrl $signatureUrl `
					-TrustedPublicKeyPath $trustedKeyPath -RequireSignature:$requireSignature `
					-InstallDir $appDir
			}
			catch
			{
				if ($requireOnline)
				{
					throw "EOS could not verify or install the required update.`r`n`r`n$($_.Exception.Message)"
				}
				Write-Warning "EOS update check failed; continuing because this is an unmanaged/local channel. $($_.Exception.Message)"
			}
		}
	}

	if (!(Test-Path -LiteralPath $jarPath))
	{
		throw "EOS Client.jar was not found in $appDir."
	}

	$java = Find-Java
	if ($null -eq $java)
	{
		throw "Java 11 was not found. Install a Java 11 runtime or set JAVA_HOME."
	}

	$quotedJar = '"' + $jarPath.Replace('"', '\"') + '"'
	$quotedClientArguments = @($ClientArguments |
		Where-Object { $null -ne $_ } |
		ForEach-Object { '"' + $_.Replace('"', '\"') + '"' })
	$arguments = @("-jar", $quotedJar) + $quotedClientArguments
	Start-Process -FilePath $java -ArgumentList $arguments -WorkingDirectory $appDir
}
catch
{
	Show-LaunchError $_.Exception.Message
	exit 1
}
