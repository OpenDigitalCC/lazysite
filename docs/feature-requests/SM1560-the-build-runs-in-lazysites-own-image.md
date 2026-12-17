---
id: SM1560
title: "SM1560: the build runs in lazysite's own image on the container host"
subtitle: "The suite, gate, coverage, bench and soak run inside a lazysite build image on aidev-ctr-1, so a new tool is a Dockerfile line, not a machine remake."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.14)."
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): 'start the build image now'; hps-tenant's container host, same day"
area: tests
---

# Why

- **The cost of a change today.** lazysite's build ran on aidev-lzs-build-1 with its tools installed on the machine, and adding a script or a tool meant remaking the machine.
- **The owner's ruling (9 December 2026).** That is too dear. The tenant has a generic container host, aidev-ctr-1, with a `lazysite` user and its own rootless Docker, and nothing of lazysite's is installed on the host.

# What is asked

1. **A build image.** `tools/build-host/Dockerfile` holds every tool and Perl module the suite, gate, coverage, bench and soak use, derived from `debian/control`, the product image and the suite's own skip reasons. It also takes the tenant's two packages (pandoc-wrapper, libodoo-oom-perl) from a `debs/` directory.
2. **Built on the host.** `image-build` builds the image on aidev-ctr-1 as `lazysite` and keeps it in that daemon's store, on the kept data disk: `lazysite-build:<sha>` and `:current`. There is no registry, and nothing is built on ai-dev.
3. **The same contracts.** `tools/build-host/bin/` has `build-run`, `build-log`, `gate-run`, `cover-run` and `bench-capture`. They keep today's arguments and output lines and run the work inside the image. The docker smoke runs on the host.
4. **Kept current.** A lint fails when the suite gains a "not installed" skip reason that the image does not meet.
5. **Proved on the host.** The image is built there, and one whole-suite run there matches aidev-lzs-build-1's result before that machine is given back.
