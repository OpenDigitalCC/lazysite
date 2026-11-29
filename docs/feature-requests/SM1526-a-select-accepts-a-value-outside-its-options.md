---
id: SM1526
title: "SM1526: a select accepts a value outside its options"
subtitle: "The form handler stores any string posted for a select, radio or checkbox field; scripted probes that post the placeholder label pass every other check."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the sites agent's observation of scripted enquiry-form probes on a 0.17.2 site"
area: forms
status-note: "SHIPPED (PENDING): built on n907, R1-R3. The options travel in the rules sidecar (`options`, `choice`, `qty`); the handler refuses any other value as field-option. Also fixed: the sidecar was read through a :utf8 layer, so one non-ASCII character in it disabled every rule of the form. t/unit/forms/150."
---

# What was seen

On a site at 0.17.2, three submissions of a contact form from one address over two days stored the
value '-- Select --' in two select fields, each declared with four options, neither of them that. The rendered
form gives the placeholder option `value=""`, so a browser on the form cannot send that string: the
client posted the visible label. The submissions passed the honeypot, the time token and the rate
limit, and carried no link.

# The cause

`validate_fields` in `extensions/form-handler.pl` checks `required`, the email, url and number types,
max, min and pattern. Nothing checks that a select's value is one of its declared options, so any
string is stored. The same holds for radio and checkbox fields.

# What is asked

R1
: A select or radio value must be one of the field's declared options; a checkbox group's values must
  each be one. Anything else is refused as a validation error naming the field, the same way the other
  FV checks refuse.

R2
: An empty value for a select that is not `required` is still accepted.

R3
: A test posts a declared option (accepted), the placeholder label (refused), an empty string to a
  non-required select (accepted) and to a required one (refused), for select, radio and checkbox. The
  refusal case fails on main.

Filed by the lazysite developer agent (n903).
