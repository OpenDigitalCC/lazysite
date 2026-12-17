---
title: "The newcomer path"
subtitle: "SM1580: what a newcomer finds today on the platform, the release and the first sign-in, what the code says about each, and the pages that give one true path from the README to a signed-in manager"
brand: plain
---

# Purpose and scope

This is a plan. It changes no code and runs no test beyond the lints that read this file and its index entry. It answers filing SM1580 (`docs/feature-requests/SM1580-a-newcomer-finds-the-platform-the-release-and-the-first-sign-in-in-the-docs.md`).

It holds:

- what a newcomer meets today, step by step, each gap with its place (section 2);
- how the first sign-in works, traced in the code (section 3);
- what the code, packaging and release tooling say about platforms and releases (section 4);
- the proposed path and the exact pages to add or change (section 5);
- how the claims in the docs are kept true (section 6);
- build order (section 7), risks (section 8), what I could not verify (section 9) and questions for the owner (section 10).

# How to read the references

- Paths are in the worktree `tmp/wt-sm1580`, branch `claude/sm1580-a-plan-for-the-newcomer-path`, taken from `main` at commit `efd8382aa`. Every `file:line` was checked by reading the line in that tree.
- "Not found" means I searched the tracked files and the thing is not there. "Not verified" means I could not check it, and says why.
- Names of files, lints and sections that do not exist yet are proposals and are marked new.
- No platform or release claim here comes from memory. Where the repo is silent I say so (section 9).

# 1. What the filing says, and where it needs a correction

The filing has three complaints and four asks. Reading them against the tree:

1. **No page names the platforms.** Confirmed. A search of the tracked `.md`, `.pl`, `.sh` and `.pm` files outside the tests and the changelog finds `macOS` only as a client of WebDAV (`README.md:42`, "Explorer/Finder mounts"; `starter/lazysite/templates/docs/features/configuration/webdav.md`) and as a word in `lib/Lazysite/Unsubscribe.pm` and `extensions/form-handler.pl`. No page says the engine runs, or does not run, on macOS or Windows.
2. **The Docker guide starts after the download.** Confirmed (`installers/docker/README.md:18`).
3. **The README's first sign-in paragraph contradicts itself.** Confirmed, and it is wider than the filing says. Section 2, step 6, lists four wrong statements, not one.

Corrections to the filing:

- Ask 4 names lint 144. Lint 144 (`t/lint/144-the-manual-names-commands-that-exist.t`) reads only the POD of `tools/lazysite-users.pl` against its dispatcher. It does not read the README or any guide. The lints that read the docs are 27 (paths; `t/lint/27-docs-reference-real-paths.t:49-55`), 138 (a retired verb named as an instruction; `t/lint/138-a-shipped-installer-names-a-command-that-exists.t:70-88`) and 113 (the download directory). None checks what a doc says a command does. Section 6 adds the checks that do.
- Ask 1 says "Docker Desktop on macOS and Windows among them". Nothing in the repo runs Docker Desktop. The only Docker run the repo describes is the build machine's rootless Docker on Linux (`docs/development.md:515`). Section 5.1 and question 1 deal with that.
- Ask 1 says "Debian or Ubuntu hosts". The debs are `Architecture: all` and depend on `perl` and Debian package names (`debian/control:12-13,19-24`), and the container's base is Debian trixie (`installers/docker/Dockerfile:10-12,21`). Ubuntu is named in `starter/lazysite/templates/docs/install.md:38` and `docs/reference/host-dependencies.md:21`, and one comment records an install of the deb in a clean Ubuntu 24.04 container (`tools/lazysite-server.pl:49`). No gate, lint or test in the tree runs on Ubuntu. Question 1 covers the wording.
- The filing says the stable is 0.17.2. The newest stable row of the gate log is 0.17.2 (`docs/releases/GATE-LOG.md:114`), and the files in `download/` are 0.17.2. `VERSION` says 0.17.14, an edge build (the last row of the gate log), and `NEXT_VERSION` says 0.17.15. So a newcomer who clones the repository reads a tree one stable behind its own edge. The docs must never carry a number (section 5.4).
- SM1579 (the checksum file) is a separate filing and not built: `SHA256SUMS` is named in no script (searched `*.sh`, `*.pl`). The text in this plan uses the `.sha256` file that exists (`tools/release.sh:1901`) and leaves the `SHA256SUMS` line to SM1579's build (section 7).

