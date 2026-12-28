#!/usr/bin/perl
# SM1677 (step 1): AN ADDRESS PROFILE IS PICKED FROM A LIST, ON EVERY MANAGER PAGE.
#
# One helper, mgProfileSelect() in the shared manager layout, draws every control that
# names an address profile (t/lint/2677 holds the pages to it). Driven in node through
# the layout's own code (PageScript::profile_picker_js) and each page's own functions,
# with stand-in documents:
#
# - a multiple choice (the Config keys, an extension's field, a handler's field) offers
#   the profiles that exist and not the ones already chosen, shows a chosen name the store
#   does not hold marked "(no such profile)", and KEEPS it in what is saved
# - what is saved is the value the free-text box held: a value that came in as a string
#   is held exactly until the operator changes it, then it is the comma list
# - `none` is offered only where the setting takes it, and stands alone
# - adding and removing redraw from the one list and fire `change`, so a page's dirty
#   tracking and save see it
# - names that could not be read are not called missing, and nothing is typed instead
# - the one route (address-profile-names) is what mgLoadProfiles reads
# - the Config page's four keys, the blocker's `bad_url_exempt` (through the extension
#   settings page, which knows the field type and not the extension) and a handler's
#   address_profiles field are drawn by it
# The Files and Groups rows (allow/deny) are t/unit/manager/360 and 440.
use strict;
use warnings;
use Test::More;
use File::Temp ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use PageScript ();

my $root = repo_root();
chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
plan skip_all => 'node not installed' unless length $node && -x $node;

my $dir = File::Temp->newdir;

# The extension's descriptor as the manager reads it: run, not parsed.
my $exempt_json = do {
    require JSON::PP;
    my $d = JSON::PP::decode_json(`\Q$^X\E \Q$root/extensions/bad-url-blocker.pl\E --describe`);
    my ($f) = grep { $_->{key} eq 'bad_url_exempt' } @{ $d->{config_schema} };
    JSON::PP->new->canonical->encode( { descriptor => $d, field => $f } );
};

my $config   = PageScript::page_source("$root/starter/manager/config.md");
my $extcfg   = PageScript::page_source("$root/starter/manager/extension-config.md");
my $handlers = PageScript::page_source("$root/starter/manager/handlers.md");
my ($schema) = $config =~ /(var SITE_SCHEMA = \[.*?\n\];)/s or die 'no SITE_SCHEMA in config.md';

my $js = join "\n",
    PageScript::profile_picker_js(),
    $schema,
    'var availableLayouts = null; var SERVICE_PRESETS = {}; var location = { protocol: "https:", host: "x" };',
    PageScript::extract_function( $config,   'esc' ),
    PageScript::extract_function( $config,   'renderSiteForm' ),
    'var API = "/api";',
    ;

# The extension page and the handlers page each have their own esc; keep theirs apart.
my $extjs = join "\n", PageScript::extract_function( $extcfg, 'renderForm' ), PageScript::extract_function( $extcfg, 'renderRecords' );
my $handlerjs = join "\n", PageScript::extract_function( $handlers, 'fieldFor' ), PageScript::extract_function( $handlers, 'pickField' ),
    PageScript::extract_function( $handlers, 'collectHandler' ), PageScript::extract_function( $handlers, 'val' ),
    PageScript::extract_function( $handlers, 'checked' ),
    PageScript::extract_function( $handlers, 'escHtml' );

