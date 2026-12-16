# Actor Callsite Audit

## Scope and reading guide

This is a representative source audit of fixed player assumptions in the
`Sonic3Airnet/scripts` runtime. It covers object interaction, level/camera
logic, checkpoint and respawn state, hazards, and bosses. It is intentionally
not a raw grep dump: each entry records the behavior implied by the callsite,
the category that a future actor seam must expose, and the uncertainty that
still needs runtime confirmation.

The legacy character records are visible in source as `0xffffb000` (player 1)
and `0xffffb04a` (player 2). A **read** consumes actor state, a **write**
changes actor or shared progression state, and **dispatch** selects or invokes
behavior (update routines, state tables, callbacks, or child spawns). Several
callsites have more than one category; the primary category below is the one
that should drive migration order.

## Representative callsite matrix

| Priority | Area / source location | Evidence and behavior | Category | Migration implication | Confidence |
|---|---|---|---|---|---|
| P0 | `objects/shared.lemon:313-337`, `437-460`, `1797-1820` | Solid/moving-object helpers explicitly test player 1 and player 2, set per-object occupancy bits, and update the selected character's position/state. The same pattern is repeated by climbing and platform helpers. | Read + write | Replace duplicated P1/P2 branches with iteration over actor records and an object-contact record keyed by actor identity. Preserve collision ordering and per-actor flags. | High: direct fixed addresses and comments identify both players. |
| P0 | `objects/basics/spikes.lemon:95-104`, `130-139`, `184-212` | Hazard collision selects a hard-coded character address, then `DamageCharacter()` reads invulnerability/rings/state and calls `Character.GettingHurt()`. | Read + dispatch + write | Make damage a targeted actor operation; do not let a hazard resolve “the player” implicitly. Define multi-hit ordering when both actors overlap. | High for the two targets; exact damage side effects are delegated. |
| P0 | `objects/level/crusher.lemon:93-100` | Crusher directly dispatches `DamageCharacter()` for `0xffffb000` or `0xffffb04a`. | Dispatch + write | Route hazard contact through the same actor-target API as spikes; keep object timing and one-hit gating separate from actor selection. | High. |
| P0 | `objects/basics/checkpoint.lemon:176-207` | Activating a starpost writes shared checkpoint number/position and snapshots player-1 sprite/layer state, rings, lives, timer, camera routine, move-area and camera coordinates. | Write | Split checkpoint progression from actor snapshot. Store an actor-scoped respawn bundle for every eligible actor, plus an explicit shared-world snapshot. | High for the writes; eligibility/ownership policy is not fully visible here. |
| P0 | `objects/basics/checkpoint.lemon:49-66` | Checkpoint activation compares global checkpoint progress, then passes `0xffffb000` to the activation path; player 2 is not an equivalent argument at this site. | Read + dispatch | Accept an activating actor (or a deterministic party policy) instead of assuming player 1. Decide whether checkpoint activation is shared, per-actor, or shared-progress/per-actor-state. | High for P1-only behavior; intended co-op policy is uncertain. |
| P1 | `objects/shared.lemon:1039-1051`, `2109-2131` | Unload/cleanup clears object occupancy and then clears `char.flag.ON_OBJECT` on each of the two fixed character records. | Write | Actor lifecycle teardown must revoke contacts by actor ID, including actors beyond two and actors removed mid-frame. | High. |
| P1 | `objects/shared.lemon:2140-2158` | Box tests choose `0xffffb04a` and `0xffffb000` as the two candidate characters. | Read | Expose a deterministic actor query to level objects; define whether queries return all overlaps, first-by-order, or a selected role. | High. |
| P1 | `level/level_shared.lemon:202-208`, `288`, `349-357` | Camera shake checks player-1 death state; level transition/boss state uses global `level.boss_encounter`; level start backs up player-1 shields and resets shared checkpoint data. | Read + write | Separate camera authority from actor state and make transition/boss gates party-aware. Actor-specific carry-over (shields, death) must not be silently taken from P1. | High for observed accesses; authority model is inferred. |
| P1 | `level/level_camera.lemon:59-76` | Bottom-boundary logic checks player-1 air flag while using shared camera and move-area coordinates. | Read | Camera/level-boundary decisions need an explicit policy for multiple actors: lead actor, party bounds, or per-view bounds. | High for P1 read; policy unknown. |
| P1 | `general/objectspawning.lemon:407-488` | Object spawning assigns an update routine from a level object-type table, writes subtype and respawn entry, and marks the respawn table entry used. | Dispatch + write | Keep object identity/respawn ownership independent of actor identity. Migration must preserve deterministic spawn ordering before making actor-target queries generic. | High for object behavior; actor coupling is indirect. |
| P1 | `bosses/bosses_shared.lemon:20-58`, `955-958` | Boss lifecycle toggles global boss encounter state, stops win poses for both fixed players, and has a player-1 sprite-pattern updater that hard-codes `0xffffb000`. | Write + dispatch | Introduce a boss encounter context containing all participating actors and a per-actor presentation/update target; eliminate P1-only boss cleanup. | High. |
| P1 | `bosses/bosses_shared.lemon:82-181`, `685-704` | Boss setup and arena bounds are driven by the shared camera; boss objects are positioned relative to camera coordinates and transition routines update movement limits. | Read + dispatch | Make arena constraints an explicit world/boss context, then decide how actor positions influence the shared camera and regroup behavior. | High for camera dependence; multi-actor policy unknown. |
| P1 | `bosses/boss_aiz1.lemon:38`, `61`, `625-655`, `1052` | AIZ1 sets global boss state, gates behavior by camera position, dispatches state tables, applies hit/death handling, and clears boss state on completion. | Dispatch + write | Migrate boss state machine behind a boss context with actor-targeted damage and a party completion rule; camera gates must not assume a single lead. | Medium-high: direct state machine evidence, but target selection is distributed across helpers. |
| P2 | `objects/shared.lemon:1267-1307` | Win-pose handling reads player-1 invincibility and conditionally clears player-2 control override when the selected address is P1. | Read + write | Move presentation/control cleanup into per-actor lifecycle hooks; treat “P1 means restore P2” as a compatibility rule requiring explicit replacement semantics. | High for code path; intent is inferred from surrounding legacy behavior. |
| P2 | `objects/basics/checkpoint.lemon:231-247`, `338-344` | Bonus-stage backup and restoration again snapshot P1 sprite/layer/shield state while checkpoint rings/lives are global. | Read + write | Include bonus-stage transitions in the same actor/world snapshot contract; do not migrate ordinary respawn while leaving this escape path P1-only. | High for accesses; bonus-stage actor participation needs runtime confirmation. |

