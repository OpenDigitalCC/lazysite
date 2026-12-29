---
id: SM1694
title: "SM1694: a per-domain statistics request recounts the whole raw log every time, and every answer carries the 5,000-event sample"
subtitle: "On a multi-domain instance a domain-scoped analyse_visitors took 37 to 39 seconds on every request, reading 92 raw log files. On a single-domain site the read was small, and the time followed a 540 KB event sample the Stats page does not show."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the sites agent on 29 December 2026 after the upgrade to 0.17.23. Confirmed at this commit: a domain-scoped window is rebuilt from every raw log file, from offset 0, with no budget and nothing kept; no request parameter turns off the 5,000-event sample. Whether the sample becomes opt-in, and any retention of a per-domain store, are the owner's to rule. Nothing is built."
raised: 2026-12-29
raised-by: "the sites agent, measured after the upgrade, 29 December 2026"
area: performance
---

# What was asked

The sites agent filed this on 29 December 2026 after the owner upgraded two sites: a multi-domain instance and a single-domain site (both `example.test`). It follows an earlier note from the same agent about visitor statistics timing out on the multi-domain instance, which the agent withdrew as fixed by SM1618 and SM1643. After the upgrade the 504 is gone and the cost is not. Two things are asked:

1. **Per-domain day aggregates.** The SM213 day files split by domain, or a per-domain set file, so that a domain-scoped window reads stored files and not the raw log. The note says this is the piece the earlier filing asked for and SM1618 and SM1643 did not cover.
2. **The event sample only when asked for.** For example `events=1`, or a much smaller default. The note's reason: a summary request and the Stats page should not carry 540 KB they do not show.

The note holds no visitor data.

# What was measured

As the sites agent measured it, over the control API with a partner token holding `analytics`, calling `analyse_visitors`. On 0.17.23, on 29 December 2026 between 21:05 and 21:15 UTC. That is inside the build host's quiet-hours window (21:00 to 06:00 UTC, with CPU capped at half). The note does not show that the site host shares that CPU cap, so the times may or may not be affected by it. I could not tell either way.

| Site | Request | Time | Reply | `work` |
|---|---|---|---|---|
| multi-domain instance | window=7 (twice), 30, 90 | 37.3 to 38.8 s each, no speed-up on repeat | 559 to 568 KB, ok | `log_files_read` 92, `log_bytes_read` 35,926,138, `set_files_read` 90 |
| single-domain site | window=7 (twice), 30, 90 | 7.0, 6.1, 4.8, 4.3 s | 543 KB, ok | `log_files_read` 1, `log_bytes_read` 1,106, `set_files_read` 7 |

On the multi-domain instance `host_basis` read "Counted from the raw first-party log for these domains only". On the single-domain site the note reports that 537 KB of the 543 KB reply is `events`, the 5,000-event sample, with `events_capped: true`, and says the time follows the reply size more than the work. That last judgement is the note's. I did not measure either site and did not run anything for this filing.

# What the code at this commit shows

Read at `d3b08cfd8`. Each statement below is from reading the source. Nothing was run.

## How a domain-scoped call is answered

- The control API's `analyse_visitors` reaches `action_analyse_visitors` (`lib/Lazysite/Manager/Services.pm:189`), which runs the stats extension with `--export --window N` and the scope arguments that `visitor_scope_args` (`Services.pm:130`) builds: one `--host` for each domain asked for, or for each domain a confined caller reaches. The MCP tool does the same through `_stats_export` (`lazysite-mcp.pl:411`).
- In the extension, the export branch first runs `export_stats( $arg{window} )` for the whole instance (`extensions/stats.pl:921`, comment "ingest + persist durable files"). Only then does it test for `--host` and call `export_stats_hosts( $arg{window}, \@want )` (`:933`). So a domain-scoped call does the instance's bounded ingest and then the domain's rebuild. I read that the first runs before the second. I did not establish how much of the measured time each took.

