#!/usr/bin/env bash
# Fake `oc`, driven by files under $STATE_DIR. Command substitutions run in
# subshells, so the poll counter lives in a file rather than a variable.
#
# Failure flags are deliberately distinct from absence flags, because telling
# those two apart is part of what is under test:
#   no-operator / no-hpp-cr   -> resource genuinely absent (exit 0, no output)
#   *-read-fail / *-fail      -> the read itself fails (exit 1)

oc() {
    local joined="$*"

    case "${joined}" in
        *"rollout restart"*|*"rollout status"*)
            printf '%s\n' "${joined}" >> "${STATE_DIR}/rollouts.log"
            return 0
            ;;
    esac

    # Hpp__ResourceState: oc get <kind> <name> ... --ignore-not-found -o name
    if [[ "${joined}" == *"--ignore-not-found"* ]]; then
        if [[ "${joined}" == *"deployment hostpath-provisioner-operator"* ]]; then
            [[ -e "${STATE_DIR}/operator-read-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
            [[ -e "${STATE_DIR}/no-operator" ]] && return 0
            printf 'deployment.apps/hostpath-provisioner-operator\n'
            return 0
        fi
        if [[ "${joined}" == *"hostpathprovisioner hostpath-provisioner"* ]]; then
            [[ -e "${STATE_DIR}/hpp-read-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
            [[ -e "${STATE_DIR}/no-hpp-cr" ]] && return 0
            printf 'hostpathprovisioner/hostpath-provisioner\n'
            return 0
        fi
        return 0
    fi

    if [[ "${joined}" == *"get deployment"* && "${joined}" == *"-o json"* ]]; then
        local n=0
        [[ -s "${STATE_DIR}/counter" ]] && n="$(cat "${STATE_DIR}/counter")"
        n=$(( n + 1 )); printf '%s' "${n}" > "${STATE_DIR}/counter"
        tick "${n}"
        [[ -e "${STATE_DIR}/deployments-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
        cat "${STATE_DIR}/deployments.json"
        return 0
    fi

    if [[ "${joined}" == *"get pods"* && "${joined}" == *"-o json"* ]]; then
        [[ -e "${STATE_DIR}/pods-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
        cat "${STATE_DIR}/pods.json"
        return 0
    fi

    if [[ "${joined}" == *"get hostpathprovisioner hostpath-provisioner"* && "${joined}" == *"-o json"* ]]; then
        [[ -e "${STATE_DIR}/hpp-read-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
        cat "${STATE_DIR}/hpp.json"
        return 0
    fi

    # Bare presence probes, as the pre-fix code issued them (no
    # --ignore-not-found). Kept so the old revision can be run against the same
    # scenarios to show which ones it gets wrong.
    if [[ "${joined}" == *"get deployment hostpath-provisioner-operator"* ]]; then
        [[ -e "${STATE_DIR}/operator-read-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
        [[ -e "${STATE_DIR}/no-operator" ]] && { printf 'fake-oc: not found\n' >&2; return 1; }
        printf 'deployment.apps/hostpath-provisioner-operator\n'
        return 0
    fi
    if [[ "${joined}" == *"get hostpathprovisioner hostpath-provisioner"* ]]; then
        [[ -e "${STATE_DIR}/hpp-read-fail" ]] && { printf 'fake-oc: api error\n' >&2; return 1; }
        [[ -e "${STATE_DIR}/no-hpp-cr" ]] && { printf 'fake-oc: not found\n' >&2; return 1; }
        printf 'hostpathprovisioner/hostpath-provisioner\n'
        return 0
    fi

    # Anything else (diagnostics collection) succeeds with a marker line.
    printf 'fake-oc output for: %s\n' "${joined}"
    return 0
}

# Advance the shell clock instead of sleeping, so timeout paths run instantly.
sleep() { SECONDS=$(( SECONDS + ${1} )); }
