------------------------ MODULE ConfigAndAtomicOutput ------------------------
(*
 * Models prism's config persistence and atomic output file protocol:
 *   - command_alias (Add/Rm): load_config() -> mutate -> save_config()
 *     (src/main.rs:3622-3639, 3651-3670)
 *   - write_atomic_file: create tmp -> write -> sync -> apply_mode -> rename,
 *     with remove_file(tmp) on error (src/main.rs:1449-1477)
 *
 * Actions -> Rust code mapping:
 *   AcquireLock(w)    -> Proposed advisory flock around config RMW (absent when UseConfigLock = FALSE)
 *   LoadConfig(w)     -> load_config() (src/main.rs:3651)
 *   CreateTmp(w)      -> File::create(&tmp) (src/main.rs:1464); with UseExclusiveUniqueTmp = FALSE,
 *                        models non-O_EXCL / colliding tmp path (e.g., reused PID or shared tmp name)
 *   WriteTmp(w)       -> write(&mut file) + flush() + sync_all() (src/main.rs:1466-1468)
 *   RenameCommit(w)   -> fs::rename(&tmp, path) (src/main.rs:1470)
 *   FailCleanup(w)    -> if write_result.is_err() { remove_file(&tmp) } (src/main.rs:1473-1475)
 *   Crash(w)          -> Unclean termination (SIGKILL / power loss) before rename
 *
 * Commands:
 *   everystate -workers auto tla/ConfigAndAtomicOutput.tla
 *   everystate -config tla/ConfigAndAtomicOutputCurrent.cfg tla/ConfigAndAtomicOutput.tla
 *   everystate -config tla/ConfigAndAtomicOutputBrokenNoLock.cfg tla/ConfigAndAtomicOutput.tla
 *   everystate -config tla/ConfigAndAtomicOutputBrokenSharedTmp.cfg tla/ConfigAndAtomicOutput.tla
 *)

EXTENDS FiniteSets

CONSTANTS
    Writers,                \* Model values, e.g., {w1, w2}
    UseConfigLock,          \* FALSE = current src/main.rs (no flock); TRUE = advisory lock around RMW
    UseExclusiveUniqueTmp   \* FALSE = non-exclusive colliding tmp path; TRUE = unique O_EXCL tmp path

VARIABLES
    pc,             \* [Writers -> {"idle","locked","loaded","tmp_created","tmp_written","done","failed","crashed"}]
    lockHolder,     \* "none" \cup Writers
    diskTarget,     \* Set of writer IDs whose aliases are present in the committed config.toml
    diskValid,      \* BOOLEAN: TRUE iff committed config.toml is a complete valid file (never partial)
    localSnap,      \* [Writers -> SUBSET Writers]: snapshot read by load_config()
    tmpOwner,       \* [TmpSlots -> "none" \cup Writers]: who currently owns each staged tmp slot
    tmpState,       \* [TmpSlots -> {"absent","partial","complete"}]
    tmpContent,     \* [TmpSlots -> SUBSET Writers]
    committed,      \* SUBSET Writers: writers that have completed RenameCommit
    clobbered       \* BOOLEAN: TRUE if a writer overwrote or unlinked another active writer's tmpfile

vars == <<pc, lockHolder, diskTarget, diskValid, localSnap, tmpOwner, tmpState, tmpContent, committed, clobbered>>

TmpSlots == IF UseExclusiveUniqueTmp THEN Writers ELSE {"shared"}

SlotFor(w) == IF UseExclusiveUniqueTmp THEN w ELSE "shared"

Init ==
    /\ pc = [w \in Writers |-> "idle"]
    /\ lockHolder = "none"
    /\ diskTarget = {}
    /\ diskValid = TRUE
    /\ localSnap = [w \in Writers |-> {}]
    /\ tmpOwner = [s \in TmpSlots |-> "none"]
    /\ tmpState = [s \in TmpSlots |-> "absent"]
    /\ tmpContent = [s \in TmpSlots |-> {}]
    /\ committed = {}
    /\ clobbered = FALSE

\* Proposed advisory lock around load_config -> mutate -> save_config.
AcquireLock(w) ==
    /\ UseConfigLock
    /\ pc[w] = "idle"
    /\ lockHolder = "none"
    /\ lockHolder' = w
    /\ pc' = [pc EXCEPT ![w] = "locked"]
    /\ UNCHANGED <<diskTarget, diskValid, localSnap, tmpOwner, tmpState, tmpContent, committed, clobbered>>

\* load_config() (src/main.rs:3651)
LoadConfig(w) ==
    /\ IF UseConfigLock THEN pc[w] = "locked" ELSE pc[w] = "idle"
    /\ localSnap' = [localSnap EXCEPT ![w] = diskTarget]
    /\ pc' = [pc EXCEPT ![w] = "loaded"]
    /\ UNCHANGED <<lockHolder, diskTarget, diskValid, tmpOwner, tmpState, tmpContent, committed, clobbered>>

