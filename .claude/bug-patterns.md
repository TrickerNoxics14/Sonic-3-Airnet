# Bug patterns

Written by the exterminator skill. Each entry is a bug class found in this
project, the assumption that broke, the search that finds its siblings, and
the guard that now prevents it. Future sessions read this first and rerun the
stored searches to catch new copies early. Keep entries short; edit freely.

## 2026-11-08 · invalid-test-navigation · lemon
- Seed: checks/harness/ActHarness/scripts/main.lemon:66 - invalid camera diagnostic and a bot that walked into enemies
- Broken assumption: Holding right and teleporting x after initialization represents a valid level route
- Search: `rg -n "Teleport|TELEPORT|control.pad1|move_area.bottom" checks/harness`
- Siblings: checks/harness/ActHarness/scripts/main.lemon fixed (initialize camera before scrolling setup; jump and spindash at obstacles) · checks/harness/BossHarness/scripts/main.lemon suspected (isolated fixtures remain incomplete; require actual boss HP)
- Guard: G04/G11/G12 require joining, sustained split and both players alive; Windows mutex rejects overlapping runs
- Lesson: Scene input must initialize the level state it depends on; an arbitrary teleport is not proof of a gameplay regression.

## 2026-11-09 · extended-controller-truncation · lemon
- Seed: DropInCoop/scripts/teamwork.lemon — X/Y controls cannot use the eight-bit control.pad state.
- Broken assumption: all controller buttons fit in the legacy byte.
- Search: `rg -n 'CONTROL_(X|Y|Z)|Input.getController|control.pad' DropInCoop/scripts`
- Fix: read synchronized sixteen-bit controller inputs; derive pressed edges from their previous values.
- Guard: F8 exercises the full Down+Y hold and cancellation; F13 checks carry consent and X release.

## 2026-11-09 · invalid-checkpoint-test-region · lemon
- Seed: checks/harness/ChecksHarness/scripts/teamchecks.lemon — starpost unloaded before second-player touch.
- Broken assumption: moving a test camera also updates object-streaming bounds.
- Search: `rg -n 'despawn_position|Checkpoint.BaseUpdate|fn02d164' checks/harness`
- Fix: initialize the fixture's streaming origin alongside its camera; exercise real starpost collision rather than just the save callback.
- Guard: F10 requires second-player checkpoint activation; F11 requires both real death-boundary callbacks to respawn independently.

## 2026-11-09 · narrow-object-pointer-reconstruction · lemon
- Seed: DropInCoop/scripts/coop2.lemon — extra-player spill owner reconstructed as 0000b40c rather than ffffb40c.
- Broken assumption: adding a wide literal to a u16 read produces a wide result in every call context. The diagnostic observed truncation before passing the result to partyIndex.
- Search: `rg -n 'partyIndex.*u16|0xffff0000.*u16' DropInCoop/scripts`
- Fix: cast the stored low word to u32 before arithmetic for spill, collected-ring, and item-effect owners.
- Guard: P3/P4 damage checks require only the hurt player's rings to be lost. The original failing logs showed Sonic losing 40 rings while Knuckles retained 25; corrected logs retain Sonic's rings and zero Knuckles'.

## 2026-11-09 · duplicate-mod-override · lemon
- Seed: extra-player score/damage/spill hooks duplicated existing same-module overrides.
- Broken assumption: base.X chains earlier definitions inside one mod. It addresses the base module, and a base call from another function name is rejected.
- Search: `rg -n '^function ' DropInCoop/scripts`
- Fix: one handler per signature; extra-player branches live in the existing score/damage/spill entry points. Helpers do not make illegal base calls.
- Guard: B3 rejects duplicate same-signature implementations across all mod scripts, while allowing real overloads; F retains original two-player regressions.

## 2026-11-09 · missing-stable-address-hook · lemon
- Seed: coop2.lemon fn01a67a ring-spill override was bypassed by official stable v26.03.28.0.
- Broken assumption: every supported engine automatically inherits address hooks from base functions. That behavior arrived in the newer test engine.
- Evidence: stock P3/P4 damage tests left Knuckles at 25 rings and reduced Sonic from 40 to 12; explicit address hooks make both tests pass with the same assertions.
- Fix: explicit address-hook declarations on 34 existing mod overrides whose base functions expose raw-address entry points.
- Search: compare address-hook annotations preceding function declarations in game scripts against matching mod overrides.
- Guard: checks/run_stock_checks.ps1 runs the existing three/four-player gameplay assertions using an unmodified official stable binary and stock debug-dump reporting. Framebuffer capture is explicitly excluded because stock has no custom capture binding.

## 2026-11-09 · wrong-scene-fixture · lemon
- Seed: checks/run_checks.ps1 H20 used zone_act 0x0901 for the Lava Reef boss arena and never started the boss
- Broken assumption: the end-of-act boss remains inside the regular 0x0901 scene; source defines the separate boss scene as 0x1600
- Search: `rg -n "0x1600|LRZ_Boss|OBJECTTABLE2_9d|079786" sonic3air_source/Oxygen/sonic3air/scripts/level/10_lrz sonic3air_source/Oxygen/sonic3air/scripts/standalone/resources/level_objects`
- Siblings: checks/run_checks.ps1:849 | fixed | target actual boss scene 0x1600 · checks/harness/BossHarness/scripts/main.lemon | fixed | call original fn059c8c scrolling trigger after the boss gate is reached
- Guard: H20 requires 60 active encounter frames and 30 consecutive fully active party frames, with no split during the boss
- Lesson: Scene IDs and encounter entry must be derived from the game source, not inferred from the act label.

## 2026-11-09 · capture-before-validation · lemon
- Seed: checks/harness/ActHarness/scripts/main.lemon captured the four-view framebuffer after 30 split frames, before all four cameras were verified
- Broken assumption: the first split frame is already a valid four-way render
- Search: `rg -n "checks\.captured|quadSeen|quadValidFrames|render capture" checks/harness/ActHarness/scripts/main.lemon checks/run_checks.ps1`
- Siblings: checks/harness/ActHarness/scripts/main.lemon | fixed | capture waits until quadSeen is proven · checks/run_checks.ps1 | fixed | quadSeen scenes always require four-quadrant pixel validation
- Guard: QGxxV framebuffer sampling requires a continuous 60-frame valid four-camera interval
- Lesson: Capture evidence after the behavior under test is established, not after a related but weaker state.

## 2026-11-10 · crowded-visual-test-fixture · lemon
- Seed: checks/harness/PartyHarness/scripts/main.lemon — P3/P4 were forced to `anchorX + 0x10` and `anchorX + 0x20`, so the four-player framebuffer showed overlapping sprites.
- Broken assumption: Any nearby player placement is adequate for a human-readable visual regression capture.
- Search: `rg -n "anchorX \\+ 0x(10|20)" checks/harness`
- Fix: Space P1–P4 by 0x50 pixels in the capture fixture and assert each adjacent pair is at least 0x40 pixels apart.
- Siblings: No other harness used those offsets; the four-player shared-camera fixture is for movement tests, not quadrant capture.
- Guard: Q5 checks character spacing; Q6 captures the framebuffer; Q8 checks visible level pixels in all quadrants.
- Lesson: A framebuffer can pass structural checks and still be hard to inspect; test fixtures should make the behavior readable.

## 2026-11-10 · frozen-state-no-cleanup · lemon
- Seed: DropInCoop/scripts/teamwork.lemon - boss win pose set on players but never released
- Broken assumption: the game clears WIN_POSE and DISABLE_* control flags by itself
- Search: `grep -n 'WIN_POSE\|DISABLE_UPDATE' DropInCoop/scripts/*.lemon`
- Siblings: DropInCoop/scripts/teamwork.lemon fixed (team_pose_mask release) · boss restart edge suspected
- Guard: B1-B3 static checks only; no runtime test
- Lesson: Every state the mod sets on a player needs a matching release path.

## 2026-11-10 · stale-cache-on-rejoin · lemon
- Seed: DropInCoop/scripts/party.lemon joinParty - camera3/4 valid flags kept from before leave
- Broken assumption: a rejoining player starts with fresh camera/view state
- Search: `grep -n 'camera[34].valid\|view[34].state_valid' DropInCoop/scripts/*.lemon`
- Siblings: party.lemon joinParty fixed
- Guard: none runtime
- Lesson: Reset cached validity flags whenever the owner (re)joins.

## 2026-11-10 · claim-exceeds-evidence · docs
- Seed: checks/CLAUDE_HANDOFF.md and run_checks.ps1 - checks ran against the wrong tree; M passed via LAN fallback
- Broken assumption: a PASS from a fixture or fallback proves the shipped product
- Search: `grep -n 'sonic3air_source' checks/*.ps1`
- Siblings: run_checks.ps1 A1/A3/A4 fixed (pkgroot) · M1/M2 LAN fallback needs ok
- Guard: A-stage now reads the package's own tree
- Lesson: Verify the checked artifact is the shipped artifact.

## 2026-11-10 · build-artifact-leaks-environment · powershell
- Seed: Sonic3AIR.exe embeds C:\Users\<name> (PDB path); no GPL LICENSE in zip
- Broken assumption: release builds carry no builder-specific data and license text
- Search: `grep -c 'Users' Sonic3AIR.exe`
- Siblings: make_package.ps1 fixed (license copy, leak warning) · exe rebuild with /PDBALTPATH needs ok
- Guard: make_package.ps1 warning
- Lesson: Scan release binaries for builder paths before publishing.

## 2026-11-10 · works-only-in-dev-tree · powershell
- Seed: checks/make_package.ps1:32 - packaged data/ from the source tree without engine data; zip failed at start
- Broken assumption: the game's data folder is self-contained, because it runs from the build tree
- Search: `grep -n 'Join-Path $game "data"' checks/*.ps1`
- Siblings: checks/make_package.ps1 fixed · checks/make_local_package.ps1 not a bug (mod-only zip, no engine)
- Guard: A11 content check and U stage (unzipped run); negative-tested
- Lesson: Test the package, not the folder it was built from.

## 2026-11-11 · hard-coded-dimension · lemon
- Seed: sonic3air scripts level_aiz.lemon:2049 and :965 - zone code written for a 224 line screen; with a taller screen a u16 count went negative and a u8 loop never ended, overwriting RAM
- Broken assumption: the screen is always exactly 224 lines tall, so lines = 0xde - x stays positive and u8 counters reach the bound
- Search: `grep -rn 'u8 [a-z]* = 0; [a-z]* < getScreenHeight()' sonic3air_online_stable_source/Oxygen/sonic3air/scripts`
- Siblings: level_aiz.lemon:965 u8 loop fixed (dropincoop screensize.lemon override) · level_ssz.lemon:653 u8 loop fixed (override) · level_aiz.lemon:2049/2160/2200 negative D1 into fn239e74 fixed (guard) · rendering.lemon:161/176 not a bug (native in the game app) · bluesphere, gumball bonus, menus u8 loops not a bug (not reachable in split screen)
- Guard: Z stage with larger views; G stage across 24 acts
- Lesson: A value a game never changed is not a constant; test the extreme before relying on it.

## 2026-11-11 · vram-region-overlap · lemon
- Seed: DropInCoop planes2.lemon - taller views put plane B rows where the game DMAs its line scroll table (0xf000)
- Broken assumption: VRAM above the name tables is free
- Search: `grep -rn 'copyToVRAMbyDMA' sonic3air/scripts`
- Siblings: planes2.lemon plane B base fixed (moved below 0xf000 while enlarged)
- Guard: G stage screenshot of the lower view
- Lesson: Map what lives at each address before growing a buffer.

## 2026-11-11 · ram-overlap-behind-table · lemon
- Seed: line scroll table at 0xffffe000 ends at 0xffffe380 where the dynamic object list starts; a 288 line screen overwrote it (crash in CheckCollisionsWithDynamicObjects_partial)
- Broken assumption: nothing important sits right behind a table sized for 224 lines
- Search: `grep -rn 'getScreenHeight()' sonic3air/scripts`
- Siblings: split.lemon UpdateLevelDisplay fixed (copy of 0x280 bytes saved and restored)
- Guard: G stage, all 24 acts
- Lesson: A buffer sized exactly for today's maximum has a neighbour; guard it before raising the maximum.

## 2026-11-11 · peer-trusted-by-reachability · cpp
- Seed: NetplayHost::createNetConnection - anyone who could reach UDP 28840 got a player slot; the LAN broadcast carried the session ID in clear, a fake LAN host was believed
- Broken assumption: being able to send a packet to the port (or to answer a broadcast) proves being a friend
- Search: `grep -rn "createNetConnection\|onReceivedPacket" Oxygen/oxygenengine/source/oxygen/network`
- Fix: secret in the join/session code, challenge-response in both directions (NetplayAuth.h); nothing but the handshake is processed before it; broadcast carries a one-way tag
- Guard: core tests (auth, replay, codes); runtime stage S (wrong secret refused, right secret in)
- Lesson: authenticate the peer before giving it any state, and let the peer authenticate the host too.

## 2026-11-11 · test-switch-ships-in-release · cpp
- Seed: getenv("S3AIR_...") in the release exe (hosting at startup, memory dumps, packet dropping)
- Broken assumption: a developer environment variable never exists on a player's computer
- Search: `grep -rn 'getenv("S3AIR\|getEnv("S3AIR' Oxygen --include=*.cpp` (everything must go through TestHooks::getEnv)
- Guard: testhooks.enabled marker (made by run_checks.ps1 only), make_package.ps1 and A12 refuse it, U4/U5 run the unzipped exe with the variables, with and without marker
- Lesson: a debug path needs a switch the shipped product cannot have.

## 2026-11-11 · budget-counts-handled-packets · cpp
- Seed: ConnectionManager::updateReceivePacketsInternal - a LAN discovery packet handled inside the socket returned an empty buffer, which ended the loop; 12 junk packets starved a real one
- Broken assumption: an empty read means the socket is drained
- Guard: core test "junk LAN discovery packets do not hold back a real packet" (failed before the fix with 12 packets)
- Lesson: distinguish "nothing there" from "consumed internally".

## 2026-11-11 · wire-size-used-for-allocation · cpp
- Seed: VectorBinarySerializer blobs, zlib inflate, Lemon runtime save-state counts (call stack, locals, value stack) sized by numbers read from the network
- Search: `grep -rn "serializeData(\|resize(.*read<" Oxygen`
- Fix: per-field limits in the packets, bounded inflate (ZlibDeflate::decode maxOutputSize), bounds in Runtime::serializeState, loadState fails on serializer error
- Guard: core tests (absurd blob size refused, zip bomb stopped)
- Lesson: every length that came over the wire needs a ceiling before it is used.