## What `export_stats_hosts` reads on each request

`export_stats_hosts` (`stats.pl:3802-3823`; the comment above it is `:3796-3801`):

- It lists every first-party log file with `first_party_files` (`:3807`; `:1220-1227` matches every `access-YYYYMMDD.jsonl` in the logs folder). The window is not applied to the file list.
- It builds a new, empty cache, `%cache = ( v => 2, files => {}, days => {}, events => [] )` (`:3814`). The saved offsets (`files`) are empty, so each file is read from offset 0 (`:4155`, `$cache->{files}{$base} // 0`).
- It calls `_export_ingest_first_party` with a per-event filter and no budget (`:3815`; the fifth argument is absent). The instance's own call passes `_ingest_budget($cfg)` (`:3986`). With no budget, `_budget_spent` (`:4265`) answers false at once, so the read never stops early.
- That function decodes every line of every file with `JSON::PP::decode_json` (`:4176`) and only afterwards drops the lines of other domains (`:4179`, `next if $keep && !$keep->($r)`). The `work` counters `log_files_read` and `log_bytes_read` are added for each file at `:4167-4168`. These are the counters the note quotes. I read that every file is counted at its full size and that the counters sit on this path. I did not see how they come to 92 files and 35.9 MB on that instance, because I did not read that instance's log folder.
- It assembles the window from that cache with `_export_assemble( ..., ephemeral => 1 )` (`:3816`). An ephemeral cache is never persisted, flushed or saved (comment at `:3796-3801`; `_export_assemble`, `:4420` and `:4432`). Nothing is kept between requests.
- It takes no cache lock. `_under_cache_lock` (`:1819`) is called from `export_stats` (`:3981`, `return _under_cache_lock(`) and not from here.
- The retention of the raw log is the `retention_days` setting, 90 by default (`:759`). I did not read what removes old files. The comment at `:3796-3801` says the figures are counted "over what the raw log still holds (retention_days)".

So the recount is the whole raw log on every request, whatever the window. The code matches the note on that point: the cost does not fall with the window, and a repeat is no faster because nothing is held. I did not confirm 92 files or 35.9 MB. Those are the note's.

## Why the SM213 day files and SM1643's bounded ingest do not serve it

- **The SM213 files are the instance's.** The durable day and month rollups are written by `_persist_durable` (`:2452`) from the instance's own cache. A domain selector is refused for the index, the day and month rollups and the trails: the extension says "the day and month rollups, the index and the trails are not split by domain - ask for a window with host instead" (`:922-933`), and `visitor_scope_args` says the same (`Services.pm:133-136`, `:176-182`). So there is no stored per-domain figure to read.
- **SM1643's bound belongs to `export_stats` and the page's scan.** Its budget is `_ingest_budget` (`:4252`). It is passed at `:1268`, `:3986` and `:4064`. It is not passed at `:3815`. Its split cache (the sets in `cache/stats-export-sets/`) also belongs to the instance's cache, which the ephemeral cache does not use.
- **What each filing listed as not done.** SM1643's "Not done" names `by_host`: it "still decodes every line of the window, with no budget (456 s at 2M lines)", and the coordinator was to file it separately. SM1643 does not name the domain-scoped window (`export_stats_hosts`), which is a different function from `_by_host_summary` (`:3830`). SM1618's filing has no "not done" section. Its asks are a bounded ingest, a quick answer when nothing is new and tests; it does not mention a per-domain view. I did not check whether SM1643's measured table includes a domain-scoped window. The tables I read are for the instance, by_account and by_host. Neither filing lists the domain-scoped window as done or as left.
- `_by_host_summary` (`:3830-3866`) and `_by_account_summary` (`:3912`) are the same shape: they decode lines of every file from the window's first day. They are asked for by `by_host` and `by_account`. The note's measured requests did not ask for either, and I do not know what the page's call adds.

## The event sample

