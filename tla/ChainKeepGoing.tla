--------------------------- MODULE ChainKeepGoing ---------------------------
(*
 * Models prism's 2-stage record pipeline execution under --keep-going vs fail-fast
 * and stdout vs atomic --out file output:
 *   - run() (src/main.rs:837-849)
 *   - execute_chain() (src/main.rs:3425-3435)
 *   - map_records() (src/main.rs:1338-1371)
 *   - write_output() / write_atomic_file() (src/main.rs:1373-1381, 1449-1477)
 *
 * Input records are modeled as a sequence of records whose fate in Stage 1 and Stage 2
 * is chosen nondeterministically from {"ok", "fail_s1", "fail_s2"}.
 *
 * Actions -> Rust code mapping:
 *   Stage1Step    -> map_records() for stage 1 (src/main.rs:1349-1363)
 *   Stage1Finish  -> End of stage 1 map_records() + execute_chain() error check (src/main.rs:1364-1370, 3432)
 *   Stage2Step    -> map_records() for stage 2 (src/main.rs:1349-1363)
 *   Stage2Finish  -> End of stage 2 map_records() + execute_chain() return (src/main.rs:1364-1370, 3434)
 *   EmitOutput    -> run() match execute_command(...) Ok/Err partial_records branch (src/main.rs:837-849)
 *
 * Commands:
 *   everystate -workers auto tla/ChainKeepGoing.tla
 *   everystate -config tla/ChainKeepGoingCurrent.cfg tla/ChainKeepGoing.tla
 *   everystate -config tla/ChainKeepGoingBrokenFileAtomicity.cfg tla/ChainKeepGoing.tla
 *)

EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    MaxRecords,                              \* e.g. 2 or 3
    PropagatePartialThroughRemainingStages,  \* FALSE = current src/main.rs:3432; TRUE = fixed chain
    FlushPartialToFile                       \* FALSE = current src/main.rs:840; TRUE = mutation-kill

VARIABLES
    input,         \* Seq of {"ok", "fail_s1", "fail_s2"}
    keepGoing,     \* BOOLEAN (--keep-going)
    outputMode,    \* {"stdout", "atomic_file"}
    phase,         \* {"s1", "s2", "emit", "done"}
    idx,           \* 1..Len(input)+1 (index in current stage)
    stage1Out,     \* Seq of [stage |-> 1, kind |-> {"ok", "fail_s2"}]
    stage2Out,     \* Seq of [stage |-> 2, kind |-> "ok"]
    pendingEmit,   \* Seq of records passed to run() (either Ok or Err.partial_records)
    hadError,      \* BOOLEAN: any record failed in any stage
    abortedEarly,  \* BOOLEAN: fail-fast aborted mid-stage
    stdoutRecords, \* Seq of records written to stdout
    fileState,     \* "OLD" | "PARTIAL" | "NEW_COMPLETE"
    exitCode       \* -1 (running) | 0 | 1

vars == <<input, keepGoing, outputMode, phase, idx, stage1Out, stage2Out,
          pendingEmit, hadError, abortedEarly, stdoutRecords, fileState, exitCode>>

RecordKinds == {"ok", "fail_s1", "fail_s2"}

InputsUpTo(n) ==
    UNION { [1..k -> RecordKinds] : k \in 0..n }

Init ==
    /\ input \in InputsUpTo(MaxRecords)
    /\ keepGoing \in BOOLEAN
    /\ outputMode \in {"stdout", "atomic_file"}
    /\ phase = "s1"
    /\ idx = 1
    /\ stage1Out = <<>>
    /\ stage2Out = <<>>
    /\ pendingEmit = <<>>
    /\ hadError = FALSE
    /\ abortedEarly = FALSE
    /\ stdoutRecords = <<>>
    /\ fileState = "OLD"
    /\ exitCode = -1

\* Process one record in Stage 1 (map_records, src/main.rs:1349-1363)
Stage1Step ==
    /\ phase = "s1"
    /\ idx <= Len(input)
    /\ IF input[idx] = "fail_s1" THEN
           IF keepGoing THEN
               /\ hadError' = TRUE
               /\ idx' = idx + 1
               /\ UNCHANGED <<phase, stage1Out, abortedEarly, pendingEmit>>
           ELSE
               /\ hadError' = TRUE
               /\ abortedEarly' = TRUE
               /\ phase' = "emit"
               /\ pendingEmit' = <<>>
               /\ UNCHANGED <<idx, stage1Out>>
       ELSE
           /\ stage1Out' = Append(stage1Out, [stage |-> 1, kind |-> input[idx]])
           /\ idx' = idx + 1
           /\ UNCHANGED <<phase, hadError, abortedEarly, pendingEmit>>
    /\ UNCHANGED <<input, keepGoing, outputMode, stage2Out, stdoutRecords, fileState, exitCode>>

