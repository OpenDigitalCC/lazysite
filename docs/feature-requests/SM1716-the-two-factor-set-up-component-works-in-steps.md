---
id: SM1716
title: "SM1716: the two-factor set-up component works in steps"
subtitle: "The account-2fa component shows the QR code, the key, the recovery codes and the code box at once, shows two Current password boxes while a set-up is pending, and has no heading or state-led action. To build before the 0.18.0 stable."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - from point 2 of the sites agent's note of 30 December 2026; the owner answered \"Yes, before the stable\" the same day, so it is to build before 0.18.0: steps, recovery codes shown only once the code is confirmed (with an \"I have saved them\" step), one password box, a heading with a state-led action (Activate, Finish or cancel, Manage). Nothing is built."
raised: 2026-12-30
raised-by: "the sites agent, relaying the owner's report, with the owner's ruling of 30 December 2026"
area: auth
---

# What was asked

Point 2 of the sites agent's note of 30 December 2026, relaying the owner. On a page holding `::: account-2fa`, `::: account-password` and `::: account-sessions`, the owner said "Current password is shown twice", that the two-factor button reads as sitting between the password boxes, and that it is "a bit of a muddle".

As the note describes the component:

- **All at once.** The set-up panel shows the QR code, the key, the recovery codes and the code box before two-factor is on. The note's view is that recovery codes are better shown once the confirmation succeeds, so a person who never finishes has none to keep.
- **Two password boxes.** In the pending state the script shows both `enrol` and `cancel`, so two "Current password" boxes sit in one section. With `::: account-password` below, a page has three.
- **No heading or state-led action.** The section has neither, so beside another form it runs together with it.

# The owner's ruling

The owner's answer to the agent that filed this, on 30 December 2026: "Yes, before the stable". The ruling is to build the component in steps:

1. The recovery codes are shown only after the code is confirmed, with an "I have saved them" step.
2. One password box, not two.
3. A heading, with an action that follows the state: Activate, Finish or cancel, Manage.

# What the note says the site did meanwhile

The note says the site now has its own step-by-step two-factor page that calls the same `me` and `me-2fa-*` actions and `/assets/qrcode.js`, and that it uses the engine's components unchanged for the password, passkey and session pages. If the engine's component is reworked, the site can move back to it. I did not read that site's page.

# The wait

Point 1 of the same note is that the QR code appeared after about a minute on a site with many accounts. That is SM1699, an investigation under way. It is not part of this filing.

# What I did not check

The filing is written from the note. I read no code for it. The component's source, its states and the script that shows `enrol` and `cancel` are all unread.

# Points for the owner to rule

None are open on the three changes above. What the component shows between the steps, how a person who leaves part-way is shown the pending state again, and what a person who has not saved the codes sees are left to the design.

# Related

SM1699 (the wait in two-factor set-up). SM1715 (a security key as a second factor, which the component would later offer).
