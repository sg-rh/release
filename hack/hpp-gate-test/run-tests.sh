#!/usr/bin/env bash
# Scenario tests for WaitHppCsiHealthy in
# ci-operator/step-registry/interop-tests/openshift-virtualization-upgrade-prep/
#   interop-tests-openshift-virtualization-upgrade-prep-commands.sh
#
# Usage:  ./extract.sh && ./run-tests.sh
# Needs bash and jq. Works on bash 3.2 (macOS) and 5.x.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PASS=0; FAIL=0

# --- fixtures ---------------------------------------------------------------

# A pool deployment as the HPP operator builds it: labelled with its storage
# pool and pinned to one node by a required nodeAffinity on the hostname.
PoolDeploy() { # name node [pool] [gen] [obsGen] [specReplicas] [statusReplicas] [updated] [ready] [avail] [unavail]
    jq -nc --arg name "$1" --arg node "$2" --arg pool "${3:-local-hpp}" \
        --argjson gen "${4:-2}" --argjson obs "${5:-2}" --argjson rep "${6:-1}" \
        --argjson srep "${7:-1}" --argjson upd "${8:-1}" --argjson rdy "${9:-1}" \
        --argjson avl "${10:-1}" --argjson unav "${11:-0}" '
        {metadata:{name:$name,uid:("uid-"+$name),generation:$gen,labels:{
            "k8s-app":"hostpath-provisioner",
            "kubevirt.io.hostpath-provisioner/storagePool":$pool}},
         spec:{replicas:$rep,template:{spec:{affinity:{nodeAffinity:{
            requiredDuringSchedulingIgnoredDuringExecution:{nodeSelectorTerms:[
                {matchExpressions:[{key:"kubernetes.io/hostname",operator:"In",values:[$node]}]}]}}}}}},
         status:{observedGeneration:$obs,replicas:$srep,updatedReplicas:$upd,
            readyReplicas:$rdy,availableReplicas:$avl,unavailableReplicas:$unav}}'
}
CsiPod() { # name node
    jq -nc --arg name "$1" --arg node "$2" '
        {metadata:{name:$name,ownerReferences:[
            {kind:"DaemonSet",name:"hostpath-provisioner-csi"}]},
         spec:{nodeName:$node}}'
}
Items() { local i; i="$(printf '%s,' "$@")"; printf '{"items":[%s]}' "${i%,}"; }
# Independent oracle for the operator's deployment label, so the tests do not
# check the gate's jq FNV-1a against itself.
HppLabel() {
    python3 -I -c '
import sys
n = sys.argv[1]
if len(n) + 4 <= 63:
    print(n + "-hpp")
else:
    h = 2166136261
    for b in n.encode():
        h ^= b
        h = (h * 16777619) & 0xffffffff
    print(n[:50] + "-" + format(h, "08x") + "-hpp")
' "$1"
}
ThreeCsiPods() {
    Items "$(CsiPod csi-a node1)" "$(CsiPod csi-b node2)" "$(CsiPod csi-c node3)"
}
# HPP CR declaring one pvcTemplate pool, with whatever status is passed in.
HppCr() {
    local status="${1:-}"; [[ -n "${status}" ]] || status='{}'
    printf '{"spec":{"storagePools":[{"name":"local","path":"/var/hpvolumes","pvcTemplate":{"accessModes":["ReadWriteOnce"]}}]},"status":%s}' "${status}"
}
PoolStatus() { printf '{"storagePoolStatuses":[{"name":"local","phase":"%s","desiredReady":%s,"currentReady":%s}]}' "$1" "$2" "$3"; }

# --- assertions -------------------------------------------------------------

Check() {
    local desc="$1" want="$2" got="$3"
    if [[ "${want}" == "${got}" ]]; then
        printf '  PASS  %s\n' "${desc}"; PASS=$(( PASS + 1 ))
    else
        printf '  FAIL  %s (want exit %s, got %s)\n' "${desc}" "${want}" "${got}"; FAIL=$(( FAIL + 1 ))
        grep -v '^+' "${STATE_DIR}/out.log" 2>/dev/null | tail -15 | sed 's/^/        | /'
    fi
}
Assert() {
    if (( $2 == 0 )); then printf '  PASS  %s\n' "$1"; PASS=$(( PASS + 1 ))
    else printf '  FAIL  %s\n' "$1"; FAIL=$(( FAIL + 1 )); fi
}
InLog()  { grep -q -- "$1" "${STATE_DIR}/out.log"; }
InDiag() { grep -q -- "$1" "${ARTIFACT_DIR}/hpp-pool-deployments-stuck.txt" 2>/dev/null; }

