---
title: Pay for your order
subtitle: Pay by card for the order the shop sent you a link to.
auth: none
search: false
query_params:
  - order
  - access_token
---

<!-- SM1480 decision 5: THE PAY LINK FOR A QUOTATION. A customer who phones is sent a link,
     https://<site>/pay?order=<the order's reference>&access_token=<its access token>, and pays on
     the site while on the phone. Staff never take card details.

     THIS PAGE CARRIES NO AMOUNT, NO CURRENCY AND NO PRICE, and must not be given one: the amount is
     Odoo's, read by the payments endpoint from the order and token below (pay.payable) when the
     button is pressed, and the visitor sees it on the card page. It sends the link's order and
     access token to the payments start route, and nothing else of the link. THIS FILE IS THE
     PAYMENTS EXTENSION'S: it is served at the page payments_pay_page names while the extension
     is on, and is never edited in place. The wording is the site's to change in a page of its
     own at that path (the payments-pay-page-copy action copies this one there), which wins. A copy keeps the
     form's action, its three hidden fields and the script's two routes: they are what the
     endpoint needs. Nothing on the page is a link's own text: both values reach
     it already escaped. -->

[% IF query.order && query.access_token %]

<p>You are paying for order <strong>[% query.order %]</strong> by card. The card is entered on
the payment provider's page: this site never sees it. The amount is the order's, as the shop
holds it.</p>

<form method="POST" action="/cgi-bin/lazysite-pay.pl?start=1" class="pay-form" data-ls-pay-link>
  <input type="hidden" name="order" value="[% query.order %]">
  <input type="hidden" name="access_token" value="[% query.access_token %]">
  <input type="hidden" name="visitor_token" value="">
  <button type="submit" disabled>Pay by card</button>
</form>
<p class="pay-note" id="pay-note" role="status" hidden></p>
<noscript><p>Paying by card needs JavaScript. Ask the shop to take your order another way.</p></noscript>

<script>
(function () {
  var form = document.querySelector('form[data-ls-pay-link]');
  var note = document.getElementById('pay-note');
  if (!form || !note) return;
  var button = form.querySelector('button');
  var SAID = {
    'not-found': 'That order was not found. Ask the shop for a new link.',
    'changed': 'The order has changed since the link was sent. Ask the shop for a new link.',
    'rate': 'Too many payments were started just now. Wait a little and try again.',
    'cancelled': 'This order was cancelled.',
    'already-paid': 'This order has already been paid.',
    'expired': 'This order has expired. Ask the shop for a new link.',
    'nothing-to-pay': 'There is nothing to pay on this order.'
  };
  function say(text) { note.textContent = text; note.hidden = false; }
  fetch('/cgi-bin/lazysite-pay.pl?csrf=1', { credentials: 'same-origin' })
    .then(function (r) { return r.json(); })
    .then(function (d) {
      if (!d || !d.visitor_token) { say('Paying is not available just now. Try again in a moment.'); return; }
      form.elements.visitor_token.value = d.visitor_token;
      button.disabled = false;
    })
    .catch(function () { say('Paying is not available just now. Try again in a moment.'); });
  form.addEventListener('submit', function (ev) {
    ev.preventDefault();
    button.disabled = true;
    note.hidden = true;
    var body = { order: form.elements.order.value, access_token: form.elements.access_token.value, visitor_token: form.elements.visitor_token.value };
    fetch(form.action, { method: 'POST', credentials: 'same-origin', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      .then(function (r) { return r.json(); })
      .then(function (d) {
        if (d && d.ok && d.url) { window.location.href = d.url; return; }
        button.disabled = false;
        say(SAID[d && d.reason] || SAID[d && d.kind] || 'The payment could not be started just now. Try again in a moment.');
      })
      .catch(function () { button.disabled = false; say('The payment could not be started just now. Try again in a moment.'); });
  });
})();
</script>

[% ELSE %]

<p>This page opens from the link the shop sent you, and that link is missing the order or its
key. Ask the shop to send it again.</p>

[% END %]
