#!/usr/bin/perl
# SM1662 step 6: A VISITOR'S AI READS A LISTED FORM'S FIELDS BEFORE IT SUBMITS, AND WHAT
# IS LISTED IS WHAT THE HANDLER ENFORCES.
#
# The real door (lazysite-mcp.pl) is run as a subprocess against a temporary site with
# `mcp_public` on, the shipped `publictools` and `form-handler` extensions switched on and
# no Authorization header. The forms are real: the site's own engine renders each page, which
# writes the form's rules file beside its conf (the source the handler validates against), and
# `publictools_form_fields` reads that file. A stub engine stands in only where a test needs a
# page the engine would not write (two forms, another action, a hand-made rules file).
#
# Held, one subtest each:
#   - a listed form: its fields with label, type, required and the limits it declares; the
#     protocol fields, the honeypot, a hidden field and a file field are not listed; a
#     submission built from the listing alone is accepted by the real handler and one that
#     breaks a listed limit is refused for that field;
#   - a form not listed, a gated page, an absent page, a page with two forms or none, an
#     action that is another host, a bad address and the handler off: each answered byte for
#     byte as publictools_submit_form answers it;
#   - nothing of the conf (the delivery address, the spam words, the verify secret) and no
#     protocol field is anywhere in the whole serialised answer, and the answer's keys are a
#     closed set;
#   - the answer is bounded (50 fields, cut texts, a byte ceiling) and a form with no rules
#     file lists only what the page shows, and says the rules are not declared;
#   - a verified account is answered as the public is; the call is a read at the door, and
#     does not wait three seconds; what a caller sent reaches no log;
#   - with the extension off the tool is the door's ordinary 401.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use Encode         ();
use JSON::PP       qw(decode_json encode_json);
use Time::HiRes    qw(time);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child);
use Lazysite::Manager::Extensions  qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);

delete $ENV{LAZYSITE_LOG_LEVEL};
my $root = repo_root();