# 2. What a newcomer finds today

The newcomer is the site builder of the filing: they have heard of lazysite, they want to run a site in Docker, they developed on a Mac first.

**Step 1: the repository page, `README.md`.** The first command offered is a clone and the development server (`README.md:63-69`). It says nothing of the platform and nothing of the release. A clone is the tip of `main`, which carries the edge build (`VERSION` is 0.17.14, edge; the stable is 0.17.2). The README does not say the clone is not the stable.

- Gap G1: the quick start does not say which release it gives, or that the stable is somewhere else. Cite `README.md:63-69`.

**Step 2: the installation section.** It teaches the three verbs and says "You install lazysite on a host" (`README.md:84-98`). Where the host gets lazysite from is not said: "From an unpacked tarball" (`README.md:100`) starts after the tarball exists. The Docker pointer says "built locally from the release tarball; no registry image" (`README.md:108-109`) and does not say which tarball or where it is.

- Gap G2: no entry doc names `download/`. A search of `README.md`, `docs/INDEX.md`, `docs/OPERATOR.md`, `docs/USER.md`, `UPGRADE.md`, `starter/lazysite/templates/docs/install.md`, `installers/` and `website/` for `download/` finds nothing. The only page that describes the directory is `download/README.md` itself, which a newcomer finds only by browsing the tree.

**Step 3: the platform.** The README's Requirements are "Perl 5.10 or later; Apache or nginx with CGI support; Template Toolkit" (`README.md:179-184`). The install guide says "Apache 2.4 with CGI support and `FallbackResource` configuration" and "Debian / Ubuntu (or any Linux with the Perl modules below)" (`starter/lazysite/templates/docs/install.md:37-38`), and, 20 lines earlier, that nginx and any CGI server "should work" (`install.md:17-26`). The built-in server is "ideal for development, previews, and small internal or home use" (`install.md:22`) with no platform.

- Gap G3: two requirement lists that disagree (Apache required in one, nginx allowed in the other), and no operating system named in the README at all.
- Gap G4: nothing says the engine is not run directly on macOS, or that Docker is the way to try it there. The guide a Mac user reads, `installers/docker/README.md`, opens with what the container is (`:1-13`) and not what hosts can run it.

**Step 4: the Docker guide.** Its first step is `tar xzf lazysite-X.Y.Z.tar.gz` (`installers/docker/README.md:18`). The unpacked tree is the build context, so the image "holds exactly that release" (`:26-27`). The guide does not say where the tarball comes from, which version to take, that edge builds exist, or how to check the file.

- Gap G5: the guide starts from a file the reader does not have. It names no `download/`, no checksum and no Docker prerequisite.
- Gap G6: the guide's upgrade text says "Build the new release under a new tag" (`:224-226`) and never says which release is the one to pin. `download/README.md:10-12` says the directory holds "the current stable release, and only that", and that is the answer, but the guide does not point to it.

**Step 5: the download page.** `download/README.md` is the best page a newcomer can find: it says stable only, edge and beta absent (`:10-12`), lists the tarball, its checksum and four debs and the skill (`:14-20`), and gives `sha256sum -c lazysite-0.17.2.tar.gz.sha256` (`:33`). Two faults: the folder also holds `lazysite-odoo_0.17.2-1_all.deb` and the page does not list it (SM1579 asks for that), and most of the page is the cost of binaries in git (`:35-62`), not what the reader came for. It is not in any tarball (`.gitattributes:36`, `download/ export-ignore`), so a reader of an unpacked tarball never sees it.

- Gap G7: the page that answers "which release" is reachable only by browsing, and says nothing of Docker or Hestia.

**Step 6: the first sign-in, in the README.** `README.md:119-129` reads, in order:

