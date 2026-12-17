# Automated checks for Sonic 3 A.I.R. Drop-In Co-op (co-op scripts and online play).
# The list of checks and what each one proves is in checks\CHECKLIST.md.
#
#   checks\run_checks.bat                 everything (uses the current build and package)
#   checks\run_checks.bat -Build          compile the engine first (a few minutes), then everything
#   checks\run_checks.bat -Package        rebuild the release package first, then everything
#   checks\run_checks.bat -Quick          static checks and the engine self test only (no game windows)
#
# Result: a table on screen and checks\last_report.txt. Exit code 0 only if every check passed.
# While the game checks run, the game is started and closed by this script. Close the game before starting.
# Your mod list, config.json and the Drop-In Co-op settings are restored afterwards.

param(
	[switch]$Build,
	[switch]$Package,
	[switch]$Quick,
	[switch]$RuntimeOnly,
	[switch]$RecordBsGolden,	# Stage J: write checks\golden\bs_offline_golden.txt from this run instead of comparing with it (only with the scripts of a known good state)
	[string]$EngineRoot = '',
	[string[]]$Only = @()	# Only some of the game stages D, E, F, for example: -Only D,F
)

$ErrorActionPreference = "Stop"
# All runs share game configuration and logs; acquire ownership before touching either.
$checkRunMutex = New-Object System.Threading.Mutex($false, "Local\S3AIRDropInChecks")
if (-not $checkRunMutex.WaitOne(0)) {
	$checkRunMutex.Dispose()
	throw "Another co-op check run owns the game and logs. Wait for it to finish."
}
Add-Type -AssemblyName System.IO.Compression.FileSystem

# The test games must not react to the game controllers of this computer: somebody may be using one while the checks run, or one may drift. (The games read a
# controller even when their window is not in front.) These are settings of the SDL library, and only this run and the games that it starts see them.
foreach ($hint in 'SDL_XINPUT_ENABLED', 'SDL_DIRECTINPUT_ENABLED', 'SDL_JOYSTICK_RAWINPUT', 'SDL_JOYSTICK_HIDAPI', 'SDL_JOYSTICK_WGI') { Set-Item -Path "env:$hint" -Value '0' }

# Accept "-Only D,F" as well as "-Only D F"
$Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ })

$checksDir = $PSScriptRoot
$root = Split-Path -Parent $checksDir
$sourceRoot = if ($EngineRoot) { [IO.Path]::GetFullPath($EngineRoot) } else { Join-Path $root "sonic3air_source" }
$game = Join-Path $sourceRoot "Oxygen\sonic3air"
$bin = Join-Path $game "bin\Release_x64"
$exe = Join-Path $bin "Sonic3AIR.exe"
$appdata = Join-Path $env:APPDATA "Sonic3AIR"
$logFile = Join-Path $appdata "logfile.txt"
$hostLogFile = Join-Path $appdata "logfile_host.txt"		# Two game windows on this computer each write their own log (see S3AIR_LOGNAME)
$friendLogFile = Join-Path $appdata "logfile_friend.txt"
$onlineLog = Join-Path $appdata "online_log.txt"
$onlineHostLog = Join-Path $appdata 'online_log_host.txt'
$onlineFriendLog = Join-Path $appdata 'online_log_friend.txt'
$selfTestFile = Join-Path $appdata "selftest_results.txt"
$zipPath = Join-Path $root "Sonic3Airnet.zip"
$sourceScripts = Join-Path $game "scripts"
# The release zip is built from the stable online fork, not from the older test tree used for the local game stages (F/G/Q...).
# The A-stage package comparisons must look at the tree the package was actually built from.
$pkgRoot = if ($EngineRoot) { $sourceRoot } else { Join-Path $root "sonic3air_online_stable_source" }
$pkgGame = Join-Path $pkgRoot "Oxygen\sonic3air"
$pkgExe = Join-Path $pkgGame "bin\Release_x64\Sonic3AIR.exe"
$pkgScripts = Join-Path $pkgGame "scripts"
$sourceMod = Join-Path $root "DropInCoop"
$harnessSource = Join-Path $checksDir "harness\ChecksHarness"
$reportPath = if ($RuntimeOnly -and $EngineRoot) { Join-Path $checksDir "online_stable_runtime_report.txt" } else { Join-Path $checksDir "last_report.txt" }
$recoveryPath = Join-Path $checksDir '.run-recovery.json'
# The engine honours the developer switches (S3AIR_NETPLAY, S3AIR_LOGNAME, ...) only while this marker file lies next to the executable.
# This run creates it for its own duration and removes it again; the release package never contains it (make_package.ps1 refuses to ship it).
$testHooksMarker = Join-Path $bin 'testhooks.enabled'
$gameExitCode = 0
# Online stages that only make sense on the stable online fork (U, the unzipped package, is engine independent and stays in this run).
$onlineStageIds = @('D', 'E', 'M', 'N', 'R', 'L', 'S', 'X', 'W', 'Y', 'K', 'J', 'I')
$delegatedOnlineStages = @()
$delegatedOnlineWanted = @()
if (-not $EngineRoot -and -not $Quick) {
	$delegatedOnlineWanted = @($onlineStageIds | Where-Object { ($Only.Count -eq 0) -or ($Only -contains $_) })
	$delegatedOnlineStages = $onlineStageIds
}

$results =New-Object System.Collections.ArrayList
$startedProcesses = New-Object System.Collections.ArrayList

function Add-Result([string]$id, [string]$title, [bool]$passed, [string]$detail)
{
	[void]$results.Add([pscustomobject]@{ Id = $id; Title = $title; Passed = $passed; Detail = $detail })
	$mark = if ($passed) { "PASS" } else { "FAIL" }
	$color = if ($passed) { "Green" } else { "Red" }
	Write-Host ("  [" + $mark + "] " + $id + "  " + $title + $(if ($detail) { "  -- " + $detail } else { "" })) -ForegroundColor $color
}

function Write-Step([string]$text)
{
	Write-Host ""
	Write-Host $text -ForegroundColor Cyan
}

function Read-SharedText([string]$path)
{
	# The game keeps its log files open while it runs, so read them without locking them
	if (-not (Test-Path $path)) { return "" }
	try
	{
		$stream = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
		try
		{
			$reader = New-Object IO.StreamReader($stream)
			return $reader.ReadToEnd()
		}
		finally
		{
			$stream.Dispose()
		}
	}
	catch
	{
		return ""
	}
}

function Wait-Until([scriptblock]$condition, [int]$seconds)
{
	$deadline = (Get-Date).AddSeconds($seconds)
	while ((Get-Date) -lt $deadline)
	{
		if (& $condition) { return $true }
		Start-Sleep -Milliseconds 500
	}
	return $false
}

function Start-GameProcess([hashtable]$variables)
{
	$variables['S3AIR_CHECKS'] = '1'
	return Start-CheckProcess $exe $game $variables
}

function Start-CheckProcess([string]$executable, [string]$workingDirectory, [hashtable]$variables)
{
	$previous = @{}
	try
	{
		foreach ($key in $variables.Keys)
		{
			$previous[$key] = Get-Item -LiteralPath "Env:$key" -ErrorAction SilentlyContinue
			Set-Item -LiteralPath "Env:$key" -Value ([string]$variables[$key])
		}
		$process = Start-Process -FilePath $executable -WorkingDirectory $workingDirectory -PassThru
	}
	finally
	{
		foreach ($key in $previous.Keys)
		{
			if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction SilentlyContinue }
			else { Set-Item -LiteralPath "Env:$key" -Value $previous[$key].Value }
		}
	}
	[void]$startedProcesses.Add($process)
	return $process
}

function Stop-StartedProcesses
{
	foreach ($process in $startedProcesses)
	{
		if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
	}
	$startedProcesses.Clear()
	Start-Sleep -Milliseconds 800
}

function Assert-NoGameRunning
{
	if (Get-Process -Name "Sonic3AIR" -ErrorAction SilentlyContinue)
	{
		throw "Sonic 3 A.I.R. is still running. Close it first, the checks start and stop their own game windows."
	}
}

function Set-ActiveMods([string[]]$mods)
{
	$items = ($mods | ForEach-Object { '"' + $_ + '"' }) -join ", "
	$json = "{`n`t`"ActiveMods`" : [" + $items + "],`n`t`"UseLegacyLoading`" : false`n}"
	Set-Content -Path (Join-Path $appdata "mods\active-mods.json") -Value $json -Encoding utf8
}

function Get-TextHash([string]$text)
{
	$sha = [Security.Cryptography.SHA256]::Create()
	return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace("-", "")
}

function Get-FileHashHex([string]$path)
{
	return (Get-FileHash -Path $path -Algorithm SHA256).Hash
}

function Get-EntryHashHex($entry)
{
	$stream = $entry.Open()
	try
	{
		$sha = [Security.Cryptography.SHA256]::Create()
		return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace("-", "")
	}
	finally
	{
		$stream.Dispose()
	}
}

function Get-EntryText($entry)
{
	$stream = $entry.Open()
	try
	{
		$reader = New-Object IO.StreamReader($stream)
		return $reader.ReadToEnd()
	}
	finally
	{
		$stream.Dispose()
	}
}

function New-SessionCode
{
	# A 12 digit session ID (never starting with 0) plus one Damm check digit, written "XXXX-XXXX-XXXXX" as the game's NetplayCodes::makeSessionCode does
	$table = @(
		@(0,3,1,7,5,9,8,6,4,2), @(7,0,9,2,1,5,4,8,6,3), @(4,2,0,6,8,7,1,3,5,9), @(1,7,5,0,9,8,3,4,2,6), @(6,1,2,3,0,4,5,9,7,8),
		@(3,6,7,4,2,0,9,5,8,1), @(5,8,6,9,7,2,0,1,3,4), @(8,9,4,5,3,6,2,0,1,7), @(9,4,3,8,6,1,7,2,0,5), @(2,5,8,1,4,3,6,7,9,0))
	$digits = (1 + (Get-Random -Maximum 9)).ToString() + ((1..11 | ForEach-Object { Get-Random -Maximum 10 }) -join '')
	$interim = 0
	foreach ($c in $digits.ToCharArray()) { $interim = $table[$interim][[int]$c - 48] }
	$full = $digits + $interim.ToString()
	return $full.Substring(0, 4) + '-' + $full.Substring(4, 4) + '-' + $full.Substring(8)
}

function New-Secret
{
	# A random 30 bit join secret as 8 hexadecimal digits (developer test modes hostdirect: and joindirect:)
	return ('{0:x8}' -f (Get-Random -Minimum 1 -Maximum 0x3fffffff))
}

function Get-NetLog([string]$suffix)
{
	return Read-SharedText (Join-Path $appdata ("logfile" + $suffix + ".txt"))
}

function Get-OnlineLines
{
	$text = (Read-SharedText $onlineHostLog) + "`n" + (Read-SharedText $onlineFriendLog)
	return @($text -split "`r?`n" | Where-Object { $_ -match '^\[(host|friend)\]' })
}

function Get-FriendFps
{
	# Only the lines from inside the game (state 5); the lines before are the join itself
	$lines = @(Get-OnlineLines | Where-Object { $_ -match '^\[friend\].* state=5 ' })
	$values = @()
	for ($i = 2; $i -lt $lines.Count; $i++)		# The first seconds in the game are skipped as well
	{
		$match = [regex]::Match($lines[$i], 'fps=([\d.]+)')
		if ($match.Success) { $values += [double]$match.Groups[1].Value }
	}
	return $values
}

function Get-FriendRepairs
{
	$max = 0
	foreach ($line in @(Get-OnlineLines | Where-Object { $_ -match '^\[friend\]' }))
	{
		$match = [regex]::Match($line, 'repairs=(\d+)')
		if ($match.Success -and [int]$match.Groups[1].Value -gt $max) { $max = [int]$match.Groups[1].Value }
	}
	return $max
}

function Save-RunLogs([string]$tag)
{
	# The logs of the last run stay next to the report, so a failed check can be looked into afterwards
	$logsFolder = Join-Path $checksDir "last_logs"
	New-Item -ItemType Directory -Path $logsFolder -Force | Out-Null
	if (Test-Path $friendLogFile) { Copy-Item $friendLogFile (Join-Path $logsFolder ($tag + "-logfile_friend.txt")) -Force }
	if (Test-Path $hostLogFile) { Copy-Item $hostLogFile (Join-Path $logsFolder ($tag + "-logfile_host.txt")) -Force }
	if (Test-Path $onlineLog) { Copy-Item $onlineLog (Join-Path $logsFolder ($tag + "-online_log.txt")) -Force }
	if (Test-Path $onlineHostLog) { Copy-Item $onlineHostLog (Join-Path $logsFolder ($tag + '-online_log_host.txt')) -Force }
	if (Test-Path $onlineFriendLog) { Copy-Item $onlineFriendLog (Join-Path $logsFolder ($tag + '-online_log_friend.txt')) -Force }
}

