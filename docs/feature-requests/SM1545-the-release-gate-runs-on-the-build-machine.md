---
id: SM1545
title: "SM1545: the release gate runs on the build machine, and ai-dev keeps only the build"
subtitle: "The gate's suite and bench run on aidev-lzs-build-1; ai-dev fetches the receipt, checks it is for the commit and tree it builds, and builds and publishes as before."
brand: plain
standard-margins: true
status: partial
raised: 2026-12-04
raised-by: "the release manager, 4 December 2026 (chat): can a HPS host be used for builds"
area: release
status-note: "Built on the ai-dev side, held for review: tools/gate-remote.sh, the receipt check in release.sh build, and the per-host bench baselines. PARTIAL: the build-machine script gate-run is written (tmp/build-node/gate-run, outside the repository) and awaits installation by hps-tenant into /opt/lazysite/bin, and the build machine's own bench baselines are captured once on a quiet machine (the command is in docs/development.md); until both are done a remote gate cannot pass. The release manager ruled on 7 December 2026: the certified cut's coverage runs there too, the gate keeps no ai-dev limits there, and gate-main.sh stays, the choice between the two being the release manager's, never a script's fallback."
---

# What was seen

The 0.17.12 gate on 4 December 2026 took five runs on ai-dev:

- a stage disk 55 MB short;
- a one-off hang in `t/unit/dav/33` (n979);
- three benchmark refusals while other sessions held ai-dev's load at 9–25.

On that host, v0.17.11 and main measured the same, and both went over the `manager/cgi` CPU limit. The suite itself already runs on the build machine (`aidev-lzs-build-1`, 6 CPU, its own disk, no other tenant) in about 75 minutes, as build-run does for dev branches (ruling 367).

# What is asked

1. **`tools/gate-remote.sh`**, beside `gate-main.sh`:
   - bundles the commit to gate;
   - pushes it to the build machine;
   - runs the gate there;
   - waits;
   - fetches the receipt, the suite-pass record and the log;
   - writes them where `release.sh build` reads them.
2. **The receipt is checked, not trusted.** It must name the commit SHA, the tree hash, the version and the channel that `build` is about to use, and the build refuses one that does not. The remote run writes the release material from the same `release-material.pl` at the same commit, so the tree it gated is the tree built.
3. **Bench baselines per host.** The build machine gets its own baseline, captured there once, on a quiet machine. A figure is compared only with a baseline from the same host. ai-dev's baseline stays for a gate run there.
4. **Build and publish stay on ai-dev.** They are light, and they hold the signing and push path.
5. **`gate-main.sh` remains** for when the build machine is down. Which one runs is a choice, never a fallback the script makes on its own.

# Needs

- A build-machine script (in the build-scripts archive, installed by hps-tenant) that runs `release.sh gate VERSION --commit SHA` in a checkout of the bundle, under the build user's own umask (n977 removed the umask dependence).
- The dispatcher calls as build-run uses them (push, async run, wait).

# Open

- Is coverage, for a certified cut, also to run there? It is the longest step. Settled 7 December 2026: yes, as part of the remote gate, when the gate would run it.
