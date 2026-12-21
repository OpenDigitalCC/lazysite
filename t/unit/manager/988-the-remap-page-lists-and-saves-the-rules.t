#!/usr/bin/perl
# n918 (SM1525 R1, ruling 312): THE MANAGER HAS A PAGE FOR THE URL REMAPPER'S
# RULES.
#
# remap-list and remap-save existed on the control API and nowhere in the
# manager, so an operator who wanted a host redirect wrote the rules file by
# hand or called the API. The page is the same two actions and no third: no new
# action, no new grant. What it must do, driven through the page's own
# JavaScript in node and through the real layout:
#
#   - the page renders;
#   - it reads the rules with remap-list and the domains it may name with
#     domains-list, and draws one domain's rules at a time;
#   - Save posts remap-save with the host and every rule as
#     { prefix, destination, code }, the shape the action takes;
#   - a refusal, from the list or from the save, is shown in the server's own
#     words, and a refusal that carries none is named by its cause;
#   - an empty prefix or destination is named before anything is sent;
#   - the nav entry is shown to an account holding manage_domains where the
#     extension is on, and to no one else, and the command palette agrees.
#
# Against main there is no page, no nav entry and no palette entry: all fail.
use strict;
use warnings;
use Test::More;
use File::Temp ();
use JSON::PP   ();
use Template;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child run_processor site_tempdir setup_test_site);
use PageScript ();

my $root = repo_root();
my $file = "$root/starter/manager/remap.md";
ok( -f $file, 'the URL remapper has a manager page' ) or TestHelper::cannot_run('no page');

# --- the page renders ---------------------------------------------------------
subtest 'the page renders' => sub {
    open my $in, '<', $file or return fail("read: $!");
    my $src = do { local $/; <$in> };
    close $in;
    $src =~ s/^auth:.*\n//m;    # the gate is the dispatcher's; this fixture has no session
    my $d = site_tempdir();
    setup_test_site($d);
    open my $out, '>', "$d/n918-remap.md" or return fail("write: $!");
    print {$out} $src;
    close $out;
    my $html = run_processor( $d, '/n918-remap' );
    like( $html, qr/id="remap-host"/,  'the domain picker is on it' );
    like( $html, qr/id="remap-rows"/,  'and the rules table' );
    like( $html, qr/id="remap-save"/,  'and Save' );
};

# --- the page's script, in node ----------------------------------------------
my ($node) = grep { -x } map { "$_/node" } split /:/, $ENV{PATH} // '';
($node) = grep { -x } map { "$_/nodejs" } split /:/, $ENV{PATH} // '' unless $node;

