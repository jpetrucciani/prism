---------------------- MODULE StreamBatchEquivalence ----------------------
(*
 * Models and cross-checks prism's two record-framing engines for byte-for-byte
 * equivalence and live-pipe non-blocking behavior:
 *   - Batch path: split_records() + render_data() (src/main.rs:1324-1336, 1391-1414)
 *   - Streaming fast path: stream_records_to_writer() (src/main.rs:1132-1189)
 *
 * Input alphabet: {"a", "N"} where "a" stands for a non-separator byte and "N"
 * stands for the record separator ('\n' or '\0'). Every finite input of length
 * 0..MaxLen is checked with both noNewline = FALSE and noNewline = TRUE.
 *
 * Actions -> Rust code mapping:
 *   ReadNextRecord -> One loop iteration of stream_records_to_writer()
 *                     (src/main.rs:1144-1184): read_until(sep), pop trailing sep,
 *                     optional single-separator EOF peek (line 1157), emit record.
 *
 * Constants:
 *   MaxLen             -> Maximum byte length to enumerate exhaustively (e.g. 5)
 *   CheckSingleSepPeek -> TRUE = current src/main.rs:1157 (peeks fill_buf() when
 *                         idx == 0 /\ buf.is_empty()); FALSE = mutation removing peek
 *
 * Commands:
 *   everystate -workers auto tla/StreamBatchEquivalence.tla
 *   everystate -config tla/StreamBatchEquivalenceBrokenNoPeek.cfg tla/StreamBatchEquivalence.tla
 *   everystate -config tla/StreamBatchEquivalenceLivePipe.cfg tla/StreamBatchEquivalence.tla
 *)

EXTENDS Integers, Sequences

CONSTANTS
    MaxLen,
    CheckSingleSepPeek

VARIABLES
    input,         \* Seq of {"a", "N"}
    noNewline,     \* BOOLEAN (--no-newline)
    pos,           \* 1..Len(input)+1: cursor in input
    idx,           \* 0..: records emitted/seen so far
    emitted,       \* BOOLEAN: whether at least one record was written
    outBytes,      \* Seq of {"a", "N"} produced by streaming fast path
    peekedPastSep, \* BOOLEAN: TRUE if line 1157 called fill_buf() past a complete record
    done           \* BOOLEAN

vars == <<input, noNewline, pos, idx, emitted, outBytes, peekedPastSep, done>>

Alphabet == {"a", "N"}

AllInputs(n) == UNION { [1..k -> Alphabet] : k \in 0..n }

\* --- Batch reference oracle: split_records() + render_data() ---

\* Drop one trailing "N" if present (src/main.rs:1326-1328)
TrimOneTrailingSep(s) ==
    IF Len(s) > 0 /\ s[Len(s)] = "N"
    THEN SubSeq(s, 1, Len(s) - 1)
    ELSE s

\* Split non-empty trimmed bytes on "N" into sequence of records (src/main.rs:1329-1335)
RECURSIVE SplitOnSep(_, _, _)
SplitOnSep(s, i, cur) ==
    IF i > Len(s) THEN <<cur>>
    ELSE IF s[i] = "N" THEN <<cur>> \o SplitOnSep(s, i + 1, <<>>)
    ELSE SplitOnSep(s, i + 1, Append(cur, s[i]))

BatchSplitRecords(s) ==
    LET trimmed == TrimOneTrailingSep(s)
    IN IF Len(trimmed) = 0 THEN <<>>
       ELSE SplitOnSep(trimmed, 1, <<>>)

\* Join records with "N" and append final "N" unless noNewline (src/main.rs:1405-1413)
RECURSIVE JoinWithSep(_)
JoinWithSep(recs) ==
    IF Len(recs) = 0 THEN <<>>
    ELSE IF Len(recs) = 1 THEN recs[1]
    ELSE recs[1] \o <<"N">> \o JoinWithSep(SubSeq(recs, 2, Len(recs)))

BatchExpectedOutput(s, noNl) ==
    LET recs == BatchSplitRecords(s)
    IN IF Len(recs) = 0 THEN <<>>
       ELSE IF noNl THEN JoinWithSep(recs)
       ELSE JoinWithSep(recs) \o <<"N">>

\* --- Streaming fast path: stream_records_to_writer() (src/main.rs:1144-1184) ---

\* Find index of first "N" at or after start, or Len(s) if none
RECURSIVE ReadUntilEnd(_, _)
ReadUntilEnd(s, start) ==
    IF start > Len(s) THEN Len(s)
    ELSE IF s[start] = "N" THEN start
    ELSE ReadUntilEnd(s, start + 1)

Init ==
    /\ input \in AllInputs(MaxLen)
    /\ noNewline \in BOOLEAN
    /\ pos = 1
    /\ idx = 0
    /\ emitted = FALSE
    /\ outBytes = <<>>
    /\ peekedPastSep = FALSE
    /\ done = FALSE

ReadNextRecord ==
    /\ ~done
    /\ IF pos > Len(input) THEN
           /\ done' = TRUE
           /\ UNCHANGED <<pos, idx, emitted, outBytes, peekedPastSep>>
       ELSE
           LET endPos == ReadUntilEnd(input, pos)
               rawChunk == SubSeq(input, pos, endPos)
               buf == IF Len(rawChunk) > 0 /\ rawChunk[Len(rawChunk)] = "N"
                      THEN SubSeq(rawChunk, 1, Len(rawChunk) - 1)
                      ELSE rawChunk
               nextPos == endPos + 1
               atEofAfterChunk == nextPos > Len(input)
               didPeek == CheckSingleSepPeek /\ idx = 0 /\ Len(buf) = 0
           IN
           IF didPeek /\ atEofAfterChunk THEN
               \* src/main.rs:1157: single-separator input holds no records
               /\ pos' = nextPos
               /\ peekedPastSep' = TRUE
               /\ done' = TRUE
               /\ UNCHANGED <<idx, emitted, outBytes>>
           ELSE
               LET prefix == IF emitted /\ noNewline THEN <<"N">> ELSE <<>>
                   suffix == IF ~noNewline THEN <<"N">> ELSE <<>>
               IN
               /\ pos' = nextPos
               /\ idx' = idx + 1
               /\ emitted' = TRUE
               /\ outBytes' = outBytes \o prefix \o buf \o suffix
               /\ peekedPastSep' = (peekedPastSep \/ didPeek)
               /\ UNCHANGED <<done>>
    /\ UNCHANGED <<input, noNewline>>

Next == ReadNextRecord

Spec == Init /\ [][Next]_vars

\* --- Invariants ---

TypeOK ==
    /\ noNewline \in BOOLEAN
    /\ pos \in 1..(Len(input) + 1)
    /\ idx \in 0..(MaxLen + 1)
    /\ emitted \in BOOLEAN
    /\ peekedPastSep \in BOOLEAN
    /\ done \in BOOLEAN

\* Promise 1: Streaming fast path produces byte-for-byte identical output to batch split+render.
StreamMatchesBatch ==
    done => (outBytes = BatchExpectedOutput(input, noNewline))

\* Promise 2 (live-pipe responsiveness): A complete separator-terminated record should never
\* require peeking ahead via fill_buf() (which blocks on live pipes like `tail -f`).
NoPeekPastCompleteRecord == ~peekedPastSep

=============================================================================
