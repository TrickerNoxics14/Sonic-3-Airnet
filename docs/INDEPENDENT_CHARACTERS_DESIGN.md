# Independent characters in online play

Agreed with the owner on 2026-12-16. This replaces the "engine actor registry" sketch in ACTOR_CONTEXT_MIGRATION.md as the route to build; that file stays as
background.

## Intent

Each player plays their own game next to the others instead of tagging along: own character, own screen, own rings, score, lives, death and respawn.

## Goals

- 2 to 4 online players, each a full character of their own. Every player, player 1 included, can pick Sonic, Tails, Knuckles or an installed extra
  character; several players may pick the same one.
- Every player has their own screen (owner's decision), with 3 and 4 players too.
- Windows and browser players together; all computers simulate the same game.

## Death and lives (proposed to the owner, not objected to)

- A dead player comes back at the team checkpoint, or else beside a teammate on safe ground. Nobody else is interrupted or frozen.
- Everyone has their own lives. The level restarts only when everyone is out at once. A player with no lives left watches until the next act.

## Not now

Split screen, local co-op, competition and special stages, full boss/act completion audits for every zone (those come with stage 3).

## Approaches considered

1. Engine-owned actor registry, level objects rewritten to ask it. Cleanest, but it means rewriting how some 160 level-object scripts find players, and
   nothing is playable until most of it is done.
2. Everybody an extra "actor" copy (as players 3 and 4 are now). Uniform, but the level objects only know the game's two character slots, so even player 2
   would lose springs, switches and gimmicks that work today.
3. **Chosen:** players 1 and 2 stay in the game's two character slots, which every level object already serves; each slot can run any character. Players 3
   and 4 are actor copies, and level objects get support for them zone by zone. Every stage is playable.

## What the code allows today (checked)

- The second slot can already run Sonic, Knuckles or an extra character (converted from the game's Tails); it has its own rings and score, no lives of its own.
- The game spawns a second character only next to Sonic or Knuckles. With Tails as player 1, the mod spawns it (stage 1a, done 2026-12-16).
- There is one tails object (0xffffcc0a) and one set of Tails sprite memory. A second Tails needs its own tails and direct sprite drawing, as the extra
  characters are drawn.
- Level objects name the two slots directly (about 160 object scripts). Players 3 and 4 currently stand on platforms and fight; other gimmicks ignore them
  until supported.
- With two players the friend has its own camera (friendview.lemon). Objects and rings load around a second camera (objects2, rings2). Players 3 and 4 need
  the same for their own cameras; the object table has a limited number of slots, which four spread-out players can exhaust (to be measured).

## Stages (each tested, released only when the owner says)

1. **Two real players.** a) Player 1 can pick Tails; player 2 is Sonic, Knuckles or an extra character next to them. b) Tails can be any player, two Tails at once
   included (own tails, own sprites). Both done 2026-12-16.
2. **Death and lives** as above, for players 1 and 2.
3. **Players 3 and 4** with the same rules, then level gimmicks zone by zone. Same rules done; gimmicks: springs and spikes done, the rest open.
4. **Own screens** for players 3 and 4.

Proof for every stage: automated checks that run real games (two or more computers' worth on this PC), comparing every player's position and state between them,
plus screenshots where the screen matters. No manual testing is asked of the owner.
