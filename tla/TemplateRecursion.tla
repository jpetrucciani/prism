------------------------- MODULE TemplateRecursion -------------------------
(*
 * Models prism's recursive template expansion loop in render_template()
 * (src/main.rs:3187-3217).
 *
 * A template state is either:
 *   - "lit": completely resolved string containing NO "${" placeholders
 *   - v \in Vars: a template containing placeholder "${v}"
 *
 * The variable environment `env` maps each v \in Vars to either "lit" (resolved)
 * or another w \in Vars (next expansion target), covering all acyclic chains,
 * self-loops (A -> A), 2-cycles (A -> B -> A), and 3-cycles (A -> B -> C -> A).
 *
 * Actions -> Rust code mapping:
 *   ExpandStep -> One iteration of `for depth in 0..args.max_depth` in
 *                 render_template() (src/main.rs:3200-3215)
 *
 * Constants:
 *   CheckDepthAfterFixpoint = FALSE -> exact current src/main.rs:3205-3214
 *     (checks `depth + 1 == max_depth` BEFORE testing whether `next` still has "${")
 *   CheckDepthAfterFixpoint = TRUE  -> proposed fix: succeeds immediately once
 *     expansion reaches a placeholder-free result ("lit") within `max_depth` steps
 *   CheckSeenCycle          = TRUE  -> current `seen.insert(current)` cycle check
 *   CheckSeenCycle          = FALSE -> mutation-kill removing seen-set cycle check
 *
 * Commands:
 *   everystate -workers auto tla/TemplateRecursion.tla
 *   everystate -config tla/TemplateRecursionCurrent.cfg tla/TemplateRecursion.tla
 *   everystate -config tla/TemplateRecursionBrokenNoCycleCheck.cfg tla/TemplateRecursion.tla
 *)

EXTENDS Integers, FiniteSets

CONSTANTS
    Vars,                    \* e.g. {"A", "B", "C"}
    MaxDepthBound,           \* Check all maxDepth \in 1..MaxDepthBound
    CheckDepthAfterFixpoint, \* FALSE = current src/main.rs:3212; TRUE = fixed check
    CheckSeenCycle           \* TRUE = normal seen-set check; FALSE = mutation-kill

VARIABLES
    env,         \* [Vars -> Vars \cup {"lit"}]
    startNode,   \* Vars \cup {"lit"}
    maxDepth,    \* 1..MaxDepthBound
    current,     \* Vars \cup {"lit"}
    seen,        \* SUBSET (Vars \cup {"lit"})
    depth,       \* 0..MaxDepthBound
    status       \* {"running", "ok", "cycle", "depth_exceeded"}

vars == <<env, startNode, maxDepth, current, seen, depth, status>>

Nodes == Vars \cup {"lit"}

\* One expansion pass: template.expand(&current) (src/main.rs:3204)
Expand(node) ==
    IF node = "lit" THEN "lit" ELSE env[node]

\* Ground-truth step function: node after k expansions
RECURSIVE StepN(_, _)
StepN(node, k) ==
    IF k = 0 THEN node ELSE StepN(Expand(node), k - 1)

\* Ground-truth: does startNode resolve to "lit" in <= maxDepth expansions?
ResolvesWithinBound ==
    StepN(startNode, maxDepth) = "lit"

\* Ground-truth: does startNode stay in Vars forever (enters a cycle) AND repeat a state within maxDepth?
EntersCycle ==
    \A k \in 0..Cardinality(Vars) : StepN(startNode, k) # "lit"

Init ==
    /\ env \in [Vars -> Nodes]
    /\ startNode \in Nodes
    /\ maxDepth \in 1..MaxDepthBound
    /\ current = startNode
    /\ seen = {}
    /\ depth = 0
    /\ status = "running"

\* Models one iteration of `for depth in 0..args.max_depth` (src/main.rs:3200-3215)
ExpandStep ==
    /\ status = "running"
    /\ IF depth >= maxDepth THEN
           /\ status' = "depth_exceeded"
           /\ UNCHANGED <<current, seen, depth>>
       ELSE IF CheckSeenCycle /\ current \in seen THEN
           /\ status' = "cycle"
           /\ UNCHANGED <<current, seen, depth>>
       ELSE
           LET next == Expand(current)
               newSeen == seen \cup {current}
           IN
           IF next = current THEN
               /\ seen' = newSeen
               /\ status' = IF current # "lit" THEN "cycle" ELSE "ok"
               /\ UNCHANGED <<current, depth>>
           ELSE IF CheckDepthAfterFixpoint /\ next = "lit" THEN
               \* Proposed fix: if `next` has no "${", expansion is complete immediately!
               /\ seen' = newSeen
               /\ current' = next
               /\ depth' = depth + 1
               /\ status' = "ok"
           ELSE IF depth + 1 = maxDepth THEN
               /\ seen' = newSeen
               /\ current' = next
               /\ depth' = depth + 1
               /\ status' = IF CheckSeenCycle /\ CheckDepthAfterFixpoint /\ next \in newSeen
                            THEN "cycle"
                            ELSE "depth_exceeded"
           ELSE
               /\ seen' = newSeen
               /\ current' = next
               /\ depth' = depth + 1
               /\ UNCHANGED <<status>>
    /\ UNCHANGED <<env, startNode, maxDepth>>

Next == ExpandStep

Spec == Init /\ [][Next]_vars /\ WF_vars(ExpandStep)

\* --- Invariants & Liveness ---

TypeOK ==
    /\ env \in [Vars -> Nodes]
    /\ startNode \in Nodes
    /\ maxDepth \in 1..MaxDepthBound
    /\ current \in Nodes
    /\ seen \subseteq Nodes
    /\ depth \in 0..MaxDepthBound
    /\ status \in {"running", "ok", "cycle", "depth_exceeded"}

\* Promise 1: Any template that resolves to a literal in <= maxDepth expansions MUST succeed with "ok".
AcyclicWithinBoundSucceeds ==
    (status # "running" /\ ResolvesWithinBound) => (status = "ok" /\ current = "lit")

\* Promise 2: Any template requiring > maxDepth expansions (acyclic) MUST fail with "depth_exceeded".
AcyclicExceedingBoundErrors ==
    (status # "running" /\ ~ResolvesWithinBound /\ ~EntersCycle) => (status = "depth_exceeded")

\* Promise 3: Any cyclic template never returns "ok", and when maxDepth >= |Vars| it returns "cycle".
CycleNeverSucceedsAndDetected ==
    /\ (EntersCycle => status # "ok")
    /\ (status # "running" /\ EntersCycle /\ maxDepth >= Cardinality(Vars)) => (status = "cycle")

\* Liveness: Every expansion run eventually reaches a terminal status.
EventuallyTerminates == <>(status # "running")

=============================================================================