## 2026-11-11 · failure-without-reason · cpp
- Seed: client ignored refusals (CONNECTION_INVALID) and a vanished host; host waited forever for the server; messages were free text
- Fix: NetplayFailure reasons with plain messages, JoinReply refusal packet, heartbeat, timeouts on both sides, Retry in the lobby
- Guard: runtime stage X (server unreachable, wrong code, blocked, version, mods, lobby full + retry, host closed, host killed, host cannot reach server)
- Lesson: every wait needs a timeout and every timeout a reason the player can act on.

## 2026-11-11 · identity-by-address · cpp
- Seed: NetplayHost kick block and slot reservation keyed by the friend's IP address - the L12 check failed: a kicked friend came straight back because its retry arrived from 127.0.0.1 instead of the LAN address of the same computer (two addresses, one player); on the other side, two friends in one household share one address and would have blocked each other
- Broken assumption: one player = one IP address
- Search: `grep -n "getRemoteAddress().getIP()" Oxygen/oxygenengine/source/oxygen/network/netplay/*.cpp`
- Fix: the join message carries a random per-run token (JoinAuthPacket::mClientToken); NetplayHost::identityOf uses it (address only if there is none) for kick block, slot reservation and "same friend coming back". Siblings left on purpose: the failed-code counter per address (it limits guessing from one place) and the known-peer list for server hosting (it is about where packets may come from)
- Guard: L12 (a retry is refused), L11 (same slot back), core tests for the reservation and block lists
- Lesson: decide what identifies a player before using it as a key; an address is where packets come from, not who sent them.

## 2026-11-11 · test-pins-internal-path · powershell
- Seed: L11 first demanded the log line "taking over its old player slot" from the host; the reconnect really worked, through another path (the dropped friend reused its UDP port, so the host had already replaced the old connection)
- Broken assumption: a behaviour has exactly one internal route, and the log line of that route proves the behaviour
- Fix: the host logs one line for the outcome ("friend came back to its player slot N", whichever route) and the check looks for that, plus the friend's own "back in player slot 3"
- Guard: L11
- Lesson: assert the outcome the player sees; log the outcome at one place that every route passes.

## 2026-11-11 · evidence-picture-of-the-wrong-window · powershell
- Seed: run_checks.ps1 L2 pictures: "host" and "friend 2" screenshots both showed friend 2's window (several game windows on one screen, SetForegroundWindow is not allowed to steal focus)
- Broken assumption: the window that is asked to come to the front is the one that gets photographed
- Fix: Save-WindowPicture minimizes the other game windows, restores the wanted one, then takes the picture
- Guard: pictures L2-lobby-host.png / L2-lobby-friend2.png / W4-lobby-host.png were looked at by eye
- Lesson: a picture is evidence only if it shows what its file name says.

## 2026-11-11 · test-measures-stale-counter · powershell
- Seed: run_checks.ps1 Y4f read the relay's counter file 0.5 s after the garbage datagrams; the file is rewritten once per second, so the count was one short and a correct relay failed the check
- Broken assumption: a status file written periodically shows the state of a moment ago
- Search: `grep -n "stats\|Read-KeyValueFile\|Read-ProxyStats" checks/run_checks.ps1` (sleep at least one write interval, compare against a value read before the action)
- Siblings: Y4d reads after a 3 s pause (fine); W stage reads proxy stats after stopping nothing but with 40 s margin (fine)
- Guard: Y4f now waits 2.5 s and compares with the earlier counter
- Lesson: when a check reads a periodically written file, wait one period and compare with a baseline.

## 2026-11-11 · log-only-in-one-branch · cpp
- Seed: NetplayHost::createNetConnection logged "a friend connects through the relay server" only inside the `mRestrictToKnownPeers` branch; a lobby opened without the matchmaking server never reached it, so Y2b could not see the line although the relay worked
- Broken assumption: a log line placed in the code path that is guarded by a security option is seen on every route
- Fix: the line is logged at the top of the function, before the optional restriction
- Guard: Y2b
- Lesson: log the outcome where every route passes (same as test-pins-internal-path).

## 2026-11-11 · mod-load-order-assumed · powershell
- Seed: checks/run_checks.ps1 stages G, QG, Z, H, F, P, Q listed the harness mod BEFORE DropInCoop (`Set-ActiveMods @("ActHarness", "DropInCoop")`); on the stable fork the game stopped at start with "Script compile error: Unknown function name 'DropIn.partyPlayer' ... module 's3air-drop-in-act-harness'"
- Root cause: a script module can only see the functions and globals of the modules compiled before it, and modules are compiled in the order of active-mods.json. The harness calls DropIn.* and reads dropin.* globals, so it has to come after DropInCoop (the N stage and run_stock_checks.ps1 already did that). The test engine (v26.08.15) accepted either order, so every earlier run hid it.
- Search: `grep -n "Set-ActiveMods" checks/run_checks.ps1` (a harness must come after the mod it imports from)
- Siblings: all seven harness stages fixed (dependency first); TeleportHarness imports nothing
- Guard: G01 and QG05 run on the stable engine (stable runs are the ones that count)
- Lesson: when a test mod imports another mod, list the other mod first; do not rely on an engine version that forgives the wrong order.

## 2026-11-11 · cache-validated-by-version-only · cpp
- Seed: LemonScriptProgram::loadBaseScriptFromBinary - `saves/scripts.bin` (written after every compile from source) was reused although a game script had changed, because its only checks are the engine's native binding hash and the game version number (unchanged: 26.03.28.0 in the official game and in this fork). The new Engine.markFourViewSplitSupported function in scripts/main_gameapp.lemon was invisible (four views "req 0").
- Broken assumption: a compiled cache that loads without error is the compile of the scripts that lie next to it
- Fix: the cache in the saves folder is ignored (with a log line) if any .lemon file of the script folder is newer than it; a shipped data/scripts.bin is not touched by this
- Search: `grep -rn "mCompiledScriptSavePath" Oxygen`
- Guard: U6 (unzipped package with a stale cache is rebuilt) and the four-view stages, which need the marker function
- Lesson: a cache needs a key that changes whenever its input changes; a version number is not one if it is not bumped.