SKIP: {
    skip 'node not installed', 6 unless $node;
    my $page     = PageScript::page_source($file);
    my ($script) = $page =~ /<script>(.*)<\/script>/s;
    ok( $script, 'the page has its script' ) or TestHelper::cannot_run('no script');
    ( my $defs = $script ) =~ s/\nloadRemap\(\);\s*\z/\n/;

    my $dom = <<'JS';
function El(id) { this.id = id; this.textContent = ''; this.innerHTML = ''; this.hidden = false; this.value = ''; this.className = ''; this.disabled = false; }
var els = {};
var document = { getElementById: function (id) { return els[id] || (els[id] = new El(id)); } };
var sent = [], toasts = [], routes = {};
function mgShowWarning(m, e) { toasts.push([m, !!e]); }
function mgClearWarning() {}
var mgDirtyGuard = { set: function (k) { sent.push({ dirty: k }); }, clear: function () {} };
function fetch(url, opt) {
  var action = /action=([a-z-]+)/.exec(url)[1];
  sent.push({ action: action, method: (opt && opt.method) || 'GET', body: (opt && opt.body) || null });
  var o = routes[action];
  return Promise.resolve(mgFakeResp(o));
}
function tick() { return new Promise(function (r) { setTimeout(r, 10); }); }
function out(o) { console.log(JSON.stringify(o)); }
JS

    my $drive = <<'JS';
(async function () {
  routes['remap-list'] = { ok: 1, recorded: true, errors: [], rules: [
    { host: 'a.example', prefix: '/web', dest: 'https://b.example', code: 302, hits: 3, last_used: 1794466507 },
    { host: 'a.example', prefix: '/old', dest: '/new', code: 301, hits: 0, last_used: null },
    { host: 'c.example', prefix: '/x', dest: 'https://d.example', code: 302, hits: 0, last_used: null } ] };
  routes['domains-list'] = { ok: 1, domains: [ { host: 'a.example', is_primary: true }, { host: 'e.example' } ] };
  loadRemap();
  await tick(); await tick();
  out({ step: 'loaded', calls: sent.map(function (s) { return s.action + ' ' + s.method; }),
        hostHtml: els['remap-host'].innerHTML, rows: els['remap-rows'].innerHTML,
        bodyHidden: els['remap-body'].hidden });

  // edit the second rule, add a third, save
  edit(1, 'destination', 'https://new.example/path');
  edit(1, 'code', '302');
  addRule();
  edit(2, 'prefix', '/help');
  edit(2, 'destination', 'https://h.example');
  sent = [];
  routes['remap-save'] = { ok: 1, rules: 3 };
  routes['remap-list'] = { ok: 1, recorded: true, errors: [], rules: [   // what the server holds after the save
    { host: 'a.example', prefix: '/web', dest: 'https://b.example', code: 302, hits: 3, last_used: 1794466507 },
    { host: 'a.example', prefix: '/old', dest: 'https://new.example/path', code: 302, hits: 0, last_used: null },
    { host: 'a.example', prefix: '/help', dest: 'https://h.example', code: 302, hits: 0, last_used: null } ] };
  saveRules({ disabled: false });
  await tick(); await tick();
  out({ step: 'saved', sent: sent, outcome: els['remap-outcome'].textContent });

  // a rule with no destination is named, and nothing is sent
  sent = [];
  addRule();
  edit(3, 'prefix', '/half');
  saveRules(null);
  await tick();
  out({ step: 'incomplete', sent: sent, outcome: els['remap-outcome'].textContent });

  // the server refuses the save, with its reason
  removeRule(3);
  sent = [];
  routes['remap-save'] = { ok: 0, kind: 'invalid', error: "line 2: 'web' is not a path prefix starting with /" };
  saveRules(null);
  await tick();
  out({ step: 'refused', outcome: els['remap-outcome'].textContent, cls: els['remap-outcome'].className, reloaded: sent.some(function (s) { return s.action === 'remap-list'; }) });

  // a refusal that carries no reason is named by its cause
  routes['remap-save'] = { ok: 0, kind: 'forbidden' };
  saveRules(null);
  await tick();
  out({ step: 'bare', outcome: els['remap-outcome'].textContent });

  // the list is refused: the page says why instead of showing an empty card
  routes['remap-list'] = { ok: 0, kind: 'disabled', error: 'The URL remapper extension is switched off. An operator can enable it on the Extensions page.' };
  loadRemap();
  await tick();
  out({ step: 'off', empty: els['remap-empty'].textContent, emptyHidden: els['remap-empty'].hidden, bodyHidden: els['remap-body'].hidden });
})();
JS

    my $dir = File::Temp->newdir;
    open my $fh, '>', "$dir/t.js" or die "t.js: $!";
    print {$fh} $dom, PageScript::layout_js('mgJson') . PageScript::fake_response_js(), $defs, "\n", $drive;
    close $fh;
    my $run   = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
    my @lines = split /\n/, $run->{out};
    my %r     = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
    diag "node said: @lines" unless keys %r == 6;

    subtest 'it reads the rules and the domains, and draws one domain at a time' => sub {
        my $s = $r{loaded} or return fail('no result');
        is_deeply( $s->{calls}, [ 'remap-list GET', 'domains-list GET' ], 'remap-list, then domains-list' );
        ok( !$s->{bodyHidden}, 'the editor is shown' );
        like( $s->{hostHtml}, qr/a\.example \(2 rules\)/,  'a domain with rules says how many' );
        like( $s->{hostHtml}, qr/c\.example \(1 rule\)/,   'a domain only the rules name is still offered' );
        like( $s->{hostHtml}, qr/e\.example \(0 rules\)/,  'and a domain with none can be given some' );
        like( $s->{rows}, qr{value="/web".*value="https://b\.example"}s, 'the first domain\'s rules are drawn' );
        unlike( $s->{rows}, qr{/x}, 'another domain\'s rules are not' );
        like( $s->{rows}, qr/3, last /, 'with how often a rule was followed' );
    };

    subtest 'Save posts remap-save with the host and every rule' => sub {
        my $s = $r{saved} or return fail('no result');
        my ($post) = grep { ( $_->{action} // '' ) eq 'remap-save' } @{ $s->{sent} };
        ok( $post, 'remap-save was called' ) or return;
        is( $post->{method}, 'POST', 'by POST' );
        is_deeply( JSON::PP::decode_json( $post->{body} ),
            { host => 'a.example',
              rules => [
                { prefix => '/web',  destination => 'https://b.example',      code => 302 },
                { prefix => '/old',  destination => 'https://new.example/path', code => 302 },
                { prefix => '/help', destination => 'https://h.example',      code => 302 },
              ] },
            'the host, and each rule as prefix, destination and code' );
        is( $s->{outcome}, 'Saved 3 rules for a.example.', 'and says what was saved' );
    };

    subtest 'an incomplete rule is named and nothing is sent' => sub {
        my $s = $r{incomplete} or return fail('no result');
        is( scalar( grep { $_->{action} } @{ $s->{sent} } ), 0, 'no call was made' );
        is( $s->{outcome}, 'Rule 4 has no destination, so nothing was saved.', 'the rule and the cause' );
    };

    subtest 'a refused save shows the server\'s reason where the save was made' => sub {
        my $s = $r{refused} or return fail('no result');
        is( $s->{outcome}, "line 2: 'web' is not a path prefix starting with /", 'the refusal, word for word' );
        like( $s->{cls}, qr/mg-status-error/, 'as an error' );
        ok( !$s->{reloaded}, 'the edits are kept, not replaced by a reload' );
        my $b = $r{bare} or return fail('no bare result');
        like( $b->{outcome}, qr/needs Domains & site packages \(manage_domains\)/,
            'a refusal with no reason names the capability it needs' );
    };

    subtest 'a refused list says why instead of showing an empty card' => sub {
        my $s = $r{off} or return fail('no result');
        like( $s->{empty}, qr/The URL remapper extension is switched off\. An operator can enable it on the Extensions page\./,
            'the server\'s sentence' );
        ok( !$s->{emptyHidden}, 'is shown' );
        ok( $s->{bodyHidden}, 'and the editor is not' );
    };
}

# --- the nav and the palette, from the real layout ---------------------------
my $layout = "$root/starter/lazysite/manager/layout.tt";

sub render {
    my (%v) = @_;
    my $tt  = Template->new( ABSOLUTE => 1, EVAL_PERL => 0 );
    my $out = '';
    $tt->process( $layout, {
            page_title => 'T', site_name => 'Demo', request_uri => '/manager/files',
            enabled_extensions => { data => 1, stats => 1 }, auth_user => 'me', authenticated => 1,
            content => 'BODY', lazysite_version => '0.0.0', manager_caps => {}, %v,
        }, \$out ) or die 'TT: ' . $tt->error;
    return $out;
}

sub nav_has { my ($h) = @_; my ($nav) = $h =~ m{(<nav class="mg-nav".*?</nav>)}s; return $nav =~ m{href="/manager/remap"} ? 1 : 0 }
sub pal_has { my ($h) = @_; return $h =~ m{url: '/manager/remap'} ? 1 : 0 }

subtest 'the nav entry is shown only where the account may use the page' => sub {
    my $on = render( enabled_extensions => { remap => 1 }, manager_caps => { manage_domains => 1 } );
    ok( nav_has($on), 'extension on, manage_domains held: in the nav' );
    like( $on, qr{<a href="/manager/remap" >URL remapper</a>}, 'named for what it is' );
    ok( pal_has($on), '...and in the command palette' );

    my $nocap = render( enabled_extensions => { remap => 1 }, manager_caps => { manage_content => 1 } );
    ok( !nav_has($nocap), 'no manage_domains: not in the nav' );
    ok( !pal_has($nocap), '...nor the palette' );

    my $off = render( enabled_extensions => { data => 1 }, manager_caps => { manage_domains => 1 } );
    ok( !nav_has($off), 'extension off: not in the nav' );
    ok( !pal_has($off), '...nor the palette' );

    my $here = render( enabled_extensions => { remap => 1 }, manager_caps => { manage_domains => 1 },
        request_uri => '/manager/remap' );
    like( $here, qr{<a href="/manager/remap" class="active" aria-current="page">URL remapper</a>},
        'on its own page it is the current entry' );
};

done_testing();