\* File::create(&tmp) (src/main.rs:1464)
\* Without O_EXCL + unique name, creating a tmpfile when another active writer
\* already holds that slot truncates/clobbers that writer's staged file.
CreateTmp(w) ==
    /\ pc[w] = "loaded"
    /\ LET s == SlotFor(w)
           otherActive == tmpOwner[s] # "none" /\ tmpOwner[s] # w /\ pc[tmpOwner[s]] \in {"tmp_created", "tmp_written"}
       IN
       /\ IF UseExclusiveUniqueTmp THEN tmpState[s] = "absent" ELSE TRUE
       /\ clobbered' = (clobbered \/ otherActive)
       /\ tmpOwner' = [tmpOwner EXCEPT ![s] = w]
       /\ tmpState' = [tmpState EXCEPT ![s] = "partial"]
       /\ tmpContent' = [tmpContent EXCEPT ![s] = {}]
       /\ pc' = [pc EXCEPT ![w] = "tmp_created"]
       /\ UNCHANGED <<lockHolder, diskTarget, diskValid, localSnap, committed>>

\* write(&mut file) + flush() + sync_all() (src/main.rs:1466-1468)
WriteTmp(w) ==
    /\ pc[w] = "tmp_created"
    /\ LET s == SlotFor(w)
       IN
       /\ tmpState' = [tmpState EXCEPT ![s] = "complete"]
       /\ tmpContent' = [tmpContent EXCEPT ![s] = localSnap[w] \cup {w}]
       /\ pc' = [pc EXCEPT ![w] = "tmp_written"]
       /\ UNCHANGED <<lockHolder, diskTarget, diskValid, localSnap, tmpOwner, committed, clobbered>>

\* fs::rename(&tmp, path) (src/main.rs:1470), then release lock if held
RenameCommit(w) ==
    /\ pc[w] = "tmp_written"
    /\ LET s == SlotFor(w)
       IN
       /\ tmpState[s] # "absent"
       /\ diskTarget' = tmpContent[s]
       /\ diskValid' = (tmpState[s] = "complete")
       /\ tmpOwner' = [tmpOwner EXCEPT ![s] = "none"]
       /\ tmpState' = [tmpState EXCEPT ![s] = "absent"]
       /\ tmpContent' = [tmpContent EXCEPT ![s] = {}]
       /\ committed' = committed \cup {w}
       /\ pc' = [pc EXCEPT ![w] = "done"]
       /\ lockHolder' = IF lockHolder = w THEN "none" ELSE lockHolder
       /\ UNCHANGED <<localSnap, clobbered>>

\* Error during write/sync/mode/rename -> remove_file(&tmp) (src/main.rs:1473-1475)
FailCleanup(w) ==
    /\ pc[w] \in {"tmp_created", "tmp_written"}
    /\ LET s == SlotFor(w)
           otherActive == tmpOwner[s] # "none" /\ tmpOwner[s] # w /\ pc[tmpOwner[s]] \in {"tmp_created", "tmp_written"}
       IN
       /\ clobbered' = (clobbered \/ otherActive)
       /\ tmpOwner' = [tmpOwner EXCEPT ![s] = "none"]
       /\ tmpState' = [tmpState EXCEPT ![s] = "absent"]
       /\ tmpContent' = [tmpContent EXCEPT ![s] = {}]
       /\ pc' = [pc EXCEPT ![w] = "failed"]
       /\ lockHolder' = IF lockHolder = w THEN "none" ELSE lockHolder
       /\ UNCHANGED <<diskTarget, diskValid, localSnap, committed>>

\* Unclean crash (SIGKILL): kernel releases flock, tmpfile may remain on disk, target untouched
Crash(w) ==
    /\ pc[w] \in {"locked", "loaded", "tmp_created", "tmp_written"}
    /\ pc' = [pc EXCEPT ![w] = "crashed"]
    /\ lockHolder' = IF lockHolder = w THEN "none" ELSE lockHolder
    /\ UNCHANGED <<diskTarget, diskValid, localSnap, tmpOwner, tmpState, tmpContent, committed, clobbered>>

Next ==
    \E w \in Writers :
        \/ AcquireLock(w)
        \/ LoadConfig(w)
        \/ CreateTmp(w)
        \/ WriteTmp(w)
        \/ RenameCommit(w)
        \/ FailCleanup(w)
        \/ Crash(w)

Spec == Init /\ [][Next]_vars

\* --- Invariants ---

TypeOK ==
    /\ pc \in [Writers -> {"idle", "locked", "loaded", "tmp_created", "tmp_written", "done", "failed", "crashed"}]
    /\ lockHolder \in {"none"} \cup Writers
    /\ diskTarget \subseteq Writers
    /\ diskValid \in BOOLEAN
    /\ localSnap \in [Writers -> SUBSET Writers]
    /\ tmpOwner \in [TmpSlots -> {"none"} \cup Writers]
    /\ tmpState \in [TmpSlots -> {"absent", "partial", "complete"}]
    /\ tmpContent \in [TmpSlots -> SUBSET Writers]
    /\ committed \subseteq Writers
    /\ clobbered \in BOOLEAN

\* Promise 1: Readers of config.toml / --out never observe a partial file.
NoPartialTarget == diskValid

\* Promise 2: A writer never clobbers or deletes another active writer's staged tmpfile.
NoTmpClobber == ~clobbered

\* Promise 3: Every committed alias addition remains present in config.toml (no lost updates).
NoLostAliasUpdate == committed \subseteq diskTarget

=============================================================================