my $test = <<'JS';
function out(o) { console.log(JSON.stringify(o)); }
function hiddenOf(html) { var m = /<input type="hidden"[^>]*value="([^"]*)"/.exec(html); return m ? m[1] : null; }
function addOptions(html) {
  var m = /<select class="mg-inp mg-profile-add"[^>]*>(.*?)<\/select>/.exec(html);
  if (!m) return null;
  var o = [], re = /<option value="([^"]*)"/g, x;
  while ((x = re.exec(m[1]))) if (x[1]) o.push(x[1]);
  return o;
}
function chipsOf(html) { var o = [], re = /<span class="mg-chip[^"]*" data-profile="([^"]*)"/g, x; while ((x = re.exec(html))) o.push(x[1]); return o; }

mgSetProfiles([ { name: 'office' }, { name: 'vpn' }, { name: 'dmz' } ]);

// 1. a multiple choice
var h = mgProfileSelect({ name: 'manager_addresses', id: 'cfg-manager_addresses', value: 'office, ghost' });
out({ step: 'multi', hidden: hiddenOf(h), chips: chipsOf(h), offered: addOptions(h),
      ghostMarked: /ghost \(no such profile\)/.test(h), officeMarked: /office \(no such profile\)/.test(h),
      named: /<input type="hidden" name="manager_addresses" id="cfg-manager_addresses"/.test(h),
      freeText: /type="text"/.test(h), impact: (h.match(/data-impact="edit"/g) || []).length,
      noneOffered: /value="none"/.test(h) });

// 2. none only where the setting takes it
var hn = mgProfileSelect({ name: 'bad_url_exempt', value: '', none: true });
var hn2 = mgProfileSelect({ name: 'bad_url_exempt', value: 'none', none: true });
out({ step: 'none', offered: addOptions(hn), held: hiddenOf(hn2), chips: chipsOf(hn2), offeredAfter: addOptions(hn2) });

// 3. changes
out({ step: 'next',
      add: mgProfileNext('office', 'add', 'vpn'), addDup: mgProfileNext('office,vpn', 'add', 'vpn'),
      addNone: mgProfileNext('office,vpn', 'add', 'none'), addToNone: mgProfileNext('none', 'add', 'dmz'),
      remove: mgProfileNext('office,ghost,vpn', 'remove', 'ghost'), removeLast: mgProfileNext('office', 'remove', 'office'),
      fromSpaces: mgProfileNext(' office , vpn ', 'add', 'dmz') });

// 4. the DOM glue, on a stand-in: the picker is redrawn from the one list and fires change
function Node(html, parent) { this.html = html; this.parent = parent; this.children = {}; }
var fired = [], page = { wraps: [] };
function standIn(html) {
  var n = { html: html, attrs: {} };
  var m = /<span class="mg-profile-pick"([^>]*)>/.exec(html);
  var re = /data-([a-z]+)="([^"]*)"/g, x;
  while ((x = re.exec(m[1]))) n.attrs['data-' + x[1]] = x[2].replace(/&amp;/g, '&');
  n.hidden = { value: hiddenOf(html).replace(/&amp;/g, '&'), dispatchEvent: function (e) { fired.push(e.type + ':' + e.bubbles); } };
  n.getAttribute = function (a) { return a in n.attrs ? n.attrs[a] : null; };
  n.querySelector = function (q) { return /hidden/.test(q) ? n.hidden : { focus: function () { fired.push('focus'); } }; };
  n.insertAdjacentHTML = function (where, h) { page.drawn = h; page.fresh = standIn(h); };
  Object.defineProperty(n, 'previousElementSibling', { get: function () { return page.fresh; } });
  n.parentNode = { removeChild: function () { page.removed = true; } };
  return n;
}
function Event(type, o) { this.type = type; this.bubbles = !!(o && o.bubbles); }
var start = mgProfileSelect({ name: 'k', id: 'k1', value: 'office,ghost', none: true });
var wrap = standIn(start);
var sel = { value: 'vpn', closest: function () { return wrap; } };
mgProfileAdd(sel);
var afterAdd = { drawn: hiddenOf(page.drawn), chips: chipsOf(page.drawn), removed: !!page.removed, fired: fired.slice(),
  keepsId: /id="k1"/.test(page.drawn), keepsNone: /value="none"/.test(page.drawn) };
page.removed = false; fired = [];
var wrap2 = page.fresh;
mgProfileRemove({ getAttribute: function () { return 'ghost'; }, closest: function () { return wrap2; } });
var afterRemove = { drawn: hiddenOf(page.drawn), chips: chipsOf(page.drawn), ghostGone: !/ghost/.test(page.drawn) };
page.removed = false; fired = [];
mgProfileAdd({ value: '', closest: function () { return wrap2; } });
out({ step: 'glue', afterAdd: afterAdd, afterRemove: afterRemove, emptyChoiceDoesNothing: page.removed === false && fired.length === 0 });

// 5. single
var one = mgProfileSelect({ mode: 'single', name: 's', id: 's1', value: 'vpn' });
var oneGhost = mgProfileSelect({ mode: 'single', name: 's', value: 'ghost' });
out({ step: 'single', select: /<select class="mg-inp mg-profile-one" name="s" id="s1">/.test(one),
      selected: /<option value="vpn" selected>/.test(one), ghost: /<option value="ghost" selected>ghost \(no such profile\)<\/option>/.test(oneGhost),
      count: (one.match(/<option /g) || []).length });

