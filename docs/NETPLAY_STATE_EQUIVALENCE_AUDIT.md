# Netplay State-Equivalence Audit

Status: source-verified audit of the current implementation. No code or runtime test was changed by this audit.

## Scope and verdict

The current implementation guarantees ordered delivery of the host's selected input history to a client that is not joining or repairing, and it can replace a client's simulation with a host save state after a detected mismatch. It does **not** guarantee that host and client have equivalent state on every simulation frame, nor that a successful repair proves equivalence at the requested mismatch frame.

The strongest verified claim is:

> When a client has accepted a contiguous host input history, is allowed to run, and both simulations are deterministic from the same loaded state, they are intended to consume the same per-frame inputs. The implementation checks only a 32-bit hash of the 64 KiB emulated RAM image at periodic checkpoints and repairs by transferring a later host save state.

This is an intended deterministic-input protocol, not a demonstrated same-frame state-convergence protocol.

## Evidence map

| Area | Verified implementation fact | Consequence |
|---|---|---|
| Host input production | Each host frame samples local pad 0 plus each connection's latest received input, runs all four through one delay line, stores the result with a player mask, injects it locally, and retains at most 30 history frames (`NetplayHost.cpp:861-910`). | The host's simulation input is authoritative for the history it broadcasts. A late client input is not inserted retroactively; the latest accepted value is used for a subsequent host frame. |
| Wire ordering | `GameStateIncrementPacket` carries frame-major inputs and a player mask per frame. The client accepts only history that covers its exact `mNextFrameNumber`; incomplete history requests repair (`NetplayClient.cpp:820-888`, `NetplaySyncLogic.h:24-61`). | A client cannot silently skip an input-history hole. This protects input-frame continuity, not state equivalence. |
| Client execution gate | The client runs only when game-running, not receiving join state, not awaiting repair, and `frameNumber < mNextFrameNumber` (`NetplaySyncLogic.h:64-69`, called by `NetplayClient.cpp:474`). | A client can be held behind the host while waiting for inputs or repair. This is a liveness/order guarantee, not proof that the state at a frame matches. |
| Input submission | A client sends its newest local input and frame number; the packet comment says only the last input is currently used. The host accepts only a newer, plausible frame and stores `mInputs.back()` (`NetplayPackets.h:255-270`, `NetplayHost.cpp:1612-1629`). | The client-to-host path is latest-sample/update based. It is not a reliable per-input event log, and old/out-of-order updates are ignored. |
| Hash cadence | The host sends `SyncCheckPacket` only when `frameNumber % 60 == 0`; the client computes its local hash on the same cadence and pairs host/local reports by frame (`NetplayHost.cpp:919-927`, `NetplayClient.cpp:482-505`, `NetplayClient.cpp:800-808`). | Mismatches between checkpoints may persist for up to 59 simulation frames before detection; equal checkpoint hashes do not prove intermediate equality. |
| Hash contents | `computeStateHash()` hashes exactly `0x10000` bytes returned by `EmulatorInterface::getRam()` with 32-bit FNV-1a (`NetplayManager.cpp:1450-1470`). | It covers RAM bytes only. It does not independently cover engine-owned state, host/client netplay queues, simulation bookkeeping, renderer state, OS/input timing, or any state not represented in that RAM image. A 32-bit collision is also possible. |
| Hash frame meaning | The packet labels the value with `mFrameNumber`; both sides call the hash routine from their frame update at that number. The hash routine itself hashes current RAM and does not serialize or assert the frame number (`NetplayPackets.h:222-238`, `NetplayManager.cpp:1450-1470`). | Correctness depends on the caller's frame boundary. The protocol does not cryptographically or structurally bind the hash bytes to a canonical serialized state plus frame number. |
| Mismatch response | On a mismatch the client sets `mAwaitingRepair`, records the requested frame, and sends `ResyncRequestPacket`; it stops accepting history/running until repair (`NetplayClient.cpp:571-591`, `NetplaySyncLogic.h:64-74`). | Detection is fail-stop for that client, with retry throttling. It is not rollback or proof of convergence at the mismatching frame. |
| Host repair | The host accepts at most one repair request per connection per 10 seconds, marks that connection not ready, and reuses the running-game join transfer (`NetplayHost.cpp:1563-1584`). | Repair is coarse and rate-limited. A repair can freeze/re-coordinate the session through the join path; repeated divergence can be ignored for the throttle interval. |
| Repair payload | The host serializes the complete `Simulation` state, compresses it, and labels it with a selected frame; the client loads it with `loadStateFromBuffer(state, mJoinFrameNumber)`, restores previous inputs, clears queued frames, sets its next frame to that label, and acknowledges (`NetplayHost.cpp:738-752`, `NetplayClient.cpp:1108-1195`). | The payload is broad enough to replace the emulated simulation state, but the code shown does not validate a post-load hash against the host's hash for that frame before resuming. |
| Join/repair frame boundary | After loading, the client sets `mNextFrameNumber = mJoinFrameNumber`; the host resumes the connection only after matching `JoinStateLoadedPacket.mFrameNumber` and resets the connection's last received frame to one before it (`NetplayClient.cpp:1170-1195`, `NetplayHost.cpp:1591-1607`). | The boundary is explicit and useful, but “loaded” means deserialization succeeded, not “host and client compared equal canonical state.” |

