#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE READS FIRST.
#
# The updater's small functions that read a site or its vhost - the list helper, where a site's
# engine tree is, which template revision a file carries, whether the rendered vhost is current,
# whether the front end passes X-Forwarded-For through, and what that says - run here as the
# shell function of lazysite-hestia-update-all.sh (sourced with LAZYSITE_UPDATE_FUNCTIONS_ONLY=1)
# and the Perl sub of the same name in lazysite-hestia-domain, against one fixture
# (t/lib/DeployParity.pm, `rollout => 1`), for each branch the function has: the same files,
# calls, lines, status and globals.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );

sub vhost_dir { my $s = shift; return $s->path('home/siteuser/conf/web/example.test') }

subtest 'in_list: a word in a list' => sub {
    for my $c (
        [ 'the first',                  [qw(a a b c)],    1 ],
        [ 'the last',                   [qw(c a b c)],    1 ],
        [ 'not in it',                  [qw(z a b c)],    0 ],
        [ 'an empty list',              ['a'],            0 ],
        [ 'an empty word and an empty element', [ '', '' ], 1 ],
        [ 'a word is not a prefix match', [ 'ab', 'a', 'b' ], 0 ],
        [ 'a word with a space',        [ 'a b', 'x', 'a b' ], 1 ],
    ) {
        my ( $what, $args, $want ) = @$c;
        my $r = $fx->parity( "in_list: $what", fn => 'in_list', args => $args );
        is( $r->{perl}{rc}, $want ? 0 : 1, "$what: " . ( $want ? 'found' : 'not found' ) );
    }
};

subtest 'lazysite_dir: where the engine tree is (the updater\'s copy of the deploy\'s rule)' => sub {
    my $doc = sub { $_[0]->doc };
    my $r   = $fx->parity( 'inside the docroot', says( 'lazysite_dir', $fx->doc ) );
    is( $r->{perl}{out}, $fx->doc . "/lazysite\n", 'the docroot\'s lazysite' );
    $r = $fx->parity( 'a trailing slash is dropped', says( 'lazysite_dir', $fx->doc . '/' ) );
    is( $r->{perl}{out}, $fx->doc . "/lazysite\n", 'one slash' );
    $r = $fx->parity( 'many trailing slashes are dropped', says( 'lazysite_dir', $fx->doc . '///' ) );
    is( $r->{perl}{out}, $fx->doc . "/lazysite\n", 'all of them' );
    $r = $fx->parity( 'moved out of the docroot (SM293)', says( 'lazysite_dir', $fx->doc ), setup => sub { spit( $_[0]->doc . '-lazysite/x', "x\n" ) } );
    is( $r->{perl}{out}, $fx->doc . "-lazysite\n", 'the sibling' );
    $r = $fx->parity( 'moved, with a trailing slash', says( 'lazysite_dir', $fx->doc . '/' ), setup => sub { spit( $_[0]->doc . '-lazysite/x', "x\n" ) } );
    is( $r->{perl}{out}, $fx->doc . "-lazysite\n", 'the sibling again' );
};

subtest 'engine_state: inside, outside, BOTH or none' => sub {
    my $doc = $fx->doc;
    my %case = (
        inside  => sub { },
        outside => sub { File::Path::remove_tree( $_[0]->lz ); spit( $_[0]->doc . '-lazysite/x', "x\n" ) },
        BOTH    => sub { spit( $_[0]->doc . '-lazysite/x', "x\n" ) },
        none    => sub { File::Path::remove_tree( $_[0]->lz ) },
    );
    for my $want (qw(inside outside BOTH none)) {
        my $r = $fx->parity( "engine_state: $want", says( 'engine_state', $doc ), setup => $case{$want} );
        is( $r->{perl}{out}, "$want\n", "$want" );
    }
    my $r = $fx->parity( 'a trailing slash on the docroot', says( 'engine_state', "$doc/" ) );
    is( $r->{perl}{out}, "inside\n", 'is dropped' );
};

