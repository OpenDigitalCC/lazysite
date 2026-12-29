---
id: SM1686
title: "SM1686: the public switch and its hourly limits have no setter but the conf file"
subtitle: "mcp_public, and the four hourly limits of the public tools, are not in the Config page, the config-read list or the config-set allow-list. An operator with the manager and no host access cannot switch the public tools on."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - ruled by the owner on 29 December 2026: the manager sets it. config-read and config-set take mcp_public and the four hourly limits under manage_services as mcp_enabled is, limits refused outside 1 to 100000, the change audited; the Config page shows them and says which half is missing; the door follows at once. Tests: manager/1686, manager/1687, mcp/1686."
raised: 2026-12-29
raised-by: "the lazysite testing agent, from the edge test site, 29 December 2026"
area: manager
---

# What was seen

The edge test of 0.17.23 asked for `mcp_public` to be set on. On the edge test site, on 29 December 2026, the testing agent found no door that sets it:

- `config-read` over the control API lists `mcp_enabled`, `oauth_enabled`, `control_api_enabled`, `token_exchange_enabled` and `webdav_enabled`, and not `mcp_public`.
- The token is refused `lazysite/lazysite.conf` over WebDAV, as the deny list says.

The agent's reading, taken from the tag v0.17.23: the key is in `lib/Lazysite/PublicCalls.pm`, `lazysite-mcp.pl`, the processor's discovery document and the docs, and not in the allow-list of `action_config_set` or on any manager page; the same holds for the four hourly limits. The effect it reports: an operator who has only the manager cannot switch the public tools on, and the `publictools` extension, which can be enabled on the Extensions page, then does nothing for a caller with no account. The test stopped there: the anonymous door, the hourly counts and the Inspector pilot wait for a host-side edit.

# What the code at this commit shows

Read at `31ce57498`.

- **The read list.** `config-read`'s keys are the `%out` list in `lib/Lazysite/Manager/Config.pm:64-76`; it ends `mcp_enabled oauth_enabled control_api_enabled token_exchange_enabled` and holds neither `mcp_public` nor a limit.
- **The write list.** `%allow` (`Config.pm:322-335`) is the same set; a key not in it is answered "Config key '...' is not settable via the API" (`Config.pm:373-374`). `mcp_public` and the four limits (`mcp_public_write_per_address_hour`, `mcp_public_write_per_hour`, `mcp_public_read_per_address_hour`, `mcp_public_read_per_hour`) are not in it.
- **The manager's pages.** `starter/manager/config.md` lists `mcp_enabled` (line 194) and has no `mcp_public`; a search of `starter/manager/*.md` for `mcp_public` finds nothing. The Extensions page's public tools extension reports the switch (`extensions/publictools.pl:230-233`: "the public tools switch (mcp_public) is on" or "off") and offers no way to change it.
- **Where the key is read.** `Lazysite::Util::service_enabled( $docroot, 'mcp_public' )` (`lib/Lazysite/Util.pm:1133`; used at `lazysite-mcp.pl:4949` and `extensions/publictools.pl:230`), a line of `lazysite.conf` read as `mcp_enabled` is. The four limits are read by `lib/Lazysite/PublicCalls.pm:53-54`.
- **The other setters.** No `mcp_public` appears in `tools/*.pl` or `tools/*.sh`. The command line tool's own config commands were not searched beyond that.

# What the filings and the documents say about how it is set

- SM1662's filing, item 6 of what is wanted: "A switch. Off by default. The operator turns the public tool set on for a site and sees which tools it offers. `/.well-known/ai-partner` says whether it is on." It names no door. C2: "A switch, `mcp_public`, in `lazysite.conf`, off by default." C4 says the limits' defaults are "in `lazysite.conf`, changeable by the operator".
- `docs/SECURITY.md` (the SM1662 assessment, line 9357): "The switch `mcp_public` (default off, read as `mcp_enabled` is)." It says how the key is read and does not say how it is set. The words "only by editing the file on the host" are not in it.
- The operator's documents say the file: `docs/FEATURES.md:1893` ("With `mcp_public: true` in `lazysite.conf`") and `starter/lazysite/templates/docs/ai-connector-tools.md:598` ("off unless the operator sets `mcp_public: true` in `lazysite.conf`") and `:603-627` (the four limits "are set in `lazysite.conf`, whole numbers from 1 to 100000").
- So the documents say the file and no document says the manager is meant not to set it, or meant to.

# The ruling

The owner ruled on 29 December 2026: **the manager sets it.** The Config page and `config-set` set `mcp_public` and its four hourly limits as they set `mcp_enabled` and the other door switches, under the same capability (`manage_services`, with `manage_config`), over a cookie session or a token as `mcp_enabled` is, and the change is audited as every `config-set` is. The four limits follow the switch, each held to the range `PublicCalls.pm` reads (a whole number from 1 to 100000) and refused at save outside it.

# What was built

- `config-read` lists the five; `config-set` takes them, the five in `%SERVICE_KEY`; the switch takes the spellings the engine reads and is kept as `true` or `false`.
- The Config page has a card after the door switches with the switch, one sentence on what it does, the four limits with their defaults as placeholders, and a line saying which half of the public tools is missing, read from what the extensions declare (`config-read` answers `public_offer`), with no extension named in core.
- The Extensions page's message for the public tools extension points at the Config page.
- Tests: `t/unit/manager/1686`, `1687`, `t/unit/mcp/1686`.
- Seen and left: saving the Config page for another field writes `mcp_public: false` on a site that never set it, as every other service switch already does, so a user with `manage_config` and no `manage_services` gets that save refused as before.
- A limit written by hand that the engine does not read (0, 100001, `abc`) is shown as written on the Config page while the engine uses the default; with two `mcp_public` lines the engine reads the first, as for `mcp_enabled`.

# Related

SM1662 (the public tool set), SM633 (the service switches), SM612 (cookie-only keys), SM1683 to SM1685 (the same pass).