- **Where the cap is set.** `$EVENT_CAP = 5000` is a local in `_tally_batch` (`stats.pl:3371`), and the ring is trimmed there (`:3615`). `_export_assemble` has its own copy (`:4414`), used for `events_capped` (`:4737`). The comment at `:4414` says it "matches both ingesters' event-stream cap".
- **What the answer carries.** `_export_assemble` builds `@events` with the fields `t`, `class`, `path`, `status` and `visitor` for every ring entry at or after the window's start (`:4527-4535`), and puts it in the answer as `events` (`:4730`), with `sample` (from, to, count) and `events_capped` (`:4731-4737`). The ring holds up to 5,000 events, so the sample is bounded by count and not by window.
- **No parameter controls it.** The extension's argument parser has no option for it (`:80-110`). The control API's parameter list for `analyse_visitors` is `window`, `day`, `month`, `index`, `trails`, `host`, `by_host` and `by_account` (`lib/Lazysite/ControlApi/Actions.pm:479`). The MCP tool's schema has the same set (`lazysite-mcp.pl:2416-2426`). `action_analyse_visitors` passes none on (`Services.pm:189-250`).
- **Who reads it.** I looked for readers of `events` in the extensions, the manager pages, `lib/` and the starter docs. What I found:
  - The MCP tool's description names it: "a bounded recent event SAMPLE ... use data_from and the sample.{from,to,count} fields to tell them apart" (`lazysite-mcp.pl:2413`).
  - The AI briefing documents it as a field of the answer: `events [ { t, class, path, status, visitor } ]` and `events_capped` (`starter/lazysite/templates/docs/ai-briefing-stats.md:82-83`). A partner agent that follows that briefing is told to read it, so an agent may rely on it.
  - The Stats page, `starter/manager/stats.md`, does not read it: it contains no `events`, and its `analyse_visitors` calls are `index=1` (`:513`) and `window=30&by_account=1` (`:821`), of which the second reads only `d.by_account`. The page's main read is the extension's `refresh` action (`:121-131`), and `_page_view_from_buckets` (`:1299`) has no `events`. I did not read the whole of that function with this in mind: I searched its first 120 lines for the word and found none. The page's call at `:821` does receive the sample in its answer and discards it.
  - I did not read any test, and I did not look in any client outside this repository. A client I have not seen could read the field.
- **The size.** The 5,000-event cap and the four fields give the order of the 537 KB the note reports (about 110 bytes an event). That is my arithmetic from the note's figures, not a measurement.

## What a per-domain aggregate would need to hold

Not a design. This is the list of the fields of the windowed answer today (`_export_assemble`, the answer from `:4578` to `:4740`) and what each is made of in the window loop (`:4455-4510`).

Need a set of visitors per class for each day, unioned across the window:

- `totals.unique_visitors`: the union of each day's `cls_ips.unattributed` keys (`:4475`, `:4633`).
- `traffic_classes.<class>.visitors`: the union of each day's `cls_ips.<class>` keys (`:4476-4478`, `:4516`).

The set is the cost: it is "one hash key per visitor per day" in SM1643's words. SM1643 moved it into a file per day and left it as a set because a sketch "changes the figure".

Plain counts per day (summed over the window):

