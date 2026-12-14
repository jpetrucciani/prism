#!/usr/bin/env bash
set -euo pipefail

EVERYSTATE="${EVERYSTATE:-everystate}"
if ! command -v "${EVERYSTATE}" >/dev/null 2>&1; then
  EVERYSTATE="npx --yes everystate"
fi

run_pass() {
  local spec="$1"
  local cfg="${2:-}"
  echo "==> PASS check: ${spec} ${cfg}"
  if [[ -n ${cfg} ]]; then
    ${EVERYSTATE} -workers auto -config "${cfg}" "${spec}"
  else
    ${EVERYSTATE} -workers auto "${spec}"
  fi
}

run_expect_fail() {
  local expected_exit="$1"
  local cfg="$2"
  local spec="$3"
  echo "==> EXPECTED FAIL (exit ${expected_exit}): ${cfg} (${spec})"
  set +e
  ${EVERYSTATE} -config "${cfg}" "${spec}"
  local rc=$?
  set -e
  if [[ ${rc} -ne ${expected_exit} ]]; then
    echo "error: expected exit ${expected_exit} for ${cfg}, got ${rc}" >&2
    exit 1
  fi
}

# 1. Config & atomic output protocol
run_pass tla/ConfigAndAtomicOutput.tla
run_expect_fail 12 tla/ConfigAndAtomicOutputCurrent.cfg tla/ConfigAndAtomicOutput.tla
run_expect_fail 12 tla/ConfigAndAtomicOutputBrokenNoLock.cfg tla/ConfigAndAtomicOutput.tla
run_expect_fail 12 tla/ConfigAndAtomicOutputBrokenSharedTmp.cfg tla/ConfigAndAtomicOutput.tla

# 2. Chain --keep-going & file atomicity protocol
run_pass tla/ChainKeepGoing.tla
run_expect_fail 12 tla/ChainKeepGoingCurrent.cfg tla/ChainKeepGoing.tla
run_expect_fail 12 tla/ChainKeepGoingBrokenFileAtomicity.cfg tla/ChainKeepGoing.tla

# 3. Recursive template expansion & cycle/depth termination
run_pass tla/TemplateRecursion.tla
run_expect_fail 12 tla/TemplateRecursionCurrent.cfg tla/TemplateRecursion.tla
run_expect_fail 12 tla/TemplateRecursionBrokenNoCycleCheck.cfg tla/TemplateRecursion.tla

# 4. Streaming fast path vs batch record framing equivalence & live-pipe check
run_pass tla/StreamBatchEquivalence.tla
run_expect_fail 12 tla/StreamBatchEquivalenceBrokenNoPeek.cfg tla/StreamBatchEquivalence.tla
run_expect_fail 12 tla/StreamBatchEquivalenceLivePipe.cfg tla/StreamBatchEquivalence.tla

echo "All TLA+ checks and mutation-kill / current-bug reproductions passed."
