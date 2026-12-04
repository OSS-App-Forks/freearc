# Logs

These are the logs behind the [modernization report](../README.md). The scripts that wrote them are described in [../harness/README.md](../harness/README.md).

They were normalised the same way as the scripts: home-directory paths are shortened to `~`, and the port's working name is `port` (for example `port(debian) vs ref32` in cmp-arcs.log). The `--no-cache` build log is an excerpt, and its header says what was left out. Nothing else in the logs was changed.

## Final run

The final run checked the committed tree. It used a `git archive` export of tree `4050237` (the tree of commit `c3f60a2`), which [final-verify.sh](../harness/final-verify.sh) built and tested. The script's own output, [final-verify.out](final-verify.out), ends with a summary. The step logs are in [final](final). The `--no-cache` build and the MinGW check ran separately, on the same export.

| Log | Written by | What it shows | Report |
|---|---|---|---|
| [final-verify.out](final-verify.out) | final-verify.sh | the run's output: step times and exit codes, `GNU_STACK`, image binaries vs the separate build, and the summary | §2.3, §7.1 |
| [docker-final.log](final/docker-final.log), [docker-final-ubuntu.log](final/docker-final-ubuntu.log) | docker-test.sh | the Docker builds for Debian 13 and Ubuntu 24.04, including the build-stage self-test; the runtime tests as root and as uid 4242 | §2.3, §3.1 |
| [nocache-build-excerpt.log](final/nocache-build-excerpt.log) | `docker build --no-cache` | the build with fresh downloads, including the GHC and p7zip sha256 checks | §2.3 |
| [tc-build.log](final/tc-build.log) | final-verify.sh | the toolchain image | §2.3 |
| [dev-build.log](final/dev-build.log) | dev-build.sh | the separate build of the same tree | §2.3 |
| [smoke-all.log](final/smoke-all.log) | smoke-all.sh | the 9 smoke-test sections | §2.3 |
| [det2.log](final/det2.log) | det2.sh | determinism under malloc perturbation | §2.3 |
| [verify3.log](final/verify3.log) | verify3.sh | fazip under ASan + UBSan: round trips, corrupted streams, perturbation | §2.3, §7.2 |
| [x4verify.log](final/x4verify.log) | x4verify.sh | the 4x4 suite | §2.3, §6 |
| [final-checks.log](final/final-checks.log) | final-checks.sh | unarc fuzzing under ASan + UBSan, seed 14 | §2.3, §7.2 |
| [mx-final.log](final/mx-final.log), [mx-final-ubuntu.log](final/mx-final-ubuntu.log), [mx-final-user.log](final/mx-final-user.log) | mx-run.sh | the matrix on Debian, on Ubuntu, and as an unprivileged user without a home directory | §2.1, §2.3 |
| [mx-final-extra.log](final/mx-final-extra.log) | mx-extra.sh | the valid form of the PPMd case, `-mppmd:16:192mb` | §2.1 |
| [cmp-arcs.log](final/cmp-arcs.log) | cmp-arcs.sh | archive bytes vs the 32-bit reference, and Debian vs Ubuntu | §2.2, §2.3 |
| [ref-compare.log](final/ref-compare.log) | ref-compare-run.sh | the reference comparison | §2.2, §7.3 |
| [cmp](final/cmp) | ref-compare.sh | the comparison's step logs: `produce32` and `produce64`; `consume-D-E`, in which build D decodes build E's output; and `compare` | §2.2, §7.3 |
| [mingw-check2.log](final/mingw-check2.log) | mingw-check2.sh | the Windows-only code, original vs port | §7.4 |

## 32-bit reference

The reference's matrix was run once, in `freearc-ref32`, before the final run. cmp-arcs.sh compares the final run's archives with the archives from that run.

| Log | Written by | What it shows | Report |
|---|---|---|---|
| [mx-ref-full.log](ref32/mx-ref-full.log) | `mx-run.sh ref full` | the matrix: 59 of 62 cases pass | §2.1 |
| [mx-ref-full-extra.log](ref32/mx-ref-full-extra.log) | `mx-extra.sh ref full "-mppmd:16:192mb"` | the valid PPMd case passes | §2.1 |