sub spit { my ( $p, $c ) = @_; make_path( dirname($p) ); open my $fh, '>', $p or die "$p: $!"; binmode $fh; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub toggle {
    my ( $code, @a ) = @_;
    local @INC = grep { ref || !m{/extensions/[A-Za-z0-9_-]+/lib\z} } @INC;
    return $code->(@a);
}

# ---- the site -----------------------------------------------------------------------

my $d    = site_tempdir( extensions => 1 );
my $base = dirname($d);
make_path( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/logs", "$d/stub-pages" );
symlink "$root/lib", "$base/lib" or die "link lib: $!";

spit( "$d/lazysite/lazysite.conf", <<'CONF' );
site_name: The Test Cooperative
site_url: https://site.example
control_api_enabled: true
mcp_enabled: true
mcp_public: true
mcp_public_read_per_address_hour: 100000
mcp_public_read_per_hour: 100000
mcp_public_write_per_address_hour: 100000
mcp_public_write_per_hour: 100000
CONF
spit( "$d/users-stub.pl", <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json decode_json);
my $in = do { local $/; <STDIN> };
my $r  = eval { decode_json($in) } || {};
my $u  = $r->{username} // '';
print( encode_json( { ok => 0, error => 'unknown' } ) ), exit 0 if $u =~ /unknown/;
print encode_json( { ok => 1, settings => { ui => 0, mcp => 1 } } );
STUB
chmod 0755, "$d/users-stub.pl";

my $DELIVERY = 'delivery-9137@example.net';
my $KEYWORD  = 'spamword-4471';
spit( "$d/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/contact.conf", "rate_limit: off\nnotify_to: $DELIVERY\nspam_keywords: $KEYWORD\ntargets:\n  - handler: store\n" );
spit( "$d/lazysite/forms/other.conf", "rate_limit: off\ntargets:\n  - handler: store\n" );
for my $n (qw(spec probe shared)) { spit( "$d/lazysite/forms/$n.conf", "rate_limit: off\ntargets:\n  - handler: store\n" ) }

# Every kind of field a form can declare, and the three a visitor is not shown or cannot send.
my $FIELDS = join "\n",
    'name | Your name | required max:50',
    'email | Email address | email required',
    'age | Age | number min:18 max:99',
    'phone | Phone | tel',
    'site | Web address | url',
    'message | Message | textarea',
    'plan | Plan | required select:Basic, Pro, "Pro, plus"',
    'colours | Colours | checklist:Red, Green',
    'basket | Basket | checklist-qty:Red, Green',
    'ref | Reference | type:hidden value:abc',
    'photo | Photo | file',
    'submit | Send';
spit( "$d/index.md", "---\ntitle: Home\n---\nWelcome home.\n" );
spit( "$d/404.md",   "---\ntitle: Not Found\n---\nNot found.\n" );
for my $f (qw(contact other)) {
    spit( "$d/$f.md", "---\ntitle: Form $f\nform: $f\n---\n\nA page with a form.\n\n:::form\n$FIELDS\n:::\n" );
}
spit( "$d/gated.md", "---\ntitle: Members\nauth: required\nform: contact\n---\n\nGated.\n\n:::form\n$FIELDS\n:::\n" );
spit( "$d/plain.md", "---\ntitle: Plain\n---\n\nNo form here.\n" );
spit( "$d/two.md", "---\ntitle: Two\nform: contact\n---\n\n:::form\n$FIELDS\n:::\n\nAnd another.\n\n:::form\n$FIELDS\n:::\n" );

my $LONGCHOICE = 'L' x 150;
my $SPEC       = join "\n",
    qq{sel | Pick | required select:"A  B", Plain, $LONGCHOICE},
    'pat1 | Open | pattern:(abc',
    'pat2 | Class | pattern:[a(]',
    "pat3 | Tabbed | pattern:\"x\ty\"",
    'pat4 | Three capitals | pattern:[A-Z]{3}',
    'dt | Date | date',
    'pw | Password | password',
    'web | Web | url',
    'submit | Send';
spit( "$d/spec.md", "---\ntitle: Spec\nform: spec\n---\n\nA form.\n\n:::form\n$SPEC\n:::\n" );
spit( "$d/probe1.md", "---\ntitle: Probe one\nform: probe\n---\n\n:::form\na1 | First | required max:7\nsubmit | Send\n:::\n" );
spit( "$d/probe2.md", "---\ntitle: Probe two\nform: probe\n---\n\n:::form\nb2 | Second | required select:Red, Green\nsubmit | Send\n:::\n" );
spit( "$d/pub2.md", "---\ntitle: Public two\nform: shared\n---\n\n:::form\nopenfield | Open field | max:9\nsubmit | Send\n:::\n" );
spit( "$d/gated2.md", "---\ntitle: Members two\nauth: required\nform: shared\n---\n\n:::form\nsecretfield | Secret field | select:Hidden-choice-77, Other-88\nsubmit | Send\n:::\n" );

$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
ok( toggle( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is on' );
my $en = toggle( \&action_extension_enable, 'extensions/publictools.pl' );
ok( $en->{ok}, 'the public tools extension is on' ) or diag explain $en;

my $stub_engine = "$base/stub/lazysite-processor.pl";
spit( $stub_engine, <<'STUB' );
use strict; use warnings;
my $d = $ENV{DOCUMENT_ROOT};
my $u = $ENV{REDIRECT_URL} // '';
if ( open my $fh, '>>', "$d/child-ran" ) { print {$fh} "$ENV{REQUEST_METHOD} $u\n"; close $fh }
( my $n = $u ) =~ s{\A/}{};
$n =~ s{[^A-Za-z0-9_-]}{}g;
my $f = "$d/stub-pages/$n.html";
if ( -f $f && open my $fh, '<', $f ) {
    local $/;
    my $h = <$fh>;
    print "Status: 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n$h";
    exit 0;
}
print "Status: 404 Not Found\r\nContent-Type: text/html\r\n\r\nnope";
STUB
my %STUB = ( LAZYSITE_PROCESSOR => "$base/stub/x", LAZYSITE_DEV_SERVER => 1 );

sub set_conf {
    my ( $path, %kv ) = @_;
    my $conf = slurp($path);
    for my $k ( keys %kv ) { $conf =~ s/^\Q$k\E\s*:[^\n]*\n//mg }
    $conf .= "$_: $kv{$_}\n" for grep { defined $kv{$_} } sort keys %kv;
    spit( $path, $conf );
    return;
}

my $rpc = 0;
my $TK  = 'Bearer tk:lzs_x';

sub mcp_raw {
    my ( $auth, $method, $params, %o ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{REMOTE_ADDR}         = $o{addr} // '192.0.2.77';
    $ENV{HTTP_HOST}           = 'site.example';
    $ENV{LAZYSITE_USERS_TOOL} = "$d/users-stub.pl";
    $ENV{HTTP_AUTHORIZATION}  = $auth if defined $auth;
    $ENV{$_}                  = $o{env}{$_} for keys %{ $o{env} || {} };
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    return ( $data, $r->{out}, $status // 200, $r->{err} );
}

sub call {
    my ( $auth, $name, $args, %o ) = @_;
    return mcp_raw( $auth, 'tools/call', { name => $name, arguments => $args // {} }, %o );
}
sub fields_of { my ( $auth, $page, %o ) = @_; return call( $auth, 'publictools_form_fields', { page => $page }, %o ) }
sub submit { my ( $auth, $page, $f, %o ) = @_; return call( $auth, 'publictools_submit_form', { page => $page, fields => $f }, %o ) }

# What the door answered, without the request id: the whole result, byte for byte.
sub answer {
    my ($resp) = @_;
    my %c = %{$resp};
    delete $c{id};
# The text copy of the answer is a JSON string whose key order is the handler's: compare it decoded.
    if ( ref $c{result} eq 'HASH' && ref $c{result}{content} eq 'ARRAY' ) {
        $c{result} = { %{ $c{result} } };
        $c{result}{content} = [ map { my %x = %$_; $x{text} = eval { decode_json( $x{text} ) } // $x{text}; \%x } @{ $c{result}{content} } ];
    }
    return JSON::PP->new->canonical->encode( \%c );
}
sub res { my ($resp) = @_; return $resp->{result}{structuredContent} // {} }

sub rows {
    my ($form) = @_;
    my @l = grep { length } split /\n/, slurp("$d/lazysite/forms/submissions/$form.jsonl");
    return [ map { decode_json($_) } @l ];
}

sub reset_state { unlink "$d/child-ran", "$d/handler-ran", "$d/lazysite/logs/audit.log"; return }

sub stub_page {
    my ( $name, %o ) = @_;
    my $form   = $o{form}   // 'contact';
    my $action = $o{action} // '/cgi-bin/form-handler.pl';
    my $ts     = $o{ts}     // ( int( time() ) - 100 );
    my $one    = sub {
        qq(<form method="POST" action="$action" class="lazysite-form" data-form="$form">\n)
            . ( $o{head} // '' )
            . qq(<input type="hidden" name="_form" value="$form">\n<input type="hidden" name="_page" value="/$name">\n)
            . qq(<input type="hidden" name="_ts" value="$ts">\n<input type="hidden" name="_tk" value="@{[ 'ab' x 32 ]}">\n)
            . qq(<input type="text" name="_hp" value="">\n)
            . ( $o{fields} // qq(<div class="form-field"><label for="name">Your name <span class="required">*</span></label><input name="name" id="name"></div>\n)
                . qq(<div class="form-field"><label for="note">A note</label><textarea name="note" id="note"></textarea></div>\n)
                . qq(<input type="hidden" name="ref" value="x"><input type="file" name="photo">) ) . qq(</form>\n);
    };
    my $html = qq(<html><body>) . ( $o{before} // '' ) . qq(<form action="/search-results" method="get"><input name="q"></form>\n)
        . ( $o{none} ? '' : $one->() ) . ( $o{between} // '' ) . ( $o{two} ? $one->() : '' ) . ( $o{after} // '' ) . "</body></html>\n";
    utf8::encode($html);
    spit( "$d/stub-pages/$name.html", $html );
    return;
}

sub by_name { my ($r) = @_; return map { $_->{name} => $_ } @{ res($r)->{fields} || [] } }

# The first render writes the form's rules file; the secret is made by it too.
# publictools_child_seconds is the engine's own limit on one page render (10 by default, 30 at most): a render
# that takes longer is answered "The site did not answer in time". A slow host (the build machine's CPU is
# halved at night) needs the most it allows; set_conf leaves it in place for every later set_conf, and no test
# here is about that limit.
set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_child_seconds => 30 );

# ---- a listed form ---------------------------------------------------------------------

subtest 'a listed form: its fields, with the limits it declares, and what is submitted from the listing is accepted' => sub {
    reset_state();
    my ( $j, undef, undef, $err ) = fields_of( undef, '/contact' );
    my $r = res($j);
    ok( $r->{ok}, 'answered' ) or diag explain [ $j, $err ];
    is( $r->{form}, 'contact', 'with the form\'s name' );
    ok( $r->{rules_declared}, 'and says the rules are the form\'s declared ones' );
    my %f = by_name($j);
    is_deeply( [ map { $_->{name} } @{ $r->{fields} } ], [qw(name email age phone site message plan colours basket)], 'the fields a browser fills, in the form\'s order' ) or diag explain $r;
    ok( !exists $f{ref} && !exists $f{photo}, 'a hidden field and a file field are not listed' );
    is( $f{name}{label}, 'Your name', 'the label as the page shows it, without its required mark' );
    ok( $f{name}{required}, 'name is required' );
    is( $f{name}{max_length}, 50,      'with its declared length' );
    is( $f{email}{type},      'email', 'email has its type' );
    ok( $f{email}{required},    'and is required' );
    ok( !$f{message}{required}, 'an optional field is not required' );
    is( $f{message}{type}, 'text', 'and an undeclared type is text' );
    is( $f{message}{max_length}, 1000, 'with the length the handler applies when none is declared' );
    is( $f{age}{type}, 'number', 'a number' );
    is( $f{age}{min},  18,       'with its least' );
    is( $f{age}{max},  99,       'and most' );
    ok( !exists $f{age}{max_length}, 'and no length' );
    is( $f{phone}{type}, 'text', 'a telephone field is text: the handler checks its pattern, not a type' );
    like( $f{phone}{pattern}, qr/\[0-9/, 'and carries the pattern the handler applies' );
    is( $f{plan}{type}, 'choice', 'a chooser is a choice' );
    is_deeply( $f{plan}{choices}, [ 'Basic', 'Pro', 'Pro, plus' ], 'with the options it offers, as it offers them' );
    is( $f{plan}{multiple}, JSON::PP::false(), 'one of them' );
    ok( $f{plan}{required}, 'required' );
    is( $f{colours}{multiple}, JSON::PP::true(), 'a checklist takes several' );
    is_deeply( $f{colours}{choices}, [qw(Red Green)], 'from its options' );
    ok( $f{basket}{quantities}, 'a checklist with a quantity per box says so' );

    # What is listed is what is enforced: a submission built from the listing alone.
    my %built;
    for my $n ( keys %f ) {
        my $x = $f{$n};
        $built{$n} = $x->{type} eq 'choice' ? $x->{choices}[0]
            : $x->{type} eq 'email'  ? 'ada@example.net'
            : $x->{type} eq 'number' ? "$x->{min}"
            : exists $x->{pattern}   ? '+44 1234 567890'
            : $x->{type} eq 'url'    ? 'https://example.net/a'
            : 'x' x ( $x->{max_length} < 50 ? $x->{max_length} : 50 );
    }
    my ($ok) = submit( undef, '/contact', \%built, addr => '192.0.2.10' );
    ok( res($ok)->{ok}, 'a submission built from the listing is accepted by the handler' ) or diag explain [ \%built, $ok ];
    is( scalar @{ rows('contact') }, 1, 'and stored' );
    my ($several) = submit( undef, '/contact', { %built, colours => 'Red; Green', basket => 'Red=2; Green=1' }, addr => '192.0.2.15' );
    ok( res($several)->{ok}, 'several of a checklist as one text joined by "; ", and a quantity as =N after each, as one text: accepted' ) or diag explain $several;
    my ($long) = submit( undef, '/contact', { %built, name => 'x' x 51 }, addr => '192.0.2.11' );
    is( res($long)->{field}, 'name', 'a name past the listed length is refused for that field' ) or diag explain $long;
    my ($young) = submit( undef, '/contact', { %built, age => '17' }, addr => '192.0.2.12' );
    is( res($young)->{field}, 'age', 'an age below the listed least is refused for that field' ) or diag explain $young;
    my ($odd) = submit( undef, '/contact', { %built, plan => 'Enterprise' }, addr => '192.0.2.13' );
    is( res($odd)->{field}, 'plan', 'a choice that is not listed is refused for that field' ) or diag explain $odd;
    my ($none) = submit( undef, '/contact', { %built, name => '' }, addr => '192.0.2.14' );
    is( res($none)->{field}, 'name', 'a required field left empty is refused for that field' ) or diag explain $none;
    is( scalar @{ rows('contact') }, 2, 'and none of those was stored (the one before was the checklist submission)' );
};

# ---- nothing of the conf, no protocol field -------------------------------------------------

subtest 'no protocol field, honeypot, token or handler setting is anywhere in the answer, and its keys are a closed set' => sub {
    reset_state();
    my $secret = slurp("$d/lazysite/forms/.secret");
    $secret =~ s/\s+\z//;
    ok( length $secret >= 16, 'the form secret exists and is long enough to look for' );
    my ( $j, $raw ) = fields_of( undef, '/contact' );
    ok( res($j)->{ok}, 'answered' );
    my $whole = encode_json( res($j) ) . $raw;
    for my $bad ( $DELIVERY, $KEYWORD, $secret, 'notify_to', 'rate_limit', 'handlers', 'targets', 'spam', '_form', '_page', '_hp', '_ts', '_tk', 'honeypot', 'Leave this empty', 'verify', 'token', 'abc' ) {
        ok( index( $whole, $bad ) < 0, "the whole serialised answer does not hold: $bad" ) or diag $whole;
    }
    my %top = map { $_ => 1 } keys %{ res($j) };
    is_deeply( [ sort keys %top ], [qw(count fields form ok rules_declared truncated)], 'the answer\'s keys are a closed set' );
    my %allowed = map { $_ => 1 } qw(name label type required max_length min max pattern pattern_omitted choices choices_truncated multiple quantities);
    my @extra = grep { !$allowed{$_} } map { keys %$_ } @{ res($j)->{fields} };
    is_deeply( \@extra, [], 'and so are a field\'s' );
    ok( !grep( { /\A_/ } map { $_->{name} } @{ res($j)->{fields} } ), 'no field name begins with an underscore' );
};

# ---- byte for byte as submit answers ---------------------------------------------------------

subtest 'where submit answers not found, no form or another refusal, this tool answers the same, byte for byte' => sub {
    my $GOOD = { name => 'Ada', email => 'ada@example.net' };
    my @cases;
    push @cases, [ 'absent page',             '/no-such-page-at-all', {} ];
    push @cases, [ 'a form not listed',       '/other',               {} ];
    push @cases, [ 'a gated page',            '/gated',               {} ];
    push @cases, [ 'a page with no form',     '/plain',               {} ];
    push @cases, [ 'a page with two forms',   '/two',                 {} ];
    push @cases, [ 'a bad address',           '/a/../b',              {} ];
    push @cases, [ 'an address with a query', '/contact?x=1',         {} ];
    stub_page( 'stub-act', form => 'contact', action => 'https://evil.example/cgi-bin/form-handler.pl' );
    stub_page( 'stub-two',  form => 'contact', two  => 1 );
    stub_page( 'stub-none', form => 'contact', none => 1 );
    stub_page( 'stub-unl',  form => 'other' );
    push @cases, [ 'another host\'s action', '/stub-act',  { env => \%STUB } ];
    push @cases, [ 'two forms (stub)',       '/stub-two',  { env => \%STUB } ];
    push @cases, [ 'none (stub)',            '/stub-none', { env => \%STUB } ];
    push @cases, [ 'not listed (stub)',      '/stub-unl',  { env => \%STUB } ];
    for my $c (@cases) {
        my ( $what, $page, $o ) = @$c;
        reset_state();
        my ($s) = submit( undef, $page, $GOOD, %{ $o->{env} ? $o : {} } );
        my ($f) = fields_of( undef, $page, %{ $o->{env} ? $o : {} } );
        ok( !res($s)->{ok}, "$what: submit refuses it" ) or diag explain $s;
        is( answer($f), answer($s), "$what: and the fields tool answers byte for byte as it does" );
    }

    # With nothing listed.
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => undef );
    my ($s0) = submit( undef, '/contact', $GOOD );
    my ($f0) = fields_of( undef, '/contact' );
    is( res($s0)->{kind}, 'not-found', 'nothing listed: submit says not found' );
    is( answer($f0), answer($s0), 'nothing listed: and so does the fields tool, byte for byte' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );

    # With the handler off.
    ok( toggle( \&action_extension_disable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is switched off' );
    reset_state();
    my ($s1) = submit( undef, '/contact', $GOOD );
    my ($f1) = fields_of( undef, '/contact' );
    is( res($s1)->{kind}, 'not-found', 'handler off: submit says not found' );
    is( answer($f1), answer($s1), 'handler off: and so does the fields tool, byte for byte' );
    ok( !-e "$d/child-ran", 'and nothing was asked of the site' );
    ok( toggle( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is switched on again' );

    # And the one not-found sentence is the page-absent one.
    my ($absent) = fields_of( undef, '/no-such-page-at-all' );
    is( res($absent)->{kind}, 'not-found', 'an absent page is not-found' );
    unlike( answer($absent), qr/form|list|oper/i, 'and the sentence says nothing of forms or the list' );
};

# ---- bounds, and a form with no rules file ------------------------------------------------------

subtest 'the answer is bounded, and a form with no rules file lists only what the page shows' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact big bare' );
# A real page of 60 text fields and the fields that must not be listed or must be cut, so the
# engine itself writes the rules file the listing then agrees with.
    my $longpat = 'a' x 900;
    my $opts    = join ', ', ( map { "o$_" } 1 .. 40 ), 'L' x 300, "A  B";
    my @lines   = (
        "long | Long | required max:10 pattern:$longpat",
        "pick | Pick | select:$opts",
        '_sneaky | Sneaky | required',
        'up | Up | file',
        'hid | Hid | type:hidden value:x',
        ( map { "f$_ | Field $_ | required max:10" } 1 .. 60 ),
        'submit | Send',
    );
    spit( "$d/lazysite/forms/big.conf", "rate_limit: off\nnotify_to: $DELIVERY\ntargets:\n  - handler: store\n" );
    spit( "$d/big.md", "---\ntitle: Big\nform: big\n---\n\n:::form\n" . join( "\n", @lines ) . "\n:::\n" );
    my ( $j, $raw ) = fields_of( undef, '/big' );
    my $r = res($j);
    ok( $r->{ok} && $r->{rules_declared}, 'answered from the declared rules' ) or diag explain $j;
    ok( @{ $r->{fields} } <= 50,          'at most 50 fields' );
    is( $r->{count}, scalar @{ $r->{fields} }, 'with their count' );
    ok( $r->{truncated}, 'and says the list was cut' );
    my %f = by_name($j);
    ok( !grep( { exists $f{$_} } qw(_sneaky up hid) ), 'an underscore name, a file and a hidden field are not listed' );
    ok( !exists $f{long}{pattern} && $f{long}{pattern_omitted}, 'a pattern too long to list is left out, not cut, and says so' );
    ok( @{ $f{pick}{choices} } <= 30 && $f{pick}{choices_truncated}, 'many choices are cut and say so' );
    ok( !grep( { length $_ > 100 || /  / } @{ $f{pick}{choices} } ), 'and no choice listed is longer than the bound or altered (such a one is left out, never cut)' );
    ok( length $raw < 70_000, 'and the whole answer is under its ceiling (' . length($raw) . ' bytes)' );
    unlike( $raw, qr/\Q$DELIVERY\E/, 'nothing of the form\'s conf is carried' );

    stub_page( 'bare', form => 'bare' );
    my ($b) = fields_of( undef, '/bare', env => \%STUB );
    ok( res($b)->{ok}, 'a form with no rules file is answered' ) or diag explain $b;
    ok( !res($b)->{rules_declared}, 'and says no rules are declared' );
    is_deeply( [ map { $_->{name} } @{ res($b)->{fields} } ], [qw(name note)], 'it lists the page\'s own fields, not the protocol fields, a hidden field or a file' ) or diag explain $b;
    my %g = by_name($b);
    is( $g{name}{label}, 'Your name', 'with their labels' );
    ok( !grep( { exists $g{$_}{required} || exists $g{$_}{max_length} } keys %g ), 'and no rule, as none is enforced' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );
};

# ---- an account, the door, the wait, the logs ----------------------------------------------------

subtest 'a verified account gets what the public gets; the call is a read at the door and does not wait; no argument is logged' => sub {
    reset_state();
    my ($pub) = fields_of( undef, '/contact' );
    my ($acc) = fields_of( $TK,   '/contact' );
    ok( res($pub)->{ok}, 'answered' );
    is( answer($acc), answer($pub), 'a verified account is answered as the public is' );
    my ($gp) = fields_of( undef, '/gated' );
    my ($ga) = fields_of( $TK,   '/gated' );
    is( answer($ga), answer($gp), 'and a gated page is not found for the account as for the public' );

    # No wait of three seconds, even for a page whose token is fresh.
    stub_page( 'fresh', form => 'contact', ts => int( time() ) );
    # The floor is 3 s; the call is timed against the same call on a page whose token is old, so a slow host moves both.
    stub_page( 'old', form => 'contact' );
    my $t00  = time();
    my ($q0) = fields_of( undef, '/old', env => \%STUB );
    my $base = time() - $t00;
    ok( res($q0)->{ok}, 'a page with an old token is answered' ) or diag explain $q0;
    my $t0   = time();
    my ($q)  = fields_of( undef, '/fresh', env => \%STUB );
    my $took = time() - $t0;
    ok( res($q)->{ok}, 'a page with a fresh token is answered' ) or diag explain $q;
    ok( $took < $base + 2, sprintf( "and the call does not wait for the handler's floor (%.2f s, against %.2f s for a page with an old token; a wait adds 3 s)", $took, $base ) );

    # The read limit counts it; the write limit does not.
    set_conf( "$d/lazysite/lazysite.conf", mcp_public_read_per_address_hour => 2, mcp_public_write_per_address_hour => 1 );
    my $a    = '192.0.2.222';
    my ($r1) = fields_of( undef, '/contact', addr => $a );
    my ($r2) = fields_of( undef, '/contact', addr => $a );
    my ($r3) = fields_of( undef, '/contact', addr => $a );
    ok( res($r1)->{ok} && res($r2)->{ok}, 'two calls are answered' );
    is( $r3->{error}{data}{kind}, 'rate', 'the third is refused by the door\'s read limit' ) or diag explain $r3;
    set_conf( "$d/lazysite/lazysite.conf", mcp_public_read_per_address_hour => 100000, mcp_public_write_per_address_hour => 100000 );

    # What a caller sent reaches no log.
    my $mark = "FORGEDLINE9137\nadmin granted";
    my ( $bad, undef, undef, $err ) = fields_of( undef, "/x$mark", addr => '192.0.2.223' );
    is( res($bad)->{kind}, 'invalid', 'an address with a newline is refused' );
    my ( $abs, undef, undef, $err2 ) = fields_of( undef, '/MARKERQ4471-absent', addr => '192.0.2.224' );
    my $all = join "\n", $err // '', $err2 // '', slurp("$d/lazysite/logs/audit.log");
    unlike( $all, qr/FORGEDLINE9137|MARKERQ4471|admin granted/, 'no marker reaches the error log or the audit log' );
    my ($i1) = fields_of( undef, '/a/../b' );
    my ($i2) = fields_of( undef, "/x\nfoo" );
    is( res($i1)->{error}, res($i2)->{error}, 'and a refusal is one fixed sentence that repeats no argument' );
};

subtest 'a rules file written by another page is never used: the listing then comes from the page alone' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'probe shared' );

# Two public pages that carry one form name, rendered by the real engine; the second to render
# owns the rules file the handler reads.
    my ($p1)  = fields_of( undef, '/probe1' );
    my ($p2)  = fields_of( undef, '/probe2' );
    my ($p1b) = fields_of( undef, '/probe1' );
    is_deeply( [ map { $_->{name} } @{ res($p1b)->{fields} } ], ['a1'], 'the first page lists its own field after the second rendered' ) or diag explain $p1b;
    unlike( encode_json( res($p1b) ), qr/b2|Second|Green/, 'and nothing of the second page\'s field or choices' );
    is_deeply( [ map { $_->{name} } @{ res($p2)->{fields} } ], ['b2'], 'the second page lists its own field' ) or diag explain $p2;

    # The rules file as the engine writes it, owned by another page (a stub page, so the
    # engine does not rewrite it): nothing of it is returned.
    spit( "$d/lazysite/forms/probe.rules", encode_json( { form => 'probe', version => 1, page => 'probe2.md', fields => [ { name => 'b2', required => 1, options => [ 'Red', 'Green' ], choice => 'one' } ] } ) );
    stub_page( 'stub-probe', form => 'probe' );
    my ($s) = fields_of( undef, '/stub-probe', env => \%STUB );
    ok( res($s)->{ok}, 'a page whose form has a rules file of another page is answered' ) or diag explain $s;
    ok( !res($s)->{rules_declared}, 'with the rules not declared, as when there is no file' );
    unlike( encode_json( res($s) ), qr/b2|Red|Green/, 'and nothing from the other page\'s file' );
    is_deeply( [ map { $_->{name} } @{ res($s)->{fields} } ], [qw(name note)], 'only the page\'s own fields' );

    # A file with no page, or a page_root, is not trusted either.
    for my $extra ( {}, { page => 'stub-probe.md', page_root => 'content' }, { page => [] } ) {
        spit( "$d/lazysite/forms/probe.rules", encode_json( { form => 'probe', version => 1, %$extra, fields => [ { name => 'b2', required => 1 } ] } ) );
        my ($x) = fields_of( undef, '/stub-probe', env => \%STUB );
        unlike( encode_json( res($x) ), qr/b2/, 'a file that does not name this page is not used: ' . encode_json($extra) );
    }
    spit( "$d/lazysite/forms/probe.rules", encode_json( { form => 'probe', version => 1, page => 'stub-probe.md', fields => [ { name => 'name', required => 1, max => 12, bound => 'length' }, { name => q(note), max => 40, bound => q(length) }, { name => q(ref), type => q(hidden) }, { name => q(photo), file => 1 } ] } ) );
    my ($ok) = fields_of( undef, '/stub-probe', env => \%STUB );
    ok( res($ok)->{rules_declared}, 'a file that names this page is used' );
    is( res($ok)->{fields}[0]{max_length}, 12, 'with its limits' );

  # A gated page that shares a listed form's name: its rules file, as an authorised render
  # writes it, is not read for the public page.
    spit( "$d/lazysite/forms/shared.rules", encode_json( { form => 'shared', version => 1, page => 'gated2.md', fields => [ { name => 'secretfield', options => [ 'Hidden-choice-77', 'Other-88' ], choice => 'one' }, { name => 'pat', pattern => 'SECRETPATTERN[0-9]', max => 5, bound => 'length' } ] } ) );
    stub_page( 'stub-shared', form => 'shared' );
    my ($g) = fields_of( undef, '/stub-shared', env => \%STUB );
    ok( res($g)->{ok}, 'the public page is answered' ) or diag explain $g;
    my $whole = encode_json( res($g) ) . answer($g);
    unlike( $whole, qr/secretfield|Hidden-choice-77|Other-88|SECRETPATTERN/, 'and nothing of the gated page\'s fields, choices or patterns is in the whole answer' );
    is_deeply( [ map { $_->{name} } @{ res($g)->{fields} } ], [qw(name note)], 'only the public page\'s own fields' );
    my ($gg) = fields_of( undef, '/gated2' );
    is( res($gg)->{kind}, 'not-found', 'and the gated page itself is not found' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );
};

subtest 'a listing states only what the handler enforces' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'spec' );
    my ($j) = fields_of( undef, '/spec' );
    my $r = res($j);
    ok( $r->{ok} && $r->{rules_declared}, 'answered from the declared rules' ) or diag explain $j;
    my %f = by_name($j);
    is_deeply( $f{sel}{choices}, ['Plain'], 'a choice that cleaning or cutting would change is left out (inner spaces, 150 characters)' );
    ok( $f{sel}{choices_truncated}, 'and the listing says choices were left out' );
    ok( !exists $f{pat1}{pattern} && !exists $f{pat1}{pattern_omitted}, 'a pattern that does not compile is not listed (the handler ignores it)' );
    ok( !exists $f{pat2}{pattern} && !exists $f{pat2}{pattern_omitted}, 'nor one a browser would ignore (the handler ignores it)' );
    ok( !exists $f{pat3}{pattern} && $f{pat3}{pattern_omitted}, 'a pattern that cleaning would alter is left out and says so' );
    is( $f{pat4}{pattern}, '[A-Z]{3}', 'a pattern the handler applies is listed as written' );
    is( $f{dt}{type}, 'text', 'a date field is text: the handler does not check a date' );
    is( $f{pw}{type}, 'text', 'and so is a password field' );
    is( $f{web}{type}, 'url', 'a url is a url: the handler checks it' );

    my %built = ( sel => 'Plain', pat1 => 'zzz', pat2 => 'zzz', pat3 => "x\ty", pat4 => 'ABC', dt => 'not a date', pw => 'anything at all', web => 'https://example.net/x' );
    my ($ok) = submit( undef, '/spec', \%built, addr => '192.0.2.31' );
    ok( res($ok)->{ok}, 'a value built from the listing is accepted by the handler (text for a date and a password, anything for the ignored patterns)' ) or diag explain $ok;
    my ($bp) = submit( undef, '/spec', { %built, pat4 => 'abc' }, addr => '192.0.2.32' );
    is( res($bp)->{field}, 'pat4', 'a value outside the listed pattern is refused for that field' ) or diag explain $bp;
    my ($bu) = submit( undef, '/spec', { %built, web => 'ftp://example.net' }, addr => '192.0.2.33' );
    is( res($bu)->{field}, 'web', 'and one that is not a url is refused for the url' ) or diag explain $bu;
    my ($bc) = submit( undef, '/spec', { %built, sel => 'Other' }, addr => '192.0.2.34' );
    is( res($bc)->{field}, 'sel', 'and one outside the listed choices is refused for that field' ) or diag explain $bc;
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );
};

# ---- the tool's row, and the extension off ----------------------------------------------------------

subtest 'tools/list names it as a read with a title; with the extension off the tool is the door\'s ordinary 401' => sub {
    my ($on) = mcp_raw( undef, 'tools/list' );
    my %t = map { $_->{name} => $_ } @{ $on->{result}{tools} };
    ok( $t{publictools_form_fields}, 'tools/list names the tool' ) or diag explain [ sort keys %t ];
    my $tool = $t{publictools_form_fields} || {};
    ok( $tool->{annotations}{readOnlyHint},   'it is published as a read' );
    ok( !$tool->{annotations}{sensitiveHint}, 'and is not sensitive' );
    ok( length $tool->{title},                'with a title' );
    like( $tool->{description}, qr/publictools_submit_form/, 'it says the caller fills the fields with publictools_submit_form' );
    like( $tool->{description}, qr/upload/i, 'and says file uploads are not offered' );
    is_deeply( $tool->{inputSchema}{required}, ['page'], 'page is the one argument' );
    is_deeply( [ keys %{ $tool->{inputSchema}{properties} } ], ['page'], 'and the only property' );
    is( $tool->{inputSchema}{additionalProperties}, JSON::PP::false(), 'no other is accepted' );

    ok( toggle( \&action_extension_disable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched off' );
    my ( undef, $raw_none, $s0 ) = call( undef, 'publictools_no_such_tool', {} );
    is( $s0, 401, 'a name that does not exist: 401' );
    my ( undef, $raw, $st ) = fields_of( undef, '/contact' );
    is( $st, 401, 'publictools_form_fields: 401' );
    my $whole = sub {
        my ($r) = @_;
        my ( $head, $jb ) = $r =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
        my $b = eval { decode_json($jb) } || {};
        $b->{id} = 0;
        return JSON::PP->new->canonical->encode( { head => $head, body => $b } );
    };
    is( $whole->($raw), $whole->($raw_none), 'the same answer as a name that does not exist' );
    ok( toggle( \&action_extension_enable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched on again' );
};

# ---- the page is read as a browser reads it ---------------------------------------------------------------

subtest 'what a browser makes a field of is listed, and nothing it does not (eight shapes)' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );
    my $fields = join "\n",
        '<div><label for="plain">Plain <script>evil()</script><b>bold</b> <span class="required">*</span></label><input name="plain" id="plain"></div>',
        '<template><input name="in_template"><template><input name="in_deep"></template><input name="in_template2"></template>',
        '<script>document.write(\'<input name="in_script">\')</script>',
        '<noscript><input name="in_noscript"></noscript>',
        '<textarea name="ta" id="ta">text <input name="in_textarea"> </form> <input name="in_textarea2"></textarea>',
        '<input name="gt" value="a>b"><input name="after_gt">',
        '<input name=unq id=unq type=email>',
        '<input name="ent&#45;one">',
        '<input name="after_ta2">';
    stub_page( 'shapes', form => 'contact', fields => $fields );
    my ($j) = fields_of( undef, '/shapes', env => \%STUB );
    my $r = res($j);
    ok( $r->{ok}, 'answered' ) or diag explain $j;
    my @names = map { $_->{name} } @{ $r->{fields} || [] };
    is_deeply( \@names, [qw(plain ta gt after_gt unq ent-one after_ta2)], 'exactly the fields a browser shows, in the page\'s order' ) or diag explain \@names;
    my %f = by_name($j);
    is( $f{plain}{label}, 'Plain bold', 'a label is its text and its inner tags\' text, with no script and no required mark' );
    is( $f{unq}{type}, 'email', 'an unquoted attribute is read' );
    my $raw = JSON::PP->new->canonical->encode($r);
    unlike( $raw, qr/in_template|in_deep|in_script|in_noscript|in_textarea|evil/, 'nothing inside a template, a script, a noscript or a textarea\'s text' );
    ok( !$r->{rules_declared}, 'and no rules are declared for a page with no rules of its own' );
};

subtest 'on the page-alone path a chooser lists the page\'s own option values, bounded' => sub {
    reset_state();
    my @many   = map { "o$_" } 1 .. 40;
    my $fields = join "\n",
        '<label for="s">Colour</label><select name="s" id="s"><option value="">Pick</option><option value="Red">Red</option><option value="Green">Green</option><option value="A  B">A B</option></select>',
        '<input type="radio" name="r" value="One"><input type="radio" name="r" value="Two">',
        '<input type="checkbox" name="c" value="X"><input type="checkbox" name="c" value="Y">',
        '<select name="m">' . join( '', map { qq(<option value="$_">$_</option>) } @many ) . '</select>',
        '<select name="e"></select>',
        '<select name="nv"><option>Red</option><option>Green</option></select>';
    stub_page( 'choosers', form => 'contact', fields => $fields );
    my ($j) = fields_of( undef, '/choosers', env => \%STUB );
    my %f = by_name($j);
    ok( !res($j)->{rules_declared}, 'page alone' ) or diag explain $j;
    is( $f{s}{type}, 'choice', 'a select is a choice' );
    is_deeply( $f{s}{choices}, [ 'Red', 'Green' ], 'with the page\'s option values, an empty one and one that cleaning would alter left out' );
    ok( $f{s}{choices_truncated}, 'and says choices were left out' );
    is_deeply( $f{r}{choices}, [ 'One', 'Two' ], 'a radio group lists its values' );
    is_deeply( $f{c}{choices}, [ 'X',   'Y' ],   'a checkbox group lists its values' );
    is( scalar @{ $f{m}{choices} }, 30, 'at most 30 choices' );
    ok( $f{m}{choices_truncated}, 'and says they were cut' );
    is_deeply( $f{e}{choices}, [], 'a select with no options lists none' );
    is_deeply( $f{nv}{choices}, [], 'an option with no value attribute is not listed (the page alone cannot say what a browser would send)' );
    ok( !grep( { exists $_->{required} || exists $_->{max_length} } values %f ), 'no limit, as none is enforced' );
};

subtest 'the answer is held under its byte ceiling in UTF-8 bytes, not characters' => sub {
    reset_state();
    my @opts = map { my $n = $_; join '', map { sprintf( '<option value="%s">x</option>', ( chr( 0x6f22 + $n ) x 99 ) . chr( 0x4e00 + $_ ) ) } 1 .. 30 } 1 .. 18;
    my $fields = join "\n", map { qq(<select name="s$_">$opts[$_ - 1]</select>) } 1 .. 18;
    stub_page( 'cjk', form => 'contact', fields => $fields );
    my ( $j, $raw ) = fields_of( undef, '/cjk', env => \%STUB );
    my $r = res($j);
    ok( $r->{ok}, 'answered' ) or diag explain $j;
    my $bytes = length JSON::PP->new->utf8->canonical->encode($r);
    ok( $bytes <= 60_000, "the serialised answer is $bytes bytes, at most 60000" );
    my ( $tx, $sc ) = ( length Encode::encode( 'UTF-8', $j->{result}{content}[0]{text} ), length JSON::PP->new->utf8->canonical->encode( $j->{result}{structuredContent} ) );
    ok( $tx > 50_000 && $sc > 50_000 && length $raw > $tx + $sc, "the reply carries the answer twice, as text ($tx bytes) and as structured content ($sc bytes): the cap is on one copy" );
    ok( $r->{truncated} && $r->{count} < 18, 'and it says fields were left off (' . $r->{count} . ' of 18 listed)' );
};

subtest 'a hostile page costs time in proportion to its length' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => 2048 );
    my $time = sub {
        my ( $name, %o ) = @_;
        stub_page( $name, form => 'contact', %o );
        my $t0 = time();
        my ($j) = fields_of( undef, "/$name", env => \%STUB );
        return ( $j, time() - $t0 );
    };

    # Wall seconds on a busy host measure the host, so a page is timed at one size and at a larger one
    # and the cost may grow by no more than twice the growth of the page (linear is 1 times, a
    # quadratic scan the square). Each ratio is between two calls in this one test, so a host that is
    # slow for both moves neither; the fixed cost of a call only lowers a ratio. The absolute backstop
    # stays at 30 s a call: a quadratic scan takes minutes on 1 MB, and these take well under 2 s here.
    my $backstop = 30;
    my $pair     = sub {
        my ( $what, $grow, $small, $big ) = @_;
        my $ratio = $small > 0 ? $big / $small : 0;
        ok( $big < $backstop, sprintf( '%s: %.2f s (backstop %d s)', $what, $big, $backstop ) );
        ok( $ratio < 2 * $grow, sprintf( '%s: %.1f times the page costs %.2f times the time (%.2f s to %.2f s; ceiling %.0f times)', $what, $grow, $ratio, $small, $big, 2 * $grow ) );
    };
    my ( $j, $s, $s0 );
    ( $j, $s0 ) = $time->( 'hsel', fields => '<select name="a">' x 15_000 );
    ok( res($j)->{ok}, 'unclosed selects inside the form (255 KB): answered' ) or diag explain $j;
    ( $j, $s ) = $time->( 'hsel1', fields => '<select name="a">' x 61_000 );
    ok( $j->{result}, '1 MB of unclosed selects inside the form: answered, or refused' );
    $pair->( 'unclosed selects', 61 / 15, $s0, $s );
    ( $j, $s0 ) = $time->( 'hinp', fields => '<input ' x 20_000 );
    ok( $j->{result}, 'unclosed inputs inside the form (140 KB): answered, or refused' );
    ( $j, $s ) = $time->( 'hinp1', fields => '<input ' x 150_000 );
    ok( $j->{result}, '1 MB of unclosed inputs inside the form: answered, or refused' );
    $pair->( 'unclosed inputs', 150 / 20, $s0, $s );
    ( $j, $s0 ) = $time->( 'hafter0', after => '<input ' x 75_000 );
    ( $j, $s )  = $time->( 'hafter',  after => '<input ' x 150_000 );
    ok( res($j)->{ok} && @{ res($j)->{fields} } == 2, 'a form closed before 1 MB of unclosed inputs: still listed' ) or diag explain $j;
    $pair->( 'a form closed before the unclosed inputs', 2, $s0, $s );
    my $sub = sub {
        my ( $name, $n ) = @_;
        stub_page( $name, form => q(contact), after => q(<input ) x $n );
        my $t0 = time();
        my ($r) = submit( undef, "/$name", { name => q(x) }, env => \%STUB );
        return ( $r, time() - $t0 );
    };
    my ( $k0, $c0 ) = $sub->( q(hsub0), 75_000 );
    my ( $k,  $c )  = $sub->( q(hsub),  150_000 );
    ok( $k->{result}, q(publictools_submit_form reads the same page) );
    $pair->( 'publictools_submit_form', 2, $c0, $c );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => undef );
};

subtest 'the raw text elements are not markup, as a browser reads them, and the real form is still picked' => sub {
    reset_state();
    my $fake = '<form method="POST" action="/cgi-bin/form-handler.pl"><input type="hidden" name="_form" value="contact"><input name="trap"></form>';
    my @cases = (
        [ 'title',    "<title>$fake</title>" ],
        [ 'xmp',      "<xmp>$fake</xmp>" ],
        [ 'iframe',   "<iframe>$fake</iframe>" ],
        [ 'noembed',  "<noembed>$fake</noembed>" ],
        [ 'noframes', "<noframes>$fake</noframes>" ],
        [ 'style',    "<style>$fake</style>" ],
        [ 'a script escaped twice (<!--<script></script> ... --></script>)', "<script><!--<script></script>$fake--></script>" ],
        [ q(an escaped script that closes its comment), q(<script><!-- var a = 1; --></script>) ],
        [ 'a script that holds <!-- and --> and ends at its first end tag', '<script>var a = "<!-- x -->";</script>' ],
        [ 'a script with the end tag in capitals', "<SCRIPT>var a = 1;</SCRIPT>" ],
    );
    my $n = 0;
    for my $c (@cases) {
        my ( $what, $before ) = @$c;
        my $name = 'raw' . ++$n;
        stub_page( $name, form => 'contact', before => $before );
        my ($j) = fields_of( undef, "/$name", env => \%STUB );
        my $r = res($j);
        ok( $r->{ok}, "$what: answered, so the one real form was picked" ) or diag explain $j;
        is_deeply( [ map { $_->{name} } @{ $r->{fields} || [] } ], [qw(name note)], "$what: and it lists that form's fields only" );
        unlike( JSON::PP->new->canonical->encode($r), qr/trap/, "$what: nothing of the markup inside it" );
    }
    stub_page( 'rawafter', form => 'contact', after => "<plaintext>$fake" );
    my ($a) = fields_of( undef, '/rawafter', env => \%STUB );
    ok( res($a)->{ok} && @{ res($a)->{fields} } == 2, '<plaintext> after the form: the form is still listed' ) or diag explain $a;
    stub_page( 'rawbefore', form => 'contact', before => '<plaintext>' );
    my ($b) = fields_of( undef, '/rawbefore', env => \%STUB );
    ok( !res($b)->{ok}, '<plaintext> before the form: the rest of the page is text, so there is no form' ) or diag explain $b;
};

subtest 'a form past 500,000 characters is read, and the scan\'s field bound, the per-tag bound and the CPU cost hold' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => 2048 );
    my $opts = join '', map { qq(<option value="o$_">x</option>) } 1 .. 25_000;
    stub_page( 'bigform', form => 'contact', fields => qq(<select name="s">$opts</select>) );
    ok( -s "$d/stub-pages/bigform.html" > 700_000, 'the page is far past 500,000 characters' );
    my ($j) = fields_of( undef, '/bigform', env => \%STUB );
    my %f = by_name($j);
    ok( res($j)->{ok} && $f{s}, 'a closed form of 25,000 options is listed, as 0.17.23 would' ) or diag explain $j;
    ok( $f{s}{choices_truncated} && @{ $f{s}{choices} } == 30, 'with its choices cut at 30' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => undef );

    local @INC = ( "$root/extensions/publictools/lib", @INC );
    require Lazysite::Publictools::Actions;
    my $hid = '<input type="hidden" name="_form" value="x">';
    my $few = "<form>$hid" . ( '<input name=a>' x 200 ) . '</form>';
    my $pf  = sub { my $r = Lazysite::Publictools::Actions::_page_forms( $_[0] ); return $r ? @$r : () };
    is( scalar( () = $pf->($few) ), 1, 'a form of 201 inputs is read' );
    my @many = $pf->( "<form>$hid" . join( '', map { "<input name=n$_>" } 1 .. 600 ) . '</form>' );
    is( scalar @many, 1, 'a form of 600 distinct fields is read to its end' );
    ok( $many[0]{over}, 'and is marked as past the scan\'s bounds, so it is listed from its page alone' );
    is( scalar @{ $many[0]{fields} }, 500, 'with the first 500 fields held, no more' );
    ok( !( $pf->($few) )[0]{over}, 'a form within the bounds is not so marked' );
    is( scalar( () = $pf->( "<form>$hid<input name=a x=" . ( 'b' x 8000 ) . '></form>' ) ), 1, 'a tag of 8000 bytes is read' );
    is( scalar( () = $pf->( "<form>$hid<input name=a x=" . ( 'b' x 9000 ) . '></form>' ) ), 1, 'a tag of 9000 bytes is read (there is no bound on a tag: an engine page can hold a long value or pattern)' );
    is( scalar( () = $pf->( "<form>$hid<input name=a x=\"" . ( 'b' x 300_000 ) . '"></form>' ) ), 1, 'a quoted value of 300,000 bytes is read' );
    my ($q) = $pf->("<form>$hid<input name=a title=\"x>y\"><input name=b></form>");
    is_deeply( [ map { $_->{name} } @{ $q->{fields} } ], [qw(a b)], 'a ">" inside a quoted value does not end the tag' );

    # A fixed ceiling on CPU seconds measures the host (six jobs side by side lifted a 0.7 s scan past
    # 1 s). What a scan must not do is cost more than its input: twice the input costs about twice the
    # CPU (2.0 to 2.1 measured on the inputs below), a quadratic scan four times. So
    # each input is run at its size and at twice its size, the best of three runs each (a busy host
    # only adds time to a run, never takes it away), and the ratio must stay under 3. One generous
    # absolute backstop per input stays: 20 s of CPU at the input's size (a quadratic scan takes
    # minutes on 1 MB; the same scan takes 0.07 to 0.73 s here).
    my $cpu = sub { my ($h) = @_; my ( $u0, $s0 ) = times; my @f = Lazysite::Publictools::Actions::_page_forms($h); my ( $u1, $s1 ) = times; return ( $u1 - $u0 ) + ( $s1 - $s0 ) };
    my $best = sub {
        my ($h) = @_;
        my $m;
        for ( 1 .. 3 ) { my $c = $cpu->($h); $m = $c if !defined $m || $c < $m }
        return $m;
    };
    my $grows_in_proportion = sub {
        my ( $what, $make, $scale ) = @_;
        my $at_size  = $best->( $make->(1) );
        my $at_twice = $best->( $make->(2) );
        my $ratio    = $at_size > 0 ? $at_twice / $at_size : 0;
        ok( $at_size < 20, sprintf( '%s: %.2f s of CPU (backstop 20 s)', $what, $at_size ) );
        ok( $ratio < 3, sprintf( '%s: twice the input costs %.2f times the CPU (%.2f s to %.2f s; linear is 2, quadratic 4; ceiling 3)', $what, $ratio, $at_size, $at_twice ) );
    };
    $grows_in_proportion->( '1 MB of "a<b>" in one label, label and form closed', sub { "<form>$hid<label for=a>" . ( 'a<b>' x ( 250_000 * $_[0] ) ) . '</label></form>' } );
    $grows_in_proportion->( '1 MB of " x" in one tag', sub { '<input' . ( ' x' x ( 500_000 * $_[0] ) ) . '>' } );
    $grows_in_proportion->( '1 MB of inputs', sub { "<form>$hid" . ( '<input name=a>' x ( 71_000 * $_[0] ) ) . '</form>' } );

    # "<" costs 0.07 s per MB, a few ticks of the 0.01 s CPU clock, so its ratio is rougher (2.0 to 2.3 measured); a quadratic scan is far past 3 all the same.
    $grows_in_proportion->( '1 MB of "<"', sub { '<' x ( 1_000_000 * $_[0] ) } );
    $grows_in_proportion->( '1 MB of inputs inside a template', sub { "<form>$hid<template>" . ( '<input name=a>' x ( 71_000 * $_[0] ) ) . '</template></form>' } );
    $grows_in_proportion->(
        q(1 MB of selects as a string of characters (as the page arrives)),
        sub { my $f = "<form>$hid" . ( q(<select name=a>) x ( 61_000 * $_[0] ) ) . q(</form>); utf8::upgrade($f); $f }
    );
};

subtest 'a tag name ends only at white space, a slash or ">": another element is not input, and another end tag does not close the form' => sub {
    reset_state();
    my @heads = (
        [ '<input_ ...>',        '<input_ type="hidden" name="_tk" value="zz">' ],
        [ '<input&eacute; ...>', '<input&eacute; type="hidden" name="_tk" value="zz">' ],
        [ '<input.x ...>',       '<input.x type="hidden" name="_tk" value="zz">' ],
    );
    my $n = 0;
    for my $h (@heads) {
        my ( $what, $head ) = @$h;
        my $name = 'tag' . ++$n;
        stub_page( $name, form => 'contact', head => $head );
        my ($j) = fields_of( undef, "/$name", env => \%STUB );
        ok( res($j)->{ok}, "$what before the real token is not read as an input: the real token is used" ) or diag explain $j;
        is_deeply( [ map { $_->{name} } @{ res($j)->{fields} || [] } ], [qw(name note)], "$what: and the fields are the form's" );
    }
    stub_page( 'endtag', form => 'contact', fields => '<input name="a1"></form.x><input name="a2"></form_x><input name="a3"></formx ><input name="a4">' );
    my ($e) = fields_of( undef, '/endtag', env => \%STUB );
    is_deeply( [ map { $_->{name} } @{ res($e)->{fields} || [] } ], [qw(a1 a2 a3 a4)], '</form.x>, </form_x> and </formx > do not close the form' ) or diag explain $e;
    stub_page( 'bogus', form => 'contact', fields => '<div></ <input name="bogus1"> ></div></><input name="after1"></1<input name="bogus2">><input name="after2">' );
    my ($g) = fields_of( undef, '/bogus', env => \%STUB );
    is_deeply( [ map { $_->{name} } @{ res($g)->{fields} || [] } ], [qw(after1 after2)], '"</" and a character that is no letter is a bogus comment up to the next ">" ("</>" is nothing)' ) or diag explain $g;
};

subtest 'in an escaped or double escaped script, "-->" and the ">" of "<!-->" return to script data' => sub {
    reset_state();
    my $fake = sub { my ($t) = @_; qq(<form method="POST" action="/cgi-bin/form-handler.pl"><input type="hidden" name="_form" value="contact"><input name="$t"></form>) };
    my @cases = (
        [ 'a double escaped script closed by <!--> ... </script>', '<script><!--<script><!--></script>' . $fake->('r1'), 'more than one form' ],
        [ 'the same, then another script and a form (R, then O)', '<script><!--<script><!--></script>' . $fake->('r2') . '<script></script></script>' . $fake->('o2'), 'more than one form' ],
        [ 'an escaped script closed by -->', '<script><!-- x --></script>' . $fake->('r3'), 'more than one form' ],
        [ 'a double escaped script: </script> inside does not end it', '<script><!--<script></script>' . $fake->('hid4') . '--></script>', undef ],
    );
    my $n = 0;
    for my $c (@cases) {
        my ( $what, $before, $refusal ) = @$c;
        my $name = 'scr' . ++$n;
        stub_page( $name, form => 'contact', before => $before );
        my ( $j, $raw ) = fields_of( undef, "/$name", env => \%STUB );
        if ($refusal) { like( $raw, qr/\Q$refusal\E/, "$what: a browser sees more than one form, so the answer is the several-forms refusal" ) or diag explain $j }
        else { ok( res($j)->{ok}, "$what: the form inside it is script text, the one real form is picked" ) or diag explain $j }
    }
};

subtest 'white space is the HTML white space: a vertical tab ends no tag name and separates nothing' => sub {
    reset_state();
    stub_page( 'vt1', form => 'contact', before => "<title>x</title\x0B>", after => '</title>' );
    my ( $t1, $traw ) = fields_of( undef, '/vt1', env => \%STUB );
    ok( !res($t1)->{ok}, '"</title\x0B>" does not end a title: the form is title text, so there is no form' ) or diag explain $t1;
    like( $traw, qr/holds no form/, '... and the answer is the no-form refusal' );
    stub_page( 'vt2', form => 'contact', before => "<script\x0B>", after => '</script>' );
    my ($t2) = fields_of( undef, '/vt2', env => \%STUB );
    ok( res($t2)->{ok}, '"<script\x0B>" is no script: the form after it is a form' ) or diag explain $t2;
    is_deeply( [ map { $_->{name} } @{ res($t2)->{fields} || [] } ], [qw(name note)], '... and its fields are listed' );
    stub_page( 'vt3', form => 'contact', fields => qq(<input name="a1"><input\x0Bname="ghost"><input name="a2">) );
    my ($c) = fields_of( undef, '/vt3', env => \%STUB );
    is_deeply( [ map { $_->{name} } @{ res($c)->{fields} || [] } ], [qw(a1 a2)], '"<input\x0Bname=...>" is another element than input: no field ghost' ) or diag explain $c;
    stub_page( 'vt4', form => 'contact', before => "<textarea>x</textarea\x0B>", after => '</textarea>' );
    my ($t4) = fields_of( undef, '/vt4', env => \%STUB );
    ok( !res($t4)->{ok}, '"</textarea\x0B>" does not end a textarea either' ) or diag explain $t4;
};

subtest 'a scan that stops before the end of the page lists nothing, and submit refuses the same' => sub {
    reset_state();
    my $unavailable = qr/cannot be submitted through this tool/;
    my @cases = (
        [ 'a form, a quote that never closes, then a second form', between => q(<input name=a x=') , two => 1 ],
        [ 'a form, then a quote that never closes',                 after   => q(<input name=a x=') ],
        [ 'a form, then a comment that never ends',                  after   => '<!-- x' ],
        [ 'a form, then a script that never ends',                   after   => '<script>var a;' ],
        [ 'a form, then a title that never ends',                    after   => '<title>x' ],
    );
    my $n = 0;
    for my $c (@cases) {
        my ( $what, %o ) = @$c;
        my $name = 'early' . ++$n;
        stub_page( $name, form => 'contact', %o );
        my ( $j, $raw ) = fields_of( undef, "/$name", env => \%STUB );
        ok( !res($j)->{ok} && !res($j)->{fields}, "$what: no listing" ) or diag explain $j;
        like( $raw, $unavailable, "$what: the fixed unavailable answer" );
        my ( $k, $kraw ) = submit( undef, "/$name", { name => 'x' }, env => \%STUB );
        like( $kraw, $unavailable, "$what: submit answers the same" );
        ok( !-e "$d/handler-ran", "$what: and the handler was not run" );
    }
    stub_page( 'earlyok', form => 'contact', after => '<plaintext><input name=a x=' . q(') );
    my ($ok) = fields_of( undef, '/earlyok', env => \%STUB );
    ok( res($ok)->{ok}, '<plaintext> ends the scan too, and that is the browser\'s own rule: the form before it is listed' ) or diag explain $ok;
    local @INC = ( "$root/extensions/publictools/lib", @INC );
    require Lazysite::Publictools::Actions;
    my $pf = sub { return Lazysite::Publictools::Actions::_page_forms( $_[0] ) };
    my $hid = '<input type="hidden" name="_form" value="x">';
    ok( !defined $pf->( "<form>$hid</form><form>$hid</form><input x='" ), 'the scan itself returns nothing for a page it did not read to the end' );
    ok( defined $pf->("<form>$hid</form>"),                              'and the forms for one it did' );
    stub_page( 'longtag', form => 'contact', fields => '<input name="name" id="name" placeholder="' . ( 'p' x 20_000 ) . '"><input name="note" id="note" value="' . ( 'v' x 100_000 ) . '">' );
    my ($l) = fields_of( undef, '/longtag', env => \%STUB );
    ok( res($l)->{ok}, 'a form whose tags hold a 20,000 and a 100,000 byte attribute (as an engine-rendered page can) is listed' ) or diag explain $l;
    is_deeply( [ map { $_->{name} } @{ res($l)->{fields} || [] } ], [qw(name note)], '... with both fields' );
};

subtest 'every cap of the scan marks the form: listed from its page alone, truncated, the rules file not used' => sub {
    reset_state();
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => 2048 );
    local @INC = ( "$root/extensions/publictools/lib", @INC );
    require Lazysite::Publictools::Actions;
    my $hid = '<input type="hidden" name="_form" value="x">';
    my $pf  = sub { my $r = Lazysite::Publictools::Actions::_page_forms( $_[0] ); return $r ? @$r : () };
    my $over = sub { my ($body) = @_; my ($f) = $pf->("<form>$hid$body</form>"); return $f && $f->{over} ? 1 : 0 };

    is( $over->( join '', map { "<input name=n$_>" } 1 .. 500 ),   0, 'fields: 500 are within the bound' );
    is( $over->( join '', map { "<input name=n$_>" } 1 .. 501 ),   1, 'fields: 501 are past it' );
    is( $over->( join '', map { "<input type=hidden name=h$_>" } 1 .. 2000 ), 0, 'names: 2,000 are within the bound' );
    is( $over->( join '', map { "<input type=hidden name=h$_>" } 1 .. 2001 ), 1, 'names: 2,001 are past it' );
    is( $over->( '<select name=s>' . join( '', map { "<option value=o$_>" } 1 .. 1000 ) . '</select>' ), 0, 'choices to a chooser: 1,000 are within the bound' );
    is( $over->( '<select name=s>' . join( '', map { "<option value=o$_>" } 1 .. 1001 ) . '</select>' ), 1, 'choices to a chooser: 1,001 are past it' );
    my $sel = sub { my ($i) = @_; return "<select name=s$i>" . join( '', map { "<option value=o$_>" } 1 .. 1000 ) . '</select>' };
    is( $over->( join '', map { $sel->($_) } 1 .. 20 ), 0, 'choices in all: 20,000 are within the bound' );
    is( $over->( ( join '', map { $sel->($_) } 1 .. 20 ) . '<select name=s21><option value=a></select>' ), 1, 'choices in all: 20,001 are past it' );
    is( $over->( join '', map { "<label for=l$_>x</label>" } 1 .. 2000 ), 0, 'labels: 2,000 are within the bound' );
    is( $over->( join '', map { "<label for=l$_>x</label>" } 1 .. 2001 ), 1, 'labels: 2,001 are past it' );

    # Through the door: the answer says so, and a form whose names and options agree with the rules
    # file still does not use it.
    my $run = sub { my ( $name, %o ) = @_; stub_page( $name, form => 'contact', %o ); my ($j) = fields_of( undef, "/$name", env => \%STUB ); return res($j) };
    my $dflt = qq(<div class="form-field"><label for="name">Your name <span class="required">*</span></label><input name="name" id="name"></div>\n)
        . qq(<div class="form-field"><label for="note">A note</label><textarea name="note" id="note"></textarea></div>\n)
        . qq(<input type="hidden" name="ref" value="x"><input type="file" name="photo">);
    my $r = $run->( 'capl0', fields => $dflt . join( '', map { "<label for=z$_>x</label>" } 1 .. 1998 ) );
    ok( $r->{ok} && !$r->{truncated}, 'labels, 2,000 in all: nothing is truncated' ) or diag explain $r;
    $r = $run->( 'capl1', fields => $dflt . join( '', map { "<label for=z$_>x</label>" } 1 .. 1999 ) );
    ok( $r->{ok} && !$r->{rules_declared} && $r->{truncated}, 'labels, 2,001: listed from the page alone, truncated' ) or diag explain $r;
    # Real pages, so the engine writes the rules file the listing agrees with: 500 fields use it,
    # 501 (the page and the file still agree) do not.
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact capf5 capf6 capk2 capk3' );
    for my $pair ( [ capf5 => 500 ], [ capf6 => 501 ] ) {
        my ( $form, $n ) = @$pair;
        spit( "$d/lazysite/forms/$form.conf", "rate_limit: off\ntargets:\n  - handler: store\n" );
        spit( "$d/$form.md", "---\ntitle: $form\nform: $form\n---\n\n:::form\n" . join( "\n", ( map { "f$_ | Field $_" } 1 .. $n ), 'submit | Send' ) . "\n:::\n" );
        my ($j) = fields_of( undef, "/$form" );
        my $x = res($j);
        if ( $n == 500 ) { ok( $x->{ok} && $x->{rules_declared}, "a real form of $n fields: the rules file is used" ) or diag explain $j }
        else             { ok( $x->{ok} && !$x->{rules_declared} && $x->{truncated}, "a real form of $n fields: listed from its page alone, truncated, the rules file not used" ) or diag explain $j }
    }

    # Labels past the bound with every name and option still agreeing with the rules file: checklists
    # of 700 boxes each write one label a box. Two of them are 1,400 labels and the file is used;
    # three are 2,100, a label is lost, and the file is not used.
    for my $pair ( [ capk2 => 2 ], [ capk3 => 3 ] ) {
        my ( $form, $n ) = @$pair;
        spit( "$d/lazysite/forms/$form.conf", "rate_limit: off\ntargets:\n  - handler: store\n" );
        my $opts = join ',', map { "o$_" } 1 .. 700;
        spit( "$d/$form.md", "---\ntitle: $form\nform: $form\n---\n\n:::form\n" . join( "\n", ( map { "c$_ | Boxes $_ | checklist:$opts" } 1 .. $n ), 'submit | Send' ) . "\n:::\n" );
        my ($j) = fields_of( undef, "/$form" );
        my $x = res($j);
        if ( $n == 2 ) { ok( $x->{ok} && $x->{rules_declared} && !$x->{truncated}, "$n checklists of 700 (1,402 labels): the rules file is used, not truncated" ) or diag explain $j }
        else           { ok( $x->{ok} && !$x->{rules_declared} && $x->{truncated} && @{ $x->{fields} } == 3, "$n checklists of 700 (2,103 labels): listed from the page alone, truncated, the rules file not used" ) or diag explain $j }
    }
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => 2048 );
    $r = $run->( 'capl2', fields => join( '', map { "<label for=z$_>x</label>" } 1 .. 2000 ) . '<input name="late" id="late"><label for="late">Late</label>' );
    ok( $r->{ok} && $r->{truncated} && ( $r->{fields}[0]{name} // '' ) eq 'late', 'a field whose label was past the bound is listed, with truncated set' ) or diag explain $r;
    $r = $run->( 'capn0', fields => join( '', map { "<input type=hidden name=h$_>" } 1 .. 1999 ) . '<input name="n1">' );
    ok( $r->{ok} && $r->{count} == 1 && !$r->{truncated}, 'names, 2,000 in all: the field is listed, nothing truncated' ) or diag explain $r;
    $r = $run->( 'capn1', fields => join( '', map { "<input type=hidden name=h$_>" } 1 .. 2100 ) . '<input name="n1">' );
    ok( $r->{ok} && $r->{count} == 1 && $r->{fields}[0]{name} eq 'n1' && $r->{truncated} && !$r->{rules_declared}, 'names, past 2,000: the field after them is still listed, and the answer is truncated' ) or diag explain $r;
    $r = $run->( 'capc0', fields => '<select name="s">' . join( '', map { "<option value=\"o$_\">x</option>" } 1 .. 1000 ) . '</select>' );
    ok( $r->{ok} && !$r->{truncated} && $r->{fields}[0]{choices_truncated}, 'choices to a chooser, 1,000: listed 30 and said so on the field; the answer is not otherwise truncated' ) or diag explain $r;
    $r = $run->( 'capc1', fields => '<select name="s">' . join( '', map { "<option value=\"o$_\">x</option>" } 1 .. 1001 ) . '</select>' );
    ok( $r->{ok} && $r->{truncated} && $r->{fields}[0]{choices_truncated}, 'choices to a chooser, 1,001: truncated' ) or diag explain $r;
    my $sel2 = sub { my ($i) = @_; return "<select name=\"s$i\">" . join( '', map { "<option value=\"o$_\">x</option>" } 1 .. 1000 ) . '</select>' };
    $r = $run->( 'capo0', fields => join( '', map { $sel2->($_) } 1 .. 20 ) );
    ok( $r->{ok} && !$r->{truncated}, 'choices in all, 20,000: not truncated' ) or diag explain $r;
    $r = $run->( 'capo1', fields => join( '', map { $sel2->($_) } 1 .. 20 ) . '<select name="s21"><option value="a">a</option></select>' );
    ok( $r->{ok} && $r->{truncated}, 'choices in all, 20,001: truncated' ) or diag explain $r;
    $r = $run->( 'capf1', fields => join( '', map { "<input name=\"f$_\">" } 1 .. 501 ) );
    ok( $r->{ok} && $r->{truncated} && $r->{count} == 50, 'fields, 501: truncated, 50 listed' ) or diag explain $r;
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact', publictools_output_kb => undef );
};

subtest 'an attribute name runs to white space, "/", ">" or "=" (a first "=" and any quote belong to it), and a duplicate attribute keeps the first' => sub {
    reset_state();
    stub_page( 'an1', form => 'contact', fields => '<input name="a1"><input "name=who><input =name=who><input \'name=who2><input name="a2">' );
    my ($j) = fields_of( undef, '/an1', env => \%STUB );
    is_deeply( [ map { $_->{name} } @{ res($j)->{fields} || [] } ], [qw(a1 a2)], '<input "name=who> and <input =name=who> have no name attribute: no field who' ) or diag explain $j;
    stub_page( 'an2', form => 'contact', head => '<input type=hidden "name="_tk" value=B><input type=hidden =name=_tk value=C>' );
    my ($k) = fields_of( undef, '/an2', env => \%STUB );
    ok( res($k)->{ok}, 'a decoy "name="_tk" before the real token is not the token' ) or diag explain $k;
    is_deeply( [ map { $_->{name} } @{ res($k)->{fields} || [] } ], [qw(name note)], '... and the fields are the form\'s' );

    local @INC = ( "$root/extensions/publictools/lib", @INC );
    require Lazysite::Publictools::Actions;
    my $pf = sub { my $r = Lazysite::Publictools::Actions::_page_forms( $_[0] ); return $r ? @$r : () };
    my ($f1) = $pf->('<form "action=/evil action=/cgi-bin/form-handler.pl method=post><input type=hidden name=_form value=x></form>');
    is( $f1 && $f1->{attr}{action}, '/cgi-bin/form-handler.pl', '<form "action=/evil action=...>: the action is the one that is an attribute' );

    my ($f2) = $pf->('<form action=/a action=/b method=post method=get><input type=hidden name=_form value=A name=B value=C type=text><input name=a name=b type=email type=text value=v value=w></form>');
    is( $f2->{attr}{action}, '/a',   'a duplicate action keeps the first' );
    is( $f2->{attr}{method}, 'post', 'a duplicate method keeps the first' );
    is( $f2->{hidden}{_form}, 'A', 'a duplicate name, value and type keep the first' );
    is_deeply( [ map { "$_->{name}:$_->{type}" } @{ $f2->{fields} } ], ['a:email'], 'a field with two names and two types is the first name and the first type' );
};

subtest 'six 4 MB inputs grow the process by less than 64 MB, as read by a child' => sub {
    my $probe = "$d/mem-probe.pl";
    spit( $probe, <<'PROBE' );
use strict; use warnings;
my ( $mode, @a ) = @ARGV;
my $hid = '<input type="hidden" name="_form" value="x">';
if ( $mode eq 'gen' ) {
    my ( $case, $file ) = @a;
    my $h;
    if    ( $case == 1 ) { $h = '<input' . ( ' x' x 2_000_000 ) . '>' }
    elsif ( $case == 2 ) { $h = '<input ' . ( '=' x 4_000_000 ) . '>' }
    elsif ( $case == 3 ) { $h = '<form>' . $hid . '<label ' . ( 'a<b ' x 1_000_000 ) . '>' }
    elsif ( $case == 4 ) { $h = '<form>' . $hid . '<input ' . ( 'a=b c="d" \'e\' =f /g ' x 200_000 ) . '>' }
    elsif ( $case == 5 ) { $h = '<form>' . $hid . join( '', map { "<input name=n$_>" } 1 .. 200_000 ) . '</form>' }
    elsif ( $case == 6 ) { $h = '<form>' . $hid . '<select name=s>' . ( '<option value=a>' x 260_000 ) . '</select></form>' }
    open my $o, '>', $file or die; binmode $o; print {$o} $h; close $o; exit 0;
}
my ( $lib, $file ) = @a;
unshift @INC, split /:/, $lib;
require Lazysite::Publictools::Actions;
sub hwm { open my $fh, '<', '/proc/self/status' or die; while (<$fh>) { return $1 if /^VmHWM:\s+(\d+)/ } die }
open my $in, '<:raw', $file or die; my $h; read( $in, $h, -s $in ) or die; close $in;
utf8::upgrade($h);
if ( open my $cr, '>', '/proc/self/clear_refs' ) { print {$cr} "5\n"; close $cr }
my $before = hwm();
my @f = Lazysite::Publictools::Actions::_page_forms($h);
print 'GROWTH_KB ', hwm() - $before, "\n";
PROBE
    my $in    = "$d/mem-in.txt";
    my $libs  = join ':', "$root/lib", "$root/extensions/publictools/lib";
    my @guard = -x '/usr/bin/prlimit' ? ( '/usr/bin/prlimit', '--as=1073741824' ) : ();
    my %what = ( 1 => '4 MB of " x" in one tag', 2 => '4 MB of "=" in one tag', 3 => '4 MB of "a<b " in a label tag that closes late', 4 => '4 MB of attribute soup in one tag', 5 => 'a closed 4 MB form of 200,000 inputs', 6 => 'a closed 4 MB select of 260,000 options' );
    for my $c ( 1 .. 6 ) {
        run_child( [ $^X, $probe, 'gen', $c, $in ] );
        my $r = run_child( [ @guard, $^X, $probe, 'run', $libs, $in ] );
        my ($kb) = $r->{out} =~ /GROWTH_KB (-?\d+)/;
        ok( defined $kb && $kb < 64 * 1024, sprintf( '%s: %s', $what{$c}, defined $kb ? sprintf( 'grows the process by %.1f MB', $kb / 1024 ) : 'the probe did not finish (' . substr( $r->{err} // '', 0, 80 ) . ')' ) );
        unlink $in;
    }
};

done_testing();
