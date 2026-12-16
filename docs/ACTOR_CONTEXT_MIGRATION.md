# Actor-context migration for true online co-op

## Purpose and non-goals

This is an implementation design for replacing the current online gameplay adapter with true 2–4-player online simulation. One occupied network slot must own one independent gameplay actor from the first playable frame. A Tails follower, a copied object that borrows player 1's state, or a player slot that only changes a shared global does not satisfy this contract.

The first deliverable is a two-player vertical slice. It must prove the complete actor lifecycle before slots 3 and 4, broad level coverage, or release work is attempted. This document is design-only; it does not authorize gameplay-code changes.

## Evidence boundary

### Verified in this workspace

- `docs/ONLINE_MULTIPLAYER_REMAKE.md` states the target contract, current limitations, and existing implementation gates.
- `InputManager::NUM_PLAYERS` is 4 (`Oxygen/oxygenengine/source/oxygen/application/input/InputManager.h`), and `ControlsIn::NUM_GAMEPADS` is tied to it (`ControlsIn.h`). `ControlsIn::injectInputs()` accepts the four input flags.
- `NetplayLobbyLogic::NUM_PLAYERS` is 4. `NetplayHost` keeps an input history and sends frame-major inputs; `NetplayClient` receives/injects them. These are transport facts, not proof of four independent gameplay actors.
- `NetplayManager::calculateStateHash()` currently hashes the 0x10000-byte emulated RAM image with FNV-1a. `NetplaySyncLogic` compares local and host hashes by frame. The existing hash therefore covers whatever RAM the gameplay currently mutates; it is not yet an actor-specific diagnostic hash.
- `DropInCoop/scripts/party.lemon` allocates extra dynamic objects by copying player 1's object, runs legacy Sonic/Knuckles update routines, and temporarily swaps `control.pad1`, `control.player1`, rings, score, lives, speed-cap and scratch globals. It restores those values afterward.
- `DropInCoop/scripts/charpick.lemon` documents that player 2 is normally the game's second Tails body and that a non-Tails pick is converted after level start. Players 3 and 4 use the party-object path.
- `party.lemon` has separate ring/score/lives/death bookkeeping for party indices 2 and 3, but `partyRespawn()` anchors them to `DropIn.P1`. The update path also rescues players that leave the loaded shared window.
- `DropInCoop/scripts/friendview.lemon` gives player 2 its own camera while two play online (split screen and the P3/P4 cameras were removed on 2026-12-16); it still assumes player 1 and player 2, their boss camera locks and player-1 camera history.
- `DropInCoop/scripts/hurt2.lemon`, `teamwork.lemon`, `boss2.lemon`, and `objects2.lemon` provide special-case handling for player 2, party actors, rescue, boss view and object interaction. This demonstrates existing coverage points; it does not prove every object or boss dispatches all actors correctly.
- A repository scan recorded in `ONLINE_MULTIPLAYER_REMAKE.md` found extensive fixed references to `0xffffb000`, `0xffffb04a`, `player1`, `player2`, and `control.player1`/`control.player2`, especially in objects, level, bosses, maingame and enemies. The scan is a candidate inventory, not a change list.

### Assumptions that must be validated before implementation

- The legacy character routines can be made safe through a complete scoped context, or a small set of routines will need actor-native replacements. The source does not establish which option is sufficient.
- A deterministic host/peer simulation can continue to use the current frame-input protocol without transmitting authoritative gameplay snapshots. If actor lifecycle events cannot be derived identically, the protocol must gain explicit deterministic events or snapshots.
- A single shared camera can show all active actors with a bounded camera policy. The existing friend camera is not evidence that the online shared camera already handles four independent targets.
- Checkpoint state can be represented as deterministic stage state plus per-actor respawn state. The current save/checkpoint implementation must be audited before choosing exact fields.
- The 0x10000-byte RAM hash is useful as a compatibility guard, but actor diagnostics will need a canonical serialized subset and stable field order.

## Target model

Create an engine-owned `OnlineActorRegistry` with a fixed array of four records, indexed by stable network slot. The record is the ownership boundary; the dynamic-object address is only a runtime handle and must never be used as the identity.

Each record should contain, at minimum:

```text
slot, occupied, character_pick, actor_object, lifecycle_state
position, velocity, grounded/air state, facing, animation state
input_current, input_previous, input_sequence/frame
rings, score, lives, extra-life progress, power/shield state
hurt/invulnerability timers, death timer, respawn/checkpoint state
camera eligibility/priority, connection/ready state
```