1. "Create the first administrator with `setup-sysop`, which makes a NAMED account, puts it in the `sysops` group and issues a single-use registration link (so no password is handed over)." (`:119-121`). True of the code (section 3).
2. "A site may be deployed with no accounts at all - run this when the person is ready to collect the link." (`:121-122`). True (`tools/lazysite-users.pl:1884-1890`).
3. "puts it in the admin group, enables the manager in `lazysite.conf`, and prints a generated password if you don't supply one:" (`:123-124`). A sentence fragment left from an older text. Three claims, two wrong today: the group is `sysops` or the site's existing manager group, never named "admin" (`tools/lazysite-users.pl:1900-1908`), and no generated password is printed (section 3, item 5).
4. "(The HestiaCP deploy runs this for you on a fresh install and prints the password in its output.) Pass a password as a final argument to set your own." (`:128-129`). Two wrong statements. The Hestia deploy runs `setup-sysop` only when given `--sysop NAME`, and prints the claim link, not a password (`installers/hestia/lazysite-hestia-deploy.sh:30-31,319-321`; with no `--sysop` it prints how to run it, `:1235-1241`).

- Gap G8: the filing's one contradiction is four. Lines 123-124 and 128-129 are the old "generated password" text.
- Gap G9: the paragraph does not say what the person does with the link: open it, set a password, then go to `/manager`. The next paragraph (`:113-117`) sends the reader to `/manager` first, before an account exists.
- Gap G10: the install guide's "After installing on a server" (`install.md:263-271`) lists five steps, none of them making an account. The users tool's own POD says "or a generated password" (`tools/lazysite-users.pl:7156-7157`), the same stale claim.

**Step 7: the Docker first sign-in.** The guide's last command is `lazysite-sites sysop example NAME` (`installers/docker/README.md:23,59`), and the table says "a single-use link for that person to set a password" (`:59`, `:69`). It does not say the link is printed on the terminal, what it looks like, that it lasts 24 hours, or that the person then goes to `/manager` on the site's own host name.

- Gap G11: the last Docker command prints the thing a newcomer must act on, and the guide stops before it.

**Step 8: what the user sees when they skip the account.** A site with no account answers the manager "This site has no manager account yet. Create one from the command line with: lazysite-users.pl --docroot <docroot> setup-sysop --user <name>" (`lazysite-manager-api.pl:429-431`). The installer says the same (`install.pl:3946-3954`). So the product is right, and the docs are the part that lags.

# 3. How the first sign-in works, traced in the code

1. **The installer does not make an account.** `print_next_steps` prints "A fresh install has NO accounts - that is deliberate, not a missing step, and there is no default login" and the `setup-sysop --user <name>` command, "a single-use link for that person to set their own password" (`install.pl:3946-3954`). The container's `lazysite-sites add` runs the installer with `--domain` (`installers/docker/entrypoint.sh:340-344`).
2. **`setup-sysop` needs a name.** Without `--user` it dies with "setup-sysop needs a username" and says an empty site is fine (`tools/lazysite-users.pl:1884-1890`). Re-running it with another name makes another sysop (`:7033`).
3. **It issues a link by default.** `$link = 1 unless defined $pass && length $pass` (`:1895`). In the link branch it adds the account if absent with a throwaway secret, seeds and heals the manager group, joins the account to it, writes `manager: enabled` to the site's conf, blanks the credential and issues a claim (`:1912-1938`). The group is the first group already flagged `manager`, else the legacy `manager_groups` value, else `sysops` (`:1900-1908`).
4. **What it prints.** "Sysop account 'NAME' created in group 'sysops' - no password set." then "Send this single-use self-service link (expires in 24h)" and the link (`:1949-1953`). The lifetime is `$CLAIM_TTL`, 86 400 seconds (`:174`). The link is `/claim?u=NAME&c=TOKEN` (`:1614-1617`), made absolute from the site's `site_url` when the command line can resolve it. Where it cannot, the tool prints "PATH ONLY - prefix it with your site's address before sending" (`:1646-1654`). A site made with `--domain` has `site_url: ${REQUEST_SCHEME}://DOMAIN` (`install.pl:2787`), and the CLI fills `https` for `${REQUEST_SCHEME}` when none is set (`:1596`), so I expect a full `https://DOMAIN/claim?...` link for a Docker or tarball site (not run; section 9).
5. **The generated password cannot be reached.** The branch that makes one runs only when `$pass` is empty (`:1959-1965`), and `$link` is set to 1 whenever `$pass` is empty (`:1895`), so the link branch returns first (`:1955-1956`). The branch that prints "Password: ... (generated - save this now)" (`:1986-1998`) therefore runs only with a password the operator typed, and then `$generated` is 0. This is dead code today. The README, the POD (`:7156-7157`) and the tool's own help (`:7025-7033`, which is right) disagree because the README and the POD predate the change to link-by-default (SM659).
6. **The person redeems the link.** `/claim` is a page of the engine (`starter/lazysite/templates/system/claim.md`) that posts to `lazysite-auth.pl` (`lazysite-auth.pl:280-281`), which redeems the claim and sets the person's own password.
7. **The manager sign-in.** `/manager` needs a signed-in account in a group carrying the `ui` capability; a visitor with none is sent to `/login` (`starter/lazysite/templates/docs/manager.md:26-27,53-55`). The `sysops` group carries `ui` (`manager.md:26-28`). `setup-sysop` is the only way to the first access on a site with no operator (`manager.md:42-46`).
8. **The Hestia path.** `lazysite-hestia-deploy.sh USER DOMAIN --sysop NAME` runs `setup-sysop` once the health check passes and prints the claim link as a full `https://DOMAIN/claim?...` URL (`installers/hestia/lazysite-hestia-deploy.sh:30-31,294-304,319-321`).
9. **The container path.** `lazysite-sites sysop NAME USER` runs `lazysite-users.pl ... setup-sysop --user USER` as the site's user (`installers/docker/lazysite-sites:328-331`; dispatched at `:548`).

