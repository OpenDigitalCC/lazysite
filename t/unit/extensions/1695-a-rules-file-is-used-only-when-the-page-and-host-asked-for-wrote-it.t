#!/usr/bin/perl
# SM1662 step 6, third pass: THE FIELD LISTING USES A FORM'S RULES FILE ONLY WHEN IT IS CERTAIN THAT
# THE PAGE ASKED FOR, ON THE HOST ASKED FOR, WROTE IT.
#
# The rules file (lazysite/forms/<form>.rules) is keyed by the form's name, so pages and hosts that
# carry one form name share it and the last to render owns it. The listing answers an anonymous caller
# for a public page; it must never return a field, choice, pattern or limit that a gated page (or
# another host's page) wrote. Everything here is the REAL engine: a gated page is rendered by a
# signed-in visitor (the site trusts a proxy's identity header from loopback), so the engine itself
# writes the file; the public page is then asked for from its cache.
#
# What the engine does for each address shape (read from its code and held by the cases below):
#   /x      -> x.md only                (sanitise_uri; the file is never looked for as x/index.md)
#   /x/     -> x/index.md               (a trailing slash is a directory index)
#   /       -> index.md
#   /index  -> index.md                 (and /index/ -> index/index.md)
#   a host with `content_root` (its own alias line, or the base one) serves and records its pages
#   relative to that root, and writes it in the rules file's `page_root`; no content root is no
#   `page_root`.
#
# Held, one subtest each:
#   a. /x with x.md public and x/index.md gated, one form name;
#   b. /index with index.md public and index/index.md gated;
#   c. another host with its own content root: the primary's gated dom.md and the alias host's own
#      public dom.md, one form name, each written by its own host;
#   d. positive: a page's own file is used (limits listed) on the primary and under a content root,
#      and a file whose page_root is another tree's is not;
#   e. a base content_root (no alias) and the file of the docroot's tree.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child run_processor);
use Lazysite::Manager::Extensions  qw(action_extension_enable);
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

my $d    = site_tempdir( extensions => 1 );
my $base = dirname($d);
make_path( "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/logs", "$d/sites/a" );
symlink "$root/lib", "$base/lib" or die "link lib: $!";

my $CONF = <<'CONF';
site_name: The Test Cooperative
site_url: https://site.example
control_api_enabled: true
mcp_enabled: true
mcp_public: true
mcp_public_read_per_address_hour: 100000
mcp_public_read_per_hour: 100000
mcp_public_write_per_address_hour: 100000
mcp_public_write_per_hour: 100000
auth_proxy_trusted: true
auth_proxy_trusted_from: 127.0.0.1
alias_hosts: alias.example
alias.alias.example.content_root: sites/a
alias.alias.example.site_url: https://alias.example
CONF
spit( "$d/lazysite/lazysite.conf", $CONF );
spit( "$d/users-stub.pl",          <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json);
print encode_json( { ok => 1, settings => { ui => 0, mcp => 1 } } );
STUB
chmod 0755, "$d/users-stub.pl";
spit( "$d/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/$_.conf", "rate_limit: off\ntargets:\n  - handler: store\n" ) for qw(fa fb fc fd fe fv fw fp fq fr);
spit( "$d/404.md", "---\ntitle: Not Found\n---\nNot found.\n" );

sub page {
    my ( $path, %o ) = @_;
    my $auth = $o{gated} ? "auth: required\n" : '';
    spit( $path, "---\ntitle: $o{form}\nform: $o{form}\n$auth---\n\n:::form\n$o{fields}\nsubmit | Send\n:::\n" );
    return;
}

# a. /x public, /x/ (x/index.md) gated.
page( "$d/x.md", form => 'fa', fields => 'pubfield | Public field | required max:11' );
page( "$d/x/index.md", form => 'fa', gated => 1, fields => "gatedsecret | Gated secret | required select:Hidden-A1, Hidden-A2\ngatedpat | Gated pattern | pattern:GATEDPATTERN[0-9]" );