subtest 'template_rev: the revision a file carries' => sub {
    my $f    = sub { $_[0]->path('rev.stpl') };
    my $with = sub { my $text = shift; return ( setup => sub { spit( $_[0]->path('rev.stpl'), $text ) } ) };
    my $p    = $fx->path('rev.stpl');
    my @c    = (
        [ 'a revision',                   "# lazysite-template-rev: 2026-12-01\nbody\n",        '2026-12-01' ],
        [ 'indented, with spaces',        "body\n   #   lazysite-template-rev:   2026-11-30   and more\n", '2026-11-30' ],
        [ 'the first of two',             "# lazysite-template-rev: A\n# lazysite-template-rev: B\n", 'A' ],
        [ 'none in the file',             "# some other comment\nbody\n",                         '' ],
        [ 'an empty revision',            "# lazysite-template-rev:\nbody\n",                     '' ],
        [ 'an empty one, then a real one', "# lazysite-template-rev:\n# lazysite-template-rev: B\n", '' ],
        [ 'not at the start of the line', "x # lazysite-template-rev: A\n",                       '' ],
        [ 'a last line with no newline',  "body\n# lazysite-template-rev: Z",                     'Z' ],
    );
    for my $c (@c) {
        my ( $what, $text, $want ) = @$c;
        my $r = $fx->parity( "template_rev: $what", captured( 'template_rev', $p ), $with->($text) );
        is( $r->{perl}{out}, "$want\n", "$what: '$want'" );
    }
    my $r = $fx->parity( 'no such file', captured( 'template_rev', $fx->path('nope') ) );
    is( $r->{perl}{out}, "\n", 'is empty' );
    is( $r->{perl}{rc},  0,    'and not a failure' );
};

# domain_uses_template and vhost_state: the templates Hestia records, and the rendered files.
sub web_conf {
    my $text = shift;
    return sub { spit( $_[0]->path('hestia/data/users/siteuser/web.conf'), $text ) };
}

subtest 'domain_uses_template: Hestia\'s registry has the domain on a template (web or proxy)' => sub {
    my $u = 'siteuser';
    for my $c (
        [ 'the web template',            "DOMAIN='example.test' IP='1' TPL='lazysite-fcgi' PROXY_TPL='x'\n", 'lazysite-fcgi', 0 ],
        [ 'the proxy template too',      "DOMAIN='example.test' IP='1' TPL='x' PROXY_TPL='lazysite-proxy'\n", 'lazysite-proxy', 0 ],
        [ 'another template',            "DOMAIN='example.test' IP='1' TPL='lazysite-app'\n",               'lazysite-fcgi', 1 ],
        [ 'another domain\'s line',      "DOMAIN='other.test' IP='1' TPL='lazysite-fcgi'\n",                 'lazysite-fcgi', 1 ],
        [ 'a domain that starts with it', "DOMAIN='example.test.other' TPL='lazysite-fcgi'\n",               'lazysite-fcgi', 1 ],
        [ 'the template before the domain', "TPL='lazysite-fcgi' DOMAIN='example.test'\n",                     'lazysite-fcgi', 1 ],
        [ 'the second line',             "DOMAIN='a.test' TPL='x'\nDOMAIN='example.test' TPL='lazysite-fcgi'\n", 'lazysite-fcgi', 0 ],
        [ 'a last line with no newline', "DOMAIN='example.test' TPL='lazysite-fcgi'",                         'lazysite-fcgi', 1 ],
    ) {
        my ( $what, $text, $tpl, $want_rc ) = @$c;
        my $r = $fx->parity( "domain_uses_template: $what", fn => 'domain_uses_template', args => [ $u, 'example.test', $tpl ], setup => web_conf($text) );
        is( $r->{perl}{rc}, $want_rc, $what );
    }
    my $r = $fx->parity( 'no web.conf', fn => 'domain_uses_template', args => [ 'siteuser', 'example.test', 'lazysite-app' ], setup => sub { unlink $_[0]->path('hestia/data/users/siteuser/web.conf') or die } );
    is( $r->{perl}{rc}, 1, 'is no' );
    $r = $fx->parity( 'a user with no directory', fn => 'domain_uses_template', args => [ 'nobody', 'example.test', 'lazysite-app' ] );
    is( $r->{perl}{rc}, 1, 'is no' );
};