NewScenario() {
    STATE_DIR="$(mktemp -d)"; export STATE_DIR
    ARTIFACT_DIR="$(mktemp -d)"; export ARTIFACT_DIR
    : > "${STATE_DIR}/rollouts.log"
    printf 'tick() { :; }\n' > "${STATE_DIR}/tickimpl"
    ThreeCsiPods > "${STATE_DIR}/pods.json"
    HppCr > "${STATE_DIR}/hpp.json"
    Items > "${STATE_DIR}/deployments.json"
}

Invoke() {
    (
        set -euxo pipefail; shopt -s inherit_errexit 2>/dev/null || true
        source "${HERE}/fake-oc.sh"
        source "${STATE_DIR}/tickimpl"
        source "${FUNCS:-${HERE}/functions.sh}"
        WaitHppCsiHealthy
    ) > "${STATE_DIR}/out.log" 2>&1
}

echo "=== WaitHppCsiHealthy scenario tests ==="

###############################################################################
echo; echo "1. The observed defect: CSI runs on three nodes, only two pools exist"
echo "   (and HPP reports a healthy-looking 2/2, because desiredReady is len(deployments))"
NewScenario
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    > "${STATE_DIR}/deployments.json"
HppCr "$(PoolStatus Ready 2 2)" > "${STATE_DIR}/hpp.json"
Invoke; Check "a missing pool blocks the gate despite a 2/2 pool status" 1 "$?"
InDiag 'no deployment on node(s): node3'; Assert "diagnostics name the uncovered node" $?
InDiag 'volumeattachments'; Assert "diagnostics include volumeattachments" $?

###############################################################################
echo; echo "2. A whole declared pool has no deployments at all"
NewScenario
Items > "${STATE_DIR}/deployments.json"
Invoke; Check "zero pool deployments blocks the gate" 1 "$?"
InDiag 'declared pool local has no deployment at all'; Assert "diagnostics name the missing pool" $?

###############################################################################
echo; echo "3. A pre-restart replica supplies readiness while the new one is not up"
NewScenario
STALE="$(Items "$(PoolDeploy hpp-pool-local-node1 node1 local-hpp 3 3 1 2 1 1 1 0)" \
               "$(PoolDeploy hpp-pool-local-node2 node2 local-hpp 3 3)" "$(PoolDeploy hpp-pool-local-node3 node3 local-hpp 3 3)")"
DONE="$(Items "$(PoolDeploy hpp-pool-local-node1 node1 local-hpp 3 3)" \
              "$(PoolDeploy hpp-pool-local-node2 node2 local-hpp 3 3)" "$(PoolDeploy hpp-pool-local-node3 node3 local-hpp 3 3)")"
# Seed at the pre-restart generation so the baseline is taken correctly;
# the tick states below are the post-restart generation.
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
cat > "${STATE_DIR}/tickimpl" <<EOF
tick() {
    (( \$1 == 1 )) && return 0   # pre-restart snapshot: leave the seed alone
    if (( \$1 <= 4 )); then printf '%s' '${STALE}' > "\${STATE_DIR}/deployments.json"
    else printf '%s' '${DONE}' > "\${STATE_DIR}/deployments.json"; fi
}
EOF
Invoke; Check "old replica does not satisfy the gate; passes once it is gone" 0 "$?"
InLog 'rollout incomplete'; Assert "the surviving old replica is reported" $?

###############################################################################
echo; echo "4. A pool disappears mid-prep and comes back"
NewScenario
ALL3="$(Items "$(PoolDeploy hpp-pool-local-node1 node1 local-hpp 3 3)" "$(PoolDeploy hpp-pool-local-node2 node2 local-hpp 3 3)" \
              "$(PoolDeploy hpp-pool-local-node3 node3 local-hpp 3 3)")"
GAP="$(Items "$(PoolDeploy hpp-pool-local-node1 node1 local-hpp 3 3)" "$(PoolDeploy hpp-pool-local-node2 node2 local-hpp 3 3)")"
# Seed at the pre-restart generation so the baseline is taken correctly;
# the tick states below are the post-restart generation.
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
cat > "${STATE_DIR}/tickimpl" <<EOF
tick() {
    (( \$1 == 1 )) && return 0   # pre-restart snapshot: leave the seed alone
    if (( \$1 >= 3 && \$1 <= 7 )); then printf '%s' '${GAP}' > "\${STATE_DIR}/deployments.json"
    else printf '%s' '${ALL3}' > "\${STATE_DIR}/deployments.json"; fi
}
EOF
Invoke; Check "passes once the pool returns" 0 "$?"
InLog 'no deployment on node(s): node3'; Assert "the gap holds the gate open" $?

