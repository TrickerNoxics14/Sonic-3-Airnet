# Sonic 3 AirNet co-op remake

## Direction

This is an online-only redesign. Local split screen was removed on 2026-12-16; the online friend's own camera (two players) is kept in `DropInCoop/scripts/friendview.lemon`. The goal is a straightforward 2–4 person online co-op game where each connection controls one independently simulated character. Tails is a character choice, not the required body for another player.

The online game uses one shared camera and one stage simulation. A player slot must correspond to a human connection, a stable character choice, and a separate gameplay actor with its own position, movement state, collision, damage, rings, score, lives, death and respawn state. A follower that copies another actor or an entity whose controls are borrowed from another player slot does not satisfy this contract.

## Source findings

- The online layer already has four player slots. `NetplayHost` assigns peers to slots, collects input by slot, and sends a frame-major input history. Clients inject those inputs through `ControlsIn`.
- `InputManager::NUM_PLAYERS` and `ControlsIn::NUM_GAMEPADS` are both four. Network transport and four-pad input are therefore not the missing feature.
- The current gameplay implementation is a compatibility layer around the original two-character game. `charpick.lemon` describes player 1 as the original main character, player 2 as the Tails body (converted after the level starts when another character was picked), and players 3/4 as extra party actors.
- `party.lemon` allocates extra objects by copying the player-1 object, then invokes the original Sonic/Knuckles update routines while temporarily substituting pad 1, score, rings, lives and other globals. Player 2 is explicitly converted from the original Tails updater. This gives separate visible objects and inputs in some paths, but their simulation still depends on two legacy player contexts and Tails-specific state. It is not the clean per-human actor model the online mode should promise.
- A raw source scan found `0xffffb000` (the original player-1 object address) in 288 script files / 1,147 occurrences, `0xffffb04a` (player 2) in 219 / 534, and `player1` / `player2` / `control.player1` / `control.player2` references in 114 / 411. These are candidate sites, not a claim that every match needs a code change. They show why adding more cloned objects alone cannot guarantee every level object, platform, boss and transition treats every peer as a player.
- Among files containing either fixed RAM address, the first directory-level buckets are `objects` (161 files), `level` (50), `bosses` (31), `maingame` (16), and `enemies` (14). So collision and interaction support is central to the rebuild, not a final polish item. The scan must be classified by actual read/write behavior before any mechanical migration.
- Existing online checks prove transport, reconnection, and deterministic input synchronization under covered cases. They do not establish that all four gameplay actors use a fully independent character context across every zone and boss.

## Remake architecture

1. **Keep the proven online foundation.** Preserve lobby, peer authentication, stable player slots, input delay, frame input history, resynchronization, reconnect, relay/direct transport, and mod/build compatibility checks unless a concrete requirement forces a protocol change.
2. **Replace the online gameplay adapter.** Do not extend the local Drop-In actor and split-screen code to serve as the online runtime. Create a new online co-op gameplay layer with a clear seam between network slots and stage actors.
3. **Create actors from the start handshake.** Every occupied slot receives one deterministic actor before the first playable frame. Character picks, spawn rules and initial state come from the same start packet on all peers; no Start-button follower join or delayed Tails conversion.
4. **Give each actor authoritative per-player state.** Inputs, character ability state, rings, score, lives, hurt/invulnerability, death, respawn, camera target and animation state must be associated with that actor. Existing game-global state is accessed through a scoped compatibility context only where original character routines require it. The scope must restore state even when a routine exits early.
5. **Simulate peers identically.** Each peer consumes the same ordered inputs and stage state. No peer may run its own actor locally while other peers see a Tails/AI substitute. Randomness, object ordering, collision ordering, actor creation and removal must be deterministic or synchronized explicitly.
6. **Make the default play path simple.** Create/join lobby, pick a character, ready up, start. Display each peer's character and connection state. Reject incompatible game/mod content with a clear reason before the game starts.

## Implementation gates

### Gate 0 — architecture and baseline

- Preserve this document and the current online regression evidence.
- Map all game assumptions that hardwire player 1 or player 2 RAM, globals, camera, actor update order, save state, object collision and level transitions.
- Decide the actor-state representation from source evidence before changing core emulation contracts. Candidate approaches are scoped legacy RAM contexts or an engine-owned actor runtime; measure compatibility with original Sonic/Tails/Knuckles code and save-state/hash support before selecting one.

### Gate 1 — two-human vertical slice

- Use two distinct human peers and two distinct character actors, spawned before gameplay.
- Verify simultaneous movement, jump/special ability, collisions, hurt/ring loss, death/respawn, checkpoint, level exit and at least one complete boss encounter.
- Verify both peers observe identical actor state and recover from a forced connection interruption without silently changing player identity.

### Gate 2 — four humans

- Add slots three and four to the same actor lifecycle, including join/start validation, state hashing/resync, HUD identity and disconnect handling.
- Require four distinct active actor records and four distinct input streams; an actor count or a lobby count alone is not a pass.

### Gate 3 — game coverage and release

- Exercise each act's start, mid-level mechanics, transition and boss/end sequence with the supported character roster.
- Run deterministic replay, packet loss/latency/reconnect stress, and mixed Windows/browser sessions.
- Publish only after the owner asks. Do not bundle a ROM or copyrighted game assets.

## Completion criteria

- 2, 3 and 4 connected players each control exactly one independent actor.
- Character, movement, collision, damage, rings, score, death and respawn belong to the controlling player.
- Peers converge to the same simulation state without unexplained repairs or actor replacement.
- Game start is gated on compatible game version and active mod content, ready state and valid character picks.
- Every player, including player 1 (the host), can pick Tails (owner's requirement, 2026-12-16). Duplicates are allowed, as for Sonic and Knuckles.
- A single command can report pass/fail for backend invariants and reproducible game scenarios; no owner-side manual testing is required for routine regression checks.
- The online player instructions fit in a short setup flow and clearly explain joining and character selection.

## Current status

The source audit confirms that the network already transports four independent input streams. The gameplay layer still relies on legacy player contexts, including Tails conversion and copied party objects. No replacement actor runtime has been implemented yet. The current release remains the old implementation until the new two-player vertical slice passes its gates.
