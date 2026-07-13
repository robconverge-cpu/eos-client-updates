param(
	[string] $InstallDir = (Join-Path $env:LOCALAPPDATA "EOS Client"),
	[string] $SideloadDir = (Join-Path $env:USERPROFILE ".eosclient\sideloaded-plugins"),
	[switch] $NoDesktopShortcut,
	[switch] $NoShortcuts,
	[switch] $Launch
)

$ErrorActionPreference = "Stop"
$packageRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$updater = Join-Path $packageRoot "EOS Client Updater.ps1"
$manifest = Join-Path $packageRoot "manifest.json"
$signature = Join-Path $packageRoot "manifest.json.sig"
$publicKey = Join-Path $packageRoot "release-public-key.xml"
$verifier = Join-Path $packageRoot "EOS Release Verifier.exe"

foreach ($required in @($updater, $manifest, $signature, $publicKey, $verifier))
{
	if (!(Test-Path -LiteralPath $required))
	{
		throw "The EOS package is incomplete: $required"
	}
}

& $updater `
	-ManifestPath $manifest `
	-SignaturePath $signature `
	-TrustedPublicKeyPath $publicKey `
	-VerifierPath $verifier `
	-RequireSignature `
	-DesktopShortcut:(!$NoDesktopShortcut -and !$NoShortcuts) `
	-SkipShortcuts:$NoShortcuts `
	-InstallDir $InstallDir `
	-SideloadDir $SideloadDir `
	-Force

if ($Launch)
{
	$launcher = Join-Path $InstallDir "EOS Client.exe"
	if (Test-Path -LiteralPath $launcher)
	{
		Start-Process -FilePath $launcher -WorkingDirectory $InstallDir
	}
	else
	{
		$launchScript = Join-Path $InstallDir "eos-launch.ps1"
		if (!(Test-Path -LiteralPath $launchScript))
		{
			throw "EOS Client installed, but its launch bridge is missing: $launchScript"
		}
		$arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + `
			$launchScript.Replace('"', '\"') + '"'
		Start-Process -FilePath "powershell.exe" `
			-ArgumentList $arguments `
			-WorkingDirectory $InstallDir `
			-WindowStyle Hidden
	}
}
