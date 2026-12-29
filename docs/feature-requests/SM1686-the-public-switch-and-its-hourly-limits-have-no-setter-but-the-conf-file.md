---
id: SM1686
title: "SM1686: the public switch and its hourly limits have no setter but the conf file"
subtitle: "mcp_public, and the four hourly limits of the public tools, are not in the Config page, the config-read list or the config-set allow-list. An operator with the manager and no host access cannot switch the public tools on."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - raised by the testing agent from the edge test site, 29 December 2026 (0.17.23). Confirmed at this commit: mcp_public and the four limits are in none of the manager's key lists or pages. Whether the manager may set the switch is the owner's to rule; both positions are set out and none is recommended."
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

# The two positions

Neither is recommended here. The ruling is the owner's.

**Position A, the manager sets it.** The other switches that decide whether a surface answers (`webdav_enabled`, `mcp_enabled`, `oauth_enabled`, `control_api_enabled`, `token_exchange_enabled`) are set on the Config page and by `config-set` under their own capability, `manage_services` (SM633, `Config.pm:318-321` and `:388`), and the manager survives their being switched off, so an operator can undo it from inside the product (the comment at `Config.pm:296-312`). `mcp_public` is read as `mcp_enabled` is. An operator with the manager and no shell account (a hosted site) has no other way. The key could be made one that only a cookie session may set, as `manager` and the address lists are (`%cookie_only_key`, `Config.pm:342-343`), so a token cannot switch it.

**Position B, the file only.** The switch opens a door to a caller who holds no account and no credential, a different kind of decision from the five surface switches, which admit callers who hold one. Setting it by editing a file on the host puts it behind host access, which is the owner's, and no account or token held by anyone with the manager, nor an AI acting through one, can change it. The documents already name the file. The cost is the one the testing agent met: an operator without the host cannot use the public tools, and a test of them needs a host-side step.

# What is not settled

- Whether the four limits follow the switch or are ruled apart. They have validation of their own (whole numbers 1 to 100000, else the default) in `PublicCalls.pm`.
- Whether the manager page for the extension should state that the switch is set on the host, if position B stands. At present its message reports the state and says nothing about where it is set (`extensions/publictools.pl:233`).

# The smallest change under each ruling

- A: add `mcp_public` to the `%out` and `%allow` lists, to `%SERVICE_KEY` (so it needs `manage_services`) and to `%cookie_only_key` if a token may not set it, with a toggle on the Config page beside `mcp_enabled`; the four limits get number fields or stay in the file. The lint that holds the Config page and the allow-list in step (`t/lint/18-config-key-parity.t`, named in `Config.pm:63`) names the lists to change together.
- B: say in the Extensions message, the SM1662 section of `docs/SECURITY.md` and the operator's guide that the switch is set in `lazysite.conf` on the host and by no other door, and give the test plan a host-side step.

# Related

SM1662 (the public tool set), SM633 (the service switches), SM612 (cookie-only keys), SM1683 to SM1685 (the same pass).