# b. /index public, /index/ (index/index.md) gated.
page( "$d/index.md", form => 'fb', fields => 'homefield | Home field | max:12' );
page( "$d/index/index.md", form => 'fb', gated => 1, fields => "gatedsecretb | Gated secret b | select:Hidden-B1, Hidden-B2" );

# c. the primary's dom.md is gated; the alias host's own dom.md (under sites/a) is public.
page( "$d/dom.md", form => 'fc', gated => 1, fields => "primarysecret | Primary secret | select:Hidden-C1, Hidden-C2" );
page( "$d/sites/a/dom.md", form => 'fc', fields => 'aliasfield | Alias field | required max:7' );

# d. a form that only the alias tree and the primary tree each carry once, under different names
page( "$d/own.md", form => 'fd', fields => 'ownfield | Own field | required max:9' );
page( "$d/sites/a/own.md", form => 'fe', fields => 'aownfield | Alias own field | required max:5' );


# f. one page, two blocks of one form name, the second only for a signed-in viewer (the engine writes
# the rules file for every block before the template removes the second from an anonymous page).
spit( "$d/v.md", "---\ntitle: V\nform: fv\n---\n\n:::form\npubfield | Public field | required max:6\nsubmit | Send\n:::\n\n[% IF authenticated %]\n:::form\nsecretfield | Secret field | select:Hidden-V1, Hidden-V2\nsecretpat | Secret pattern | pattern:SECRETPAT[0-9]\nsubmit | Send\n:::\n[% END %]\n" );

# the reverse order: the block for a signed-in viewer first, the public one last.
spit( "$d/w.md", "---\ntitle: W\nform: fw\n---\n\n[% IF authenticated %]\n:::form\nsecretw | Secret w | select:Hidden-W1, Hidden-W2\nsubmit | Send\n:::\n[% END %]\n\n:::form\npubw | Public w | required max:8\nsubmit | Send\n:::\n" );

# an ordinary page whose rules file the test then changes by hand.
spit( "$d/p3.md", "---\ntitle: P3\nform: fp\n---\n\n:::form\na | Field a | required max:5\nb | Field b | select:Red, Green\nsubmit | Send\n:::\n" );

# g. two pages that the name lists tell apart: an underscore name that differs, a repeated name.
spit( "$d/p4.md", "---\ntitle: P4\nform: fq\n---\n\n:::form\na | Field a | required max:5\n_x | Under x | max:9\nsubmit | Send\n:::\n" );
spit( "$d/p5.md", "---\ntitle: P5\nform: fr\n---\n\n:::form\na | Field a | required max:5\na | Field a again | max:7\nsubmit | Send\n:::\n" );

