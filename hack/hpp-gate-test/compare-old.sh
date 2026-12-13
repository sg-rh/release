#!/usr/bin/env bash
# Run the three cases chai-bot raised against the pre-review revision (23bc268)
# to show each one is a real regression test: the old gate passes (exit 0) where
# it should block.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="/Users/sgill/lpt/release"
REV="${1:-23bc268}"
SRC="ci-operator/step-registry/interop-tests/openshift-virtualization-upgrade-prep/interop-tests-openshift-virtualization-upgrade-prep-commands.sh"

git -C "${REPO}" show "${REV}:${SRC}" > "${HERE}/old-src.sh"
{
    sed -n "$(grep -n '^Retry() {' "${HERE}/old-src.sh" | cut -d: -f1),/^}/p" "${HERE}/old-src.sh"
    sed -n "$(grep -n '^# Names of the hpp-pool-\* deployments currently present' "${HERE}/old-src.sh" | cut -d: -f1),$(( $(grep -n '^# Wait for HCO to report Available' "${HERE}/old-src.sh" | cut -d: -f1) - 2 ))p" "${HERE}/old-src.sh"
} > "${HERE}/old-functions.sh"
bash -n "${HERE}/old-functions.sh" || exit 1

PoolDeploy() {
    jq -nc --arg name "$1" --arg node "$2" --arg pool "${3:-local-hpp}" \
        --argjson gen "${4:-2}" --argjson obs "${5:-2}" --argjson rep "${6:-1}" \
        --argjson srep "${7:-1}" --argjson upd "${8:-1}" --argjson rdy "${9:-1}" \
        --argjson avl "${10:-1}" --argjson unav "${11:-0}" '
        {metadata:{name:$name,generation:$gen,labels:{"k8s-app":"hostpath-provisioner",
            "kubevirt.io.hostpath-provisioner/storagePool":$pool}},
         spec:{replicas:$rep,template:{spec:{affinity:{nodeAffinity:{
            requiredDuringSchedulingIgnoredDuringExecution:{nodeSelectorTerms:[
                {matchExpressions:[{key:"kubernetes.io/hostname",operator:"In",values:[$node]}]}]}}}}}},
         status:{observedGeneration:$obs,replicas:$srep,updatedReplicas:$upd,
            readyReplicas:$rdy,availableReplicas:$avl,unavailableReplicas:$unav}}'
}
CsiPod() { jq -nc --arg n "$1" --arg node "$2" '{metadata:{name:$n,ownerReferences:[{kind:"DaemonSet",name:"hostpath-provisioner-csi"}]},spec:{nodeName:$node}}'; }
Items() { local i; i="$(printf '%s,' "$@")"; printf '{"items":[%s]}' "${i%,}"; }

Run() { # functions-file
    (
        set -euxo pipefail; shopt -s inherit_errexit 2>/dev/null || true
        source "${HERE}/fake-oc.sh"; source "${STATE_DIR}/tickimpl"; source "$1"
        WaitHppCsiHealthy
    ) > "${STATE_DIR}/out.log" 2>&1
}
New() {
    STATE_DIR="$(mktemp -d)"; export STATE_DIR
    ARTIFACT_DIR="$(mktemp -d)"; export ARTIFACT_DIR
    printf 'tick() { :; }\n' > "${STATE_DIR}/tickimpl"
    Items "$(CsiPod a node1)" "$(CsiPod b node2)" "$(CsiPod c node3)" > "${STATE_DIR}/pods.json"
    Items > "${STATE_DIR}/deployments.json"
    printf '%s' '{"spec":{"storagePools":[{"name":"local","pvcTemplate":{}}]},"status":{}}' > "${STATE_DIR}/hpp.json"
}
Report() { # label
    local old new
    Run "${HERE}/old-functions.sh"; old=$?
    Run "${HERE}/functions.sh";     new=$?
    printf '  %-58s old=%s  new=%s  %s\n' "$1" "${old}" "${new}" \
        "$( [[ "${old}" == 0 && "${new}" == 1 ]] && echo 'REGRESSION CAUGHT' || echo 'CHECK' )"
}

echo "=== pre-review ${REV} vs working tree (0 = gate passed, 1 = gate blocked) ==="

New
Items "$(PoolDeploy hpp-pool-local-node1 node1)" "$(PoolDeploy hpp-pool-local-node2 node2)" > "${STATE_DIR}/deployments.json"
printf '%s' '{"spec":{"storagePools":[{"name":"local","pvcTemplate":{}}]},"status":{"storagePoolStatuses":[{"name":"local","phase":"Ready","desiredReady":2,"currentReady":2}]}}' > "${STATE_DIR}/hpp.json"
Report "1: third pool missing, status reports a healthy 2/2"

New
Items "$(PoolDeploy hpp-pool-local-node1 node1 local-hpp 5 5 1 2 1 1 1 0)" \
      "$(PoolDeploy hpp-pool-local-node2 node2)" "$(PoolDeploy hpp-pool-local-node3 node3)" > "${STATE_DIR}/deployments.json"
Report "3: old replica supplies readiness, new one not up"

New; touch "${STATE_DIR}/hpp-read-fail"
Report "2a: HostPathProvisioner read fails"

New; touch "${STATE_DIR}/operator-read-fail"
Report "2b: operator presence read fails"