// 6. names not read, and names read but none
mgSetProfiles(null);
var unread = mgProfileSelect({ name: 'k', value: 'office' });
mgSetProfiles([]);
var empty = mgProfileSelect({ name: 'k', value: '' });
out({ step: 'unread', marked: /no such profile/.test(unread), kept: hiddenOf(unread), disabled: /<select[^>]* disabled>/.test(unread),
      says: /could not be read/.test(unread), emptyDisabled: /<select[^>]* disabled>/.test(empty), emptySays: /No address profiles yet/.test(empty) });

// 7. escaping
mgSetProfiles([ 'a"b', '<i>' ]);
var esc1 = mgProfileSelect({ name: 'k', value: '' });
out({ step: 'escape', raw: /<i>/.test(esc1), quoted: /value="a"b"/.test(esc1), escaped: /&lt;i&gt;/.test(esc1) && /a&quot;b/.test(esc1) });

// 8. the one route
var urls = [];
function fetch(u, o) { urls.push(u); return Promise.resolve({ ok: true, status: 200, redirected: false,
  headers: { get: function () { return 'application/json'; } },
  text: function () { return Promise.resolve(JSON.stringify({ ok: true, names: ['office', 'vpn'] })); },
  json: function () { return Promise.resolve({ ok: true, names: ['office', 'vpn'] }); } }); }
window.mgJson = function (r) { return r.json(); };
(async function () {
  var names = await mgLoadProfiles();
  var after = mgProfileSelect({ name: 'k', value: '' });
  fetch = function () { return Promise.reject(new Error('down')); };
  var failed = await mgLoadProfiles();
  var afterFail = mgProfileSelect({ name: 'k', value: 'office' });
  out({ step: 'load', urls: urls, names: names, offered: addOptions(after), failed: failed, unmarked: !/no such profile/.test(afterFail) });
  run();
})();

function run() {
// 9. the Config page's four keys, from the page's own schema and form
mgSetProfiles([ 'office', 'vpn', 'dmz' ]);
var form = renderSiteForm({ manager_addresses: 'office, vpn', manager_addresses_deny: 'ghost', signin_addresses: '', signin_addresses_deny: 'dmz',
                            trusted_proxies: '10.0.0.0/8' });
var fields = {};
['manager_addresses', 'manager_addresses_deny', 'signin_addresses', 'signin_addresses_deny'].forEach(function (k) {
  var m = new RegExp('<input type="hidden" name="' + k + '" id="cfg-' + k + '" value="([^"]*)"').exec(form);
  var typed = new RegExp('<input type="text" name="' + k + '"').test(form);
  fields[k] = { picker: !!m, held: m ? m[1] : null, typed: typed };
});
out({ step: 'config', fields: fields, proxiesStillText: /<input type="text" name="trusted_proxies" value="10.0.0.0\/8"/.test(form),
      ghostMarked: /ghost \(no such profile\)/.test(form) });
}
JS

# The extension and handlers pages are separate scripts (each has its own escaping).
my $ext_test = <<'JS';
var DATA = __DATA__;
function out(o) { console.log(JSON.stringify(o)); }
function esc(s) { return (s||'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&#39;'); }
function renderRecords() { return ''; }
mgSetProfiles([ 'office', 'vpn' ]);
var f = DATA.field;
var html = renderForm({ id: 'bad-url-blocker', config_schema: [ f ] }, { bad_url_exempt: 'office,ghost' });
var m = /<input type="hidden" name="bad_url_exempt" value="([^"]*)"/.exec(html);
var none = renderForm({ id: 'bad-url-blocker', config_schema: [ f ] }, { bad_url_exempt: 'none' });
var plain = renderForm({ id: 'x', config_schema: [ { key: 'y', label: 'Y', type: 'address_profiles' } ] }, { y: 'vpn' });
out({ step: 'ext', type: f.type, noneFlag: f.none, validates: f.validate,
      picker: !!m, held: m ? m[1] : null, typed: /<input type="text" name="bad_url_exempt"/.test(html),
      ghostMarked: /ghost \(no such profile\)/.test(html), noneOffered: /<option value="none">none<\/option>/.test(html),
      noneHeld: /<input type="hidden" name="bad_url_exempt" value="none"/.test(none),
      noneNotOffered: !/<option value="none">none<\/option>/.test(none),
      anyExtension: /<input type="hidden" name="y" value="vpn"/.test(plain) && !/<option value="none">/.test(plain) });