## Hash blind spots

The current full-RAM hash is useful as a coarse desynchronization signal, but the following are not proven covered by it:

1. Any authoritative state held outside the 64 KiB emulated RAM image: simulation counters, runtime/code-execution state, network queues, delay-line contents, received-frame queues, and repair state.
2. Any renderer or display state that can affect script behavior but is not represented in the hashed RAM. The join path explicitly transfers screen dimensions because scripts depend on them (`NetplayClient.cpp:1140-1148`), yet screen dimensions are not part of `computeStateHash()`.
3. The semantic identity/order of actors and objects unless every relevant byte is in the RAM image. A RAM hash cannot explain which actor, object, or field differs.
4. Frame number and input history as protocol metadata. The frame label is outside the hashed bytes; the hash function accepts the label only to name optional diagnostic files.
5. State differences hidden by a 32-bit FNV-1a collision. Hash equality is evidence, not a proof.

The code's optional RAM dump can localize byte differences, but it is diagnostic output, not a convergence check (`NetplayManager.cpp:1453-1467`).

## Frame numbering and input ordering

The host appends one `InputFrame` per host simulation update. The packet's `mFrameNumber` is the newest frame in the packet; the packet copies retained frames oldest-to-newest, and the client assigns the contiguous range ending at that number (`NetplayHost.cpp:932-960`, `NetplayClient.cpp:844-888`). The client's `mNextFrameNumber` therefore means the next frame for which it needs host input, while `canRunFrame` permits a simulation frame only when its current frame number is below that boundary.

This is sufficient to reject gaps in the received history, but the source does not establish all of the following required properties:

- that every host and client call to `onFrameUpdate` observes the same simulation boundary;
- that the hash is taken before/after the same simulation phase on both peers;
- that input edge state, previous-input state, and script callbacks are serialized in the same phase;
- that all non-input events (object creation/removal, RNG consumption, collision order, transitions, pause/cutscene decisions) are generated in identical order.

The start packet transfers four RNG words and fixed character picks, and the join state transfers the simulation save state, but this is initialization/repair data—not evidence that every later source of nondeterminism is controlled (`NetplayPackets.h:24-63`).

## Repair semantics and failure modes

- A mismatch is detected only at paired 60-frame checkpoints. Divergence can affect gameplay before detection.
- A client that detects mismatch waits for repair and suppresses input-history acceptance. Lost repair packets are retried only under the ten-second request policy (`NetplayClient.cpp:101-113`, `NetplaySyncLogic.h:74-78`).
- The host throttles repair requests per connection. A second mismatch inside the throttle interval is logged and ignored by the host's repair-start path.
- The repair request's frame is used for logging and request identity, but the host's shown transfer path snapshots at its own join/transfer boundary. The source does not show a request-frame rollback or a host-supplied expected hash attached to the state transfer.
- Loading a state can succeed while still leaving a semantic mismatch in state outside the save serializer or outside RAM. No immediate host/client post-load equality assertion is present in the reviewed path.
- A matching 32-bit RAM hash can be a false negative due to an FNV collision or a blind spot; a mismatch can be a false positive for a gameplay-equivalent state if irrelevant RAM differs. The implementation does not classify either case.
- The host's 30-frame input history is not a long-term replay log. A client that falls farther behind depends on repair rather than reconstructing arbitrarily old input from the host.