$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
ok( toggle( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'the form handler is on' );
my $en = toggle( \&action_extension_enable, 'extensions/publictools.pl' );
ok( $en->{ok}, 'the public tools extension is on' ) or diag explain $en;
# publictools_child_seconds is the engine's own limit on one page render (10 by default, 30 at most): a render
# that takes longer is answered "The site did not answer in time". A slow host (the build machine's CPU is
# halved at night) needs the most it allows; no test here is about that limit.
spit( "$d/lazysite/publictools.conf", "publictools_forms: fa fb fc fd fe fv fw fp fq fr\npublictools_child_seconds: 30\n" );

my $rpc = 0;

sub mcp_raw {
    my ( $auth, $method, $params, %o ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{REMOTE_ADDR}         = $o{addr} // '192.0.2.77';
    $ENV{HTTP_HOST}           = $o{host} // 'site.example';
    $ENV{LAZYSITE_USERS_TOOL} = "$d/users-stub.pl";
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb) = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
}
sub fields_of { my ( $page, %o ) = @_; return mcp_raw( undef, 'tools/call', { name => 'publictools_form_fields', arguments => { page => $page } }, %o ) }
sub res { my ($r) = @_; return $r->{result}{structuredContent} // {} }
sub whole { my ($r) = @_; return JSON::PP->new->canonical->encode( res($r) ) . ( $r->{result}{content}[0]{text} // '' ) }
sub names { my ($r) = @_; return [ map { $_->{name} } @{ res($r)->{fields} || [] } ] }

# A signed-in visitor asks the engine for a gated page, as a browser behind the trusted proxy would:
# the engine renders it and writes the form's rules file itself.
sub signed_in_render {
    my ( $uri, %o ) = @_;
    my $out = run_processor( $d, $uri, HTTP_HOST => ( $o{host} // 'site.example' ), HTTP_X_REMOTE_USER => 'alice', REMOTE_ADDR => '127.0.0.1' );
    return $out;
}
sub rules_of { my ($form) = @_; return eval { decode_json( slurp("$d/lazysite/forms/$form.rules") ) } || {} }

# ---- a. /x is x.md and nothing else -----------------------------------------------------------------

subtest 'a: /x lists x.md\'s own fields; a gated x/index.md of the same form name is never used' => sub {
    my $first = fields_of('/x');
    is( res($first)->{rules_declared}, JSON::PP::true(), 'the public page, rendered by the tool\'s own request, is listed from its own rules' ) or diag explain $first;
    is_deeply( names($first), ['pubfield'], 'with its own field' );
    is( res($first)->{fields}[0]{max_length}, 11, 'and its own limit' );

    my $out = signed_in_render('/x/');
    like( $out, qr/Gated secret/, 'a signed-in visitor is shown the gated page' );
    is( rules_of('fa')->{page}, 'x/index.md', 'and the engine wrote the form\'s rules file for the gated page' ) or diag explain rules_of('fa');

    my $again = fields_of('/x');
    ok( res($again)->{ok}, 'the public page is answered again (from the engine\'s cache)' ) or diag explain $again;
    is_deeply( names($again), ['pubfield'], 'with its own field only' );
    is( res($again)->{rules_declared}, JSON::PP::false(), 'listed from the page alone: the rules file is not its own' );
    unlike( whole($again), qr/gatedsecret|gatedpat|Hidden-A|GATEDPATTERN|Gated/, 'nothing of the gated page in the whole answer' );
};

# ---- b. /index is index.md --------------------------------------------------------------------------

subtest 'b: /index lists index.md\'s own fields; a gated index/index.md of the same form name is never used' => sub {
    my $first = fields_of('/index');
    is_deeply( names($first), ['homefield'], '/index is the home page, listed from its own rules' ) or diag explain $first;
    my $out = signed_in_render('/index/');
    like( $out, qr/Gated secret b/, 'the gated page is shown to a signed-in visitor' );
    is( rules_of('fb')->{page}, 'index/index.md', 'and the engine wrote the rules file for it' ) or diag explain rules_of('fb');
    my $again = fields_of('/index');
    is_deeply( names($again), ['homefield'], 'the public page lists its own field' ) or diag explain $again;
    is( res($again)->{rules_declared}, JSON::PP::false(), 'from the page alone' );
    unlike( whole($again), qr/gatedsecretb|Hidden-B|Gated/, 'nothing of the gated page in the whole answer' );
    my $root_again = fields_of('/');
    is_deeply( names($root_again), ['homefield'], '/ lists the same home page' ) or diag explain $root_again;
    unlike( whole($root_again), qr/gatedsecretb|Hidden-B/, 'and nothing of the gated page' );
};

# ---- c. another host of the same instance -------------------------------------------------------------

subtest 'c: a host with its own content root is never listed from the primary host\'s rules file, nor the primary from its' => sub {
    my $alias = fields_of( '/dom', host => 'alias.example' );
    is_deeply( names($alias), ['aliasfield'], 'the alias host lists its own page' ) or diag explain $alias;
    is( res($alias)->{rules_declared}, JSON::PP::true(), 'from its own rules (own page, own content root)' );
    is( res($alias)->{fields}[0]{max_length}, 7, 'with its own limit' );
    is( rules_of('fc')->{page_root}, 'sites/a', 'the engine wrote page_root for the alias tree' ) or diag explain rules_of('fc');

    my $out = signed_in_render('/dom');
    like( $out, qr/Primary secret/, 'a signed-in visitor of the primary host is shown its gated page' );
    my $rules = rules_of('fc');
    is( $rules->{page}, 'dom.md', 'the primary host\'s render wrote the file for dom.md' );
    ok( !defined $rules->{page_root} || !length $rules->{page_root}, 'with no page_root' ) or diag explain $rules;

    my $again = fields_of( '/dom', host => 'alias.example' );
    ok( res($again)->{ok}, 'the alias host\'s public page is answered again (from its cache)' ) or diag explain $again;
    is_deeply( names($again), ['aliasfield'], 'with its own field only' );
    is( res($again)->{rules_declared}, JSON::PP::false(), 'from the page alone: the file is the primary host\'s' );
    unlike( whole($again), qr/primarysecret|Hidden-C|Primary/, 'nothing of the primary host\'s gated page' );

    # And the other way round: the primary host's file is the alias tree's.
    my $alias2 = fields_of( '/dom', host => 'alias.example' );
    ok( res($alias2)->{ok}, 'asked once more' );
    spit( "$d/lazysite/forms/fc.rules", encode_json( { form => 'fc', version => 1, page => 'dom.md', page_root => 'sites/a', fields => [ { name => 'aliasfield', required => 1, max => 7, bound => 'length' } ] } ) );
    my $gated_primary = fields_of('/dom');
    is( res($gated_primary)->{kind}, 'not-found', 'the primary host\'s gated page is not found for the public' );
};

# ---- d. positive cases ----------------------------------------------------------------------------------

subtest 'd: a page\'s own file is used, on the primary host and under a content root' => sub {
    my $own = fields_of('/own');
    is( res($own)->{rules_declared}, JSON::PP::true(), 'the primary host\'s page is listed from its own rules' ) or diag explain $own;
    is( res($own)->{fields}[0]{max_length}, 9, 'with its limit' );
    my $aown = fields_of( '/own', host => 'alias.example' );
    is( res($aown)->{rules_declared}, JSON::PP::true(), 'a page under a content root is listed from its own rules' ) or diag explain $aown;
    is( res($aown)->{fields}[0]{max_length}, 5, 'with its limit' );
    is_deeply( names($aown), ['aownfield'], 'and its field' );
    is( rules_of('fe')->{page_root}, 'sites/a', 'the file records the content root' );

    # A file that names this page but another tree is not used, whichever host asks.
    spit( "$d/lazysite/forms/fd.rules", encode_json( { form => 'fd', version => 1, page => 'own.md', page_root => 'sites/a', fields => [ { name => 'wrongtree', required => 1 } ] } ) );
    my $wrong = fields_of('/own');
    unlike( whole($wrong), qr/wrongtree/, 'a file whose page_root is another tree\'s is not used for the primary host' );
    spit( "$d/lazysite/forms/fe.rules", encode_json( { form => 'fe', version => 1, page => 'own.md', fields => [ { name => 'wrongtree2', required => 1 } ] } ) );
    my $wrong2 = fields_of( '/own', host => 'alias.example' );
    unlike( whole($wrong2), qr/wrongtree2/, 'a file with no page_root is not used for a host with a content root' );
    # An undeclared host is the primary host: no content root.
    spit( "$d/lazysite/forms/fd.rules", encode_json( { form => 'fd', version => 1, page => 'own.md', page_root => 'sites/a', fields => [ { name => 'wrongtree3', required => 1 } ] } ) );
    my $undeclared = fields_of( '/own', host => 'other.example' );
    unlike( whole($undeclared), qr/wrongtree3/, 'a host that is not declared is the primary host and is not given an alias tree\'s file' );
};

# ---- e. a content root of the base conf --------------------------------------------------------------------------

subtest 'e: a content root in the base conf is every host\'s root, and the docroot tree\'s file is not used for it' => sub {
    my $saved = slurp("$d/lazysite/lazysite.conf");
    spit( "$d/lazysite/lazysite.conf", "content_root: sites/a\n" . $saved );
    my $own = fields_of( '/own', host => 'site.example' );
    is_deeply( names($own), ['aownfield'], 'the primary host now serves sites/a, and lists its page' ) or diag explain $own;
    spit( "$d/lazysite/forms/fe.rules", encode_json( { form => 'fe', version => 1, page => 'own.md', fields => [ { name => 'docroottree', required => 1 } ] } ) );
    my $wrong = fields_of( '/own', host => 'site.example' );
    unlike( whole($wrong), qr/docroottree/, 'a file with no page_root is the docroot tree\'s, not this host\'s' );
    spit( "$d/lazysite/lazysite.conf", $saved );
};

# ---- f. the page is the authority for what is listed ------------------------------------------------------

subtest 'f: a block the template hides from an anonymous viewer is not listed, whichever order, fresh, cached or after a signed-in render' => sub {
    my $hidden = qr/secretfield|secretpat|Hidden-V|SECRETPAT|Secret field|Secret pattern/;
    my $fresh  = fields_of('/v');
    ok( res($fresh)->{ok}, 'a page with a second block for signed-in viewers is answered' ) or diag explain $fresh;
    like( slurp("$d/lazysite/forms/fv.rules"), qr/secretfield/, 'the engine wrote the hidden block\'s rules (the last block wins)' );
    is_deeply( names($fresh), ['pubfield'], 'the first anonymous call lists the field the page shows' ) or diag explain $fresh;
    unlike( whole($fresh), $hidden, 'and nothing of the hidden block in the whole answer' );
    is( res($fresh)->{rules_declared}, JSON::PP::false(), 'listed from the page alone: the file does not describe the page\'s form' );
    my $again = fields_of('/v');
    is_deeply( names($again), ['pubfield'], 'asked again, the same' );
    unlike( whole($again), $hidden, 'with nothing of the hidden block' );
    unlink "$d/v.html"; # a page served from cache is not rendered for the signed-in visitor
    my $out = signed_in_render('/v');
    unlink "$d/v.html";
    like( $out, qr/Secret field/, 'a signed-in visitor is shown the second block' );
    my $after = fields_of('/v');
    is_deeply( names($after), ['pubfield'], 'after the signed-in render the anonymous listing is the same' ) or diag explain $after;
    unlike( whole($after), $hidden, 'and has nothing of the hidden block' );

    # The reverse order: the public block is the last, so the file describes the page.
    my $w = fields_of('/w');
    is_deeply( names($w), ['pubw'], 'the page whose hidden block comes first lists the public field' ) or diag explain $w;
    is( res($w)->{fields}[0]{max_length}, 8,         'with its limit' );
    is( res($w)->{rules_declared}, JSON::PP::true(), 'from the rules, which describe the page' );
    unlink "$d/w.html";
    signed_in_render('/w');
    unlink "$d/w.html";
    my $w2 = fields_of('/w');
    unlike( whole($w2), qr/secretw|Hidden-W|Secret w/, 'after a signed-in render, nothing of the hidden block' );
    is_deeply( names($w2), ['pubw'], 'and the public field' );
};

subtest 'f: a rules file that differs from the page in a name or a choice is not used' => sub {
    my $own = fields_of('/p3');
    is_deeply( names($own), [ 'a', 'b' ], 'the page\'s fields' );
    is( res($own)->{rules_declared}, JSON::PP::true(), 'with its own rules, which agree with the page' ) or diag explain $own;
    my %o = map { $_->{name} => $_ } @{ res($own)->{fields} };
    is( $o{a}{max_length}, 5, 'a limit' );
    is_deeply( $o{b}{choices}, [ 'Red', 'Green' ], 'and the page\'s choices' );
    my $good  = rules_of('fp');
    my @cases = (
        [ 'one extra field', [ @{ $good->{fields} }, { name => 'ghost', required => 1, pattern => 'GHOSTPAT[0-9]', max => 3, bound => 'length' } ], qr/ghost|GHOSTPAT/ ],
        [ 'one field fewer', [ $good->{fields}[0] ], qr/zzzz-never/ ],
        [ 'other choices', [ $good->{fields}[0], { %{ $good->{fields}[1] }, options => [ 'Red', 'Blue-Hidden' ] } ], qr/Blue-Hidden/ ],
        [ 'the same choices in another order', [ $good->{fields}[0], { %{ $good->{fields}[1] }, options => [ 'Green', 'Red' ] } ], qr/zzzz-never/ ],
        [ 'a chooser on one side only', [ $good->{fields}[0], { name => 'b', required => 1, max => 4, bound => 'length' } ], qr/zzzz-never/ ],
    );
    for my $c (@cases) {
        my ( $what, $fields, $leak ) = @$c;
        spit( "$d/lazysite/forms/fp.rules", encode_json( { %$good, fields => $fields } ) );
        my $r = fields_of('/p3');
        is_deeply( names($r), [ 'a', 'b' ], "$what: the fields are the page's" ) or diag explain $r;
        is( res($r)->{rules_declared}, JSON::PP::false(), "$what: the rules are not used" );
        unlike( whole($r), $leak, "$what: nothing of the file in the whole answer" );
        my %p = map { $_->{name} => $_ } @{ res($r)->{fields} };
        ok( !exists $p{a}{max_length} && !exists $p{a}{required}, "$what: and no limit" );
    }
    spit( "$d/lazysite/forms/fp.rules", encode_json($good) );
    my $back = fields_of('/p3');
    is( res($back)->{rules_declared}, JSON::PP::true(), 'the file that agrees is used again' );
};

subtest 'g: the file is compared name for name with the page, the underscore, hidden and file names and repeats included' => sub {
    my $own = fields_of('/p4');
    is( res($own)->{rules_declared}, JSON::PP::true(), 'a page with an underscore field and the file the engine wrote for it: the file is used' ) or diag explain $own;
    my $q = rules_of('fq');
    ok( ( grep { $_->{name} eq '_x' } @{ $q->{fields} } ), 'the engine\'s own file names the underscore field' );
    my @cases = (
        [ 'fp', '/p3', 'a repeated name in the file (the first entry would be used)', sub { my ($g) = @_; [ $g->{fields}[0], { %{ $g->{fields}[0] }, max => 99, bound => 'length' }, $g->{fields}[1] ] } ],
        [ 'fp', '/p3', 'an underscore name in the file that the page does not show', sub { my ($g) = @_; [ @{ $g->{fields} }, { name => '_z', required => 1, max => 3, bound => 'length' } ] } ],
        [ 'fq', '/p4', 'another underscore name in the file than the page shows', sub { my ($g) = @_; [ map { $_->{name} eq '_x' ? { %$_, name => '_y' } : $_ } @{ $g->{fields} } ] } ],
        [ 'fp', '/p3', 'a hidden name in the file that the page does not show', sub { my ($g) = @_; [ @{ $g->{fields} }, { name => 'ghosthid', type => 'hidden' } ] } ],
        [ 'fp', '/p3', 'a file field in the file that the page does not show', sub { my ($g) = @_; [ @{ $g->{fields} }, { name => 'ghostup', file => 1 } ] } ],
    );
    for my $c (@cases) {
        my ( $form, $uri, $what, $make ) = @$c;
        my $good = rules_of($form);
        spit( "$d/lazysite/forms/$form.rules", encode_json( { %$good, fields => $make->($good) } ) );
        my $r = fields_of($uri);
        is( res($r)->{rules_declared}, JSON::PP::false(), "$what: the file is not used" ) or diag explain $r;
        my %p = map { $_->{name} => $_ } @{ res($r)->{fields} };
        ok( !grep( { exists $_->{max_length} || exists $_->{required} } values %p ), "$what: and no limit is listed" );
        unlike( whole($r), qr/ghost|_z|"_y"|"max_length":99/, "$what: nothing of the file in the answer" );
        spit( "$d/lazysite/forms/$form.rules", encode_json($good) );
        is( res( fields_of($uri) )->{rules_declared}, JSON::PP::true(), "$what: and the file that agrees is used again" );
    }
    my $dup = fields_of('/p5');
    is( res($dup)->{rules_declared}, JSON::PP::false(), 'a page that repeats a name (the engine\'s file repeats it too): not used' ) or diag explain $dup;
    is_deeply( names($dup), ['a'], 'the name is listed once' );
    my %d = map { $_->{name} => $_ } @{ res($dup)->{fields} };
    ok( !exists $d{a}{max_length}, 'and with no limit' );
};

done_testing();