subtest 'vhost_state: is the vhost Hestia rendered from the revision this release ships' => sub {
    my %v = ( STAGED_REV => 'APP', STAGED_REV_FCGI => 'FCGI', STAGED_REV_PROXY => 'PROXY' );
    my $files = sub {
        my %f = @_;
        return sub { my $fx = shift; my $d = vhost_dir($fx); File::Path::remove_tree($d); File::Path::make_path($d); spit( "$d/$_", $f{$_} ) for keys %f };
    };
    my %set = ( vars => \%v );
    my @c   = (
        [ 'the app revision, a lazysite-app site',          'lazysite-app',  { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n" }, 'current' ],
        [ 'the fcgi revision, a pooled site',               'lazysite-fcgi', { 'apache2.ssl.conf' => "# lazysite-template-rev: FCGI\n" }, 'current' ],
        [ 'the app revision on a pooled site',              'lazysite-fcgi', { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n" }, 'rebuild' ],
        [ 'the fcgi revision on an app site',               'lazysite-app',  { 'apache2.ssl.conf' => "# lazysite-template-rev: FCGI\n" }, 'rebuild' ],
        [ 'no revision in the file',                        'lazysite-app',  { 'apache2.conf' => "<VirtualHost>\n" }, 'rebuild' ],
        [ 'no rendered file',                               'lazysite-app',  {}, '-' ],
        [ 'both Apache files, one old',                     'lazysite-app',  { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n", 'apache2.conf' => "# lazysite-template-rev: OLD\n" }, 'rebuild' ],
        [ 'the nginx files read against the proxy revision', 'lazysite-app', { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n", 'nginx.conf' => "# lazysite-template-rev: PROXY\n" }, 'current' ],
        [ 'an old nginx file',                              'lazysite-app',  { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n", 'nginx.conf' => "# lazysite-template-rev: OLDPROXY\n" }, 'rebuild' ],
        [ 'a stock nginx file (no marker) is not lazysite\'s', 'lazysite-app', { 'apache2.ssl.conf' => "# lazysite-template-rev: APP\n", 'nginx.conf' => "server {}\n" }, 'current' ],
        [ 'only a stock nginx file',                        'lazysite-app',  { 'nginx.conf' => "server {}\n" }, '-' ],
    );
    for my $c (@c) {
        my ( $what, $tpl, $f, $want ) = @$c;
        my $r = $fx->parity( "vhost_state: $what", says( 'vhost_state', 'siteuser', 'example.test' ), %set,
            fixture => { tpl => $tpl, vhost => 'none' }, setup => $files->(%$f) );
        is( $r->{perl}{out}, "$want\n", "$what: $want" );
    }
    my $r = $fx->parity( 'a domain with no line in the registry is judged as a lazysite-app site', says( 'vhost_state', 'siteuser', 'unknown.test' ), %set,
        setup => sub { my $d = $_[0]->path('home/siteuser/conf/web/unknown.test'); spit( "$d/apache2.ssl.conf", "# lazysite-template-rev: APP\n" ) } );
    is( $r->{perl}{out}, "current\n", 'by the app revision' );
};

subtest 'vhost_xff_state: does the rendered nginx vhost append to, or pass through, X-Forwarded-For' => sub {
    my $mark = "# lazysite-template-rev: PROXY\n";
    my $set  = sub {
        my %f = @_;
        return sub { my $x = shift; my $d = vhost_dir($x); File::Path::remove_tree($d); File::Path::make_path($d); spit( "$d/$_", $f{$_} ) for keys %f };
    };
    my $hdr = sub { "    proxy_set_header X-Forwarded-For $_[0];\n" };
    my @c   = (
        [ 'no nginx file',                  {},                                                                                      '-' ],
        [ 'a stock nginx file (no marker)', { 'nginx.conf' => $hdr->('$http_x_forwarded_for') },                                    '-' ],
        [ 'appends the real peer',          { 'nginx.conf' => $mark . $hdr->('$proxy_add_x_forwarded_for') },                       'appends' ],
        [ 'sets it from the peer',          { 'nginx.conf' => $mark . $hdr->('$remote_addr') },                                      'appends' ],
        [ 'passes the client\'s header',    { 'nginx.conf' => $mark . $hdr->('$http_x_forwarded_for') },                              'passes' ],
        [ 'sets none',                      { 'nginx.conf' => $mark . "    proxy_set_header Host \$host;\n" },                      'passes' ],
        [ 'a commented line is not a line', { 'nginx.conf' => $mark . '    #' . $hdr->('$proxy_add_x_forwarded_for') },           'passes' ],
        [ 'both files, both fine',          { 'nginx.conf' => $mark . $hdr->('$remote_addr'), 'nginx.ssl.conf' => $mark . $hdr->('$proxy_add_x_forwarded_for') }, 'appends' ],
        [ 'both files, the ssl one passes', { 'nginx.conf' => $mark . $hdr->('$remote_addr'), 'nginx.ssl.conf' => $mark . $hdr->('$http_x_forwarded_for') }, 'passes' ],
        [ 'a good line, then a passing one', { 'nginx.conf' => $mark . $hdr->('$proxy_add_x_forwarded_for') . $hdr->('$http_x_forwarded_for') }, 'passes' ],
        [ 'a passing line, then a good one', { 'nginx.conf' => $mark . $hdr->('$http_x_forwarded_for') . $hdr->('$remote_addr') },          'passes' ],
        [ 'a tab-indented line',            { 'nginx.conf' => $mark . "\tproxy_set_header\tX-Forwarded-For\t\$remote_addr;\n" },     'appends' ],
        [ 'the Apache files do not count',  { 'apache2.conf' => $mark . $hdr->('$http_x_forwarded_for') },                         '-' ],
    );
    for my $c (@c) {
        my ( $what, $f, $want ) = @$c;
        my $r = $fx->parity( "vhost_xff_state: $what", says( 'vhost_xff_state', 'siteuser', 'example.test' ), setup => $set->(%$f) );
        is( $r->{perl}{out}, "$want\n", "$what: $want" );
    }
};

subtest 'site_trust_kind: how the site\'s lazysite.conf trusts a front end\'s X-Forwarded-For' => sub {
    my $conf = sub { my $t = shift; return ( setup => sub { spit( $_[0]->lz . '/lazysite.conf', $t ) } ) };
    my @c    = (
        [ 'none',                         "trusted_proxies: none\n",               'none' ],
        [ 'none, with spaces around it',  "trusted_proxies :   none   \n",         'none' ],
        [ 'a list',                       "trusted_proxies: 10.0.0.0/8, 192.0.2.1\n", 'list' ],
        [ 'a list, padded',               "trusted_proxies:    10.0.0.0/8   \n",   'list' ],
        [ 'an empty value',               "trusted_proxies:\n",                    'default' ],
        [ 'an empty value, padded',       "trusted_proxies:    \n",                'default' ],
        [ 'no key',                       "update_channel: stable\n",              'default' ],
        [ 'the last of two keys',         "trusted_proxies: 10.0.0.0/8\ntrusted_proxies: none\n", 'none' ],
        [ 'an indented key is not it',    "  trusted_proxies: none\n",             'default' ],
        [ 'a last line with no newline',  "trusted_proxies: none",                 'none' ],
        [ 'None is not none',             "trusted_proxies: None\n",               'list' ],
    );
    for my $c (@c) {
        my ( $what, $text, $want ) = @$c;
        my $r = $fx->parity( "site_trust_kind: $what", says( 'site_trust_kind', $fx->doc ), $conf->($text) );
        is( $r->{perl}{out}, "$want\n", "$what: $want" );
    }
    my $r = $fx->parity( 'no lazysite.conf', says( 'site_trust_kind', $fx->doc ), setup => sub { unlink $_[0]->lz . '/lazysite.conf' or die } );
    is( $r->{perl}{out}, "default\n", 'is the default' );
    $r = $fx->parity( 'a moved engine tree is read where it is', says( 'site_trust_kind', $fx->doc ),
        setup => sub { spit( $_[0]->doc . '-lazysite/lazysite.conf', "trusted_proxies: none\n" ) } );
    is( $r->{perl}{out}, "none\n", 'from the sibling' );
};

subtest 'cli_cmd: the command that runs on this host' => sub {
    my $r = $fx->parity( 'lazysite is on PATH', says('cli_cmd'), fixture => { lazysite => 1 } );
    is( $r->{perl}{out}, "lazysite\n", 'it is named' );
    $r = $fx->parity( 'it is not: the release\'s CLI, by path', says('cli_cmd'), vars => { LZS => '/rel/tools/lazysite-cli.pl' } );
    is( $r->{perl}{out}, "perl /rel/tools/lazysite-cli.pl\n", 'run with perl' );
    $r = $fx->parity( 'it is not, and the CLI is not set: the default', says('cli_cmd'), vars => { LZS => '' } );
    is( $r->{perl}{out}, "perl tools/lazysite-cli.pl\n", 'the relative path' );
};

subtest 'xff_fix_words: how the finding says to fix it' => sub {
    my $fix = sub { my ( $rebuild, %o ) = @_; return captured('xff_fix_words'), vars => { DO_REBUILD_EXPOSED => $rebuild, LZS => '/rel/tools/lazysite-cli.pl' }, %o };
    my $r   = $fx->parity( 'xff_fix_words: without --rebuild-exposed', $fix->(0) );
    like( $r->{perl}{out}, qr/^re-run with --rebuild-exposed, which rebuilds only the exposed sites .* \(or --rebuild for every site, or v-rebuild-web-domain USER DOMAIN and then perl \/rel\/tools\/lazysite-cli\.pl repair --domain DOMAIN,/, 'it names the flag first, and the CLI this host runs' );
    $r = $fx->parity( 'xff_fix_words: with it (the site was rebuilt and still passes it)', $fix->(1) );
    like( $r->{perl}{out}, qr/^this run rebuilt the vhost \(--rebuild-exposed\) and it still passes the header through/, 'it says the template is old' );
    $r = $fx->parity( 'xff_fix_words: with the CLI on PATH', $fix->( 0, fixture => { lazysite => 1 } ) );
    like( $r->{perl}{out}, qr/and then lazysite repair --domain DOMAIN,/, 'it says lazysite' );
};

subtest 'xff_reason: what the finding says, without the site' => sub {
    my $r;
    for my $kind (qw(default list)) {
        for my $rebuild ( 0, 1 ) {
            $r = $fx->parity( "xff_reason: $kind, rebuild-exposed $rebuild", says( 'xff_reason', $kind ), vars => { DO_REBUILD_EXPOSED => $rebuild, LZS => '/rel/tools/lazysite-cli.pl' } );
            like( $r->{perl}{out}, $kind eq 'default' ? qr/\(trusted_proxies is not set, so the private ranges are trusted by default\)/ : qr/\(trusted_proxies is set to a list\)/, "the $kind reason" );
        }
    }
};

subtest 'xff_exposure: a finding when a site trusts forwarded addresses behind a front end that passes them' => sub {
    my $mark = "# lazysite-template-rev: PROXY\n";
    my $hdr  = sub { "    proxy_set_header X-Forwarded-For $_[0];\n" };
    my $set  = sub {
        my ( $nginx, $conf ) = @_;
        return sub {
            my $x = shift;
            my $d = vhost_dir($x);
            File::Path::remove_tree($d);
            File::Path::make_path($d);
            spit( "$d/nginx.conf", $nginx ) if defined $nginx;
            spit( $x->lz . '/lazysite.conf', $conf ) if defined $conf;
            unlink $x->lz . '/lazysite.conf' unless defined $conf;
        };
    };
    my %vars = ( vars => { DO_REBUILD_EXPOSED => 0, LZS => '/rel/tools/lazysite-cli.pl' } );
    my $ask  = sub { return says( 'xff_exposure', 'siteuser', 'example.test', $fx->doc ) };
    my $r    = $fx->parity( 'a passing front end and no trusted_proxies: the default trust', $ask->(), %vars, setup => $set->( $mark . $hdr->('$http_x_forwarded_for'), "update_channel: stable\n" ) );
    like( $r->{perl}{out}, qr/^FAILURE: example\.test: the front end passes the client's X-Forwarded-For through, so trusted_proxies lets any visitor choose their address \(trusted_proxies is not set, so the private ranges are trusted by default\); fix: /, 'a FAILURE for the domain' );
    $r = $fx->parity( 'a passing front end and a list', $ask->(), %vars, setup => $set->( $mark . $hdr->('$http_x_forwarded_for'), "trusted_proxies: 10.0.0.0/8\n" ) );
    like( $r->{perl}{out}, qr/\(trusted_proxies is set to a list\)/, 'the list reason' );
    $r = $fx->parity( 'a passing front end and trusted_proxies: none', $ask->(), %vars, setup => $set->( $mark . $hdr->('$http_x_forwarded_for'), "trusted_proxies: none\n" ) );
    is( $r->{perl}{out}, '', 'nothing: it trusts nothing' );
    $r = $fx->parity( 'a front end that appends', $ask->(), %vars, setup => $set->( $mark . $hdr->('$proxy_add_x_forwarded_for'), "update_channel: stable\n" ) );
    is( $r->{perl}{out}, '', 'nothing' );
    $r = $fx->parity( 'no nginx file', $ask->(), %vars, setup => $set->( undef, "update_channel: stable\n" ) );
    is( $r->{perl}{out}, '', 'nothing' );
    $r = $fx->parity( 'no lazysite.conf: the default trust', $ask->(), %vars, setup => $set->( $mark . $hdr->('$http_x_forwarded_for'), undef ) );
    like( $r->{perl}{out}, qr/^FAILURE: example\.test: /, 'a FAILURE' );
};
done_testing();
