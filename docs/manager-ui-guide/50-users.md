---
title: "Users"
brand: plain
---

# Users

Governing capability: `manage_users`. A delegate holding `create_sub_users`
reaches a subset, and the ceiling on that subset is the most important thing on
this page to test.

## Open an account (SM1653)

Where
: Access -> Users -> the Edit link on a row, or the link under "Find an account"

Do
: Open an account. Reload the page. Open `/manager/user?name=<an account>` from a
  typed address, and the same with a name that is no account, and then
  `/manager/users?user=<an account>`.

Expect
: The account's settings are on a page of their own, not over the list, and the
  page is not in the menu. It reads that one account, so it opens at once on a
  site of hundreds. A name no account has says so and links back to the list. The
  old `?user=` address goes to the account page. A delegate sees the controls it
  had in the sheet, and nothing more.

## Add and remove an account

Where
: Access -> Users -> Add user

Do
: Add a user with a password, then add one without. Remove each.

Expect
: Both appear in the list. Removal takes the account out of every group it was
  in, and the audit trail records who removed whom.

  The add-user form offers its groups as `@name`, as every group picker in the
  manager does (SM1014); the account is added to the group of that name.

Negative
: A delegate can only see and act on accounts beneath them in the management
  tree - not the whole roster.

## Capabilities, and where they come from

Where
: Access -> Users -> a user's Permissions grid

Do
: Open the grid for a user in a nested group, and for one in no groups.

Expect
: The grid is capability x channel. Each held capability names **which group
  granted it**, following the nesting closure - a capability conferred by nesting
  shows here, because that is what enforcement acts on. A user in no groups is
  told plainly they hold nothing.

Negative
: A capability granted while its **service** is switched off shows a dormant
  warning: granted, and inert until an admin enables the service. Cross-check it
  against Site settings -> Services, which shows the same fact from the other
  end.

## Connect an AI assistant

Where
: Access -> Users -> a user -> Connect

Do
: Take all three routes: **Claude.ai / ChatGPT (web)**, **Claude Desktop
  (connector)**, and **Claude Code / script**.

Expect
: Web gives a one-time connect code with a live countdown, for pasting at the
  OAuth prompt. Desktop gives a `username:token` credential, shown once. Code
  gives a single-use pairing brief. The page detects the agent connecting and
  reveals the next step.

Negative
: An account that can actually use the interactive manager UI is **not**
  connectable as an agent, and the refusal explains why: a leaked connector on a
  live manager account is the accidental-grant vector. Use a dedicated agent
  account with interactive login disabled.

## Regenerate an expired connect code

Where
: Access -> Users -> a user -> Connect -> Claude.ai / ChatGPT (web)

Do
: Watch the code count down. Let it expire (or shorten the TTL). Press
  **Regenerate**.

Expect
: The remaining life is shown and counts down. On expiry the panel says so
  plainly and strikes the code through. Regenerate swaps in a fresh code **in
  place** - the card does not rebuild and you are not returned to the top of the
  flow - the clock restarts, and the old code stops working at the OAuth prompt.

Negative
: A second Regenerate must not leave the first countdown writing into the panel.

## Credentials and expiry

Where
: Access -> Users -> a user

Do
: Generate a token, set an expiry date, then clear it. Disable the account and
  try to sign in.

Expect
: The token is shown once and never again. An expired or disabled account fails
  authentication on every channel, not just the browser.

Negative
: Disabling an account with sub-users offers to cascade; without cascade the
  sub-tree keeps working, which is a deliberate choice and should read as one.

## Two-factor: reset only

Where
: Access -> Users -> a user -> Two-factor

Do
: For an account with two-factor on, press Reset 2FA. For one whose set-up was
  started and never confirmed, press Cancel setup. For one with none, read the
  line.

Expect
: Reset turns the account's two-factor off and signs out every session of that
  account; the person sets it up again on their own account page, `/account`.
  The line for an account with none says so and offers nothing to press - a
  manager cannot set up anybody's two-factor, the manager's own included, and
  never sees a secret, a QR code or a recovery code (SM1042).

Negative
: Sending `mfa-enroll`, `mfa-confirm` or `mfa-recovery-regenerate` through the
  `users` action is refused, with the reason, and returns no secret.
