---
id: SM1556
title: "SM1556: the deb installs and serves on a clean VM"
subtitle: "SM1551 part 3: build the deb, install it on a fresh lab VM, and fetch a page, a static file and an API answer."
brand: plain
standard-margins: true
status: candidate
status-note: "the container version is built on this branch, under the owner's ruling of 9 December 2026 (a fresh debian:13 container now, a short-lived VM later); the VM half and the nightly wiring are to follow"
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
---

# Why

The docker image as shipped now has its smoke test (SM1547). The deb is the other shipped shape, and today nothing installs it on a machine that has never seen lazysite.

# What is asked

1. **The run.** `tools/build-deb.sh` builds the package from the commit. A fresh Debian 13 VM on the HPS lab (podman-host flavour, through lab-op) installs it with `apt`, which pulls the dependencies it declares, and sets up one site the way the install guide says.
2. **The check.** From the VM, it fetches a page, a static file and an API answer. It also checks that `apt remove` leaves the site's own files in place.
3. **Cleanup.** The VM is destroyed at the end, pass or fail.
4. **When.** Nightly, and before each release cut. It respects the lab's quiet hours (as `tools/suite-lab.sh` does) and reports "lab not available" rather than failing when the lab is out.
5. **Report.** One line, `deb smoke: PASS|FAIL`, with the step that failed. The result is recorded in the test history.