# Screenshots of the game window (the picture is checked by reading the PNG files in checks\last_logs)
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class GameWindowCapture
{
	[StructLayout(LayoutKind.Sequential)]
	public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
	[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
	[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
	[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
}
"@

# The whole screen (for error windows, which are separate windows of their own)
function Save-ScreenPicture([string]$path)
{
	$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
	$bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
	$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
	$graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bitmap.Size)
	$bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
	$graphics.Dispose()
	$bitmap.Dispose()
}

function Save-GameScreenshot([System.Diagnostics.Process]$process, [string]$path)
{
	$process.Refresh()
	$handle = $process.MainWindowHandle
	if ($handle -eq [IntPtr]::Zero) { return $false }
	[void][GameWindowCapture]::SetForegroundWindow($handle)
	Start-Sleep -Milliseconds 400
	# The picture is a copy of that part of the screen: only when the game window really is in front (otherwise it would show another program, e.g. the player's own windows)
	if ([GameWindowCapture]::GetForegroundWindow() -ne $handle) { return $false }
	$rect = New-Object GameWindowCapture+RECT
	[void][GameWindowCapture]::GetWindowRect($handle, [ref]$rect)
	$width = $rect.Right - $rect.Left
	$height = $rect.Bottom - $rect.Top
	if ($width -le 0 -or $height -le 0) { return $false }
	$bitmap = New-Object System.Drawing.Bitmap $width, $height
	$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
	$graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $bitmap.Size)
	$bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
	$graphics.Dispose()
	$bitmap.Dispose()
	return $true
}

function Wants([string]$stage)
{
	# The online stages need the stable online fork. In a default run (no -EngineRoot) they are not run against the legacy test engine
	# (its join codes, handshake and lobby differ, so every one of them would fail for that reason alone); they run in a child run
	# against the stable fork after the local stages (see "Online stages" below) and their results are merged into this report.
	if ($delegatedOnlineStages -contains $stage) { return $false }
	return ($Only.Count -eq 0) -or ($Only -contains $stage)
}

function Invoke-OnlineJoin([string]$code, [hashtable]$extraVariables, [int]$secondsAfterJoin, [string]$tag)
{
	# Host and friend on this computer, joined only by the code (the same network path as two laptops on one network)
	Set-ActiveMods @('DropInCoop')
	Stop-StartedProcesses
	Remove-Item $onlineLog -ErrorAction SilentlyContinue
	Remove-Item $onlineHostLog, $onlineFriendLog -ErrorAction SilentlyContinue
	Remove-Item $hostLogFile -ErrorAction SilentlyContinue
	Remove-Item $friendLogFile -ErrorAction SilentlyContinue

	$hostVariables = @{}
	$friendVariables = @{}
	foreach ($key in $extraVariables.Keys) { $hostVariables[$key] = $extraVariables[$key]; $friendVariables[$key] = $extraVariables[$key] }
	$hostVariables["S3AIR_NETPLAY"] = "hostlan:" + $code
	$friendVariables["S3AIR_NETPLAY"] = "joinlan:" + $code
	$hostVariables["S3AIR_LOGNAME"] = "_host"
	$friendVariables["S3AIR_LOGNAME"] = "_friend"

	[void](Start-GameProcess $hostVariables)
	Start-Sleep -Seconds 10
	[void](Start-GameProcess $friendVariables)

	$reached = Wait-Until { (@(Get-OnlineLines | Where-Object { $_ -match '^\[friend\].* state=5 ' })).Count -gt 0 } 90
	if ($reached) { Start-Sleep -Seconds $secondsAfterJoin }

	$logText = (Read-SharedText $friendLogFile) + "`n" + (Read-SharedText $hostLogFile)
	$lines = Get-OnlineLines
	Stop-StartedProcesses
	Set-Content -Path $onlineLog -Value $lines -Encoding utf8
	Save-RunLogs $tag
	return [pscustomobject]@{ Reached = $reached; Log = $logText; Lines = $lines }
}

# ---------------------------------------------------------------------------------------------------------------
# Start

Write-Host ""
Write-Host "Sonic 3 A.I.R. Drop-In Co-op: automated checks" -ForegroundColor White
Write-Host ("Project: " + $root)
Write-Host ""

try
{
	Assert-NoGameRunning
	if (Test-Path -LiteralPath $testHooksMarker) { Remove-Item -LiteralPath $testHooksMarker -Force }		# Left behind by an interrupted run
	if (Test-Path -LiteralPath $recoveryPath) {
		$recovery = Get-Content -Raw -LiteralPath $recoveryPath | ConvertFrom-Json
		[IO.File]::WriteAllText((Join-Path $game 'config.json'), $recovery.Config)
		$modsRecoveryPath = Join-Path $appdata 'mods\active-mods.json'
		if ($recovery.HadMods) { [IO.File]::WriteAllText($modsRecoveryPath, $recovery.Mods) }
		elseif (Test-Path -LiteralPath $modsRecoveryPath) { Remove-Item -LiteralPath $modsRecoveryPath -Force }
		Remove-Item -LiteralPath $recoveryPath -Force
		Write-Host 'Recovered player configuration from an interrupted check run.'
	}

	if ($Build)
	{
		Write-Step "Building the engine (this takes a few minutes)..."
		& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sourceRoot "build_game.ps1") *> (Join-Path $sourceRoot "build_game.log")
		if ((Read-SharedText (Join-Path $sourceRoot 'build_game.log')) -notmatch '(?m)^exit=0\s*$') {
			throw 'Engine build failed. See sonic3air_source/build_game.log; no package or game checks will be run.'
		}
	}
	if ($Build -or $Package)
	{
		Write-Step "Building the release package..."
		& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "make_package.ps1")
	}

	if (-not $RuntimeOnly)
	{
	# -----------------------------------------------------------------------------------------------------------
	Write-Step "A. Build and package (static)"

	$buildLog = Join-Path $pkgRoot "build_game.log"
	if (-not (Test-Path -LiteralPath $buildLog)) { $buildLog = Join-Path $checksDir "stable-build.log" }
	$buildLogText = Read-SharedText $buildLog
	$buildSucceeded = ($buildLogText -match "exit=0") -or (($buildLogText -match "Sonic3AIR\.exe") -and ($buildLogText -notmatch "(?i)error"))
	$sourceFiles = @(Get-ChildItem -Path (Join-Path $pkgRoot "Oxygen\oxygenengine\source"), (Join-Path $pkgRoot "Oxygen\sonic3air\source") -Recurse -Include *.cpp, *.h -File)
	$newestSource = ($sourceFiles | Measure-Object -Property LastWriteTime -Maximum).Maximum
	$exeExists = Test-Path $pkgExe
	$exeTime = if ($exeExists) { (Get-Item $pkgExe).LastWriteTime } else { [DateTime]::MinValue }
	Add-Result "A1" "Engine is built from the current C++ source" ($exeExists -and $buildSucceeded -and ($exeTime -ge $newestSource)) `
		("build log ok: " + $buildSucceeded + ", exe newer than newest source file: " + ($exeTime -ge $newestSource) + " (run with -Build if not)")

	if (-not (Test-Path $zipPath))
	{
		Add-Result "A2" "Release package exists" $false "Sonic3Airnet.zip is missing (run with -Package)"
	}
	else
	{
		$zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
		try
		{
			$entries = @{}
			foreach ($entry in $zip.Entries) { $entries[$entry.FullName.Replace('\', '/')] = $entry }
			$prefix = "Sonic3Airnet/"
			Add-Result "A2" "Release package exists and can be opened" $true ("" + $entries.Count + " files")

			$packagedExe = $entries[$prefix + "Sonic3AIR.exe"]
			$exeMatches = ($null -ne $packagedExe) -and $exeExists -and ((Get-EntryHashHex $packagedExe) -eq (Get-FileHashHex $pkgExe))
			Add-Result "A3" "Packaged engine is the same file as the build" $exeMatches ""

			$missingScripts = @()
			$scriptFiles = @(Get-ChildItem -Path $pkgScripts -Recurse -File)
			foreach ($file in $scriptFiles)
			{
				$relative = $file.FullName.Substring($pkgScripts.Length + 1).Replace('\', '/')
				$entry = $entries[$prefix + "scripts/" + $relative]
				if ($null -eq $entry -or (Get-EntryHashHex $entry) -ne (Get-FileHashHex $file.FullName)) { $missingScripts += $relative }
			}
			$packagedScriptCount = @($entries.Keys | Where-Object { $_.StartsWith($prefix + "scripts/") }).Count
			Add-Result "A4" "Packaged game scripts are the current scripts" (($missingScripts.Count -eq 0) -and ($packagedScriptCount -eq $scriptFiles.Count)) `
				("" + $scriptFiles.Count + " files, " + $missingScripts.Count + " differ, " + $packagedScriptCount + " packaged")

			$missingMod = @()
			$modFiles = @(Get-ChildItem -Path $sourceMod -Recurse -File)
			foreach ($file in $modFiles)
			{
				$relative = $file.FullName.Substring($sourceMod.Length + 1).Replace('\', '/')
				$entry = $entries[$prefix + "bundled_mods/DropInCoop/" + $relative]
				if ($null -eq $entry -or (Get-EntryHashHex $entry) -ne (Get-FileHashHex $file.FullName)) { $missingMod += $relative }
			}
			Add-Result "A5" "Packaged co-op mod is the current DropInCoop" ($missingMod.Count -eq 0) ("" + $modFiles.Count + " files, " + $missingMod.Count + " differ")

			$cacheEntries = @($entries.Keys | Where-Object { $_ -match '/saves/|scripts\.bin$|/states/' })
			Add-Result "A6" "No saves, script caches or save states in the package" ($cacheEntries.Count -eq 0) ($cacheEntries -join ", ")

			$romLike = @($entries.Values | Where-Object { $_.FullName -match '(?i)sonic_knuckles|sonic_3_and|\.(md|gen|smd)$' -or (($_.FullName -match '\.bin$') -and ($_.Length -gt 512KB)) })
			$engineDataOk = ($null -ne $entries[$prefix + "data/oxygen_icon.png"]) -and ($null -ne $entries[$prefix + "data/shader"] -or @($entries.Keys | Where-Object { $_ -like ($prefix + "data/shader/*") }).Count -gt 0)
			Add-Result "A11" "Package contains the engine data the game needs at start" $engineDataOk "data/oxygen_icon.png and data/shader must be present"
			Add-Result "A7" "No game ROM in the package" ($romLike.Count -eq 0) (($romLike | ForEach-Object { $_.FullName }) -join ", ")

			$configEntry = $entries[$prefix + "config.json"]
			$configText = if ($configEntry) { Get-EntryText $configEntry } else { "" }
			$configOk = ($configText -match '"StartPhase": "2"') -and -not ($configText -match '(?m)^\s*"LoadSaveState"') -and -not ($configText -match '(?m)^\s*"LoadLevel"')
			Add-Result "A8" "Packaged config starts the normal way (no test start)" $configOk ""

			$readmeEntry = $entries[$prefix + "README_ONLINE.txt"]
			$readmeText = if ($readmeEntry) { Get-EntryText $readmeEntry } else { "" }
			$readmeOk = ($readmeText -match "Host \(works anywhere\)") -and ($readmeText -match "online_log\.txt")
			Add-Result "A9" "Readme explains the join code and the log file" $readmeOk ""

			$testLeftovers = @($entries.Keys | Where-Object { $_ -match 'ChecksHarness|ActHarness|BossHarness|TeleportHarness|PartyHarness|NetPartyHarness|CharPickHarness|BSMultiHarness|ExtraSlotTestMod|_devtools|DropInTest' })
			Add-Result "A10" "No developer test mods in the package" ($testLeftovers.Count -eq 0) ($testLeftovers -join ", ")

				$markerEntries = @($entries.Keys | Where-Object { $_ -match '(?i)testhooks\.enabled' })
				Add-Result "A12" "The package does not contain the developer test-hooks marker file" ($markerEntries.Count -eq 0) ($markerEntries -join ", ")

				$labelCommonEntry = $entries[$prefix + "bundled_mods/DropInCoop/scripts/common.lemon"]
				$labelCommonText = if ($labelCommonEntry) { Get-EntryText $labelCommonEntry } else { "" }
				Add-Result "A15" "Package: DropIn.drawPlayerLabel takes signed positions (a label partly off the left edge keeps its negative x in the stock-engine fallback instead of becoming 65xxx)" ($labelCommonText -match 'function\s+void\s+DropIn\.drawPlayerLabel\(u8 slot, s16 x, s16 y,') "bundled_mods/DropInCoop/scripts/common.lemon"
		}
		finally
		{
			$zip.Dispose()
		}
	}

	# -----------------------------------------------------------------------------------------------------------
	Write-Step "B. Scripts (static)"

	$modScripts = @(Get-ChildItem -Path (Join-Path $sourceMod "scripts") -Filter *.lemon -File)
	$unbalanced = @()
	foreach ($file in $modScripts)
	{
		# Strings and comments are removed first, so that brackets inside them do not count
		$text = Get-Content $file.FullName -Raw
		$text = [regex]::Replace($text, '"(?:\\.|[^"\\\r\n])*"', '""')
		$text = [regex]::Replace($text, '(?s)/\*.*?\*/', '')
		$text = [regex]::Replace($text, '//[^\r\n]*', '')
		$parens = ($text.ToCharArray() | Where-Object { $_ -eq '(' }).Count - ($text.ToCharArray() | Where-Object { $_ -eq ')' }).Count
		$braces = ($text.ToCharArray() | Where-Object { $_ -eq '{' }).Count - ($text.ToCharArray() | Where-Object { $_ -eq '}' }).Count
		if ($parens -ne 0 -or $braces -ne 0) { $unbalanced += ($file.Name + " (parentheses " + $parens + ", braces " + $braces + ")") }
	}
	Add-Result "B1" "Co-op scripts have balanced brackets" ($unbalanced.Count -eq 0) ($unbalanced -join "; ")

	$hookHits = @(Select-String -Path (Join-Path $sourceMod "scripts\*.lemon") -Pattern 'test\.frame|S3AIR_|Checks\.report' | ForEach-Object { $_.Filename + ":" + $_.LineNumber })
	Add-Result "B2" "Co-op scripts contain no test hooks" ($hookHits.Count -eq 0) ($hookHits -join ", ")
	# Static guard: the browser-only WebRTC bridge (DirectLink.h) must not reach the Windows / Android builds
	$directLinkOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "lint_directlink_guard.ps1") 2>&1 | ForEach-Object { "$_" })
	Add-Result "B5" "Browser-only WebRTC code stays behind __EMSCRIPTEN__ (lint_directlink_guard.ps1)" ($LASTEXITCODE -eq 0) (($directLinkOut | Select-Object -Last 1) -join "")
	# Static guard: one animation-frame loop, worker ticks for a hidden tab, no focus pause of an online game, the away packet only in the browser build
	$hiddenTabOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "lint_hidden_tab_guard.ps1") 2>&1 | ForEach-Object { "$_" })
	Add-Result "B6" "Hidden-tab rules of the browser build hold (lint_hidden_tab_guard.ps1)" ($LASTEXITCODE -eq 0) (($hiddenTabOut | Select-Object -Last 1) -join "")
	# Static guard: a button that opens a folder works on every platform that shows it (file manager, or the game's own file browser, or no button)
	$openFolderOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "lint_open_folder_guard.ps1") 2>&1 | ForEach-Object { "$_" })
	Add-Result "B7" "Open-folder buttons are never dead on a platform without a file manager (lint_open_folder_guard.ps1)" ($LASTEXITCODE -eq 0) (($openFolderOut | Select-Object -Last 1) -join "")
	# The publish tooling for the public page: the leak guard must catch every kind of leak (made-up names, text and binary files) and the publish script must refuse what it has to refuse (neither pushes anything)
	$leakGuardOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "web_leak_guard.ps1") -SelfTest 2>&1 | ForEach-Object { "$_" })
	Add-Result "B8" "The leak guard for the published web build catches user name, folders, e-mail, token, ROM and save data in text and binary files (web_leak_guard.ps1 -SelfTest)" ($LASTEXITCODE -eq 0) (($leakGuardOut | Select-Object -Last 1) -join "")
	$publishOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $checksDir "publish_pages.ps1") -SelfTest 2>&1 | ForEach-Object { "$_" })
	Add-Result "B9" "The Pages publish script refuses a leaking tree, a wrong branch, a dirty tree or a stale build, and its dry run pushes nothing (publish_pages.ps1 -SelfTest)" ($LASTEXITCODE -eq 0) (($publishOut | Select-Object -Last 1) -join "")
	# The private memory areas of the mod (speed caps and scratch space of players 2, 3 and 4) must not overlap: two characters that share them would corrupt each other
	$modSource = (@($modScripts | ForEach-Object { Get-Content -Raw $_.FullName }) -join "`n")
	$constants = @{}
	foreach ($m in [regex]::Matches($modSource, '(?m)^constant\s+u32\s+DropIn\.(\w+)\s*=\s*(0x[0-9a-fA-F]+)')) { $constants[$m.Groups[1].Value] = [Convert]::ToUInt32($m.Groups[2].Value.Substring(2), 16) }
	$regions = @()
	$missing = @()
	foreach ($name in @('PARTY_SPEED3', 'PARTY_SPEED4', 'P2_SPEED')) { if ($constants.ContainsKey($name) -and $constants.ContainsKey('SPEED_SIZE')) { $regions += [pscustomobject]@{ Name = $name; Start = [uint32]$constants[$name]; End = [uint32]($constants[$name] + $constants['SPEED_SIZE']) } } else { $missing += $name } }
	foreach ($name in @('PARTY_SCRATCH3', 'PARTY_SCRATCH4', 'P2_SCRATCH')) { if ($constants.ContainsKey($name) -and $constants.ContainsKey('SCRATCH_SIZE')) { $regions += [pscustomobject]@{ Name = $name; Start = [uint32]$constants[$name]; End = [uint32]($constants[$name] + $constants['SCRATCH_SIZE']) } } else { $missing += $name } }
	$overlaps = @()
	for ($i = 0; $i -lt $regions.Count; $i++) { for ($j = $i + 1; $j -lt $regions.Count; $j++) { if ($regions[$i].Start -lt $regions[$j].End -and $regions[$j].Start -lt $regions[$i].End) { $overlaps += ($regions[$i].Name + '/' + $regions[$j].Name) } } }
	Add-Result "B4" "Co-op scripts: the private speed-cap and scratch areas of players 2, 3 and 4 are all declared (with their sizes) and do not overlap" (($missing.Count -eq 0) -and ($overlaps.Count -eq 0) -and ($regions.Count -eq 6)) ("missing: " + ($missing -join ', ') + "; overlapping: " + ($overlaps -join ', '))
	$signatures = @{}
	foreach ($file in $modScripts) {
		foreach ($definition in [regex]::Matches((Get-Content -Raw $file.FullName), '(?m)^function\s+\w+\s+([\w.]+)\(([^)]*)\)')) {
			$types = @($definition.Groups[2].Value -split ',' | ForEach-Object { ($_.Trim() -split '\s+')[0] }) -join ','
			$key = $definition.Groups[1].Value + '(' + $types + ')'
			if (-not $signatures.ContainsKey($key)) { $signatures[$key] = @() }
			$signatures[$key] += $file.Name
		}
	}
	$duplicates = @($signatures.Keys | Where-Object { $signatures[$_].Count -gt 1 })
	Add-Result 'B3' 'Each mod override has exactly one implementation per signature' ($duplicates.Count -eq 0) ($duplicates -join ', ')
	}
	else
	{
		Write-Host "Runtime-only audit: static package and source checks skipped; using $game" -ForegroundColor DarkGray
	}

	# -----------------------------------------------------------------------------------------------------------
	if (-not (Test-Path $exe))
	{
		throw "No engine build found. Run checks\run_checks.bat -Build first."
	}

	# Make sure the game uses the current co-op mod: the game installs the copy from its own folder at each start
	$binMod = Join-Path $bin "bundled_mods\DropInCoop"
	if (Test-Path $binMod) { Remove-Item $binMod -Recurse -Force }
	New-Item -ItemType Directory -Path (Split-Path $binMod) -Force | Out-Null
	Copy-Item $sourceMod $binMod -Recurse

	# The engine installs bundled mods from the folder "bundled_mods" of the directory it is STARTED in (here: the source tree's game folder), not from the
	# build folder above, so the copy in the mods folder is brought up to date here. Without this a check that needs a new mod script runs against an old copy
	# (found with stage K: the harness could not find a function that only the new script defines).
	$installedMod = Join-Path $appdata 'mods\DropInCoop'
	# The installed copy may be the player's own (edited, or newer than the repository): it is never overwritten without a copy. When it differs from the source, the whole
	# folder is first copied to "<appdata>\mods_backup\DropInCoop_<time>" (outside the mods folder, so the game does not load it; the newest 3 are kept).
	function Get-TreeSignature([string]$folder)
	{
		if (-not (Test-Path -LiteralPath $folder)) { return '' }
		$sha = [System.Security.Cryptography.SHA256]::Create()
		$lines = foreach ($file in (Get-ChildItem -LiteralPath $folder -Recurse -File | Sort-Object FullName))
		{
			$stream = [System.IO.File]::OpenRead($file.FullName)
			try { $hash = [BitConverter]::ToString($sha.ComputeHash($stream)) } finally { $stream.Dispose() }
			($file.FullName.Substring($folder.TrimEnd('\').Length).ToLowerInvariant() + '=' + $hash)
		}
		return ($lines -join "`n")
	}
	if ((Test-Path -LiteralPath $installedMod) -and (@(Get-ChildItem -LiteralPath $installedMod -Recurse -File).Count -gt 0) -and ((Get-TreeSignature $installedMod) -ne (Get-TreeSignature $sourceMod)))
	{
		$backupRoot = Join-Path $appdata 'mods_backup'
		New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
		$backupFolder = Join-Path $backupRoot ('DropInCoop_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
		Copy-Item -LiteralPath $installedMod -Destination $backupFolder -Recurse
		Write-Host "The installed co-op mod differed from the source: a copy was saved to $backupFolder" -ForegroundColor Yellow
		@(Get-ChildItem -LiteralPath $backupRoot -Directory -Filter 'DropInCoop_*' | Sort-Object Name -Descending | Select-Object -Skip 3) | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
	}
	New-Item -ItemType Directory -Path $installedMod -Force | Out-Null
	& robocopy $sourceMod $installedMod /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
	if ($LASTEXITCODE -ge 8) { throw "Could not update the installed co-op mod from the source (robocopy exit code $LASTEXITCODE)" }

	# The engine loads the compiled script cache (saves\scripts.bin) when only its core hash matches, even if the game scripts were edited since: a check would then
	# run against OLD game scripts without any message (found with stage J: the first offline "no change" comparison ran against the unmodified scripts).
	# The cache is only a cache (the engine writes it again after compiling from source), so it is removed when a script is newer than it.
	$scriptCache = Join-Path $game 'saves\scripts.bin'
	if (Test-Path -LiteralPath $scriptCache)
	{
		$newestScript = (Get-ChildItem -Path $sourceScripts -Recurse -Filter *.lemon -File | Measure-Object -Property LastWriteTime -Maximum).Maximum
		if ($newestScript -gt (Get-Item -LiteralPath $scriptCache).LastWriteTime)
		{
			Remove-Item -LiteralPath $scriptCache -Force
			Write-Host 'The compiled script cache was older than the game scripts and was removed (the engine builds it again).' -ForegroundColor Yellow
		}
	}

	# Save the player's own setup, the checks change it and put it back afterwards
	$savedMods = Join-Path $appdata "mods\active-mods.json"
	$savedModsText = if (Test-Path $savedMods) { Read-SharedText $savedMods } else { $null }
	$savedConfigText = Read-SharedText (Join-Path $game "config.json")
	$configPath = Join-Path $game "config.json"
	@{ Config=$savedConfigText; Mods=$savedModsText; HadMods=($null -ne $savedModsText) } | ConvertTo-Json | Set-Content -LiteralPath $recoveryPath -Encoding utf8
	Set-Content -LiteralPath $testHooksMarker -Value 'Developer test hooks are enabled while a check run is active. Created and removed by checks\run_checks.ps1.' -Encoding ascii

	try
	{
		if (-not $RuntimeOnly)
		{
		# -------------------------------------------------------------------------------------------------------
		Write-Step "C. Engine self test (join codes)"

		Set-ActiveMods @("DropInCoop")
		if (Test-Path $selfTestFile) { Remove-Item $selfTestFile -Force }
		[void](Start-GameProcess @{ "S3AIR_SELFTEST" = "1" })
		$finished = Wait-Until { (Read-SharedText $selfTestFile) -match "SELFTEST COMPLETE" } 90
		Stop-StartedProcesses
		if (-not $finished)
		{
			Add-Result "C1" "Engine self test ran" $false "no result file after 90 seconds"
		}
		else
		{
			$selfLines = @((Read-SharedText $selfTestFile) -split "`r?`n" | Where-Object { $_ -match '^(PASS|FAIL) ' })
			$selfNumber = 0
			foreach ($line in $selfLines)
			{
				$selfNumber++
				$passed = $line.StartsWith("PASS ")
				$text = $line.Substring(5)
				Add-Result ("C" + $selfNumber) $text.Split(":")[0] $passed $(if ($text.Contains(":")) { $text.Substring($text.IndexOf(":") + 1).Trim() } else { "" })
			}
			if ($selfLines.Count -eq 0) { Add-Result "C1" "Engine self test produced results" $false "" }
		}
		}
		else
		{
			Write-Host 'Stable fork runtime mode: engine self-test hook not present in this upstream base; code-level tests run separately.' -ForegroundColor DarkGray
		}

		if ($Quick)
		{
			Write-Host ""
			Write-Host "Quick run: the game and online checks (L, U, D, E, F, M, N, R) were skipped." -ForegroundColor Yellow
		}
		else
		{
			# ---------------------------------------------------------------------------------------------------
			# ---------------------------------------------------------------------------------------------------
			if ($Only -contains "L")	# The lobby is part of the online fork only: run it with the stable engine, see run_online_backend_checks.ps1
			{
			Write-Step "L. Online lobby: a friend joins by the code and presses Ready, the host sees it"

			$lobby = Invoke-OnlineJoin (New-SessionCode) @{} 5 "L1"
			$hostSawReady = $lobby.Log -match "lobby: player 2 is in"
			$hostAllReady = -not ($lobby.Log -match "is ready|not ready")
			$friendSawLobby = $lobby.Log -match "lobby: you are slot 2"
			Add-Result "L1" "The friend joins and is in without pressing anything" ($lobby.Reached -and $hostSawReady) ("joined: " + $lobby.Reached + ", host saw ready: " + $hostSawReady)
			Add-Result "L2" "There is no Ready step: nothing in the host's log waits for one" $hostAllReady ""
			Add-Result "L3" "The friend receives the lobby list from the host" $friendSawLobby ""

			# The same through the lobby menu of the released package: two copies start at the main menu, one creates a lobby, one joins it with the code
			$lobbyDir = Join-Path ([IO.Path]::GetTempPath()) ("s3air_lobbycheck_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
			try
			{
				Stop-StartedProcesses
				Add-Type -AssemblyName System.IO.Compression.FileSystem
				Add-Type -AssemblyName System.Drawing
				[IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $lobbyDir)
				$lobbyExe = Get-ChildItem -LiteralPath $lobbyDir -Filter "Sonic3AIR.exe" -Recurse -File | Select-Object -First 1
				Set-ActiveMods @('DropInCoop')
				Remove-Item $hostLogFile, $friendLogFile -ErrorAction SilentlyContinue
				$uiCode = New-SessionCode

				function Start-LobbyInstance([hashtable]$vars)
				{
					# Use the engine allowed through the firewall, with the unzipped package's data.
					return Start-CheckProcess $exe $lobbyExe.DirectoryName $vars
				}
				Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class LobbyWin { [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r); [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint); [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; } }' -ErrorAction SilentlyContinue
				$uiHost = Start-LobbyInstance @{ "S3AIR_LOBBY_OPEN" = "hostlan"; "S3AIR_LOBBY_CODE" = $uiCode; "S3AIR_LOGNAME" = "_host" }
				Start-Sleep -Seconds 12
				$uiHost.Refresh(); [void][LobbyWin]::MoveWindow($uiHost.MainWindowHandle, 0, 0, 760, 480, $true)
				$uiFriend = Start-LobbyInstance @{ "S3AIR_LOBBY_OPEN" = "join"; "S3AIR_LOBBY_CODE" = $uiCode;; "S3AIR_LOGNAME" = "_friend" }
				Start-Sleep -Seconds 8
				$uiFriend.Refresh(); [void][LobbyWin]::MoveWindow($uiFriend.MainWindowHandle, 780, 0, 760, 480, $true)
				$uiReady = Wait-Until { (Read-SharedText $hostLogFile) -match "lobby: player 2 is in" } 90
				Start-Sleep -Seconds 4

				# Pictures of both lobby screens (of the windows, as a player sees them)
				Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class LobbyWin { [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r); [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint); [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; } }' -ErrorAction SilentlyContinue
				foreach ($pair in @(@($uiHost, "lobby-host.png"), @($uiFriend, "lobby-friend.png")))
				{
					try
					{
						$pair[0].Refresh()
						[void][GameWindowCapture]::SetForegroundWindow($pair[0].MainWindowHandle); Start-Sleep -Milliseconds 400
						if ([GameWindowCapture]::GetForegroundWindow() -ne $pair[0].MainWindowHandle) { continue }		# a copy of the screen: only while the game window is in front (never another program)
						$rect = New-Object LobbyWin+RECT
						[void][LobbyWin]::GetWindowRect($pair[0].MainWindowHandle, [ref]$rect)
						$bitmap = New-Object System.Drawing.Bitmap ($rect.R - $rect.L), ($rect.B - $rect.T)
						$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
						$graphics.CopyFromScreen($rect.L, $rect.T, 0, 0, $bitmap.Size)
						$bitmap.Save((Join-Path (Join-Path $checksDir "last_logs") $pair[1]))
						$graphics.Dispose(); $bitmap.Dispose()
					}
					catch { }
				}

				$uiHostLog = Read-SharedText $hostLogFile
				$uiFriendLog = Read-SharedText $friendLogFile
				Add-Result "L4" "Through the lobby menu: the friend joins the host's lobby with the code" (($uiHostLog -match "lobby: player 2 is in") -and ($uiFriendLog -match "lobby: you are slot 2")) ""
				Add-Result "L5" "Through the lobby menu: the friend counts as in right away" $uiReady ""
			}
			catch
			{
				Add-Result "L4" "Through the lobby menu: the friend joins the host's lobby with the code" $false $_.Exception.Message
			}
			finally
			{
				Stop-StartedProcesses
				if ((Split-Path -Leaf $lobbyDir) -like "s3air_lobbycheck_*" -and (Test-Path -LiteralPath $lobbyDir)) { Remove-Item -LiteralPath $lobbyDir -Recurse -Force -ErrorAction SilentlyContinue }
			}
			}

			# ---------------------------------------------------------------------------------------------------
			if (($Only -contains 'L') -or ($Only -contains 'L2'))
			{
			Write-Step 'L2. Lobby features: names, ping, chat, input delay, reconnect to the slot, kick, start (host and two friends, one computer)'

			Set-ActiveMods @('DropInCoop')
			Stop-StartedProcesses
			$lastLogs = Join-Path $checksDir 'last_logs'
			New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
			$l2Code = New-SessionCode
			foreach ($suffix in @('_lhost', '_lf1', '_lf2')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
			Add-Type -AssemblyName System.Drawing
			Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class LobbyWin2 { [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r); [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; } }' -ErrorAction SilentlyContinue

			function Save-WindowPicture([System.Diagnostics.Process]$process, [string]$path, [System.Diagnostics.Process[]]$others)
			{
				# The other game windows are minimized for a moment, so that the one that is photographed is really in front
				foreach ($other in $others) { $other.Refresh(); [void][LobbyWin2]::ShowWindow($other.MainWindowHandle, 7) }
				Start-Sleep -Milliseconds 700
				$process.Refresh()
				[void][LobbyWin2]::ShowWindow($process.MainWindowHandle, 9)
				Start-Sleep -Milliseconds 700
				[void](Save-GameScreenshot $process $path)
				foreach ($other in $others) { [void][LobbyWin2]::ShowWindow($other.MainWindowHandle, 4) }
			}

			try
			{
				# The host: opens the lobby, sets a fixed input delay of 3 after a few seconds, kicks player 2 (slot index 1) after 45 seconds,
				# presses START GAME after 55 seconds (all counted from the moment the first friend is in)
				$l2Host = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $l2Code; 'S3AIR_LOGNAME' = '_lhost'; 'S3AIR_PLAYER_NAME' = 'Hosty'; 'S3AIR_LOBBY_AUTODELAY' = '3@8'; 'S3AIR_LOBBY_AUTOKICK' = '1@45'; 'S3AIR_LOBBY_AUTOSTART' = '55' }
				Start-Sleep -Seconds 14
				# Friend one: a normal name, says a quick message, then tries to flood the chat
				$l2F1 = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $l2Code; 'S3AIR_LOGNAME' = '_lf1'; 'S3AIR_PLAYER_NAME' = 'Friend One'; 'S3AIR_LOBBY_CHAT' = '5|'; 'S3AIR_LOBBY_CHAT_SPAM' = '1'; 'S3AIR_LOBBY_AUTORETRY' = '1' }
				$f1In = Wait-Until { (Get-NetLog '_lhost') -match 'a friend proved the code and is player 2' } 90
				Start-Sleep -Seconds 4
				# Friend two: a name full of forbidden characters and too long, writes a free text with markup, and loses its connection once
				$l2F2 = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $l2Code; 'S3AIR_LOGNAME' = '_lf2'; 'S3AIR_PLAYER_NAME' = 'Bad<Name>|XY 12345678901234'; 'S3AIR_LOBBY_CHAT' = '0|Hi <b>there</b> :)'; 'S3AIR_NETPLAY_LOBBY_DROP_TEST' = '1'; 'S3AIR_LOBBY_AUTORETRY' = '1' }
				$f2In = Wait-Until { (Get-NetLog '_lhost') -match 'a friend proved the code and is player 3' } 90
				$backInSlot = Wait-Until { (Get-NetLog '_lf2') -match 'reconnected to the lobby, back in player slot 3' } 90
				Start-Sleep -Seconds 4

				# Pictures of the host's and the second friend's lobby (names, ping, chat, input delay)
				Start-Sleep -Seconds 2
				Save-WindowPicture $l2Host (Join-Path $lastLogs 'L2-lobby-host.png') @($l2F1, $l2F2)
				Save-WindowPicture $l2F2 (Join-Path $lastLogs 'L2-lobby-friend2.png') @($l2Host, $l2F1)

				# The kick, then START GAME with the friend who is left
				$kicked = Wait-Until { (Get-NetLog '_lf1') -match 'Netplay failure: KICKED' } 120
				Start-Sleep -Seconds 2
				Save-WindowPicture $l2F1 (Join-Path $lastLogs 'L2-kicked-friend1.png') @($l2Host, $l2F2)
				$startedAtOnce = Wait-Until { (Get-NetLog '_lhost') -match 'Lobby: START GAME with 1 friend' } 120

				$hostText = Get-NetLog '_lhost'
				$f1Text = Get-NetLog '_lf1'
				$f2Text = Get-NetLog '_lf2'
				foreach ($pair in @(@('_lhost', 'L2-host'), @('_lf1', 'L2-friend1'), @('_lf2', 'L2-friend2'))) { Copy-Item (Join-Path $appdata ("logfile" + $pair[0] + ".txt")) (Join-Path $lastLogs ($pair[1] + '.txt')) -Force -ErrorAction SilentlyContinue }

				Add-Result 'L6' 'Both friends join the lobby' ($f1In -and $f2In) ("friend 1 in: $f1In, friend 2 in: $f2In")
				Add-Result 'L7' 'Player names: sent to the host, cleaned up (no markup, 12 letters at most), shown to everybody' (($hostText -match 'player 2 is called "Friend One"') -and ($hostText -match 'player 3 is called "BadNameXY 12"') -and ($f1Text -match 'names Hosty,Friend One,BadNameXY 12,') -and -not ($hostText -match 'is called "[^"]*[<>|]')) ('host knows: ' + (([regex]::Matches($hostText, 'player \d is called "[^"]*"') | ForEach-Object { $_.Value }) -join '; '))
				$pingLines = @([regex]::Matches($hostText, 'ping of player 2 \(Friend One\) is (\d+) ms') | ForEach-Object { [int]$_.Groups[1].Value })
				Add-Result 'L8' 'Ping: the host measures a round trip per friend, the friend gets its own number from the host' (($pingLines.Count -ge 1) -and (($pingLines | Measure-Object -Maximum).Maximum -lt 400) -and ($f1Text -match 'the host measured our ping: \d+ ms')) ('host samples (ms): ' + ($pingLines -join ','))
				$spamDropped = ([regex]::Matches($hostText, 'chat of player 2 dropped, too fast')).Count
				$p2Chats = ([regex]::Matches($hostText, 'chat, player 2 \(Friend One\): ')).Count
				Add-Result 'L9' 'Chat: a quick message and a free text arrive cleaned up for everybody; a flood from one player is dropped by the host' (($hostText -match 'chat, player 2 \(Friend One\): Good luck!') -and ($f1Text -match 'chat, player 2 \(Friend One\): Good luck!') -and ($hostText -match 'chat, player 3 \(BadNameXY 12\): Hi bthereb :\)') -and ($f2Text -match 'chat, player 3 \(BadNameXY 12\): Hi bthereb :\)') -and ($spamDropped -ge 4) -and ($p2Chats -le 3)) ("flood lines dropped: $spamDropped, accepted from player 2: $p2Chats")
				Add-Result 'L10' 'Input delay: the host sets 3 frames in the lobby, everybody sees it' (($hostText -match 'input delay setting is now 3 frames') -and ($f1Text -match 'input delay 3 frames') -and ($f2Text -match 'input delay 3 frames')) ''
				Add-Result 'L11' 'Reconnect: a friend whose connection drops comes back to the same player slot with its name' ($backInSlot -and ($f2Text -match 'automated check dropping the lobby connection') -and ($f2Text -match 'lost the lobby connection, trying to come back to player slot 3') -and ($hostText -match 'friend came back.*player slot 3') -and ([regex]::Matches($hostText, 'player 3 is called "BadNameXY 12"').Count -ge 2)) ("back in slot 3: $backInSlot")
				$retryRefused = (([regex]::Matches($f1Text, 'Netplay failure: KICKED')).Count -ge 2) -and ($hostText -match 'refused .* the host removed this player a moment ago')
				Add-Result 'L12' 'Kick: the host removes a player, who is told so (no Retry button) and cannot come back right away' ($kicked -and ($hostText -match 'kicked player 2 \(Friend One\)') -and ($f1Text -match 'showing the problem to the player \(KICKED\) without a Retry button') -and $retryRefused) ("told: $kicked, a retry a few seconds later was refused: $retryRefused")
				Add-Result 'L13' 'START GAME starts at once with whoever is in: no prompt, no countdown, nobody is left out' ($startedAtOnce -and -not ($f2Text -match 'Netplay failure')) ("started: $startedAtOnce")
			}
			catch
			{
				Add-Result 'L6' 'Lobby features run' $false $_.Exception.Message
			}
			finally
			{
				Stop-StartedProcesses
			}
			}

			# ---------------------------------------------------------------------------------------------------
			if (Wants 'W')
			{
			Write-Step 'W. Bad internet, simulated: a lag proxy between host and friend (200 ms round trip, 30 ms jitter, 3 percent loss), with and without input delay'

			Set-ActiveMods @('DropInCoop')
			$lastLogs = Join-Path $checksDir 'last_logs'
			New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
			$proxyScript = Join-Path $checksDir 'udp_lag_proxy.ps1'
			$wRtt = 200; $wJitter = 30; $wLoss = 3

			function Read-ProxyStats([string]$path)
			{
				$stats = @{}
				foreach ($line in @((Read-SharedText $path) -split "`r?`n")) { if ($line -match '^(\w+)=(.*)$') { $stats[$Matches[1]] = $Matches[2] } }
				return $stats
			}

			foreach ($run in @(@{ Id = 'W1'; Delay = '0'; Title = 'input delay off' }, @{ Id = 'W2'; Delay = 'auto'; Title = 'input delay Auto' }, @{ Id = 'W3'; Delay = '4'; Title = 'input delay fixed at 4 frames' }))
			{
				$tag = $run.Id
				try
				{
					Stop-StartedProcesses
					foreach ($suffix in @('_whost', '_wfriend')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")), (Join-Path $appdata ("online_log" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
					$statsPath = Join-Path $lastLogs ('W-proxy-' + $tag + '.txt')
					Remove-Item -LiteralPath $statsPath -ErrorAction SilentlyContinue
					$wSecret = New-Secret

					# The friend connects to the proxy port 28841; the proxy passes everything on to the host at 28840 (delayed, jittered, with loss)
					$proxyArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $proxyScript + '"'), '-ListenPort', '28841', '-TargetPort', '28840', '-RttMs', $wRtt, '-JitterMs', $wJitter, '-LossPercent', $wLoss, '-StatsFile', ('"' + $statsPath + '"'), '-Seed', '4242', '-Seconds', '400')
					$proxyProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $proxyArgs -PassThru -WindowStyle Hidden
					[void]$startedProcesses.Add($proxyProcess)
					[void](Wait-Until { (Read-SharedText $statsPath) -match 'uptime_s' } 30)

					$wHostP = Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostdirect:$wSecret"; 'S3AIR_LOGNAME' = '_whost'; 'S3AIR_NETPLAY_DELAY' = $run.Delay; 'S3AIR_NETPLAY_DELAYLOG' = '1'; 'S3AIR_CHARACTER' = $(if ($tag -eq 'W2') { 'knuckles' } else { '' }); 'S3AIR_PLAYER_NAME' = $(if ($tag -eq 'W2') { 'Hosty' } else { '' }) }
					Start-Sleep -Seconds 12
					$wFriendP = Start-GameProcess @{ 'S3AIR_NETPLAY' = ("joindirect:" + $wSecret + ":28841"); 'S3AIR_LOGNAME' = '_wfriend'; 'S3AIR_NETPLAY_TEST_INPUT' = '0x1'; 'S3AIR_NETPLAY_TEST_TOGGLE' = '1'; 'S3AIR_CHARACTER' = $(if ($tag -eq 'W2') { 'sonic' } else { '' }); 'S3AIR_PLAYER_NAME' = $(if ($tag -eq 'W2') { 'Laggy' } else { '' }) }
					$wReached = Wait-Until { (@((Read-SharedText (Join-Path $appdata 'online_log_wfriend.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* state=5 ' })).Count -gt 0 } 120
					if ($wReached) { Start-Sleep -Seconds 40 }
					if ($wReached -and $tag -eq 'W2')
					{
						# Pictures of the game screens: the labels under the screen show the players' names (the host is called Hosty, the friend keeps the default)
						Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class GameWin4 { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }' -ErrorAction SilentlyContinue
						foreach ($shot in @(@($wHostP, 'W-game-host.png', $wFriendP), @($wFriendP, 'W-game-friend.png', $wHostP)))
						{
							$shot[2].Refresh(); [void][GameWin4]::ShowWindow($shot[2].MainWindowHandle, 7); Start-Sleep -Milliseconds 700
							$shot[0].Refresh(); [void][GameWin4]::ShowWindow($shot[0].MainWindowHandle, 9); Start-Sleep -Milliseconds 700
							[void](Save-GameScreenshot $shot[0] (Join-Path $lastLogs $shot[1]))
							[void][GameWin4]::ShowWindow($shot[2].MainWindowHandle, 4)
						}
						Start-Sleep -Seconds 5
					}
					elseif ($wReached) { Start-Sleep -Seconds 5 }

					$wHostLog = Get-NetLog '_whost'
					$wFriendLog = Get-NetLog '_wfriend'
					$wFriendLines = @((Read-SharedText (Join-Path $appdata 'online_log_wfriend.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[friend\]' })
					$wHostLines = @((Read-SharedText (Join-Path $appdata 'online_log_whost.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[host\]' })
					Copy-Item (Join-Path $appdata 'logfile_whost.txt') (Join-Path $lastLogs ('W-' + $tag + '-host.txt')) -Force -ErrorAction SilentlyContinue
					Copy-Item (Join-Path $appdata 'logfile_wfriend.txt') (Join-Path $lastLogs ('W-' + $tag + '-friend.txt')) -Force -ErrorAction SilentlyContinue
					Set-Content -Path (Join-Path $lastLogs ('W-' + $tag + '-online-lines.txt')) -Value ($wHostLines + $wFriendLines) -Encoding utf8
					$stats = Read-ProxyStats $statsPath
					Stop-StartedProcesses

					# Friend: frames per second while in the game (the first samples are the join itself and skipped), repairs, sync progress
					$inGame = @($wFriendLines | Where-Object { $_ -match ' state=5 ' })
					$fpsValues = @()
					for ($i = 2; $i -lt $inGame.Count; $i++) { $m = [regex]::Match($inGame[$i], 'fps=([\d.]+)'); if ($m.Success) { $fpsValues += [double]$m.Groups[1].Value } }
					$fpsMin = if ($fpsValues.Count -gt 0) { ($fpsValues | Measure-Object -Minimum).Minimum } else { 0 }
					$fpsAvg = if ($fpsValues.Count -gt 0) { ($fpsValues | Measure-Object -Average).Average } else { 0 }
					$repairs = 0
					foreach ($line in $wFriendLines) { $m = [regex]::Match($line, 'repairs=(\d+)'); if ($m.Success -and [int]$m.Groups[1].Value -gt $repairs) { $repairs = [int]$m.Groups[1].Value } }
					$syncFrames = @($inGame | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
					$syncProgress = if ($syncFrames.Count -ge 2) { ($syncFrames | Measure-Object -Maximum).Maximum - ($syncFrames | Measure-Object -Minimum).Minimum } else { 0 }
					$aborted = $wFriendLog -match 'giving up|aborting' -or $wHostLog -match 'aborting'

					# Host: measured ping and input delay in its own online log
					$pings = @(); $delays = @()
					foreach ($line in $wHostLines) { $m = [regex]::Match($line, 'inputdelay=(\d+), ping=(-?\d+)'); if ($m.Success) { $delays += [int]$m.Groups[1].Value; if ([int]$m.Groups[2].Value -ge 0) { $pings += [int]$m.Groups[2].Value } } }
					$pingLast = if ($pings.Count -gt 0) { $pings[$pings.Count - 1] } else { -1 }
					$delayLast = if ($delays.Count -gt 0) { $delays[$delays.Count - 1] } else { -1 }

					$c2s = [int64]($stats['c2s_forwarded']); $s2c = [int64]($stats['s2c_forwarded']); $dropped = [int64]($stats['c2s_dropped']) + [int64]($stats['s2c_dropped'])
					$delayAvg = [double]($stats['delay_avg_ms'])
					$lossShare = if (($c2s + $s2c + $dropped) -gt 0) { 100.0 * $dropped / ($c2s + $s2c + $dropped) } else { 0 }

					Add-Result ($tag + 'a') ("Through the lag proxy ($($run.Title)): the friend joins and plays, no abort") ($wReached -and -not $aborted) ("in game: $wReached, aborted: $aborted")
					$userNameInLog = ($wFriendLog -match ('names [^\r\n]*' + [regex]::Escape($env:USERNAME)))
					Add-Result ($tag + 'h') ("Names in the lobby message: default is just Player (not the Windows user name) when none is set, the set names otherwise ($($run.Title))") (($wFriendLog -match $(if ($tag -eq 'W2') { 'names Hosty,Laggy,' } else { 'names Player,Player,' })) -and -not $userNameInLog) ("friend log names line: " + [regex]::Match($wFriendLog, 'names [^\r\n]*').Value)
					if ($tag -eq 'W2')
					{
						# A non-default pick through the lag proxy: the host plays Knuckles and the friend asks for Sonic. Both computers must log the same fixed characters
						$wPicksExpected = 'characters of this game: player 1 KNUCKLES, player 2 SONIC, player 3 KNUCKLES, player 4 SONIC'
						Add-Result 'W2i' 'A non-default pick through the lag proxy (host Knuckles, friend Sonic): the host and the friend log the same fixed characters for the game, and the checks above still hold' (($wHostLog -match $wPicksExpected) -and ($wFriendLog -match $wPicksExpected) -and ($wHostLog -match 'player 2 \(Laggy\) plays as SONIC')) ("host: " + [regex]::Match($wHostLog, 'characters of this game: [^\r\n]*').Value + " | friend: " + [regex]::Match($wFriendLog, 'characters of this game: [^\r\n]*').Value)
					}
					Add-Result ($tag + 'b') ("The traffic really went through the proxy with the set delay and loss ($($run.Title))") (($c2s -gt 500) -and ($s2c -gt 500) -and ($delayAvg -gt 85) -and ($delayAvg -lt 115) -and ($lossShare -gt 1.0) -and ($lossShare -lt 6.0)) ("friend to host $c2s datagrams, host to friend $s2c, dropped $dropped (" + [math]::Round($lossShare, 1) + " percent), average added one-way delay " + $delayAvg + " ms")
					Add-Result ($tag + 'c') ("Game stays in sync with 200 ms, jitter and loss ($($run.Title)): no repairs, the sync check keeps passing") (($repairs -eq 0) -and ($syncProgress -ge 600)) ("repairs: $repairs, sync check progressed by $syncProgress frames")
					Add-Result ($tag + 'd') ("Usable frame rate for the friend ($($run.Title)): lowest 30 fps or more, average 45 or more") (($fpsValues.Count -ge 4) -and ($fpsMin -ge 30) -and ($fpsAvg -ge 45)) ("samples: " + $fpsValues.Count + ", lowest " + [math]::Round($fpsMin, 1) + ", average " + [math]::Round($fpsAvg, 1))
					Add-Result ($tag + 'e') ("The host measured the round trip (about 200 ms) and warns about the high ping ($($run.Title))") (($pingLast -ge 150) -and ($pingLast -le 330) -and ($wHostLog -match 'WARNING player 2 .* has a high ping')) ("last measured ping: $pingLast ms")
					$delayOk = switch ($run.Delay) { '0' { ($delayLast -eq 0) -and (@($delays | Where-Object { $_ -ne 0 }).Count -eq 0) } 'auto' { ($delayLast -ge 4) -and ($delayLast -le 6) } default { ($delayLast -eq 4) } }
					Add-Result ($tag + 'f') ("Input delay in use is what was chosen ($($run.Title))") $delayOk ("host input delay samples: " + ($delays -join ','))

					# The delay is real: the friend's button changes every two seconds. The host logs when a change arrives and when it enters the game.
					# Each change must enter the game exactly as many frames later as the delay that was in effect.
					$rawChanges = @(); $usedChanges = @()
					foreach ($m in [regex]::Matches($wHostLog, 'Input delay log: frame (\d+) player 2 (raw|used) (\d+) delay (\d+)'))
					{
						$entry = [pscustomobject]@{ Frame = [int]$m.Groups[1].Value; Value = [int]$m.Groups[3].Value; Delay = [int]$m.Groups[4].Value }
						if ($m.Groups[2].Value -eq 'raw') { $rawChanges += $entry } else { $usedChanges += $entry }
					}
					$gaps = @()
					for ($i = 2; $i -lt [math]::Min($rawChanges.Count, $usedChanges.Count); $i++)
					{
						if ($rawChanges[$i].Value -eq $usedChanges[$i].Value -and $rawChanges[$i].Delay -eq $usedChanges[$i].Delay) { $gaps += ($usedChanges[$i].Frame - $rawChanges[$i].Frame) }
					}
					$expectedGap = switch ($run.Delay) { '0' { 0 } 'auto' { $delayLast } default { 4 } }
					$gapsOk = ($gaps.Count -ge 5) -and (@($gaps | Where-Object { $_ -ne $expectedGap }).Count -le 1)
					Add-Result ($tag + 'g') ("Each change of the friend's input reaches the game exactly $expectedGap frames after it reached the host ($($run.Title))") $gapsOk ("measured frame gaps: " + ($gaps -join ','))
				}
				catch
				{
					Add-Result ($tag + 'a') ("Lag proxy run ($($run.Title))") $false $_.Exception.Message
				}
				finally
				{
					Stop-StartedProcesses
				}
			}

			# The lobby screens through the proxy: the friend's ping is about 200 ms, the host sees it and is warned, everybody sees the input delay Auto picked
			$wTag = 'W4'
			try
			{
				Stop-StartedProcesses
				Add-Type -AssemblyName System.Drawing
				Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class LobbyWin3 { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }' -ErrorAction SilentlyContinue
				foreach ($suffix in @('_whost', '_wfriend')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")), (Join-Path $appdata ("online_log" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
				$statsPath = Join-Path $lastLogs 'W-proxy-W4.txt'
				Remove-Item -LiteralPath $statsPath -ErrorAction SilentlyContinue
				$wSecret = New-Secret
				$proxyArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $proxyScript + '"'), '-ListenPort', '28841', '-TargetPort', '28840', '-RttMs', $wRtt, '-JitterMs', $wJitter, '-LossPercent', $wLoss, '-StatsFile', ('"' + $statsPath + '"'), '-Seed', '4243', '-Seconds', '400')
				$proxyProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $proxyArgs -PassThru -WindowStyle Hidden
				[void]$startedProcesses.Add($proxyProcess)
				[void](Wait-Until { (Read-SharedText $statsPath) -match 'uptime_s' } 30)

				$wHostProc = Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostdirect:$wSecret"; 'S3AIR_LOBBY_OPEN' = 'show'; 'S3AIR_LOGNAME' = '_whost'; 'S3AIR_PLAYER_NAME' = 'Hosty'; 'S3AIR_NETPLAY_DELAY' = 'auto' }
				Start-Sleep -Seconds 12
				$wFriendProc = Start-GameProcess @{ 'S3AIR_NETPLAY' = ("joindirect:" + $wSecret + ":28841"); 'S3AIR_LOBBY_OPEN' = 'show'; 'S3AIR_LOGNAME' = '_wfriend'; 'S3AIR_PLAYER_NAME' = 'Laggy' }
				$w4In = Wait-Until { (Get-NetLog '_whost') -match 'a friend proved the code and is player 2' } 120
				$w4Warned = Wait-Until { (Get-NetLog '_whost') -match 'Lobby: showing the high ping warning for player 2' } 60
				$w4Drawn = Wait-Until { (Get-NetLog '_whost') -match 'Lobby: on screen: high ping warning' } 30		# written by the screen drawing code itself: a warning hidden by another message would not appear
				Start-Sleep -Seconds 4

				$shots = @(@($wHostProc, 'W4-lobby-host.png', @($wFriendProc)), @($wFriendProc, 'W4-lobby-friend.png', @($wHostProc)))
				foreach ($shot in $shots)
				{
					foreach ($other in $shot[2]) { $other.Refresh(); [void][LobbyWin3]::ShowWindow($other.MainWindowHandle, 7) }
					Start-Sleep -Milliseconds 700
					$shot[0].Refresh(); [void][LobbyWin3]::ShowWindow($shot[0].MainWindowHandle, 9)
					Start-Sleep -Milliseconds 700
					[void](Save-GameScreenshot $shot[0] (Join-Path $lastLogs $shot[1]))
					foreach ($other in $shot[2]) { [void][LobbyWin3]::ShowWindow($other.MainWindowHandle, 4) }
				}

				$w4Host = Get-NetLog '_whost'
				$w4Friend = Get-NetLog '_wfriend'
				Copy-Item (Join-Path $appdata 'logfile_whost.txt') (Join-Path $lastLogs 'W4-host.txt') -Force -ErrorAction SilentlyContinue
				Copy-Item (Join-Path $appdata 'logfile_wfriend.txt') (Join-Path $lastLogs 'W4-friend.txt') -Force -ErrorAction SilentlyContinue
				$hostPing = [regex]::Match($w4Host, 'ping of player 2 \(Laggy\) is (\d+) ms')
				$friendPing = [regex]::Match($w4Friend, 'the host measured our ping: (\d+) ms')
				$friendDelay = [regex]::Match($w4Friend, 'input delay AUTO \((\d) frames\)')
				$lastDelay = $null
				foreach ($match in [regex]::Matches($w4Friend, 'input delay AUTO \((\d) frames\)')) { $lastDelay = [int]$match.Groups[1].Value }
				Add-Result 'W4a' 'Lobby through the lag proxy: the friend joins with its name, the host sees the ping per player (about 200 ms) and is warned about the high ping' ($w4In -and $w4Warned -and $w4Drawn -and ($w4Host -match 'player 2 is called "Laggy"') -and $hostPing.Success -and ([int]$hostPing.Groups[1].Value -ge 150) -and ([int]$hostPing.Groups[1].Value -le 330)) ("host measured: " + $hostPing.Groups[1].Value + " ms, warning decided: $w4Warned, warning drawn on screen: $w4Drawn")
				Add-Result 'W4b' 'Lobby through the lag proxy: the friend sees its own ping and the input delay that Auto chose from it (4 to 6 frames)' ($friendPing.Success -and ([int]$friendPing.Groups[1].Value -ge 100) -and ($null -ne $lastDelay) -and ($lastDelay -ge 4) -and ($lastDelay -le 6)) ("friend sees ping " + $friendPing.Groups[1].Value + " ms, input delay Auto = $lastDelay frames")
			}
			catch
			{
				Add-Result 'W4a' 'Lobby through the lag proxy' $false $_.Exception.Message
			}
			finally
			{
				Stop-StartedProcesses
			}
			}

			# ---------------------------------------------------------------------------------------------------
			if (Wants "U")
			{
			Write-Step "U. The release zip, unzipped to a fresh folder and started as a player would start it"

			$unzipDir = Join-Path ([IO.Path]::GetTempPath()) ("s3air_pkgcheck_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
			try
			{
				if (-not (Test-Path -LiteralPath $zipPath)) { throw "Sonic3Airnet.zip is missing (run with -Package)" }
				Add-Type -AssemblyName System.IO.Compression.FileSystem
				[IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $unzipDir)
				$packageExe = Get-ChildItem -LiteralPath $unzipDir -Filter "Sonic3AIR.exe" -Recurse -File | Select-Object -First 1
				if ($null -eq $packageExe) { throw "no Sonic3AIR.exe inside the zip" }
				$packageDir = $packageExe.DirectoryName
				$gameLog = Join-Path $appdata "logfile.txt"
				if (Test-Path -LiteralPath $gameLog) { Remove-Item -LiteralPath $gameLog -Force }

				# No test variables: this is the product as shipped (the engine installs its bundled co-op mod by itself, see U8)
				$packageProcess = Start-Process -FilePath $packageExe.FullName -WorkingDirectory $packageDir -PassThru
				[void]$startedProcesses.Add($packageProcess)
				$ready = Wait-Until { ((Read-SharedText $gameLog) -match "Ready to go") -or $packageProcess.HasExited } 45
				$logText = Read-SharedText $gameLog
				$startedOk = $ready -and ($logText -match "Ready to go") -and -not ($logText -match "(?i)Could not find engine data|Failed to load")
				$title = ""
				if (-not $packageProcess.HasExited) { $packageProcess.Refresh(); $title = $packageProcess.MainWindowTitle }
				Add-Result "U1" "The unzipped package starts without an error message" ($startedOk -and $title -notmatch "(?i)error") ("ready: " + ($logText -match "Ready to go") + ", window: '" + $title + "'")

				$ranFromPackage = $logText -match [regex]::Escape($packageExe.FullName)
				Add-Result "U2" "That run used the unzipped copy, not the build folder" $ranFromPackage ""

				Start-Sleep -Seconds 5
				$stillRunning = -not $packageProcess.HasExited
				Add-Result "U3" "The unzipped package keeps running for 5 seconds after start" $stillRunning ""

				# U8: the bundled co-op mod installs itself (the README promises "built in and switches itself on"). A second, completely fresh unzipped copy gets an empty
				# local save folder (savedata next to the exe makes the game use that instead of %APPDATA%), so it starts like a new player's game: nothing installed.
				# The mod must appear in its mods folder, be switched on, and a later start must repair a stale or damaged copy and remove leftover files.
				$freshDir = Join-Path ([IO.Path]::GetTempPath()) ("s3air_freshcheck_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
				try
				{
					[IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $freshDir)
					$freshExe = Get-ChildItem -LiteralPath $freshDir -Filter "Sonic3AIR.exe" -Recurse -File | Select-Object -First 1
					$freshGameDir = $freshExe.DirectoryName
					$freshSave = Join-Path $freshGameDir "savedata"
					New-Item -ItemType Directory -Path $freshSave | Out-Null
					$bundledMod = Join-Path $freshGameDir "bundled_mods\DropInCoop"
					$freshMods = Join-Path $freshSave "mods"
					$installedFresh = Join-Path $freshMods "DropInCoop"
					$hashTree = { param($dir) $result = @{}; foreach ($f in Get-ChildItem -LiteralPath $dir -Recurse -File) { $sha = [Security.Cryptography.SHA256]::Create(); try { $result[$f.FullName.Substring($dir.Length).ToLowerInvariant()] = [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($f.FullName))) } finally { $sha.Dispose() } }; return $result }
					$bundledHashes = & $hashTree $bundledMod

					$freshProcess = Start-Process -FilePath $freshExe.FullName -WorkingDirectory $freshGameDir -PassThru
					[void]$startedProcesses.Add($freshProcess)
					$null = Wait-Until { (Test-Path -LiteralPath (Join-Path $freshMods "active-mods.json")) -or $freshProcess.HasExited } 45
					Start-Sleep -Seconds 2
					Stop-StartedProcesses
					Start-Sleep -Seconds 1
					$installedHashes = if (Test-Path -LiteralPath $installedFresh) { & $hashTree $installedFresh } else { @{} }
					$sameFiles = ($installedHashes.Count -eq $bundledHashes.Count) -and (@($bundledHashes.Keys | Where-Object { $installedHashes[$_] -ne $bundledHashes[$_] }).Count -eq 0)
					$activeText = if (Test-Path -LiteralPath (Join-Path $freshMods "active-mods.json")) { [string](Read-SharedText (Join-Path $freshMods "active-mods.json")) } else { "" }
					Add-Result "U8a" "A fresh unzipped package (no mods installed yet) installs its bundled co-op mod into its mods folder, file for file, and switches it on" ($sameFiles -and ($activeText -match '"DropInCoop"')) ("files: bundled " + $bundledHashes.Count + ", installed " + $installedHashes.Count + ", identical: $sameFiles, active-mods.json: " + $activeText.Trim().Replace("`r`n", " "))

					# Damage the installed copy (a changed file, a leftover file) and switch the mod off on purpose; the next start repairs the files and respects the choice
					$someFile = @($bundledHashes.Keys | Where-Object { $_ -match 'scripts[\\/].*\.lemon$' } | Select-Object -First 1)[0]
					Set-Content -LiteralPath (Join-Path $installedFresh $someFile.TrimStart('\')) -Value "// damaged" -Encoding ascii
					Set-Content -LiteralPath (Join-Path $installedFresh "scripts\leftover_debug_script.lemon") -Value "// leftover" -Encoding ascii
					Set-Content -LiteralPath (Join-Path $freshMods "active-mods.json") -Value '{"ActiveMods":[],"UseLegacyLoading":false}' -Encoding ascii
					$freshProcess = Start-Process -FilePath $freshExe.FullName -WorkingDirectory $freshGameDir -PassThru
					[void]$startedProcesses.Add($freshProcess)
					$null = Wait-Until { -not (Test-Path -LiteralPath (Join-Path $installedFresh "scripts\leftover_debug_script.lemon")) -or $freshProcess.HasExited } 45
					Start-Sleep -Seconds 2
					Stop-StartedProcesses
					Start-Sleep -Seconds 1
					$repairedHashes = & $hashTree $installedFresh
					$repaired = ($repairedHashes.Count -eq $bundledHashes.Count) -and (@($bundledHashes.Keys | Where-Object { $repairedHashes[$_] -ne $bundledHashes[$_] }).Count -eq 0)
					$activeAfter = [string](Read-SharedText (Join-Path $freshMods "active-mods.json"))
					Add-Result "U8b" "The next start repairs a damaged or stale installed copy and removes leftover files, and does not switch the mod on again after the player switched it off" ($repaired -and ($activeAfter -notmatch '"DropInCoop"')) ("repaired: $repaired, active-mods.json: " + $activeAfter.Trim().Replace("`r`n", " "))
				}
				catch { Add-Result "U8a" "A fresh unzipped package installs its bundled co-op mod" $false ($_.Exception.Message + " (script line " + $_.InvocationInfo.ScriptLineNumber + ": " + $_.InvocationInfo.Line.Trim() + ")") }
				finally
				{
					Stop-StartedProcesses
					Start-Sleep -Seconds 1
					if (Test-Path -LiteralPath $freshDir) { try { Remove-Item -LiteralPath $freshDir -Recurse -Force } catch { } }
				}

					# A player's computer may have leftover developer variables. The packaged game must ignore them (no marker file next to it),
					# and with the marker file the very same variables must work (so that the first result means something).
					$probeVariables = @{ 'S3AIR_NETPLAY' = ('hostlan:' + (New-SessionCode)); 'S3AIR_LOGNAME' = '_hookprobe'; 'S3AIR_NETPLAY_DUMP' = '1'; 'S3AIR_NETPLAY_DEBUG' = '1'; 'S3AIR_FORCE_ROLE' = '1' }
					$probeLog = Join-Path $appdata 'logfile_hookprobe.txt'
					$probeOnlineLog = Join-Path $appdata 'online_log_hookprobe.txt'
					$probeMarker = Join-Path $packageDir 'testhooks.enabled'
					foreach ($withMarker in @($false, $true))
					{
						Stop-StartedProcesses
						Remove-Item -LiteralPath $gameLog, $probeLog, $probeOnlineLog, $onlineLog -Force -ErrorAction SilentlyContinue
						if ($withMarker) { Set-Content -LiteralPath $probeMarker -Value 'test hooks' -Encoding ascii } elseif (Test-Path -LiteralPath $probeMarker) { Remove-Item -LiteralPath $probeMarker -Force }
						$probeProcess = Start-CheckProcess $packageExe.FullName $packageDir $probeVariables
						$null = Wait-Until { ((Read-SharedText $gameLog) -match 'Ready to go') -or ((Read-SharedText $probeLog) -match 'Ready to go') } 60
						Start-Sleep -Seconds 14		# Hosting would have written its online log by now
						$defaultLogText = Read-SharedText $gameLog
						$hookLogExists = Test-Path -LiteralPath $probeLog
						$hostingStarted = (Test-Path -LiteralPath $probeOnlineLog) -or (Test-Path -LiteralPath $onlineLog)
						if ($withMarker)
						{
							Add-Result "U5" "Control: with the marker file next to the same package, the same variables are honoured" ($hookLogExists -and $hostingStarted) ("separate log file used: $hookLogExists, hosting started: $hostingStarted")
						}
						else
						{
							Add-Result "U4" "The packaged game ignores developer environment variables (no log renaming, no hosting, no dumps)" (($defaultLogText -match 'Ready to go') -and -not $hookLogExists -and -not $hostingStarted -and -not ($defaultLogText -match 'Netplay host')) ("default log used: " + ($defaultLogText -match 'Ready to go') + ", separate log file: $hookLogExists, hosting started: $hostingStarted")
						}
					}
					Stop-StartedProcesses
					if (Test-Path -LiteralPath $probeMarker) { Remove-Item -LiteralPath $probeMarker -Force }
			}
			catch
			{
				Add-Result "U1" "The unzipped package starts without an error message" $false $_.Exception.Message
			}
			finally
			{
				Stop-StartedProcesses
				if ((Split-Path -Leaf $unzipDir) -like "s3air_pkgcheck_*" -and (Test-Path -LiteralPath $unzipDir)) { Remove-Item -LiteralPath $unzipDir -Recurse -Force -ErrorAction SilentlyContinue }
			}
			}

			if (Wants "D")
			{
			Write-Step "D. Online play, two game windows on this computer, joined only by the code"

			$session = New-SessionCode

			$good = Invoke-OnlineJoin $session @{} 15 "D1"
			$foundInNetwork = $good.Log -match "found the host in the same network"
			$loadedGame = $good.Log -match "client loaded the game state"
			$aborted = $good.Log -match "aborting"
			$onlineHost = @($good.Lines | Where-Object { $_ -match '^\[host\]' }).Count -gt 0
			$onlineFriend = @($good.Lines | Where-Object { $_ -match '^\[friend\]' }).Count -gt 0
			Add-Result "D1" "Friend joins with the code over the same network" ($good.Reached -and $foundInNetwork -and $loadedGame -and -not $aborted) `
				("in game: " + $good.Reached + ", found by code: " + $foundInNetwork + ", game state received: " + $loadedGame + ", aborted: " + $aborted)
			Add-Result "D2" "Online log is written by both host and friend" ($onlineHost -and $onlineFriend) ("host lines: " + $onlineHost + ", friend lines: " + $onlineFriend)
			$repairs = Get-FriendRepairs
			Add-Result "D3" "Game stays in sync during 15 seconds of play (no repairs)" ($good.Reached -and ($repairs -eq 0)) ("repairs: " + $repairs)

			$wrong = New-SessionCode
			Stop-StartedProcesses
			Remove-Item $friendLogFile -ErrorAction SilentlyContinue
			[void](Start-GameProcess @{ "S3AIR_NETPLAY" = "joinlan:" + $wrong; "S3AIR_LOGNAME" = "_friend" })
			$gaveUp = Wait-Until { (Read-SharedText $friendLogFile) -match "giving up" } 60
			Stop-StartedProcesses
			Save-RunLogs "D4"
			Add-Result "D4" "A wrong or unknown code ends with a message, not a hang" $gaveUp ""
			}

			if (Wants 'S')
			{
				Write-Step 'S. Join secret: a wrong code is refused by the host, the right code gets in'
				Set-ActiveMods @('DropInCoop')
				Stop-StartedProcesses
				$secret = New-Secret
				$wrongSecret = New-Secret
				while ($wrongSecret -eq $secret) { $wrongSecret = New-Secret }
				$secretHostLog = '_shost'
				$secretFriendLog = '_sfriend'
				Remove-Item (Join-Path $appdata 'logfile_shost.txt'), (Join-Path $appdata 'logfile_sfriend.txt') -ErrorAction SilentlyContinue

				$secretHost = Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostdirect:$secret"; 'S3AIR_LOGNAME' = $secretHostLog }
				Start-Sleep -Seconds 12
				$wrongFriend = Start-GameProcess @{ 'S3AIR_NETPLAY' = "joindirect:$wrongSecret"; 'S3AIR_LOGNAME' = $secretFriendLog }
				$refused = Wait-Until { (Get-NetLog $secretFriendLog) -match 'Netplay failure: WRONG_CODE' } 70
				$hostText = Get-NetLog $secretHostLog
				$friendText = Get-NetLog $secretFriendLog
				Add-Result 'S1' 'A friend whose code has the wrong secret is refused by the host and told that the code is wrong' ($refused -and $hostText -match 'refused a friend, the code was wrong') ("friend told WRONG_CODE: $refused, host refused: " + ($hostText -match 'refused a friend, the code was wrong'))
				Add-Result 'S2' 'The refused friend gets no player slot and no game' (-not ($friendText -match 'game state loaded|received start game packet') -and -not ($hostText -match 'proved the code')) ''
				Stop-Process -Id $wrongFriend.Id -Force -ErrorAction SilentlyContinue
				Start-Sleep -Seconds 2
				Remove-Item (Join-Path $appdata 'logfile_sfriend.txt') -ErrorAction SilentlyContinue

				# The same host, a friend with the right code (the earlier refusal must not have hurt the host)
				$rightFriend = Start-GameProcess @{ 'S3AIR_NETPLAY' = "joindirect:$secret"; 'S3AIR_LOGNAME' = $secretFriendLog }
				$secretJoined = Wait-Until { (Get-NetLog $secretFriendLog) -match 'game state loaded, now at frame' } 90
				$hostText = Get-NetLog $secretHostLog
				$friendText = Get-NetLog $secretFriendLog
				Add-Result 'S3' 'A friend with the right secret gets in, both sides prove the code, and the game loads' ($secretJoined -and $friendText -match 'the host proved the code' -and $hostText -match 'a friend proved the code and is player 2') ("joined: $secretJoined")
				Copy-Item (Join-Path $appdata 'logfile_shost.txt') (Join-Path $checksDir 'last_logs\S-logfile_host.txt') -Force -ErrorAction SilentlyContinue
				Copy-Item (Join-Path $appdata 'logfile_sfriend.txt') (Join-Path $checksDir 'last_logs\S-logfile_friend.txt') -Force -ErrorAction SilentlyContinue
				Stop-StartedProcesses
			}

			if (Wants 'X')
			{
				Write-Step 'X. Clear reasons: what the player is told when joining does not work'
				Set-ActiveMods @('DropInCoop')
				$lastLogs = Join-Path $checksDir 'last_logs'

				function Remove-NetLogs([string[]]$suffixes)
				{
					foreach ($suffix in $suffixes) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
				}
				function Save-NetLog([string]$suffix, [string]$tag)
				{
					Copy-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")) (Join-Path $lastLogs ("X-" + $tag + ".txt")) -Force -ErrorAction SilentlyContinue
				}

				# X1: the matchmaking server cannot be reached (all UDP traffic of this one process is dropped)
				Stop-StartedProcesses
				Remove-NetLogs @('_xfriend')
				$x1 = Start-GameProcess @{ 'S3AIR_NETPLAY' = ('joinlan:' + (New-SessionCode)); 'S3AIR_NET_LOSS' = '100'; 'S3AIR_LOGNAME' = '_xfriend' }
				$x1ok = Wait-Until { (Get-NetLog '_xfriend') -match 'Netplay failure: SERVER_UNREACHABLE' } 60
				Add-Result 'X1' 'Server unreachable: the friend is told so after about 15 seconds' $x1ok ''
				Save-NetLog '_xfriend' 'server-unreachable'
				Stop-StartedProcesses

				# X2: nobody hosts with this code (needs the public matchmaking server to answer)
				Remove-NetLogs @('_xfriend')
				$x2 = Start-GameProcess @{ 'S3AIR_NETPLAY' = ('joinlan:' + (New-SessionCode)); 'S3AIR_LOGNAME' = '_xfriend' }
				$x2ok = Wait-Until { (Get-NetLog '_xfriend') -match 'Netplay failure: (WRONG_CODE|SERVER_UNREACHABLE)' } 80
				$x2text = Get-NetLog '_xfriend'
				Add-Result 'X2' 'Wrong code: nobody hosts with it, the friend is told to check the code' ($x2ok -and $x2text -match 'Netplay failure: WRONG_CODE') $(if ($x2text -match 'Netplay failure: SERVER_UNREACHABLE') { 'the public server did not answer, so the wrong-code message could not be reached' } else { '' })
				Save-NetLog '_xfriend' 'wrong-code'
				Stop-StartedProcesses

				# X3: no host listening at the address (a blocked connection looks the same): timeout with the router and firewall hint
				Remove-NetLogs @('_xfriend')
				$x3 = Start-GameProcess @{ 'S3AIR_NETPLAY' = ('joindirect:' + (New-Secret)); 'S3AIR_LOGNAME' = '_xfriend' }
				$x3ok = Wait-Until { (Get-NetLog '_xfriend') -match 'Netplay failure: BLOCKED_OR_TIMEOUT' } 100
				Add-Result 'X3' 'Blocked or no answer: the friend is told that a router or firewall probably blocks the connection' $x3ok ''
				Save-NetLog '_xfriend' 'blocked'
				Stop-StartedProcesses

				# X4 and X5: a different game version, different mods (a developer switch makes the friend look different)
				foreach ($case in @(@{ Id = 'X4'; Switch = 'S3AIR_NETPLAY_FAKE_BUILD'; Reason = 'VERSION_MISMATCH'; Title = 'Different game version' }, @{ Id = 'X5'; Switch = 'S3AIR_NETPLAY_FAKE_MODS'; Reason = 'MOD_MISMATCH'; Title = 'Different mods' }, @{ Id = 'X5b'; Switch = 'S3AIR_NETPLAY_OLD_LOBBY_PROTOCOL'; Reason = 'VERSION_MISMATCH'; Title = 'A friend with the lobby messages of the version before the character choice' }))
				{
					Remove-NetLogs @('_xhost', '_xfriend')
					$caseSecret = New-Secret
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostdirect:$caseSecret"; 'S3AIR_LOGNAME' = '_xhost' })
					Start-Sleep -Seconds 12
					$caseFriendVars = @{ 'S3AIR_NETPLAY' = "joindirect:$caseSecret"; 'S3AIR_LOGNAME' = '_xfriend' }
					$caseFriendVars[$case.Switch] = '1'
					[void](Start-GameProcess $caseFriendVars)
					$caseOk = Wait-Until { (Get-NetLog '_xfriend') -match ('Netplay failure: ' + $case.Reason) } 80
					$caseJoined = (Get-NetLog '_xfriend') -match 'game state loaded, now at frame'
					Add-Result $case.Id ($case.Title + ': the friend is told, and does not join') ($caseOk -and -not $caseJoined) ''
					Save-NetLog '_xfriend' ($case.Reason.ToLower())
					Stop-StartedProcesses
				}

				# X6: lobby full, and Retry. The host has room for one friend only. A second friend is refused ("lobby full") and presses Retry by itself (test switch);
				# when the first friend leaves, the retry gets in.
				$lobbyCode = New-SessionCode
				Remove-NetLogs @('_xhost', '_xfriend', '_xfriend2')
				[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $lobbyCode; 'S3AIR_NETPLAY_MAXCLIENTS' = '1'; 'S3AIR_LOGNAME' = '_xhost' })
				Start-Sleep -Seconds 14
				$firstFriend = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $lobbyCode; 'S3AIR_LOGNAME' = '_xfriend' }
				$firstIn = Wait-Until { (Get-NetLog '_xhost') -match 'lobby: player 2 is in' } 90
				$secondFriend = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $lobbyCode; 'S3AIR_LOBBY_AUTORETRY' = '1'; 'S3AIR_LOGNAME' = '_xfriend2' }
				$fullTold = Wait-Until { (Get-NetLog '_xfriend2') -match 'Netplay failure: LOBBY_FULL' } 90
				Start-Sleep -Seconds 3
				$secondText = Get-NetLog '_xfriend2'
				$fullShown = $secondText -match 'showing the problem to the player \(LOBBY_FULL\) with a Retry button'
				Save-ScreenPicture (Join-Path $lastLogs 'X-lobby-full-screen.png')
				Add-Result 'X6' 'Lobby full: the second friend is told that the lobby is full, with a Retry button' ($firstIn -and $fullTold -and $fullShown) ("first friend in: $firstIn, told: $fullTold, retry shown: $fullShown")
				Stop-Process -Id $firstFriend.Id -Force -ErrorAction SilentlyContinue
				$retryIn = Wait-Until { (Get-NetLog '_xfriend2') -match 'the player pressed Retry' -and (Get-NetLog '_xfriend2') -match 'lobby: you are slot 2' } 120
				Add-Result 'X7' 'Retry works: after a place became free, pressing Retry gets the friend into the lobby' $retryIn ''
				Save-NetLog '_xfriend2' 'lobby-full-retry'
				Save-NetLog '_xhost' 'lobby-host'
				Stop-StartedProcesses

				# X10: a host who cannot reach the matchmaking server gives up with a message after about 25 seconds (it used to wait forever)
					Remove-NetLogs @('_xhost')
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = ('hostserver:' + (New-Secret)); 'S3AIR_NET_LOSS' = '100'; 'S3AIR_LOGNAME' = '_xhost' })
					$x10ok = Wait-Until { (Get-NetLog '_xhost') -match 'Netplay failure: SERVER_UNREACHABLE' } 70
					Add-Result 'X10' 'A host who cannot reach the matchmaking server is told so, instead of waiting forever' $x10ok ''
					Save-NetLog '_xhost' 'host-server-unreachable'
					Stop-StartedProcesses

					# X8: the host closes its lobby (gracefully); X9: the host disappears without a word (the process is ended)
				foreach ($case in @(@{ Id = 'X8'; Close = $true; Title = 'Host closed the lobby' }, @{ Id = 'X9'; Close = $false; Title = 'Host stopped answering' }))
				{
					$closeCode = New-SessionCode
					Remove-NetLogs @('_xhost', '_xfriend')
					$hostVars = @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $closeCode; 'S3AIR_LOGNAME' = '_xhost' }
					if ($case.Close) { $hostVars['S3AIR_NETPLAY_CLOSE_AFTER'] = '4' }
					$closingHost = Start-GameProcess $hostVars
					Start-Sleep -Seconds 14
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $closeCode; 'S3AIR_LOGNAME' = '_xfriend' })
					$inLobby = Wait-Until { (Get-NetLog '_xfriend') -match 'lobby: you are slot 2' } 90
					if (-not $case.Close -and $inLobby) { Start-Sleep -Seconds 3; Stop-Process -Id $closingHost.Id -Force -ErrorAction SilentlyContinue }
					$closedTold = Wait-Until { (Get-NetLog '_xfriend') -match 'Netplay failure: HOST_CLOSED' } 150
					Start-Sleep -Seconds 2
					$closedText = Get-NetLog '_xfriend'
					Save-ScreenPicture (Join-Path $lastLogs ('X-' + $case.Id + '-screen.png'))
					Add-Result $case.Id ($case.Title + ': the friend in the lobby is told, with a Retry button') ($inLobby -and $closedTold -and $closedText -match 'showing the problem to the player \(HOST_CLOSED\) with a Retry button') ("in lobby: $inLobby, told: $closedTold")
					Save-NetLog '_xfriend' ('host-closed-' + $case.Id.ToLower())
					Stop-StartedProcesses
				}
			}

			if (Wants 'Y')
			{
				Write-Step 'Y. Relay fallback: the direct path is a dead end, the session completes through the relay server; abuse against the real relay program'
				Set-ActiveMods @('DropInCoop')
				$lastLogs = Join-Path $checksDir 'last_logs'
				New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
				$proxyScript = Join-Path $checksDir 'udp_lag_proxy.ps1'
				$relayExe = Join-Path $lastLogs 'relay\s3air_relay.exe'
				if (-not (Test-Path -LiteralPath $relayExe)) { & (Join-Path $checksDir 'build_relay.ps1') | Out-Null }
				$relayPort = 28850

				function Read-KeyValueFile([string]$path)
				{
					$values = @{}
					foreach ($line in @((Read-SharedText $path) -split "`r?`n")) { if ($line -match '^(\w+)=(.*)$') { $values[$Matches[1]] = $Matches[2] } }
					return $values
				}

				function Start-RelayProgram([string]$statsPath, [string]$outPath)
				{
					Remove-Item -LiteralPath $statsPath, $outPath -ErrorAction SilentlyContinue
					$relayArgs = @('--bind', '127.0.0.1', '--port', [string]$relayPort, '--stats-file', ('"' + $statsPath + '"'), '--stats-seconds', '2', '--run-seconds', '600')
					$process = Start-Process -FilePath $relayExe -ArgumentList $relayArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $outPath
					[void]$startedProcesses.Add($process)
					[void](Wait-Until { (Read-SharedText $statsPath) -match 'uptime_s' } 20)
					return $process
				}

				function Start-DeadEndProxy([string]$statsPath)
				{
					# The direct path: everything the friend sends to the host's address goes into this proxy, which drops 100 percent of it (a connection that cannot be made, like a strict NAT)
					Remove-Item -LiteralPath $statsPath -ErrorAction SilentlyContinue
					$proxyArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $proxyScript + '"'), '-ListenPort', '28841', '-TargetPort', '28840', '-RttMs', '0', '-JitterMs', '0', '-LossPercent', '100', '-StatsFile', ('"' + $statsPath + '"'), '-Seed', '7', '-Seconds', '500')
					$process = Start-Process -FilePath 'powershell.exe' -ArgumentList $proxyArgs -PassThru -WindowStyle Hidden
					[void]$startedProcesses.Add($process)
					[void](Wait-Until { (Read-SharedText $statsPath) -match 'uptime_s' } 30)
					return $process
				}

				$yRelayAddress = "127.0.0.1:$relayPort"

				# Y1: without a relay (the default) the blocked connection fails as it always did, and the relay code stays silent
				try
				{
					Stop-StartedProcesses
					foreach ($suffix in @('_yhost', '_yfriend')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")), (Join-Path $appdata ("online_log" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
					$y1Code = New-SessionCode
					[void](Start-DeadEndProxy (Join-Path $lastLogs 'Y-proxy-Y1.txt'))
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostlan:$y1Code"; 'S3AIR_LOGNAME' = '_yhost' })
					Start-Sleep -Seconds 10
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = "joinintro:${y1Code}:28841"; 'S3AIR_LOGNAME' = '_yfriend' })
					$y1failed = Wait-Until { (Get-NetLog '_yfriend') -match 'Netplay failure: BLOCKED_OR_TIMEOUT' } 80
					$y1friend = Get-NetLog '_yfriend'
					Copy-Item (Join-Path $appdata 'logfile_yfriend.txt') (Join-Path $lastLogs 'Y1-friend.txt') -Force -ErrorAction SilentlyContinue
					Copy-Item (Join-Path $appdata 'logfile_yhost.txt') (Join-Path $lastLogs 'Y1-host.txt') -Force -ErrorAction SilentlyContinue
					Add-Result 'Y1' 'No relay set (the default): a blocked direct connection fails with the usual timeout message, no relay is tried' ($y1failed -and $y1friend -notmatch 'relay server') ("timeout message shown: $y1failed, relay mentioned: " + ($y1friend -match 'relay server'))
				}
				catch { Add-Result 'Y1' 'No relay set (the default): a blocked direct connection fails as before' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }

				# Y2: with the same relay on both sides the same blocked connection completes through the relay and the game runs in sync
				try
				{
					Stop-StartedProcesses
					foreach ($suffix in @('_yhost', '_yfriend')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")), (Join-Path $appdata ("online_log" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
					$y2Code = New-SessionCode
					$relayStatsPath = Join-Path $lastLogs 'Y-relay-Y2.txt'
					$relayOutPath = Join-Path $lastLogs 'Y-relay-Y2-output.txt'
					$proxyStatsPath = Join-Path $lastLogs 'Y-proxy-Y2.txt'
					[void](Start-RelayProgram $relayStatsPath $relayOutPath)
					[void](Start-DeadEndProxy $proxyStatsPath)
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = "hostlan:$y2Code"; 'S3AIR_RELAY' = $yRelayAddress; 'S3AIR_LOGNAME' = '_yhost' })
					Start-Sleep -Seconds 10
					[void](Start-GameProcess @{ 'S3AIR_NETPLAY' = "joinintro:${y2Code}:28841"; 'S3AIR_RELAY' = $yRelayAddress; 'S3AIR_LOGNAME' = '_yfriend'; 'S3AIR_NETPLAY_TEST_INPUT' = '0x1'; 'S3AIR_NETPLAY_TEST_TOGGLE' = '1' })
					$y2reached = Wait-Until { (@((Read-SharedText (Join-Path $appdata 'online_log_yfriend.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* state=5 ' })).Count -gt 0 } 120
					if ($y2reached) { Start-Sleep -Seconds 40 }
					$y2Host = Get-NetLog '_yhost'
					$y2Friend = Get-NetLog '_yfriend'
					$y2FriendLines = @((Read-SharedText (Join-Path $appdata 'online_log_yfriend.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[friend\]' })
					$y2HostLines = @((Read-SharedText (Join-Path $appdata 'online_log_yhost.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[host\]' })
					Copy-Item (Join-Path $appdata 'logfile_yhost.txt') (Join-Path $lastLogs 'Y2-host.txt') -Force -ErrorAction SilentlyContinue
					Copy-Item (Join-Path $appdata 'logfile_yfriend.txt') (Join-Path $lastLogs 'Y2-friend.txt') -Force -ErrorAction SilentlyContinue
					Set-Content -Path (Join-Path $lastLogs 'Y2-online-lines.txt') -Value ($y2HostLines + $y2FriendLines) -Encoding utf8
					$relayStats = Read-KeyValueFile $relayStatsPath
					$proxyStats = Read-KeyValueFile $proxyStatsPath
					Stop-StartedProcesses

					$inGame = @($y2FriendLines | Where-Object { $_ -match ' state=5 ' })
					$fpsValues = @()
					for ($i = 2; $i -lt $inGame.Count; $i++) { $m = [regex]::Match($inGame[$i], 'fps=([\d.]+)'); if ($m.Success) { $fpsValues += [double]$m.Groups[1].Value } }
					$fpsMin = if ($fpsValues.Count -gt 0) { ($fpsValues | Measure-Object -Minimum).Minimum } else { 0 }
					$repairs = 0
					foreach ($line in $y2FriendLines) { $m = [regex]::Match($line, 'repairs=(\d+)'); if ($m.Success -and [int]$m.Groups[1].Value -gt $repairs) { $repairs = [int]$m.Groups[1].Value } }
					$syncFrames = @($inGame | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
					$syncProgress = if ($syncFrames.Count -ge 2) { ($syncFrames | Measure-Object -Maximum).Maximum - ($syncFrames | Measure-Object -Minimum).Minimum } else { 0 }
					$aborted = ($y2Friend -match 'giving up|aborting') -or ($y2Host -match 'aborting')

					Add-Result 'Y2a' 'Direct path blocked, relay set on both sides: the friend gets into the running game anyway' ($y2reached -and -not $aborted) ("in game: $y2reached, aborted: $aborted")
					Add-Result 'Y2b' 'The friend tried the direct connection, then switched to the relay, was let in, and both sides proved the code' (($y2Friend -match 'the direct connection did not work, connecting through the relay server instead') -and ($y2Friend -match 'the relay server let us in, connecting to the host through it') -and ($y2Friend -match 'the host proved the code') -and ($y2Host -match 'a friend connects through the relay server') -and ($y2Host -match 'a friend proved the code and is player 2')) ''
					Add-Result 'Y2c' 'Nothing got through the direct path (the proxy forwarded 0 datagrams in both directions, and dropped some)' (([int64]$proxyStats['c2s_forwarded'] -eq 0) -and ([int64]$proxyStats['s2c_forwarded'] -eq 0) -and ([int64]$proxyStats['c2s_dropped'] -gt 0)) ("proxy forwarded " + $proxyStats['c2s_forwarded'] + "/" + $proxyStats['s2c_forwarded'] + ", dropped " + $proxyStats['c2s_dropped'] + "/" + $proxyStats['s2c_dropped'])
					Add-Result 'Y2d' 'The relay carried the game: it forwarded many datagrams, one lobby, one friend, no wrong keys' (([int64]$relayStats['forwarded'] -gt 500) -and ([int64]$relayStats['wrong_keys'] -eq 0) -and ([int64]$relayStats['lobbies_created'] -eq 1)) ("relay forwarded " + $relayStats['forwarded'] + ", wrong keys " + $relayStats['wrong_keys'] + ", lobbies " + $relayStats['lobbies_created'])
					Add-Result 'Y2e' 'Through the relay the game stays in sync (no repairs), the sync keeps advancing, and the friend runs at about 60 fps' (($repairs -eq 0) -and ($syncProgress -gt 600) -and ($fpsValues.Count -ge 3) -and ($fpsMin -ge 45)) ("repairs $repairs, sync advanced $syncProgress frames, fps min $fpsMin over $($fpsValues.Count) samples")
					Add-Result 'Y2f' 'The online logs say that the friend plays through the relay (friend relay=1, host relayed=1)' (($y2FriendLines -match 'state=5 .*relay=1').Count -gt 0 -and ($y2HostLines -match 'relayed=1').Count -gt 0) ''
					$relayOutput = Read-SharedText $relayOutPath
					Add-Result 'Y2g' 'The relay program prints no addresses and no lobby or key values (counters only)' (($relayOutput -match 's3air_relay') -and ($relayOutput -notmatch '\d+\.\d+\.\d+\.\d+') -and ($relayOutput -notmatch '(?i)127\.0|lobby code|key=')) ''
				}
				catch { Add-Result 'Y2a' 'Relay fallback with the direct path blocked' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }

				# Y3: the lobby screens: the friend is told it plays through the relay, the host sees the warning (pictures)
				try
				{
					Stop-StartedProcesses
					Add-Type -AssemblyName System.Drawing
					Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class LobbyWinY { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }' -ErrorAction SilentlyContinue
					foreach ($suffix in @('_yhost', '_yfriend')) { Remove-Item (Join-Path $appdata ("logfile" + $suffix + ".txt")), (Join-Path $appdata ("online_log" + $suffix + ".txt")) -ErrorAction SilentlyContinue }
					$y3Code = New-SessionCode
					[void](Start-RelayProgram (Join-Path $lastLogs 'Y-relay-Y3.txt') (Join-Path $lastLogs 'Y-relay-Y3-output.txt'))
					[void](Start-DeadEndProxy (Join-Path $lastLogs 'Y-proxy-Y3.txt'))
					$y3Host = Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $y3Code; 'S3AIR_RELAY' = $yRelayAddress; 'S3AIR_LOGNAME' = '_yhost'; 'S3AIR_PLAYER_NAME' = 'Hosty' }
					Start-Sleep -Seconds 12
					$y3Friend = Start-GameProcess @{ 'S3AIR_NETPLAY' = "joinintro:${y3Code}:28841"; 'S3AIR_LOBBY_OPEN' = 'show'; 'S3AIR_RELAY' = $yRelayAddress; 'S3AIR_LOGNAME' = '_yfriend'; 'S3AIR_PLAYER_NAME' = 'Relayed' }
					$y3In = Wait-Until { (Get-NetLog '_yhost') -match 'a friend proved the code and is player 2' } 120
					$y3Drawn = Wait-Until { (Get-NetLog '_yhost') -match 'Lobby: on screen: relay warning' } 30		# the host screen really drew the relay warning
					Start-Sleep -Seconds 6
					foreach ($shot in @(@($y3Host, 'Y3-lobby-host.png', $y3Friend), @($y3Friend, 'Y3-lobby-friend.png', $y3Host)))
					{
						$shot[2].Refresh(); [void][LobbyWinY]::ShowWindow($shot[2].MainWindowHandle, 7)
						Start-Sleep -Milliseconds 700
						$shot[0].Refresh(); [void][LobbyWinY]::ShowWindow($shot[0].MainWindowHandle, 9)
						Start-Sleep -Milliseconds 700
						[void](Save-GameScreenshot $shot[0] (Join-Path $lastLogs $shot[1]))
						[void][LobbyWinY]::ShowWindow($shot[2].MainWindowHandle, 4)
					}
					$y3HostText = Get-NetLog '_yhost'
					$y3FriendText = Get-NetLog '_yfriend'
					Copy-Item (Join-Path $appdata 'logfile_yhost.txt') (Join-Path $lastLogs 'Y3-host.txt') -Force -ErrorAction SilentlyContinue
					Copy-Item (Join-Path $appdata 'logfile_yfriend.txt') (Join-Path $lastLogs 'Y3-friend.txt') -Force -ErrorAction SilentlyContinue
					Add-Result 'Y3' 'Lobby through the relay: the friend joins with its name and sees the lobby, the host sees it as player 2 (see Y3-lobby-host.png and Y3-lobby-friend.png for the relay warnings)' ($y3In -and $y3Drawn -and ($y3FriendText -match 'lobby: you are slot 2') -and ($y3HostText -match 'player 2 is called "Relayed"')) "joined: $y3In, host screen drew the relay warning: $y3Drawn"
				}
				catch { Add-Result 'Y3' 'Lobby through the relay' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }

				# Y4: abuse against the real relay program (forged datagrams over the loopback)
				try
				{
					Stop-StartedProcesses
					$abuseStats = Join-Path $lastLogs 'Y-relay-Y4.txt'
					$abuseOut = Join-Path $lastLogs 'Y-relay-Y4-output.txt'
					$relayProcess = Start-RelayProgram $abuseStats $abuseOut
					Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
public class RelayFlood
{
	public static long Send(Socket socket, int port, byte[] data, int count)
	{
		IPEndPoint target = new IPEndPoint(IPAddress.Loopback, port);
		Stopwatch watch = Stopwatch.StartNew();
		for (int i = 0; i < count; i++) socket.SendTo(data, target);
		return watch.ElapsedMilliseconds;
	}
}
'@ -ErrorAction SilentlyContinue

					function New-RelayClient([string]$localIp = '') { if ($localIp) { $c = New-Object System.Net.Sockets.UdpClient((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($localIp), 0))) } else { $c = New-Object System.Net.Sockets.UdpClient(0, [System.Net.Sockets.AddressFamily]::InterNetwork) }; $c.Client.ReceiveTimeout = 1500; return $c }
					function Send-Relay($c, [byte[]]$bytes) { [void]$c.Send($bytes, $bytes.Length, (New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Loopback, $relayPort))) }
					function Receive-Relay($c) { $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0); try { return ,($c.Receive([ref]$remote)) } catch { return $null } }
					function Get-BigEndian([uint64]$value, [int]$bytes) { $result = New-Object byte[] $bytes; for ($i = 0; $i -lt $bytes; $i++) { $result[$bytes - 1 - $i] = [byte](($value -shr (8 * $i)) -band 0xff) }; return $result }
					function New-Hello([byte]$type, [uint64]$lobby, [uint64]$key) { $hello = @(0x53, 0x33, 0x52, 0x4c, 2, $type) + (Get-BigEndian $lobby 8) + (Get-BigEndian $key 8); if ($type -eq 1) { $hello += (Get-BigEndian ([uint64]0x5ec2e75ec2e75ec2) 8) }; return [byte[]]$hello }
					$lobbyId = [uint64]0x5eed5eed01; $goodKey = [uint64]0x1122334455667788

					# A host registers, a friend joins, data goes both ways through the real program
					$hostClient = New-RelayClient; $friendClient = New-RelayClient
					Send-Relay $hostClient (New-Hello 1 $lobbyId $goodKey)
					$registered = Receive-Relay $hostClient
					Send-Relay $friendClient (New-Hello 3 $lobbyId $goodKey)
					$joined = Receive-Relay $friendClient
					$hostToken = if ($registered -and $registered.Length -eq 18 -and $registered[5] -eq 2) { $registered[14..17] } else { $null }
					$friendToken = if ($joined -and $joined.Length -eq 10 -and $joined[5] -eq 4) { $joined[6..9] } else { $null }
					Add-Result 'Y4a' 'Real relay program: a host registers and a friend with the key joins' (($null -ne $hostToken) -and ($null -ne $friendToken)) ''
					$forwardedOk = $false
					if ($hostToken -and $friendToken)
					{
						Send-Relay $friendClient ([byte[]](@(0x53, 0x33, 0x52, 0x4c, 2, 6) + $friendToken + @(11, 22, 33)))
						$atHost = Receive-Relay $hostClient
						Send-Relay $hostClient ([byte[]](@(0x53, 0x33, 0x52, 0x4c, 2, 8) + $hostToken + @(0, 1) + @(44, 55)))
						$atFriend = Receive-Relay $friendClient
						$forwardedOk = ($atHost -and $atHost.Length -eq 15 -and $atHost[5] -eq 9 -and $atHost[12] -eq 11 -and $atHost[14] -eq 33) -and ($atFriend -and $atFriend.Length -eq 12 -and $atFriend[5] -eq 7 -and $atFriend[10] -eq 44 -and $atFriend[11] -eq 55)
					}
					Add-Result 'Y4b' 'Real relay program: datagrams are forwarded in both directions with the payload unchanged' $forwardedOk ''

					# Wrong keys: no answer at all, and after 8 attempts the address is ignored even with the right key
					$stranger = New-RelayClient; $stranger.Client.ReceiveTimeout = 400
					$answers = 0
					for ($i = 0; $i -lt 9; $i++) { Send-Relay $stranger (New-Hello 3 $lobbyId ([uint64](0x4000 + $i))); if ($null -ne (Receive-Relay $stranger)) { $answers++ } }
					Send-Relay $stranger (New-Hello 3 $lobbyId $goodKey)
					$answeredAfterBlock = ($null -ne (Receive-Relay $stranger))
					$otherPort = New-RelayClient; $otherPort.Client.ReceiveTimeout = 400		# same IP address, other source port: must not escape the block
					Send-Relay $otherPort (New-Hello 3 $lobbyId $goodKey)
					$answeredOtherPort = ($null -ne (Receive-Relay $otherPort))
					$otherPort.Close()
					$other = New-RelayClient '127.0.0.2'		# another IP address: the wrong-key block is per IP address, not per port
					Send-Relay $other (New-Hello 3 $lobbyId $goodKey)
					$otherJoined = ($null -ne (Receive-Relay $other))
					Add-Result 'Y4c' 'Real relay program: wrong keys get no answer; after 8 the IP address is ignored even with the right key (also from another source port); other IP addresses are not affected' (($answers -eq 0) -and (-not $answeredAfterBlock) -and (-not $answeredOtherPort) -and $otherJoined) "answers to wrong keys: $answers, answered after block: $answeredAfterBlock, answered on another source port of the same IP: $answeredOtherPort, other IP address joined: $otherJoined"

					# A flood of valid data from the friend: the relay caps it and stays responsive
					$before = Read-KeyValueFile $abuseStats
					$floodData = [byte[]](@(0x53, 0x33, 0x52, 0x4c, 2, 6) + $friendToken + (1..100 | ForEach-Object { 7 }))
					$elapsedMs = [RelayFlood]::Send($friendClient.Client, $relayPort, $floodData, 40000)
					Start-Sleep -Seconds 3
					$hostClient.Client.ReceiveTimeout = 300
					$after = Read-KeyValueFile $abuseStats
					Add-Result 'Y4d' 'Real relay program: a flood of 40000 datagrams from one address is rate limited (the relay forwarded only what the limit allows and dropped the rest)' (([int64]$after['dropped_rate'] -gt 0) -and ([int64]$after['forwarded'] -le 6000 + 3000 * ($elapsedMs / 1000.0 + 2) + 500)) ("sent 40000 in $elapsedMs ms (from the friend's own address and token); relay received " + $after['received'] + ", forwarded " + $after['forwarded'] + ", dropped by rate " + $after['dropped_rate'])
					$relayAlive = -not $relayProcess.HasExited
					$fresh = New-RelayClient '127.0.0.2'
					Send-Relay $fresh (New-Hello 3 $lobbyId $goodKey)
					$freshJoined = ($null -ne (Receive-Relay $fresh))
					Add-Result 'Y4e' 'Real relay program: still running and still serving a new friend after the flood' ($relayAlive -and $freshJoined) "running: $relayAlive, new friend joined: $freshJoined"

					# Garbage and oversized datagrams: no answer, no crash
					$garbage = New-RelayClient; $garbage.Client.ReceiveTimeout = 400
					Send-Relay $garbage ([byte[]](1..200 | ForEach-Object { 0xaa }))
					Send-Relay $garbage ([byte[]](1..5000 | ForEach-Object { 0x53 }))
					Send-Relay $garbage ([byte[]]@(0x53, 0x33, 0x52, 0x4c, 2, 3))
					$garbageAnswer = Receive-Relay $garbage
					Start-Sleep -Milliseconds 2500		# (the counter file is rewritten once per second)
					$final = Read-KeyValueFile $abuseStats
					Add-Result 'Y4f' 'Real relay program: garbage, oversized and truncated datagrams get no answer and do not crash it' (($null -eq $garbageAnswer) -and (-not $relayProcess.HasExited) -and ([int64]$final['dropped_invalid'] -ge [int64]$after['dropped_invalid'] + 2)) ("(a datagram bigger than the relay's receive buffer, like the 5000 byte one, is discarded by the operating system before the relay can count it, so 2 of the 3 are counted) dropped invalid: " + $after['dropped_invalid'] + " -> " + $final['dropped_invalid'])
					foreach ($client in @($hostClient, $friendClient, $stranger, $other, $fresh, $garbage)) { $client.Close() }
				}
				catch { Add-Result 'Y4' 'Relay abuse tests' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
			}

			if (Wants 'M')
			{
				Write-Step 'M. Public matchmaking server registration and code join'
				$sessionDigits = (New-SessionCode).Replace('-', '').Substring(0, 12)
				$serverSession = ([long]$sessionDigits).ToString('x')
				$serverHostLog = Join-Path $appdata 'logfile_serverhost.txt'
				$serverFriendLog = Join-Path $appdata 'logfile_serverfriend.txt'
				$serverHostOnline = Join-Path $appdata 'online_log_serverhost.txt'
				$serverFriendOnline = Join-Path $appdata 'online_log_serverfriend.txt'
				# Test hooks suppress the native build's default lobby/relay server. Use the same public relay as the release build so this exercises the real NAT fallback path.
				$serverRelay = 'wss://sonic3-airnet-relay.onrender.com'
				Remove-Item $serverHostLog, $serverFriendLog, $serverHostOnline, $serverFriendOnline -ErrorAction SilentlyContinue
				Stop-StartedProcesses
				$serverHost = Start-GameProcess @{ 'S3AIR_NETPLAY'="hostserver:$serverSession"; 'S3AIR_LOGNAME'='_serverhost'; 'S3AIR_RELAY'=$serverRelay }
				$hostRegistered = Wait-Until { (Read-SharedText $serverHostLog) -match 'game server answered, success = 1' -or $serverHost.HasExited } 60
				$hostRegistered = $hostRegistered -and (Read-SharedText $serverHostLog) -match 'game server answered, success = 1'
				Add-Result 'M1' 'Host registers its temporary session with the public matchmaking server' $hostRegistered $(if ($hostRegistered) { "session $serverSession" } else { 'no successful registration response within 60 seconds' })
				$serverJoinReached = $false
				$serverJoinDetail = 'host did not register; friend join was not attempted'
				if ($hostRegistered)
				{
					$serverFriend = Start-GameProcess @{ 'S3AIR_NETPLAY'="joinserver:$serverSession"; 'S3AIR_LOGNAME'='_serverfriend'; 'S3AIR_NETPLAY_NO_LAN_DISCOVERY'='1'; 'S3AIR_RELAY'=$serverRelay }
					# Do not stop at the first state=5 line: the online log and the regular
					# friend log are flushed independently, so that line can be visible
					# before the connection/snapshot proof is visible in the other file.
					$serverJoinReached = Wait-Until {
						$friendText = Read-SharedText $serverFriendLog
						$friendOnlineText = Read-SharedText $serverFriendOnline
						$introduced = $friendText -match 'the game server introduced the host'
						$connected = $friendText -match 'connected to host'
						$gameLoaded = $friendText -match 'game state loaded, now at frame'
						$inGame = $friendOnlineText -match '(?m)^\[friend\].* state=5 '
						$relayFallback = $friendText -match 'connecting through the relay server instead'
						$relayActive = $friendOnlineText -match '(?m)^\[friend\].* state=5 .*relay=1'
						$proofRoute = -not $relayFallback -or $relayActive
						($introduced -and $connected -and $gameLoaded -and $inGame -and $proofRoute) -or
						($friendText -match 'giving up|Could not reach the matchmaking server') -or $serverFriend.HasExited
					} 120
					$friendText = Read-SharedText $serverFriendLog
					$friendOnlineText = Read-SharedText $serverFriendOnline
					$loadedByCode = $friendText -match 'connected to host' -and $friendText -match 'game state loaded, now at frame' -and $friendOnlineText -match '(?m)^\[friend\].* state=5 '
					$introduced = $friendText -match 'the game server introduced the host'
					$relayFallback = $friendText -match 'connecting through the relay server instead'
					$relayActive = $friendOnlineText -match '(?m)^\[friend\].* state=5 .*relay=1'
					$serverJoinReached = $serverJoinReached -and $loadedByCode -and $introduced -and (-not $relayFallback -or $relayActive)
					$route = if ($relayFallback -and $relayActive) { 'public relay fallback' } elseif ($loadedByCode) { 'direct connection' } else { 'none' }
					$serverJoinDetail = "server introduced host: $introduced, game loaded: $loadedByCode, route: $route, relay setting: $serverRelay"
					$failure = [regex]::Match($friendText, 'Netplay failure: ([A-Z_]+)')
					if ($failure.Success) { $serverJoinDetail += ", failure: " + $failure.Groups[1].Value }
				}
				Add-Result 'M2' 'Friend joins the host through public matchmaking by session code' $serverJoinReached $serverJoinDetail
				Stop-StartedProcesses
				$logsFolder = Join-Path $checksDir 'last_logs'
				New-Item -ItemType Directory -Path $logsFolder -Force | Out-Null
				foreach ($path in @($serverHostLog, $serverFriendLog, $serverHostOnline, $serverFriendOnline)) {
					$archivePath = Join-Path $logsFolder ('M-' + (Split-Path -Leaf $path))
					if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $archivePath -Force }
					elseif (Test-Path -LiteralPath $archivePath) { Remove-Item -LiteralPath $archivePath }
				}
			}

			# ---------------------------------------------------------------------------------------------------
			if (Wants 'N') {
				Write-Step 'N. Four online players and reconnecting a middle player'
				$netPartyTarget = Join-Path $appdata 'mods\NetPartyHarness'
				if (Test-Path $netPartyTarget) { Remove-Item -LiteralPath $netPartyTarget -Recurse -Force }
				Copy-Item (Join-Path $checksDir 'harness\NetPartyHarness') $netPartyTarget -Recurse
				# The harness imports DropInCoop globals and functions; load the production mod first.
				Set-ActiveMods @('DropInCoop', 'NetPartyHarness')
				$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
				$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
				Set-Content -Path $configPath -Value $configText -Encoding utf8
				$code = New-SessionCode
				$networkLogs = @()
				foreach ($slot in 1..4) {
					$networkLogs += (Join-Path $appdata "logfile_party$slot.txt")
					Remove-Item (Join-Path $appdata "logfile_party$slot.txt"), (Join-Path $appdata "online_log_party$slot.txt") -ErrorAction SilentlyContinue
				}
				[void](Start-GameProcess @{ 'S3AIR_NETPLAY'="hostlan:$code"; 'S3AIR_LOGNAME'='_party1'; 'S3AIR_NETPLAY_DEBUG'='1'; 'S3AIR_CHECK_CAPTURE_DIR'=(Join-Path $checksDir 'last_logs'); 'S3AIR_CHECK_CAPTURE_PREFIX'='N4' })
				Start-Sleep -Seconds 8
				foreach ($slot in 2..4) {
					$inputMask = if ($slot -eq 2) { '8' } elseif ($slot -eq 3) { '4' } else { '16' }
					$variables = @{ 'S3AIR_NETPLAY'="joinlan:$code"; 'S3AIR_LOGNAME'="_party$slot"; 'S3AIR_NETPLAY_DEBUG'='1'; 'S3AIR_NETPLAY_TEST_INPUT'=$inputMask; 'S3AIR_NETPLAY_TEST_INPUT_NEUTRAL_FRAMES'='900' }
					if ($slot -eq 3) { $variables['S3AIR_NETPLAY_RECONNECT_TEST']='1' }
					[void](Start-GameProcess $variables)
					$slotLog = $networkLogs[$slot - 1]
					$joined = Wait-Until { (Read-SharedText $slotLog) -match 'game state loaded, now at frame|Script compile error|giving up' } 90
					$slotText = Read-SharedText $slotLog
					Add-Result "N$slot" "Online friend receives player slot $slot and a running-game snapshot" ($joined -and $slotText -match "assigned player $slot" -and $slotText -match 'game state loaded, now at frame') ''
				}
				$idleRosterReady = Wait-Until { (Read-SharedText $networkLogs[0]) -match 'CHECK\|idle network roster\|(PASS|FAIL)\|' } 45
				$idleRosterText = Read-SharedText $networkLogs[0]
				$idleRosterPassed = $idleRosterReady -and $idleRosterText -match 'CHECK\|idle network roster\|PASS\|mask 0f players 4 joined 1 input 000000000000'
				$idleRosterDetail = if ($idleRosterReady) { [regex]::Match($idleRosterText, 'CHECK\|idle network roster\|(?:PASS|FAIL)\|([^\r\n]*)').Groups[1].Value } else { 'roster check did not report before its timeout' }
				Add-Result 'N4a' 'Four connected players appear as separate actors from the synchronized lobby roster while all three friends send neutral input' $idleRosterPassed $idleRosterDetail
				$fourReady = Wait-Until { (Read-SharedText $networkLogs[0]) -match 'CHECK\|network party\|PASS\|players4 input20008 input30004 input40010' } 60
				if ($fourReady) { Start-Sleep -Seconds 30 }
				$independentResultReady = Wait-Until {
					$allReported = $true
					foreach ($slot in 1..4) {
						if ((Read-SharedText $networkLogs[$slot - 1]) -notmatch 'CHECK\|independent actor input\|(PASS|FAIL)\|') { $allReported = $false }
					}
					$allReported
				} 45
				$allNetworkText = ''
				for ($slot = 1; $slot -le 4; ++$slot) {
					$slotText = Read-SharedText $networkLogs[$slot - 1]
					$allNetworkText += $slotText
					Set-Content -Path (Join-Path $checksDir "last_logs\N4-player$slot.txt") -Value $slotText -Encoding utf8
				}
				$middleReconnected = (Read-SharedText $networkLogs[2]) -match 'reconnected and restored the existing session'
				$hostText = Read-SharedText $networkLogs[0]
				$lastInputs = @([regex]::Matches($hostText, 'CHECK\|network party\|PASS\|([^\r\n]*)'))
				$keptSlot4 = $lastInputs.Count -gt 0 -and $lastInputs[-1].Groups[1].Value -match 'players4 input20008 input30004 input40010'
				$actorStateByPeer = @{}
				$actorFramesByPeer = @{}
				for ($slot = 1; $slot -le 4; ++$slot) {
					$peerText = Read-SharedText $networkLogs[$slot - 1]
					$records = @([regex]::Matches($peerText, 'CHECK\|sync actor (pose|state|stats)\|PASS\|([^\r\n]*)') | ForEach-Object { $_.Groups[1].Value + '|' + $_.Groups[2].Value } | Sort-Object)
					$actorStateByPeer[$slot] = $records
					$actorFramesByPeer[$slot] = @($records | ForEach-Object { if ($_ -match '\|f([0-9a-f]+) p') { $Matches[1] } } | Sort-Object -Unique)
				}
				$commonActorFrames = @($actorFramesByPeer[1] | Where-Object { $frame = $_; ($actorFramesByPeer[2] -contains $frame) -and ($actorFramesByPeer[3] -contains $frame) -and ($actorFramesByPeer[4] -contains $frame) })
				$actorStatesEqual = $commonActorFrames.Count -ge 5
				if ($actorStatesEqual) {
					foreach ($slot in 2..4) {
						$peerCommon = @($actorStateByPeer[$slot] | Where-Object { $entry = $_; $commonActorFrames | Where-Object { $entry -match ('\|f' + [regex]::Escape($_) + ' p') } })
						$hostCommon = @($actorStateByPeer[1] | Where-Object { $entry = $_; $commonActorFrames | Where-Object { $entry -match ('\|f' + [regex]::Escape($_) + ' p') } })
						if (($peerCommon -join "`n") -ne ($hostCommon -join "`n")) { $actorStatesEqual = $false }
					}
				}
				$actorSyncDetail = "common frames: $($commonActorFrames.Count), records per peer: $(@($actorStateByPeer.Values | ForEach-Object { $_.Count }) -join ', '), equal: $actorStatesEqual"
				$featureReplicas = 0
				foreach ($slotText in $networkLogs) { if ((Read-SharedText $slotText) -match 'CHECK\|network shared monitor\|PASS\|net 1 features 1 players 4 allocated 1 clones 3') { ++$featureReplicas } }
				$moveReplicas = 0
				$bossReplicas = 0
				foreach ($slotText in $networkLogs) {
					$peerText = Read-SharedText $slotText
					if ($peerText -match 'CHECK\|network team move\|PASS\|net 1 enabled 1 launched 1 velocity 1 award 1') { ++$moveReplicas }
					if ($peerText -match 'CHECK\|network boss phase\|PASS\|net 1 allocated 1 first 1 duplicate 1 partner 1') { ++$bossReplicas }
				}
				$desync = $allNetworkText -match "game drifted away|fingerprint mismatch|Script assertion failed|Invalid memory access|Script compile error"
				$independentInputResults = [regex]::Matches($allNetworkText, 'CHECK\|independent actor input\|PASS\|distinct 1 p2-right-edge 1 p3-left-edge 1 p4-grounded-jump-edge 1')
				$independentInputPassed = $independentResultReady -and $independentInputResults.Count -eq 4
				Add-Result 'N5' 'All four real input slots drive the shared running game' $fourReady ''
				Add-Result 'N6' 'Player three reconnects while player four retains their own input slot' ($middleReconnected -and $keptSlot4) ("middle reconnected: $middleReconnected, final slot inputs correct: $keptSlot4")
				Add-Result 'N7' 'Four-player simulation runs without synchronization repair or script failure' ($fourReady -and -not $desync) ''
				Add-Result 'N11' 'Every four-player actor position, velocity, state, character, rings, score and lives record matches across peers at the same game frame' ($fourReady -and $actorStatesEqual) $actorSyncDetail
				Add-Result 'N12' 'Four distinct actor objects respond to their own remote right, left and jump inputs' $independentInputPassed ("all players reported: $independentResultReady, successful peer reports: $($independentInputResults.Count)/4")
				Add-Result 'N8' 'The online team feature creates three deterministic teammate monitor effects' ($fourReady -and $featureReplicas -eq 4) ("peer copies reporting three clones: $featureReplicas/4")
				Add-Result 'N9' 'The online team move launches a teammate with synchronized velocity' ($fourReady -and $moveReplicas -eq 4) ("peer copies reporting a launch: $moveReplicas/4")
				Add-Result 'N10' 'Two online players complete a coordinated boss phase' ($fourReady -and $bossReplicas -eq 4) ("peer copies reporting a boss phase: $bossReplicas/4")
				Stop-StartedProcesses
			}

			# ---------------------------------------------------------------------------------------------------
			$kWanted = @($Only | Where-Object { $_ -match '^K[1-9]$' })
			if ((Wants 'K') -or ($kWanted.Count -gt 0)) {
				Write-Step 'K. Character choice: every online player picks a character in the lobby, the host starts the game, and every computer reports which character each slot really got'
				$lastLogs = Join-Path $checksDir 'last_logs'
				New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
				Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class KWin { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }' -ErrorAction SilentlyContinue

				function Run-K([string]$name) { return (($kWanted.Count -eq 0) -or ($kWanted -contains $name)) }

				function Install-KMods([bool]$withExtra, [int]$expectedPlayers = 4, [string[]]$realMods = @())
				{
					# The harness and the test extra-slot character are fixtures of the checks (never packaged); the production mod comes first because the harness imports from it
					$mods = @('DropInCoop')
					$modsFolder = Join-Path $appdata 'mods'
					foreach ($name in @('CharPickHarness', 'ExtraSlotTestMod'))
					{
						$target = Join-Path $modsFolder $name
						if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
					}
					if ($realMods.Count -gt 0)
					{
						# Community extra-slot mods from the local test cache: copied for the scenario and removed afterwards (never over an installed copy)
						foreach ($name in $realMods)
						{
							$target = Join-Path $modsFolder $name
							if (Test-Path -LiteralPath $target) { throw "mod already installed, not touching it: $name" }
							$source = Join-Path $root ('test_mods_cache\unpacked\' + $name)
							if (-not (Test-Path -LiteralPath $source)) { $source = Join-Path $checksDir ('harness\' + $name) }
							Copy-Item -LiteralPath $source -Destination $target -Recurse
							if ($name -like 'Extra Slot Modern*')
							{
								# The real mod's code, with its second spelling of the slot number rewritten to the first (see checks\harness\ExtraSlotShim)
								foreach ($script in Get-ChildItem -LiteralPath (Join-Path $target 'scripts') -Recurse -Filter *.lemon)
								{
									[IO.File]::WriteAllText($script.FullName, ([IO.File]::ReadAllText($script.FullName) -creplace '\bXtraChar\b', 'global.xtrachar'))
								}
							}
							$mods += $name
						}
					}
					elseif ($withExtra)
					{
						Copy-Item (Join-Path $checksDir 'harness\ExtraSlotTestMod') (Join-Path $modsFolder 'ExtraSlotTestMod') -Recurse
						$mods += 'ExtraSlotTestMod'
					}
					Copy-Item (Join-Path $checksDir 'harness\CharPickHarness') (Join-Path $modsFolder 'CharPickHarness') -Recurse
					$harnessMain = Join-Path $modsFolder 'CharPickHarness\scripts\main.lemon'
					Set-Content -Path $harnessMain -Value ((Get-Content -Raw $harnessMain).Replace('__EXPECTED_PLAYERS__', [string]$expectedPlayers)) -Encoding utf8 -NoNewline
					$mods += 'CharPickHarness'
					Set-ActiveMods $mods
					# The lobby starts from the main menu: not the in-game start phase that the other stages use
					Set-Content -Path $configPath -Value $savedConfigText -Encoding utf8 -NoNewline
				}

				function Save-KWindow([System.Diagnostics.Process]$process, [string]$path, [System.Diagnostics.Process[]]$others)
				{
					# The other game windows are minimized for a moment, so that the one that is photographed is really in front
					foreach ($other in $others) { $other.Refresh(); [void][KWin]::ShowWindow($other.MainWindowHandle, 7) }
					Start-Sleep -Milliseconds 700
					$process.Refresh()
					[void][KWin]::ShowWindow($process.MainWindowHandle, 9)
					Start-Sleep -Milliseconds 700
					[void](Save-GameScreenshot $process $path)
					foreach ($other in $others) { [void][KWin]::ShowWindow($other.MainWindowHandle, 4) }
				}

				function Get-KReports([string]$text, [string]$name)
				{
					return ,@([regex]::Matches($text, ('CHECK\|' + [regex]::Escape($name) + '\|PASS\|([^\r\n]*)')) | ForEach-Object { $_.Groups[1].Value })
				}

				function Invoke-KScenario([string]$id, [bool]$withExtra, [hashtable]$picks, [bool]$reconnects, [string]$gameZone, [int]$friendCount = 3, [hashtable]$hostExtra = @{}, [string[]]$friendInputs = @('128', '136', '132'), [string]$lastReport = 'charpick b', [string[]]$realMods = @())
				{
					# One host and three friends on this computer, all through the lobby screens. $picks: the S3AIR_CHARACTER of 'host', 'f1', 'f2', 'f3' (a missing key: no pick).
					Install-KMods $withExtra ($friendCount + 1) $realMods
					Stop-StartedProcesses
					$code = New-SessionCode
					$suffixes = @{ host = ('_k' + $id + 'h') }
					$friendKeys = @('f1', 'f2', 'f3')[0..($friendCount - 1)]
					foreach ($friendKey in $friendKeys) { $suffixes[$friendKey] = ('_k' + $id + $friendKey.Substring(1)) }
					foreach ($suffix in $suffixes.Values)
					{
						Remove-Item (Join-Path $appdata ('logfile' + $suffix + '.txt')), (Join-Path $appdata ('online_log' + $suffix + '.txt')) -ErrorAction SilentlyContinue
					}
					$common = @{ 'S3AIR_CHECK_CAPTURE_DIR' = $lastLogs }
					$hostVars = $common.Clone()
					$hostVars['S3AIR_LOBBY_OPEN'] = 'hostlan'; $hostVars['S3AIR_LOBBY_CODE'] = $code; $hostVars['S3AIR_LOGNAME'] = $suffixes.host; $hostVars['S3AIR_PLAYER_NAME'] = 'Hosty'
					$hostVars['S3AIR_LOBBY_AUTOSTART'] = '85'; $hostVars['S3AIR_LOBBY_AUTOGAME'] = $gameZone; $hostVars['S3AIR_CHECK_CAPTURE_PREFIX'] = ($id + '-host')
					if ($picks.ContainsKey('host')) { $hostVars['S3AIR_CHARACTER'] = $picks['host'] }
					foreach ($extraKey in $hostExtra.Keys) { $hostVars[$extraKey] = $hostExtra[$extraKey] }
					# S3AIR_CHECK_INTERNET=1: over the real internet instead of this computer's network. The host opens a private lobby on the real lobby server, the friends join it
					# by its code, and everything they exchange goes through the relay server (they are all still on this one computer)
					$internet = ($env:S3AIR_CHECK_INTERNET -eq '1')
					$internetServer = 'wss://sonic3-airnet-relay.onrender.com'		# (with the test switches on, a game reaches no server unless a check names it)
					if ($internet) { $hostVars['S3AIR_LOBBY_OPEN'] = 'hostprivate'; $hostVars.Remove('S3AIR_LOBBY_CODE'); $hostVars['S3AIR_LOBBY_SERVER'] = $internetServer }
					$procs = @{}
					$procs.host = Start-GameProcess $hostVars
					Start-Sleep -Seconds 12
					if ($internet)
					{
						$script:lobbyCode = ''
						[void](Wait-Until { $script:lobbyCode = [regex]::Match((Get-NetLog $suffixes.host), 'lobby code (\d{6})').Groups[1].Value; [bool]$script:lobbyCode } 150)
						if (-not $script:lobbyCode) { throw 'the lobby server gave the host no code' }
						$code = $script:lobbyCode
					}
					$friendIndex = 0
					$joinedOk = $true
					foreach ($key in $friendKeys)
					{
						$friendIndex++
						$vars = $common.Clone()
						$vars['S3AIR_LOBBY_OPEN'] = 'join'; $vars['S3AIR_LOBBY_CODE'] = $code; $vars['S3AIR_LOGNAME'] = $suffixes[$key]
						$vars['S3AIR_PLAYER_NAME'] = ('Friend ' + $friendIndex); $vars['S3AIR_CHECK_CAPTURE_PREFIX'] = ($id + '-' + $key)
						$vars['S3AIR_NETPLAY_TEST_INPUT'] = $friendInputs[$friendIndex - 1]
						if ($picks.ContainsKey($key)) { $vars['S3AIR_CHARACTER'] = $picks[$key] }
						if ($internet) { $vars['S3AIR_NETPLAY_NO_LAN_DISCOVERY'] = '1'; $vars['S3AIR_LOBBY_SERVER'] = $internetServer }
						if ($reconnects -and $key -eq 'f2') { $vars['S3AIR_NETPLAY_LOBBY_DROP_TEST'] = '1' }		# its lobby connection breaks once and it comes back to the same slot and pick
						if ($reconnects -and $key -eq 'f3') { $vars['S3AIR_NETPLAY_RECONNECT_TEST'] = '1' }			# its game connection breaks once while playing
						$procs[$key] = Start-GameProcess $vars
						$slotNumber = $friendIndex + 1
						$in = Wait-Until { (Get-NetLog $suffixes.host) -match ('a friend proved the code and is player ' + $slotNumber) } 90
						$joinedOk = $joinedOk -and $in
					}
					$allReady = Wait-Until { [regex]::Matches((Get-NetLog $suffixes.host), 'lobby: player \d is in').Count -ge ($suffixes.Count - 1) } 60
					Start-Sleep -Seconds 4
					# The lobby as the host and as the second friend see it (names, the character of each player, the CHARACTER entry)
					if ($allReady)
					{
						Save-KWindow $procs.host (Join-Path $lastLogs ($id + '-lobby-host.png')) @($friendKeys | ForEach-Object { $procs[$_] })
						$lastFriend = $(if ($friendKeys.Count -ge 2) { 'f2' } else { 'f1' })
						Save-KWindow $procs[$lastFriend] (Join-Path $lastLogs ($id + '-lobby-friend.png')) @(@($procs.host) + @($friendKeys | Where-Object { $_ -ne $lastFriend } | ForEach-Object { $procs[$_] }))
					}
					$started = Wait-Until { (Get-NetLog $suffixes.host) -match 'the host starts the level' } 240
					$reportsNeeded = $lastReport
					$reported = Wait-Until {
						$all = $true
						foreach ($suffix in $suffixes.Values) { if ((Get-KReports (Get-NetLog $suffix) $reportsNeeded).Count -eq 0) { $all = $false } }
						$all
					} 420
					Start-Sleep -Seconds 3
					$texts = @{}
					foreach ($key in $suffixes.Keys)
					{
						$texts[$key] = Get-NetLog $suffixes[$key]
						$online = Read-SharedText (Join-Path $appdata ('online_log' + $suffixes[$key] + '.txt'))
						Set-Content -Path (Join-Path $lastLogs ($id + '-' + $key + '.txt')) -Value $texts[$key] -Encoding utf8
						Set-Content -Path (Join-Path $lastLogs ($id + '-' + $key + '-online.txt')) -Value $online -Encoding utf8
						$texts[$key + '_online'] = $online
					}
					Stop-StartedProcesses
					if ($internet)
					{
						$routes = @(foreach ($key in $friendKeys) { $(if ($texts[$key + '_online'] -match '(?m)^\[friend\].* state=5 .*relay=1') { 'relay' } else { 'NOT relay' }) })
						Add-Result ($id + 'net') 'Over the internet: every friend played through the public relay server' (@($routes | Where-Object { $_ -ne 'relay' }).Count -eq 0 -and $routes.Count -eq $friendKeys.Count) ($routes -join ', ')
					}
					return [pscustomobject]@{ Texts = $texts; JoinedOk = $joinedOk; AllReady = $allReady; Started = $started; Reported = $reported; Code = $code }
				}

				function Test-KSync($run, [string]$id, [string]$what)
				{
					# The game states of host and friends stayed identical: no repair was needed, and the friends' sync checks kept passing for hundreds of frames
					$repairs = 0; $syncFrames = @()
					foreach ($key in @('f1', 'f2', 'f3') | Where-Object { $run.Texts.ContainsKey($_ + '_online') })
					{
						foreach ($line in @($run.Texts[$key + '_online'] -split "`r?`n" | Where-Object { $_ -match '^\[friend\]' }))
						{
							$m = [regex]::Match($line, 'repairs=(\d+)'); if ($m.Success -and [int]$m.Groups[1].Value -gt $repairs) { $repairs = [int]$m.Groups[1].Value }
						}
						$inGameText = (@($run.Texts[$key + '_online'] -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* state=5 ' }) -join "`n")
						$frames = @([regex]::Matches($inGameText, 'last sync ok at frame (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
						$syncFrames += $(if ($frames.Count -gt 1) { ($frames | Measure-Object -Maximum).Maximum - ($frames | Measure-Object -Minimum).Minimum } else { 0 })
					}
					$minSync = ($syncFrames | Measure-Object -Minimum).Minimum
					Add-Result ($id + 'g') ("Same state on every computer ($what): the sync check keeps passing on every friend while the game advances by at least 600 frames, and no repair was needed") (($repairs -eq 0) -and ($minSync -ge 600)) ("repairs: $repairs, frames over which the sync check passed, per friend: " + ($syncFrames -join ', '))
				}

				$errorPattern = 'Script compile error|Script assertion failed|Invalid memory access|Unable to resolve|Invalid VRAM access|Failed to call'

				# --- K1: all four players pick something else than their default, with a test extra-slot character installed; one friend drops in the lobby, another while playing
				if (Run-K 'K1') {
				try
				{
					$k1 = Invoke-KScenario 'K1' $true @{ host = 'knuckles'; f1 = 'sonic'; f2 = 'extra201'; f3 = 'extra202' } $true '0x0001'
					$t = $k1.Texts
					Add-Result 'K1a' 'Lobby: host and three friends join and are ready; the lobby lists the test extra-slot character as installed' ($k1.JoinedOk -and $k1.AllReady -and ($t.host -match 'characters that can be picked: Sonic, Tails, Knuckles, extra characters in the slots: 201 202')) ("joined: $($k1.JoinedOk), all ready: $($k1.AllReady)")
					Add-Result 'K1b' 'Lobby: the host accepts every pick and everybody sees the same list of picks (host Knuckles, player 2 Sonic, player 3 the Sonic-based extra character 201, player 4 the Knuckles-based extra character 202)' (($t.host -match 'player 2 \(Friend 1\) plays as SONIC') -and ($t.host -match 'player 3 \(Friend 2\) plays as EXTRA 201') -and ($t.host -match 'player 4 \(Friend 3\) plays as EXTRA 202') -and ($t.host -match 'the host plays as KNUCKLES') -and ($t.f1 -match 'lobby: characters KNUCKLES,SONIC,EXTRA 201,EXTRA 202') -and ($t.f2 -match 'lobby: characters KNUCKLES,SONIC,EXTRA 201,EXTRA 202') -and ($t.f3 -match 'lobby: characters KNUCKLES,SONIC,EXTRA 201,EXTRA 202')) ''
					Add-Result 'K1c' 'Fixed at the start: every computer logs the same four characters for the game' (($t.host -match 'characters of this game: player 1 KNUCKLES, player 2 SONIC, player 3 EXTRA 201, player 4 EXTRA 202') -and ($t.f1 -match 'characters of this game: player 1 KNUCKLES, player 2 SONIC, player 3 EXTRA 201, player 4 EXTRA 202') -and ($t.f2 -match 'characters of this game: player 1 KNUCKLES, player 2 SONIC, player 3 EXTRA 201, player 4 EXTRA 202') -and ($t.f3 -match 'characters of this game: player 1 KNUCKLES, player 2 SONIC, player 3 EXTRA 201, player 4 EXTRA 202')) ''
					$expected = 'picks 0002 0000 01c9 01ca bodies 2 0 0 2 p2actor 1 p2x 0 x3 201 x4 202 second 1 chars 3 party 4 p2dust 0'
					$allSame = $true; $allExpected = $true; $detail = @()
					foreach ($key in @('host', 'f1', 'f2', 'f3'))
					{
						$reports = Get-KReports $t[$key] 'charpick a'
						$bReports = Get-KReports $t[$key] 'charpick b'
						$ok = ($reports.Count -ge 1) -and ($reports[0] -eq $expected) -and ($bReports.Count -ge 1) -and ($bReports[0] -eq $expected)
						$allExpected = $allExpected -and $ok
						$detail += ($key + ': ' + $(if ($reports.Count -ge 1) { $reports[0] } else { 'no report' }))
					}
					Add-Result 'K1d' 'In the game, on BOTH peers (all four computers): every slot has the character that was picked (Knuckles as main character with Tails, player 2 turned into Sonic, player 3 is the extra character 201 on a Sonic base, player 4 is the extra character 202 on a KNUCKLES base: the body is a Knuckles, which only a real lookup of the base character gives, the fallback would be a Sonic); the same again much later; and the dust object of Tails is gone because player 2 is not Tails any more' $allExpected ($detail -join ' | ')
					$drawn = $true; $drawDetail = @()
					foreach ($key in @('host', 'f1', 'f2', 'f3'))
					{
						$roleLine = Get-KReports $t[$key] 'charpick a role'
						$m = if ($roleLine.Count -ge 1) { [regex]::Match($roleLine[0], 'draws (\d+) startups (\d+) draws202 (\d+)') } else { $null }
						$ok = ($null -ne $m) -and $m.Success -and ([int]$m.Groups[1].Value -gt 0) -and ([int]$m.Groups[3].Value -gt 0)
						$drawn = $drawn -and $ok
						$drawDetail += ($key + ': ' + $(if ($roleLine.Count -ge 1) { $roleLine[0] } else { 'no report' }))
					}
					Add-Result 'K1e' 'The test extra-slot character was really drawn by its own mod on every computer (not a stand-in)' $drawn ($drawDetail -join ' | ')
					$guardOk = $true; $guardDetail = @()
					foreach ($key in @('host', 'f1', 'f2', 'f3'))
					{
						$guardLine = Get-KReports $t[$key] 'charpick dustguard'
						$guardOk = $guardOk -and ($guardLine.Count -ge 1) -and ($guardLine[0] -eq 'dustguard own 1 foreign 0')
						$guardDetail += ($key + ': ' + $(if ($guardLine.Count -ge 1) { $guardLine[0] } else { 'no report' }))
					}
					Add-Result 'K1i' 'The converted player 2 only clears the dust object at 0xffffcc9e when it is player 2''s own (owner field 0xb04a): an object with another owner is left alone (tested on the live memory on every computer)' $guardOk ($guardDetail -join ' | ')
					Add-Result 'K1f' 'Reconnect: a friend whose lobby connection broke came back to its slot and kept its pick (player 3 the extra character); a friend whose game connection broke while playing was restored and the picks did not change' (($t.f2 -match 'reconnected to the lobby, back in player slot 3') -and ($t.host -match 'player 3 keeps its character EXTRA 201') -and ($t.f3 -match 'reconnected and restored the existing session') -and ((Get-KReports $t.f3 'charpick b').Count -ge 1)) ''
					Test-KSync $k1 'K1' 'all four characters different from the defaults'
					$errors = ($t.host + $t.f1 + $t.f2 + $t.f3) -match $errorPattern
					Add-Result 'K1h' 'No script errors, crashes or repairs while playing with the picked characters' (-not $errors -and $k1.Started -and $k1.Reported) ("started: $($k1.Started), all reported: $($k1.Reported)")
				}
				catch
				{
					Add-Result 'K1a' 'Character choice scenario K1 ran' $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}

				# --- K5, K6: the host is Tails. The game brings no second character then, so the mod has to put player 2 there; player 2 (K5 Knuckles, K6 a second Tails) walks right. (Act 2: in the opening stretch of act 1 only a Sonic host's friend has a view.)
				foreach ($case in @(@{ id = 'K5'; friend = 'knuckles'; pick = '0002'; body = 2 }, @{ id = 'K6'; friend = 'tails'; pick = '0001'; body = 1 })) {
				$id = $case.id
				if (Run-K $id) {
				try
				{
					$k5 = Invoke-KScenario $id $false @{ host = 'tails'; f1 = $case.friend } $false '0x0001' 1 @{} @('136') $(if ($case.friend -eq 'tails') { 'charpick canary' } else { 'charpick life6' })
					$t = $k5.Texts
					$expected = 'picks 0001 ' + $case.pick + ' 0002 0000 bodies 1 ' + $case.body + ' 255 255 p2actor 1 p2x 0 x3 0 x4 0 second 1 chars 2 party 2 p2dust 1'
					$allExpected = $true; $detail = @(); $driven = $true; $tailsDetail = @()
					foreach ($key in @('host', 'f1'))
					{
						$reports = Get-KReports $t[$key] 'charpick a'
						$bReports = Get-KReports $t[$key] 'charpick b'
						$ok = ($reports.Count -ge 1) -and ($reports[0] -eq $expected) -and ($bReports.Count -ge 1) -and ($bReports[0] -eq $expected)
						$allExpected = $allExpected -and $ok
						$detail += ($key + ': ' + $(if ($reports.Count -ge 1) { $reports[0] } else { 'no report' }))
						$line = Get-KReports $t[$key] 'charpick tails'
						$wantView = $(if ($key -eq 'host') { 0 } else { 1 })		# (only the friend's computer shows the second view)
						$driven = $driven -and ($line.Count -ge 1) -and ($line[0] -eq ('owner b000 view ' + $wantView + ' led 1'))
						$tailsDetail += ($key + ': ' + $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }))
					}
					Add-Result ($id + 'a') 'Tails host: on both computers player 1 is Tails and player 2 is there as the picked character (and still is much later)' ($k5.JoinedOk -and $allExpected) ($detail -join ' | ')
					Add-Result ($id + 'b') 'Tails host: the tails belong to player 1, the friend has a view of its own, and player 2 is steered by the friend (walks ahead)' $driven ($tailsDetail -join ' | ')
					$wanted = @{ canary = 'intact 1'; p1view = 'view 1 ticks 1'; life1 = 'alive 1 restarted 0 took 1 0'; life2 = 'alive 1 restarted 0 took 0 1'; life3 = 'out 1 restarted 0 p1 1'; life4 = 'restarted 1 p1 1 p2 1' }
					$names = @{ canary = 'The game''s art loads leave 0xffffd000 (the object table''s extension) alone'; p1view = 'While player 1 is dead, player 2 keeps a screen of their own and the level keeps moving'; life1 = 'Player 1 dies: comes back without restarting the level and loses one life of their own'; life2 = 'Player 2 dies: comes back and loses one life of their own'; life3 = 'Player 2 spends the last life: watches, nothing restarts'; life4 = 'When nobody is left the level starts again and both play' }
					foreach ($step in @('canary', 'p1view', 'life1', 'life2', 'life3', 'life4'))
					{
						$got = @(foreach ($key in @('host', 'f1')) { $line = Get-KReports $t[$key] ('charpick ' + $step); $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
						Add-Result ($id + '-' + $step) $names[$step] (@($got | Where-Object { $_ -ne $wanted[$step] }).Count -eq 0) ($got -join ' | ')
					}
					if ($case.friend -eq 'knuckles')
					{
						foreach ($more in @(@('life5', 'alive 1 restarted 0 post 1', 'Player 1 dies with a team starpost set: comes back at the starpost'), @('life6', 'was out 1 alive 1 lives 3', 'A player with no lives left returns with the next act')))
						{
							$got = @(foreach ($key in @('host', 'f1')) { $line = Get-KReports $t[$key] ('charpick ' + $more[0]); $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
							Add-Result ($id + '-' + $more[0]) $more[2] (@($got | Where-Object { $_ -ne $more[1] }).Count -eq 0) ($got -join ' | ')
						}
					}
					if ($case.friend -eq 'tails')
					{
						$flights = @(foreach ($key in @('host', 'f1')) { $line = Get-KReports $t[$key] 'charpick f'; $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
						Add-Result ($id + 'f') 'The second Tails flies, with a flight timer of its own' (@($flights | Where-Object { $_ -ne 'flying 1 own timer 1' }).Count -eq 0) ($flights -join ' | ')
						$carries = @(foreach ($key in @('host', 'f1')) { $line = Get-KReports $t[$key] 'charpick g'; $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
						Add-Result ($id + 'c') 'The second Tails carries player 1 Tails, who hangs on with Tails'' own picture' (@($carries | Where-Object { $_ -ne 'carry 1 hangs 1' }).Count -eq 0) ($carries -join ' | ')
					}
					Test-KSync $k5 $id 'a Tails host'
					$errors = ($t.host + $t.f1) -match $errorPattern
					Add-Result ($id + 'e') 'No script errors or crashes with a Tails host' (-not $errors -and $k5.Started -and $k5.Reported) ("started: $($k5.Started), all reported: $($k5.Reported)")
				}
				catch
				{
					Add-Result ($id + 'a') "Character choice scenario $id ran" $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}
				}

				# --- K8, K9: players 2 and 3 pick an extra character that is based on Tails (K8: the test mod's slot 203; K9: the community mod "Modern Tails", slot 36)
				$modernTails = @('ExtraSlotShim', 'Extra Slot Modern Tails')
				foreach ($case in @(@{ id = 'K8'; host = 'sonic'; pick = 'extra203'; real = @(); expected = 'picks 0000 01cb 01cb 0000 bodies 0 1 1 255 p2actor 1 p2x 203 x3 203 x4 0 second 1 chars 0 party 3 p2dust 0' }, @{ id = 'K9'; host = 'tails'; pick = 'extra36'; real = $modernTails; expected = 'picks 0001 0124 0124 0000 bodies 1 1 1 255 p2actor 1 p2x 36 x3 36 x4 0 second 1 chars 2 party 3 p2dust 1' })) {
				$id = $case.id
				if ((Run-K $id) -and (($case.real.Count -eq 0) -or (Test-Path -LiteralPath (Join-Path $root 'test_mods_cache\unpacked\Extra Slot Modern Tails')))) {
				try
				{
					$run = Invoke-KScenario $id ($case.real.Count -eq 0) @{ host = $case.host; f1 = $case.pick; f2 = $case.pick } $false '0x0001' 2 @{} @('128', '132') 'charpick carry3' $case.real
					$t = $run.Texts
					$all = $true; $detail = @(); $flights = @(); $carries = @()
					foreach ($key in @('host', 'f1', 'f2'))
					{
						$a = Get-KReports $t[$key] 'charpick a'
						$all = $all -and ($a.Count -ge 1) -and ($a[0] -eq $case.expected)
						$detail += ($key + ': ' + $(if ($a.Count -ge 1) { $a[0] } else { 'no report' }))
						$line = Get-KReports $t[$key] 'charpick fly3'; $flights += $(if ($line.Count -ge 1) { $line[0] } else { 'no report' })
						$line = Get-KReports $t[$key] 'charpick carry3'; $carries += $(if ($line.Count -ge 1) { $line[0] } else { 'no report' })
					}
					Add-Result ($id + 'a') 'An extra character based on Tails for players 2 and 3, the same on every computer' ($run.JoinedOk -and $all) ($detail -join ' | ')
					Add-Result ($id + 'f') 'Both fly like Tails' (@($flights | Where-Object { $_ -ne 'p2 1 p3 1' }).Count -eq 0) ($flights -join ' | ')
					Add-Result ($id + 'c') 'Player 2 carries player 1' (@($carries | Where-Object { $_ -ne 'carry 1' }).Count -eq 0) ($carries -join ' | ')
					Test-KSync $run $id 'an extra character based on Tails'
					$errors = ($t.host + $t.f1 + $t.f2) -match $errorPattern
					Add-Result ($id + 'e') 'No script errors or crashes' (-not $errors -and $run.Started -and $run.Reported) ("started: $($run.Started), all reported: $($run.Reported)")
				}
				catch
				{
					Add-Result ($id + 'a') "Character choice scenario $id ran" $false $_.Exception.Message
				}
				finally
				{
					Stop-StartedProcesses
					foreach ($name in $case.real) { $target = Join-Path (Join-Path $appdata 'mods') $name; if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force } }
				}
				}
				}

				# --- K7: all four players are Tails
				if (Run-K 'K7') {
				try
				{
					$k7 = Invoke-KScenario 'K7' $false @{ host = 'tails'; f1 = 'tails'; f2 = 'tails'; f3 = 'tails' } $false '0x0001' 3 @{} @('128', '136', '132') 'charpick p1out'
					$t = $k7.Texts
					$expected = 'picks 0001 0001 0001 0001 bodies 1 1 1 1 p2actor 1 p2x 0 x3 0 x4 0 second 1 chars 2 party 4 p2dust 1'
					$all = $true; $detail = @()
					foreach ($key in @('host', 'f1', 'f2', 'f3'))
					{
						$a = Get-KReports $t[$key] 'charpick a'; $b = Get-KReports $t[$key] 'charpick b'
						$all = $all -and ($a.Count -ge 1) -and ($a[0] -eq $expected) -and ($b.Count -ge 1) -and ($b[0] -eq $expected)
						$detail += ($key + ': ' + $(if ($b.Count -ge 1) { $b[0] } else { 'no report' }))
					}
					Add-Result 'K7a' 'Four players, all Tails, on every computer' ($k7.JoinedOk -and $all) ($detail -join ' | ')
					foreach ($more in @(@('party1', 'carry 1 hangs 1 by3 1', 'Player 3 (Tails) carries player 1'), @('party2', 'alive 1 restarted 0 took 0 1 let go 1', 'Player 3 dies: lets go, comes back and loses a life of their own'), @('party3', 'out 1 restarted 0 p1 1 p3 1', 'Player 4 spends the last life: watches, nothing restarts'), @('spring', 'p2 1 p3 1', 'A level spring launches player 3 as it launches player 2'), @('spikes', 'p2 1 p3 1', 'Level spikes hurt player 3 as they hurt player 2'), @('pool', 'alloc 1 ext 1 ticks 1 chain 1', 'More level objects than the stock game has slots (100 at once) all find a place and all update'), @('boss', 'off 1 near 7 back 1 card 1', 'A boss while the players are far apart: the views end, everybody is brought together, and the views come back after it'), @('scene', 'off 1 near 7 back 1 card 1', 'A cutscene (camera lock) while the players are far apart: the same'), @('blocks', 'ok 1', 'The saved camera data of players 3 and 4 lies in shared memory (not at 0 and 0x80)'), @('auto', 'on 1 reason 0', 'Three or four players: the views come on by themselves (without the test switch)'), @('cams', 'near 1 1 1', 'Players 3 and 4 far from everybody: every player has a camera that follows them'), @('ring', 'set 1 collected 1', 'Player 3 collects a ring of the level far from players 1 and 2'), @('objs', 'around player 3: 1', 'The level objects around player 3 are loaded and kept, far from players 1 and 2'), @('p1dead', 'dead 1 ticks 1 moving 1 pulled 0', 'Player 1 dies: the level keeps moving for everybody else, and nobody is dragged to another player'), @('p1out', 'out 1 ticks 1 moving 1 p3 1 restarted 0', 'Player 1 spends the last life: the level keeps running for the others')))
					{
						$got = @(foreach ($key in @('host', 'f1', 'f2', 'f3')) { $line = Get-KReports $t[$key] ('charpick ' + $more[0]); $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
						Add-Result ('K7-' + $more[0]) $more[2] (@($got | Where-Object { $_ -ne $more[1] }).Count -eq 0) ($got -join ' | ')
					}
					$camvals = @(foreach ($key in @('host', 'f1', 'f2', 'f3')) { $line = Get-KReports $t[$key] 'charpick camvals'; $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
					Add-Result 'K7-camvals' 'The cameras of the three views are exactly the same on every computer' (@($camvals | Select-Object -Unique).Count -eq 1 -and $camvals[0] -ne 'no report') ($camvals -join ' | ')
					$pics = @(foreach ($key in @('host', 'f1', 'f2', 'f3')) { $p = Get-ChildItem -LiteralPath $lastLogs -Filter ('K7-' + $key + '*charpick-views*') -ErrorAction SilentlyContinue | Select-Object -First 1; $(if ($p) { (Get-FileHash -LiteralPath $p.FullName -Algorithm SHA256).Hash.Substring(0, 12) } else { 'no picture' }) })
					Add-Result 'K7-pictures' 'Every computer shows a picture of its own (four different pictures while the players are far apart)' (@($pics | Select-Object -Unique).Count -eq 4 -and $pics -notcontains 'no picture') ($pics -join ' | ')
					Test-KSync $k7 'K7' 'four Tails'
					$errors = ($t.host + $t.f1 + $t.f2 + $t.f3) -match $errorPattern
					Add-Result 'K7e' 'No script errors or crashes with four Tails' (-not $errors -and $k7.Started -and $k7.Reported) ("started: $($k7.Started), all reported: $($k7.Reported)")
				}
				catch
				{
					Add-Result 'K7a' 'Character choice scenario K7 ran' $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}

				# --- K2: the test extra-slot character is NOT installed: a friend asks for it anyway, another for nonsense; the host refuses, they keep the roles of old
				if (Run-K 'K2') {
				try
				{
					$k2 = Invoke-KScenario 'K2' $false @{ f1 = 'extra201'; f2 = 'bad' } $false '0x0001'
					$t = $k2.Texts
					Add-Result 'K2a' 'Without an extra-slot mod only Sonic, Tails and Knuckles are on the list' ($k2.JoinedOk -and $k2.AllReady -and ($t.host -match 'characters that can be picked: Sonic, Tails, Knuckles(\r?\n)') -and -not ($t.host -match 'extra characters in the slots')) ("joined: $($k2.JoinedOk), all ready: $($k2.AllReady)")
					Add-Result 'K2b' 'The host refuses a character that is not installed and a made-up number, tells those friends, and their picks stay the roles of old (Tails and Knuckles), and the lobby screen of those friends says so' (([regex]::Matches($t.host, 'asked for a character that is not possible')).Count -ge 2 -and ($t.f1 -match 'the host changed our character to TAILS') -and ($t.f1 -match 'Lobby: on screen: character notice') -and ($t.f2 -match 'the host changed our character to KNUCKLES') -and ($t.f2 -match 'Lobby: on screen: character notice') -and ($t.host -match 'characters of this game: player 1 GAME MENU, player 2 TAILS, player 3 KNUCKLES, player 4 SONIC')) ''
					$expected = 'picks fffe 0001 0002 0000 bodies 0 1 2 0 p2actor 0 p2x 0 x3 0 x4 0 second 1 chars 0 party 4 p2dust 1'
					$allExpected = $true; $detail = @()
					foreach ($key in @('host', 'f1', 'f2', 'f3'))
					{
						$reports = Get-KReports $t[$key] 'charpick a'
						$ok = ($reports.Count -ge 1) -and ($reports[0] -eq $expected)
						$allExpected = $allExpected -and $ok
						$detail += ($key + ': ' + $(if ($reports.Count -ge 1) { $reports[0] } else { 'no report' }))
					}
					Add-Result 'K2c' 'Fallback in the game, on every computer: Sonic and Tails from the menu, player 3 Knuckles, player 4 Sonic; nothing broke' $allExpected ($detail -join ' | ')
					Test-KSync $k2 'K2' 'stock characters only'
					$errors = ($t.host + $t.f1 + $t.f2 + $t.f3) -match $errorPattern
					Add-Result 'K2e' 'No script errors or crashes in the stock-only game' (-not $errors -and $k2.Started -and $k2.Reported) ("started: $($k2.Started), all reported: $($k2.Reported)")
				}
				catch
				{
					Add-Result 'K2a' 'Character choice scenario K2 ran' $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}

				# --- K3: only two players. The friend asks for the test extra-slot character as player 2: the Tails body of player 2 is turned into it, and (two players) the friend keeps its own full screen view
				if (Run-K 'K3') {
				try
				{
					$k3 = Invoke-KScenario 'K3' $true @{ f1 = 'extra202' } $false '0x0001' 1 @{} @('128') 'charpick life4'
					$t = $k3.Texts
					$expected = 'picks fffe 01ca 0002 0000 bodies 0 2 255 255 p2actor 1 p2x 202 x3 0 x4 0 second 1 chars 0 party 2 p2dust 0'
					$allExpected = $true; $detail = @()
					foreach ($key in @('host', 'f1'))
					{
						$reports = Get-KReports $t[$key] 'charpick a'
						$ok = ($reports.Count -ge 1) -and ($reports[0] -eq $expected)
						$allExpected = $allExpected -and $ok
						$detail += ($key + ': ' + $(if ($reports.Count -ge 1) { $reports[0] } else { 'no report' }))
					}
					Add-Result 'K3a' 'Two players: player 2 is turned into the picked extra character 202 (a Knuckles base: the body is a Knuckles, not the Sonic fallback; its own mod draws it) on both computers; the main character stays what the menu says' ($k3.JoinedOk -and $allExpected) ($detail -join ' | ')
					$drawn = $true; $drawDetail = @()
					foreach ($key in @('host', 'f1'))
					{
						$roleLine = Get-KReports $t[$key] 'charpick a role'
						$m = if ($roleLine.Count -ge 1) { [regex]::Match($roleLine[0], 'draws (\d+) startups (\d+) draws202 (\d+)') } else { $null }
						$drawn = $drawn -and ($null -ne $m) -and $m.Success -and ([int]$m.Groups[1].Value -gt 0) -and ([int]$m.Groups[3].Value -gt 0)
						$drawDetail += ($key + ': ' + $(if ($roleLine.Count -ge 1) { $roleLine[0] } else { 'no report' }))
					}
					Add-Result 'K3b' 'The extra character of player 2 was drawn by its own mod on both computers' $drawn ($drawDetail -join ' | ')
					$wanted = @{ life1 = 'alive 1 restarted 0 took 1 0'; life2 = 'alive 1 restarted 0 took 0 1'; life3 = 'out 1 restarted 0 p1 1'; life4 = 'restarted 1 p1 1 p2 1' }
					$names = @{ life1 = 'Player 1 dies: comes back without restarting the level and loses one life of their own'; life2 = 'Player 2 dies: comes back and loses one life of their own'; life3 = 'Player 2 spends the last life: watches, nothing restarts'; life4 = 'When nobody is left the level starts again and both play' }
					foreach ($step in @('life1', 'life2', 'life3', 'life4'))
					{
						$got = @(foreach ($key in @('host', 'f1')) { $line = Get-KReports $t[$key] ('charpick ' + $step); $(if ($line.Count -ge 1) { $line[0] } else { 'no report' }) })
						Add-Result ('K3' + '-' + $step) $names[$step] (@($got | Where-Object { $_ -ne $wanted[$step] }).Count -eq 0) ($got -join ' | ')
					}
					Test-KSync $k3 'K3' 'two players, player 2 turned into an extra character'
					$errors = ($t.host + $t.f1) -match $errorPattern
					Add-Result 'K3e' 'No script errors or crashes with player 2 as an extra character' (-not $errors -and $k3.Started -and $k3.Reported) ("started: $($k3.Started), all reported: $($k3.Reported)")
				}
				catch
				{
					Add-Result 'K3a' 'Character choice scenario K3 ran' $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}

				# --- K4: the extra-slot mod goes away between the pick and the start of the game (a test switch makes the host's list of installed extra characters empty after 75 seconds):
				#     the host puts player 3 back to the default of its slot, tells it, and the game starts with that without any trouble
				if (Run-K 'K4') {
				try
				{
					$k4 = Invoke-KScenario 'K4' $true @{ f1 = 'sonic'; f2 = 'extra201' } $false '0x0001' 2 @{ 'S3AIR_CHARACTER_LIST_DROP' = '75' }
					$t = $k4.Texts
					Add-Result 'K4a' 'Unavailable at the start: the host notices that the extra character is gone, gives player 3 the default of its slot and tells it (log and the lobby screen of that friend)' (($t.host -match 'character of player 3 \(EXTRA 201\) is not available any more, using KNUCKLES') -and ($t.f2 -match 'the host changed our character to KNUCKLES') -and ($t.f2 -match 'Lobby: on screen: character notice')) ''
					Add-Result 'K4b' 'The game starts with that on every computer (player 3 Knuckles instead of the extra character, player 2 still turned into Sonic), the same everywhere, and nothing broke' (($t.host -match 'characters of this game: player 1 GAME MENU, player 2 SONIC, player 3 KNUCKLES, player 4 SONIC') -and ($t.f1 -match 'characters of this game: player 1 GAME MENU, player 2 SONIC, player 3 KNUCKLES, player 4 SONIC') -and ($t.f2 -match 'characters of this game: player 1 GAME MENU, player 2 SONIC, player 3 KNUCKLES, player 4 SONIC')) ''
					$expected = 'picks fffe 0000 0002 0000 bodies 0 0 2 255 p2actor 1 p2x 0 x3 0 x4 0 second 1 chars 0 party 3 p2dust 0'
					$allExpected = $true; $detail = @()
					foreach ($key in @('host', 'f1', 'f2'))
					{
						$reports = Get-KReports $t[$key] 'charpick a'
						$ok = ($reports.Count -ge 1) -and ($reports[0] -eq $expected)
						$allExpected = $allExpected -and $ok
						$detail += ($key + ': ' + $(if ($reports.Count -ge 1) { $reports[0] } else { 'no report' }))
					}
					Add-Result 'K4c' 'In the game, on every computer: player 3 is a Knuckles (the fallback), not the extra character' $allExpected ($detail -join ' | ')
					Test-KSync $k4 'K4' 'an extra character that went away before the start'
					$errors = ($t.host + $t.f1 + $t.f2) -match $errorPattern
					Add-Result 'K4e' 'No script errors or crashes after the fallback' (-not $errors -and $k4.Started -and $k4.Reported) ("started: $($k4.Started), all reported: $($k4.Reported)")
				}
				catch
				{
					Add-Result 'K4a' 'Character choice scenario K4 ran' $false $_.Exception.Message
				}
				finally { Stop-StartedProcesses }
				}

				foreach ($name in @('CharPickHarness', 'ExtraSlotTestMod'))
				{
					$target = Join-Path (Join-Path $appdata 'mods') $name
					if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
				}
			}

			# ---------------------------------------------------------------------------------------------------
			$jWanted = @($Only | Where-Object { $_ -match '^J[0-9]$' })
			if ((Wants 'J') -or ($jWanted.Count -gt 0)) {
				Write-Step 'J. Blue Sphere special stage: every online player runs through the stage at the same time (offline stays as before)'
				$lastLogs = Join-Path $checksDir 'last_logs'
				New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
				Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class JWin { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }' -ErrorAction SilentlyContinue
				function Run-J([string]$name) { return (($jWanted.Count -eq 0) -or ($jWanted -contains $name)) }
				$jErrorPattern = 'Script compile error|Script assertion failed|Invalid memory access|Unable to resolve|Invalid VRAM access|Failed to call|Invalid memory read|Invalid memory write|Too long string'

				function Install-JHarness([int]$mode, [int]$players, [int]$offline)
				{
					# The harness is a fixture of the checks (never packaged); the production mod comes first because the harness imports from it
					$modsFolder = Join-Path $appdata 'mods'
					foreach ($name in @('BSMultiHarness', 'CharPickHarness', 'ExtraSlotTestMod'))
					{
						$target = Join-Path $modsFolder $name
						if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
					}
					Copy-Item (Join-Path $checksDir 'harness\BSMultiHarness') (Join-Path $modsFolder 'BSMultiHarness') -Recurse
					$harnessMain = Join-Path $modsFolder 'BSMultiHarness\scripts\main.lemon'
					$text = (Get-Content -Raw $harnessMain).Replace('__MODE__', [string]$mode).Replace('__EXPECTED_PLAYERS__', [string]$players).Replace('__OFFLINE__', [string]$offline)
					Set-Content -Path $harnessMain -Value $text -Encoding utf8 -NoNewline
					Set-ActiveMods @('DropInCoop', 'BSMultiHarness')
					if ($offline -eq 1)
					{
						$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
						$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
						Set-Content -Path $configPath -Value $configText -Encoding utf8
					}
					else
					{
						# The lobby starts from the main menu: not the in-game start phase that the other stages use
						Set-Content -Path $configPath -Value $savedConfigText -Encoding utf8 -NoNewline
					}
				}

				function Get-JReports([string]$text, [string]$name)
				{
					return ,@([regex]::Matches($text, ('CHECK\|' + [regex]::Escape($name) + '\|PASS\|([^\r\n]*)')) | ForEach-Object { $_.Groups[1].Value })
				}

				function Invoke-JOffline([int]$mode, [string]$tag)
				{
					# One game window, one player, no network: the stage runs with the stock code path
					Install-JHarness $mode 1 1
					Stop-StartedProcesses
					Remove-Item $logFile -ErrorAction SilentlyContinue
					$proc = Start-GameProcess @{ 'S3AIR_CHECK_CAPTURE_DIR' = $lastLogs; 'S3AIR_CHECK_CAPTURE_PREFIX' = $tag }
					$finished = Wait-Until { $t = (Read-SharedText $logFile); ($t -match 'CHECK\|bs end\|') -or ($t -match 'bs golden\|PASS\|call 1500 ') -or ($t -match $jErrorPattern) -or $proc.HasExited } 300
					Start-Sleep -Seconds 2
					$text = Read-SharedText $logFile
					Stop-StartedProcesses
					Set-Content -Path (Join-Path $lastLogs ($tag + '-logfile.txt')) -Value $text -Encoding utf8
					return [pscustomobject]@{ Text = $text; Finished = $finished }
				}

				function Get-GoldenLines([string]$text, [int]$mode)
				{
					$lines = @()
					foreach ($name in @('bs layout', 'bs golden', 'bs end'))
					{
						foreach ($m in [regex]::Matches($text, ('CHECK\|' + [regex]::Escape($name) + '\|PASS\|([^\r\n]*)'))) { $lines += ('mode' + $mode + ' ' + $name.Substring(3) + ' ' + $m.Groups[1].Value.Trim()) }
					}
					return ,$lines
				}

				$goldenPath = Join-Path $checksDir 'golden\bs_offline_golden.txt'

				# --- J9: offline (and host only) behaviour is unchanged: the run state and layout of the stage at fixed frames, compared with the recording of the unmodified scripts
				if (Run-J 'J9') {
				try
				{
					$all = @()
					$ranOk = $true
					foreach ($mode in @(0, 1, 2))
					{
						$run = Invoke-JOffline $mode ("J9m" + $mode)
						$errors = [regex]::Match($run.Text, ('(?im)^.*(' + $jErrorPattern + ').*$'))
						$lines = Get-GoldenLines $run.Text $mode
						$all += $lines
						$ranOk = $ranOk -and $run.Finished -and (-not $errors.Success) -and ($lines.Count -ge 3)
						Add-Result ("J9" + [char](97 + $mode)) ("Offline stage, scenario " + @('stock layout and scripted pad', 'synthetic layout, the runner clears the stage', 'synthetic layout, the runner touches a red sphere')[$mode] + ": ran without script errors and reported its run state ($($lines.Count) lines)") ($run.Finished -and (-not $errors.Success) -and ($lines.Count -ge 3)) $(if ($errors.Success) { $errors.Value } else { '' })
					}
					# Pure functions (next runner to watch, end rule, roster, score, design constants): reported by the harness of the first run
					$unitText = (Read-SharedText (Join-Path $lastLogs 'J9m0-logfile.txt'))
					$unitLines = @([regex]::Matches($unitText, 'CHECK\|bs unit (\w+)\|(PASS|FAIL)\|([^\r\n]*)'))
					$unitFails = @($unitLines | Where-Object { $_.Groups[2].Value -eq 'FAIL' } | ForEach-Object { $_.Groups[1].Value + ' (' + $_.Groups[3].Value + ')' })
					Add-Result 'J9e' 'Unit checks of the multi-runner rules (next runner to watch, end of the stage, roster, friends score, the named design defaults)' (($unitLines.Count -ge 27) -and ($unitFails.Count -eq 0)) ("$($unitLines.Count) checks, failed: " + ($unitFails -join ', '))
						# The pause menu has to call the redraw hook before each of its frames (the pause is not run by the stage loop, so no runtime scenario reaches it)
						$pauseSource = Get-Content -Raw -LiteralPath (Join-Path $game 'scripts\maingame\game_pause.lemon')
						$pauseHook = [regex]::Match($pauseSource, 'BSMulti\.onPauseFrame\(\)[^\r\n]*\r?\n\s*waitForNextFrame\(\)')
						Add-Result 'J9f' 'The pause menu calls BSMulti.onPauseFrame() right before each waitForNextFrame() of its loop (the runner stays visible while paused)' $pauseHook.Success ('game_pause.lemon: ' + $(if ($pauseHook.Success) { 'hook found' } else { 'hook missing' }))
					if ($RecordBsGolden)
					{
						New-Item -ItemType Directory -Path (Split-Path $goldenPath) -Force | Out-Null
						Set-Content -Path $goldenPath -Value $all -Encoding utf8
						Add-Result 'J9d' 'Golden file written from this run (-RecordBsGolden)' ($all.Count -gt 6) ("$($all.Count) lines in checks\golden\bs_offline_golden.txt")
					}
					else
					{
						if (-not (Test-Path -LiteralPath $goldenPath)) { Add-Result 'J9d' 'Offline run state equals the golden recording' $false 'checks\golden\bs_offline_golden.txt is missing' }
						else
						{
							$golden = @(Get-Content -LiteralPath $goldenPath | Where-Object { $_ })
							$diff = @(Compare-Object $golden $all)
							Add-Result 'J9d' 'Offline run state (position, counters, grid hash at fixed frames, the end of the stage) equals the golden recording of the unmodified scripts' (($diff.Count -eq 0) -and ($all.Count -eq $golden.Count)) $(if ($diff.Count -gt 0) { 'first difference: ' + ($diff | Select-Object -First 2 | ForEach-Object { $_.InputObject }) -join ' // ' } else { "$($golden.Count) lines identical" })
						}
					}
				}
				catch { Add-Result 'J9a' 'Offline scenarios ran' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
				}

				function Invoke-JScenario([string]$id, [int]$mode, [int]$friendCount, [string[]]$friendInputs, [int]$expectedPlayers, [int]$timeoutSeconds)
				{
					# One host and friends on this computer, all through the lobby screens; the host starts the stage AIZ 2, the harness enters the Blue Sphere stage by itself
					Install-JHarness $mode $expectedPlayers 0
					Stop-StartedProcesses
					$code = New-SessionCode
					$suffixes = @{ host = ('_j' + $id + 'h') }
					$friendKeys = @('f1', 'f2', 'f3')[0..($friendCount - 1)]
					foreach ($friendKey in $friendKeys) { $suffixes[$friendKey] = ('_j' + $id + $friendKey.Substring(1)) }
					foreach ($suffix in $suffixes.Values) { Remove-Item (Join-Path $appdata ('logfile' + $suffix + '.txt')), (Join-Path $appdata ('online_log' + $suffix + '.txt')) -ErrorAction SilentlyContinue }
					$common = @{ 'S3AIR_CHECK_CAPTURE_DIR' = $lastLogs }
					$hostVars = $common.Clone()
					$hostVars['S3AIR_LOBBY_OPEN'] = 'hostlan'; $hostVars['S3AIR_LOBBY_CODE'] = $code; $hostVars['S3AIR_LOGNAME'] = $suffixes.host; $hostVars['S3AIR_PLAYER_NAME'] = 'Hosty'
					$hostVars['S3AIR_LOBBY_AUTOSTART'] = '85'; $hostVars['S3AIR_LOBBY_AUTOGAME'] = '0x0001'; $hostVars['S3AIR_CHECK_CAPTURE_PREFIX'] = ($id + '-host')
					$procs = @{}
					$procs.host = Start-GameProcess $hostVars
					Start-Sleep -Seconds 12
					$friendIndex = 0
					$joinedOk = $true
					foreach ($key in $friendKeys)
					{
						$friendIndex++
						$vars = $common.Clone()
						$vars['S3AIR_LOBBY_OPEN'] = 'join'; $vars['S3AIR_LOBBY_CODE'] = $code; $vars['S3AIR_LOGNAME'] = $suffixes[$key]
						$vars['S3AIR_PLAYER_NAME'] = ('Friend ' + $friendIndex); $vars['S3AIR_CHECK_CAPTURE_PREFIX'] = ($id + '-' + $key)
						$vars['S3AIR_NETPLAY_TEST_INPUT'] = $friendInputs[$friendIndex - 1]
						$procs[$key] = Start-GameProcess $vars
						$slotNumber = $friendIndex + 1
						$in = Wait-Until { (Get-NetLog $suffixes.host) -match ('a friend proved the code and is player ' + $slotNumber) } 90
						$joinedOk = $joinedOk -and $in
					}
					$allReady = Wait-Until { [regex]::Matches((Get-NetLog $suffixes.host), 'lobby: player \d is in').Count -ge ($suffixes.Count - 1) } 60
					$started = Wait-Until { (Get-NetLog $suffixes.host) -match 'the host starts the level' } 240
					$reported = Wait-Until {
						$all = $true
						foreach ($suffix in $suffixes.Values) { if ((Get-JReports (Get-NetLog $suffix) 'bs back').Count -eq 0) { $all = $false } }
						$all
					} $timeoutSeconds
					Start-Sleep -Seconds 3
					$texts = @{}
					foreach ($key in $suffixes.Keys)
					{
						$texts[$key] = Get-NetLog $suffixes[$key]
						$online = Read-SharedText (Join-Path $appdata ('online_log' + $suffixes[$key] + '.txt'))
						Set-Content -Path (Join-Path $lastLogs ($id + '-' + $key + '.txt')) -Value $texts[$key] -Encoding utf8
						Set-Content -Path (Join-Path $lastLogs ($id + '-' + $key + '-online.txt')) -Value $online -Encoding utf8
						$texts[$key + '_online'] = $online
					}
					Stop-StartedProcesses
					return [pscustomobject]@{ Texts = $texts; JoinedOk = $joinedOk; AllReady = $allReady; Started = $started; Reported = $reported; Keys = @($suffixes.Keys | Sort-Object) }
				}

				function Get-JStateMap([string]$text)
				{
					# A state with several runners arrives as several report lines that all start with "f<frame> " (the engine limits a script string to 256 characters): put the parts of a frame together
					$map = @{}
					foreach ($line in (Get-JReports $text 'bs state'))
					{
						$m = [regex]::Match($line, '^f(\d+) ')
						if ($m.Success)
						{
							$frame = [int]$m.Groups[1].Value
							if ($map.ContainsKey($frame)) { $map[$frame] = $map[$frame] + ' | ' + $line.Substring($m.Length) } else { $map[$frame] = $line }
						}
					}
					return $map
				}

				function Get-JViews([string]$text)
				{
					$list = @()
					foreach ($line in (Get-JReports $text "bs view")) { $m = [regex]::Match($line, 'role (\d+) view (\d+) call (\d+) own_status (\d+)'); $list += [pscustomobject]@{ Role = [int]$m.Groups[1].Value; View = [int]$m.Groups[2].Value; Call = [int]$m.Groups[3].Value; Own = [int]$m.Groups[4].Value } }
					return ,$list
				}

				function Test-JScenario($run, [string]$id, [string]$expectStatuses, [int]$expectEmeraldDelta, [string]$what)
				{
					$t = $run.Texts
					$peers = @($run.Keys)
					$enterAll = $true; $endLines = @{}; $backLines = @{}
					foreach ($k in $peers)
					{
						if ((Get-JReports $t[$k] 'bs enter').Count -eq 0) { $enterAll = $false }
						$e = Get-JReports $t[$k] 'bs end'; if ($e.Count -gt 0) { $endLines[$k] = ($e -join ' | ') }
						$b = Get-JReports $t[$k] 'bs back'; if ($b.Count -gt 0) { $backLines[$k] = $b[0] }
					}
					Add-Result ($id + 'a') ("Lobby and start ($what): every friend joined, everybody ready, the host started the level") ($run.JoinedOk -and $run.AllReady -and $run.Started) ("joined: $($run.JoinedOk), ready: $($run.AllReady), started: $($run.Started)")
					Add-Result ($id + 'b') 'Every computer entered the Blue Sphere stage (the harness entered it at the same moment on all of them)' ($enterAll -and $peers.Count -ge 2) ("peers: $($peers -join ',')")

					# The same run state on every computer, frame by frame: positions, counters, statuses and the hash of every runner's grid
					$maps = @{}; foreach ($k in $peers) { $maps[$k] = Get-JStateMap $t[$k] }
					$common = @($maps[$peers[0]].Keys | Where-Object { $f = $_; (@($peers | Where-Object { -not $maps[$_].ContainsKey($f) })).Count -eq 0 } | Sort-Object)
					$mismatch = @($common | Where-Object { $f = $_; (@($peers | ForEach-Object { $maps[$_][$f] } | Select-Object -Unique)).Count -gt 1 })
					$wasActive = ($common.Count -gt 0) -and ($maps[$peers[0]][$common[0]] -match 'act1')
					$mismatchText = ''
					if ($mismatch.Count -gt 0) { $mismatchText = ' (first at frame ' + $mismatch[0] + ': ' + (($peers | ForEach-Object { $maps[$_][$mismatch[0]] }) -join ' // ') + ')' }
					Add-Result ($id + 'c') ("Same run state on every computer ($what): every 30 frames the position, speed, counters, status and grid hash of every runner are identical on all computers") (($common.Count -ge 10) -and ($mismatch.Count -eq 0) -and $wasActive) ("frames compared: $($common.Count), differing: $($mismatch.Count)$mismatchText, multi mode active: $wasActive")

					$endSame = ($endLines.Count -eq $peers.Count) -and ((@($endLines.Values | Select-Object -Unique)).Count -eq 1)
					$endText = ''
					if ($endLines.Count -gt 0) { $endText = @($endLines.Values)[0] }
					$statusMatch = [regex]::Match($endText, 'status (\d{4})')
					$firstLine = ''
					if ($common.Count -gt 0) { $firstLine = $maps[$peers[0]][$common[0]] }
					$emStart = [regex]::Match($firstLine, ' em(\d+)')
					$emEnd = [regex]::Match($endText, ' em(\d+)')
					$emDelta = -99
					if ($emStart.Success -and $emEnd.Success) { $emDelta = [int]$emEnd.Groups[1].Value - [int]$emStart.Groups[1].Value }
					$emText = 'unchanged'
					if ($expectEmeraldDelta -gt 0) { $emText = '+' + $expectEmeraldDelta }
					Add-Result ($id + 'd') ("End of the stage ($what): the same end state on every computer, runner statuses $expectStatuses (0 running, 1 completed, 2 failed, 3 timed out, 4 not in the game), chaos emeralds $emText") ($endSame -and $statusMatch.Success -and ($statusMatch.Groups[1].Value -eq $expectStatuses) -and ($emDelta -eq $expectEmeraldDelta)) ("same end line: $endSame, statuses: $($statusMatch.Groups[1].Value), emerald change: $emDelta, line: $endText")
					$backSame = ($backLines.Count -eq $peers.Count) -and ((@($backLines.Values | Select-Object -Unique)).Count -eq 1)
					$backText = ''
					if ($backLines.Count -gt 0) { $backText = @($backLines.Values)[0] }
					Add-Result ($id + 'e') ("Back in the level ($what): every computer is in the same level again (game mode 0c, act restored) with the same emeralds, lives and scores") ($backSame -and ($backText -match 'zone_act 0001 mode 0c')) ("same: $backSame, line: $backText")
					# The view probe: what the render phase writes into the RAM must not depend on the viewed runner (otherwise computers that watch different runners drift apart)
					$probeLines = 0; $probeBad = @()
					foreach ($k in $peers) { foreach ($line in (Get-JReports $t[$k] 'bs probe')) { $probeLines++; if ($line -notmatch 'in 0 bytes') { $probeBad += ($k + ': ' + $line) } } }
					Add-Result ($id + 'p') ("View probe ($what): rendering any runner changes no work RAM outside of the areas that are put back (every computer compared the screens of all runners from the same memory)") (($probeLines -ge $peers.Count - 1) -and ($probeBad.Count -eq 0)) ("probe lines: $probeLines, with differences: $($probeBad.Count) $($probeBad -join ' // ')")
					# Checksums of the runner blocks notice every word that matters; the pause menu draws the viewed runner and puts the RAM back; the render phase of the last frame is put back before the results screen
					$csumLines = 0; $csumBad = @(); $pauseLines = 0; $pauseBad = @(); $cleanLines = 0; $cleanBad = @()
					foreach ($k in $peers)
					{
						foreach ($line in (Get-JReports $t[$k] 'bs csum')) { $csumLines++; if ($line -notmatch 'planeb 1 tail 1 idle 1 restored 1') { $csumBad += ($k + ': ' + $line) } }
						foreach ($line in (Get-JReports $t[$k] 'bs pause')) { $pauseLines++; if (($line -notmatch 'pending 0/1/0') -or ($line -match 'bytes drawn 0 ') -or ($line -match 'table bytes drawn 0 ') -or ($line -notmatch 'afterwards 0 first')) { $pauseBad += ($k + ': ' + $line) } }
						foreach ($line in (Get-JReports $t[$k] 'bs cleanup')) { $cleanLines++; if ($line -notmatch 'pending 1 diff 0$') { $cleanBad += ($k + ': ' + $line) } }
					}
					Add-Result ($id + 'q') ("Checksums ($what): a change of the runner's plane B word, of the last object bytes or of the idle counter changes the checksum that reaches the hashed RAM") (($csumLines -ge $peers.Count) -and ($csumBad.Count -eq 0)) ("lines: $csumLines, bad: $($csumBad -join ' // ')")
					Add-Result ($id + 'r') ("Pause ($what): drawing the viewed runner for a pause frame changes the sprite table and the RAM is exactly as before after the frame") (($pauseLines -ge $peers.Count) -and ($pauseBad.Count -eq 0)) ("lines: $pauseLines, bad: $($pauseBad -join ' // ')")
					Add-Result ($id + 's') ("End of the stage ($what): the render phase of the last frame is put back when the stage code cleans up (the undone RAM areas hold what they held before the render, on every computer)") (($cleanLines -ge $peers.Count) -and ($cleanBad.Count -eq 0)) ("lines: $cleanLines, bad: $($cleanBad -join ' // ')")
				}

				function Test-JSync($run, [string]$id, [string]$what)
				{
					$repairs = 0; $syncFrames = @()
					foreach ($key in @('f1', 'f2', 'f3') | Where-Object { $run.Texts.ContainsKey($_ + '_online') })
					{
						foreach ($line in @($run.Texts[$key + '_online'] -split "`r?`n" | Where-Object { $_ -match '^\[friend\]' }))
						{
							$m = [regex]::Match($line, 'repairs=(\d+)'); if ($m.Success -and [int]$m.Groups[1].Value -gt $repairs) { $repairs = [int]$m.Groups[1].Value }
						}
						$inGameText = (@($run.Texts[$key + '_online'] -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* state=5 ' }) -join "`n")
						$frames = @([regex]::Matches($inGameText, 'last sync ok at frame (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
						$syncFrames += $(if ($frames.Count -gt 1) { ($frames | Measure-Object -Maximum).Maximum - ($frames | Measure-Object -Minimum).Minimum } else { 0 })
					}
					$minSync = ($syncFrames | Measure-Object -Minimum).Minimum
					Add-Result ($id + 'f') ("Real sync check ($what): the game-state hash of every friend kept matching the host's while everybody ran through the stage and while the views differed, no repair was needed") (($repairs -eq 0) -and ($minSync -ge 1200)) ("repairs: $repairs, frames over which the sync check passed, per friend: " + ($syncFrames -join ', '))
					$longest = 0
					foreach ($k in $run.Keys) { foreach ($mm in [regex]::Matches($run.Texts[$k], 'CHECK\|[^|\r\n]*\|[^|\r\n]*\|([^\r\n]*)')) { if ($mm.Groups[1].Value.Length -gt $longest) { $longest = $mm.Groups[1].Value.Length } } }
					Add-Result ($id + 'l') ("Report lines stay short ($what): no check report is longer than 250 characters (the engine refuses script strings over 256: 'Too long string')") ($longest -le 250 -and $longest -gt 0) ("longest report text: $longest characters")
					$errors = (($run.Keys | ForEach-Object { $run.Texts[$_] }) -join "`n")
					$m = [regex]::Match($errors, ('(?im)^.*(' + $jErrorPattern + ').*$'))
					$errDetail = "all computers reported the end: $($run.Reported)"
					if ($m.Success) { $errDetail = $m.Value }
					Add-Result ($id + 'g') ("No script errors or crashes ($what)") ((-not $m.Success) -and $run.Reported) $errDetail
				}

				# --- J1: four players. Runner 0 (host) fails early, runner 1 completes, runner 2 never ends (time out), runner 3 fails later; spectators cycle the view
				if (Run-J 'J1') {
				try
				{
					$j1 = Invoke-JScenario 'J1' 6 3 @('128', '136', '132') 4 600
					Test-JScenario $j1 'J1' '2132' 1 'four players, one fails, one completes, one times out'
					Test-JSync $j1 'J1' 'four players'
					$t = $j1.Texts
					# What the computers showed: the host failed first and watched somebody else; the player of the runner that went on kept his own run
					$hostViews = Get-JViews $t.host
					$f2Views = Get-JViews $t.f2
					$hostOwn = @($hostViews | Where-Object { $_.Own -eq 0 })
					$hostOut = @($hostViews | Where-Object { $_.Own -eq 2 })
					$viewsOk = ($hostOwn.Count -ge 1) -and (@($hostOwn | Where-Object { $_.View -ne 0 }).Count -eq 0) -and ($hostOut.Count -ge 3) -and (@($hostOut | Where-Object { $_.View -eq 0 }).Count -eq 0)
					Add-Result 'J1h' 'Each computer shows its own run while the player is running, and after his red sphere the host watches another runner (never his own failed run)' $viewsOk ("host: own run shown $($hostOwn.Count) times, watching others $($hostOut.Count) times (views: " + (($hostOut | ForEach-Object { $_.View } | Select-Object -Unique) -join ',') + ")")
					$cycled = @($hostOut | ForEach-Object { $_.View } | Select-Object -Unique)
					Add-Result 'J1i' 'The spectator can switch between the runners that are still running with left/right (the scripted presses reached at least two different runners)' ($cycled.Count -ge 2) ("runners watched by the failed host: " + ($cycled -join ','))
					Add-Result 'J1j' 'The player of the runner that never fails keeps seeing his own run' ((@($f2Views | Where-Object { $_.Own -eq 0 -and $_.View -ne 2 }).Count -eq 0) -and ($f2Views.Count -ge 3)) ("friend 2 views: " + (($f2Views | ForEach-Object { $_.View } | Select-Object -Unique) -join ','))
					$pics = @(@('host', 'f1', 'f2', 'f3') | Where-Object { Test-Path (Join-Path $lastLogs ('J1-' + $_ + '-bs-run.bmp')) })
					Add-Result 'J1k' 'A picture of the running stage exists for every computer (checks\last_logs\J1-*-bs-run.bmp, J1-host-bs-spectate.bmp, J1-*-bs-results.bmp)' (($pics.Count -eq 4) -and (Test-Path (Join-Path $lastLogs 'J1-host-bs-spectate.bmp'))) ("pictures: " + ($pics -join ','))
				}
				catch { Add-Result 'J1a' 'Blue Sphere scenario J1 ran' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
				}

				# --- J2: three players, everybody fails at a different time: the stage ends when the last one is out, no emerald, the act is restored
				if (Run-J 'J2') {
				try
				{
					$j2 = Invoke-JScenario 'J2' 4 2 @('128', '136') 3 420
					Test-JScenario $j2 'J2' '2224' 0 'three players, everybody fails'
					Test-JSync $j2 'J2' 'three players'
				}
				catch { Add-Result 'J2a' 'Blue Sphere scenario J2 ran' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
				}

				# --- J4: two players, one of them sends no button at all (a player who left): the stage must end by the idle forfeit 30 s after the start, not after the 7 minute cap
				if (Run-J 'J4') {
				try
				{
					$j4 = Invoke-JScenario 'J4' 7 1 @('128') 2 420
					Test-JScenario $j4 'J4' '2344' 0 'two players, one fails, the other one sends no input'
					Test-JSync $j4 'J4' 'two players, one idle'
					$endText4 = ''
					$e4 = Get-JReports $j4.Texts.host 'bs end'
					if ($e4.Count -gt 0) { $endText4 = ($e4 -join ' | ') }
					$doneMatch = [regex]::Match($endText4, 'reason (\d+)')
					$reason = -1
					if ($doneMatch.Success) { $reason = [int]$doneMatch.Groups[1].Value }
					Add-Result 'J4h' 'The runner of a player who sends no button is timed out by the idle forfeit (30 s after the start of the run): the stage ends because every runner finished (reason 1), not by the 7 minute cap (reason 3)' ($reason -eq 1) ("end line: $endText4")
				}
				catch { Add-Result 'J4a' 'Blue Sphere scenario J4 ran' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
				}

				# --- J3: three connected and occupied player slots; player 3 has no physical input but still gets a real runner
				if (Run-J 'J3') {
				try
				{
					$j3 = Invoke-JScenario 'J3' 5 2 @('128', '0') 3 420
					Test-JScenario $j3 'J3' '2114' 1 'three connected players, including a neutral-input player'
					Test-JSync $j3 'J3' 'three connected players'
					$thirdViews = Get-JViews $j3.Texts.f2
					$thirdOwnRun = @($thirdViews | Where-Object { $_.Role -eq 3 -and $_.View -eq 2 -and $_.Own -eq 0 }).Count
					Add-Result 'J3h' 'Player 3 receives and views a real third runner while sending neutral input' ($thirdOwnRun -ge 3) ("own-run samples while running: $thirdOwnRun; views: " + (($thirdViews | ForEach-Object { $_.View } | Select-Object -Unique) -join ','))
					# The picture of every running player must show his runner (Sonic is blue, the floor orange and brown): count blue pixels where the runner stands
					Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
					$runnerPixels = @{}
					foreach ($k in @('host', 'f1', 'f2'))
					{
						$bmpPath = Join-Path $lastLogs ('J3-' + $k + '-bs-run.bmp')
						$count = -1
						if (Test-Path -LiteralPath $bmpPath)
						{
							$bmp = [System.Drawing.Bitmap]::FromFile($bmpPath)
							$count = 0
							for ($px = [int]($bmp.Width / 2 - 25); $px -lt [int]($bmp.Width / 2 + 25); $px++) { for ($py = [int]($bmp.Height * 0.5); $py -lt [int]($bmp.Height * 0.78); $py++) { $c = $bmp.GetPixel($px, $py); if (($c.B -gt $c.R + 50) -and ($c.B -gt $c.G + 20)) { $count++ } } }
							$bmp.Dispose()
						}
						$runnerPixels[$k] = $count
					}
					$allRunnersVisible = @($runnerPixels.Values | Where-Object { $_ -ge 60 }).Count -eq 3
					Add-Result 'J3m' 'Each of the three player screens visibly draws its own runner' $allRunnersVisible ("blue pixels: host $($runnerPixels['host']), friend 1 $($runnerPixels['f1']), friend 2 $($runnerPixels['f2'])")
				}
				catch { Add-Result 'J3a' 'Blue Sphere scenario J3 ran' $false $_.Exception.Message }
				finally { Stop-StartedProcesses }
				}

				foreach ($name in @('BSMultiHarness', 'CharPickHarness', 'ExtraSlotTestMod'))
				{
					$target = Join-Path (Join-Path $appdata 'mods') $name
					if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
				}
			}

			if ((Wants 'P') -or ($Only -contains 'P3') -or ($Only -contains 'P4') -or ($Only -contains 'T'))
			{
				Write-Step 'P. Three/four-player characters, independent movement, jumping and rendering'
				$partyCounts = @(3, 4)
				if ($Only -contains 'P3' -or $Only -contains 'T') { $partyCounts = @(3) }
				elseif ($Only -contains 'P4') { $partyCounts = @(4) }
				foreach ($count in $partyCounts) {
					$partyTarget = Join-Path $appdata 'mods\PartyHarness'
					if (Test-Path $partyTarget) { Remove-Item -LiteralPath $partyTarget -Recurse -Force }
					Copy-Item (Join-Path $checksDir 'harness\PartyHarness') $partyTarget -Recurse
					$partyMain = Join-Path $partyTarget 'scripts\main.lemon'
					Set-Content -Path $partyMain -Value (Get-Content -Raw $partyMain).Replace('__PLAYER_COUNT__', [string]$count) -Encoding utf8 -NoNewline
					Set-ActiveMods @('PartyHarness', 'DropInCoop')
					$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
					$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
					Set-Content -Path $configPath -Value $configText -Encoding utf8
					Remove-Item $logFile -ErrorAction SilentlyContinue
					$partyGame = Start-GameProcess @{ 'S3AIR_CHECK_CAPTURE_DIR' = (Join-Path $checksDir 'last_logs'); 'S3AIR_CHECK_CAPTURE_PREFIX' = "P$count" }
					[void](Wait-Until { (Read-SharedText $logFile) -match 'CHECK\|run complete\||Invalid memory access|Script assertion failed|Script compile error' -or $partyGame.HasExited } 90)
					$partyLog = Read-SharedText $logFile
					Stop-StartedProcesses
					Set-Content -Path (Join-Path $checksDir "last_logs\P$count-logfile.txt") -Value $partyLog -Encoding utf8
					$errors = [regex]::Match($partyLog, '(?im)^.*(compile error|Unable to resolve|Invalid memory access|Script assertion failed|Invalid VRAM access).*$')
					Add-Result "P${count}L" "$count-player scripts load and finish without errors" (-not $errors.Success -and $partyLog -match 'CHECK\|run complete\|') $(if ($errors.Success) { $errors.Value } else { '' })
					$number = 0
					foreach ($name in @('party actors', 'party control3', 'party control4', 'party jumping', 'party camera', 'party picture', 'party alive', 'party platforms', 'party score', 'party damage', 'party respawn')) {
						++$number
						$entry = [regex]::Match($partyLog, ('CHECK\|' + [regex]::Escape($name) + '\|(PASS|FAIL)\|(.*)'))
						Add-Result "P${count}.$number" "$count players: $name" ($entry.Success -and $entry.Groups[1].Value -eq 'PASS') $(if ($entry.Success) { $entry.Groups[2].Value } else { 'not reported' })
					}
				}
			}

			if (Wants "R")
			{
				Write-Step "R. Reconnect to the existing online session after a transport disconnect"
				$resumed = Invoke-OnlineJoin (New-SessionCode) @{ 'S3AIR_NETPLAY_RECONNECT_TEST' = '1' } 35 'R'
				$forced = $resumed.Log -match 'automated check disconnecting the transport'
				$restored = $resumed.Log -match 'reconnected and restored the existing session'
				$loadedCount = ([regex]::Matches($resumed.Log, 'game state loaded, now at frame')).Count
				Add-Result 'R1' 'A dropped friend reconnects and receives a fresh game snapshot' ($resumed.Reached -and $forced -and $restored -and $loadedCount -ge 2) ("forced disconnect: $forced, restored: $restored, snapshots: $loadedCount")
				$progress = @(Get-FriendFps | Where-Object { $_ -gt 0 })
				Add-Result 'R2' 'The resumed online game continues advancing without sync repairs' ($restored -and $progress.Count -gt 1 -and (Get-FriendRepairs) -eq 0) ("positive frame samples: " + $progress.Count + ", repairs: " + (Get-FriendRepairs))

				Write-Step "R3/R4. Repair an incomplete input-history packet and resume the online game"
				$gapRepair = Invoke-OnlineJoin (New-SessionCode) @{ 'S3AIR_NETPLAY_TEST_FRAME_GAP' = '1' } 35 'R3R4'
				$gapLog = $gapRepair.Log
				$gapLines = @($gapRepair.Lines)
				$gapInjected = ([regex]::Matches($gapLog, 'injecting a one-frame input-history gap')).Count
				$gapRequests = ([regex]::Matches($gapLog, 'asking for a repair')).Count
				$gapAccepted = ([regex]::Matches($gapLog, "client's game drifted away at frame .* sending the game state again")).Count
				$gapLoads = ([regex]::Matches($gapLog, 'game state loaded, now at frame')).Count
				$gapStateLines = @($gapLines | Where-Object { $_ -match '^\[friend\].* state=5 ' })
				$gapSyncFrames = @($gapStateLines | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
				$gapSyncAdvanced = $gapSyncFrames.Count -ge 2 -and (($gapSyncFrames | Measure-Object -Maximum).Maximum -gt ($gapSyncFrames | Measure-Object -Minimum).Minimum)
				$gapTimedOut = -not $gapRepair.Reached
				Add-Result 'R3' 'An incomplete input-history packet triggers exactly one authoritative repair' ($gapRepair.Reached -and $gapInjected -eq 1 -and $gapRequests -eq 1 -and $gapAccepted -eq 1 -and $gapLoads -eq 2) ("timed out: $gapTimedOut; injected: $gapInjected; repair requests: $gapRequests; host acceptances: $gapAccepted; state loads: $gapLoads")
				Add-Result 'R4' 'The friend resumes in state 5 and advances its sync frame after repair' ($gapRepair.Reached -and $gapLoads -eq 2 -and $gapStateLines.Count -gt 0 -and $gapSyncAdvanced) ("timed out: $gapTimedOut; state=5 samples after join: $($gapStateLines.Count); sync frames: " + $(if ($gapSyncFrames.Count -gt 0) { $gapSyncFrames -join ',' } else { 'none' }))
				Write-Step "R5/R6. Retry a corrupted loaded snapshot"
				$hashRepair = Invoke-OnlineJoin (New-SessionCode) @{ 'S3AIR_NETPLAY_TEST_SNAPSHOT_HASH' = '1' } 35 'R5R6'
				$hashInjected = ([regex]::Matches($hashRepair.Log, 'changed the loaded snapshot before acknowledgement')).Count
				$hashRetries = ([regex]::Matches($hashRepair.Log, 'loaded state hash mismatch at frame .*?, retrying snapshot')).Count
				$hashLoads = ([regex]::Matches($hashRepair.Log, 'game state loaded, now at frame')).Count
				$hashSuccess = ([regex]::Matches($hashRepair.Log, 'host: client loaded the game state, resuming at frame')).Count
				$hashStateLines = @($hashRepair.Lines | Where-Object { $_ -match '^\[friend\].* state=5 ' })
				$hashSyncFrames = @($hashStateLines | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
				$hashAdvanced = $hashSyncFrames.Count -ge 2 -and (($hashSyncFrames | Measure-Object -Maximum).Maximum -gt ($hashSyncFrames | Measure-Object -Minimum).Minimum)
				Add-Result 'R5' 'A corrupted snapshot is retried once and accepted by the host' ($hashRepair.Reached -and $hashInjected -eq 1 -and $hashRetries -eq 1 -and $hashLoads -eq 2 -and $hashSuccess -eq 1) ("injected: $hashInjected; retries: $hashRetries; loads: $hashLoads; host successes: $hashSuccess")
				Add-Result 'R6' 'The friend advances its sync frame after the snapshot retry' ($hashRepair.Reached -and $hashLoads -eq 2 -and $hashAdvanced) ("state=5 samples: $($hashStateLines.Count); sync frames: " + ($hashSyncFrames -join ','))

				Write-Step "R7/R8. Reconnect after a second drop before the snapshot arrives"
				$earlyDrop = Invoke-OnlineJoin (New-SessionCode) @{ 'S3AIR_NETPLAY_RECONNECT_TEST' = '1'; 'S3AIR_NETPLAY_TEST_RECONNECT_DROP' = '1' } 35 'R7R8'
				$earlyInjected = ([regex]::Matches($earlyDrop.Log, 'dropping the reconnected transport before the snapshot')).Count
				$earlyLoads = ([regex]::Matches($earlyDrop.Log, 'game state loaded, now at frame')).Count
				$earlyRestored = ([regex]::Matches($earlyDrop.Log, 'reconnected and restored the existing session')).Count
				$earlyHostClosed = $earlyDrop.Log -match 'giving up,.*host closed'
				$earlyFrames = @($earlyDrop.Lines | Where-Object { $_ -match '^\[friend\].* state=5 ' } | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
				$earlyAdvanced = $earlyFrames.Count -ge 2 -and (($earlyFrames | Measure-Object -Maximum).Maximum -gt ($earlyFrames | Measure-Object -Minimum).Minimum)
				Add-Result 'R7' 'A second drop before the reconnect snapshot keeps the game reconnect alive' ($earlyDrop.Reached -and $earlyInjected -eq 1 -and $earlyRestored -eq 1 -and $earlyLoads -eq 2 -and -not $earlyHostClosed) ("injected: $earlyInjected; restored: $earlyRestored; snapshots: $earlyLoads")
				Add-Result 'R8' 'The friend advances after the interrupted reconnect' ($earlyDrop.Reached -and $earlyAdvanced) ("sync frames: " + ($earlyFrames -join ','))

				Write-Step "R9/R10. Drop the first authenticated connection before the lobby state"
				$initialDrop = Invoke-OnlineJoin (New-SessionCode) @{ 'S3AIR_NETPLAY_TEST_INITIAL_LOBBY_DROP' = '1' } 25 'R9R10'
				$initialInjected = ([regex]::Matches($initialDrop.Log, 'dropping the first authenticated transport before the lobby state')).Count
				$initialRejoined = $initialDrop.Log -match 'reconnected to the lobby, back in player slot 2'
				$initialFrames = @($initialDrop.Lines | Where-Object { $_ -match '^\[friend\].* state=5 ' } | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
				$initialAdvanced = $initialFrames.Count -ge 2 -and (($initialFrames | Measure-Object -Maximum).Maximum -gt ($initialFrames | Measure-Object -Minimum).Minimum)
				Add-Result 'R9' 'A drop before the first lobby state reconnects to the authenticated slot' ($initialInjected -eq 1 -and $initialRejoined) ("injected: $initialInjected; rejoined: $initialRejoined")
				Add-Result 'R10' 'The game starts and sync advances after the early lobby drop' ($initialDrop.Reached -and $initialAdvanced -and (Get-FriendRepairs) -eq 0) ("sync frames: " + ($initialFrames -join ','))
			}

			if ((Wants 'R') -or ($Only -contains 'R11'))
			{
				Write-Step 'R11/R12. The host presses START GAME while a friend is still reconnecting'
				Set-Content -Path $configPath -Value $savedConfigText -Encoding utf8 -NoNewline		# (an earlier stage may leave its own start-up config, and the lobby switches need the normal main menu)
				Set-ActiveMods @('DropInCoop')
				Stop-StartedProcesses
				$lastLogs = Join-Path $checksDir 'last_logs'
				New-Item -ItemType Directory -Path $lastLogs -Force | Out-Null
				$r11Suffixes = @('_rhost', '_rf1', '_rf2')
				foreach ($suffix in $r11Suffixes) { Remove-Item (Join-Path $appdata ('logfile' + $suffix + '.txt')), (Join-Path $appdata ('online_log' + $suffix + '.txt')) -ErrorAction SilentlyContinue }
				try
				{
					# Three players, because the host cannot start a game whose only friend is away. START GAME comes 35 seconds after the first friend is in. The second friend
					# (player 3, who picks Sonic instead of the slot's own Knuckles) drops a few seconds after joining and stays away until the game is running.
					$r11Code = New-SessionCode
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $r11Code; 'S3AIR_LOGNAME' = '_rhost'; 'S3AIR_LOBBY_AUTOSTART' = '35'; 'S3AIR_LOBBY_AUTOGAME' = '0x0001'; 'S3AIR_NETPLAY_TEST_JOIN_ON_KEYFRAME' = '1' })
					Start-Sleep -Seconds 10
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $r11Code; 'S3AIR_LOGNAME' = '_rf1' })
					[void](Wait-Until { (Get-NetLog '_rhost') -match 'a friend proved the code and is player 2' } 90)
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $r11Code; 'S3AIR_LOGNAME' = '_rf2'; 'S3AIR_CHARACTER' = 'sonic'; 'S3AIR_NETPLAY_LOBBY_DROP_TEST' = '1'; 'S3AIR_NETPLAY_TEST_REJOIN_DELAY' = '40' })
					$r11Lines = { @((Read-SharedText (Join-Path $appdata 'online_log_rf2.txt')) -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* state=5 ' }) }
					$r11Playing = Wait-Until { @(& $r11Lines).Count -gt 0 } 180
					if ($r11Playing) { Start-Sleep -Seconds 25 }
					$r11HostText = Get-NetLog '_rhost'
					$r11FriendText = Get-NetLog '_rf2'
					$r11State = @(& $r11Lines)
				}
				finally
				{
					Stop-StartedProcesses
					foreach ($suffix in $r11Suffixes) { Copy-Item (Join-Path $appdata ('logfile' + $suffix + '.txt')) (Join-Path $lastLogs ('R11' + $suffix + '.txt')) -Force -ErrorAction SilentlyContinue }
				}
				$r11ReservedAt = $r11HostText.IndexOf('the slot is reserved for reconnection')
				$r11StartedAt = $r11HostText.IndexOf('Netplay host: starting game')
				$r11BackAt = $r11HostText.IndexOf('friend came back, getting its kept player slot 3')
				$r11WasAway = ($r11ReservedAt -ge 0) -and ($r11StartedAt -gt $r11ReservedAt) -and ($r11BackAt -gt $r11StartedAt)
				$r11HostPicks = [regex]::Match($r11HostText, 'characters of this game: [^\r\n]*').Value
				$r11FriendPicks = [regex]::Match($r11FriendText, 'characters of this game: [^\r\n]*').Value
				Add-Result 'R11' 'A friend who is reconnecting when the host starts keeps the character it picked' ($r11WasAway -and ($r11HostPicks -match 'player 3 SONIC') -and ($r11FriendPicks -match 'player 3 SONIC')) ("away at the start: $r11WasAway; host: $r11HostPicks; friend: $r11FriendPicks")
				$r11Frames = @($r11State | ForEach-Object { $m = [regex]::Match($_, 'last sync ok at frame (\d+)'); if ($m.Success) { [int]$m.Groups[1].Value } })
				$r11Advanced = $r11Frames.Count -ge 2 -and (($r11Frames | Measure-Object -Maximum).Maximum -gt ($r11Frames | Measure-Object -Minimum).Minimum)
				$r11Repairs = @($r11State | Where-Object { $_ -match ' repairs=[1-9]' }).Count
				Add-Result 'R12' 'That friend joins the running game and stays in sync' ($r11Playing -and $r11Advanced -and $r11Repairs -eq 0) ("sync frames: " + ($r11Frames -join ',') + "; lines with repairs: $r11Repairs")
			}

			if (Wants 'I')
			{
				Write-Step "I. With two players online, the friend's screen follows the friend's own character"
				Set-Content -Path $configPath -Value $savedConfigText -Encoding utf8 -NoNewline		# (an earlier stage may leave its own start-up config, and the lobby switches need the normal main menu)
				Set-ActiveMods @('DropInCoop')
				Stop-StartedProcesses
				$lastLogs = Join-Path $checksDir 'last_logs'
				$viewDirs = @{}
				foreach ($role in 'host', 'friend')
				{
					$viewDirs[$role] = Join-Path $lastLogs ('I-' + $role)
					if (Test-Path -LiteralPath $viewDirs[$role]) { Remove-Item -LiteralPath $viewDirs[$role] -Recurse -Force }
					New-Item -ItemType Directory -Path $viewDirs[$role] -Force | Out-Null
				}
				foreach ($suffix in @('_ihost', '_ifriend')) { Remove-Item (Join-Path $appdata ('logfile' + $suffix + '.txt')), (Join-Path $appdata ('online_log' + $suffix + '.txt')) -ErrorAction SilentlyContinue }
				try
				{
					# The host stands still in Hydrocity; the friend holds Right, so the two characters end up far apart and the two screens must differ
					$iCode = New-SessionCode
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'hostlan'; 'S3AIR_LOBBY_CODE' = $iCode; 'S3AIR_LOGNAME' = '_ihost'; 'S3AIR_LOBBY_AUTOSTART' = '8'; 'S3AIR_LOBBY_AUTOGAME' = '0x0100'; 'S3AIR_SHOT_DIR' = $viewDirs.host })
					Start-Sleep -Seconds 8
					[void](Start-GameProcess @{ 'S3AIR_LOBBY_OPEN' = 'join'; 'S3AIR_LOBBY_CODE' = $iCode; 'S3AIR_LOGNAME' = '_ifriend'; 'S3AIR_NETPLAY_TEST_INPUT' = '0x0008'; 'S3AIR_SHOT_DIR' = $viewDirs.friend })
					$iPlaying = Wait-Until { (Read-SharedText (Join-Path $appdata 'online_log_ifriend.txt')) -match '(?m)^\[friend\].* state=5 .* mode=0c ' } 120
					if ($iPlaying) { Start-Sleep -Seconds 12 }
					foreach ($role in 'host', 'friend') { Set-Content -LiteralPath (Join-Path $viewDirs[$role] 'shot.request') -Value 'view' -Encoding ascii -NoNewline }
					$iShots = Wait-Until { (Test-Path (Join-Path $viewDirs.host 'view.bmp')) -and (Test-Path (Join-Path $viewDirs.friend 'view.bmp')) } 20
					Start-Sleep -Seconds 5
					$iFriendLog = Read-SharedText (Join-Path $appdata 'online_log_ifriend.txt')
				}
				finally { Stop-StartedProcesses }
				$iDifferent = 0.0
				if ($iShots)
				{
					Add-Type -AssemblyName System.Drawing
					$a = [System.Drawing.Bitmap]::new((Join-Path $viewDirs.host 'view.bmp'))
					$b = [System.Drawing.Bitmap]::new((Join-Path $viewDirs.friend 'view.bmp'))
					try
					{
						$total = 0; $changed = 0
						if ($a.Width -eq $b.Width -and $a.Height -eq $b.Height)
						{
							for ($y = 0; $y -lt $a.Height; $y += 3) { for ($x = 0; $x -lt $a.Width; $x += 3) { $p = $a.GetPixel($x, $y); $q = $b.GetPixel($x, $y); ++$total; if ([Math]::Abs($p.R - $q.R) + [Math]::Abs($p.G - $q.G) + [Math]::Abs($p.B - $q.B) -gt 40) { ++$changed } } }
						}
						if ($total -gt 0) { $iDifferent = $changed / $total }
					}
					finally { $a.Dispose(); $b.Dispose() }
				}
				Add-Result 'I1' "With two players online, the friend's screen is its own view, not a copy of the host's" ($iPlaying -and $iShots -and $iDifferent -gt 0.25) ("in a level: $iPlaying; pictures: $iShots; pixels that differ: " + [Math]::Round($iDifferent * 100) + " percent (pictures in checks\last_logs\I-host and I-friend)")
				$iRepairs = @($iFriendLog -split "`r?`n" | Where-Object { $_ -match '^\[friend\].* repairs=[1-9]' }).Count
				Add-Result 'I2' 'The two games stay in sync while their screens differ' ($iPlaying -and $iRepairs -eq 0) ("log lines with repairs: $iRepairs")
			}

			if (Wants "E")
			{
			Write-Step "E. Online play with a bad connection (250 ms delay, 5 percent packet loss)"

			$lagged = Invoke-OnlineJoin (New-SessionCode) @{ "S3AIR_NET_LAG" = "250"; "S3AIR_NET_LOSS" = "5" } 25 "E1"
			$fps = @(Get-FriendFps)
			$minFps = if ($fps.Count -gt 0) { ($fps | Measure-Object -Minimum).Minimum } else { 0 }
			$lagRepairs = Get-FriendRepairs
			$lagAborted = $lagged.Log -match "aborting"
			Add-Result "E1" "Connection and game survive a bad connection" ($lagged.Reached -and -not $lagAborted) ("in game: " + $lagged.Reached + ", aborted: " + $lagAborted)
			Add-Result "E2" "Game keeps at least 30 frames per second with the bad connection" ($fps.Count -gt 0 -and $minFps -ge 30) $(if ($fps.Count -gt 0) { "lowest friend fps: " + [math]::Round($minFps, 1) + "; complete steady-state samples: " + $fps.Count } else { 'No complete steady-state FPS samples; performance could not be measured.' })
			Add-Result "E3" "No repairs needed with the bad connection" ($lagged.Reached -and ($lagRepairs -eq 0)) ("repairs: " + $lagRepairs)
			}

			# ---------------------------------------------------------------------------------------------------
			if (Wants "F")
			{
			Write-Step "F. Score, rings, teamwork and the start of Angel Island (game scripts, one window)"

			$harnessTarget = Join-Path $appdata "mods\ChecksHarness"
			if (Test-Path $harnessTarget) { Remove-Item $harnessTarget -Recurse -Force }
			Copy-Item $harnessSource $harnessTarget -Recurse
			if ($Only -contains 'T') {
				$probeMain = Join-Path $harnessTarget 'scripts\main.lemon'
				$probeText = (Get-Content -Raw $probeMain).Replace('constant bool Checks.THREE_PLAYER_PROBE = false', 'constant bool Checks.THREE_PLAYER_PROBE = true')
				Set-Content -Path $probeMain -Value $probeText -Encoding utf8 -NoNewline
			}
			Set-ActiveMods @("ChecksHarness", "DropInCoop")
			# The checks start Angel Island 1 themselves, so no developer save state may be loaded instead
			$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
			$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
			Set-Content -Path $configPath -Value $configText -Encoding utf8
			Remove-Item $logFile -ErrorAction SilentlyContinue
			Stop-StartedProcesses

			$game1 = Start-GameProcess @{}
			$finishedRun = Wait-Until { (Read-SharedText $logFile) -match 'CHECK\|run complete\||Invalid memory access|Script assertion failed|Script compile error|Unable to resolve identifier' -or $game1.HasExited } 300
			$logText = Read-SharedText $logFile
			Stop-StartedProcesses

			$reports = @{}
			foreach ($line in @($logText -split "`r?`n"))
			{
				$match = [regex]::Match($line, 'CHECK\|([^|]*)\|(PASS|FAIL)\|(.*)$')
				if ($match.Success) { $reports[$match.Groups[1].Value] = [pscustomobject]@{ Passed = ($match.Groups[2].Value -eq "PASS"); Detail = $match.Groups[3].Value } }
			}

			$compileProblems = @([regex]::Matches($logText, '(?im)^.*(compile error|Unable to resolve|Unknown function|Parenthesis not matching|Caused in file|Failed to load|Invalid memory access|Script assertion failed|Invalid VRAM access).*$') | ForEach-Object { $_.Value.Trim() })
			Add-Result "F1" "Co-op scripts load in the game without errors" ($finishedRun -and $reports.ContainsKey("run complete") -and ($compileProblems.Count -eq 0)) `
				$(if ($compileProblems.Count -gt 0) { $compileProblems[0] } elseif (-not $finishedRun) { "the game did not finish the checks (check for an error window)" } else { "" })

			$gameChecks = @(
				@{ Id = "F2"; Name = "aiz start join"; Title = "Player 2 joins at the start of Angel Island while Sonic has not moved" },
				@{ Id = "F4"; Name = "score separate per player"; Title = "Score is kept separately for each player" },
				@{ Id = "F5"; Name = "rings separate per player"; Title = "Getting hurt only costs the rings of the player who got hurt" },
				@{ Id = "F6"; Name = "off screen ghost hidden while joined"; Title = "The off screen indicator for player 2 is hidden while he is playing" },
				@{ Id = "F7"; Name = "empty plane queue"; Title = "A clipped empty tile update emits no malformed queue entry" },
				@{ Id = "F8"; Name = "partner rescue"; Title = "Both players can request rescue with hold, cancel and cooldown" },
				@{ Id = "F9"; Name = "rescue safety"; Title = "Rescue rejects airborne, attached and scripted destinations" },
				@{ Id = "F10"; Name = "shared checkpoint"; Title = "Player 2 saves a shared checkpoint using their camera and layer" },
				@{ Id = "F11"; Name = "independent respawn"; Title = "Both players independently respawn at the shared checkpoint" },
				@{ Id = "F12"; Name = "boss regroup"; Title = "Boss entry regroups an off-screen partner once" },
				@{ Id = "F13"; Name = "team carry"; Title = "Tails carry requires consent and has an explicit release" },
				@{ Id = "F14"; Name = "character move controls"; Title = "Character moves use the configured inputs and velocity profiles" },
				@{ Id = "F15"; Name = "shared power-up eligibility"; Title = "Positive monitor effects can be shared without sharing Robotnik effects" },
				@{ Id = "F16"; Name = "coordinated boss hits"; Title = "Two different players complete a coordinated boss phase" },
				@{ Id = "F17"; Name = "shared monitor effect applied"; Title = "A shared rings monitor effect is applied only to player two" }
				@{ Id = "F18"; Name = "player two opens monitor"; Title = "Player two opens a monitor collision and owns its effect" }
				# Pending, not listed until the death/respawn work is done (the harness already reports them): "respawn beside a teammate" (the main character
				# before a checkpoint; fails today) and "converted player two death" (needs hud.dirty.lives counting: with infinite lives on it proves nothing).
			)
			if ($Only -contains 'T') {
				$gameChecks += @(
					@{ Id = 'T1'; Name = 'three player Sonic'; Title = 'Player 1 is Sonic' },
					@{ Id = 'T2'; Name = 'three player Tails'; Title = 'Player 2 is Tails' },
					@{ Id = 'T3'; Name = 'three player Knuckles'; Title = 'A third playable Knuckles exists alongside Sonic and Tails' }
				)
			}
			foreach ($check in $gameChecks)
			{
				if ($reports.ContainsKey($check.Name))
				{
					Add-Result $check.Id $check.Title $reports[$check.Name].Passed $reports[$check.Name].Detail
				}
				else
				{
					Add-Result $check.Id $check.Title $false "not reported by the game"
				}
			}
			Save-RunLogs "F"
			}

			# ---------------------------------------------------------------------------------------------------
			# Vanilla check (stage V): the IceCap 1 end teleport with only the game loaded (no co-op mod). Tells whether a crash there is the game's own.
			if (Wants "V")
			{
			Write-Step "V. Vanilla game (no co-op mod): IceCap 1 end teleport"
			$vanillaTarget = Join-Path $appdata "mods\TeleportHarness"
			if (Test-Path $vanillaTarget) { Remove-Item $vanillaTarget -Recurse -Force }
			Copy-Item (Join-Path $checksDir "harness\TeleportHarness") $vanillaTarget -Recurse
			$vanillaMain = Join-Path $vanillaTarget "scripts\main.lemon"
			Set-Content -Path $vanillaMain -Value (Get-Content -Raw $vanillaMain).Replace("__ZONE_ACT__", "0x0500") -Encoding utf8 -NoNewline
			Set-ActiveMods @("TeleportHarness")
			$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
			$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
			Set-Content -Path $configPath -Value $configText -Encoding utf8
			Remove-Item $logFile -ErrorAction SilentlyContinue
			Stop-StartedProcesses

			$vanillaGame = Start-GameProcess @{}
			$vanillaFinished = Wait-Until { $t = Read-SharedText $logFile; ($t -match 'CHECK\|run complete\|') -or ($t -match 'Invalid VRAM') -or $vanillaGame.HasExited } 150
			$vanillaLog = Read-SharedText $logFile
			Stop-StartedProcesses
			Set-Content -Path (Join-Path $checksDir "last_logs\V1-logfile.txt") -Value $vanillaLog -Encoding utf8
			$vanillaCrashed = $vanillaLog -match 'Invalid VRAM'
			$vanillaDone = $vanillaLog -match 'CHECK\|run complete\|'
			Add-Result "V1" "Vanilla game: the IceCap 1 end teleport runs without a VRAM error" ($vanillaDone -and -not $vanillaCrashed) $(if ($vanillaCrashed) { "the game itself crashes: " + [regex]::Match($vanillaLog, 'Invalid VRAM[^\r\n]*').Value } elseif (-not $vanillaDone) { "did not finish (an error window?)" } else { "" })
			}

			# Boss test (stage H): Sonic is moved to the end of each act and runs into the boss. Pass: the boss starts, the screen is one
			# shared view there, and both players are alive. Screenshots are saved next to the logs for a look at the picture.
			if ((Wants "H") -or (@($Only | Where-Object { $_ -match '^H\d\d$' }).Count -gt 0))
			{
			Write-Step "H. Boss at the end of each act (one game window per act, with screenshots)"

			$bossHarnessSource = Join-Path $checksDir "harness\BossHarness"
			$bossLogFolder = Join-Path $checksDir "last_logs"
			New-Item -ItemType Directory -Force -Path $bossLogFolder | Out-Null
			$bossTargets = @(
				@{ Id = "H01"; Code = "0x0001"; Name = "Angel Island 1" },
				@{ Id = "H02"; Code = "0x0001"; Name = "Angel Island 2" },
				@{ Id = "H03"; Code = "0x0100"; Name = "Hydrocity 1" },
				@{ Id = "H04"; Code = "0x0101"; Name = "Hydrocity 2" },
				@{ Id = "H05"; Code = "0x0200"; Name = "Marble Garden 1" },
				@{ Id = "H06"; Code = "0x0201"; Name = "Marble Garden 2" },
				@{ Id = "H07"; Code = "0x0300"; Name = "Carnival Night 1" },
				@{ Id = "H08"; Code = "0x0301"; Name = "Carnival Night 2" },
				@{ Id = "H09"; Code = "0x0400"; Name = "Flying Battery 1" },
				@{ Id = "H10"; Code = "0x0401"; Name = "Flying Battery 2" },
				@{ Id = "H11"; Code = "0x0501"; Apparent = "0x0500"; Name = "IceCap 1" },
				@{ Id = "H12"; Code = "0x0501"; Name = "IceCap 2" },
				@{ Id = "H13"; Code = "0x0600"; Name = "Launch Base 1" },
				@{ Id = "H14"; Code = "0x0601"; Name = "Launch Base 2" },
				@{ Id = "H15"; Code = "0x0700"; Name = "Mushroom Hill 1" },
				@{ Id = "H16"; Code = "0x0701"; Name = "Mushroom Hill 2" },
				@{ Id = "H17"; Code = "0x0800"; Name = "Sandopolis 1" },
				@{ Id = "H18"; Code = "0x0801"; Name = "Sandopolis 2" },
				@{ Id = "H19"; Code = "0x0900"; Name = "Lava Reef 1" },
				@{ Id = "H20"; Code = "0x1600"; Name = "Lava Reef boss" },
				@{ Id = "H21"; Code = "0x0a00"; Name = "Sky Sanctuary" },
				@{ Id = "H22"; Code = "0x0b00"; Name = "Death Egg 1" },
				@{ Id = "H23"; Code = "0x0b01"; Name = "Death Egg 2" }
			)
			$bossFilter = @($Only | Where-Object { $_ -match '^H\d\d$' })
			foreach ($act in $bossTargets)
			{
				if ($bossFilter.Count -gt 0 -and -not ($bossFilter -contains $act.Id)) { continue }
				$bossHarnessTarget = Join-Path $appdata "mods\BossHarness"
				if (Test-Path $bossHarnessTarget) { Remove-Item $bossHarnessTarget -Recurse -Force }
				Copy-Item $bossHarnessSource $bossHarnessTarget -Recurse
				$bossMainPath = Join-Path $bossHarnessTarget "scripts\main.lemon"
				$bossFixtures = Get-Content -Raw (Join-Path $checksDir 'boss_fixtures.json') | ConvertFrom-Json
				$bossFixture = $bossFixtures.($act.Id)
				if (-not $bossFixture) {
					Add-Result $act.Id ("Boss at the end of " + $act.Name) $false 'No source-derived approach fixture; boss coverage remains incomplete.'
					continue
				}
				Set-Content -Path $bossMainPath -Value (Get-Content -Raw $bossMainPath).Replace("__ZONE_ACT__", $act.Code).Replace("__END_FRAME__", "900").Replace('__BOSS_START_X__', $bossFixture.x).Replace('__BOSS_START_Y__', $bossFixture.y).Replace('__BOSS_ADDRESS__', $bossFixture.address).Replace('__BOSS_TARGET_X__', $bossFixture.targetX).Replace('__BOSS_TARGET_Y__', $bossFixture.targetY) -Encoding utf8 -NoNewline
				Set-ActiveMods @("BossHarness", "DropInCoop")
				$configText = $savedConfigText.Replace('"StartPhase": "2"', '"StartPhase": "3"')
				$configText = [regex]::Replace($configText, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
				Set-Content -Path $configPath -Value $configText -Encoding utf8
				Remove-Item $logFile -ErrorAction SilentlyContinue
				Stop-StartedProcesses

				$bossGame = Start-GameProcess @{ 'S3AIR_CHECK_CAPTURE_DIR' = (Join-Path $checksDir 'last_logs'); 'S3AIR_CHECK_CAPTURE_PREFIX' = $act.Id }
				$roamShot = $false
				$bossShot = $false
				$deadline = (Get-Date).AddSeconds(180)
				while ((Get-Date) -lt $deadline -and -not $bossGame.HasExited)
				{
					$bossText = Read-SharedText $logFile
					if ($bossText -match 'CHECK\|run complete\|') { break }
					if (-not $roamShot -and $bossText -match 'diag boss\|PASS\|f300 ')
					{
						$roamShot = Save-GameScreenshot $bossGame (Join-Path $bossLogFolder ($act.Id + "-roaming.png"))
					}
					if ($bossText -match 'Invalid VRAM|Script assertion failed|Script compile error|Unable to resolve identifier')
					{
						# The error window is shown on top of the game: keep its picture, the game cannot continue
						Start-Sleep -Milliseconds 800
						Save-ScreenPicture (Join-Path $bossLogFolder ($act.Id + "-error.png"))
						break
					}
					if (-not $bossShot -and $bossText -match 'diag boss\|PASS\|f\d+ boss 1 [^\r\n]*hits[1-9]')
					{
						$bossShot = Save-GameScreenshot $bossGame (Join-Path $bossLogFolder ($act.Id + "-boss.png"))
					}
					Start-Sleep -Milliseconds 300
				}
				$bossFinished = ((Read-SharedText $logFile) -match 'CHECK\|run complete\|')
				$bossLog = Read-SharedText $logFile
				Stop-StartedProcesses
				Set-Content -Path (Join-Path $bossLogFolder ($act.Id + "-logfile.txt")) -Value $bossLog -Encoding utf8

				$bossMatch = [regex]::Match($bossLog, 'CHECK\|boss test\|(PASS|FAIL)\|(.*)')
				$bossErrors = @([regex]::Matches($bossLog, '(?im)^.*(Invalid VRAM access|Script assertion failed|Caused during|compile error|Unable to resolve|Failed to load).*$') | ForEach-Object { $_.Value.Trim() })
				if ($bossMatch.Success)
				{
					$bossPassed = ($bossMatch.Groups[1].Value -eq "PASS") -and ($bossErrors.Count -eq 0)
					$bossDetail = $bossMatch.Groups[2].Value
					if ($bossErrors.Count -gt 0) { $bossDetail = $bossErrors[0] + " -- " + $bossDetail }
				}
				else
				{
					$bossPassed = $false
					$bossDetail = $(if ($bossErrors.Count -gt 0) { $bossErrors[0] } elseif (-not $bossFinished) { "the game did not finish (an error window?)" } else { "no result reported" })
				}
					Add-Result $act.Id ("Boss scene in " + $act.Name + " (four players, one shared screen; route not covered)") $bossPassed $bossDetail
					$captureMatch = [regex]::Match($bossLog, 'CHECK\|boss render capture\|(PASS|FAIL)\|(.*)')
					Add-Result ($act.Id + 'V') ($act.Name + ': engine framebuffer captured during the boss view') ($captureMatch.Success -and $captureMatch.Groups[1].Value -eq 'PASS') $(if ($captureMatch.Success) { $captureMatch.Groups[2].Value } else { 'boss view capture was not reported' })
			}
			}

		}
	}
	finally
	{
		Stop-StartedProcesses
		if ($null -ne $savedModsText) { Set-Content -Path $savedMods -Value $savedModsText -Encoding utf8 } elseif (Test-Path $savedMods) { Remove-Item $savedMods -Force }
		Set-Content -Path $configPath -Value $savedConfigText -Encoding utf8 -NoNewline
		if (Test-Path -LiteralPath $recoveryPath) { Remove-Item -LiteralPath $recoveryPath -Force }
		$harnessInstalled = Join-Path $appdata "mods\ChecksHarness"
		if (Test-Path $harnessInstalled) { Remove-Item $harnessInstalled -Recurse -Force }
		$vanillaInstalled = Join-Path $appdata "mods\TeleportHarness"
		if (Test-Path $vanillaInstalled) { Remove-Item $vanillaInstalled -Recurse -Force }
		$bossHarnessInstalled = Join-Path $appdata "mods\BossHarness"
		if (Test-Path $bossHarnessInstalled) { Remove-Item $bossHarnessInstalled -Recurse -Force }
		$actHarnessInstalled = Join-Path $appdata "mods\ActHarness"
		if (Test-Path $actHarnessInstalled) { Remove-Item $actHarnessInstalled -Recurse -Force }
		$partyHarnessInstalled = Join-Path $appdata 'mods\PartyHarness'
		if (Test-Path $partyHarnessInstalled) { Remove-Item -LiteralPath $partyHarnessInstalled -Recurse -Force }
		$netPartyHarnessInstalled = Join-Path $appdata 'mods\NetPartyHarness'
		if (Test-Path $netPartyHarnessInstalled) { Remove-Item -LiteralPath $netPartyHarnessInstalled -Recurse -Force }
		foreach ($leftover in @('CharPickHarness', 'ExtraSlotTestMod', 'BSMultiHarness')) { $leftoverPath = Join-Path $appdata ("mods\" + $leftover); if (Test-Path $leftoverPath) { Remove-Item -LiteralPath $leftoverPath -Recurse -Force } }
		if (Test-Path -LiteralPath $testHooksMarker) { Remove-Item -LiteralPath $testHooksMarker -Force }
		Write-Host ""
		Write-Host "Your mod list, config and settings were put back." -ForegroundColor DarkGray
	}
}
catch
{
	Add-Result "X1" "The check run completed" $false $_.Exception.Message
}

# ---------------------------------------------------------------------------------------------------------------
# Online stages: run against the stable online fork in a child run (it needs the mutex, so this run lets go of it meanwhile)

if ($delegatedOnlineWanted.Count -gt 0)
{
	Write-Step ("Online stages " + ($delegatedOnlineWanted -join ',') + ": run against the stable online fork in a child run")
	$childReport = Join-Path $checksDir "online_stable_runtime_report.txt"
	Remove-Item -LiteralPath $childReport -ErrorAction SilentlyContinue
	$childRoot = Join-Path $root "sonic3air_online_stable_source"
	try
	{
		$checkRunMutex.ReleaseMutex()
		$childArguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $checksDir 'run_checks.ps1'), '-RuntimeOnly', '-EngineRoot', $childRoot, '-Only', ($delegatedOnlineWanted -join ','))
		& powershell @childArguments 2>&1 | ForEach-Object { Write-Host $_ }
		$childExit = $LASTEXITCODE
	}
	finally { [void]$checkRunMutex.WaitOne(60000) }
	$childMerged = 0; $childFails = 0
	if (Test-Path -LiteralPath $childReport)
	{
		foreach ($childLine in Get-Content -LiteralPath $childReport)
		{
			$childMatch = [regex]::Match($childLine, '^(PASS|FAIL)\s+(\S+)\s+(.*?)(\s+--\s+(.*))?$')
			if ($childMatch.Success) { $childMerged++; if ($childMatch.Groups[1].Value -eq "FAIL") { $childFails++ }; $results.Add([pscustomobject]@{ Id = $childMatch.Groups[2].Value; Title = $childMatch.Groups[3].Value; Passed = ($childMatch.Groups[1].Value -eq 'PASS'); Detail = $childMatch.Groups[5].Value }) | Out-Null }
		}
	}
	if (($childMerged -eq 0) -or (($childExit -ne 0) -and ($childFails -eq 0)))
	{
		Add-Result 'ONL' 'The online stages ran against the stable fork and reported results' $false ("child exit code $childExit, " + $childMerged + " result lines read from online_stable_runtime_report.txt")
	}
}

# ---------------------------------------------------------------------------------------------------------------
# Report

$passedCount = @($results | Where-Object { $_.Passed }).Count
$total = $results.Count
$allPassed = ($passedCount -eq $total) -and ($total -gt 0)

$lines = @()
$lines += "Sonic 3 A.I.R. Drop-In Co-op automated checks - " + (Get-Date -Format "yyyy-MM-dd HH:mm")
$lines += ""
foreach ($result in $results)
{
	$mark = if ($result.Passed) { "PASS" } else { "FAIL" }
	$lines += ($mark + "  " + $result.Id.PadRight(4) + " " + $result.Title + $(if ($result.Detail) { "  -- " + $result.Detail } else { "" }))
}
$lines += ""
$lines += ("Result: " + $passedCount + " of " + $total + " passed. " + $(if ($allPassed) { "EXECUTED CHECKS PASSED. Coverage limits are listed in CHECKLIST.md." } else { "NOT READY, see the FAIL lines." }))
Set-Content -Path $reportPath -Value $lines -Encoding utf8

Write-Host ""
Write-Host ("Result: " + $passedCount + " of " + $total + " checks passed.") -ForegroundColor $(if ($allPassed) { "Green" } else { "Red" })
Write-Host ("Report: " + $reportPath)
Write-Host ""

$checkRunMutex.ReleaseMutex()
$checkRunMutex.Dispose()
if ($allPassed) { exit 0 } else { exit 1 }
