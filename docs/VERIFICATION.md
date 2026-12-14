# Formal Verification Ledger

This document tracks TLA+ models checked with `everystate` for stateful protocols, concurrency boundaries, and dual-path equivalences in `prism`.

## Audited State Machines

| #   | State Machine                                     | Source Location                                                             | Risk        | Outcome                                                                                                                                                                                                                                                                           |
| --- | ------------------------------------------------- | --------------------------------------------------------------------------- | ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | Config RMW & Atomic Output Protocol               | [src/main.rs](../src/main.rs), `with_config_lock` / `write_atomic_file`     | High        | Caught lost alias update (`NoLostAliasUpdate`) and non-exclusive tmpfile clobbering (`NoTmpClobber`); **fixed** with `File::lock` + `create_new(true)` unique tmpfiles and verified in [tla/ConfigAndAtomicOutput.tla](../tla/ConfigAndAtomicOutput.tla).                         |
| 2   | Multi-stage Chain `--keep-going` & File Atomicity | [src/main.rs](../src/main.rs), `run` / `execute_chain` / `map_records`      | High        | Caught stage-1 `--keep-going` short-circuit printing raw stage-1 records (`OnlyFullyTransformedOutput`); **fixed** to propagate partial records through downstream stages while preserving atomic `-o` rollback, verified in [tla/ChainKeepGoing.tla](../tla/ChainKeepGoing.tla). |
| 3   | Recursive Template Expansion & Cycle Detection    | [src/main.rs](../src/main.rs), `render_template`                            | Medium-High | Caught off-by-one `max_depth` error rejecting valid expansions resolving within `max_depth` (`AcyclicWithinBoundSucceeds`); **fixed** and verified (safety + termination liveness) in [tla/TemplateRecursion.tla](../tla/TemplateRecursion.tla).                                  |
| 4   | Streaming Fast Path vs Batch Record Framing       | [src/main.rs](../src/main.rs), `stream_records_to_writer` / `split_records` | Medium      | Proved byte-for-byte equivalence across all inputs of length `0..=5` (`StreamMatchesBatch`), and documented the live-pipe lookahead tension on a leading empty line (`NoPeekPastCompleteRecord`) in [tla/StreamBatchEquivalence.tla](../tla/StreamBatchEquivalence.tla).          |

## Model Details & Results

### 1. `ConfigAndAtomicOutput`

- **Spec:** [tla/ConfigAndAtomicOutput.tla](../tla/ConfigAndAtomicOutput.tla)
- **Code mapping:** `LoadConfig` → `load_config()` (`src/main.rs:3651`), `CreateTmp` → `File::create(&tmp)` (`src/main.rs:1464`), `WriteTmp` → write + flush + `sync_all()` (`src/main.rs:1466-1468`), `RenameCommit` → `fs::rename(&tmp, path)` (`src/main.rs:1470`), `FailCleanup` → `fs::remove_file(&tmp)` (`src/main.rs:1473-1475`), `AcquireLock` → proposed advisory lock around config RMW.
- **Properties checked:** `TypeOK`, `NoPartialTarget`, `NoTmpClobber`, `NoLostAliasUpdate`.

| Config                                                                                      | Bounds / Flags                                                        | Exit | Generated | Distinct | Depth | Verdict                                                |
| ------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- | ---: | --------: | -------: | ----: | ------------------------------------------------------ |
| [ConfigAndAtomicOutput.cfg](../tla/ConfigAndAtomicOutput.cfg)                               | `Writers={w1,w2}`, `UseConfigLock=TRUE`, `UseExclusiveUniqueTmp=TRUE` |  `0` |       133 |       93 |    11 | **PASS** (fixed protocol)                              |
| [ConfigAndAtomicOutputCurrent.cfg](../tla/ConfigAndAtomicOutputCurrent.cfg)                 | `UseConfigLock=FALSE`, `UseExclusiveUniqueTmp=FALSE`                  | `12` |        33 |       24 |     5 | **FAIL** (`NoTmpClobber` — current code)               |
| [ConfigAndAtomicOutputBrokenNoLock.cfg](../tla/ConfigAndAtomicOutputBrokenNoLock.cfg)       | `UseConfigLock=FALSE`, `UseExclusiveUniqueTmp=TRUE`                   | `12` |       168 |       94 |     9 | **FAIL** (`NoLostAliasUpdate` — current code RMW race) |
| [ConfigAndAtomicOutputBrokenSharedTmp.cfg](../tla/ConfigAndAtomicOutputBrokenSharedTmp.cfg) | `UseConfigLock=FALSE`, `UseExclusiveUniqueTmp=FALSE`                  | `12` |        33 |       24 |     5 | **FAIL** (`NoTmpClobber` — mutation-kill)              |

### 2. `ChainKeepGoing`

- **Spec:** [tla/ChainKeepGoing.tla](../tla/ChainKeepGoing.tla)
- **Code mapping:** `Stage1Step`/`Stage2Step` → `map_records()` (`src/main.rs:1349-1363`), `Stage1Finish`/`Stage2Finish` → `execute_chain()` (`src/main.rs:3425-3435`), `EmitOutput` → `run()` (`src/main.rs:837-849`).
- **Properties checked:** `TypeOK`, `OnlyFullyTransformedOutput`, `FileAllOrNothing`, `KeepGoingCompleteness`.

