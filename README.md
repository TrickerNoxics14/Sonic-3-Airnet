# Sonic 3 AirNet

**Online co-op for Sonic 3 A.I.R.** Up to four players in one game of Sonic 3 & Knuckles: on Windows, in the web browser, or both together.

[**Play in your browser**](https://trickernoxics14.github.io/Sonic-3-Airnet/) &nbsp;·&nbsp; [**Download for Windows**](https://github.com/TrickerNoxics14/Sonic-3-Airnet/releases/latest)

---

## Features

- **Up to four players online.** Everybody picks Sonic, Tails or Knuckles in the lobby (the same one as somebody else, if you like) and has their own controller, rings, score and lives. A player who dies comes back without restarting the level for the others.
- **Own screens.** Every player has their own screen that follows their own character, wherever they run in the level. At bosses and in cutscenes everybody gathers and shares one camera. With three or four players the level holds 145 objects instead of 90 (each screen keeps a guaranteed share). A few act starts (Hydrocity 2, IceCap 1, Sky Sanctuary) use one shared camera until their special scrolling ends.
- **Bosses wait for everybody.** The first player at a boss arena starts a 30 second countdown on every screen; the others run on to the arena on their own screens. The fight starts when everybody is there or when the countdown ends, and whoever is still away is brought to the arena. A player who is dead or out of lives never holds it up.
- **Still to come.** Many level mechanisms (buttons, breakable walls, most zone-specific gadgets) react only to players 1 and 2; springs, spikes and platforms work for everybody.
- **Lobbies that just work.** Browse the public lobby list, use **Quick Join**, or share a 6-digit code with friends for a private lobby. No setup, no port forwarding.
- **Play anywhere.** The browser version runs on any modern desktop browser (WebAssembly). Windows and browser players share the same lobbies.
- **Stays in sync.** Lockstep netplay keeps every game identical, compares the game state continuously and repairs any difference on its own.
- **LAN and direct play.** Play on the same network without any server, or connect by long code through the matchmaking server.
- **Privacy built in.** Your ROM and save data never leave your computer or browser. Games in public lobbies always run through the relay, so other players never see your IP address.
- **Updates in-game.** The Windows version checks this repository for new releases (*Options → Check for updates*).

## Getting started

You need your own copy of the **Sonic 3 & Knuckles** ROM (`Sonic_Knuckles_wSonic3.bin`). It is not included and never uploaded anywhere.

### In the browser

1. Open **[trickernoxics14.github.io/Sonic-3-Airnet](https://trickernoxics14.github.io/Sonic-3-Airnet/)** and choose *Play now*.
2. Select your ROM file when asked. It is stored in that browser only. The first start also loads the remastered music (126 MB, once).
3. Choose **Online Lobby** in the main menu: create a lobby, use Quick Join, or enter a friend's code.

### On Windows

1. Download **Sonic3Airnet.zip** from the [latest release](https://github.com/TrickerNoxics14/Sonic-3-Airnet/releases/latest) and unzip it.
2. Put your ROM in `%APPDATA%\Sonic3AIR\` (press Win+R, type `%APPDATA%\Sonic3AIR`, press Enter).
3. Run `Sonic3AIR.exe` and choose **Online** in the main menu. The remastered music is included.

Everybody in one lobby needs a compatible game build and the same active mods, including matching mod files and settings. The version shown in Options is the AirNet release number; it does not show whether the active mods match. The browser version comes with the Drop-In Co-op mod switched on, so to play with browser players keep that mod on in the Windows game, with its normal settings (as after installing), and switch other mods off.

### A lobby shows `OTHER`

`OTHER` means the lobby's compatibility check does not match yours. It checks the gameplay build and active mods, their files, and their settings—not just the AirNet release number shown in Options. Two players can show the same release number and still be incompatible if one has a local co-op mod, extra-character framework, or different mod settings active. For browser play, keep the built-in Drop-In Co-op mod on with its normal settings and disable other mods on Windows; for Windows-to-Windows play, use the same mod versions and settings on both computers. Then refresh the lobby list and rejoin.

## How online play works

Players meet through a small **relay server** that keeps the public lobby list, hands out the 6-digit codes and forwards game data. The default relay is hosted for free and kept awake by a scheduled job; if it ever falls asleep, the first player waits up to a minute while it wakes up.

In a private lobby, two browsers may connect to each other directly (WebRTC) for lower latency. This shows each player's IP address to the other, so it is never used in public lobbies, and it can be switched off by opening the page with `?p2p=off`.

The relay is open source and can be self-hosted: see [`checks/relay_ws/HOSTING.md`](checks/relay_ws/HOSTING.md).

## System requirements

| | Minimum |
| --- | --- |
| Windows | Windows 10 or 11 (64-bit) |
| Browser | A current desktop browser with WebAssembly and WebGL. Tested with Chrome; Edge uses the same engine. Firefox and Safari are not tested yet |
| Network | Internet access for online lobbies; none needed for LAN play |

## Building from source

| What | How |
| --- | --- |
| Windows game | `checks\build_online_stable.ps1` (Visual Studio 2022) |
| Web version | `checks\build_web.ps1 -EmsdkDir <emsdk folder>`, see [`WEB_BUILD.md`](checks/package_files/WEB_BUILD.md) |
| Relay server | Node.js 18 or newer: `node checks/relay_ws/server.mjs`, see its [README](checks/relay_ws/README.md) |
| Tests | `checks\run_online_core_tests.ps1`, `node checks/web_net/run_web_net_checks.mjs` |

The repository contains the game and engine source (`sonic3air_online_stable_source`), the build and test scripts (`checks`) and the Drop-In Co-op mod (`DropInCoop`).

## Credits

Sonic 3 AirNet is built on **[Sonic 3 A.I.R.](https://sonic3air.org/)** (*Angel Island Revisited*) by Eukaryot and its contributors, a fan-made remaster of Sonic 3 & Knuckles, based on its stable release 26.03.28.0.

## License and disclaimer

The source code is published under the [GNU General Public License v3](sonic3air_online_stable_source/LICENSE).

Sonic 3 AirNet is a non-profit fan project. It is not affiliated with or endorsed by SEGA, Sonic Team or the Sonic 3 A.I.R. team. Sonic the Hedgehog and all related characters, names, art and music are trademarks and copyrights of SEGA. No game ROM is included or distributed; every player must supply their own legally obtained copy.