# 4. What the code and release tooling say

## 4.1 Platforms

| Platform | What backs it in the tree | What does not |
|---|---|---|
| A Debian host, from the debs | five packages, all `Architecture: all`; `lazysite-common` depends on `perl`, `libtemplate-perl`, `libtext-multimarkdown-perl` (`debian/control:12-24`); a glue package per web server and the Hestia package (`debian/control:71-80,102,132`) | the release the debs are tested on is not written in `debian/control`; the container's base is trixie and says "the release the `.deb`s target" (`installers/docker/Dockerfile:10-12`) |
| A Debian or Ubuntu host, from the tarball | `perl tools/lazysite-cli.pl provision ...` out of the tree (`install.md:120-130`); the apt line for dependencies "On Debian or Ubuntu" (`docs/reference/host-dependencies.md:21`) | any Ubuntu run in a gate (only the comment at `tools/lazysite-server.pl:49`) |
| HestiaCP | `installers/hestia/` (deploy script, runbook, templates), `lazysite-hestia` deb | which HestiaCP versions: not stated in the runbook or the package; not verified |
| Docker Compose | `installers/docker/` (Dockerfile on `debian:trixie-slim`, `compose.yaml`); a smoke script run by the build machine on rootless Docker (`docs/development.md:515`) | Docker Desktop on macOS or Windows, and any non-x86 host: no file names them and no run is recorded; not verified |
| macOS, directly | nothing | everything. The only report on file is the site builder's (SM1577's "What the report said" section), and its cause is not known |
| Windows, directly | nothing | everything |

The shipped installers refuse to run as root (`README.md:98`; the verbs run as the site user), and the container "belongs to one operator" (`installers/docker/README.md:9-14`). Both belong on the page, as facts a newcomer needs before choosing.

## 4.2 Releases

- A stable cut fills `download/`: the tarball and its `.sha256` (`tools/release.sh:1901`), every deb and the skill (`:1902-1904`), and a second commit that touches only `download/` (`:1887-1895`, `:1914-1915`). Lint 113 holds the folder to the newest stable row of the gate log (`t/lint/113-the-download-is-the-current-stable.t`) and the README of the folder to that one version (`:103`).
- The cut rewrites the old version number to the new one in `download/README.md` only (`tools/release.sh:1905-1906`). A version number written in any other doc is never updated by a cut. Section 5.4 follows from this.
- `download/` is `export-ignore`, so no tarball carries it (`.gitattributes:36`). A tarball is a `git archive` (`.gitattributes:20-24`), so the README, `docs/` and `installers/docker/README.md` are in it; `download/README.md` is not.
- The checksum is `HASH  lazysite-X.Y.Z.tar.gz`, one line (`download/lazysite-0.17.2.tar.gz.sha256`), so `sha256sum -c` run in the folder works. The debs and the skill have none until SM1579.
- Edge and beta cuts are not published in `download/` (`download/README.md:10-12`). A site's update channel defaults to `stable` (`install.pl:2789`).

# 5. The proposed path

A newcomer lands on `README.md`, because that is what the repository shows. Everything below is reached from it in one click, and nothing in it names a version number.