| Config                                                                                | Bounds / Flags                                                                            | Exit | Generated | Distinct | Depth | Verdict                                                    |
| ------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- | ---: | --------: | -------: | ----: | ---------------------------------------------------------- |
| [ChainKeepGoing.cfg](../tla/ChainKeepGoing.cfg)                                       | `MaxRecords=3`, `PropagatePartialThroughRemainingStages=TRUE`, `FlushPartialToFile=FALSE` |  `0` |     1,052 |    1,052 |    10 | **PASS** (fixed protocol)                                  |
| [ChainKeepGoingCurrent.cfg](../tla/ChainKeepGoingCurrent.cfg)                         | `PropagatePartialThroughRemainingStages=FALSE`                                            | `12` |       627 |      627 |     5 | **FAIL** (`OnlyFullyTransformedOutput` — current code bug) |
| [ChainKeepGoingBrokenFileAtomicity.cfg](../tla/ChainKeepGoingBrokenFileAtomicity.cfg) | `MaxRecords=2`, `FlushPartialToFile=TRUE`                                                 | `12` |       274 |      274 |     7 | **FAIL** (`FileAllOrNothing` — mutation-kill)              |

### 3. `TemplateRecursion`

- **Spec:** [tla/TemplateRecursion.tla](../tla/TemplateRecursion.tla)
- **Code mapping:** `ExpandStep` → loop iteration of `render_template()` (`src/main.rs:3200-3216`).
- **Properties checked:** `TypeOK`, `AcyclicWithinBoundSucceeds`, `AcyclicExceedingBoundErrors`, `CycleNeverSucceedsAndDetected`, and liveness `EventuallyTerminates`.

| Config                                                                                    | Bounds / Flags                                                                                 | Exit | Generated | Distinct | Depth | Verdict                                                           |
| ----------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- | ---: | --------: | -------: | ----: | ----------------------------------------------------------------- |
| [TemplateRecursion.cfg](../tla/TemplateRecursion.cfg)                                     | `Vars={"A","B","C"}`, `MaxDepthBound=3`, `CheckDepthAfterFixpoint=TRUE`, `CheckSeenCycle=TRUE` |  `0` |     1,776 |    1,776 |     4 | **PASS** (fixed protocol + liveness)                              |
| [TemplateRecursionCurrent.cfg](../tla/TemplateRecursionCurrent.cfg)                       | `CheckDepthAfterFixpoint=FALSE`                                                                | `12` |       811 |      811 |     2 | **FAIL** (`AcyclicWithinBoundSucceeds` — current code off-by-one) |
| [TemplateRecursionBrokenNoCycleCheck.cfg](../tla/TemplateRecursionBrokenNoCycleCheck.cfg) | `CheckSeenCycle=FALSE`                                                                         | `12` |     1,731 |    1,731 |     4 | **FAIL** (`CycleNeverSucceedsAndDetected` — mutation-kill)        |

### 4. `StreamBatchEquivalence`

- **Spec:** [tla/StreamBatchEquivalence.tla](../tla/StreamBatchEquivalence.tla)
- **Code mapping:** `ReadNextRecord` → `stream_records_to_writer()` (`src/main.rs:1144-1184`); reference oracle → `split_records()` + `render_data()` (`src/main.rs:1324-1336`, `1391-1414`).
- **Properties checked:** `TypeOK`, `StreamMatchesBatch`, `NoPeekPastCompleteRecord`.

| Config                                                                                  | Bounds / Flags                         | Exit | Generated | Distinct | Depth | Verdict                                                                                |
| --------------------------------------------------------------------------------------- | -------------------------------------- | ---: | --------: | -------: | ----: | -------------------------------------------------------------------------------------- |
| [StreamBatchEquivalence.cfg](../tla/StreamBatchEquivalence.cfg)                         | `MaxLen=5`, `CheckSingleSepPeek=TRUE`  |  `0` |       570 |      570 |     7 | **PASS** (proves equivalence for all 126 `(input, no_newline)` states)                 |
| [StreamBatchEquivalenceBrokenNoPeek.cfg](../tla/StreamBatchEquivalenceBrokenNoPeek.cfg) | `MaxLen=4`, `CheckSingleSepPeek=FALSE` | `12` |       127 |      127 |     3 | **FAIL** (`StreamMatchesBatch` on `"\n"` — mutation-kill)                              |
| [StreamBatchEquivalenceLivePipe.cfg](../tla/StreamBatchEquivalenceLivePipe.cfg)         | `MaxLen=4`, `CheckSingleSepPeek=TRUE`  | `12` |        67 |       67 |     2 | **FAIL** (`NoPeekPastCompleteRecord` on leading `"\n"` — live-pipe blocking trade-off) |

## Assumptions, Bounds, and Scope

- **Bounds:** `ConfigAndAtomicOutput` models 2 concurrent writers; `ChainKeepGoing` models 2-stage pipelines with up to 3 records; `TemplateRecursion` exhaustively models all `4^3 = 64` variable graphs over 3 variables with `max_depth \in 1..3`; `StreamBatchEquivalence` exhaustively models all binary byte strings (`{data, sep}`) up to length 5 with both `--no-newline` settings.
- **Outside the models:** OS filesystem directory `fsync` durability after `rename`, Windows open-file rename semantics, symlink-following attacks on `File::create` (flagged separately in the review), multi-placeholder template expansion blowup, and non-deterministic `@` helpers inside `--recursive`.

## Rerun

```sh
./scripts/verify-tla.sh
```