## Classification summary

The highest-risk assumptions are not isolated reads. They are paired read/write
contracts: object collision writes occupancy into both the object and a fixed
character record; hazards dispatch damage against a selected fixed address;
checkpoints write a shared snapshot containing P1 state; and boss transitions
combine global encounter flags with camera-relative state machines. A mechanical
address substitution would therefore leave ambiguous ownership and ordering.

The dispatch layer is also a separate seam. `update_address`, state-table
lookups, countdown callbacks, and child-object spawns are object/boss control
flow, not actor state by themselves. They should migrate after the actor target
is explicit, otherwise a new actor representation can still be driven by old
global callbacks.

## Prioritized migration order

1. **Define the actor target/context contract (P0).** Provide actor iteration,
   stable identity, position/state reads, damage/death, and per-actor contact
   flags. Include a scoped compatibility view only where original routines
   require legacy fields.
2. **Migrate shared object collision helpers (P0).** Convert solid, moving,
   climbable, box, and cleanup helpers together. This is the broadest fan-out and
   establishes deterministic actor/object ordering.
3. **Migrate hazards and damage (P0).** Spikes, crushers, and equivalent hazard
   callers should pass an explicit actor target into damage/death handling.
4. **Split checkpoint/world snapshots and respawn (P0).** Preserve shared
   checkpoint progress, but snapshot actor-specific shields, position, state and
   eligibility explicitly. Include bonus-stage backup/restore.
5. **Make level and camera policies explicit (P1).** Replace P1 boundary and
   transition reads with named policy decisions: lead actor, party envelope, or
   per-view camera. Do this before boss work because bosses reuse camera/move-area
   state.
6. **Migrate boss contexts and dispatch (P1).** Wrap boss state machines,
   arena bounds, hit completion, win-pose cleanup, and actor regrouping in an
   encounter context. Preserve update/callback ordering while making targets and
   completion party-aware.
7. **Audit remaining P2 presentation/transition paths.** Re-check win poses,
   special/bonus transitions, and any indirect helper reached through callbacks.

## Uncertainty and verification gaps

- This report is source-based; it does not claim that every callsite executes in
  every zone, character route, or boss phase.
- Fixed-address evidence establishes the current target, not the desired online
  semantics. Checkpoint ownership, camera leadership, simultaneous hazard hits,
  and boss completion rules need explicit design decisions.
- Indirect calls and table lookups can hide additional actor assumptions. The
  next audit pass should trace the implementations of `DamageCharacter()`,
  `Character.GettingHurt()`, `Character.Die()`, camera transition routines, and
  boss hit-target helpers from their callers.
- No gameplay, two-player, respawn, checkpoint, or boss test was run for this
  audit. Runtime verification should be added only after the actor/context seam
  and save/respawn isolation rules are approved.

