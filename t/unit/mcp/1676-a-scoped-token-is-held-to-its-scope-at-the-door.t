#!/usr/bin/perl
# SM1662 step 5 (C6): A TOKEN'S SCOPE IS STORED AND CHECKED AT THE MCP DOOR.
#
# The real lazysite-mcp.pl is run as a subprocess against a temporary site whose
# extension (probe) declares PUBLIC rows and account rows, and a second extension (probe2)
# that is switched off in one subtest. The OAuth store holds the tokens, written with
# Lazysite::Auth::OAuth (a scope asked for, a scope taken out, a scope that is not one).
# The users tool is a stub that knows the account `op` and `unknown`.
#
# What is held, one subtest each: a token with no scope (or `mcp`) is an account's own and
# lists what a static bearer lists; `public:write` and `public:read` list only what they may
# call; each scope's calls and refusals; the refusal of a tool that exists but is not
# public equals the refusal of a name that does not exist, whole; a `public:*` call runs
# with the public caller's context and is counted and audited as a public call and
# refused past the hourly limit; with `mcp_public` off a `public:*` token calls nothing
# public; the introspection tools tell a `public:*` token nothing of the account; a scope
# that is present and is not one of the three is no access at all; a token of an
# account that is gone is the 401 of today.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use Digest::SHA    qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child run_processor);
use Lazysite::Manager::Extensions  qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);
use Lazysite::Auth::OAuth ();

delete $ENV{LAZYSITE_LOG_LEVEL};    # the default level: a test at ERROR hid a leak
my $root = repo_root();
my $F    = JSON::PP::false;
my $M    = 'ProbePub';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->ascii->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

sub schema {
    my (%props) = @_;
    return { type => 'object', properties => {%props}, required => [ sort keys %props ], additionalProperties => $F };
}

sub pub {
    my (%r) = @_;
    return {
        gate => 'PUBLIC', public_reason => 'the test says so', title => $r{title} // 'A public tool',
        params => [], input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        %r,
    };
}

sub rows {
    return (
        { name => 'probe-echo', mcp => 'probe_echo', handler => "${M}::Actions::echo",
            gate         => ['probe_things'], cookie_cap => 'probe_things', mutates => 1,
            params       => [ { name => 'word', in => 'body', required => 1 } ],
            description  => 'Echo a word.',
            input_schema => schema( word => { type => 'string' } ),
        },
        { name => 'probe-who', mcp => 'probe_who', handler => "${M}::Actions::who",
            gate => 'ALWAYS', always_reason => 'it answers only who the caller is, which the caller already knows',
            params       => [], description => 'Who am I, to the probe.',
            input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        },
        pub( name => 'probe-lookup', mcp => 'probe_lookup', handler => "${M}::Actions::lookup",
            title => 'Look a thing up', params => [ { name => 'q', in => 'query', required => 1 } ],
            description => 'Look a thing up by a word.', input_schema => schema( q => { type => 'string' } ) ),
        pub( name => 'probe-book', mcp => 'probe_book', handler => "${M}::Actions::book",
            title  => 'Ask for a booking', mutates => 1, sensitive => 1,
            params => [ { name => 'who', in => 'body', required => 1 } ],
            description => 'Ask for a booking.', input_schema => schema( who => { type => 'string' } ) ),
        pub( name => 'probe-ctx', mcp => 'probe_ctx', handler => "${M}::Actions::ctx",
            title => 'Show the context', description => 'Say what the handler was handed.' ),
        pub( name => 'probe-wide', mcp => 'probe_wide', handler => "${M}::Actions::wide",
            title => 'A wide change', mutates => 1, instance_wide => 1, description => 'Change something instance-wide.' ),
        pub( name => 'probe-note', mcp => 'probe_note', handler => "${M}::Actions::lookup",
            title => 'Leave a note', mutates => 1, params => [ { name => 'q', in => 'query', required => 1 } ],
            description => 'Leave a note.', input_schema => schema( q => { type => 'string' } ) ),
        pub( name => 'probe-boom', mcp => 'probe_boom', handler => "${M}::Actions::boom",
            title => 'A tool that dies', params => [ { name => 'q', in => 'query', required => 1 } ],
            description => 'Die with the argument.', input_schema => schema( q => { type => 'string' } ) ),
        pub( name => 'probe-acl', mcp => 'probe_acl', handler => "${M}::Actions::acl",
            title => 'Show the access state', description => 'Say what the access module believes of the caller.' ),
        pub( name => 'probe-refuse', mcp => 'probe_refuse', handler => "${M}::Actions::refuse",
            title => 'A tool that refuses', params => [ { name => 'mode', in => 'query', required => 1 } ],
            description => 'Refuse in the way the mode says.', input_schema => schema( mode => { type => 'string' } ) ),
    );
}