JS

my $handler_test = <<'JS';
function out(o) { console.log(JSON.stringify(o)); }
mgSetProfiles([ 'office', 'vpn' ]);
var f = { key: 'from_profiles', label: 'From', type: 'address_profiles', slot: 'allow', note: 'who' };
var html = fieldFor('h-a', f, 'office,ghost');
var secret = { key: 'x', label: 'X', type: 'text' };
var fake = { 'f-h-a-from_profiles': { value: 'office,ghost,vpn' }, 'f-h-a-name': { value: 'n' }, 'f-h-a-enabled': { checked: true } };
var document = { getElementById: function (id) { return fake[id] || null; } };
function typeDef() { return { schema: [ f ] }; }
function handlerById() { return { id: 'a', type: 'probe' }; }
var rec = collectHandler('h-a', false);
out({ step: 'handler', picker: /<input type="hidden" name="f-h-a-from_profiles" id="f-h-a-from_profiles" value="office,ghost"/.test(html),
      typed: /<input class="mg-inp" type="text" id="f-h-a-from_profiles"/.test(html), ghost: /ghost \(no such profile\)/.test(html),
      help: /who/.test(html), saved: rec.from_profiles });
JS

# A card is never drawn before the names arrive (Files and Handlers). The names are held
# back by a fetch that answers late; what each page draws is recorded when it draws.
my $files  = PageScript::page_source("$root/starter/manager/files.md");
my $wait_js = <<'JS';
function out(o) { console.log(JSON.stringify(o)); }
var log = [], release;
var API = '/api';
window.mgJson = function (r) { return r.json(); };
function answer(v) { return { ok: true, status: 200, redirected: false, headers: { get: function () { return 'application/json'; } },
  text: function () { return Promise.resolve(JSON.stringify(v)); }, json: function () { return Promise.resolve(v); } }; }
