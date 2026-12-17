<#
  Clean web (WebAssembly) build of Sonic 3 AirNet, single player. See checks\package_files\WEB_BUILD.md.

  -EmsdkDir   folder of the official Emscripten SDK (https://github.com/emscripten-core/emsdk), already installed and activated
  -OutDir     result folder (default: web_build in the workspace root, untracked, contains NO ROM)
  -WorkDir    scratch folder for the build (default: web_work in the workspace root)
  -PackExe    a Windows build of this fork (Sonic3AIR.exe). Its "-pack" option creates the data packages, and one short start
              creates the compiled script file. Default: the Release_x64 build inside the source tree.
  -Jobs       parallel compile jobs (default 4; more can run out of memory in clang)
  -Version    AirNet release version shown in the game. Defaults to the nearest release tag.
#>
param(
	[Parameter(Mandatory = $true)][string]$EmsdkDir,
	[string]$OutDir,
	[string]$WorkDir,
	[string]$PackExe,
	[int]$Jobs = 4,
	[string]$Version
)
$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
$oxy  = Join-Path $root "sonic3air_online_stable_source\Oxygen"
$cmakeSrc = Join-Path $oxy "sonic3air\build\_emscripten"
if (-not $OutDir) { $OutDir = Join-Path $root "web_build" }
if (-not $PackExe) { $PackExe = Join-Path $oxy "sonic3air\bin\Release_x64\Sonic3AIR.exe" }
if (-not $WorkDir) { $WorkDir = Join-Path $root "web_work" }
$work = [IO.Path]::GetFullPath($WorkDir)
$OutDir = [IO.Path]::GetFullPath($OutDir)
if (-not $Version) {
	$Version = (& git -C $root describe --tags --abbrev=0 --match 'v[0-9]*')
}
if ($Version -notmatch '^v?(\d+\.\d+\.\d+)$') { throw 'Pass -Version with an AirNet release number such as 1.3.5.' }
$Version = $Matches[1]
if (-not (Test-Path (Join-Path $EmsdkDir "emsdk_env.ps1"))) { throw "Not an emsdk folder: $EmsdkDir" }
if (-not (Test-Path $PackExe)) { throw "Windows build for packing not found: $PackExe (build the Windows game first, or pass -PackExe)" }

# Clean start: nothing from an earlier build is reused
foreach ($d in @($work, $OutDir)) { if (Test-Path $d) { Remove-Item $d -Recurse -Force } }
if (Test-Path "$OutDir.stamp") { Remove-Item "$OutDir.stamp" -Force }		# the note about the last build (see the end of this script) belongs to the folder that was just deleted
New-Item -ItemType Directory -Force (Join-Path $work "cmake"), $OutDir | Out-Null

$env:EMSDK_QUIET = "1"
$ErrorActionPreference = "Continue"
. (Join-Path $EmsdkDir "emsdk_env.ps1") *> $null
$ErrorActionPreference = "Stop"
$sw = [Diagnostics.Stopwatch]::StartNew()

# 1. compile and link (wasm + js)
Push-Location (Join-Path $work "cmake")
emcmake cmake -G Ninja -DCMAKE_BUILD_TYPE=Release "-DAIRNET_WEB_VERSION=$Version" "-DWEB_OUTPUT_DIR=$OutDir" "-DWEB_SOURCE_PREFIX_MAP=$($root.Replace('\','/'))" $cmakeSrc
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }
# The Windows clang / wasm-opt binaries of the SDK sometimes crash at random (out of memory / access violation) on this kind of machine: re-running ninja continues where it stopped
$ok = $false
for ($try = 1; $try -le 4 -and -not $ok; $try++) { ninja -j $Jobs; $ok = ($LASTEXITCODE -eq 0) }
if (-not $ok) { throw "web build failed (an 'out of memory' crash of clang can be retried with -Jobs 2)" }
Pop-Location