###############################################################################
echo; echo "5. A pool never attaches its volume"
NewScenario
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3 local-hpp 2 2 1 1 1 0 0 1)" \
    > "${STATE_DIR}/deployments.json"
Invoke; Check "stuck pool stops prep" 1 "$?"
InDiag 'hpp-pool-local-node3 (rollout incomplete)'; Assert "diagnostics name the stuck deployment" $?
InDiag 'hpp pool pod descriptions'; Assert "diagnostics include pod descriptions" $?

###############################################################################
echo; echo "6. Read failures must block, never skip"
NewScenario; touch "${STATE_DIR}/operator-read-fail"
Invoke; Check "a failing operator-presence read stops prep instead of skipping" 1 "$?"

NewScenario; touch "${STATE_DIR}/hpp-read-fail"
Invoke; Check "a failing HostPathProvisioner read stops prep instead of skipping" 1 "$?"

NewScenario; touch "${STATE_DIR}/deployments-fail"
Invoke; Check "a failing deployment list stops prep instead of reading as no pools" 1 "$?"

NewScenario; touch "${STATE_DIR}/pods-fail"
Invoke; Check "a failing pod list stops prep instead of skipping the expectation" 1 "$?"

###############################################################################
echo; echo "7. The expected set cannot be established"
NewScenario
Items > "${STATE_DIR}/pods.json"
Items "$(PoolDeploy hpp-pool-local-node1 node1)" > "${STATE_DIR}/deployments.json"
Invoke; Check "no live CSI pod -> blocked rather than assumed complete" 1 "$?"
InDiag 'expected pool set cannot be established'; Assert "diagnostics explain why" $?

###############################################################################
echo; echo "8. Happy path: a PVC-backed pool set restarts and rolls out"
NewScenario
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
Invoke; Check "a complete, fully rolled out pool set passes" 0 "$?"
test "$(grep -c 'rollout restart deployment/hpp-pool-' "${STATE_DIR}/rollouts.log")" = 3
Assert "every pool deployment was actually restarted" $?
jq -e '[.items[] | select(.metadata.name | startswith("hpp-pool-")) | .metadata.generation] | all(. > 2)' \
    "${STATE_DIR}/deployments.json" >/dev/null
Assert "each generation advanced past its pre-restart baseline" $?

###############################################################################
echo; echo "10. A realistically large namespace"
echo "    (openshift-cnv is big enough that passing these documents as jq"
echo "     arguments fails with ARG_MAX, and xtrace copies every byte to the log)"
NewScenario
# Pad to several MB: macOS ARG_MAX is ~1MB, Linux ~2MB, so 4MB clears both.
PAD="$(jq -nr '[range(0;20000)] | map("x") | join("")')"   # 20 KB
{
    printf '{"items":['
    for n in node1 node2 node3; do
        PoolDeploy "hpp-pool-local-${n}" "${n}" | tr -d '\n'
        printf ','
    done
    for i in $(seq 1 200); do
        jq -nc --arg p "${PAD}" --arg i "$i" \
            '{metadata:{name:("filler-"+$i),annotations:{blob:$p}},spec:{},status:{}}'
        [[ "$i" == 200 ]] || printf ','
    done
    printf ']}'
} | tr -d '\n' > "${STATE_DIR}/deployments.json"
printf '  fixture size: %s bytes\n' "$(wc -c < "${STATE_DIR}/deployments.json" | tr -d ' ')"
Invoke; rc=$?
printf '  xtrace log for this scenario: %s lines / %s bytes\n' \
    "$(wc -l < "${STATE_DIR}/out.log" | tr -d ' ')" "$(wc -c < "${STATE_DIR}/out.log" | tr -d ' ')"
Check "a multi-megabyte namespace does not break the read" 0 "${rc}"
InLog 'Argument list too long'; if (( $? == 0 )); then
    printf '  FAIL  no ARG_MAX failure in the log\n'; FAIL=$(( FAIL + 1 ))
else
    printf '  PASS  no ARG_MAX failure in the log\n'; PASS=$(( PASS + 1 ))
fi

###############################################################################
echo; echo "11. A declared pool is missing but a stale group covers every node"
echo "    (the group count looks right; only name matching catches this)"
NewScenario
Items "$(PoolDeploy hpp-pool-old-node1 node1 old-hpp)" "$(PoolDeploy hpp-pool-old-node2 node2 old-hpp)" \
    "$(PoolDeploy hpp-pool-old-node3 node3 old-hpp)" > "${STATE_DIR}/deployments.json"
