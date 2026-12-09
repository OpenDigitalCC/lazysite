---
id: SM1565
title: "SM1565: the ads briefs need attribution, dedup, acknowledgement values, events, a conversion connector and a per-site upload limit"
subtitle: "Six engine requests from the ODCC and Cloudient ads briefs (17 November 2026). The briefs assume source and referrer preservation that lazysite does not have; both sites need one shared implementation, which argues for the engine over per-site page script."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "site agent (claude-code), inbox 2026-11-17-ads-briefs-attribution-forms-upload-limit.md, against 0.17.1; filed on the owner's instruction of 9 December 2026"
area: forms
---

# Why

The owner commissioned website and ads work for opendigital.cc and cloudient.net. Both briefs rely on "lazysite's existing source/referrer/tag preservation" for enquiries. The site agent checked the 0.17.1 source and docs: no such feature exists. Stats are access-log only (`extensions/stats.pl`, "no cookies or JS"). The nearest mechanism is `prefill:` from an allowlisted `query_params:` on one page.

Enquiries are later processed into each company's own Odoo through OOM, so the form submission is the hand-off point. Nothing here asks lazysite to talk to a CRM.

# What is asked, in the briefs' delivery order

1. **D1 - first-party attribution capture (blocks the briefs' Phase 1).**
   - Record per visitor, in first-party storage, `utm_source`, `utm_medium`, `utm_campaign`, `utm_content` and `utm_term`, supported click IDs, the real referrer, the landing URL, and `first_touch_at` and `last_touch_at` kept apart.
   - Filter sensitive query parameters out of the stored landing URL by a configurable denylist.
   - Attach the values to every form submission on the site, without per-form declarations. A missing referrer is recorded as unknown, never invented.
   - It must not depend on non-essential consent: an enquiry works with tracking declined.
   - Acceptance: a tagged visit followed by several pages arrives on the submission with every field intact; an untagged visit arrives with them empty or unknown.
2. **D2 - duplicate-safe submission.** A form that posts a stable ID (`assessment_id`, `event_id`) twice stores and delivers one record. Retries and double clicks are the cases.
3. **D3 - acknowledgement email with submitted values.** `acknowledge_message` is static text today. Allow named submitted fields in its subject and body, so the acknowledgement can say what was asked and what happens next.
4. **D4 - first-party custom events in stats.** A page records named events (`assessment_start`, `assessment_complete`, `video_start`, `video_complete`) into the site's own stats, with no third-party script. Stats count page views only today.
5. **D5 - a consent-gated server-side conversion connector.**
   - The CSP's `connect-src 'self'` correctly blocks a browser ad pixel.
   - The briefs want deduplicated conversion events sent to the OpenAI Conversions API with minimal fields (event ID, event name, timestamp, campaign tags; never free text or CRM data), only where consent allows.
   - A server-side outbound connector, fired on a submission or a recorded event, gated on the stored consent state.
6. **D6 - the upload limit as a per-site manager setting.**
   - `manager_upload_max_mb` (default 10 MB, read by `lazysite-dav.pl`) is instance-wide. A domain-confined partner or site manager cannot raise it for one site, and `config-set` refuses it ("An operator makes instance-wide changes").
   - The briefs call for 3-6 minute videos, which exceed 10 MB at a reasonable quality.
   - The owner asked for it directly: a site setting in the manager, with the instance value as the ceiling or the default.

# Notes for scoping

- Ruling 370 applies: core gains at most a generic hook; D1, D4 and D5 look like extensions.
- D1's storage and D5's consent gate need a ruling on what is stored per visitor and for how long.
- Each item can ship alone. D6 and D3 are the smallest; D1 blocks the briefs' first phase.