\* Finish Stage 1 (src/main.rs:1364-1370 & execute_chain src/main.rs:3432)
Stage1Finish ==
    /\ phase = "s1"
    /\ idx > Len(input)
    /\ IF hadError /\ ~PropagatePartialThroughRemainingStages THEN
           \* Current src/main.rs bug: `?` in execute_chain immediately aborts
           \* with stage 1's partial_records, skipping stage 2!
           /\ pendingEmit' = stage1Out
           /\ phase' = "emit"
           /\ UNCHANGED <<idx>>
       ELSE
           /\ phase' = "s2"
           /\ idx' = 1
           /\ UNCHANGED <<pendingEmit>>
    /\ UNCHANGED <<input, keepGoing, outputMode, stage1Out, stage2Out, hadError, abortedEarly, stdoutRecords, fileState, exitCode>>

\* Process one record in Stage 2 (map_records, src/main.rs:1349-1363)
Stage2Step ==
    /\ phase = "s2"
    /\ idx <= Len(stage1Out)
    /\ IF stage1Out[idx].kind = "fail_s2" THEN
           IF keepGoing THEN
               /\ hadError' = TRUE
               /\ idx' = idx + 1
               /\ UNCHANGED <<phase, stage2Out, abortedEarly, pendingEmit>>
           ELSE
               /\ hadError' = TRUE
               /\ abortedEarly' = TRUE
               /\ phase' = "emit"
               /\ pendingEmit' = <<>>
               /\ UNCHANGED <<idx, stage2Out>>
       ELSE
           /\ stage2Out' = Append(stage2Out, [stage |-> 2, kind |-> "ok"])
           /\ idx' = idx + 1
           /\ UNCHANGED <<phase, hadError, abortedEarly, pendingEmit>>
    /\ UNCHANGED <<input, keepGoing, outputMode, stage1Out, stdoutRecords, fileState, exitCode>>

\* Finish Stage 2 (src/main.rs:1364-1370 & execute_chain src/main.rs:3434)
Stage2Finish ==
    /\ phase = "s2"
    /\ idx > Len(stage1Out)
    /\ pendingEmit' = stage2Out
    /\ phase' = "emit"
    /\ UNCHANGED <<input, keepGoing, outputMode, idx, stage1Out, stage2Out, hadError, abortedEarly, stdoutRecords, fileState, exitCode>>

\* Final output & exit code in run() (src/main.rs:837-849)
EmitOutput ==
    /\ phase = "emit"
    /\ IF ~hadError THEN
           /\ IF outputMode = "stdout" THEN
                  /\ stdoutRecords' = pendingEmit
                  /\ fileState' = fileState
              ELSE
                  /\ stdoutRecords' = <<>>
                  /\ fileState' = "NEW_COMPLETE"
           /\ exitCode' = 0
       ELSE
           /\ IF outputMode = "stdout" THEN
                  /\ stdoutRecords' = pendingEmit
                  /\ fileState' = fileState
              ELSE
                  /\ stdoutRecords' = <<>>
                  /\ fileState' = IF FlushPartialToFile /\ Len(pendingEmit) > 0 THEN "PARTIAL" ELSE "OLD"
           /\ exitCode' = 1
    /\ phase' = "done"
    /\ UNCHANGED <<input, keepGoing, outputMode, idx, stage1Out, stage2Out, pendingEmit, hadError, abortedEarly>>

Next ==
    \/ Stage1Step
    \/ Stage1Finish
    \/ Stage2Step
    \/ Stage2Finish
    \/ EmitOutput

Spec == Init /\ [][Next]_vars

\* --- Helpers & Invariants ---

OkCount(seq) ==
    Cardinality({ i \in 1..Len(seq) : seq[i] = "ok" })

TypeOK ==
    /\ keepGoing \in BOOLEAN
    /\ outputMode \in {"stdout", "atomic_file"}
    /\ phase \in {"s1", "s2", "emit", "done"}
    /\ hadError \in BOOLEAN
    /\ abortedEarly \in BOOLEAN
    /\ fileState \in {"OLD", "PARTIAL", "NEW_COMPLETE"}
    /\ exitCode \in {-1, 0, 1}

\* Promise 1: Every record written to stdout must have completed ALL stages (stage = 2).
OnlyFullyTransformedOutput ==
    \A i \in 1..Len(stdoutRecords) : stdoutRecords[i].stage = 2

\* Promise 2: Atomic --out file is never modified when any record fails (even with --keep-going).
FileAllOrNothing ==
    (phase = "done" /\ outputMode = "atomic_file" /\ hadError) => (fileState = "OLD")

\* Promise 3: When --keep-going is enabled on stdout, every record that succeeds in both
\* stages is emitted fully transformed, and exitCode = 1 iff any record failed.
KeepGoingCompleteness ==
    (phase = "done" /\ keepGoing /\ outputMode = "stdout") =>
        /\ Len(stdoutRecords) = OkCount(input)
        /\ exitCode = IF hadError THEN 1 ELSE 0

=============================================================================