Invoke; Check "a stale group does not stand in for the declared pool" 1 "$?"
InDiag 'declared pool local has no deployment at all'; Assert "diagnostics name the declared pool" $?

###############################################################################
echo; echo "12. The rollout restart fails on an already-ready deployment"
echo "    (every other condition is satisfied on the old revision)"
NewScenario
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
touch "${STATE_DIR}/restart-fail"
Invoke; Check "a failed restart stops prep instead of passing on the old revision" 1 "$?"
InDiag 'could not restart HPP pool deployment'; Assert "diagnostics name the failed restart" $?

###############################################################################
echo; echo "13. Two long pool names sharing a 50-character prefix, both deployed"
echo "    (their hashes differ, so exact labels must tell them apart)"
NewScenario
LONG_A="$(printf 'pool-%055d-aaa' 1)"   # > 59 chars, so the label is truncated
LONG_B="$(printf 'pool-%055d-bbb' 1)"   # identical for the first 50 characters
LAB_A="$(HppLabel "${LONG_A}")"; LAB_B="$(HppLabel "${LONG_B}")"
test "${LAB_A}" != "${LAB_B}"; Assert "the oracle gives the two pools different labels" $?
printf '{"spec":{"storagePools":[{"name":"%s","pvcTemplate":{}},{"name":"%s","pvcTemplate":{}}]},"status":{}}' \
    "${LONG_A}" "${LONG_B}" > "${STATE_DIR}/hpp.json"
Items "$(PoolDeploy hpp-pool-a1 node1 "${LAB_A}")" "$(PoolDeploy hpp-pool-a2 node2 "${LAB_A}")" \
    "$(PoolDeploy hpp-pool-a3 node3 "${LAB_A}")" "$(PoolDeploy hpp-pool-b1 node1 "${LAB_B}")" \
    "$(PoolDeploy hpp-pool-b2 node2 "${LAB_B}")" "$(PoolDeploy hpp-pool-b3 node3 "${LAB_B}")" \
    > "${STATE_DIR}/deployments.json"
Invoke; Check "two correctly deployed long-named pools pass" 0 "$?"

###############################################################################
echo; echo "15. A stale group shares the prefix but not the hash"
echo "    (only one long pool is declared, so no ambiguity to fall back on)"
NewScenario
LONG_A="$(printf 'pool-%055d-aaa' 1)"
printf '{"spec":{"storagePools":[{"name":"%s","pvcTemplate":{}}]},"status":{}}' \
    "${LONG_A}" > "${STATE_DIR}/hpp.json"
STALE_LABEL="$(printf '%s' "${LONG_A}" | cut -c1-50)-deadbeef-hpp"
Items "$(PoolDeploy hpp-pool-s1 node1 "${STALE_LABEL}")" "$(PoolDeploy hpp-pool-s2 node2 "${STALE_LABEL}")" \
    "$(PoolDeploy hpp-pool-s3 node3 "${STALE_LABEL}")" > "${STATE_DIR}/deployments.json"
Invoke; Check "a stale group with the wrong hash does not satisfy the declared pool" 1 "$?"
InDiag 'has no deployment at all'; Assert "diagnostics name the unsatisfied pool" $?
###############################################################################
echo; echo "14. The preliminary rollout phase respects its budget"
echo "    (each remaining deployment must not get a fresh minimum wait)"
NewScenario
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" \
    "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
touch "${STATE_DIR}/slow-rollout"
Invoke; rc=$?
rolloutCalls="$(grep -c 'rollout status deployment/hpp-pool-' "${STATE_DIR}/rollouts.log")"
printf '  rollout status calls: %s (300s budget, 200s per call, 3 deployments)\n' "${rolloutCalls}"
test "${rolloutCalls}" -lt 3; Assert "the phase stops at the budget rather than waiting on all three" $?
Check "the readiness gate still decides the outcome" 0 "${rc}"
###############################################################################
echo; echo "9. Guards still short-circuit on confirmed absence"
NewScenario; touch "${STATE_DIR}/no-operator"
Invoke; Check "HPP operator absent -> skip" 0 "$?"

NewScenario; touch "${STATE_DIR}/no-hpp-cr"
Invoke; Check "HostPathProvisioner CR absent -> skip" 0 "$?"

NewScenario
printf '%s' '{"spec":{"storagePools":[{"name":"local","path":"/var/hpvolumes"}]},"status":{}}' \
    > "${STATE_DIR}/hpp.json"
Invoke; Check "pool without a pvcTemplate -> nothing to wait for" 0 "$?"

echo
printf '==== %d passed, %d failed ====\n' "${PASS}" "${FAIL}"
(( FAIL == 0 ))
