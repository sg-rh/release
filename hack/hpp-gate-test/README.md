# WaitHppCsiHealthy regression harness

Scenario tests for the HPP pool readiness gate in
`ci-operator/step-registry/interop-tests/openshift-virtualization-upgrade-prep/interop-tests-openshift-virtualization-upgrade-prep-commands.sh`
(openshift/release#90387).

The gate is pure shell over `oc` output, so the tests stub `oc` with fixtures
and drive the real functions — `extract.sh` pulls them straight out of the step
script so the tests cannot drift from the code they check.

## Running

```sh
./extract.sh /path/to/interop-tests-openshift-virtualization-upgrade-prep-commands.sh
./run-tests.sh
```

Needs `bash` and `jq`. Works on bash 3.2 (macOS) and 5.x. `sleep` is stubbed to
advance `SECONDS` instead of real time, so the 600s timeout paths run instantly.

To show the pre-review revision fails the cases raised in review:

```sh
./compare-old.sh 23bc268
```

## Files

| file             | purpose                                                      |
| ---------------- | ------------------------------------------------------------ |
| `extract.sh`     | pulls `Retry` and the `Hpp__*` block out of the step script    |
| `fake-oc.sh`     | `oc` stub driven by JSON fixtures under `$STATE_DIR`           |
| `run-tests.sh`   | 22 assertions across 9 scenarios                               |
| `compare-old.sh` | runs the review cases against both revisions, side by side     |

## Scenarios

1. **The observed defect** — CSI DaemonSet pods on three nodes, only two pool
   deployments, and `.status.storagePoolStatuses` reporting a healthy-looking
   `2/2`. Must block and name the uncovered node.
2. A declared pool with no deployments at all.
3. **Stale rollout** — `status.replicas` 2 vs `updatedReplicas` 1: an old
   replica supplies the ready and available counts while the new one is not up.
4. A pool that disappears mid-prep and returns.
5. A pool that never attaches its volume.
6. **Read failures** — operator probe, CR probe, deployment list and pod list
   each failing. Must block, never skip.
7. No live CSI pod, so the expected set cannot be established. Must block.
8. Happy path.
9. Confirmed absence (no operator / no CR / no pvcTemplate pool) still skips.

## Fixture notes

The deployment fixtures mirror what the operator actually builds, because the
gate reads both:

- label `kubevirt.io.hostpath-provisioner/storagePool` identifies the pool
- a required `nodeAffinity` on `kubernetes.io/hostname` pins it to its node

The CSI pod fixtures carry an `ownerReferences` entry for the
`hostpath-provisioner-csi` DaemonSet, matching the `IsControlledBy` filter in
the operator's `getNodesByDaemonSet`.