var names = new Promise(function (r) { release = r; });
function fetch(u) {
  if (/address-profile-names/.test(u)) return names.then(function () { return answer({ ok: true, names: ['office'] }); });
  return Promise.resolve(answer({ ok: true, users: [], groups: [], handlers: [], types: [], forms: {}, schedule: [] }));
}
var PRINCIPALS = {}; var HANDLERS = [], TYPES = [], FORMS = {}, NOTIFY = {}, QUARANTINE = {}, SCHEDULE = [], FLOOR = 300;
function showStatus() {} function renderSchedule() {} function renderForms() {} function openRequestedForm() {}
function loadOutbox() {} function loadSpam() {}
function renderHandlers() { log.push(mgProfileSelect({ name: 'k', value: '' }).indexOf('value="office"') >= 0 ? 'offers office' : 'no names'); }
(async function () {
  var done = false;
  var p = __CALL__.then(function () { done = true; });
  await new Promise(function (r) { setTimeout(r, 20); });
  var before = { done: done, log: log.slice() };
  release();
  await p;
  await new Promise(function (r) { setTimeout(r, 20); });
  out({ step: 'wait', before: before, after: { done: done, log: log.slice() }, offered: mgProfileSelect({ name: 'k', value: '' }).indexOf('value="office"') >= 0 });
})();
JS
{
    my $fl = join "\n", PageScript::profile_picker_js(), PageScript::extract_function( $files, 'loadPrincipals' ),
        ( $wait_js =~ s/__CALL__/loadPrincipals()/r );
    my @o = run_node( 'wait-files', $fl );
    my ($line) = grep {/"step":"wait"/} @o;
    my $o = eval { JSON::PP::decode_json( $line // '' ) } // {};
    subtest 'the Files page is not drawn before the names are read' => sub {
        ok $o->{before} && !$o->{before}{done}, 'the page\'s load has not finished while the names are still coming';
        ok $o->{after} && $o->{after}{done}, 'it finishes once they have arrived';
        ok $o->{offered}, 'and the picker then offers them';
    };
}
{
    my $hl = join "\n", PageScript::profile_picker_js(),
        'var PROFILES_READY = Promise.resolve();',
        PageScript::extract_function( $handlers, 'loadChoices' ), PageScript::extract_function( $handlers, 'load' ),
        'var TABLES = null, CONNECTORS = null; function typeDef() {}',
        ( $wait_js =~ s/__CALL__/(loadChoices(), load(), PROFILES_READY)/r );
    my @o = run_node( 'wait-handlers', $hl );
    my ($line) = grep {/"step":"wait"/} @o;
    my $o = eval { JSON::PP::decode_json( $line // '' ) } // {};
    subtest 'the handlers page draws its handlers only after the names are read' => sub {
        ok $o->{before} && !@{ $o->{before}{log} }, 'nothing is drawn while the names are still coming';
        is_deeply $o->{after}{log}, ['offers office'], 'drawn once they have arrived, with the profiles on offer';
        ok $o->{offered}, 'and the picker offers them';
    };
}


sub run_node {
    my ( $name, $code ) = @_;
    open my $fh, '>', "$dir/$name.js" or die "$name.js: $!";
    print {$fh} $code;
    close $fh;
    return split /\n/, `\Q$node\E \Q$dir/$name.js\E 2>&1`;
}
require JSON::PP;
my @lines = run_node( 'main', "$js\n$test" );
( my $ext_code = $ext_test ) =~ s/__DATA__/$exempt_json/;
push @lines, run_node( 'ext', join( "\n", PageScript::profile_picker_js(), $extjs, $ext_code ) );
push @lines, run_node( 'handler', join( "\n", PageScript::profile_picker_js(), $handlerjs, $handler_test ) );
my %r = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
diag "node said: @lines" unless keys %r == 11;

subtest 'a multiple choice offers the profiles, marks a missing one and keeps it' => sub {
    my $s = $r{multi} or return fail('no result');
    is $s->{hidden}, 'office, ghost', 'the value that came in is held exactly, as the text box held it';
    is_deeply $s->{chips}, [ 'office', 'ghost' ], 'each name held is a chip';
    is_deeply $s->{offered}, [ 'vpn', 'dmz' ], 'the add list offers the profiles that exist and are not yet chosen';
    ok $s->{ghostMarked}, 'a name the store does not hold is marked';
    ok !$s->{officeMarked}, '...and one it holds is not';
    ok $s->{named}, 'the hidden field carries the setting\'s name and id, as the text box did';
    ok !$s->{freeText}, 'and there is no text box to type a name into';
    is $s->{impact}, 3, 'each control declares its impact (lint 109)';
    ok !$s->{noneOffered}, '`none` is not offered where the setting does not take it';
};

subtest '`none` is offered where the setting takes it, and stands alone' => sub {
    my $s = $r{none} or return fail('no result');
    is_deeply $s->{offered}, [ 'office', 'vpn', 'dmz', 'none' ], 'offered last, beside the profiles';
    is $s->{held}, 'none', 'a held `none` is kept';
    is_deeply $s->{chips}, ['none'], 'and shown';
    is_deeply $s->{offeredAfter}, [ 'office', 'vpn', 'dmz' ], 'and not offered again';
    my $n = $r{next} or return fail('no result');
    is $n->{addNone}, 'none', 'adding none clears the profiles';
    is $n->{addToNone}, 'dmz', 'adding a profile clears none';
};

subtest 'a change is one list' => sub {
    my $n = $r{next} or return fail('no result');
    is $n->{add},      'office,vpn',   'add';
    is $n->{addDup},   'office,vpn',   'adding a name already held changes nothing';
    is $n->{remove},   'office,vpn',   'remove a name, the rest kept in order (a missing name is removed only by the operator)';
    is $n->{removeLast}, '',           'removing the last leaves an empty value, which the server reads as unset';
    is $n->{fromSpaces}, 'office,vpn,dmz', 'a value typed with spaces is normalised on the first change';
};

subtest 'the picker is redrawn from the one list and fires change' => sub {
    my $g = $r{glue} or return fail('no result');
    is $g->{afterAdd}{drawn}, 'office,ghost,vpn', 'add: what is saved is the list with the name added; a missing name is kept';
    ok $g->{afterAdd}{removed}, 'the old picker is replaced';
    ok( ( grep { $_ eq 'change:true' } @{ $g->{afterAdd}{fired} } ), 'the hidden field fires a bubbling change' );
    ok $g->{afterAdd}{keepsId} && $g->{afterAdd}{keepsNone}, 'the id and the none option survive the redraw';
    is $g->{afterRemove}{drawn}, 'office,vpn', 'remove: the missing name goes only when the operator removes it';
    ok $g->{afterRemove}{ghostGone}, '...and is no longer shown';
    ok $g->{emptyChoiceDoesNothing}, 'choosing the empty option changes nothing';
};

subtest 'a single choice' => sub {
    my $s = $r{single} or return fail('no result');
    ok $s->{select}, 'one <select> of the given name and id';
    ok $s->{selected}, 'the held profile is selected';
    ok $s->{ghost},    'a held name that is no profile is kept and marked';
    is $s->{count}, 4, 'the empty choice and the three profiles';
};

subtest 'unread names are not called missing, and nothing is typed' => sub {
    my $s = $r{unread} or return fail('no result');
    ok !$s->{marked}, 'names not read: a held name is not marked missing';
    is $s->{kept}, 'office', '...and is kept';
    ok $s->{disabled} && $s->{says}, 'the add list is disabled and says the profiles could not be read';
    ok $s->{emptyDisabled} && $s->{emptySays}, 'no profiles: the add list is disabled and says so';
};

subtest 'names are escaped' => sub {
    my $s = $r{escape} or return fail('no result');
    ok !$s->{raw} && $s->{escaped}, 'markup in a name is escaped';
};

subtest 'every page reads the names by the one route' => sub {
    my $s = $r{load} or return fail('no result');
    is_deeply $s->{urls}, ['/cgi-bin/lazysite-manager-api.pl?action=address-profile-names'],
        'address-profile-names, the names alone';
    is_deeply $s->{names},   [ 'office', 'vpn' ], 'and they become the picker\'s list';
    is_deeply $s->{offered}, [ 'office', 'vpn' ], '...offered';
    is $s->{failed}, undef, 'a failed read leaves them unread (null), not empty';
    ok $s->{unmarked}, '...so a held name is not called missing';
};

subtest 'the four Config keys are picked from the list' => sub {
    my $s = $r{config} or return fail('no result');
    for my $k (qw(manager_addresses manager_addresses_deny signin_addresses signin_addresses_deny)) {
        ok $s->{fields}{$k}{picker},  "$k is the picker";
        ok !$s->{fields}{$k}{typed}, "$k is not a text box";
    }
    is $s->{fields}{manager_addresses}{held}, 'office, vpn', 'a held value is saved as it was (the dirty check sees no change)';
    is $s->{fields}{signin_addresses}{held},  '',            'an unset key stays empty';
    ok $s->{ghostMarked}, 'a name that is no profile is marked';
    ok $s->{proxiesStillText}, 'trusted_proxies is unchanged (addresses, until a later step)';
};

subtest 'an extension field of type address_profiles, and the blocker\'s bad_url_exempt' => sub {
    my $s = $r{ext} or return fail('no result');
    is $s->{type}, 'address_profiles', 'the blocker declares bad_url_exempt with the field type';
    ok $s->{noneFlag}, '...and that its setting takes none';
    like $s->{validates}, qr/validate_exempt/, '...and keeps its validator';
    ok $s->{picker} && !$s->{typed}, 'the settings page draws it with the picker';
    is $s->{held}, 'office,ghost', 'a held value is saved as it was';
    ok $s->{ghostMarked}, 'a missing name is marked';
    ok $s->{noneOffered}, 'none is offered because the descriptor says it is taken';
    ok $s->{noneHeld} && $s->{noneNotOffered}, 'a held none is kept';
    ok $s->{anyExtension}, 'the page knows the type, not the extension: any extension\'s field is drawn the same, with no none';
};

subtest 'a handler field of type address_profiles' => sub {
    my $s = $r{handler} or return fail('no result');
    ok $s->{picker} && !$s->{typed}, 'drawn by the picker, with the id the save reads';
    ok $s->{ghost}, 'a missing name is marked';
    ok $s->{help},  'the field\'s note is kept';
    is $s->{saved}, 'office,ghost,vpn', 'the save reads the picker\'s value';
};

done_testing;