## 5.1 Where lazysite runs (new: `docs/PLATFORMS.md`)

One short page, written from the table in 4.1 and nothing else. Proposed sections:

1. **Pick one.** A table of the four ways to run a site, each with what it is for and its guide: Debian or Ubuntu host with the debs (`download/README.md`, `install.md`); a Debian-family host with the tarball (`install.md:120`); HestiaCP (`installers/hestia/INSTALL-RUNBOOK.md`); Docker Compose (`installers/docker/README.md`).
2. **What each needs.** Perl and the web server (one list, taken from `debian/control` and `docs/reference/host-dependencies.md`, replacing the two lists of G3); a Linux host; root for installing the package and the site's own user for the site (`README.md:98`).
3. **macOS and Windows.** One plain paragraph: running the engine directly on macOS is not supported; to try lazysite there, run it in Docker (the guide's first step needs a Linux container). Windows the same. The wording on Docker Desktop is question 1.
4. **The development server.** Said once: `perl tools/lazysite-server.pl` is for development on a host that runs the engine; it carries the same platform rule. Question 3.

Linked from: the README installation section (new first paragraph), `install.md` Requirements (which also loses its Apache-only line), `docs/IMPLEMENTOR.md` (its Requirements) and `docs/INDEX.md` (generated, section 7).

## 5.2 Which release to take, and where (`README.md`, `installers/docker/README.md`, `download/README.md`)

The one rule, stated the same way in every page: **take the stable release from `download/` in the repository; that folder holds one release, the newest stable, and it is the one to pin.**

- `README.md`, new "Which release" paragraph under Installation: the rule above; "a clone gives the development tip, which is newer than the stable and not for production" (G1); and a link to `download/README.md`. No number.
- `README.md` Quick start: one line added after the clone: "This is the development tip. For a stable release see Which release below."
- `installers/docker/README.md`, a new first section "Start from nothing" (section 5.3).
- `download/README.md`: one line at the top, "To run it in Docker, see `installers/docker/README.md` in the tarball; for the platforms, `docs/PLATFORMS.md`". Nothing else changes in this plan; SM1579 lists the odoo deb and the sums. The line carries no version, so lint 113's rule at `t/lint/113-the-download-is-the-current-stable.t:103` holds, and the release step's `sed` has nothing to rewrite in it.
- "Pin" is spelled out in the Docker guide: the tag is the release, set `LAZYSITE_IMAGE=lazysite:X.Y.Z` to the number in the file's name (`installers/docker/README.md:39,224-226`).

## 5.3 The Docker guide starts from nothing (`installers/docker/README.md`)

A new section above "Build and start", with the commands in this order; the existing block stays below it with its first line reworded from "tar xzf" to "unpack":

1. What you need: Docker with Compose, on a Linux host (and the platform note, 5.1).
2. Fetch the stable tarball and its `.sha256` from `download/` (the file names are in `download/README.md`).
3. Check it: `sha256sum -c lazysite-X.Y.Z.tar.gz.sha256`, run in the folder where both files are. Stop if it does not print `OK`. A host without `sha256sum` is told the equivalent in the page (not verified here, section 9).
4. Unpack, build, start, add a site, make the sysop (the existing five commands, `:18-23`).
5. **What the last command prints** (new, G11): the account and group, then a single-use link that lasts 24 hours (section 3, item 4). Open it, set a password, then go to `https://DOMAIN/manager` (`README.md:113-117` for why to go straight to `/manager`).
6. One sentence on the host name: the link and the proxy use the domain given to `add`; the site answers the `Host` it was added with (the guide's own words at `installers/docker/README.md:5-7,31-33`). Trying it on `localhost` over plain HTTP is not covered by anything in the repo I could verify; see section 9 and the risks.

## 5.4 The first sign-in says one thing (`README.md`, `install.md`, POD)

- `README.md:119-129` is replaced by one paragraph, in this order, each sentence taken from section 3:
  - what `setup-sysop` does: a NAMED account, in the `sysops` group (or the site's existing manager group), `manager: enabled`, a single-use link, no password handed over;
  - the command, once;
  - what the person does: open the link within 24 hours, set a password, go to `/manager`;
  - the Docker and Hestia forms, one line each (`lazysite-sites sysop NAME USER`; `lazysite-hestia-deploy.sh USER DOMAIN --sysop NAME`);
  - "a path only" link (`tools/lazysite-users.pl:1646-1654`): prefix it with the site's address.
- The sentence at `:119-122` stays; the fragment at `:123-124` and the parenthesis at `:128-129` go. The line "Pass a password as a final argument to set your own" stays in one sentence only if the owner wants the opt-out kept in the README (it exists, `tools/lazysite-users.pl:1892-1895`); my reading is to keep it, since scripted first runs use it.
- `install.md` "After installing on a server" (`:263-271`) gets a new first step "Create the first sysop", linking the README paragraph (G10).
- `tools/lazysite-users.pl:7156-7157` (POD): "or a generated password" becomes "or, when given a password, that password". It is the same stale claim; lint 144 reads this POD, so the sentence is held. This edit is in a `.pl` file but is POD only; question 4 asks.
- The dead generated-password branch (`:1959-1965`, `:1986-1998`) is code; it is not touched here (section 8, risk 5).

## 5.5 Exact list of pages

| Page | Change |
|---|---|
| `docs/PLATFORMS.md` | new: 5.1 |
| `README.md` | Quick start line; Installation first paragraph linking the platforms page; "Which release" paragraph; first sign-in paragraph replaced (5.4); the Requirements list pointed at the platforms page |
| `starter/lazysite/templates/docs/install.md` | Requirements reduced to a link plus the Debian package list; "After installing" step for the first sysop |
| `installers/docker/README.md` | "Start from nothing" section; first-sign-in lines after the build block (5.3) |
| `download/README.md` | one top line (5.2) |
| `docs/IMPLEMENTOR.md` | one line linking the platforms page next to its Requirements |
| `tools/lazysite-users.pl` | POD sentence at `:7156-7157` only (question 4) |
| `docs/INDEX.md` | regenerated by `tools/gen-doc-index.pl --write` |

# 6. How the claims stay true

## 6.1 What exists and what it covers

| Check | Covers | Does not cover |
|---|---|---|
| lint 27 | a repo path named in `README.md`, `docs/`, the starter docs (`t/lint/27-docs-reference-real-paths.t:49-55`) | `installers/docker/README.md`, `download/README.md`; any claim about behaviour |
| lint 138 | the retired verb `setup-manager` named as an instruction, in every tracked file not exempt (`t/lint/138-...t:70-88`) | any other wrong statement; a verb of `lazysite-sites` |
| lint 144 | the users tool's POD names only verbs the dispatcher has | the README and the guides |
| lint 113 | `download/` is the newest stable; its README names that version and no other (`:103`) | the entry docs |
| lint 110 | `docs/INDEX.md` equals the generator's output | |

None of these would have caught the README's four wrong sentences (G8) or the Docker guide's missing start.

## 6.2 New checks, each named by what it proves

Numbers are the next free on the branch at build time (the tree's highest is 1004).

1. **`the-entry-docs-reach-the-download-and-name-no-release.t`** (lint). Proves that `README.md`, `docs/PLATFORMS.md` and `installers/docker/README.md` each name `download/`, and that none of them carries a literal `N.N.N` version outside a fenced block of placeholders (`X.Y.Z`). It does so because a cut rewrites the version in `download/README.md` only (`tools/release.sh:1905-1906`); a number anywhere else is stale at the next cut.
2. **`the-first-sign-in-says-what-setup-sysop-does.t`** (lint). Reads `README.md`'s "First sign-in" section and the code, and proves: the group the README names equals the default in `cmd_setup_sysop` (`sysops`, read from the code, not typed in the test); the lifetime it names equals `$CLAIM_TTL / 3600` (`tools/lazysite-users.pl:174`); the section contains one paragraph about `setup-sysop`, and none of the phrases "generated password" or "admin group" while the generating branch is unreachable (a test that the branch is unreachable, by reading `$link = 1 unless` at `:1895`, so the lint fails the day the code changes and the text must be revisited). Its sabotage: restore the old sentence and the test fails.
3. **`the-docker-guide-names-only-verbs-the-tool-has.t`** (lint). Reads the `case` ladder of `installers/docker/lazysite-sites` (the `sysop)`, `create)`, `export)` lines at `:545-550`) and proves every `lazysite-sites VERB` in `installers/docker/README.md` and `README.md` is one of them, and that the guide's start section names `sysop`. Lint 138 reads `lazysite-users.pl` verbs only; this is the same idea for the second tool.
4. **`the-platforms-page-names-only-what-the-tree-ships.t`** (lint). Proves each way of running on `docs/PLATFORMS.md` has its artefact (`debian/control`, `installers/hestia/INSTALL-RUNBOOK.md`, `installers/docker/Dockerfile`), that the Docker base image the page names equals the `FROM` line of the Dockerfile, and that the page says macOS is not supported (so deleting that sentence fails). It cannot prove a platform works, and says nothing it cannot prove.
5. **A change to lint 113** is not proposed here: SM1579 asks that `download/README.md` names every file in the folder, and the odoo deb is its first case. Both filings edit that page, so they are built in the order in section 7.

Each new test carries one sabotage in its build, with the file backed up and restored, per the agent rules.

# 7. Build order

1. Land SM1579 first if it is ready: it rewrites the file list in `download/README.md` and adds `SHA256SUMS`. If it is not, this plan's text uses `.sha256` only, and SM1579's build changes the lines that name the check in `installers/docker/README.md` (step 3 of 5.3) and `download/README.md:33`. Nothing here names `SHA256SUMS`.
2. `docs/PLATFORMS.md`, then `README.md`, `install.md`, `installers/docker/README.md`, `download/README.md`, `docs/IMPLEMENTOR.md`, the POD sentence (section 5.5).
3. The four lints (6.2) with their sabotage, then lints 27, 113, 138, 144, 110 and the doc-index regenerated with `perl tools/gen-doc-index.pl --write`.
4. The filing's status moves with the build; this plan leaves it at `candidate`.

# 8. Risks

1. **A page that promises what no run supports.** The filing wants Docker Desktop named. The tree cannot back it (4.1). A wrong promise sends a newcomer to the same dead end this filing came from. The plan words it as what the project has run and what it has not (question 1).
2. **A number in a doc goes stale at the next cut.** Handled by lint 1 (6.2), and by naming the file pattern (`lazysite-X.Y.Z.tar.gz`) and sending the reader to `download/` for the number.
3. **The README and the guide split from the code again.** The README's old text survived four releases beside the code (SM659's link-by-default). Lints 2 and 3 tie the sentences to the code; they check what they name, and a new claim in a new sentence is not covered until someone adds it.
4. **A Mac user on `localhost` over plain HTTP.** The guide's link is `https://DOMAIN/claim?...` (section 3, item 4), and nothing I could verify says what a first try at `http://localhost:8080` does. There is an existing unit test for a claim over plain HTTP (`t/unit/auth/26-a-claim-over-plain-http-says-so.t`), which I did not run. The guide says only what the repo shows and marks the rest as not covered (section 9).
5. **The dead generated-password branch.** Leaving it keeps a code path no run takes and a README that must not mention it. Removing it is a code change the filing rules out ("Documentation only"); I recommend a separate filing, not a quiet edit here.
6. **`download/README.md` is edited by two filings and by the release step.** The `sed` at `tools/release.sh:1906` rewrites every old version in it at a cut; the new line carries no number, so the order does not matter, but a merge conflict with SM1579 is likely and cheap to resolve.
7. **The page counts as a promise of support.** `docs/PLATFORMS.md` becomes the project's statement of supported platforms. The CRA documents (`docs/DECLARATION-OF-CONFORMITY.md`, `docs/POLICY.md`) may read it that way; I did not read them against this page (not verified).

# 9. What I could not verify

- **Docker Desktop on macOS or Windows.** No file in the repo names it; no run is recorded. The words for it are question 1.
- **Ubuntu.** One comment (`tools/lazysite-server.pl:49`) records a deb installed in an Ubuntu 24.04 container. No gate runs on Ubuntu. Which Ubuntu releases work I do not know.
- **Which HestiaCP versions.** Neither the runbook nor the Hestia package says (searched `installers/hestia/INSTALL-RUNBOOK.md`, `debian/control`).
- **The checksum command on a Mac.** `sha256sum` may be missing on macOS; the usual replacement is `shasum -a 256 -c`. That is from general knowledge, not the repo; the build must have someone try it on a Mac before the sentence is kept.
- **The address of the repository's files.** The README names `https://github.com/OpenDigitalCC/lazysite.git` (`README.md:65`). The URL of a file in `download/`, and whether the default branch there is `main` and carries the stable set, I could not check without network access. The pages therefore say "in `download/` in the repository" and give no link to a file.
- **That the stable tags are public.** `tools/release.sh` tags the release commit (`:1956`) and its header says a stable tag does not sit on origin ahead of main (`:56-58`); I did not check the public repository's tags.
- **The claim link a Docker site prints.** Read from code (section 3, item 4); I did not run `lazysite-sites sysop`, which the agent rules do not allow here.
- **Anything about a real Mac.** The site builder's fault is SM1577's, and its cause is not known.
- **Whether the debs install on a current Ubuntu with `libtemplate-plugin-json-escape-perl` and the others** (the Recommends list, `debian/control:42-53`). Not run.

# 10. Questions for the owner

1. **What the platforms page says about Docker Desktop and Ubuntu.** The filing asks for "Docker Desktop on macOS and Windows among them" and "Debian or Ubuntu". The tree runs Docker only on Linux (rootless, the build machine) and has no Ubuntu gate.
   Options: (a) say what has been run, and say the rest "should work, and the project does not test it" (Ubuntu and Docker Desktop each named so); (b) name only Debian, HestiaCP and Docker on Linux, and say a Mac or Windows user runs Docker in a Linux machine of their own; (c) name them all as supported, as the filing words it.
   Recommended: (a). It tells a Mac user that Docker is the route, which is the filing's point, without a promise the project cannot keep; and the day a smoke runs on Docker Desktop, one word changes. (c) repeats the fault in the other direction: a newcomer told "supported" who meets a fault.

2. **Where the platforms statement lives.**
   Options: (a) a new `docs/PLATFORMS.md`, linked from the README, the install guide and the implementor guide; (b) a section in `README.md` only; (c) a section in `docs/IMPLEMENTOR.md`.
   Recommended: (a). The README is read from a repository page, the install guide from a site's `/docs`, and a tarball carries both; one page that every other page links to cannot drift into three. A section of the README alone cannot be linked from the Docker guide's first line in the tarball.

3. **The development server on macOS.** `README.md:63-69` and `install.md:22` offer `perl tools/lazysite-server.pl` to everyone, "ideal for development, previews, and small internal or home use". The filing says running the engine directly on macOS is not supported.
   Options: (a) the dev server carries the same rule: Linux hosts only, and a Mac uses Docker to try lazysite; (b) the dev server is allowed on macOS for pages and themes, unsupported for uploads and anything else; (c) say nothing about the dev server.
   Recommended: (a). The site builder's fault came from the engine running on a Mac, and the dev server is the engine; a carve-out (b) needs a list of what works that nothing in the repo supports.

4. **The POD sentence in `tools/lazysite-users.pl`.** The filing says no product code changes. The sentence "or a generated password" (`:7156-7157`) is POD in a `.pl` file, held by lint 144, and says the same stale thing as the README.
   Options: (a) fix the POD sentence in this change; (b) leave it and file it with the dead branch; (c) fix the POD and remove the dead branch here.
   Recommended: (a). A POD line is documentation, the README fix without it leaves the one page an operator runs `perldoc` on still wrong, and it is one sentence. Not (c): removing the branch is code, and the filing rules it out.

5. **What the quick start tells a person who clones.** A clone is the development tip (edge), and the stable is in `download/`.
   Options: (a) keep the quick start and add one line saying it is the development tip and where the stable is; (b) move the quick start under a "Development" heading and open the README with "Get the stable release" first; (c) leave it.
   Recommended: (a) now. It fixes G1 without reordering the repository's front page, which the owner may want to shape separately. If the owner wants (b), it is one move of text and lint 1 of 6.2 is unchanged.

# 11. The owner's decisions

The owner took the recommendation on all five questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. The platforms page says what has been run, and names Ubuntu and Docker Desktop as "should work, and the project does not test it".
2. The platforms statement lives in a new `docs/PLATFORMS.md`, linked from the README, the install guide and the implementor guide.
3. The development server carries the same rule: Linux hosts only; a Mac uses Docker to try lazysite.
4. The stale POD sentence in `tools/lazysite-users.pl` is fixed in this change; the unreachable branch stays, for a filing of its own.
5. The quick start stays, with one line saying a clone is the development tip and where the stable release is.

The two sentences SM1582's plan asks of the Docker guide (its section 6) are added by this build (SM1582 decision 5).
