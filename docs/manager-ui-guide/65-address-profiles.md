---
title: "Address profiles"
brand: plain
---

# Address profiles

Governing capability: `manage_users` to read; the operator to change.

## Create and edit a profile

Where
: Access -> Address profiles

Do
: As the operator, choose New profile, name it (`office`), add a range
  (`203.0.113.0/24`) and a single address with notes, and save. Edit it, remove
  an entry, save again; then delete the profile.

Expect
: The profile appears with its entry count and its entries and notes, and no
  allow or deny of its own: that is chosen where a rule names it. Each save and
  delete is in the audit log, naming the profile and the addresses added or
  removed. An entry that is not an address or a range (`banana`, `10.0.0.0/33`,
  `0.0.0.0/0`) is refused by name and nothing is saved.

Negative
: An account with `manage_users` who is not the operator sees the profiles and
  no New, Edit or Delete controls, and a direct request to change one is refused
  with "Only the operator changes address profiles". An account without
  `manage_users` is refused the page's data with the capability named.

## One profile, allowed in one place and denied in another

Where
: Files -> a page's permissions card, Limited by address profile

Do
: Choose Allow for `office` on one page and Deny for `office` on another, and
  save each.

Expect
: The first page is served only to an address in `office`; the second is
  refused to one. Neither save is refused: a profile has no kind.

## A rule offers only the profiles that exist

Where
: Files -> a page's permissions card, Limited by address profile; Groups ->
  a group's Limited by address profile

Do
: Look at the choices, then send the same rule with a profile name the store does
  not carry (the control API, MCP `set_permissions`, or `lazysite acl set
  --addresses nosuchprofile`).

Expect
: The card has one row per existing profile, each Not used, Allow or Deny, and no
  field to type a name in. The typed rule is refused, naming the missing profile,
  and nothing is written. A rule that already carries a profile removed from the
  store is refused on its next save, naming it, until the name is set to Not used.

## Every setting that names a profile is picked from a list

Where
: Site settings (Config) -> Manager user interface, the four keys *Manager only
  from*, *Manager never from*, *Sign-in only from* and *Sign-in never from*;
  Extensions -> Bad-URL auto-blocker -> *Never block*; Handlers -> a handler
  whose type has an address-profile field (the Odoo binding's *Address profile*
  and *Session binding* fields); Files and Groups, as above.

Do
: Open each and look for a way to type a name. Choose a profile from the list,
  then remove it with its cross and choose another. Save.

Expect
: Each offers the profiles that exist and no text box. A chosen profile is a
  chip with a cross; the list offers the profiles not yet chosen. *Never block*
  also offers `none`, which stands alone. A profile named in the saved value that
  the store no longer holds is still shown, marked "(no such profile)", and is
  saved as it was until you remove it; the server still refuses a value naming a
  profile that does not exist. An account that may edit the setting but not
  list the profiles (Site settings alone, say) sees the names, and only the names;
  an account that holds only Forms, Data, Connectors or Notifications is given none,
  because no setting it can edit names a profile. A handler value saved before the
  one name rule that holds a capital or a dot stays shown as "(no such profile)" and
  its save is refused, naming the field and the name, until it is removed. The profile page keeps its text boxes, because that is where
  addresses are entered. The proxies a site trusts (`trusted_proxies`) are
  addresses and are still typed.

## A profile in use is not deleted by accident

Where
: Access -> Address profiles

Do
: Delete a profile that a page or rule still names.

Expect
: The delete is refused, naming the rules that use the profile. There is no way
  past the refusal (ruling 234): take the profile out of those rules first. A
  profile in use may still be changed.

## A profile store that cannot be read

Where
: Access -> Address profiles

Do
: Damage `lazysite/auth/address-profiles.json` (truncate it) and open the page.

Expect
: The page says the store does not decode and that every rule naming an address
  profile refuses until it is repaired; it does not show an empty table.

Negative
: Saving a profile while the store is broken is refused rather than written
  over the other profiles.