## 2026-11-11 · fixed-width-view-constants · lemon
- Seed: DropInCoop four-view code (split.lemon, planes2.lemon) was written for a 320 pixel screen and never looked at: horizontal band offset 0x60 (= 256 - 160), view width 160 (PARTY_VIEW_WIDTH), camera offset 72; the game window is 400 pixels wide, so each view is 200 wide
- Seed 2: the plane bands were two columns of 16 tiles in a 512 pixel wide plane, but the plane wraps every 512 pixels: a view whose camera x passed a multiple of 256 showed the neighbour band (torn pictures in Marble Garden, Sandopolis ...). The pixel counts of QGxxV could not tell.
- Seed 3: plane B was given the scroll set of plane A and the other way round (the game's line table has plane A in the upper word)
- Fix: four bands below each other in one 32 patterns wide plane (so a view wraps like a normal screen), sizes derived from the screen, scroll sets matched to planes; QGxxR compares each view with the game's own picture of the same camera
- Search: `grep -n "0x60\|PARTY_VIEW\|- 72\|- 44\|>> 1) \* 8" DropInCoop/scripts/*.lemon` and every `160`/`320`/`224` in the mod
- Guard: QGxxR (the four-view picture against the game's own full screen picture of each of the four cameras)
- Lesson: a visual feature needs a check that compares pictures, not one that counts coloured pixels.

## 2026-11-11 · rom-band-table-overrun · lemon
- Seed: fn04f0de (zone line scroll code) with a screen taller than 224 lines reads past the end of a band table in the ROM: "Invalid memory access at 0x400000 of 0x2 bytes" in IceCap 1 and Mushroom Hill 1 (the table is the last data of the ROM there; in other zones it read other data without any message)
- Broken assumption: the number of lines (getScreenHeight() - 1 in D1) always fits the table; true only for the original 224 lines
- Siblings: fn04f0ce, soz 608, ssz_knuckles 489, dez_boss 535, ddz 232, slotmachine 287 (all set D1 = getScreenHeight() - 1, all reach fn04f0de); AIZ water/scroll fixed earlier (screensize.lemon)
- Fix: screensize.lemon overrides fn04f0de and asks for at most 224 lines while the screen is enlarged
- Guard: QG11/QG15 (the two zones that crashed), G stage with view size Large
- Lesson: the extreme case of a changed constant must be run through every zone, not through the zones that happened to be looked at.

## 2026-11-11 · detached-child-never-ran · cpp
- Seed: SelfUpdater::installNow started powershell.exe with CREATE_NO_WINDOW | DETACHED_PROCESS; the game closed and nothing was installed, the helper did not even write its first log line (run_update_checks T1b: empty result)
- Broken assumption: a console program that must outlive the game should be detached from every console
- Root cause: PowerShell needs a console (a hidden one is enough); with DETACHED_PROCESS it exits silently
- Search: `grep -rn "CreateProcess" sonic3air oxygenengine --include=*.cpp` (only this call starts a console tool)
- Fix: CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP; the game also logs the exact command line
- Guard: T1b-T1e (the helper must write its result and the new game must start)
- Lesson: after launching a helper, check for a sign of life it writes itself; "started" only means the process was created.

## 2026-11-11 · rollback-restores-what-never-changed · powershell
- Seed: update_helper.ps1 added every file to the "changed" list BEFORE overwriting it; when the overwrite failed (file open elsewhere) the rollback tried to copy the backup over that same locked file, failed, and reported "rollback incomplete" although nothing needed restoring (run_update_checks H2a: exit 2 instead of 1)
- Broken assumption: everything on the rollback list was really modified
- Fix: Restore-Everything skips a file that already equals its backup (Test-SameFile); a file that cannot be read at all still counts as a problem
- Siblings: the added-files list is safe (removing a file that was never created is a no-op); the mods folder restore replaces the whole folder
- Guard: H2a (real lock, not simulated), H3/H4 (failure injected after the files / after the mods)
- Lesson: a journal written before the action must be undone only as far as the action got, or the undo must be idempotent and tolerant.

## 2026-11-11 · helper-needs-module-autoload · powershell
- Seed: update_helper.ps1 used Get-FileHash; started from a PowerShell 7 session (PSModulePath of 7 inherited by Windows PowerShell 5.1) it died with "Get-FileHash is not recognized", before changing anything
- Broken assumption: the cmdlets of the utility module are always loadable in the helper's environment
- Fix: SHA-256 through [System.Security.Cryptography.SHA256] (Get-Sha256Hex); no Get-FileHash left
- Search: `grep -n "Get-FileHash" checks/package_files/update_helper.ps1` (none); the other scripts of checks\ run under the developer's own shell and are not shipped
- Guard: the helper tests H1-H10 now pass from either shell
- Lesson: a script shipped to players should depend on the language and the .NET base classes, not on modules that autoload.

## 2026-11-11 · evil-test-name-collides-with-real-file · powershell
- Seed: run_update_checks T3f used the file name "settings.json" for the forbidden entry and then checked that no such file appeared in the data folder; the player's real settings.json is there, so a correct refusal failed the check
- Broken assumption: the marker name of a "nothing escaped" check does not exist anywhere yet
- Fix: unique marker names (evil_*.txt, settings_evil.json), which still match the forbidden-name rule
- Guard: T3a-T3f
- Lesson: a "did not appear" check needs a name that cannot exist beforehand.

## 2026-11-11 · std-name-clash-by-adl · cpp
- Seed: a helper function named `quoted(const std::wstring&)` in an anonymous namespace was shadowed by std::quoted through argument-dependent lookup, giving an unreadable operator<< error
- Fix: renamed to quotePath
- Lesson: do not name local helpers after standard library functions when the arguments are std types.

## 2026-11-11 · stock-feature-answers-for-another-program · cpp
- Seed: the stock "Check for updates" of Sonic 3 A.I.R. asks sonic3air.org whether a newer STOCK build exists (build number 26.03.28.0) and offers the stock download page. In this fork it would show a wrong "Update available" and send friends to a program that has no online co-op
- Fix: UpdateCheck::startUpdateCheck() is inert (compile time constant ENABLE_STOCK_UPDATE_CHECK = false), the options entry and its release channel selector now belong to SelfUpdater; nothing ever installed the stock game (the stock check only ever opened a web page)
- Siblings: the remastered soundtrack download (RemasteredMusicDownload) uses the same server but only downloads audio on the player's click; the game server (gameserver.sonic3air.org) is still used for matchmaking and ghost sync, not for updates
- Lesson: when forking, list every feature that talks to the upstream project and decide for each what it should say about the fork.

## 2026-11-11 · wait-window-equals-the-timeout · powershell
- Seed: run_checks.ps1 X3 waited 60 s for the friend to give up (BLOCKED_OR_TIMEOUT); the game needs about 50 s for that plus 10 s of start-up, so on a slower moment of the machine the check failed twice in a row although the game behaved as designed (measured: 63 s from process start)
- Broken assumption: the check's wait window is longer than the thing it waits for
- Fix: the window is 100 s
- Siblings: the other X checks wait 60-80 s for events that take about 15-25 s; W/Y waits have large margins
- Lesson: a wait window must be a multiple of the measured time, not the design value; a check that sits on the edge fails only on busy days.
## 2026-11-11 · low-entropy-secret-hashed-once · cpp
- Seed: NetplayAuth.h derived the LAN broadcast tag, the relay lobby name/key and the join secret as ONE SHA-1 of a 40 bit session ID (30 bit direct secret, one SHA-1 for the proof). Anything an observer sees (tag, proof, relay lobby name) was an offline brute-force oracle: 2^40 single hashes is minutes of GPU time.
- Broken assumption: "only a hash goes over the network" protects a secret that has few bits
- Fix: key stretching (400000 chained SHA-1 per derived value, about 150 ms, computed once per hosting/joining and cached, `NetplayAuth::STRETCH_ITERATIONS`), full 64 bit values derived from the stretched master (the secret used to be truncated to 32 bits), new domain strings (...2). Honest limit written into the header: a cost multiplier, not impossibility; the 30 bit direct join code stays weak against a GPU farm (about a day of one GPU), the 40 bit session code needs years of one GPU
- Search: `rg -n "buildSHA1|hashToUint64" sonic3air_online_stable_source` for any new value derived from a code or from a session ID
- Guard: core tests "auth: values derived from a code go through key stretching" (iteration floor, cached second use, the old single hash no longer matches)
- Lesson: a one-way hash of a small secret is not a secret; either add entropy or add cost, and say which.

## 2026-11-11 · shared-key-is-not-ownership · cpp
- Seed: RelayCore.h let any caller of HOST_REGISTER with the lobby key become the host of an existing lobby. The key derives from the session code that every friend holds.
- Broken assumption: "knows the key" means "is the host"
- Fix: HOST_REGISTER also carries a random 64 bit host secret that only the registering game process knows (RelayProtocol version 2); a later registration without the same secret is dropped silently and counted as a wrong key
- Siblings: DATA_H2R already needs the random host token; NetplayHost identity is a client-sent token (see the handoff: an address block on kick was rejected because it would lock out friends behind one NAT)
- Guard: core tests "a friend who knows the lobby key but not the host secret cannot take the lobby over" (mutation: removing the secret comparison turned two tests red), "the real host can re-register from a new address"
- Lesson: when every participant shares a secret, ownership needs a second secret that only the owner has.

## 2026-11-11 · per-source-state-keyed-by-address-and-port · cpp
- Seed: RelayCore kept rate limits and wrong-key counters per IP:port with a cap of 8192. One machine rotating the source port got a fresh allowance for every datagram, bypassed the block, and could fill the table so that real senders were dropped.
- Fix: state keyed by IP address only (allowance per IP raised to 8/s, burst 24, so a family behind one router still works); when the table is full, entries quiet for 120 s and then 10 s are dropped before newcomers are refused
- Guard: core tests (port rotation, flood fills the table then a newcomer is served), run_checks Y4c (another source port of a blocked IP stays blocked; the "other address" is now 127.0.0.2)
- Lesson: an attacker chooses the source port for free; key abuse state by something that costs them.

## 2026-11-11 · counter-never-decays · cpp
- Seed: NetplayHost::mFailedAuthByIP counted wrong proofs per IP forever (never reset, never pruned): eight typos, or a guesser behind the same NAT, locked a friend out for the whole session and the map grew without bound. Same shape: UDPSocket::mLanRequesterIPs stopped accepting new addresses at 16 entries for the life of the process.
- Fix: `NetplayLobby::AuthFailureTracker` (60 s window, a proven code resets, 256 entries at most, oldest dropped), `UDPSocket::rememberRecentAddress` (most recent 64)
- Search: `rg -n "std::map<std::string, int>|size\(\) < [0-9]+\)" sonic3air_online_stable_source/Oxygen/oxygenengine/source`
- Guard: core tests "an address that guessed wrong codes is ignored only for a minute", "the LAN requester list makes room"
- Lesson: every limiter needs a way back; a block that never ends is an outage for the wrong person.

## 2026-11-11 · unproven-connections-fill-the-table · cpp
- Seed: NetplayHost::createNetConnection refused every newcomer once 8 connections existed, and a stranger needs no secret to open one, so eight idle connections kept real friends out for as long as they were reopened.
- Fix: at most two unproven connections per address; a full table gives way (the oldest unproven connection older than 3 s is replaced); proven connections are never replaced (`NetplayLobby::chooseConnectionToReplace`). The fallback identity of a friend without token is now address and port (two friends behind one NAT were one identity, so one could take over the other's slot).
- Guard: core tests for the policy. Not tested end to end with eight real UDP clients.
- Lesson: a cap on a resource that anonymous peers can take must prefer the peers that proved something.

## 2026-11-11 · transient-hint-hides-status · cpp
- Seed: LobbyMenu::pressStart set mMessage ("Asked everybody to get ready...", "Nobody has joined yet.") and nothing cleared it while hosting, so the ready check countdown, the relay warning, the high ping warning and the "everybody is ready" line (all in the else branch of `if (!mMessage.empty())`) were never drawn again. W4 and Y3 passed because they read a log line written by update(), not what render() drew.
- Fix: hosting hints expire after 4 s (mHostingMessageSeconds); render() logs "Lobby: on screen: <what the bottom line shows>" when it changes; W4 and Y3 now require that line
- Search: `rg -n "mMessage" sonic3air_online_stable_source/Oxygen/sonic3air/source/sonic3air/menu`
- Lesson: a check for something that is drawn must observe what is drawn; a decision logged before the drawing proves only the decision.

## 2026-11-11 · promised-by-readme-nobody-implements · cpp
- Seed: README_ONLINE.txt and make_package.ps1 said the game installs bundled_mods by itself; no code did, so a fresh unzipped package ran without the co-op mod. Check A9 only grepped the README, so nothing could notice.
- Fix: ModManager::installBundledMods (called from EngineMain::initFileSystem, before the ROM is needed): mirrors bundled_mods/<name> into the mods folder (copies changed files, removes leftovers) and switches a newly installed mod on once
- Guard: run_checks U8a/U8b start a freshly unzipped package with an empty local savedata folder (the game then uses it instead of %APPDATA%)
- Lesson: a feature promised in a README needs a check that performs it, not one that greps the promise.

## 2026-11-11 · release-from-stale-build · powershell
- Seed: release.ps1 packaged whatever Sonic3AIR.exe was in the build folder unless -Build was given (the clean-tree check cannot see ignored build output), and it compared the new version only with local tags.
- Fix: a real release always builds; the exe must be newer than every tracked source file (a dry run warns); tags are fetched from origin first (failure refuses a real release)
- Lesson: a release must be derived from the commit it names, not from what happens to be on disk.

## 2026-11-11 · helper-and-game-disagree-about-a-file-name · cpp
- Seed: the update package contains Sonic3AIR.exe, update_helper.ps1 looks for the RUNNING exe's name; a renamed program passed the game's package check and failed in the helper after the whole download.
- Fix: the updater is switched off with an explanation when the exe is not named Sonic3AIR.exe (check T12b)
- Lesson: validate the preconditions of the last step before doing the expensive first steps.

## 2026-11-11 · unsigned-parameter-for-screen-position · lemon
- Seed: DropIn.drawPlayerLabel(u8 slot, u16 x, u16 y, ...) received s16 positions (py - 28, px partly off-screen); a negative value became 65xxx in the stock-engine fallback Renderer.drawText (s32).
- Fix: s16 parameters and s16 shared-memory stores; check A15 on the package
- Search: `rg -n "u16 (x|y)\b" DropInCoop/scripts`

## 2026-11-12 · checks-run-against-stale-installed-copy · powershell
- Seed: checks/run_checks.ps1 copied the co-op mod to `<exe folder>\bundled_mods`, but the engine installs bundled mods from `bundled_mods` in its WORKING directory (the source tree's game folder when the runner starts it), so every game stage ran against whatever copy was last put into %APPDATA%\Sonic3AIR\mods by hand. Stage K died at start with "Unknown function name 'DropIn.pick'" (the new script file did not exist in the installed copy).
- Broken assumption: the comment "the game installs the copy from its own folder at each start" holds for a check that starts the game from the build folder (the unzipped package stage U does); it does not hold when the working directory is somewhere else.
- Fix: the runner mirrors the source mod into the mods folder itself (robocopy /MIR; fails the run if that does not work).
- Search: `grep -n "bundled_mods" checks/*.ps1` (every place that relies on the automatic installation must start the game with the right working directory, or install the copy itself)
- Siblings: stage U and L4/L5 start the exe from the unzipped package folder (right directory, fine); the local stages F/G/P/Q ran on the hand-copied mod before this too.
- Guard: stage K needs a function that only the new script defines; it cannot pass on an old copy.
- Lesson: when a check installs something "for the game to pick up", check that the game really looks where the check put it.

## 2026-11-12 · lemon-stringformat-argument-limit · lemon
- Seed: checks/harness/CharPickHarness: a `stringformat` with 16 arguments failed to compile ("No appropriate function overload found calling 'stringformat'"); the game stops with a modal error dialog at start, so every runner wait ran out its full time before the cause was visible.
- Broken assumption: stringformat takes any number of arguments (the standard library has stringformat1 to stringformat8: at most 8).
- Fix: build long lines from several short stringformat calls (at most 8 arguments each).
- Search: `grep -n "stringformat(" -r DropInCoop checks/harness` and count the arguments of each call (more than 8 does not compile)
- Lesson: after an edit to a script, start the game once and look at the window before running a long stage (a script compile error is a dialog, not a log line).

## 2026-11-12 · init-hook-runs-after-every-state-load · lemon
- Seed: DropInCoop/scripts/main.lemon `Init()` reset all mod variables (`dropin.joined = false`, team state, party wants...). Found with stage K: after a friend reconnected in the game, its restored game said `dropin.joined 0` while the host and the other friends had 1 (player 2 was playing); the player-2 rules (hurt, rescue, team moves) then differ on that one computer, and the 64 KB memory comparison cannot see script variables.
- Root cause: the engine calls the script function `Init` at the end of EVERY `CodeExec::reinitRuntime`, which includes loading a game state (a friend who joins a running game, comes back, or is repaired). The state's script variables are loaded first and `Init` then overwrote them with defaults on that computer only.
- Fix: online (`DropIn.net()`) and in a running level (`level.framecounter != 0`) `Init` keeps what the state loaded; on a fresh start (counter 0) and offline it resets as before.
- Search: `grep -n "function void Init()" -r DropInCoop checks/harness sonic3air_online_stable_source/Oxygen/sonic3air/scripts` and read what each one resets; also anything in C++ that assumes script variables are zero after a load.
- Siblings: the stock `Init` in standalone/enginecallbacks.lemon only re-derives values from settings (safe to repeat, it says so itself); `InitializeGameCharacters` runs at level start on every computer at the same frame (fine); the test harness mods keep their counters in globals that the state restores (fine).
- Guard: K1f (a friend whose game connection breaks while playing is restored and reports the same bodies, with `joined` true, 1500 frames later). Not covered: other mod variables that are set once and never again; they are restored from the host now.
- Lesson: a reset hook that runs "on load" must know whether the load brought state with it.

## 2026-11-12 · host-decided-value-replaced-on-one-computer · cpp
- Seed: NetplayManager::setSessionCharacters (used by the friend for the host's start message) re-checked each pick against the friend's own list of installed extra characters and silently put the slot default in its place. That list is cached for 1 s and is empty while the script program reloads, so a host pick (extra character 90) could become Knuckles on one computer only: different actors, and the sync hash (64 KB work RAM) does not cover the picks.
- Root cause: a value that the host decided and that every computer must run identically was "sanitized" on the receiving side with local state. Sanitizing belongs to the authority; a receiver may only accept or refuse.
- Fix: friends use the host's picks exactly as sent or refuse the start with the "different mods" failure and a reason (NetplayLobby::findUnusableSessionPick, strict setSessionCharacters; the list is re-read right then; the same picks again during a repair are not re-checked). The host adopts what its own manager made valid (no divergence between what it sends and what it runs).
- Search: `grep -n "sanitize" -r sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network/netplay` and ask for each call: who is the authority, and is this the authority?
- Guard: core tests "a friend finds out whether it can use the host's picks exactly as sent ..." (mutating the helper turns them red). Not tested at runtime (a friend without the mod is refused earlier by the mod fingerprint; the stale-list window cannot be provoked reliably).
- Lesson: never replace an authoritative value with a default on one peer; refuse instead.

## 2026-11-12 · stale-state-undoes-local-choice · cpp
- Seed: NetplayClient lobby state handler took over the host's pick whenever the "changed by the host" bit was set and the pick differed from the friend's request. The bit stays set until the host accepts a changed request, and lobby states are rebroadcast about once a second, so a state sent before the host read a new request reverted the friend's choice (and the next heartbeat then asked the host for the old pick).
- Fix: NetplayLobby::CharacterRequestTracker: a fresh request is kept for 3 s or until the host's state shows it; only then a different pick with the bit set is taken over. Picks fixed at the start and host-side changes of a pick that the friend did not just ask for still apply at once.
- Search: `grep -n "mCharacterNotice\|mLobbyCharacters" -r sonic3air_online_stable_source/Oxygen`; any "take over what the server says" code needs to know whether the server has seen our newest request.
- Guard: core tests "an old lobby state ... does not undo a request that was just made" (settle time set to 0 turns them red).
- Lesson: optimistic local state needs a pending marker, or every old broadcast undoes it.

## 2026-11-12 · short-grace-timeout-discards-a-choice · cpp
- Seed: NetplayHost::friendsHaveAnnounced let the game start after 3 s without a friend's first lobby message, which fixed the friend's character at the slot default, with nothing written down.
- Fix: 10 s (NetplayLobby::ANNOUNCE_WAIT_SECONDS, messages are reliable so a friend silent for that long is about to time out), the host logs every friend that had not announced at the lock and every request that comes after the lock (once per friend), the friend logs when the fixed pick differs from what it asked for.
- Guard: core test for the wait rule. Not tested at runtime (would need a delayed first message).
- Lesson: when a fallback discards user input, say so in the log of both sides.

## 2026-11-12 · test-fixture-shares-the-fallback-value · lemon
- Seed: the only extra character of the checks was Sonic based and the mod's fallback for "base character unknown" is Sonic, so a broken base-character lookup (resolveExtraBaseCharacter) passed every check. Confirmed by mutation: with the lookup disabled the old K scenarios stay green; the new Knuckles-based slot 202 turns K3a red.
- Fix: checks\harness\ExtraSlotTestMod got slot 202 (CHARS_KNUCKLES_ALONE), used for player 4 in K1 and player 2 in K3; the expected body is a Knuckles.
- Lesson: a test double must differ from the default it is meant to be distinguished from.

## 2026-11-12 · clear-memory-slot-without-owner-check · lemon
- Seed: DropIn.convertPlayer2 cleared the object slot 0xffffcc9e (the dust cloud of the second character) unconditionally, the tails object at 0xffffcc0a only after an owner check.
- Fix: DropIn.isPlayer2DustObject (owner field +0x42 = 0xb04a, or the unrun stock dust object); harness checks the guard on the live memory (K1i) and the dust is still there for a Tails player 2 (p2dust 1 in K2).
- Search: `grep -n "zeroMemory" -r DropInCoop/scripts` (the other zeroMemory clears an actor slot that this mod itself created).

## 2026-11-12 · private-memory-areas-without-declared-size · lemon
- Seed: private scratch areas of players 2, 3 and 4 were bare numbers in three places; nothing said how large they are or that they must not overlap.
- Measured: the legacy helpers use the dust object at A6 (0x4a bytes) and one word at A5 = A6 + 0x70, so the areas did not overlap (player 4: up to 0x8fe1f1, player 2 from 0x8fe200). Not a live defect, but unguarded.
- Fix: constants SPEED_SIZE, SCRATCH_SIZE, PARTY_SCRATCH3/4 and check B4 (all six areas declared, no overlap). Third-party extra-character code may use A5/A6 differently: unknown.

## 2026-11-12 · check-script-overwrites-the-players-copy · powershell
- Seed: run_checks.ps1 mirrors the repository's DropInCoop over %APPDATA%\Sonic3AIR\mods\DropInCoop at every run (needed: the engine only installs bundled mods from its working directory), without keeping what was there.
- Fix: if the installed copy differs from the source (SHA-256 of every file), it is copied to %APPDATA%\Sonic3AIR\mods_backup\DropInCoop_<time> first (newest 3 kept; outside the mods folder so the game does not load it).
- Lesson: a check that "installs the thing under test" into the user's real folders must back up what it replaces.

## 2026-11-12 · lemon-oneline-if · lemon
- Seed: checks/harness/BSMultiHarness/scripts/main.lemon:196 and :329 - 'if (cond) statement' on one line stops the game with a Script compilation error
- Broken assumption: Lemon accepts the statement of an if on the same line, like C does
- Search: `powershell -NoProfile -File checks/lint_lemon_oneline_if.ps1`
- Siblings: BSMultiHarness main.lemon:196-198 fixed (three if (...) pad | = ... lines) · BSMultiHarness main.lemon:329 fixed (if (...) Checks.report(...)) · all 3034 other .lemon files in the repo not a bug (scan finds no other same-line if)
- Guard: checks/lint_lemon_oneline_if.ps1 with -SelfTest (red on the old lines, green on the fix)

## 2026-11-12 · stale-compiled-script-cache · powershell/engine
- Seed: sonic3air_online_stable_source/Oxygen/sonic3air/saves/scripts.bin (the engine's compiled script cache) was older than the edited game scripts; the engine loaded it because only its core-module hash is compared, so a check "against the changed scripts" ran against the OLD ones with no message (first symptom: the harness reported "Unknown function name 'BSMulti.readRosterMask'" although the function was in the source; the offline "unchanged" comparison had passed trivially before that)
- Broken assumption: edited game scripts are used by the next game start
- Search: `rg -n "scripts.bin|loadBaseScriptFromBinary" sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/simulation/LemonScriptProgram.cpp checks/*.ps1`
- Fix: run_checks.ps1 removes saves\scripts.bin when a game script is newer than it (the engine writes it again after compiling from source).
- Guard: the removal message in the run output; J9 compares the offline run with the golden recording AFTER the cache was rebuilt from the new scripts (16 lines identical).
- Lesson: when a check proves "no change", first prove that the changed code was actually the code that ran.

## 2026-11-12 · lemon-ternary-mixed-constant-address · lemon
- Seed: checks/harness/BSMultiHarness/scripts/main.lemon BSH.stateBase: `return BSH.active() ? (BSH.BLOCKS + runner * BSH.STRIDE + 0x500) : 0xffffe420` returned the wrong address (reads and writes both went to the block address although the condition was false), so layout edits never reached the running stage
- Broken assumption: a ternary with a constant expression and a literal gives the chosen operand with the type of the other
- Search: `rg -n "\? \(?[A-Za-z.]+ \+ .* : 0x" --glob "*.lemon"` and every ternary that returns an address
- Fix: plain if/else with a typed local (production bluespheres_multi.lemon uses no ternary for addresses or u8 values)
- Guard: the golden comparison J9 and the multi-runner checks read the layout back from the same RAM that the game uses.

## 2026-11-12 · stock-memory-used-as-state-flag · lemon
- Seed: first design of BSMulti read "active" from the work RAM header at 0xffffe5c0, which in the stock stage holds the Tails follower's position history (nonzero) so the stock path would have looked "active"
- Broken assumption: a RAM area that is unused in the new mode is zero in the old mode
- Search: `rg -n "0xffffe5[0-9a-f][0-9a-f]" --glob "*.lemon"`
- Fix: the "active" flag lives in the shared memory (zero in the stock game), the RAM header is read only while that flag is 1; the harness reads the same flag.
- Guard: J9 (offline run state equals the recording) and the unit check for the memory layout.

## 2026-11-12 · powershell-wrapped-array-in-pipeline · powershell
- Seed: checks/run_checks.ps1 Get-JReports returns `,@(...)`; `Get-JReports ... | ForEach-Object` then saw ONE object (the whole array), so a regex matched only the first report line and the spectator check reported "views: 0" although the log had views 0 and 1
- Search: `rg -n "Get-(K|J)Reports .*\|" checks/run_checks.ps1`
- Fix: iterate with foreach ($line in (Get-JReports ...)) .

## 2026-11-12 · lemon-string-256-limit · lemon
- Seed: checks/harness/BSMultiHarness/scripts/main.lemon BSH.stateLine()/"bs end" report: a state of four runners built as one stringformat result stopped the game with "Too long string" (lemon/utility/FastStringStream.h: every stringformat result is limited to 0x100 = 256 characters)
- Broken assumption: a script string can be as long as needed (here: prefix plus 4 runner entries of about 55 characters each joined with " | ", plus a tail)
- Search: `rg -n "stringformat\(\"%s" --glob "*.lemon" checks DropInCoop` (every stringformat that feeds a string back into itself in a loop or joins variable-length parts)
- Fix: BSH.reportState emits one report line per runner (every part starts with "f<frame> ") and run_checks.ps1 puts the parts of a frame together; with one runner the line is unchanged (golden format). BSH.hexState (unbounded) removed; the probe list of differing bytes is capped at 12 entries.
- Guard: check J*l requires every report text to be at most 250 characters, and "Too long string" is in the script error pattern of stage J.

## 2026-11-12 · render-phase-ram-write-not-undone · lemon
- Seed: sonic3air_online_stable_source/Oxygen/sonic3air/scripts/level/special/bluespheres_multi.lemon BSMulti.undoAddress - the render of a runner that shows the emerald art switched it back with Nemesis.loadDataToVRAM, which writes its decompression buffer 0xffffaa00 and stack leftovers 0xfffffdf6 into the hashed work RAM, only on the computer watching that runner: false desync repairs (3 in a 4 player run)
- Broken assumption: everything the render phase writes into work RAM is in the undo set; the stage start probe (one frame, ring art only) proved that
- Search: `rg -n "Nemesis\.|Kosinski\.|updateSpritePattern|Enigma\." sonic3air_online_stable_source/Oxygen/sonic3air/scripts/level/special/bluespheres_multi.lemon`
- Siblings: bluespheres_multi.lemon BSMulti.updateEmeraldArt Nemesis path fixed (undo ranges 0xffffaa00 len 0x200 and the stack 0xfffffd00 len 0x100) · first fix used 0xffffaa00 len 0x600, which also covered the sprite lists at 0xffffac00: the runner vanished from the picture (seen in the screenshot) fixed, range cut to 0x200 · Kosinski.decompress in updateEmeraldArt not a bug (writes only the shared scratch area, probe at call 560/640 shows 0 bytes)
- Guard: harness probe now runs at calls 100, 470, 560, 640 and also renders back to runner 0 (art switch both ways); unit check 'bs unit undo' (no undone range overlaps the sprite lists); check J3m counts runner pixels in the picture
- Lesson: a probe must be run in every phase of the thing that is rendered (here the emerald sequence), not only at the start; and an undo range must be as small as the measured write

## 2026-11-12 · render-phase-ram-write-not-undone · lemon
- Seed: bluespheres_multi.lemon BSMulti.cleanup: clears restore_pending without restoring the undo set; the last render's RAM stayed in hashed work RAM when the stage ended
- Broken assumption: the stage loops always do a frame wait after the last render, which restores the RAM
- Search: `rg -n 'restore_pending' sonic3air_online_stable_source --glob *.lemon`
- Siblings: bluespheres_multi.lemon BSMulti.cleanup fixed (calls onbeforeyield first) · BSMulti.mainLoop level.restart return path fixed (same cleanup) · game_pause.lemon pause loop: waitForNextFrame without a render fixed (bsmulti.onpauseframe) · 0xfffff62c sprite count written by RenderSprites not in the undo set fixed (undo index 6)
- Guard: harness override of BSMulti.cleanup reports pending/diff; J*s (red on old code: diff 9); pause probe J*r; J9f source check

## 2026-11-12 · ghost-participant-never-leaves · lemon
- Seed: bluespheres_multi.lemon roster fixed at stage start; a player who left keeps a zero-input runner that counts as running (up to 7 minutes)
- Broken assumption: a roster member keeps playing or fails by himself
- Search: `rg -n 'STATUS_RUNNING|isRunning' sonic3air_online_stable_source --glob *bluespheres_multi.lemon`
- Siblings: evaluateEnd end rule fixed through bsmulti.updateidle (30 s without any button = timed out)
- Guard: unit checks idle1-3, scenario J4 (end reason 1 at frame ~1992, not the 7 minute cap)

## 2026-11-12 · checksum-misses-fields · lemon
- Seed: bluespheres_multi.lemon BSMulti.updateChecksums: object hashed 0x48 of 0x4a bytes, plane B word of runners 1-3 not hashed
- Broken assumption: word loops over a block cover every field that matters
- Search: `rg -n 'sumWords' sonic3air_online_stable_source --glob *.lemon`
- Siblings: grid checksum 16 bit sampled once per 8 frames not a bug (design trade-off, state checksum changes with every collection)
- Guard: harness checksum probe J*q (changes plane B, tail bytes, idle counter; red on the old sum)

## 2026-11-12 · lost-session-role-byte · lemon
- Seed: bluespheres_multi.lemon pickView/ownRunner read u8[0x8fff00] which the engine sets to 0 when the session ends mid-stage
- Broken assumption: the online role byte stays valid while the stage runs
- Search: `rg -n '0x8fff00' sonic3air_online_stable_source/Oxygen/sonic3air/scripts --glob *.lemon`
- Siblings: BSMulti.decide reads it only at the stage start not a bug
- Guard: unit check bs unit role (effectiveRole)

## 2026-11-14 · msvc-only-api · cpp
- Seed: Oxygen/oxygenengine/source/oxygen/network/netplay/NetplayManager.cpp:41 - _stricmp/_strnicmp do not exist outside MSVC, the web build failed to compile
- Broken assumption: the fork is only ever compiled on Windows, so MSVC-only names are fine
- Search: `rg -n '_stricmp|_strnicmp|_wcsicmp|strcpy_s|sprintf_s|_snprintf|fopen_s' sonic3air_online_stable_source --glob '*.cpp' --glob '*.h' --glob '!external'`
- Siblings: NetplayManager.cpp fixed (strcasecmp aliases under #ifndef _win32) · rest of the fork none found by the search, the full web build compiles
- Guard: checks/build_web.ps1 compiles the whole fork with clang/Emscripten, so any new MSVC-only call fails there

## 2026-11-14 · missing-include · cpp
- Seed: librmx/source/rmxbase/tools/Tools.cpp:382 - std::strftime used without <ctime>
- Broken assumption: <iomanip> pulls in <ctime> on every standard library
- Search: `rg -n 'std::(strftime|time|localtime|gmtime|clock)\b' sonic3air_online_stable_source --glob '*.cpp' --glob '*.h'`
- Siblings: Tools.cpp fixed (#include <ctime>) · other files compile fine with libc++ in the web build
- Guard: checks/build_web.ps1 (libc++ is strict about includes)

## 2026-11-14 · unguarded-web-code · cpp
- Seed: sonic3air/source/sonic3air/menu/MainMenu.cpp:138 - web-only notice timer update and render block compiled on every platform
- Broken assumption: a state that never becomes non-zero on Windows is harmless, so no platform guard is needed
- Search: `rg -n 'mBrowserNotice' sonic3air_online_stable_source`
- Siblings: MainMenu.cpp lobby entry not a bug (already under platform_web) · SelfUpdater.cpp:1197 not a bug (non-windows stub branch)
- Guard: Windows verification pass reads the diff of every web commit; Windows build and Quick 25/25 after wrapping

## 2026-11-14 · relay-place-bound-to-transport · cpp
- Seed: oxygen_netcore/network/Sockets.cpp + netplay/NetplayClient.cpp: after the browser's relay WebSocket dropped and reconnected, the friend's game froze for good (host timed it out; friend never noticed)
- Broken assumption: a friend's place at the relay (token, made-up address) survives the transport that carried it, and a silent host is noticed by the connection's own timeout
- Search: `rg -n 'mRelayToken|getMillisecondsSinceLastMessage|mSeenRelayRejoins' sonic3air_online_stable_source/Oxygen/oxygenengine/source`
- Siblings: Sockets.cpp CLIENT_JOINED new token fixed (rejoin counter; also covers a restarted native relay) · NetplayClient.cpp relayed game silent for 10 s fixed (watchdog; netconnection times out only with unconfirmed reliable packets, inputs are unreliable) · HOST_REGISTERED with a new host token not a bug (friends rejoin, handled above)
- Guard: web_net session A6 (relay drops every WebSocket, friend must come back, frames advance, no repairs) and A7 (host only)

## 2026-11-14 · log-path-assumes-desktop · cpp
- Seed: NetplayManager.cpp writeOnlineLog: fopen($APPDATA/Sonic3AIR/online_log.txt) fails silently in the browser (no such folder)
- Broken assumption: APPDATA exists and the Sonic3AIR folder exists
- Search: `rg -n 'getenv\("APPDATA"\)' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network`
- Siblings: NetplayManager.cpp writeOnlineLog fixed (browser: /sonic3air/savedata) · NetplayClient.cpp:419, NetplayManager.cpp dump/debug paths not a bug (behind testhooks, never enabled in the browser)
- Guard: web_net checks read the online log of every browser; empty log fails A5

## 2026-11-14 · compile-stamp-as-compatibility-key · cpp
- Seed: NetplayManager::getActiveModsInfo used __DATE__ __TIME__ so no two builds (browser vs Windows) could play together
- Broken assumption: every player runs the very same compiled binary
- Search: `rg -n '__DATE__|__TIME__' sonic3air_online_stable_source/Oxygen --glob '*.cpp' --glob '*.h'`
- Siblings: NetplayManager.cpp fixed (fixed netplay_compatibility_id text, bump when simulation or protocol changes)
- Guard: session N (Windows and browser in one lobby)

## 2026-11-14 · signed-int-from-bitwise-op-in-test · js
- Seed: checks/relay_ws/test/relay.test.mjs:176 token ^ 1 is negative for tokens above 2^31, writeUInt32BE threw: the forged-data test failed about one run in two
- Broken assumption: a bitwise operator on a uint32 gives a uint32 in JavaScript
- Search: `rg -n ' \^ ' checks/relay_ws`
- Siblings: relay.test.mjs:176,178 fixed (>>> 0)
- Guard: test ran 6 times in a row green after the fix

## 2026-11-14 · synthetic-key-without-char-event · js
- Seed: checks/web_net/harness.mjs type(): CDP keyDown with text gave no keypress, so the game's text field stayed empty
- Broken assumption: a keyDown event with text produces typed characters in SDL
- Search: `rg -n 'dispatchKeyEvent' checks/web_net`
- Siblings: harness.mjs type() fixed (rawkeydown + char + keyup)
- Guard: session A types the lobby code and must join

## 2026-11-14 · build-output-leaks-local-path · powershell
- Seed: checks/build_web.ps1 - web_build/loader.js and sonic3air_web.wasm carried the builder's absolute folder and Windows user name; published to GitHub Pages
- Broken assumption: build output is anonymous, but file_packager writes absolute paths into loader.js and the compiler embeds __FILE__ paths in the wasm
- Search: `grep -rl -a -i -E "<windows user name>|Users[/\]" web_build`
- Siblings: web_build/loader.js fixed (path made relative after packaging) · web_build/sonic3air_web.wasm fixed (-ffile-prefix-map via WEB_SOURCE_PREFIX_MAP) · published gh-pages history fixed (branch replaced with a fresh single commit) · git-tracked files not a bug (git grep finds nothing)
- Guard: build_web.ps1 scans every output file for the workspace path and user name and fails the build

## 2026-11-15 · gui-exe-called-without-wait · powershell
- Seed: checks/build_android.ps1 - `& .\Sonic3AIR.exe -pack` returned at once (GUI subsystem exe), the script then copied enginedata.bin before it was written; passed once by luck, failed the next run
- Broken assumption: calling an .exe with & waits for it to finish
- Search: `grep -rn '& *"\?\.\Sonic3AIR.exe' checks/*.ps1`
- Siblings: build_android.ps1 fixed · build_web.ps1 same line fixed (latent race, was hidden by the 90 s wait for scripts.bin that follows)
- Guard: both scripts use Start-Process -Wait and throw if audiodata/enginedata/gamedata.bin are missing afterwards

## 2026-11-15 · request-dropped-by-first-start · cpp
- Seed: NetplayManager::updateLobbyDirectory called LobbyDirectory::stop() before its first start(); stop() reset the list/lookup request the menu had queued (QUICK JOIN opened the menu and asked at once), so the flow waited 15 s and said "the lobby server does not answer" (stage P1c, real game against relay_ws)
- Broken assumption: stop() on a directory that never ran is a no-op, and a stopped request ends as idle (nobody waits for idle)
- Search: `grep -rn "mLobbyDirectory\.\(stop\|start\)\|requestList\|requestResolve\|startPublishing" sonic3air_online_stable_source/Oxygen`
- Siblings: requestResolve (same path, fixed by the same change) · startPublishing (only called after start, not affected) · LobbyDirectory::stop() left PENDING as IDLE (fixed: FAILED)
- Guard: core test "requests made before the first start are still answered" and "stopping with a request waiting makes it fail, not idle"; stage P1c

## 2026-11-15 · desktop-capture-in-checks · powershell
- Seed: first draft of checks/run_lobby_checks.ps1 took screenshots with CopyFromScreen of the game window rectangle while another program (the player's own window) was in front: the picture showed a private conversation (deleted at once, git-ignored folder)
- Broken assumption: SetForegroundWindow brings the game window to the front
- Search: `grep -rn "CopyFromScreen" checks/*.ps1`
- Siblings: run_lobby_checks.ps1 fixed (the game saves its own screen: S3AIR_SHOT_DIR, never the desktop) · run_checks.ps1 Save-GameScreenshot and the L4 picture fixed (skip when the game window is not in front) · run_checks.ps1 Save-ScreenPicture (whole screen for error windows) NOT changed: needs the owner's OK
- Guard: run_lobby_checks.ps1 contains no CopyFromScreen (grep above)

## 2026-11-15 · udp-port-shared-in-test · cpp
- Seed: checks/stable_online_core_tests.cpp stand-in directory servers: a second UDP socket bound the same port as the first (Windows sockets here are opened with address reuse), datagrams went to the first one
- Broken assumption: bindToPort fails when the port is taken
- Search: `grep -n "bindToPort" checks/stable_online_core_tests.cpp`
- Guard: every stand-in server takes the next free port from a counter
- Note: the game's own host socket behaves the same (two games hosting on one PC bind UDP 28840 silently); not changed

## 2026-11-15 · menu-overrides-host-setting · cpp
- Seed: LobbyMenu::createLobby called NetplayHost::setMaxPlayers(4) right after the host constructor had applied S3AIR_NETPLAY_MAXCLIENTS, so a lobby meant to hold one friend took two (stage X6/X7 of the backend suite failed: second friend got slot 3, not "lobby full")
- Broken assumption: nothing else sets the player limit after the host object reads its own settings
- Search: `grep -rn "setMaxPlayers\|mMaxClients" sonic3air_online_stable_source/Oxygen`
- Siblings: none (only the menu calls setMaxPlayers)
- Guard: stage X6/X7 (full lobby, retry) in run_online_backend_checks.ps1

## 2026-11-15 · threshold-inside-sampling-noise · js
- Seed: checks/web_net/run_web_net_checks.mjs A6c required the host to advance more than 600 frames between two samples of an online log that is written every 5 s (up to 300 frames of noise); it failed twice with +581 although sync and repairs were fine
- Broken assumption: the last log line is the current frame
- Search: `grep -n "frame >" checks/web_net/run_web_net_checks.mjs`
- Siblings: the friend side of the same check already used +300; A5/B2 compare repairs and sync, not frame counts
- Guard: threshold now +300 with the reason written next to it

## 2026-11-14 · signed-int-from-bitwise-op-in-test (recurrence) · js
- Seed: the new signalling tests in checks/relay_ws/test/relay.test.mjs repeated `token ^ 1` (negative above 2^31, writeUInt32BE threw)
- Broken assumption: same as above, a bitwise operator on a uint32 gives a uint32
- Search: `rg -n ' \^ ' checks/relay_ws checks/web_net`
- Siblings: relay.test.mjs forged-signal test fixed (>>> 0); the earlier fix at 176/178 was already right
- Guard: tests run green repeatedly (31 of 31)

## 2026-11-15 · windows-min-macro-in-shared-code · cpp
- Seed: Sockets.cpp (new direct-connection retry code) used std::min; it compiled for the web target and failed for MSVC (error C2589) because windows.h defines min as a macro (Sockets.cpp includes winsock2 with WIN32_LEAN_AND_MEAN but Windows headers still pull it in)
- Broken assumption: code that builds with clang/emscripten builds with MSVC
- Search: `rg -n 'std::(min|max)\(' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen_netcore` (only unparenthesised uses inside files that include windows headers matter)
- Siblings: Sockets.cpp:1422 fixed ((std::min)); DirectLink.h has none; other files already use the parenthesised form or do not include windows headers
- Guard: build_online_stable.ps1 (Windows build) is part of the final verification of every change to shared netcore files

## 2026-11-15 · shared-global-owned-by-every-instance · cpp
- Seed: Sockets.cpp:1184 - startRelay() set up the browser-wide direct-connection bridge for the lobby directory socket too
- Broken assumption: only one UDPSocket per page uses the direct connections; every relay role is a game connection
- Search: `git grep -n 'mDirect.setup(' ; git grep -n 'startRelay(' ; checks/lint_directlink_guard.ps1`
- Siblings: Sockets.cpp stopRelay mDirect.shutdown fixed (inert when never set up) · Sockets.cpp updateDirect polling the shared signal queue fixed (returns when mdirectsupported false)
- Guard: checks/lint_directlink_guard.ps1 rule 4 plus self test; web_net P1b/P1c

## 2026-11-15 · stale-channel-after-identity-change · cpp
- Seed: Sockets.cpp CLIENT_JOINED: a friend that got a new relay place kept using its old direct channel for the first datagrams of the restarted game connection
- Broken assumption: updateDirect() runs before the netplay layer sends again after a relay rejoin
- Search: `git grep -n 'mRelayRejoinCount\|mDirectRejoinSeen' ; git grep -n 'closePeer(' `
- Siblings: Sockets.cpp updateDirect rejoin handler fixed (kept, now idempotent; the close happens at the moment the new place is learned) · host side stale direct peer of the old friend number not a bug (closes by itself when the friend closes its pc; relay drops data to a gone pipe)
- Guard: web_net session P6 (relay WebSockets dropped during direct play, friend frames must advance)

## 2026-11-15 · patience-clock-anchored-to-start-not-request · c++ (shared netcore)
- Seed: oxygen_netcore/network/LobbyDirectory.h isWaitingForServer / mSecondsNotReady - the 60 s "server may be asleep" window counted from the start of the directory (or the last answer), not from the player's request. After one window ran out, every later quick join / code lookup failed at once with "does not answer".
- Broken assumption: "the time since the connection started" is the same thing as "how long this request has waited".
- Evidence: session L5 (first version) against a closed port: the second lookup ended after 30 s of the test's own sleeps with no waking state (red before the fix); after the fix the second lookup takes 60 s and shows waking again.
- Fix: `restartPatience()` called by requestList (player requests only; the menu's own 8 s refresh passes userRequest=false, or a server that stays down would never be given up on), requestResolve, startPublishing and NetplayManager::startPublishingLobby.
- Search: `rg -n "mSecondsNotReady|isWaitingForServer|restartPatience" sonic3air_online_stable_source` and every caller of requestList/requestResolve/startPublishing.
- Siblings: requestList | fixed | requestResolve | fixed | startPublishing (and the host's startPublishingLobby) | fixed | LobbyMenu auto refresh | deliberately not restarting
- Guard: core tests "a request of the player restarts the patience clock" (+ the refresh and list variants); web_net L5a-L5c (the second lookup must take 50..75 s and show waking, the third must succeed when the relay starts inside its window).
- Lesson: a timeout that belongs to a request must be started by the request.

## 2026-11-15 · goodbye-sent-after-transport-stopped · c++ (netplay)
- Seed: NetplayManager::closeConnections stopped the relay (browser: closed the WebSocket) and only then deleted the host and client, whose destructors send the "I am leaving" packet. In relay mode the goodbye never left: a friend learned that the host had left only after about 72 s (the 30 s lobby timeout, then 40 s rejoin attempts), instead of at once.
- Broken assumption: the destructor can still send, whatever was torn down before it.
- Evidence: web_net L8 (first run): host presses LEAVE LOBBY, the listing was gone in 0.2 s but the joiner got HOST_CLOSED only after 72 s; after reordering, 1 s.
- Fix: delete host and client first, then stop the relay (same function). The friend leaving gets the same benefit (the host sees it at once).
- Search: `rg -n "stopRelay\(\)|SAFE_DELETE\(mNetplay" sonic3air_online_stable_source/Oxygen/oxygenengine/source` (only closeConnections tears both down).
- Siblings: LobbyDirectory::stop (own socket, nothing to say goodbye with) | not a bug; closing a browser tab has no goodbye at all (a page cannot send while it is unloading a WebSocket reliably): the joiner is told after about 72 s by the existing rejoin timeout | by design, reported.
- Guard: web_net L8b (joiner told within 15 s after LEAVE LOBBY).
- Lesson: teardown order matters when the objects being destroyed still need the connection to say goodbye.

## 2026-11-15 · main-loop-only-on-animation-frames · c++ + browser glue (web build)
- Seed: librmx SystemManager::run - `emscripten_set_main_loop_arg(loop_func, this, 0, 1)` runs the whole game (network update, simulation, rendering) from animation frames. A hidden tab gets none, its timers drop to about one per second (after five minutes about one per minute), so a lockstep game stalls for everybody; and Game::shouldPauseOnFocusLoss paused an online game when the page lost the focus (the pause also stops the frames the other players wait for).
- Broken assumption: "the page is always visible, so animation frames always come"; and "pausing my own game on focus loss only affects me".
- Evidence: web_net session T (first run, red): no notice anywhere. Measured with a second tab making the first one hidden (Chrome's own rules): raw page counters in a hidden tab: animation frames 0/s, main-thread timer 1.5/s (0.0-0.1/s after 5 minutes), Worker timer 62/s unchanged.
- Fix: a Web Worker ticks the main loop while the tab is hidden and an online session exists (NetplayManager.cpp, `s3air_background_tick`); the page's visibilitychange handler tells the game at once (`PlayerAwayPacket`, unreliable, ignored by older games) and sets the tab title; peers show "Waiting for NAME", the host drops a friend silent for 25 s, a friend gives up on a host that announced its absence after 60 s; Game::shouldPauseOnFocusLoss never pauses a running online game in the browser build.
- Search: `rg -n "emscripten_set_main_loop|setInterval|setTimeout|requestAnimationFrame|shouldPauseOnFocusLoss|onApplicationLostFocus" sonic3air_online_stable_source` (not external/).
- Siblings: DirectLink.h JS keep-alive timer (`setInterval` on the main thread: about one per second in a hidden tab, the 2 s staleness limit still holds; after 5 minutes hidden it would not and the game would fall back to the relay by its own rules; T5 measures 25 s only) | suspected for long hides, not changed (session P timing must not change) · Sockets.cpp WebSocket reconnect timers (event driven, run in a hidden tab) | not a bug · lobby menu / directory refresh (run from the same main loop, so they tick) | not a bug · Android/iOS focus pause | not touched (the task is browser-only).
- Guard: checks/lint_hidden_tab_guard.ps1 (one animation-frame loop and no other caller of the main loop, worker ticks and tab glue behind PLATFORM_WEB, no focus pause for a running online game, PlayerAwayPacket handled only behind PLATFORM_WEB; with -SelfTest) + web_net session T + core tests "stall: ..." and "away packet: ...".
- Lesson: in a lockstep game every browser behaviour that stops one player's loop stops all of them: look at what drives the loop, and what can pause it.

## 2026-11-15 · counter-measured-in-the-wrong-state · c++ (netplay, web build)
- Seed: NetplayClient::updateConnection (mStarvationSeconds) and NetplayHost::mStallStartTicks - a "no frame for N seconds" counter ran in states where no frame is expected (lobby, game state loading, the host still in its menu after START GAME) and was read for the notice before it was reset.
- Broken assumption: "no new frame from the host" always means a stall; and the counter is only read while the thing it measures is running.
- Evidence: web_net T6 (red before the fix): friend after 20 s in the lobby showed "Waiting for Player: no answer (2 s)" from the start of the game for 7 samples (the host was still picking a save); after the fix no banner at all. (The first theory, a counter that grows in the lobby, was real in the code but the visible cause was the host's menu.)
- Fix: NetplayStall::StarvationTimer (NetplayStallLogic.h): resets in every state that is not a running game, counts only after the first frame of the game; a host that answers but plays no frames is not blamed (only silence or a announced hidden tab is); the host's wait only counts while canBeginNextFrame still looks at it (mStallLastCheckTicks).
- Search: `rg -n "Starvation|mStallStartTicks|getMillisecondsSinceLastMessage" sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network/netplay`
- Siblings: NetplayHost::mStallStartTicks | fixed (stale wait after a menu or a new game) · NetplayClient 10 s silence rule | not changed (existing, only in GAME_RUNNING) · mStallGrace | reviewed, fine.
- Guard: core test "stall: the starvation timer ignores the lobby and the host's menu ..." and web_net T6.
- Lesson: a measured duration needs the state it belongs to, in its reset as well as in its reading.

## 2026-11-25 · guard-passes-on-the-normal-case · powershell + node (checks)
- Seed: checks/web_net/run_web_net_checks.mjs session T (T3c, T4b) and checks/lint_hidden_tab_guard.ps1 (rules 1, 2, 4), found in the review of Task 5.
- Broken assumption: "if the check passes when the feature works, it fails when the feature is missing". T3c's regex `reconnect|dropped|away|background|too long` and T4b's "told" regex both match the ordinary notice "Waiting for Player: their tab is in the background (3 s)" that is on screen the whole time; the lint counted `#ifdef PLATFORM_WEB` minus `#endif` as text (so an `#else` branch counted as web code), accepted a name in a comment, keyed files by base name and looked at .cpp only.
- Evidence: node one-liner: old T3c regex matches the normal waiting text (true), new one does not (false). The committed lint run against a copy of the key files with one bad form each: PASS for the `#else` branch, the `#if 1/#endif` pair in front of a use, a requestAnimationFrame in a header, one in the web shell and a name only in a comment (5 of 6 accepted; the sixth, a same-named file in another folder, was caught only because of the order in which the files were read). The new script rejects all six, each by its own rule (self test names the rule per form).
- Fix: T3c waits for the exact banner "Reconnecting to your game", new T3d asserts that the friend is back in its slot (restore line, 300+ frames in 12 s each, banners gone, in sync, repairs 0), T4b asserts the banner of the stopped game (the text on the screen), not only the console line; lint: comments removed first, a real #if/#ifdef/#ifndef/#elif/#else/#endif stack, any use of PlayerAwayPacket counts, rule 1 covers .cpp .h .c .js .html and the web shell and forbids any other caller of the main loop (setInterval/setTimeout drivers), files keyed by relative path, wired into run_checks.ps1 as B6. The self test lists 24 bad forms, each tied to the rule that must catch it, a check that the mutation changed something, and 3 good forms that must stay accepted.
- Also found: under Windows PowerShell 5.1 (what run_checks.ps1 starts) `Get-ChildItem -LiteralPath ... -Include` ignores -Include, so the first version of the lint read all 3446 files (pictures too) instead of the 972 sources; fixed with an explicit extension filter and a self test assertion that no other file is read.
- Search: `rg -n "\-LiteralPath.*-Include|-Include.*-LiteralPath" checks` (no other hit: lint_directlink_guard.ps1 and run_checks.ps1:446 use -Path with -Include, which works) and `rg -n "test\(/.*\|.*/" checks/web_net/run_web_net_checks.mjs` for alternations in session T assertions.
- Siblings: session T regexes T1e/T2b/T2c/T2h/T2i/T3b (the "dropped|removed|left the game" and "return to" texts do not occur in the normal waiting banner) | not a bug · lint_directlink_guard.ps1 file listing | not a bug (-Path works) · T3b wording | unchanged.
- Guard: lint_hidden_tab_guard.ps1 -SelfTest (rule-tagged bad forms, no-op mutation check, good forms) and the T3c/T3d/T4b assertions.
- Lesson: for every guard ask what the unbroken system produces and whether the check would pass on that too; a self test must name the rule it expects, or a form caught by another rule proves nothing.

## 2026-11-25 · file-list-goes-stale-against-imports · docker + node (checks/relay_ws)
- Seed: checks/relay_ws/Dockerfile `COPY package.json protocol.mjs relay_core.mjs ws.mjs server.mjs ./` named five files; relay_core.mjs also imports directory.mjs (added in 1.3). An image built from it ends at start with ERR_MODULE_NOT_FOUND: the container route of every free Docker host (Render, others) was dead. Found while writing the hosting guide, whose draft repeated the same five-file list for a manual copy.
- Broken assumption: a hand-written list of "the files the program needs" stays complete when a module is added.
- Evidence: copy exactly the five files to an empty folder and run `node server.mjs` -> Cannot find module '.../directory.mjs' imported from relay_core.mjs (test/hosting.test.mjs "container image", red before the fix). Nothing ever built the image (no Docker on the check machine), so no test noticed.
- Fix: `COPY package.json *.mjs ./` (the next module is included without anyone remembering). The hosting guide copies the whole folder instead of naming files.
- Search: `git grep -n "relay_core.mjs\|ws\.mjs" -- . ':!checks/relay_ws/*.mjs'` (only CLAUDE_HANDOFF.md prose and the Dockerfile) and `git grep -n "^COPY" -- '*Dockerfile*'`.
- Siblings: checks/relay_ws/.dockerignore (excludes test, node_modules, *.md: nothing the server needs) | not a bug · checks/build_relay.ps1 / package_files/DEPLOY_RELAY.txt (the C++ relay, one source file) | not affected · checks/make_package.ps1 (does not ship relay_ws) | not affected.
- Guard: test/hosting.test.mjs "container image": walks the real import graph from server.mjs, requires every file to match a COPY pattern, then starts the program from a folder holding exactly the copied files and asks /health.
- Lesson: derive the list of files a deployment needs from the code (or copy everything), and run the deployed shape at least once without the tools that hide the gap.

## 2026-11-25 · forwarded-header-trusted-at-the-wrong-end · node (checks/relay_ws)
- Seed: server.mjs 'upgrade' handler with TRUST_PROXY=1 took the FIRST entry of X-Forwarded-For as the player's address (the same string keys the connection cap, the rate limits, the wrong-key block and, in directory.mjs, the 5-wrong-codes-a-minute guess limit).
- Broken assumption: "the proxy puts the player's address first and nothing else is in the header". Proxies that append (nginx $proxy_add_x_forwarded_for, Cloudflare, and Render according to a user's test on its feedback board, not documented by Render) keep what the player sent in front, so a player chose its own address freely: unlimited connections, unlimited wrong keys, and unlimited guesses at 6 digit lobby codes (a fresh fake address per connection), which the README says is not possible. Also any text was accepted as an "address" (no validation).
- Evidence: test/hosting.test.mjs "TRUST_PROXY=1" red before the fix: three connections with three different faked first entries behind one real address were all let in ([101,101,101], expected [101,101,429]); and with `X-Forwarded-For: aaa/bbb/ccc` (not addresses) each text was its own identity.
- Fix: `playerAddress()` in server.mjs: TRUST_PROXY is now the NUMBER of trusted proxies (1 = last entry, 2 = second from the end), entries that are no IP address fall back to the connection's own address, `TRUST_PROXY=yes/true/1.5/100` stops the program with a message instead of silently doing nothing. Platforms that overwrite the header (Caddy: ignores the player's value by default) are unchanged: one entry is both first and last.
- Search: `git grep -n -i "x-forwarded\|trustProxy\|TRUST_PROXY" -- checks` (server.mjs is the only reader; the UDP path uses the datagram's source address).
- Siblings: server.mjs connectionsPerIP | fixed (same variable) · relay_core.mjs sources / directory.mjs strikes keyed by that address | fixed through the one source · README table row and the Dockerfile comment | updated · the C++ relay (UDP only, no header) | not affected.
- Guard: test/hosting.test.mjs "playerAddress", "TRUST_PROXY=1", "TRUST_PROXY=2", "TRUST_PROXY: only whole numbers", plus the older relay.test.mjs proxy-mode test (single entry) still green.
- Lesson: a header that several parties can write must be read from the end that YOUR proxy wrote, and the identity it yields must be validated before it becomes a key.

## 2026-11-25 · allow-list-compared-as-typed · node (checks/relay_ws)
- Seed: ALLOWED_ORIGINS entries were compared to the request's Origin as plain strings. `https://TrickerNoxics14.github.io` (capitals, as copied from a profile name), a trailing slash, or the page path (`.../Sonic-3-Airnet/`, the address people copy from GitHub Pages) never matched what a browser sends (`https://trickernoxics14.github.io`): every browser got a 403 and the game only said the relay could not be reached. A value without scheme (`name.github.io`) behaved the same, and dropping unusable entries would have turned the list EMPTY, which means every page allowed (fail open).
- Broken assumption: the operator types the setting in exactly the form the protocol sends.
- Evidence: test/hosting.test.mjs "origins: the setting may be written the way people copy it" red before the fix (the allowed page got 403).
- Fix: `normalizeOrigin()` (URL parser: lower case, no path, no trailing slash) applied to the list and to the incoming Origin; an entry that is no http(s) origin throws at start (the program ends with "ALLOWED_ORIGINS entry ... is not a web page origin"), so a typo can neither lock everybody out silently nor open the relay. Fix round 1 (task 6): configured entries go through parseConfiguredOrigin, which accepts only scheme + host (+ port) and drops a trailing slash or page path; a wildcard (https://*.github.io), a user name, a query, a bad host or port also stop the program, because those parse as URLs but can never equal what a browser sends. An Origin header that is present but empty is refused (403) while a list is set.
- Search: `git grep -n -i "allowedOrigins\|ALLOWED_ORIGINS\|headers.origin" -- checks`.
- Siblings: server.mjs upgrade handler | fixed · /health keeps `Access-Control-Allow-Origin: *` (counters only, by design) | not a bug · no Origin header (native games, scripts) | allowed on purpose and documented: the list keeps other web pages out, it is not a login.
- Guard: test/hosting.test.mjs "origins" (look-alikes: suffix, other scheme, other port, sub domain, `null`), browser check test/browser_origin_check.mjs (real Chrome, exact GitHub Pages origin, with a control relay that has no list).
- Lesson: normalise a configured allow-list the way the other side serialises it, and make an unusable entry stop the program instead of shrinking the list.

## 2026-11-25 · short-input-clamped-instead-of-refused · node (checks/relay_ws, task 6 fix round 1)
- Seed: server.mjs playerAddress took `entries[Math.max(0, entries.length - N)]`: a header with fewer entries than TRUST_PROXY was clamped to its FIRST entry, which is the one the player writes. `'6.6.6.6, 1.2.3.4'` with N=3 gave 6.6.6.6; one entry with N=2 gave that entry. The earlier test even pinned it ("fewer entries than proxies: the first one") and the README sentence "whatever stands before it is never used" was false for it.
- Broken assumption: an input that does not fit the expected shape can be forced into range (clamped) and still mean something; here the clamp turned "the chain is not what you promised" into an identity chosen by the sender.
- Evidence: tests red before the fix: `playerAddress('10.0.0.1','1.2.3.4',2)` returned `1.2.3.4` (wanted the connection's own address); a real process with TRUST_PROXY=3 let three connections with three faked first entries in (`[101,101,101]`, wanted `[101,101,429]`).
- Fix: fewer entries than N -> the address of the connection itself (the platform's edge: players behind it are pooled, /health shows it as websocketAddresses, nobody can invent an address).
- **What this does NOT fix (found while testing it, stated in README and HOSTING.md):** a number HIGHER than the real number of proxies stays spoofable whatever is done with short headers, because the sender chooses how many entries to put in front: with N=P+k the player writes k extra entries and the counted one is its own. Only an operator-side check can tell: proxy_check.mjs now writes TEN made-up entries per connection (a header of one or two claims would be "too short" at N=P+2 and give a false OK after this fix; shown red before the change).
- Search: `git grep -n "Math.max(0\|\.length - " -- checks/relay_ws/*.mjs` (the other hits are token-bucket time deltas, not indexes) and `git grep -n "entries\[" checks/relay_ws`.
- Siblings: server.mjs playerAddress (fixed, the only place that picks an entry) · relay_core.mjs / directory.mjs (keyed by that value, fixed through it) · proxy_check.mjs (needed the ten entries, fixed).
- Guard: hosting.test.mjs "playerAddress" (N=2 with one entry, N=3 with two, exact count, no header), "TRUST_PROXY=N: a header with fewer entries" (real process, 429 on the third), and the chain matrix below.
- Lesson: never clamp an index that comes from the sender's data; refuse or fall back to something the sender cannot choose, and say in the docs which wrong setting is still unsafe.

## 2026-11-25 · remedy-printed-for-the-wrong-direction · node (checks/relay_ws, task 6 fix round 1)
- Seed: proxy_check.mjs, HOSTING.md and the PROBLEM message said "raise TRUST_PROXY by one". PROBLEM means the counted entry was written by the player, i.e. TRUST_PROXY is too HIGH; raising it keeps (or makes) the relay spoofable while the operator believes they converge.
- Broken assumption: "PROBLEM = the relay trusts too little". The diagnostic was reasoned from one picture (no proxy in front and the header trusted) and the remedy was never run against the other settings.
- Evidence: new matrix test runs proxy_check against real chains of small proxies (one that appends, one that adds nothing, one that overwrites, two and three appending, an overwriting one behind an appending one) at TRUST_PROXY 0..3. Exit codes were right for the old single-claim version, the messages were not (red on "too HIGH" / "Lower TRUST_PROXY by one"); after the fail-closed fix the old single-claim check was wrong too (false OK at N=P+2), also red first.
- Fix: messages and calibration procedure (start at 1; PROBLEM -> lower, down to 0; OK but pooled -> try one more and check again); the check writes ten claims.
- Search: `git grep -n -i "raise" -- checks/relay_ws/*.md checks/relay_ws/proxy_check.mjs checks/CLAUDE_HANDOFF.md` (remaining hits are about raising a limit, or about a number that is too LOW, which is correct).
- Siblings: README row, HOSTING.md sections A and B, handoff addendum | fixed or checked.
- Guard: hosting.test.mjs "proxy_check.mjs against real chains of proxies": exit codes for every N in every chain, PROBLEM text says too HIGH, Lower, run again, never raise; and a walk from N=3 down following the advice that ends at the right number.
- Lesson: when a tool prints a remedy, test that following it converges, from every wrong starting value, against a simulation of the real thing.

## 2026-11-25 · dead-button-on-unsupported-platform · cpp
- Seed: sonic3air/menu/context/ApplicationContextMenu.cpp - the right-click menu offers Open saved data folder / Open mods folder on every platform, but PlatformFunctions::openDirectoryExternal only does something on Windows, Mac and Linux; in the browser build (and on Android, iOS) clicking did nothing, so a player could not find the place to put a mod (friend report, screenshot of a screen recording)
- Broken assumption: a platform function that a menu calls exists on every platform that shows the menu; the platform-specific function silently does nothing elsewhere instead of failing
- Search: `rg -n '\bopenDirectoryExternal\(|\bopenFileExternal\(' sonic3air_online_stable_source/Oxygen; powershell -File checks/lint_open_folder_guard.ps1`
- Siblings: ImGuiFileBrowser.cpp:595 not a bug (already inside #if defined(OPEN_EXTERNAL_TEXT), only the platforms with a file manager) · ModsStartPage.cpp:64 not a bug (the entry is only added on Windows, Mac, Linux) · Application.cpp:353 openFileExternal(config.json) not a bug (developer feature behind Shift+F1, no button) · ApplicationContextMenu.cpp OPEN_LOGFILE case not a bug (the item is inside #if 0, unreachable) · ApplicationContextMenu.cpp OPEN_SAVED_DATA_DIRECTORY and OPEN_MODS_DIRECTORY fixed (decide with chooseDirectoryOpenAction: file manager, else the game's own file browser, else no menu)
- Guard: lint_open_folder_guard.ps1 (B7, five rules, with -SelfTest); core tests 'open folder: ...' (decision table); web_net session M (right-click, click the entry, the file browser opens in the right folder; red on the old build)

## 2026-11-25 · leak-guard-looks-in-one-form-and-says-nothing · powershell (checks/build_web.ps1, web build for a public page)
- Seed: the guard at the end of checks/build_web.ps1 looked for three strings (the workspace path with backslashes and with slashes, `$env:USERNAME`) in every output file read as Latin-1 text, plus a 4 MiB file; on success it printed nothing, and on an empty or missing output folder it passed.
- Broken assumption: "a leak sits in the file in the form the author typed the pattern". A binary (.wasm, .data) holds the same name as UTF-16 or UTF-32 (wchar_t), a build tool can write somebody else's `C:\Users\...` path, the computer name, an e-mail address or a token, and silence on success cannot be told from "never ran". The repository already knew the wide form: scrub_exe_paths.ps1 scrubs UTF-16 copies of the build path out of Sonic3AIR.exe ("12 UTF-16 occurrence(s)").
- Evidence (scratch script, planted into the real sonic3air_web.wasm, old guard logic copied from the old build_web.ps1): the old guard passed 5 of 7 plants (user name as UTF-16, user name as UTF-32, computer name, a stranger's `C:\Users\x` path, an e-mail address) and caught the two path forms only because the user name sits inside the path; the new guard caught 7 of 7. First run of the new guard on the real output: 5 e-mail-shaped strings in sonic3air.data, which are the original authors' addresses in the licence headers of the upscaler shaders (public, in the repository): an exact allow-list of the four addresses, anything else is a finding.
- Fix: checks/web_leak_guard.ps1 reads EVERY file in full and looks for user name and computer name, the builder's folders (workspace, profile, AppData, Temp, 8.3 short names, the emsdk; backslash, slash, doubled backslash, %20), `<drive>:\Users\`, e-mail addresses (derived from git config, and any address-shaped text), tokens and private keys, ROM size or Mega Drive header, and names of save data / storage / ROM / settings / .git; each needle also as UTF-16 and UTF-32; values come from the environment at run time (none in a committed file); an empty or missing folder fails. build_web.ps1 calls it, deletes the output when it fails and prints one `guard passed: ...` line; publish_pages.ps1 runs it a second time on the exported commit.
- Search: `git grep -n -i "USERNAME\|Length -eq 4194304\|needles" -- checks` (the hits outside web_leak_guard.ps1 are listed under Siblings).
- Siblings: checks/build_android.ps1:149 (same weakness: ASCII needles over the APK) | not changed, Android work is stopped and the build was not run; it should call web_leak_guard.ps1 when work resumes · checks/make_package.ps1:92 (regex for `C:\Users\` in the exe, ASCII only, warns instead of failing) | not changed: the exe also goes through scrub_exe_paths.ps1 (ASCII and UTF-16, right for a Windows exe) · checks/scrub_exe_paths.ps1 | not a bug.
- Guard: web_leak_guard.ps1 -SelfTest (36 leaking fixtures with made-up names, each caught by the rule it belongs to, a clean tree passes, an empty or missing folder fails, the real user name and workspace path are caught; mutation-checked: switching off the variants, the e-mail search, the token search, the ROM rule or the name rule turns it red) = run_checks B8; publish_pages.ps1 -SelfTest = B9.
- Lesson: a guard must say what it looked at and in which forms (text and wide strings), must fail when it had nothing to look at, and must be proved against a planted leak of every kind it claims to stop, in the form the toolchain really writes.

## 2026-11-25 · leak-guard-reads-compressed-parts-as-noise · powershell (checks/web_leak_guard.ps1, web build for a public page)
- Seed: the leak guard reads every file of web_build in full, but sonic3air.data carries data/scripts.bin, the compiled scripts, as a zlib stream behind an "LMD|" header (ModuleSerializer.cpp, deflate level 5); the stream holds the file name and local path of every script, so a name in a script path would sit in the published page invisible to a search of the raw bytes (found in the final self-review; today's content, inflated: 2,817,849 bytes, only bare names like main.lemon).
- Broken assumption: "reading every byte of a file is reading everything the file says". Compressed and encoded parts say things the raw bytes do not show.
- Search: a census of compressed containers in web_build and in the unpacked package (PNG signatures and their chunk types, gzip 1F 8B 08, zip PK 03 04, LMD|, OggS) with a scratch node script.
- Siblings: PNG metadata in gamedata.bin (one picture at package offset 743825 has a zTXt "Raw profile type exif" chunk = zlib + hex EXIF, an iCCP colour profile = zlib with UTF-16 big endian names, an iTXt XMP chunk, plain) | fixed: zTXt, compressed iTXt and iCCP are inflated, a "Raw profile" hex text (tEXt/zTXt/iTXt) is decoded, every value is also looked for as UTF-16 big endian; today they hold "GIMP 2.10.36", a date and "GIMP built-in sRGB" · PNG IDAT chunks | not a bug: pixels, no text · OggS pages in audiodata.bin (528) | not a bug: Vorbis comments are plain text the raw search reads · gzip and zip | none in the output · checks/build_android.ps1 | same weak guard as before, Android work stopped, not changed.
- Fix: web_leak_guard.ps1 Get-CompressedParts finds every "LMD|" module (header checked: version byte, zero high byte, zlib header) and every PNG (signature, chunk walk), inflates them with Expand-Zlib (at most 64 MB) and searches the content for R1-R5 like a file; a part that cannot be inflated (broken stream, unknown method, over the cap) is rule R9 and fails the build. The `guard passed:` line says how many parts it decoded.
- Guard: web_leak_guard.ps1 -SelfTest: 7 new fixtures (user name inside compressed compiled scripts in the data package, in a zTXt chunk, in compressed XMP inside the data package, as UTF-16 big endian in an iCCP profile, in hex EXIF; a broken module and a broken zTXt for R9), each first checked to be unreadable as it is, and a clean tree whose compiled scripts and two picture chunks must be decoded (3 parts); RED with the decoding loop removed, GREEN with it = run_checks B8.
- Lesson: "read every byte" is not "read every word": a guard that claims a whole file must also open the containers the build writes into it (compressed streams, encoded metadata), and must fail when one cannot be opened.

## 2026-11-25 · storage-sync-not-serialised · cpp
- Seed: sonic3air_online_stable_source/librmx/source/rmxbase/file/FileIO.cpp:372 — every saveFile started its own FS.syncfs without waiting; saving the settings (several files) ran two at once (web_net P3b once its host opened a private lobby)
- Broken assumption: one file write = one storage sync, and syncs never overlap
- Search: `git grep -nE 'syncfs' -- sonic3air_online_stable_source ':!*.min.js'`
- Siblings: Oxygen/sonic3air/build/_emscripten/dist/sonic3air_web.html:318 not a bug (ROM import, before the game runs (nothing else syncs then)) · Oxygen/sonic3air/build/_emscripten/dist/sonic3air_web.html:531 not a bug (populate at start, before the game runs) · Oxygen/sonic3air/build/_emscripten/dist/sonic3air_web.html:364 needs ok (file import while the game runs can overlap a game save (harmless warning); would share Module.__rmxSyncState)
- Guard: web_net P8c (no 'FS.syncfs operations in flight' on the host console after the settings are saved; RED before) and P3b

## 2026-11-25 · escapes-lost-through-shell-heredoc · js
- Seed: checks/web_net/run_web_net_checks.mjs P7b/P8b — regexes written by a node script in a Bash heredoc lost their backslashes: /in use (p2p)/ is a group and never matches 'in use (p2p)'
- Broken assumption: text in a quoted heredoc reaches the program byte for byte (the Bash tool of this session turns a doubled backslash into one, so `\\(` in a JS string arrives as `(`; `sed 's/C:\\Users/...'` did not match either)
- Search: with the Grep tool (no shell), in every file written by a script this session: a regex parenthesis with no backslash before it, e.g. pattern `[^\\]\((p2p|this lobby is|the lobby is)` in checks/web_net/run_web_net_checks.mjs (0 hits after the fix); and read back any generated line that should hold a backslash
- Siblings: checks/web_net/run_web_net_checks.mjs:713,714,750,751 fixed (the four generated regexes with parentheses) · C++/HTML/relay edits of 05bf97c not a bug (no backslash in the added lines; the apostrophes came through) · scratch scrub_index.sh sed fixed at the time (bracket form [\] used, replacement verified on the blob)
- Guard: write code that contains backslashes with the Edit/Write tools, never through a shell heredoc; a RED run must fail for the stated reason (P7b's first RED failed on the regex, not on the old behaviour)

## 2026-11-26 · typed-key-is-also-a-button · cpp
- Seed: sonic3air/menu/LobbyMenu.cpp update(), TEXT screen — typing S (the B button of the default keyboard layout) or Backspace (the Back button) moved the cursor out of the name field and A then pressed the button below (user report: names and codes could not be typed)
- Broken assumption: while a text field has focus, controller buttons only come from a controller; and a typed character arrives in the same frame as its key-down (in a browser it can come a frame later)
- Search: `git grep -nE 'InputFieldMenuEntry|keys\.(A|B|X|Back)\.justPressed' -- 'sonic3air_online_stable_source/Oxygen/sonic3air/source/*.cpp'`
- Siblings: LobbyMenu.cpp TEXT screen (name, lobby name, chat, relay and lobby server address) fixed (key-down of a printable key, Backspace or Delete marks the frame as typing; Back is ignored then, a controller's B still leaves the field) · LobbyMenu.cpp JOIN screen letters fixed (the guard used only the typed character; now the key-down marks the frame too) · LobbyMenu.cpp JOIN screen Backspace fixed (deletes digits and no longer leaves the screen when none is left (Escape and B still leave)) · mods/ModsMenu.cpp filter field not a bug (compiled out (#if 0), and its update already takes only Up/Down while a field is selected) · ImGui fields (F9 window) not a bug (InputManager does not turn keys into buttons while ImGui captures the keyboard)
- Guard: web_net session K (K1 name with S and A, K2 Backspace in the name, K3 Backspace on the code screen): RED before (0/3, and K3 alone with only its fix reverted), GREEN after

## 2026-11-27 · text-cut-by-letter-count · cpp
- Seed: sonic3air/menu/LobbyMenu.cpp (lobby list) - shorten(entry.mName, 19): a lobby name of 20 W ran over the HOST and PLAYERS columns
- Broken assumption: a limit in letters keeps a text inside its column (letters have different widths: W is about twice as wide as i)
- Search: `grep -n 'shorten(' sonic3air_online_stable_source/Oxygen/sonic3air/source/sonic3air/menu/LobbyMenu.cpp  (every shorten() whose result is drawn)`
- Siblings: LobbyMenu.cpp list host column fixed (fitText 60 px) · LobbyMenu.cpp room player name, chat line, header title, value rows fixed (fitText (new code)) · LobbyMenu.cpp server status line (shorten 70) fixed (close to the edge with a 30 letter server name, now fitText 380 px) · LobbyMenu.cpp Joining "name" (shorten 20) fixed (close to the edge, now fitText 150 px) · LobbyMenu.cpp Playing as, warnings with a 12 letter name, character notice not a bug (the name is capped at 12 letters and the line fits with 12 W) · scripts/general/netplay_labels.lemon in-game name labels not a bug (not cut; 12 W in oxyfont_tiny fit the label space)
- Guard: fitText(font, text, maxWidth) in LobbyMenu.cpp cuts by pixel width; checks/web_net/lobby_screens_tour.mjs draws every screen with 12/20 W names for a look by eye (no automated pixel test)

## 2026-11-27 · parallel-build-out-of-memory · powershell
- Seed: checks/build_online_stable.ps1 - msbuild /m: C1004 unexpected end-of-file and C1060 out of heap space in untouched headers, then LNK2011 from a broken pch.obj
- Broken assumption: a failed parallel build only needs the same build again; the script only retried C1001
- Search: `grep -n 'C1001\|C1004\|C1060\|/m' checks/build_*.ps1`
- Siblings: checks/build_online_stable.ps1 fixed (C1004/C1060 now rebuild from scratch with /m:1) · checks/build_web.ps1 not a bug (already re-runs ninja after a crashed clang/wasm-opt) · checks/build_android.ps1 not a bug (Android work is stopped)
- Guard: the retry branch in build_online_stable.ps1 (seen working: the /m:1 rebuild passed after three parallel failures)

## 2026-11-27 · fixed-position-under-variable-rows · cpp
- Seed: sonic3air/menu/LobbyMenu.cpp HOME - hint at a fixed y 178: the Windows game's extra LAN GAME row put BACK on top of it (owner's screenshot)
- Broken assumption: every build shows the same number of entries (the browser has no LAN GAME; RETRY comes and goes), and a picture of the browser build stands for both
- Search: `grep -nE 'hint\(1[0-9]{2}|statusLine\(1[0-9]{2}|Recti\(anchorX, 1[0-9]{2}' sonic3air_online_stable_source/Oxygen/sonic3air/source/sonic3air/menu/LobbyMenu.cpp`
- Siblings: LobbyMenu.cpp HOME hint + Playing as fixed (follow the entries) · LobbyMenu.cpp CREATE hint fixed (same entries in both builds, made to follow anyway) · LobbyMenu.cpp LAN hint fixed (Windows only, fitted; made to follow) · LobbyMenu.cpp SETTINGS status + hint fixed (Windows has LOBBY SERVER too, fitted with 10 px; made to follow)
- Guard: Lobby: layout log line; checks K5 (browser) and P7c (Windows game, run_lobby_checks.ps1 -Only P7): text starts below the entries and ends above 213

## 2026-11-27 · download-url-the-host-never-serves · cpp
- Seed: RemasteredMusicDownload.cpp (web) and sonic3air_web.html downloadRemastered(): fetch('audioremaster.bin') next to the page; the page never published it (GitHub Pages: 404), sonic3air.org sends no CORS header
- Broken assumption: the web build is served from a host that has audioremaster.bin next to the page (the upstream port's host did)
- Search: `grep -rn "audioremaster" sonic3air_online_stable_source/Oxygen/sonic3air/source sonic3air_online_stable_source/Oxygen/sonic3air/build/_emscripten/dist`
- Siblings: RemasteredMusicDownload.cpp web startDownload fixed (the page's downloader (parts, straight into storage)) · sonic3air_web.html downloadRemastered + Extra Downloads UI fixed (removed (hidden, its buttons called functions that did not exist)) · RemasteredMusicDownload.cpp Windows URL sonic3air.org not a bug (native download, no CORS)
- Guard: web_net session S (S1-S5): the page downloads the published parts, the game loads them, the Options path works while the game runs

## 2026-11-27 · leak-guard-address-shapes-in-audio-noise · powershell
- Seed: checks/web_leak_guard.ps1 R4 on audioremaster.part1-3: 126 MB of compressed audio contain address-shaped bytes (x@c.Rt) by chance
- Broken assumption: address-shaped bytes in a published file come from this machine
- Search: `powershell -File checks\web_leak_guard.ps1 -Dir web_build`
- Siblings: web_leak_guard.ps1 Get-KnownPublicParts fixed (only parts that together are byte for byte the official file (SHA-256 pinned in get_remastered_music.ps1) skip the generic address search; the builder's own address and R1-R9 still apply) · release zip scan of the upscaler shaders' licence addresses not a bug (real third-party addresses, already known)
- Guard: self test: a fake part with the wrong hash is still caught by R4 and R1 (45 fixtures)

## 2026-12-02 · assumed-one-extra-slot-framework · cpp
- Seed: LobbyMenu extra characters: only the ESU interface (ExtraChar.startup_charN, global.xtrachar) is detected; the test with the Modern Trio (needs ESU) and the framework found on GameBanana (Extra Character Slots v6.2 = Slot1Char(), Extra Character Framework = ExChar_num) gave a script compile error dialog and no characters
- Broken assumption: one framework defines how extra characters are declared; the mod pages and a downloaded framework file are enough to run a real mod
- Search: `grep -rn 'ExtraChar.startup_char' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network/netplay`
- Siblings: NetplayManager::getAvailableCharacters detection not a bug (by design: only ESU-style characters are supported; ECS (Slot1Char) and ECF (ExChar_num) are different interfaces) · checks/harness/ExtraSlotTestMod not a bug (the repo's own ESU-style test mod (slots 201 and 202) is the real test; the third-party mods are not runnable here)
- Guard: web_net session X (two Windows games, the test mod: names after the mod, pick accepted, game starts in sync)

## 2026-12-02 · msvc-only-api · cpp
- Seed: LobbyMenu.cpp refreshExtraCharacters: _strnicmp does not exist in the emscripten build (recurrence of the logged class)
- Broken assumption: a function that the Windows compiler offers exists everywhere
- Search: `grep -rn '_strnicmp\|_stricmp\|_wcsicmp' sonic3air_online_stable_source/Oxygen/sonic3air/source`
- Siblings: LobbyMenu.cpp fixed (portable tolower loop)
- Guard: the web build compiles the same menu code (build_web.ps1 is part of every release gate)

## 2026-12-15 · transport-loss-misclassified · cpp
- Seed: ConnectionManager.cpp - missing transport state was treated as a manual departure, losing the lobby pick
- Broken assumption: An invalid connection has the same meaning as a peer explicitly leaving
- Search: `rg -n "MANUAL_REMOTE|REMOTE_STATE_LOST|DisconnectReason::STALE" sonic3air_online_stable_source/Oxygen/oxygenengine/source`
- Siblings: NetplayHost.cpp fixed (retains the slot and pick for transport loss)
- Guard: K1f lobby and in-game reconnect

## 2026-12-15 · process-env-empty-is-present · powershell
- Seed: checks/run_checks.ps1 - an empty inherited test variable triggered a second client disconnect
- Broken assumption: SetEnvironmentVariable with null always removes a key
- Search: `rg -n SetEnvironmentVariable checks -g "*.ps1"`
- Siblings: none found
- Guard: Start-CheckProcess restores prior keys and explicitly removes newly introduced keys

## 2026-12-15 · missing-web-build-version · cpp
- Seed: SelfUpdater.cpp - the web snapshot omitted the installed build number
- Broken assumption: The shared version row always receives a short version string from a native updater
- Search: `rg -n "mCurrentVersion|Your Game Version|Updates are not available" sonic3air_online_stable_source/Oxygen/sonic3air/source`
- Siblings: OptionsMenuEntries.cpp fixed (center one wrapped version label so it cannot collide with the value)
- Guard: Chromium before/after captures of Options > System > Update

## 2026-12-15 · matching-state-does-not-prove-input-ownership · lemon/powershell
- Seed: checks/run_checks.ps1 Stage N11 — four peers reported matching sampled actor fields, but the assertion did not connect each remote input to its intended actor
- Broken assumption: equal logs after distinct inputs prove that each player controls a separate actor
- Search: `rg -n "network party|sync actor|partyActorUpdate|Input.getController" checks/run_checks.ps1 checks/harness/NetPartyHarness/scripts/main.lemon DropInCoop/scripts/party.lemon`
- Siblings: Stage N5 not a bug (proves input-slot values arrive, but not which actor responds) · Blue Sphere Stage J not a bug (its runners are a separate special-stage model, not the standard character actor path) · no other direct standard-game actor-causality check found
- Guard: Stage N12 checks distinct actor addresses and the intended right, left and jump response on all four peers (added; runtime pending); N11 still checks sampled peer-state equality

## 2026-12-15 · multiline-regex-anchor-misses-log-lines · powershell
- Seed: checks/run_checks.ps1 Stage M2 — the friend joined successfully and wrote later `state=5` lines, but the matcher applied `^` to the whole multiline string and only examined its first line
- Broken assumption: PowerShell's default regex `^` anchor matches every line in a multiline string
- Search: `rg -n "(-match|IsMatch|Matches)\s*.*\\\^|Regex\s*\(.*\\\^" checks -g '*.ps1'`
- Siblings: run_checks.ps1 M2 fixed (`(?m)` added to the four patterns over complete log strings) · run_checks.ps1 N/Y filters not a bug (they split the logs into individual lines before matching)
- Guard: `checks/run_checks.ps1 -RuntimeOnly -EngineRoot .\sonic3air_online_stable_source -Only M` failed M2 before the multiline fix and passed 2/2 after it

## 2026-12-16 · held-slot-treated-as-empty · cpp
- Seed: NetplayHost::getCharacterOfSlot - a friend who was reconnecting when the host pressed START was locked in as the slot's default character
- Broken assumption: a player slot without an active connection has nobody in it (the reservation table that holds the slot was not asked)
- Search: `grep -n 'connection->isActive() && connection->mPlayerIndex == slot' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network/netplay/NetplayHost.cpp`
- Siblings: NetplayHost.cpp getPlayerName / getPlayerPing / getLobbySlots not a bug (display only: a held slot shows as open, nothing the player chose is lost) · NetplayHost.cpp getPlayerMask not a bug (an absent player must not be simulated)
- Guard: runtime checks R11/R12 and a core test for SlotReservations::getCharacterOfSlot
- Lesson: When a slot can be held for someone, every reader that locks in a choice must ask the holding table too.

## 2026-12-16 · assumed-state-never-asserted · js
- Seed: checks/web_net/run_web_net_checks.mjs startNormalGame - browser-hosted sync checks ran on Data Select, never in a level: one Return tap 3.5 s after the screen opened was ignored while it faded in
- Broken assumption: a key press followed by a fixed wait means the game has started
- Search: `grep -rn "key('Return')" checks/web_net/*.mjs`
- Siblings: checks/web_net/run_web_net_checks.mjs N2 and W2 sessions fixed (use startFromDataSelect) · checks/web_net/run_netplay_chaos.mjs fixed (random keys had been driving menus and leaving the lobby) · run_checks.ps1 and run_lobby_checks.ps1 native stages not a bug (they start a level through test switches)
- Guard: online_log records mode= and zone=; harness.startFromDataSelect throws unless a level runs
- Lesson: Assert the screen the measurement needs; a passing sync check on a menu proves nothing about the game.

## 2026-12-16 · build-variants-ship-different-content · powershell
- Seed: checks/build_web.ps1 - the web build packed no bundled_mods while the Windows package installs and enables DropInCoop, so browser and Windows refused each other (MOD_MISMATCH) and browser games had no co-op
- Broken assumption: the two builds of one release run the same game content; the Windows side of the cross-play checks runs like a player's download
- Search: `grep -n 'bundled_mods' checks/build_web.ps1 checks/make_package.ps1 checks/web_net/run_web_net_checks.mjs`
- Siblings: NetplayManager.cpp browser failure text 'Browsers cannot use mods' fixed (same assumption) · checks/web_net/run_web_net_checks.mjs withNativeGame started with no mods fixed (now set up like the release) · other packaged content (data packages, scripts, config) not a bug (not part of the compatibility identity)
- Guard: web_net N0/N1c: the Windows side is set up as released and the browser must load its game
- Lesson: A cross-play test is only worth something if each side is installed the way a player gets it.

## 2026-12-16 · native-argument-quoting · powershell
- Seed: checks/release.ps1 - release notes containing quotation marks were split into several arguments, so gh release create failed after the tag had been pushed
- Broken assumption: Windows PowerShell hands a string to a native program as one argument
- Search: `grep -n -- '--notes \|--body \|-m $' checks/*.ps1`
- Siblings: checks/publish_pages.ps1 commit message not a bug (already passed as a file (-F))
- Guard: free text goes to native tools as a file (--notes-file)

## 2026-12-16 · slot-assumed-player-one · lemon
- Seed: DropInCoop/scripts/teamwork.lemon CheckDiedStateEnd — death of a mod-run player 2 body took a life from player 1
- Broken assumption: the game treats any non-Tails (or main-character-Tails) body at 0xffffb04a as if it were player 1
- Search: `grep -rn 'isMainCharacter(CHARACTER_TAILS)\|char.character == CHARACTER_TAILS' sonic3air_online_stable_source/Oxygen/sonic3air/scripts/maingame`
- Siblings: converted Sonic/Knuckles/extra player 2 (K3d) fixed · second Tails next to a Tails host (K6d) fixed · players 3 and 4 not a bug (CheckDiedStateEnd already returns for them)
- Guard: run_checks K3d, K5d, K6d

## 2026-12-16 · index-from-assumed-start · cpp
- Seed: oxygen/simulation/GameRecorder.cpp:addFrameInternal — a friend joining a running netplay game crashed when the next frame stored a full snapshot
- Broken assumption: recorded frames start at 0 and stay contiguous; loading a netplay state at frame N breaks that
- Search: `grep -rn 'mRangeStart\|recordKeyFrame(0' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/simulation`
- Siblings: Simulation.cpp initial keyframe recorded as frame 0 fixed · GameRecorder getFrameInternal / discardFramesAfter not a bug (range-checked)
- Guard: run_checks R12 with S3AIR_NETPLAY_TEST_JOIN_ON_KEYFRAME

## 2026-12-17 · player1-death-assumed-level-end · lemon
- Seed: sonic3air scripts/general/update_general.lemon:95 - level object slots only drawn while player 1 is dead
- Broken assumption: player 1 being dead means the level is about to restart, so everything may stand still (false with lives of their own online)
- Search: `rg -n "0xffffb000 \+ 0x05\] (<|>=) base_state.DIED|base_state.DIED" sonic3air_online_stable_source/Oxygen/sonic3air/scripts DropInCoop/scripts`
- Siblings: update_general.lemon:95 object loop fixed (lives.lemon override of updateGameObjectLoopRenderOnly) · maingame.lemon:1661 oscillating numbers fixed (wrapped) · maingame.lemon:2212 special scrolling fixed (wrapped) · level_water.lemon:24 water fixed (override) · level display events (aiz/hcz/mgz/fbz/soz) fixed (UpdateLevelDisplay wrapped) · capsule fn0868f8/fn086984, lbz2 fn072b46 fixed (wrapped) · signpost, ssz (IN_AIR flag of a watching player 1) fixed (flag copied from the teammate) · friendview.lemon friendViewPossible/Paused, shared camera fixed (levelGoesOn) · party.lemon stranded check against player 1 fixed (measured against the followed teammate (found by independent review)) · time over, pause-menu restart, cutscenes that walk player 1 to a spot needs ok (not covered yet)
- Guard: K5/K6-p1view, K7-p1dead (pulled 0), K7-p1out in checks/run_checks.ps1

## 2026-12-17 · state-survives-counter-reset · cpp
- Seed: NetplayHost.cpp onFrameUpdate: the packet sent 30 input frames (kept from the game before) with frame number 1; NetplayClient refused it as INVALID (more frames than frame numbers) until frame 29, while the host stopped at frame 23 waiting for the friend: a deadlock until the host's 8 s give-up, then a repair (web_net B2, T6)
- Broken assumption: the input history always belongs to the current timeline and never holds more frames than the frame number
- Search: `grep -rn 'mInputHistory\|mLastSeenFrameNumber\|frameNumber < mLastSeen' sonic3air_online_stable_source/Oxygen/oxygenengine/source/oxygen/network/netplay`
- Siblings: NetplayHost.cpp:689 fixed (history cleared when the frame counter goes back) · NetplaySyncLogic.h framesToSend fixed (packet never holds more frames than frameNumber+1) · NetplayHost.cpp mInputChecksum / mRegularChecksumFrameNumber not a bug (only shown in the developer window, not used for sync) · NetplayClient.cpp:857 INVALID packets are dropped silently suspected (a log line when a packet is refused would have shown this at once; not added)
- Guard: core test 'sync frames: right after a new game starts over'; web_net B2 and T6b/c

## 2026-12-17 · idle-frame-state-query · cpp
- Seed: ImGuiIntegration.cpp endFrame: ImGui_ImplOpenGL3_RenderDrawData saved the whole GL state (15 glGet calls) every frame even with nothing to draw; in the browser each call waits for the graphics process: 53 of 69 s of the friend's page were spent in getParameter
- Broken assumption: calling the render backend with an empty draw list is free
- Search: `grep -rn 'glGetInteger\|glGetFloat\|glIsEnabled\|glGetError' sonic3air_online_stable_source/Oxygen sonic3air_online_stable_source/librmx/source --include=*.cpp`
- Siblings: ImGuiIntegration.cpp endFrame fixed (render only when CmdListsCount > 0) · OpenGLRenderer.cpp:299,319,541 glGetIntegerv framebuffer/viewport not a bug (not called in the profile (no such pname among the counted calls))
- Guard: web_net session PROF prints the getParameter counts by pname and the busiest functions