The registry owns creation, destruction, iteration order, and slot-to-input mapping. Iterate occupied actors in ascending slot order for all simulation, collision, interaction, effect, and hash serialization passes. A disconnect changes an explicit lifecycle state; it must not silently reassign a slot or turn the actor into Tails/AI.

The actor object should hold character motion/render/collision fields. Economy, lifecycle, input, and network identity belong in the registry even if a legacy routine still mirrors some values into RAM. Mirroring is an adapter detail, not the source of truth.

## Scoped legacy context

Until all character and object code is actor-native, expose one `LegacyActorContext` scope around each actor update and any actor-targeted legacy dispatch:

1. Save every global/alias touched by the called routine, including pad/current-previous input, rings, score, lives, super/protection, speed caps, scratch pointers, water/current flags, active character/extra-character selection, and any player-1/player-2 camera or interaction alias.
2. Bind the selected actor's values and its input to the legacy names.
3. Invoke the routine with the actor object as the active object.
4. Copy changed economy, lifecycle, ability and movement values back to the registry.
5. Restore all saved globals on every exit path, including early returns and error/skip paths.

The scope must be mechanically auditable: one enter/exit helper, a declared field list, and assertions that no actor update nests a different actor context. Do not use a context scope to conceal a routine that reads another actor's state; classify and migrate that routine instead.

## Staged migration

### Stage 0 — inventory, seams, and proof harness

- Freeze the current online baseline and record the existing transport/hash tests.
- Classify every fixed player-1/player-2 reference by behavior: actor read, actor write, input, economy, lifecycle, camera, checkpoint/save, object target, boss target, or unrelated ROM/data access. Do not perform a blind address replacement.
- Add an actor-registry design test and a context-leak test before routing gameplay through it. The leak test should update actor A then actor B and assert that all scoped globals and scratch bytes match the pre-update baseline.
- Define a canonical actor serialization and a debug report containing frame, slot, object address, lifecycle, position, rings, lives, checkpoint id, and per-actor hash. Keep the existing full-RAM hash for compatibility while this diagnostic is developed.
- Choose the first supported two-character pair and one small level fixture. Character picks and occupied slots must be fixed by the start handshake and initialized before frame 0 of play.

Exit criteria: inventory reviewed; registry/context API specified; no gameplay path is allowed to claim “independent” without a per-actor state assertion.

### Stage 1 — two-player initialization and movement slice

- Replace player-2 conversion and delayed party joining in the online path with two registry records created during start initialization.
- Spawn both actors from the same deterministic start data: slot, character pick, spawn anchor, initial lifecycle, rings, score, lives, and ability state. Never copy player 1 as the semantic initialization source; copy only shared stage defaults.
- Route each slot's current/previous network input directly to its actor context. Verify simultaneous movement, jump, character ability, slopes, springs, moving platforms, and actor-to-actor collision/standing behavior.
- Make render labels and animation selection read from actor identity/character, not from whether the object is P1, P2, or a party index.

Exit criteria: two peers control two distinct actors for a deterministic movement script; no update reads the other actor's input or economy; peer hashes match for the entire fixture.

### Stage 2 — economy, hurt, death, checkpoint, and respawn

- Move rings, score, lives, extra-life progress, shields/power and water-related per-player state into the actor record. Legacy globals may be mirrored only inside the context.
- Make hurt dispatch accept an explicit victim actor. Ring loss, protection, invulnerability, knockback, drowning and death must update only that actor unless a documented team effect targets another actor.
- Define lifecycle transitions explicitly: `ACTIVE -> HURT -> ACTIVE`, `ACTIVE/HURT -> DYING -> DEAD_WAIT`, and `DEAD_WAIT -> RESPAWNING -> ACTIVE`. A dead actor is rendered/updated according to its own state and cannot be implicitly replaced by another character.
- Define checkpoint state as stage-global checkpoint id plus an immutable per-actor respawn payload: position/anchor, character, economy policy, power state policy, and facing. On checkpoint activation, update the same deterministic record on every peer; on respawn, use the actor's payload rather than `DropIn.P1`.
- Decide and test the team policy for one dead player: whether the stage waits, permits the other actor to continue, or ends after all lives are exhausted. The policy must be deterministic and visible in the protocol/start rules.

Exit criteria: two players can independently lose rings, be hurt, die, respawn at a checkpoint, and continue while hashes remain equal.

### Stage 3 — shared camera and stage progression

