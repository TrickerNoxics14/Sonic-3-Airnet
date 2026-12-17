# Walks through the zones: for every act, one game window pretends to be an online game of four players, spreads them out and looks through each player's view in turn
# (checks\harness\ZoneViewsHarness). Saves a picture of each view and a 2x2 sheet per act to checks\last_logs\zone_views, and reports per act:
#   scripts load and run without errors, the four players join, the views come on (or the act has no views of its own: one shared camera),
#   and four different, non-empty pictures.
# It uses the stable online build, changes the game's config and mod list for the run, and puts them back (also from checks\.run-recovery.json after an interruption).
param(
	[string[]]$Acts = @('0x0000','0x0001','0x0100','0x0101','0x0200','0x0201','0x0300','0x0301','0x0400','0x0401','0x0500','0x0501','0x0600','0x0601','0x0700','0x0701','0x0800','0x0801','0x0900','0x0901','0x0a00','0x0b00','0x0b01'),
	[int]$TimeoutSeconds = 150
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$checksDir = $PSScriptRoot
$root = Split-Path -Parent $checksDir
$game = Join-Path $root 'sonic3air_online_stable_source\Oxygen\sonic3air'
$exe = Join-Path $game 'bin\Release_x64\Sonic3AIR.exe'
$appdata = Join-Path $env:APPDATA 'Sonic3AIR'
$configPath = Join-Path $game 'config.json'
$activePath = Join-Path $appdata 'mods\active-mods.json'
$marker = Join-Path $game 'bin\Release_x64\testhooks.enabled'
$recovery = Join-Path $checksDir '.run-recovery.json'
$outDir = Join-Path $checksDir 'last_logs\zone_views'
$logName = '_zv'
$names = @{ '0x0000'='Angel Island 1'; '0x0001'='Angel Island 2'; '0x0100'='Hydrocity 1'; '0x0101'='Hydrocity 2'; '0x0200'='Marble Garden 1'; '0x0201'='Marble Garden 2'; '0x0300'='Carnival Night 1'; '0x0301'='Carnival Night 2'; '0x0400'='Flying Battery 1'; '0x0401'='Flying Battery 2'; '0x0500'='IceCap 1'; '0x0501'='IceCap 2'; '0x0600'='Launch Base 1'; '0x0601'='Launch Base 2'; '0x0700'='Mushroom Hill 1'; '0x0701'='Mushroom Hill 2'; '0x0800'='Sandopolis 1'; '0x0801'='Sandopolis 2'; '0x0900'='Lava Reef 1'; '0x0901'='Lava Reef 2'; '0x0a00'='Sky Sanctuary'; '0x0b00'='Death Egg 1'; '0x0b01'='Death Egg 2' }

if (Get-Process Sonic3AIR -ErrorAction SilentlyContinue) { throw 'Sonic 3 A.I.R. is running. Close it first: this starts and stops its own game windows.' }
if (-not (Test-Path -LiteralPath $exe)) { throw "No stable online build at $exe (checks\build_online_stable.ps1)" }
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

function Read-SharedText([string]$path)
{
	try { $f = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite'); $r = New-Object IO.StreamReader($f); $t = $r.ReadToEnd(); $r.Close(); return $t } catch { return '' }
}

$configBytes = [IO.File]::ReadAllBytes($configPath)
$activeBytes = if (Test-Path -LiteralPath $activePath) { [IO.File]::ReadAllBytes($activePath) } else { $null }
@{ Config = [IO.File]::ReadAllText($configPath); Mods = $(if ($null -ne $activeBytes) { [IO.File]::ReadAllText($activePath) } else { $null }); HadMods = ($null -ne $activeBytes) } | ConvertTo-Json | Set-Content -LiteralPath $recovery -Encoding utf8

$harnessTarget = Join-Path $appdata 'mods\ZoneViewsHarness'
$results = @()
try
{
	# The installed co-op mod is the one from this workspace; the harness is a copy
	& robocopy (Join-Path $root 'DropInCoop') (Join-Path $appdata 'mods\DropInCoop') /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
	if (Test-Path -LiteralPath $harnessTarget) { Remove-Item -LiteralPath $harnessTarget -Recurse -Force }
	Copy-Item (Join-Path $checksDir 'harness\ZoneViewsHarness') $harnessTarget -Recurse
	[IO.File]::WriteAllText($activePath, '{ "ActiveMods" : [ "DropInCoop", "ZoneViewsHarness" ], "UseLegacyLoading" : false }')
	Set-Content -LiteralPath $marker -Value 'Developer test hooks are enabled while the zone walk runs. Created and removed by checks\run_zone_views.ps1.' -Encoding ascii
	$scriptCache = Join-Path $game 'saves\scripts.bin'
	if (Test-Path -LiteralPath $scriptCache) { Remove-Item -LiteralPath $scriptCache -Force }

	foreach ($act in $Acts)
	{
		$tag = $act.Substring(2)
		foreach ($old in Get-ChildItem -LiteralPath $outDir -Filter ($tag + '-*') -ErrorAction SilentlyContinue) { Remove-Item -LiteralPath $old.FullName -Force }
		$text = [IO.File]::ReadAllText($configPath).Replace('"StartPhase": "2"', '"StartPhase": "3"')
		$text = [regex]::Replace($text, '(?m)^(\s*)"LoadSaveState": "([^"]*)",', '$1//"LoadSaveState": "$2",')
		$text = [regex]::Replace($text, '(?m)^(\s*)(//)?"LoadLevel": "[^"]*",[^\r\n]*', ('$1"LoadLevel": "' + $act + '",'))
		$text = [regex]::Replace($text, '(?m)^(\s*)(//)?"UseCharacters": "\d",', '$1"UseCharacters": "0",')
		[IO.File]::WriteAllText($configPath, $text)
		$logFile = Join-Path $appdata ('logfile' + $logName + '.txt')
		Remove-Item -LiteralPath $logFile -ErrorAction SilentlyContinue
		$env:S3AIR_HIDDEN_WINDOW = '1'; $env:S3AIR_CHECKS = '1'; $env:S3AIR_LOGNAME = $logName; $env:S3AIR_CHECK_CAPTURE_DIR = $outDir; $env:S3AIR_CHECK_CAPTURE_PREFIX = $tag
		$process = Start-Process -FilePath $exe -WorkingDirectory $game -PassThru
		$log = ''
		$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
		while ((Get-Date) -lt $deadline)
		{
			Start-Sleep -Milliseconds 1000
			$log = Read-SharedText $logFile
			if ($log -match 'CHECK\|zv done\|' -or $process.HasExited -or $log -match 'Script compile error|Script assertion failed|Invalid VRAM access|Invalid memory access') { break }
		}
		Start-Sleep -Milliseconds 1500
		$log = Read-SharedText $logFile
		if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; Start-Sleep -Seconds 1 }
		Set-Content -LiteralPath (Join-Path $outDir ($tag + '-log.txt')) -Value $log -Encoding utf8
		[IO.File]::WriteAllBytes($configPath, $configBytes)

		$errors = @([regex]::Matches($log, '(?im)^.*(compile error|Unable to resolve|Script assertion failed|Invalid VRAM access|Invalid memory access|Failed to call).*$') | ForEach-Object { $_.Value.Trim() })
		$done = $log -match 'CHECK\|zv done\|PASS\|([^\r\n]*)'
		$doneKind = if ($done) { $Matches[1] } else { '' }
		$viewsLine = [regex]::Match($log, 'CHECK\|zv views\|PASS\|([^\r\n]*)').Groups[1].Value
		$partyLine = [regex]::Match($log, 'CHECK\|zv party\|PASS\|([^\r\n]*)').Groups[1].Value
		$pictures = @(); $hashes = @(); $blank = 0
		foreach ($role in 1..4)
		{
			$p = Join-Path $outDir ($tag + '-zv-r' + $role + '.bmp')
			if (Test-Path -LiteralPath $p)
			{
				$pictures += $p
				$hashes += (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.Substring(0, 10)
				$bmp = New-Object System.Drawing.Bitmap $p
				$colors = New-Object 'System.Collections.Generic.HashSet[int]'
				for ($y = 20; $y -lt $bmp.Height - 20; $y += 6) { for ($x = 0; $x -lt $bmp.Width; $x += 6) { [void]$colors.Add($bmp.GetPixel($x, $y).ToArgb()) } }
				$bmp.Dispose()
				if ($colors.Count -lt 12) { ++$blank }
			}
		}
		if ($pictures.Count -eq 4)
		{
			$images = $pictures | ForEach-Object { [System.Drawing.Image]::FromFile($_) }
			$w = $images[0].Width; $h = $images[0].Height
			$sheet = New-Object System.Drawing.Bitmap ($w * 2), ($h * 2)
			$g = [System.Drawing.Graphics]::FromImage($sheet)
			$font = New-Object System.Drawing.Font('Arial', 16, [System.Drawing.FontStyle]::Bold)
			for ($i = 0; $i -lt 4; ++$i) { $g.DrawImage($images[$i], ($i % 2) * $w, [math]::Floor($i / 2) * $h, $w, $h); $g.DrawString(('player ' + ($i + 1)), $font, [System.Drawing.Brushes]::Yellow, ($i % 2) * $w + 4, [math]::Floor($i / 2) * $h + 56) }
			$sheet.Save((Join-Path $outDir ($tag + '-sheet.png')), [System.Drawing.Imaging.ImageFormat]::Png)
			$g.Dispose(); $sheet.Dispose(); $images | ForEach-Object { $_.Dispose() }
		}
		$distinct = @($hashes | Select-Object -Unique).Count
		$status = 'ok'; $detail = ''
		if ($errors.Count -gt 0) { $status = 'ERROR'; $detail = $errors[0] }
		elseif (-not $done) { $status = 'NO RESULT'; $detail = 'the game did not finish the walk' }
		elseif ($doneKind -eq 'no party') { $status = 'NO PARTY'; $detail = $partyLine }
		elseif ($doneKind -eq 'shared') { $status = 'shared'; $detail = 'one shared camera here: ' + $viewsLine }
		elseif ($pictures.Count -ne 4) { $status = 'NO PICTURES'; $detail = "pictures: $($pictures.Count)" }
		elseif ($distinct -ne 4) { $status = 'SAME PICTURES'; $detail = "distinct pictures: $distinct of 4" }
		elseif ($blank -gt 0) { $status = 'BLANK PICTURE'; $detail = "$blank of 4 pictures nearly empty" }
		$line = '{0} {1,-16} {2,-13} {3}' -f $act, $names[$act], $status, $detail
		$line
		$results += [pscustomobject]@{ Act = $act; Status = $status; Detail = $detail }
	}
}
finally
{
	[IO.File]::WriteAllBytes($configPath, $configBytes)
	if ($null -ne $activeBytes) { [IO.File]::WriteAllBytes($activePath, $activeBytes) } elseif (Test-Path -LiteralPath $activePath) { Remove-Item -LiteralPath $activePath -Force }
	if (Test-Path -LiteralPath $harnessTarget) { Remove-Item -LiteralPath $harnessTarget -Recurse -Force }
	Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $recovery -Force -ErrorAction SilentlyContinue
	Remove-Item Env:S3AIR_CHECKS, Env:S3AIR_LOGNAME, Env:S3AIR_CHECK_CAPTURE_DIR, Env:S3AIR_CHECK_CAPTURE_PREFIX -ErrorAction SilentlyContinue
	Write-Host 'Your mod list and game config were put back.' -ForegroundColor DarkGray
}
$problems = @($results | Where-Object { $_.Status -notin @('ok', 'shared') })
"{0} acts, {1} with views, {2} shared camera, {3} problems" -f $results.Count, @($results | Where-Object { $_.Status -eq 'ok' }).Count, @($results | Where-Object { $_.Status -eq 'shared' }).Count, $problems.Count
exit $problems.Count