- `totals.pageviews`, `asset_hits`, `error_hits` and `app_hits`; `traffic_classes.<class>.visits` and `share`; `by_day` (a count per class per day); `months` (built from each day's `hits`, `:4539-4543`, and not window-scoped).
- `top_pages`, `referrers` (`direct`, `internal`, `external`), `status_codes`, `devices`, `search_terms` (only where switched on), `not_found.plausible` and `junk_count`, `auth_refused`. The map-valued fields are counts per key. Each is capped when stored (`$NF_CAP` of 500 for the 404 and refused paths, `:3373`, and the top N at output), so a per-domain store would need the same bounds per domain.
- `counting_basis_in_window`, from each day's `basis` keys.

Neither:

- `events`, `sample` and `events_capped`: the ring of up to 5,000 recent events (see above).
- `form_delivery`: form outcomes carry no domain and are left out of a domain's view (`:3797-3801`). That stays true of any per-domain store, unless the log line gains a domain.
- `host_basis` and `hosts`: text and the list asked for.

Two points the sets do not cover, read from the code:

- **A visitor's class is set during the tally, across events.** The scanner promotion and the paced promotion are per visitor, and the reach-back rewrites the class of earlier events in the ring and moves their counts between classes (`stats.pl:3436-3475`). A per-domain count that is kept as a plain number per day would be wrong after a later promotion unless that is handled. I read the mechanism and did not work out what it would take.
- **A domain is a property of the event, not of the visitor.** `_served_domain_fn` (`:3783-3794`) maps an event's `h` to a domain, with any host not declared by `alias_hosts` counted to the primary. A visitor who used two domains is in two sets, as the ephemeral rebuild counts today. Whether a per-domain store should keep that is a question for the design.

# Points for the owner to rule

1. **Whether the event sample becomes opt-in.** The field is documented in the AI briefing and the MCP tool's description, and the API's answer has carried it. Making it opt-in, or smaller by default, changes the answer for any client that reads it today, including partner agents following the briefing. Whether it is dropped by default, shrunk, or left on for the MCP tool and off for the page's own calls, is the owner's to rule.
2. **Retention of a per-domain store.** If per-domain day files or sets were kept, how long (the raw log is kept for `retention_days`, 90 by default; the instance's day rollups are kept for 400 days, `:4423`; the trails for 30 days by default), whether they follow the instance's or the domain's own, and what happens to them when a domain is removed or renamed, are the owner's. A per-domain store also holds per-domain visitor tokens, so whether it is covered by the same retention as the log is the owner's to say.
3. **Whether a figure may change.** A per-domain set held from the day it is first kept would have nothing for the days before it, so a window that reaches back before that day would differ from today's rebuild unless the raw log is read once for them. Whether that is accepted is the owner's.

# Smallest fix I can see, as a proposal

Neither is built or designed beyond this. Each is stated so that the owner can accept it, change it or refuse it.

1. **The recount.** The stored form is what the note asks for: per-domain state kept beside the instance's, with its own saved offsets, so a call reads only the lines it has not seen. That is a store, and its retention is the owner's (point 2). I can see no form of it that stores nothing, except the step that follows. That step is to skip raw-log files older than the window's first day: today the file list is not cut to the window (`:3807`, `:4155`), while `_by_host_summary` skips days before the window (`:3842-3843`). That would make a 7-day request read about 8 files and not 92, with no new store and no new data. I have not checked that the figures are the same for a window cut in the middle of a visit or at the day's edge, and the `months` field is built from days the window would no longer read, so that field would change. It is a change to a field, which is the owner's to rule (point 3).
2. **The sample.** A request parameter `events` (default off for a domain-scoped or summary request, on for today's callers until the owner rules), passed through `visitor_scope_args`, the control API's parameter list, the MCP schema and the extension's parser, with `sample` and `events_capped` still present. The page's own `by_account` call would then not carry the sample. I have not weighed the compatibility, which is point 1.

# Not checked

A live call. The instance's log folder, and how its counters reach 92 files and 35.9 MB. What removes raw log files after the retention. How much of the measured time `export_stats` takes before `export_stats_hosts` runs. Whether SM1643's measurements include a domain-scoped window. Any test. Any client outside this repository that reads `events`.

# Related

SM1618 (a large log read in bounded steps; its filing lists no domain-scoped view). SM1643 (the bounded ingest and the split cache; names `by_host` as not done). SM213 (the durable day files, which are the instance's). P15, ruled 2026-10-12 "Record host" (the host each event carries, and the per-domain view built from the raw log; `stats.pl:3796`). The earlier note from the sites agent about visitor statistics timing out, withdrawn as fixed by SM1618 and SM1643.
