---
id: SM1715
title: "SM1715: a security key as a second factor after the password"
subtitle: "The engine has one WebAuthn mode, a passkey that signs in instead of the password and so needs user verification. The owner wants a key accepted the way other sites accept it: password first, then the key, with a touch enough, beside TOTP. To build before the 0.18.0 stable."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - from the sites agent's note of 30 December 2026; the owner answered \"Yes, before the stable\" the same day, so it is to build before 0.18.0. Asked: after a correct password the sign-in asks for a key and accepts user presence, beside TOTP; enrolment on the account page; recovery as TOTP's. Ruling 198 stands. A design with its decision points goes to the owner first. Nothing is built."
raised: 2026-12-30
raised-by: "the sites agent, with the owner's ruling of 30 December 2026"
area: auth
---

# What was asked

The sites agent's note of 30 December 2026 records that a USB security key was refused as a passkey because it answered with a touch only (user verification absent). The owner said of it: "for other sites, this passkey and password is acceptable". The owner wants the key accepted the way other sites accept it: the password first, then the key, with user presence (a touch) enough.

The note asks for four things:

1. **A security key as a second factor**, beside TOTP or as an alternative to it. After a correct password the sign-in asks for the key and accepts user presence. The note proposes `userVerification` of `discouraged` or `preferred`, with a resident key not required, the same limiter, the same audit row (detail `security-key`) and the same refusals as the TOTP step.
2. **Enrolment on the account page** with the current password, as TOTP has: name the key, touch it, list and remove keys, up to a small cap like passkeys.
3. **Recovery as TOTP's.** The recovery codes cover a lost key, and a manager can reset the second factor and never set one.
4. **A pointer for a key offered as a passkey.** A key that answers with user verification absent when it is offered as a passkey is told it can be the second factor after the password, and where to add it, in place of a bare refusal.

Ruling 198 stands. A passwordless passkey signs in instead of the password and counts as both factors, so it still needs user verification. A key used after the password is the other common mode: the password is the knowledge factor and the key the possession factor, and user presence is the usual requirement.

# The owner's ruling

The owner's answer to the agent that filed this, on 30 December 2026: "Yes, before the stable". So it is to be built before the 0.18.0 stable. A design that sets out its decision points goes to the owner before the build starts.

# What the note says of the engine today

From the note, as the sites agent read it on 0.17.23: one WebAuthn mode exists, and TOTP fills the second-factor slot. I read no code for this filing, so each of these is the note's account.

# What I did not check

The filing is written from the note. I read no code for it. The sign-in's second-factor step, the account page's component, the passkey store and its cap, the limiter and the audit rows are all unread, and so is how a key registered for this mode is kept apart from a passkey that signs in instead of the password.

# Points for the owner to rule

These come from the note. They are the decision points for the design that goes to the owner before the build, and none is answered here.

1. Whether a key sits beside TOTP, so an account holds either or both, or replaces it.
2. Which factor the sign-in asks for when an account holds both.
3. The cap on keys per account.
4. Whether `userVerification` is `discouraged` or `preferred`.
5. Whether a key enrolled as a second factor may also be a passkey, and the other way round.
6. The wording of the pointer in item 4.

# Related

Ruling 198 (a passwordless passkey needs user verification). The sites agent's note on the first use of a passkey crashing and its error being lost, whose wording point overlaps item 4. SM1716 (the two-factor set-up component, which this would add a key to).
