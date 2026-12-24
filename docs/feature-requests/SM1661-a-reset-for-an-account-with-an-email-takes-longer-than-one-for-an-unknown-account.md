---
id: SM1661
title: "SM1661: a reset for an account with an email takes longer than one for an unknown account"
subtitle: "The reset answers every visitor with the same redirect, but an account with an email address does a subprocess call and a mail send first, and no path waits to even them out, so the time to answer tells the two apart."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by reading the code in the independent review of SM1659; not measured. A reset for an account with an email takes longer than one for an unknown account or one with no email, so a visitor can learn from the time that a name or address has an account with an email. Size on a real server not known. Not specified or built."
raised: 2026-12-24
raised-by: "an independent review of SM1659, 24 December 2026"
area: auth
---

# What is seen

`handle_forgot` (`lazysite-auth.pl`) answers every request with the same redirect to `/login?reset=1`, so the answer's content does not show whether an account matched. `_forgot_dispatch` does different work by case. For an unknown identifier it reads the settings store through `_resolve_account` and returns. For an account with an email it goes on to `users_tool_api` with `claim-create`, which runs the users tool as a subprocess, and then `_send_setup_email`, which goes through `Lazysite::Notify::send_mail` and the mail transport. No path sleeps to even the times out: the sign-in's refusals wait `$LOGIN_DELAY` (two seconds), the reset's do not.

This was already so on main before SM1659. It was found by reading, and has not been measured.

# Who can use it

Anyone who can reach `/forgot`, which takes no sign-in. Asking for a username or an address and timing the answer would tell them whether that name or address has an account with an email on file. The request limit (5 per 300 seconds per address, shared with sign-in) bounds how many they can ask from one address.

# What is not known

How large the difference is on a real server: it depends on the users tool's start-up time and the mail transport, and a transport that queues the message would make it small. Whether it can be told from the network's own variation has not been tried.
