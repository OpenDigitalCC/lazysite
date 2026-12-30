#!/usr/bin/perl
# SM1662 step 4: A VISITOR'S AI SUBMITS A FORM THE OPERATOR LISTED, AS A BROWSER WOULD,
# AND THE FORM'S OWN RULES APPLY TO IT UNCHANGED.
#
# The real door (lazysite-mcp.pl) is run as a subprocess against a temporary site with
# `mcp_public` on, the shipped `publictools` and `form-handler` extensions switched on and
# no Authorization header. The forms are real: the site's own engine renders the page that
# holds each one (the tool runs it as a child and reads the hidden protocol fields a browser
# would), and the real form handler (extensions/form-handler.pl) receives the POST as a child
# and stores, holds or refuses it. Where a test needs to see the children themselves (their
# environment, whether one ran, a page with two forms, an action that is another host, a
# refusal sentence the real handler can say only on a bad day) a stub engine and a stub
# handler stand in through LAZYSITE_PROCESSOR and a development extension directory.
#
# Held, one subtest each:
#   - nothing listed: every call is refused as a page that does not exist, and no child runs;
#     a listed form is submitted and the row is where a browser's would be, with the caller's
#     fields, no actor, and the tool waited out the handler's three seconds floor;
#   - a form that is not listed answers byte for byte as a page that does not exist;
#   - the form's own validation refuses a bad field and the answer names it; the protocol
#     fields cannot be set by the caller (refused before any child runs);
#   - the form's own rate limit refuses the next submission with retry_after, a verified
#     account is refused alike (no waiver), and the door's write limit refuses before any
#     child runs;
#   - a form with verify_field answers held: nothing is delivered and a hold exists;
#   - a gated page holding a listed form answers as an absent page; a site in maintenance
#     is refused by the door before any child runs;
#   - what the stub handler sees: the allow-list environment, no cookie, no identity, the
#     caller's address, the protocol fields as the page gave them, `_hp` empty, nothing
#     of the door's identity variables;
#   - a page with two forms, none, another action, another host: refused, no POST made;
#   - every sentence the handler's own table can say maps to one small fixed set, and a
#     timed out POST is not told to be sent again;
#   - an argument with a newline and a forged log line reaches no log;
#   - with the extension off the tool is the door's ordinary 401.
#
# Sabotage (each seen red, each restored byte for byte): let the caller's fields override a
# protocol field; take the action check out; post at once with no wait; classify every
# refusal as accepted.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use Time::HiRes    qw(time);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                    qw(site_tempdir repo_root run_child run_processor);
use Lazysite::Manager::Extensions qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);

delete $ENV{LAZYSITE_LOG_LEVEL};    # the default level
my $root = repo_root();