# 2. data packages, made by the engine's own packer from a scratch copy (so the source tree stays untouched)
$pack = Join-Path $work "pack"
$air  = Join-Path $pack "sonic3air"
New-Item -ItemType Directory -Force (Join-Path $air "saves"), (Join-Path $pack "oxygenengine") | Out-Null
robocopy (Join-Path $oxy "sonic3air\data") (Join-Path $air "data") /E /NFL /NDL /NJH /NJS /NP | Out-Null
robocopy (Join-Path $oxy "sonic3air\scripts") (Join-Path $air "scripts") /E /NFL /NDL /NJH /NJS /NP | Out-Null
robocopy (Join-Path $oxy "oxygenengine\data") (Join-Path $pack "oxygenengine\data") /E /NFL /NDL /NJH /NJS /NP | Out-Null
Copy-Item $PackExe $air
$dll = Join-Path (Split-Path $PackExe) "discord_game_sdk.dll"
if (Test-Path $dll) { Copy-Item $dll $air }
Copy-Item (Join-Path $oxy "sonic3air\_master_image_template\config.json") (Join-Path $air "config.json")
Push-Location $air
& ".\Sonic3AIR.exe" -pack
# compiled scripts: one start of the game writes saves\scripts.bin (it is stopped as soon as the file exists)
# (started with a hidden window, so that it does not take the focus from whatever the builder is doing: the test hook marker makes the engine accept the setting, and is removed again)
Set-Content -LiteralPath (Join-Path $air "testhooks.enabled") -Value "hidden start for the compiled scripts" -Encoding ascii
$env:S3AIR_HIDDEN_WINDOW = "1"
$p = Start-Process ".\Sonic3AIR.exe" -PassThru
Remove-Item Env:S3AIR_HIDDEN_WINDOW
$t = 0
while (-not (Test-Path "saves\scripts.bin") -and $t -lt 90) { Start-Sleep 1; $t++ }
Start-Sleep 2
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
if (-not (Test-Path "saves\scripts.bin")) { throw "compiled scripts were not written" }
# The co-op mod that comes with the game, as in the Windows release (make_package.ps1): the engine installs it into the mods folder and switches it on at the first start.
# Without it the browser game has no co-op features, and a Windows game as released refuses a browser player for having different mods.
# (Copied only now, after the compiled scripts were written: those stay the game's own, and the mod is compiled on top of them at each start.)
robocopy (Join-Path $root "DropInCoop") (Join-Path $air "bundled_mods\DropInCoop") /E /NFL /NDL /NJH /NJS /NP | Out-Null
# (the remastered music is not in this package: it comes in parts, see step 4)
$packager = Join-Path $EmsdkDir "upstream\emscripten\tools\file_packager.py"
& $env:EMSDK_PYTHON $packager (Join-Path $OutDir "sonic3air.data") "--js-output=$(Join-Path $OutDir 'loader.js')" --preload `
	config.json@/sonic3air/config.json audiodata.bin@/sonic3air/data/audiodata.bin enginedata.bin@/sonic3air/data/enginedata.bin `
	gamedata.bin@/sonic3air/data/gamedata.bin data/metadata.json@/sonic3air/data/metadata.json data/font@/sonic3air/data/font `
	saves/scripts.bin@/sonic3air/data/scripts.bin bundled_mods@/sonic3air/bundled_mods --use-preload-cache
if ($LASTEXITCODE -ne 0) { throw "file_packager failed" }
# the packager writes the absolute build path into loader.js (only used as a cache key): make it relative so no folder or user name is published
$loader = Join-Path $OutDir "loader.js"
$abs = ($OutDir.Replace('\','/')) + "/"
[IO.File]::WriteAllText($loader, ([IO.File]::ReadAllText($loader)).Replace($abs, ""))
Pop-Location

# 3. the page
Copy-Item (Join-Path $cmakeSrc "dist\*") $OutDir -Force
# Give the executable and data a new URL whenever any of them changes.
$assetHashes = foreach ($name in @('sonic3air_web.js', 'sonic3air_web.wasm', 'loader.js', 'sonic3air.data')) {
	(Get-FileHash -LiteralPath (Join-Path $OutDir $name) -Algorithm SHA256).Hash
}
$assetKey = ($assetHashes | ForEach-Object { $_.Substring(0, 12).ToLowerInvariant() }) -join '-'
foreach ($name in @('index.html', 'sonic3air_web.html')) {
	$pagePath = Join-Path $OutDir $name
	[IO.File]::WriteAllText($pagePath, [IO.File]::ReadAllText($pagePath).Replace('__AIRNET_ASSET_KEY__', $assetKey))
}
Remove-Item -Recurse -Force $work

# 4. the remastered music (audioremaster.bin, 126 MB): the page downloads it once before the first start and keeps it in the browser. GitHub refuses files over
#    100 MB, so it is published in three parts with a small description (sizes and SHA-256) that the page reads first.
$music = & (Join-Path $PSScriptRoot "get_remastered_music.ps1")
$musicSize = (Get-Item -LiteralPath $music).Length
$partCount = 3
$partSize = [long][Math]::Ceiling($musicSize / $partCount)
$parts = @()
$musicStream = [IO.File]::OpenRead($music)
try
{
	$buffer = New-Object byte[] (4MB)
	for ($k = 1; $k -le $partCount; ++$k)
	{
		$name = "audioremaster.part$k"
		$output = [IO.File]::Create((Join-Path $OutDir $name))
		$left = [Math]::Min($partSize, $musicSize - $musicStream.Position)
		$written = 0L
		try
		{
			while ($left -gt 0)
			{
				$read = $musicStream.Read($buffer, 0, [int][Math]::Min($buffer.Length, $left))
				if ($read -le 0) { throw "audioremaster.bin ended too early" }
				$output.Write($buffer, 0, $read)
				$left -= $read
				$written += $read
			}
		}
		finally { $output.Dispose() }
		$parts += [ordered]@{ file = $name; size = $written }
	}
}
finally { $musicStream.Dispose() }
$musicInfo = [ordered]@{ file = "audioremaster.bin"; size = $musicSize; sha256 = (Get-FileHash -LiteralPath $music -Algorithm SHA256).Hash.ToLower(); parts = $parts }
[IO.File]::WriteAllText((Join-Path $OutDir "audioremaster.json"), ($musicInfo | ConvertTo-Json -Depth 4))

# guard: the output goes to a public page. checks\web_leak_guard.ps1 reads EVERY file of it in full (text and binary, .wasm and .data too) and fails the build when it finds the
# Windows user name or computer name, a folder of this machine (the workspace, the profile, AppData, Temp, the emsdk), a <drive>:\Users path, an e-mail address, a token, a ROM
# (a 4 MiB or 2 MiB file, or a Mega Drive header) or a save data / storage / ROM name. It prints one "guard passed: ..." line when the output is clean.
$guardOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "web_leak_guard.ps1") -Dir $OutDir -ExtraFolder $EmsdkDir 2>&1 | ForEach-Object { "$_" })
$guardExit = $LASTEXITCODE
$guardOut | ForEach-Object { Write-Host $_ }
if ($guardExit -ne 0) { Remove-Item -Recurse -Force $OutDir; throw "The leak guard failed: the output folder was deleted so that nothing can be published by mistake (see the lines above)" }
# a note NEXT to the output (not inside it: the folder is published as it is) so that publish_pages.ps1 can tell whether the page was built from the source tree it is about to go with
$stamp = "$OutDir.stamp"
$sourceTree = (& git -C $root rev-parse "HEAD:sonic3air_online_stable_source" 2>$null)
if ($LASTEXITCODE -eq 0 -and $sourceTree)
{
	$dirty = @(& git -C $root status --porcelain -- sonic3air_online_stable_source 2>$null).Count -gt 0
	Set-Content -Path $stamp -Encoding ASCII -Value @("sourceTree=$sourceTree", "dirty=$([int]$dirty)", "builtUtc=$([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss'))", "guard=passed")
}
else { Remove-Item -Force $stamp -ErrorAction SilentlyContinue }
"Web build done in $([int]$sw.Elapsed.TotalSeconds) s -> $OutDir"
Get-ChildItem $OutDir -File | Select-Object Name, Length | Format-Table -AutoSize