- Replace player-1/player-2 camera branches with a shared camera reducer over active, non-dead actors. Define target bounds, look-ahead, lead-player tie breaking, camera locks, boss locks, and behavior when an actor is dead or disconnected.
- Keep camera state in stage state, not in any actor's economy or legacy player context. Camera output must not mutate actor positions to pull them into view. If the loaded world window cannot contain all actors, use a deterministic rescue/hold policy and record it as a lifecycle event.
- Make level exit, act transition, water/plane setup, and cutscene gates query the actor registry. Specify whether all active actors must reach an exit, and how dead/respawning actors are handled.

Exit criteria: two actors can separate, converge, enter a camera lock/boss view, cross a checkpoint and finish an act without split-screen-only assumptions or actor teleportation hidden from the hash.

### Stage 4 — object, enemy, and boss dispatch

- Introduce explicit dispatch signatures such as `updateActor(actorId)`, `hurtActor(actorId, source)`, `interactActorObject(actorId, objectId)`, and `bossTarget(actorId)`. A dispatch must receive an actor id or an explicit object target; it may not infer ownership from the current global player pointer.
- Audit objects and enemies for “nearest player,” “player 1,” “player 2,” and fixed RAM reads. Define deterministic target selection: lowest slot on ties, or an authored target rule. Apply collision resolution in actor-slot order.
- Give bosses a target set or a deterministic primary target plus explicit multi-target handling. Boss camera bounds, arena entry, damage attribution, defeat triggers, and cutscene completion must be stage state, not player-1 state.
- For object routines that cannot yet be migrated, wrap them in the context and pass the target actor explicitly. Reject any routine that writes a second actor, shared economy, or camera without declaring that side effect.
- Start with one boss fixture, then one ordinary object-heavy act, before generalizing to every boss/object family.

Exit criteria: both players can damage and be damaged by the selected boss, interact with representative objects, and complete the encounter with the same target selection, event order, and hash on both peers.

### Stage 5 — slots 3 and 4

- Expand only the registry iteration and start data after the two-player gates pass. Slots 3 and 4 must use the same actor lifecycle, not the old `party.lemon` clone path.
- Require four occupied records, four character picks, four input streams, four economy/lifecycle states, and four serialized actor entries. Test actor removal/reconnect without changing the identity of remaining slots.
- Revisit camera bounds, object collision ordering, boss target policy, HUD layout, and performance with four actors. Add a four-actor hash fixture before broad playtesting.

### Stage 6 — coverage and release gate

Exercise every supported act's initialization, checkpoint, transition, object-heavy section, boss/end sequence, and supported character pairings. Then run deterministic replays, delay/loss/reconnect cases, mixed Windows/browser sessions, and content-compatibility rejection. Release remains blocked until the two-player and four-player actor invariants pass; transport success alone is insufficient.

## State/hash contract

At every simulation frame, serialize in canonical order:

1. protocol/content identity, frame number, stage/act and deterministic RNG state;
2. stage objects and boss state that affect simulation, in stable object order;
3. actor records in slot order, including identity, lifecycle, input frame, movement, ability, economy, hurt/death/respawn and checkpoint fields;
4. camera and transition state;
5. explicitly declared shared effects and event queues.

Hash fixed-width integers and byte representations, not pointers, host endianness, transient render fields, or dynamic allocation order. Keep the current full-RAM hash as a coarse regression signal until the canonical hash is proven. On mismatch, log the first differing section and actor slot; a generic full-RAM mismatch is not actionable enough for migration work.

## Verification matrix for the first vertical slice

| Area | Required proof |
| --- | --- |
| Init | Both records exist before frame 0 with distinct slot ownership and selected characters |
| Input | A scripted input for slot 0 never changes slot 1, and vice versa |
| Movement | Simultaneous movement/ability remains identical on host and peer |
| Economy | Ring pickup, loss, score and life changes affect only the intended actor |
| Hurt/death | Independent hurt, death timer, life decrement and respawn converge |
| Checkpoint | Both peers agree on activation, anchor and per-actor respawn payload |
| Camera | Shared camera follows deterministic bounds without mutating actor state |
| Objects | Representative object collision and target selection agree in slot order |
| Boss | Both actors can participate; damage attribution and victory are identical |
| Hash | Canonical actor/stage hash matches every frame; mismatch identifies section/slot |
| Reconnect | A temporary connection interruption does not reassign identity or replace an actor |

## Explicitly deferred

Do not broaden this migration into save-file compatibility, local split-screen support, new character mods, arbitrary late join, or a release packaging change until the two-player vertical slice has passed. These may require additional contracts, but none is needed to define the actor ownership boundary above.