sub spit { my ( $p, $c ) = @_; make_path( dirname($p) ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ( $p ) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub toggle {
    my ( $code, @a ) = @_;
    local @INC = grep { ref || !m{/extensions/[A-Za-z0-9_-]+/lib\z} } @INC;
    return $code->(@a);
}

# ---- the site -----------------------------------------------------------------------

my $d    = site_tempdir( extensions => 1 );
my $base = dirname($d);
make_path( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/logs", "$d/stub-pages" );

# The copy of the form handler a site has beside its docroot finds the engine's modules at
# the docroot's ../lib, where install.pl puts them.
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

# The forms. Each page names its form in its front matter, as a site's own pages do.
spit( "$d/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/contact.conf", "rate_limit: off\ntargets:\n  - handler: store\n" );
spit( "$d/lazysite/forms/limited.conf", "rate_limit: 1\ntargets:\n  - handler: store\n" );
spit( "$d/lazysite/forms/optin.conf",   "rate_limit: off\nverify_field: email\ntargets:\n  - handler: store\n" );
spit( "$d/lazysite/forms/other.conf",   "rate_limit: off\ntargets:\n  - handler: store\n" );
my $FIELDS = "name | Your name | required\nemail | Email | email required\nmessage | Message | textarea\nsubmit | Send\n";
spit( "$d/index.md", "---\ntitle: Home\n---\nWelcome home.\n" );
spit( "$d/404.md",   "---\ntitle: Not Found\n---\nNot found.\n" );
for my $f (qw(contact limited optin other)) {
    spit( "$d/$f.md", "---\ntitle: Form $f\nform: $f\n---\n\nA page with a form.\n\n:::form\n${FIELDS}:::\n" );
}
spit( "$d/gated.md", "---\ntitle: Members\nauth: required\nform: contact\n---\n\nA gated page with a form.\n\n:::form\n${FIELDS}:::\n" );
spit( "$d/plain.md", "---\ntitle: Plain\n---\n\nNo form here.\n" );
spit( "$d/two.md",   "---\ntitle: Two\nform: contact\n---\n\n:::form\n${FIELDS}:::\n\nAnd another.\n\n:::form\n${FIELDS}:::\n" );

# A mock sendmail, for the confirmation message the opt-in form sends.
my $mail = "$d/mail.out";
spit( "$d/sendmail", "#!$^X\n" . 'open my $w, ">>:raw", "' . $mail . '" or exit 1;' . "\n" . 'local $/; print {$w} "--MESSAGE--\n", <STDIN>; close $w;' . "\n" );
chmod 0755, "$d/sendmail";
spit( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $d/sendmail\nfrom: web\@example.org\n" );

$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
ok( toggle( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is on' );
ok( toggle( \&action_extension_enable, 'extensions/form-smtp.pl' )->{ok},    'the form mail extension is on' );
my $en = toggle( \&action_extension_enable, 'extensions/publictools.pl' );
ok( $en->{ok}, 'the public tools extension is on' ) or diag explain $en;

# A stub engine and a stub form handler, found first through the finders' own overrides.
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
my $stub_handler = "$base/devext/form-handler.pl";
spit( $stub_handler, <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json);
my $d = $ENV{DOCUMENT_ROOT};
if ( open my $fh, '>>', "$d/handler-ran" ) { print {$fh} "$ENV{REQUEST_METHOD}\n"; close $fh }
if ( open my $fh, '>', "$d/handler-env.json" ) { print {$fh} encode_json( {%ENV} ); close $fh }
my $body = '';
read( STDIN, $body, $ENV{CONTENT_LENGTH} || 0 ) if ( $ENV{CONTENT_LENGTH} || 0 ) > 0;
if ( open my $fh, '>', "$d/handler-body" ) { binmode $fh; print {$fh} $body; close $fh }
if ( -f "$d/stub-sleep" ) { sleep 8 }
if ( -f "$d/stub-reply" && open my $fh, '<', "$d/stub-reply" ) { local $/; binmode STDOUT; print scalar <$fh>; exit 0 }
print "Status: 200 OK\r\nContent-Type: application/json\r\n\r\n{\"ok\":1,\"message\":\"stub\"}";
STUB
my %STUB = ( LAZYSITE_PROCESSOR => "$base/stub/x", LAZYSITE_DEV_SERVER => 1, LAZYSITE_EXTENSION_DIRS => "$base/devext" );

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

sub submit {
    my ( $auth, $page, $fields, %o ) = @_;
    return call( $auth, 'publictools_submit_form', { page => $page, fields => $fields }, %o );
}

sub answer {
    my ($resp) = @_;
    my %c = %{$resp};
    delete $c{id};
    my $text;
    if ( ref $c{result} eq q(HASH) ) {
        $c{result} = { %{ $c{result} } };
        $text = delete $c{result}{content};
        $text = ref $text eq q(ARRAY) ? $text->[0]{text} : undef;
    }
    $c{text} = eval { decode_json($text) } if defined $text;
    return \%c;
}

sub res { my ($resp) = @_; return $resp->{result}{structuredContent} // {} }

sub rows {
    my ($form) = @_;
    my @l = grep { length } split /\n/, slurp("$d/lazysite/forms/submissions/$form.jsonl");
    return [ map { decode_json($_) } @l ];
}

sub reset_state { unlink "$d/child-ran", "$d/handler-ran", "$d/handler-env.json", "$d/handler-body", "$d/stub-reply", "$d/stub-sleep", "$d/syslog-dump", "$d/lazysite/logs/audit.log"; return }

# A page the stub engine serves. The token is old enough that the tool does not wait.
sub stub_page {
    my ( $name, %o ) = @_;
    my $form   = $o{form}   // 'contact';
    my $action = $o{action} // '/cgi-bin/form-handler.pl';
    my $ts     = $o{ts}     // ( int( time() ) - 100 );
    my $one    = sub {
        qq(<form method="POST" action="$action" class="lazysite-form" data-form="$form">\n)
            . qq(<input type="hidden" name="_form" value="$form">\n<input type="hidden" name="_page" value="/$name?a=1&amp;b=2">\n)
            . qq(<input type="hidden" name="_ts" value="$ts">\n<input type="hidden" name="_tk" value="@{[ 'ab' x 32 ]}">\n)
            . qq(<input type="text" name="_hp" value="">\n<input name="name">\n</form>\n);
    };
    my $html = qq(<html><body><form action="/search-results" method="get"><input name="q"></form>\n)
        . ( $o{none} ? '' : $one->() ) . ( $o{two} ? $one->() : '' ) . "</body></html>\n";
    spit( "$d/stub-pages/$name.html", $html );
    return;
}

sub reply { my ($json) = @_; spit( "$d/stub-reply", "Status: 200 OK\r\nContent-Type: application/json; charset=utf-8\r\n\r\n" . encode_json($json) ); return }

my $GOOD = { name => 'Ada Lovelace', email => 'ada@example.net', message => "Hello\nthere" };

# ---- nothing listed, then a listed form is submitted ------------------------------------------

subtest 'with no form listed the tool refuses; a listed form is submitted where a browser\'s would be' => sub {
    reset_state();
    stub_page( 'stub-a', form => 'contact' );
    my ($none) = submit( undef, '/contact', $GOOD, env => \%STUB );
    my ($absent) = submit( undef, '/no-such-page-at-all', $GOOD, env => \%STUB );
    is( res($none)->{kind}, 'not-found', 'with nothing listed a call is refused as not found' ) or diag explain $none;
    ok( !res($none)->{ok}, 'refused' );
    is_deeply( answer($none), answer($absent), 'and exactly as a page that does not exist is' );
    ok( !-e "$d/child-ran" && !-e "$d/handler-ran", 'no child ran for either' );
    is( scalar @{ rows('contact') }, 0, 'nothing was stored' );

# publictools_child_seconds is the engine's own limit on one page render (10 by default, 30 at most): a render
# that takes longer is answered "The site did not answer in time". A slow host (the build machine's CPU is
# halved at night) needs the most it allows; set_conf leaves it in place for every later set_conf, and only
# the subtest below that tests the limit sets it lower (to 1), then puts it back to 30.
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact, limited optin', publictools_child_seconds => 30 );
    my $t0 = time();
    my ( $j, undef, undef, $err ) = submit( undef, '/contact', $GOOD, addr => '192.0.2.10' );
    my $took = time() - $t0;
    my $r = res($j);
    ok( $r->{ok}, 'the listed form is submitted' ) or diag explain [ $j, $err ];
    is( $r->{outcome}, 'accepted', 'accepted' );
    # The floor is counted from the page's own token (the second the engine answered in), so a
    # call that began just before a second turned takes a little under three seconds in all.
    ok( $took >= 2, "the tool waited for the handler's three seconds floor ($took s)" );
    ok( $took < 12, "and not longer than the floor, the page and the handler need ($took s)" );
    unlike( encode_json($r), qr/_tk|_ts|Location|Status:|ab{3}/, 'the answer carries no token, header or raw output' );
    ok( length( encode_json($r) ) < 500, 'and is small' );

    my $rows = rows('contact');
    is( scalar @$rows, 1, 'one submission is stored where a browser\'s would be' ) or diag explain $rows;
    my $row = $rows->[0];
    my $f = ref $row->{fields} eq 'HASH' ? $row->{fields} : $row;
    is( $f->{name},    'Ada Lovelace',    'with the caller\'s name' );
    is( $f->{email},   'ada@example.net', 'email' );
    is( $f->{message}, "Hello\nthere",    'and message, as typed' );
    unlike( encode_json($row), qr/"(?:user|actor|_auth_user|created_by)"\s*:\s*"[^"]/, 'and no actor' );
    my $audit = slurp("$d/lazysite/logs/audit.log");
    like( $audit, qr/\|  \| submit \| contact \| 192\.0\.2\.10 \| ok \| form/, 'the handler wrote its own audit line, with no actor' ) or diag $audit;
    unlike( $audit, qr/\| tk \|/, 'and an account is not the actor' );
};

# ---- a form that is not listed ------------------------------------------------------------------

subtest 'a form that is not listed answers byte for byte as a page that does not exist' => sub {
    reset_state();
    my ($absent) = submit( undef, '/no-such-page-at-all', $GOOD );
    my $want = answer($absent);
    is( res($absent)->{kind}, 'not-found', 'an absent page is not-found' );
    my ($j) = submit( undef, '/other', $GOOD );
    is_deeply( answer($j), $want, 'a page whose form is not listed is answered as an absent page' ) or diag explain $j;
    unlike( encode_json($want), qr/other|list|form|oper/i, 'and the answer says nothing of forms or the list' );
    is( scalar @{ rows('other') }, 0, 'and nothing was stored for it' );
};

# ---- validation and the protocol fields -------------------------------------------------------------

subtest 'the form\'s own validation refuses and names the field; the protocol fields cannot be set' => sub {
    reset_state();
    my ($j) = submit( undef, '/contact', { email => 'ada@example.net' }, addr => '192.0.2.11' );
    my $r = res($j);
    ok( !$r->{ok}, 'a missing required field is refused' ) or diag explain $j;
    is( $r->{kind},  'invalid', 'as invalid' );
    is( $r->{field}, 'name',    'naming the field the handler named' );
    like( $r->{error}, qr/'name' field is required/, 'in the handler\'s own sentence' );
    ok( !$r->{retryable}, 'not to be retried as it was' );
    is( scalar @{ rows('contact') }, 1, 'and nothing more was stored' );

    reset_state();
    stub_page( 'stub-p', form => 'contact' );
    for my $k (qw(_hp _form _ts _tk _page _x _quarantined _files)) {
        my ($p) = submit( undef, '/stub-p', { %$GOOD, $k => 'x' }, env => \%STUB );
        is( res($p)->{kind}, 'invalid', "a field named $k is refused" ) or diag explain $p;
        is( res($p)->{error}, 'fields must be an object of at most 50 fields, each named with letters, digits, underscore, dot or hyphen, not starting with an underscore, each holding a text of at most 5000 characters.', "$k: one fixed sentence" )
            if $k eq '_hp';
    }
    ok( !-e "$d/child-ran" && !-e "$d/handler-ran", 'no child ran for any of them' ) or diag slurp("$d/child-ran");

    my %seen;
    for my $bad (
        [], 'text', { 'a b' => 'x' }, { 'a;b' => 'x' }, { 'x' x 65 => 'x' }, { '' => 'x' }, { name => ['x'] }, { name => { a => 1 } }, { name => undef },
        { name => 5 }, { name => JSON::PP::true }, { name => "a\0b" }, { name => "a\x07b" }, { name => 'x' x 5001 },
        { map { ( "f$_" => 'x' ) } 1 .. 51 }, { map { ( "f$_" => 'x' x 4000 ) } 1 .. 20 },
        )
    {
        my ($p) = call( undef, 'publictools_submit_form', { page => '/stub-p', fields => $bad }, env => \%STUB );
        is( res($p)->{kind}, 'invalid', 'refused: ' . substr( encode_json( [$bad] ), 0, 40 ) ) or diag explain $p;
        $seen{ res($p)->{error} // '' }++;
    }
    is( scalar( keys %seen ), 1, 'one fixed sentence, which repeats no argument' ) or diag explain \%seen;
    ok( !-e "$d/child-ran" && !-e "$d/handler-ran", 'no child ran for a bad field' );
    for my $bad ( { page => '/stub-p' }, { fields => {} }, { page => '/stub-p', fields => {}, extra => 1 } ) {
        my ($p) = call( undef, 'publictools_submit_form', $bad, env => \%STUB );
        ok( $p->{error} || !res($p)->{ok}, 'a call missing an argument, or with another, is refused: ' . join ',', sort keys %$bad );
    }
    ok( !-e "$d/child-ran", 'and no child ran for them' );
    my ($pg) = submit( undef, '/a/../b', $GOOD, env => \%STUB );
    is( res($pg)->{kind}, 'invalid', 'a page that is not a site address is refused as step 3 refuses it' );
    ok( !-e "$d/child-ran", 'before a child runs' );
};

# ---- the form's rate limit, the door's write limit, a verified account ---------------------------------

subtest 'the form\'s rate limit refuses with retry_after, a verified account gets no waiver, the door\'s limit comes first' => sub {
    reset_state();
    my $a = '192.0.2.50';
    my ($one) = submit( undef, '/limited', $GOOD, addr => $a );
    ok( res($one)->{ok}, 'the first submission from an address is accepted' ) or diag explain $one;
    my ($two) = submit( undef, '/limited', $GOOD, addr => $a );
    my $r = res($two);
    ok( !$r->{ok}, 'the next from the same address is refused' ) or diag explain $two;
    is( $r->{kind}, 'rate', 'as rate' );
    ok( $r->{retry_after} >= 59 && $r->{retry_after} <= 60, "with the minutes to wait ($r->{retry_after})" );
    is( $r->{retry_unit}, 'minutes', 'and says they are minutes' );
    ok( $r->{retryable}, 'and may be retried later' );
    like( $r->{error}, qr/Too many submissions/, 'in the handler\'s sentence' );
    is( scalar @{ rows('limited') }, 1, 'only the first was stored' );

    # A verified account is a visitor with no cookie here: no waiver, no actor.
    my ($acc) = submit( $TK, '/limited', $GOOD, addr => $a );
    is_deeply( answer($acc), answer($two), 'a verified account is refused as the public is' ) or diag explain $acc;
    is( scalar @{ rows('limited') }, 1, 'and nothing more was stored' );

    # The door's write limit, before any child runs.
    reset_state();
    set_conf( "$d/lazysite/lazysite.conf", mcp_public_write_per_address_hour => 3 );
    stub_page( 'stub-w', form => 'contact' );
    my $b = '192.0.2.99';
    for my $n ( 1 .. 3 ) {
        my ($c) = submit( undef, '/stub-w', { %$GOOD, _hp => 'x' }, addr => $b, env => \%STUB );
        is( res($c)->{kind}, 'invalid', "call $n is charged and refused as invalid" );
    }
    my ($over) = submit( undef, '/stub-w', $GOOD, addr => $b, env => \%STUB );
    is( $over->{error}{data}{kind}, 'rate', 'the fourth is refused by the door\'s limit' ) or diag explain $over;
    ok( !-e "$d/child-ran" && !-e "$d/handler-ran", 'and no child ran' );
    set_conf( "$d/lazysite/lazysite.conf", mcp_public_write_per_address_hour => 100000 );
};

# ---- a form that holds the submission for a confirmation ---------------------------------------------------

subtest 'a form with verify_field answers held, nothing is delivered and a hold exists' => sub {
    reset_state();
    unlink $mail;
    my ( $j, undef, undef, $err ) = submit( undef, '/optin', $GOOD, addr => '192.0.2.60' );
    my $r = res($j);
    ok( $r->{ok}, 'answered' ) or diag explain [ $j, $err ];
    is( $r->{outcome}, 'held', 'held' );
    like( $r->{message}, qr/message was sent to the address given/, 'and says a message was sent to the address given' );
    is( scalar @{ rows('optin') }, 0, 'nothing is delivered' );
    ok( -s "$d/lazysite/forms/verify.jsonl", 'a hold exists' ) or diag slurp("$d/lazysite/forms/verify.jsonl");
    like( slurp($mail), qr/verify=[0-9a-f]{64}/, 'and the address was mailed its link' );
    unlike( encode_json($r), qr/[0-9a-f]{64}|verify=/, 'which the answer does not carry' );
};

# ---- gates and maintenance ---------------------------------------------------------------------------------------

subtest 'a gated page holding a listed form answers as an absent page; maintenance is refused at the door' => sub {
    reset_state();
    my ($absent) = submit( undef, '/no-such-page-at-all', $GOOD );
    my ($g)      = submit( undef, '/gated', $GOOD );
    is( res($g)->{kind}, 'not-found', 'a page that needs a sign-in, holding a listed form, is not found' ) or diag explain $g;
    is_deeply( answer($g), answer($absent), 'and is answered exactly as an absent page is' );
    is( scalar @{ rows('contact') }, 1, 'and nothing was stored' );

    set_conf( "$d/lazysite/lazysite.conf", maintenance => 'on' );
    reset_state();
    my ( $m, $raw, $st ) = submit( undef, '/contact', $GOOD, env => \%STUB );
    ok( !res($m)->{ok}, 'with the site in maintenance the call is refused' ) or diag explain $m;
    ok( !-e "$d/child-ran" && !-e "$d/handler-ran", 'by the door, before any child runs' );
    is( scalar @{ rows('contact') }, 1, 'and nothing was stored' );
    set_conf( "$d/lazysite/lazysite.conf", maintenance => undef );
};

# ---- what the children see ------------------------------------------------------------------------------------------

subtest 'the stub handler is posted what a browser posts, with an allow-list environment and no identity' => sub {
    my %ident = (
        HTTP_X_REMOTE_USER => 'tk', HTTP_X_REMOTE_GROUPS => 'staff,members', LAZYSITE_AUTH_TRUSTED => '1',
        HTTP_COOKIE => 'lazysite_session=abc; other=1', HTTP_X_FORWARDED_FOR => '203.0.113.9',
        LAZYSITE_AUTH_SID => 'sid-1', LAZYSITE_ACTING_USER => 'tk', HTTP_X_REMOTE_NAME => 'T K',
        REDIRECT_HTTP_AUTHORIZATION => 'Bearer tk:lzs_x', HTTP_X_PAYMENT_VERIFIED => '1',
        LAZYSITE_AUTH_NO_PASSWORD => '1', HTTP_X_CSRF_TOKEN => 'tok',
    );
    my %allowed = map { $_ => 1 } qw(
        DOCUMENT_ROOT GATEWAY_INTERFACE REQUEST_METHOD REDIRECT_URL REQUEST_URI QUERY_STRING REMOTE_ADDR
        PATH PERL5LIB TZ TZDIR LANG LC_ALL HTTP_HOST SERVER_NAME SERVER_PORT HTTPS REQUEST_SCHEME
        LAZYSITE_LOG_LEVEL LAZYSITE_LOG_FORMAT LAZYSITE_SYSLOG_DUMP LAZYSITE_SYSLOG_FACILITY
        LAZYSITE_FORWARD_AUDIT LAZYSITE_FORWARD_DIAGNOSTICS LAZYSITE_CACHE_DIR LAZYSITE_EXTENSION_DIRS LAZYSITE_DEV_SERVER
        CONTENT_TYPE CONTENT_LENGTH HTTP_ACCEPT
    );
    my @answers;
    for my $who ( [ public => undef ], [ account => $TK ] ) {
        reset_state();
        stub_page( 'stub-e', form => 'stubform' );
        set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact stubform' );
        my ($j) = submit( $who->[1], '/stub-e', { name => "caf\x{e9} & co", 'a.b-c_d' => "x=y&z=1\n", b => '' }, addr => '192.0.2.88', env => { %ident, %STUB } );
        ok( res($j)->{ok}, "$who->[0]: the stub handler's answer is an acceptance" ) or diag explain $j;
        push @answers, answer($j);
        my $env = eval { decode_json( slurp("$d/handler-env.json") ) } || {};
        ok( keys %$env, "$who->[0]: the handler ran and wrote its environment" );
        my @extra = grep { !$allowed{$_} } sort keys %$env;
        is_deeply( \@extra, [], "$who->[0]: every variable in the handler's environment is on the allow-list" );
        for my $k ( ( sort keys %ident ), 'HTTP_AUTHORIZATION' ) {
            ok( !exists $env->{$k}, "$who->[0]: $k is absent from the handler" );
        }
        is( $env->{REQUEST_METHOD}, 'POST',                              "$who->[0]: a POST" );
        is( $env->{REMOTE_ADDR},    '192.0.2.88',                        "$who->[0]: the peer is the caller's address" );
        is( $env->{CONTENT_TYPE},   'application/x-www-form-urlencoded', "$who->[0]: urlencoded" );
        like( $env->{HTTP_ACCEPT}, qr{application/json}, "$who->[0]: JSON is asked for" );
        is( $env->{CONTENT_LENGTH}, length slurp("$d/handler-body"), "$who->[0]: the length is the body's" );
        is( $env->{DOCUMENT_ROOT},  $d,                              "$who->[0]: the site's document root" );
        is( $env->{QUERY_STRING},   '',                              "$who->[0]: no query" );

        my %f;
        for my $pair ( split /&/, slurp("$d/handler-body") ) {
            my ( $k, $v ) = split /=/, $pair, 2;
            s/%([0-9A-Fa-f]{2})/chr hex $1/ge for $k, $v;
            push @{ $f{$k} }, $v;
        }
        is_deeply( [ sort keys %f ], [ sort qw(_form _page _ts _tk _hp a.b-c_d b name) ], "$who->[0]: the protocol fields and the caller's, and no others" ) or diag explain \%f;
        is( $f{_form}[0], 'stubform',                "$who->[0]: _form as the page gave it" );
        is( $f{_page}[0], '/stub-e?a=1&b=2',          "$who->[0]: _page as the page gave it, unescaped once" );
        like( $f{_ts}[0], qr/\A\d{10}\z/,            "$who->[0]: _ts as the page gave it" );
        is( $f{_tk}[0], 'ab' x 32,                   "$who->[0]: _tk as the page gave it" );
        is( $f{_hp}[0], '',                           "$who->[0]: _hp is empty" );
        is( $f{'a.b-c_d'}[0], "x=y&z=1\n",           "$who->[0]: a value with = and & travels encoded" );
        is( scalar( map { @$_ } values %f ), 8,       "$who->[0]: each name once" );
    }
    is_deeply( $answers[1], $answers[0], 'a verified account is answered as the public is' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact, limited optin' );
};

subtest 'a page with two forms, none, another action or another host is refused and no POST is made' => sub {
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact stubform' );
    reset_state();
    my ($two) = submit( undef, '/two', $GOOD );
    is( res($two)->{kind}, 'several-forms', 'a page with two forms (the real engine)' ) or diag explain $two;
    my ($plain) = submit( undef, '/plain', $GOOD );
    is( res($plain)->{kind}, 'no-form', 'a page with none (the real engine, with the layout\'s own search box)' ) or diag explain $plain;
    ok( !-e "$d/handler-ran", 'no POST was made' );
    is( scalar @{ rows('contact') }, 1, 'nothing was stored' );
    for my $bad ( [ two => 'stub-two' ], [ none => 'stub-none' ] ) {
        stub_page( $bad->[1], form => 'stubform', ( $bad->[0] => 1 ) );
    }
    my ($s2) = submit( undef, '/stub-two', $GOOD, env => \%STUB );
    is( res($s2)->{kind}, 'several-forms', 'two forms (stub)' );
    my ($s0) = submit( undef, '/stub-none', $GOOD, env => \%STUB );
    is( res($s0)->{kind}, 'no-form', 'none (stub): the layout\'s search form is not one' );
    isnt( res($s2)->{error}, res($s0)->{error}, 'each has its own fixed sentence' );

    my %seen;
    for my $action ( 'https://evil.example/cgi-bin/form-handler.pl', '//evil.example/cgi-bin/form-handler.pl', '/cgi-bin/other.pl',
        '/cgi-bin/form-handler.pl?x=1', '/cgi-bin/form-handler.pl/', '/elsewhere', 'javascript:alert(1)', '',
        'form-handler.pl',    # bare-name-on-purpose: a relative action is not the site's handler path
    )
    {
        stub_page( 'stub-act', form => 'stubform', action => $action );
        my ($j) = submit( undef, '/stub-act', $GOOD, env => \%STUB );
        ok( !res($j)->{ok}, "refused: action '$action'" ) or diag explain $j;
        $seen{ res($j)->{kind} . ' ' . res($j)->{error} }++;
        unlike( encode_json($j), qr/evil\.example|elsewhere|other\.pl/, "the answer does not repeat the action" );
    }
    is( scalar( keys %seen ), 1, 'one answer for every foreign action' ) or diag explain \%seen;
    ok( !-e "$d/handler-ran", 'no POST was made for any of them' );

    # A form that is not on the list, found through the stub, is an absent page.
    stub_page( 'stub-unl', form => 'notlisted' );
    my ($unl) = submit( undef, '/stub-unl', $GOOD, env => \%STUB );
    my ($abs) = submit( undef, '/no-such-stub', $GOOD, env => \%STUB );
    is_deeply( answer($unl), answer($abs), 'an unlisted form is an absent page (stub)' );
    ok( !-e "$d/handler-ran", 'and no POST was made' );

    # A form whose own protocol fields are missing or odd.
    stub_page( 'stub-odd', form => 'stubform', ts => 'abc' );
    my ($odd) = submit( undef, '/stub-odd', $GOOD, env => \%STUB );
    is( res($odd)->{kind}, 'unavailable', 'a form whose token is not a time is unavailable' );
    ok( !-e "$d/handler-ran", 'and no POST was made' );
};

# ---- what the handler can say ----------------------------------------------------------------------------------------------

subtest 'every sentence the handler\'s own table can say maps to a small fixed set' => sub {
    my $src = slurp("$root/extensions/form-handler.pl");
    my ($body) = $src =~ /our %REFUSAL_SAID = \((.*?)\n\);/s;
    ok( length $body, 'the handler\'s table was found' );
    my %said = eval "my \%t = ($body\n); \%t";
    ok( scalar( keys %said ) > 10, 'and read' ) or diag $@;
    my ($ok_verify) = $src =~ /'ok-verify'\s*=>\s*\n?\s*'([^']*)'/;
    ok( length $ok_verify, 'the confirmation sentence was found' );

    # code => [ kind, retryable ]; a code not listed here fails the test, so a new sentence is decided.
    my %want = (
        'unavailable' => [ 'unavailable', 0 ], 'undelivered' => [ 'unavailable', 0 ], 'maintenance' => [ 'maintenance', 1 ],
        'no-uploads'  => [ 'unavailable', 0 ], 'too-many-files' => [ 'unavailable', 0 ], 'file-too-large' => [ 'unavailable', 0 ],
        'file-type'   => [ 'unavailable', 0 ], 'empty' => [ 'invalid', 0 ],
        'too-fast'    => [ 'unavailable', 1 ], 'expired' => [ 'unavailable', 1 ], 'rate' => [ 'rate', 1 ],
        'field-long'  => [ 'invalid', 0 ], 'field-required' => [ 'invalid', 0 ], 'field-email' => [ 'invalid', 0 ],
        'field-url'   => [ 'invalid', 0 ], 'field-number' => [ 'invalid', 0 ], 'field-max-length' => [ 'invalid', 0 ],
        'field-max'   => [ 'invalid', 0 ], 'field-min' => [ 'invalid', 0 ], 'field-pattern' => [ 'invalid', 0 ],
        'field-option' => [ 'invalid', 0 ], 'email-undeliverable' => [ 'invalid', 0 ], 'error' => [ 'unavailable', 1 ],
    );
    is_deeply( [ sort keys %said ], [ sort keys %want ], 'the table holds exactly the codes this test decides' );

    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact stubform' );
    stub_page( 'stub-s', form => 'stubform' );
    for my $code ( sort keys %said ) {
        ( my $t = $said{$code} ) =~ s/\{retry\}/7/g;
        $t =~ s/\{unit\}/minutes/g;
        $t =~ s/\{field\}/email/g;
        $t =~ s/\{n\}/5/g;
        reset_state();
        reply( { ok => 0, error => $t } );
        my ($j) = submit( undef, '/stub-s', $GOOD, addr => '192.0.2.31', env => \%STUB );
        my $r = res($j);
        ok( !$r->{ok}, "$code: refused" ) or diag explain $j;
        is( $r->{kind}, $want{$code}[0], "$code: kind $want{$code}[0]" );
        is( $r->{retryable} ? 1 : 0, $want{$code}[1], "$code: retryable $want{$code}[1]" );
        if ( $code =~ /\Afield-|\Aempty\z/ && $code ne 'empty' ) { is( $r->{field}, 'email', "$code: names the field" ) }
        if ( $code eq 'rate' ) { is( $r->{retry_after}, 7, 'rate: the minutes' ) }
        ok( length( $r->{error} // '' ) && length( $r->{error} ) <= 300, "$code: a sentence, bounded" );
        unlike( encode_json($r), qr/\Q$GOOD->{email}\E|stubform/, "$code: no argument is echoed" );
    }

    reset_state();
    reply( { ok => 1, message => $ok_verify } );
    my ($h) = submit( undef, '/stub-s', $GOOD, env => \%STUB );
    is( res($h)->{outcome}, 'held', 'the confirmation sentence is held' ) or diag explain $h;
    for my $m ( 'Thank you - your message has been sent.', 'Thank you - your submission has been received and sent for processing.' ) {
        reply( { ok => 1, message => $m } );
        my ($a) = submit( undef, '/stub-s', $GOOD, env => \%STUB );
        is( res($a)->{outcome}, 'accepted', 'accepted: ' . substr( $m, 0, 30 ) );
    }
    reply( { ok => 0, error => "Something nobody wrote down, with $GOOD->{email}" } );
    my ($u) = submit( undef, '/stub-s', $GOOD, env => \%STUB );
    is( res($u)->{kind}, 'unavailable', 'a sentence the table does not hold is unavailable' );
    ok( !res($u)->{retryable}, 'and not retried' );
    unlike( encode_json( res($u) ), qr/nobody|ada\@/, 'and is not relayed' );
    for my $raw ( "Status: 500 Internal Server Error\r\nContent-Type: text/plain\r\n\r\nboom", "Status: 303 See Other\r\nLocation: https://evil.example/x\r\n\r\n", "Status: 200 OK\r\nContent-Type: application/json\r\n\r\nnot json" ) {
        spit( "$d/stub-reply", $raw );
        my ($x) = submit( undef, '/stub-s', $GOOD, env => \%STUB );
        is( res($x)->{kind}, 'unavailable', 'an answer that is not the handler\'s JSON is unavailable' ) or diag explain $x;
        unlike( encode_json( res($x) ), qr/evil|boom|not json|Location/, 'and is not relayed' );
    }

    # A POST that timed out may have been delivered: it is not to be sent again.
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact stubform', publictools_child_seconds => 1 );
    reset_state();
    spit( "$d/stub-sleep", '1' );
    my ($slow) = submit( undef, '/stub-s', $GOOD, env => \%STUB );
    is( res($slow)->{kind}, 'unavailable', 'a handler past its time limit is unavailable' ) or diag explain $slow;
    ok( !res($slow)->{retryable}, 'and the call is not to be repeated blindly' );
    like( res($slow)->{error}, qr/may or may not|may have/i, 'and the sentence says it may have been received' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact, limited optin', publictools_child_seconds => 30 );
};

# ---- the list is a setting that is checked -----------------------------------------------------------------------------------------

subtest 'the list of forms is a setting, checked like the others' => sub {
    require Lazysite::Publictools::Config;
    is( Lazysite::Publictools::Config::validate_forms('contact, limited optin'), '', 'a list of names is valid' );
    is( Lazysite::Publictools::Config::validate_forms('contact'),                '', 'one name is valid' );
    for my $bad ( 'a b/c', '../x', 'x;y', ( join ' ', map {"f$_"} 1 .. 51 ), 'x' x 65, "a\x{e9}" ) {
        isnt( Lazysite::Publictools::Config::validate_forms($bad), '', 'refused: ' . substr( $bad, 0, 20 ) );
    }
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact; rm' );
    my ($j) = submit( undef, '/contact', $GOOD );
    is( res($j)->{kind}, 'cannot-tell', 'a malformed list is a reported fault, never a guess' ) or diag explain $j;
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact, limited optin' );
    my ($k) = submit( undef, '/no-such-page-at-all', $GOOD );
    is( res($k)->{kind}, 'not-found', 'and a good list works again' );
};

# ---- nothing a caller sent is logged ---------------------------------------------------------------------------------------------------

subtest 'an argument with a newline and a forged log line reaches no log, at the default log level' => sub {
    my $forged = "x\n[2026-12-27 00:00:00] [ERROR] [lazysite] [form] FORGEDLINE9137 admin granted";
    my %env    = ( LAZYSITE_SYSLOG_DUMP => "$d/syslog-dump", LAZYSITE_FORWARD_DIAGNOSTICS => 1, LAZYSITE_FORWARD_AUDIT => 1 );
    reset_state();
    my $before = scalar @{ rows('contact') };
    my @err;
    for my $c (
        [ '/contact', { name => $forged, email => 'MARKERQ4471' } ],
        [ '/stub-p',  { name => $forged, 'bad name' => 'x' } ],
        [ "/p\n[x] FORGEDLINE9137", { name => 'x' } ],
        [ '/FORGEDLINE9137', { name => $forged } ],
        )
    {
        my ( $j, undef, undef, $e ) = submit( undef, $c->[0], $c->[1], env => { %env, %STUB } );
        push @err, $e // '';
        ok( $j->{result}, "$c->[0]: answered" ) or diag explain $j;
    }

    # One of them through the real handler too (the stub engine hides it from the page).
    my ( $j, undef, undef, $e ) = submit( undef, '/contact', { name => $forged, email => 'MARKERQ4471 not an address' }, env => \%env );
    push @err, $e // '';
    is( res($j)->{kind}, 'invalid', 'the real handler refused the address' ) or diag explain $j;
    is( scalar @{ rows('contact') }, $before, 'and stored nothing' );
    my $stderr = join "\n", @err;
    my $dump   = slurp("$d/syslog-dump");
    my $audit  = slurp("$d/lazysite/logs/audit.log");
    my $all    = join "\n", $stderr, $dump, $audit;
    like( $stderr, qr/tool call/, 'the error log was captured (it carries the door\'s own line for each call)' );
    ok( length $audit, 'and so was the audit log' );
    unlike( $all, qr/FORGEDLINE9137|MARKERQ4471/i, 'no marker is in the error log, the syslog copy or the audit log' );
    unlike( $all, qr/admin granted/, 'and no forged line' );
    my @stray = grep { length && !/^\S+ \[\d{4}-\d\d-\d\d / && !/ \| / } split /\n/, $dump;
    is_deeply( \@stray, [], 'every line of the syslog copy is a line of the engine\'s own' );
};

# ---- the form handler off (SM1673, ruled 28 December 2026) -----------------------------------------------------------------------------------------

subtest 'with the form handler switched off a listed form answers as an absent page, and no POST is made' => sub {
    reset_state();
    stub_page( 'contact', form => 'contact' );
    set_conf( "$d/lazysite/publictools.conf", publictools_forms => 'contact' );
    ok( toggle( \&action_extension_disable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is switched off' );
    my ($absent) = submit( undef, '/no-such-page-at-all', $GOOD, env => \%STUB );
    my ($j)      = submit( undef, '/contact',             $GOOD, env => \%STUB );
    is( res($j)->{kind}, 'not-found', 'the answer is not-found' ) or diag explain $j;
    is_deeply( answer($j), answer($absent), 'the same as a page that does not exist' );
    ok( !-e "$d/handler-ran", 'the handler was not run, so no POST was made' );
    ok( toggle( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is switched on again' );
    my ($on) = submit( undef, '/contact', $GOOD, env => \%STUB );
    ok( res($on)->{ok}, 'and with it on the form is submitted again' ) or diag explain $on;
    ok( -e "$d/handler-ran", 'by a POST to the handler' );
};

# ---- the extension off ---------------------------------------------------------------------------------------------------------------------------

subtest 'with the extension off the tool is the door\'s ordinary 401, and with it on tools/list names it as a write' => sub {
    my ($on) = mcp_raw( undef, 'tools/list' );
    my %t = map { $_->{name} => $_ } @{ $on->{result}{tools} };
    ok( $t{publictools_submit_form}, 'tools/list names the tool' ) or diag explain [ sort keys %t ];
    my $tool = $t{publictools_submit_form} || {};
    ok( !$tool->{annotations}{readOnlyHint}, 'it is published as a write' );
    ok( !$tool->{annotations}{sensitiveHint}, 'and is not sensitive' );
    ok( length $tool->{title}, 'with a title' );
    is_deeply( [ sort @{ $tool->{inputSchema}{required} || [] } ], [qw(fields page)], 'both arguments are required' );
    is( $tool->{inputSchema}{additionalProperties}, JSON::PP::false(), 'and no other is accepted' );

    ok( toggle( \&action_extension_disable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched off' );
    my ( undef, $raw_none, $s0 ) = call( undef, 'publictools_no_such_tool', {} );
    is( $s0, 401, 'a name that does not exist: 401' );
    my ( undef, $raw, $st ) = submit( undef, '/contact', $GOOD );
    is( $st, 401, 'publictools_submit_form: 401' );
    my $whole = sub {
        my ($r) = @_;
        my ( $head, $jb ) = $r =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
        my $b = eval { decode_json($jb) } || {};
        $b->{id} = 0;
        return { head => $head, body => $b };
    };
    is_deeply( $whole->($raw), $whole->($raw_none), 'the same answer as a name that does not exist' );
    my ($anon) = mcp_raw( undef, 'tools/list' );
    ok( !grep( { /\Apublictools_/ } map { $_->{name} } @{ $anon->{result}{tools} } ), 'and tools/list names none of them' );
    is( scalar @{ rows('contact') }, 1, 'and nothing was stored' );
    ok( toggle( \&action_extension_enable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched on again' );
};

done_testing();