## Acceptance tests for true same-frame state convergence

These are acceptance criteria for a future implementation or verification harness. A pass requires evidence from both host and every client, keyed by the same explicit frame number. Existing periodic hash/checksum logs alone are not sufficient.

### A. Canonical frame-boundary equivalence

For every test frame `F` in a deterministic fixture, after simulation step `F` and before step `F+1`, each peer must emit:

`frame=F, canonical_state_bytes, canonical_state_hash, consumed_inputs[F], player_mask[F], rng_state, event_sequence_digest`.

Pass: all peers report the same frame number, consumed inputs, player mask, canonical bytes (byte-for-byte), and hash for every frame in the run. The comparison must include stage/object state, actor identity/lifecycle/movement/economy, RNG, camera/transition state, and any engine state required to produce the next frame. A 32-bit hash by itself is not a pass.

### B. Input ordering and edge semantics

Run a scripted trace with simultaneous presses, releases, held buttons, disconnect/reconnect, and deliberately reordered/duplicated network packets.

Pass: every peer records the same slot-indexed input vector and previous-input vector for every `F`; edge-triggered actions occur on the same `F`; a duplicate or stale packet cannot change an already committed frame; a missing frame blocks advancement or invokes a verified repair path.

### C. Delayed-input determinism

Run the same trace with delay 0, fixed positive delay, and auto delay under controlled packet latency/jitter.

Pass: once the same delayed input stream is committed, all peers produce identical canonical state at every frame. The test must distinguish raw input arrival frame from simulation-consumption frame and record both.

### D. Repair at the mismatch frame

Inject a one-byte authoritative-state mutation immediately after frame `F`, then continue long enough to cross the next check. Capture the mismatch frame, repair request frame, transfer frame, loaded frame, and first resumed frame.

Pass: the host provides a state explicitly identified as frame `F` (or a documented later boundary with the exact replay inputs); the client verifies the loaded canonical state against the host's expected digest before acknowledging; the first resumed frame consumes exactly the agreed next input; all peers match byte-for-byte on every subsequent frame without an unexplained event or actor replacement.

### E. Repair loss, duplication, and repeated divergence

Drop, duplicate, reorder, and corrupt repair chunks and acknowledgements. Trigger a second divergence both inside and outside the current ten-second throttle window.

Pass: incomplete/corrupt repair never resumes simulation; retries are bounded and observable; a mismatch cannot be silently ignored; after a valid repair the peers again pass test A. If throttling intentionally defers repair, the session remains explicitly paused/failed rather than claiming synchronized play.

### F. Blind-state coverage

Mutate each state category independently: emulated RAM, simulation frame/bookkeeping, RNG, input queues/delay line, actor/object ordering, camera/transition state, screen dimensions, and runtime/script state.

Pass: every mutation that can affect the next simulation frame is either included in canonical state and detected, or is proven non-authoritative and excluded by design. The test report must name each excluded field and why it cannot affect simulation.

### G. Long-run and boundary stress

Run at least 10,000 frames across act transitions, checkpoints, death/respawn, boss/cutscene paths, player joins/leaves, and all supported player counts, with deterministic packet perturbation.

Pass: no frame-level canonical mismatch, no unexplained repair, no frame-number wrap/ordering ambiguity, and no divergence after a repaired or reconnected session. A final matching hash only is insufficient; the per-frame evidence is required.

## Required protocol/diagnostic evidence before claiming convergence

The implementation should expose, at minimum, a canonical serialization (not only raw RAM), an explicit pre/post-step frame convention, per-frame consumed input vectors and edge state, deterministic event/RNG ordering, a repair target frame plus expected digest, and a post-load equality acknowledgement. Until those exist and tests A–G pass, release language should say “input synchronization with periodic desync detection and save-state repair,” not “same-frame state convergence.”