sub cap_info {
    return {
        section => 'Operations', label => 'Probe things', title => 'Probe the probe.',
        grants  => 'Ask the probe extension what it was handed.',
        unlocks => { ui => ['the probe panel'] },
    };
}

sub fixture {
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/auth", "$base/extensions/probe/lib/${M}", "$base/extensions/probe2/lib/${M}2" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
    write_extension( "$base/extensions/probe.pl", {
            id => 'probe', name => 'Probe', contract => 1,
            config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { capabilities => ['probe_things'],
                hooks => { capability_info => { probe_things => cap_info() }, api_actions => [ rows() ] } },
    } );
    write_extension( "$base/extensions/probe2.pl", {
            id => 'probe2', name => 'Probe Two', contract => 1,
            config_file => 'lazysite/probe2.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { capabilities => [],
                hooks => { api_actions => [ pub( name => 'probe2-lookup', mcp => 'probe2_lookup',
                            handler => "${M}2::Actions::lookup", title => 'Look a thing up in two',
                            params => [ { name => 'q', in => 'query', required => 1 } ],
                            description  => 'Look a thing up in the second extension.',
                            input_schema => schema( q => { type => 'string' } ) ) ] } },
    } );
    spit( "$base/extensions/probe/lib/${M}/Actions.pm", <<"PM" );
package ${M}::Actions;
use strict; use warnings;
sub _ran { my (\$c) = \@_; open my \$fh, '>>', "\$c->{docroot}/handler-ran" or return; print {\$fh} "\$c->{action}\\n"; close \$fh; return }
sub echo   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, word => \$p->{word}, user => \$c->{user} } }
sub who    { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, user => \$c->{user}, channel => \$c->{channel} } }
sub lookup { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, q => \$p->{q}, user => \$c->{user} } }
sub book   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, who => \$p->{who}, user => \$c->{user}, ip => \$c->{ip} } }
sub wide   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, user => \$c->{user} } }
sub boom   { my (\$p, \$c) = \@_; _ran(\$c); die "boom with \$p->{q}\\n" }
sub ctx {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    no warnings 'once';
    return { ok => 1, user => \$c->{user}, caps => [ sort keys %{ \$c->{caps} } ], groups => \$c->{groups},
        reach => \$c->{reach}, public => \$c->{public}, ip => \$c->{ip}, channel => \$c->{channel},
        acl_groups => [ \@Lazysite::Auth::Acl::user_groups ], has_public_key => ( exists \$c->{public} ? 1 : 0 ) };
}
sub acl {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    no warnings;
    require Lazysite::Auth::Acl;
    return { ok => 1, user => \$c->{user}, token_auth => \$Lazysite::Auth::Acl::token_auth,
        acl_user => \$Lazysite::Auth::Acl::auth_user, acl_docroot => \$Lazysite::Auth::Acl::DOCROOT,
        files_docroot => \$Lazysite::Manager::Files::DOCROOT, data_docroot => \$Lazysite::Manager::Data::DOCROOT,
        files_user => \$Lazysite::Manager::Files::auth_user, data_user => \$Lazysite::Manager::Data::auth_user,
        common_docroot => \$Lazysite::Manager::Common::DOCROOT, action => \$Lazysite::Manager::Common::action,
        acl_groups => [ \@Lazysite::Auth::Acl::user_groups ],
        is_operator => ( Lazysite::Auth::Acl::_is_operator() ? 1 : 0 ),
        may_read_any_rule => ( Lazysite::Auth::Acl::may_read_any_rule() ? 1 : 0 ) };
}
sub refuse {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    my \$m = \$p->{mode};
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 1 }          if \$m eq 'yes';
    return { ok => 0, kind => 'custom', error => 'refused' }                          if \$m eq 'no';
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 0 }          if \$m eq 'zero';
    return { ok => 0, kind => 'busy',   error => 'refused', retryable => 0 }          if \$m eq 'zero_busy';
    return { ok => 0, kind => 'busy',   error => 'refused' }                          if \$m eq 'none_busy';
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 'soon' }     if \$m eq 'junk';
    return { ok => 1 };
}
1;
PM
    spit( "$base/extensions/probe2/lib/${M}2/Actions.pm", <<"PM" );
package ${M}2::Actions;
use strict; use warnings;
sub lookup { my (\$p, \$c) = \@_; open my \$fh, '>>', "\$c->{docroot}/handler-ran" or die; print {\$fh} "probe2\\n"; close \$fh; return { ok => 1, q => \$p->{q} } }
1;
PM
    spit( "$d/users-stub.pl", <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json decode_json);
my $in = do { local $/; <STDIN> };
my $r  = eval { decode_json($in) } || {};
my $u  = $r->{username} // '';
if ( open my $log, '>>', "$ENV{DOCUMENT_ROOT}/stub-asked" ) { print {$log} "$u\n"; close $log }
print( encode_json( { ok => 0, error => 'unknown' } ) ), exit 0 if $u =~ /unknown/;
my %caps = ( ui => 0 );
$caps{mcp}          = 1 unless $u eq 'nomcp';
$caps{probe_things} = 1 if $u eq 'op';
print encode_json( { ok => 1, settings => \%caps } );
STUB
    chmod 0755, "$d/users-stub.pl";
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    unmirror();
    return ( $base, $d );
}

# Set keys in lazysite.conf (replacing any line for the key), after the
# extensions list the enable wrote.
sub set_conf {
    my ( $d, %kv ) = @_;
    my $conf = slurp("$d/lazysite/lazysite.conf");
    for my $k ( keys %kv ) { $conf =~ s/^\Q$k\E\s*:[^\n]*\n//mg }
    $conf .= "$_: $kv{$_}\n" for grep { defined $kv{$_} } sort keys %kv;
    spit( "$d/lazysite/lazysite.conf", $conf );
    return;
}

my $rpc = 0;

# One request to the real MCP server. %o: addr, env.
sub mcp_raw {
    my ( $d, $auth, $method, $params, %o ) = @_;
    my $body = $o{body} // encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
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

sub call_tool {
    my ( $d, $auth, $name, $args, %o ) = @_;
    return mcp_raw( $d, $auth, 'tools/call', { name => $name, arguments => $args // {} }, %o );
}

sub result_of {
    my ($resp) = @_;
    my $t      = $resp->{result}{content}[0]{text} // '';
    return eval { decode_json($t) } // { _text => $t, _error => $resp->{error} };
}

sub names_of { my ($r) = @_; return [ sort map { $_->{name} } @{ $r->{result}{tools} || [] } ] }

sub ran { my ($d) = @_; return slurp("$d/handler-ran") }
sub reset_state {
    my ($d) = @_;
    unlink "$d/handler-ran", "$d/stub-asked", "$d/lazysite/logs/public-calls.tsv", "$d/lazysite/logs/audit.log",
        "$d/lazysite/logs/public-calls-logged.tsv", "$d/lazysite/auth/groups-settings.json", "$d/syslog-dump";
    return;
}

# What the counter and the audit log hold of public calls.
sub counter_text { return slurp("$_[0]/lazysite/logs/public-calls.tsv") }
sub audit_public { return grep { /\| public-call \|/ } split /\n/, slurp("$_[0]/lazysite/logs/audit.log") }

# The 401 / refusal answer with the request id taken out, for comparing whole.
sub whole {
    my ($raw) = @_;
    my ( $head, $jb ) = $raw =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    my $b = eval { decode_json($jb) } || {};
    $b->{id} = 0;
    return { head => $head, body => $b };
}


my ( $base, $d ) = fixture();
$Lazysite::Auth::OAuth::LAZYSITE_DIR = "$d/lazysite";
ok( action_extension_enable('extensions/probe.pl')->{ok},  'probe is enabled' );
ok( action_extension_enable('extensions/probe2.pl')->{ok}, 'probe2 is enabled' );
set_conf( $d, mcp_public => 'true' );

my @INTRO = qw(describe_capabilities whoami);
my @PUBLIC_ALL = qw(probe2_lookup probe_acl probe_book probe_boom probe_ctx probe_lookup probe_note probe_refuse probe_wide);
my @PUBLIC_READ = qw(probe2_lookup probe_acl probe_boom probe_ctx probe_lookup probe_refuse);
my @ACCOUNT = qw(probe_echo probe_who);

# A token of $partner holding $scope (undef: ask for none, as the code before step 5 did).
sub tok {
    my ( $scope, $partner ) = @_;
    my ($access) = Lazysite::Auth::OAuth::issue_token( $partner // 'op', $scope );
    return $access;
}

# Change a token record in the store by hand: what a tampered or an old store holds.
# $how: 'delete' the key, 'set' a value, 'null' (JSON null).
sub raw_scope {
    my ( $access, $how, $val ) = @_;
    my $m   = Lazysite::Auth::OAuth::load_store();
    my $rec = $m->{tokens}{ sha256_hex($access) } or die 'no such token record';
    if    ( $how eq 'delete' ) { delete $rec->{scope} }
    elsif ( $how eq 'null' )   { $rec->{scope} = undef }
    else                       { $rec->{scope} = $val }
    Lazysite::Auth::OAuth::save_store($m) or die 'save';
    return;
}

sub B { return "Bearer $_[0]" }

subtest 'a token with no scope, and one for mcp, are the account\'s own' => sub {
    my $none = tok('mcp');
    raw_scope( $none, 'delete' );
    my $mcp = tok('mcp');
    my ($static) = mcp_raw( $d, 'Bearer op:lzs_x', 'tools/list' );
    my %have = map { $_ => 1 } @{ names_of($static) };
    ok( !( grep { !$have{$_} } @INTRO, @ACCOUNT, @PUBLIC_ALL ), 'a static bearer lists the introspection pair, the account tools and the public tools' )
        or diag explain names_of($static);
    for my $pair ( [ 'no scope' => $none ], [ 'mcp' => $mcp ] ) {
        my ( $label, $t ) = @$pair;
        my ($l) = mcp_raw( $d, B($t), 'tools/list' );
        is_deeply( $l->{result}, $static->{result}, "a token with $label lists exactly what a static bearer lists" );
        reset_state($d);
        my ($j) = call_tool( $d, B($t), 'probe_echo', { word => 'hi' } );
        my $r = result_of($j);
        ok( $r->{ok} && $r->{user} eq 'op', "a token with $label calls an account tool as the account" ) or diag explain $j;
        ($j) = call_tool( $d, B($t), 'probe_lookup', { q => 'x' } );
        $r = result_of($j);
        ok( $r->{ok} && $r->{user} eq 'op' && !exists $r->{public}, "and a public tool as the account, on the path it has always had" ) or diag explain $j;
    }
};

subtest 'what a public token lists' => sub {
    my ( $w, $r ) = ( tok('public:write'), tok('public:read') );
    my ($lw) = mcp_raw( $d, B($w), 'tools/list' );
    is_deeply( names_of($lw), [ sort @INTRO, @PUBLIC_ALL ], 'public:write lists the introspection pair and every public tool' ) or diag explain names_of($lw);
    my ($lr) = mcp_raw( $d, B($r), 'tools/list' );
    is_deeply( names_of($lr), [ sort @INTRO, @PUBLIC_READ ], 'public:read lists the introspection pair and the public reads' ) or diag explain names_of($lr);
    my %t = map { $_->{name} => $_ } @{ $lr->{result}{tools} };
    is( $t{probe_lookup}{description}, 'Look a thing up by a word.', 'a public tool carries its real description' );
    unlike( $t{whoami}{description}, qr/no credential was recognised/, 'the introspection note does not say no credential was recognised' );
    like( $t{whoami}{description}, qr/public:read/, 'it names the scope the connection holds' );

    ok( action_extension_disable('extensions/probe2.pl')->{ok}, 'probe2 is switched off' );
    ($lw) = mcp_raw( $d, B($w), 'tools/list' );
    ok( !grep( { $_ eq 'probe2_lookup' } @{ names_of($lw) } ), 'a public tool of an extension that is off is not listed' );
    ok( action_extension_enable('extensions/probe2.pl')->{ok}, 'probe2 is switched on again' );
};

subtest 'public:write calls the public tools and nothing else' => sub {
    my $w = tok('public:write');
    reset_state($d);
    my ($j) = call_tool( $d, B($w), 'probe_book', { who => 'ann' } );
    my $r = result_of($j);
    ok( $r->{ok} && $r->{who} eq 'ann', 'a public write runs' ) or diag explain $j;
    is( $r->{user}, '', 'as nobody' );
    ($j) = call_tool( $d, B($w), 'probe_lookup', { q => 'cats' } );
    ok( result_of($j)->{ok}, 'and a public read' ) or diag explain $j;
    my $before = ran($d);
    for my $name ( @ACCOUNT, 'probe_no_such_tool', 'write_file', 'list_files' ) {
        ($j) = call_tool( $d, B($w), $name, { word => 'x', path => '/' } );
        is( $j->{error}{data}{kind}, 'scope', "$name: refused by scope" ) or diag explain $j;
    }
    is( ran($d), $before, 'no handler ran for a refusal' );
};

subtest 'public:read calls the public reads and no tool that changes or is sensitive' => sub {
    my $t = tok('public:read');
    reset_state($d);
    my ($j) = call_tool( $d, B($t), 'probe_lookup', { q => 'cats' } );
    ok( result_of($j)->{ok}, 'a public read runs' ) or diag explain $j;
    is( ran($d), "probe-lookup\n", 'once' );
    for my $name (qw(probe_book probe_note probe_wide)) {
        ($j) = call_tool( $d, B($t), $name, { who => 'a', q => 'x' } );
        is( $j->{error}{data}{kind}, 'scope', "$name (changes something): refused by scope" ) or diag explain $j;
    }
    is( ran($d), "probe-lookup\n", 'and no handler ran for them' );
    is( slurp("$d/lazysite/logs/public-calls.tsv") =~ tr/\n//, 1, 'only the call that ran was counted' );
};

subtest 'a tool that exists and is not public is refused as a name that does not exist is, whole' => sub {
    for my $scope (qw(public:read public:write)) {
        my $t = tok($scope);
        reset_state($d);
        my ( undef, $raw_none, $s0 ) = call_tool( $d, B($t), 'probe_no_such_tool', {} );
        my ( undef, $raw_acct ) = call_tool( $d, B($t), 'probe_echo', { word => 'x' } );
        my ( undef, $raw_who )  = call_tool( $d, B($t), 'probe_who',  {} );
        my ( undef, $raw_core ) = call_tool( $d, B($t), 'write_file', { path => '/x', content => 'y' } );
        is( $s0, 200, "$scope: a refusal is a JSON-RPC error answer" );
        is_deeply( whole($raw_acct), whole($raw_none), "$scope: an account tool and a missing name: the same answer, whole" );
        is_deeply( whole($raw_who),  whole($raw_none), "$scope: an ALWAYS tool and a missing name: the same" );
        is_deeply( whole($raw_core), whole($raw_none), "$scope: a core tool and a missing name: the same" );
        my $b = whole($raw_none)->{body};
        is( $b->{error}{code},                -32002,  'the refusal has the code of a capability refusal' );
        is( $b->{error}{data}{kind},          'scope', 'its kind is scope' );
        is( $b->{error}{data}{scope},         $scope,  'it names the scope the token holds' );
        is( $b->{error}{data}{retryable},     JSON::PP::false, 'and says it is not retryable' );
        like( $b->{error}{message}, qr/\A[^\n]*\Q$scope\E[^\n]*\z/, 'a fixed sentence naming the scope' );
        unlike( $raw_none, qr/probe_no_such_tool/, 'which does not echo the name asked' );
        is( ran($d), '', 'no handler ran' );
    }
    my $r = tok('public:read');
    my ( undef, $raw_none ) = call_tool( $d, B($r), 'probe_no_such_tool', {} );
    my ( undef, $raw_book ) = call_tool( $d, B($r), 'probe_book', { who => 'a' } );
    is_deeply( whole($raw_book), whole($raw_none), 'public:read: a public write and a missing name: the same answer too' );
};

subtest 'a public token runs a tool with the public caller\'s context' => sub {
    my $t = tok('public:write');
    reset_state($d);
    my ( $j, undef, $st ) = call_tool( $d, B($t), 'probe_ctx', {}, addr => '192.0.2.88' );
    is( $st, 200, 'answered' );
    my $r = result_of($j);
    ok( $r->{ok}, 'the handler ran' ) or diag explain $j;
    is( $r->{user}, '', 'no user' );
    is_deeply( $r->{caps},       [], 'no capabilities' );
    is_deeply( $r->{groups},     [], 'no groups' );
    is_deeply( $r->{reach},      {}, 'no reach' );
    is_deeply( $r->{acl_groups}, [], 'no account group in the ACL module' );
    ok( $r->{public}, 'public is true' );
    is( $r->{ip}, '192.0.2.88', 'the address is the request address' );
    ( $j ) = call_tool( $d, B($t), 'probe_acl', {} );
    $r = result_of($j);
    is( $r->{is_operator}, 0, '_is_operator() is 0' );
    is( $r->{user},        '', 'and the ACL module has no user' );
    is( $r->{acl_user},    '', 'the ACL module believes no one' );
    is( counter_text($d) =~ tr/\n//, 2, 'both calls were counted' );
    like( counter_text($d), qr/\AC\t\d+\tread\t192\.0\.2\.88\n/, 'a read, by the request address' );
    my @a = audit_public($d);
    is( scalar @a, 2, 'two public-call audit lines' );
    unlike( join( "\n", @a ), qr/\| op \|/, 'which do not name the account' );
    like( $a[0], qr/\| public-call \| probe_ctx \| 192\.0\.2\.88 \| ok \| mcp/, 'the line a public call writes' );
};

subtest 'a public token is held by the hourly limits, counted with the anonymous caller' => sub {
    set_conf( $d, mcp_public_write_per_address_hour => 2 );
    my $t = tok('public:write');
    reset_state($d);
    for my $n ( 1, 2 ) {
        my ($j) = call_tool( $d, B($t), 'probe_book', { who => "a$n" } );
        ok( result_of($j)->{ok}, "write $n runs" ) or diag explain $j;
    }
    my ($j) = call_tool( $d, B($t), 'probe_book', { who => 'a3' } );
    is( $j->{error}{code},         -32005, 'the third is refused by the limit' ) or diag explain $j;
    is( $j->{error}{data}{kind}, 'rate',   'as a rate refusal' );
    ($j) = call_tool( $d, undef, 'probe_book', { who => 'anon' } );
    is( $j->{error}{code}, -32005, 'and an anonymous call from the same address shares the count' ) or diag explain $j;
    ($j) = call_tool( $d, B($t), 'probe_book', { who => 'b' }, addr => '192.0.2.99' );
    ok( result_of($j)->{ok}, 'another address is its own count' ) or diag explain $j;
    my @a = audit_public($d);
    is( scalar( grep {/\| fail \| mcp \| rate limit/} @a ), 1, 'one refusal line an hour' );
    is( ran($d), "probe-book\nprobe-book\nprobe-book\n", 'the refused calls ran nothing' );
    set_conf( $d, mcp_public_write_per_address_hour => undef );
};

subtest 'with mcp_public off a public token calls nothing public, and is told so as any scope refusal' => sub {
    my ( $r, $w ) = ( tok('public:read'), tok('public:write') );
    set_conf( $d, mcp_public => undef );
    reset_state($d);
    my ( undef, $raw_none ) = call_tool( $d, B($r), 'probe_no_such_tool', {} );
    for my $pair ( [ 'public:read' => $r ], [ 'public:write' => $w ] ) {
        my ( $scope, $t ) = @$pair;
        my ( undef, $raw ) = call_tool( $d, B($t), 'probe_lookup', { q => 'x' } );
        my $b = whole($raw)->{body};
        is( $b->{error}{data}{kind}, 'scope', "$scope: a public tool is refused by scope with the switch off" ) or diag $raw;
        is( $b->{error}{data}{scope}, $scope, 'naming its scope' );
        my ( undef, $none ) = call_tool( $d, B($t), 'probe_no_such_tool', {} );
        is_deeply( whole($raw), whole($none), 'and it is the answer of a missing name' );
        my ($l) = mcp_raw( $d, B($t), 'tools/list' );
        is_deeply( names_of($l), [@INTRO], 'the listing is the introspection pair' );
    }
    is( ran($d), '', 'no handler ran' );
    is( counter_text($d), '', 'and nothing was counted' );
    set_conf( $d, mcp_public => 'true' );
};

subtest 'the introspection tools tell a public token nothing of the account' => sub {
    for my $scope (qw(public:read public:write)) {
        my $t = tok($scope);
        for my $name (@INTRO) {
            reset_state($d);
            my ($j) = call_tool( $d, B($t), $name, {} );
            my $r = result_of($j);
            ok( $r->{ok}, "$scope $name: answered" ) or diag explain $j;
            is( $r->{scope}, $scope, 'it says the scope' );
            ok( $r->{public}, 'and that the caller is a public-scope token' );
            my $text = encode_json($r);
            for my $k (qw(user account auth capabilities groups reach roles grant services engine_version dav_scopes)) {
                ok( !exists $r->{$k}, "no '$k'" );
            }
            unlike( $text, qr/"op"|\bop\b/, 'and the account name is nowhere' );
            unlike( $text, qr/probe_echo|probe_who|write_file/, 'nor a tool of the account' );
            my $want = $scope eq 'public:read' ? [ sort @INTRO, @PUBLIC_READ ] : [ sort @INTRO, @PUBLIC_ALL ];
            is_deeply( [ sort @{ $r->{tools} } ], $want, 'and are what the token may call' );
            is( ran($d), '', 'no handler ran' );
        }
    }
};

subtest 'a scope that is present and is not one of the three is no access' => sub {
    for my $pair ( [ bogus => 'set', 'bogus' ], [ upper => 'set', 'MCP' ], [ list => 'set', 'mcp public:read' ],
        [ empty => 'set', '' ], [ null => 'null' ], [ space => 'set', ' mcp' ], [ nl => 'set', "mcp\nexpired" ] ) {
        my ( $label, $how, $val ) = @$pair;
        my $t = tok('mcp');
        raw_scope( $t, $how, $val );
        reset_state($d);
        my ( $j, undef, $st ) = call_tool( $d, B($t), 'probe_echo', { word => 'x' } );
        is( $st, 401, "scope $label: 401, as a token that is not recognised" ) or diag explain $j;
        ( $j, undef, $st ) = call_tool( $d, B($t), 'whoami', {} );
        is( $st, 401, "scope $label: whoami is 401 too" );
        ( $j, undef, $st ) = call_tool( $d, B($t), 'probe_lookup', { q => 'x' } );
        is( $st, 401, "scope $label: and a public tool is 401, never run as public, never as mcp" );
        my ($l) = mcp_raw( $d, B($t), 'tools/list' );
        is_deeply( names_of($l), [@INTRO], "scope $label: the listing is the introspection pair" );
        is( ran($d), '', 'no handler ran' );
    }
};

subtest 'a public token of an account that is gone is the 401 of today' => sub {
    my $t = tok( 'public:read', 'unknown' );
    my ( undef, $raw, $st ) = call_tool( $d, B($t), 'probe_lookup', { q => 'x' } );
    is( $st, 401, '401' );
    my ( undef, $raw_bad ) = call_tool( $d, 'Bearer lzat_notatoken', 'probe_lookup', { q => 'x' } );
    is( whole($raw)->{body}{error}{data}{reason}, whole($raw_bad)->{body}{error}{data}{reason}, 'with the reason an unrecognised token gets' )
        or diag $raw;
};

done_testing();
