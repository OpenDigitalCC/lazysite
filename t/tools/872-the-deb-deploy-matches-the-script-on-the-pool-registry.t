#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# BOOKKEEPING FIRST.
#
# The FastCGI pool's small functions - where its registry entry, conf and socket are, which
# template Hestia records for the domain, the pool= key in the registry entry, the one-line
# notes - run here as the shell function and the Perl sub of the same name against one
# fixture (t/lib/DeployParity.pm), for each branch the function has: the same files, calls,
# lines, status and globals.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# A shell function that answers on stdout is a Perl sub that returns the value (undef when the
# shell prints nothing).
sub says {
    my ( $fn, @a ) = @_;
    my $q = join( ' ', map {"'$_'"} @a );
    return ( shell => "$fn $q", perl => "my \$v = main::$fn($q); print qq(\$v\\n) if defined \$v; 1" );
}

# The same, as the script uses it: `v="$(fn)"`. Command substitution drops trailing newlines,
# which is what sed's output of a last line with no newline needs (GNU sed prints it without
# one), so the comparison is of the value the caller sees.
sub captured {
    my ( $fn, @a ) = @_;
    my $q = join( ' ', map {"'$_'"} @a );
    return ( shell => qq{v="\$($fn $q)"; printf '%s\\n' "\$v"}, perl => "my \$v = main::$fn($q); print( ( \$v // '' ) . qq(\\n) ); 1" );
}

subtest 'pool_registry, pool_conf, pool_sock: where the pool\'s files are' => sub {
    my $R = $fx->R;
    for my $c ( [ pool_registry => "$R/etc/lazysite/sites.d/example.test" ],
                [ pool_conf     => "$R/etc/lazysite/pools/example.test.conf" ],
                [ pool_sock     => "$R/run/example.test.sock" ] ) {
        my ( $fn, $want ) = @$c;
        my $r = $fx->parity( "$fn: from the environment", says($fn) );
        is( $r->{perl}{out}, "$want\n", "$fn is $want" );
    }
    my %dflt = ( pool_registry => '/etc/lazysite/sites.d/example.test', pool_conf => '/etc/lazysite/pools/example.test.conf', pool_sock => '/run/lazysite/example.test.sock' );
    my %env  = ( pool_registry => 'LAZYSITE_REGISTRY_DIR', pool_conf => 'LAZYSITE_POOLS_DIR', pool_sock => 'LAZYSITE_RUN_DIR' );
    for my $fn ( sort keys %dflt ) {
        my $r = $fx->parity( "$fn: the default when the knob is not set", says($fn), unset_env => [ $env{$fn} ] );
        is( $r->{perl}{out}, "$dflt{$fn}\n", "$fn is $dflt{$fn}" );
    }
    my $r = $fx->parity( 'an empty knob is not set (${VAR:-default})', says('pool_sock'), env => { LAZYSITE_RUN_DIR => '' } );
    is( $r->{perl}{out}, "/run/lazysite/example.test.sock\n", 'the default' );
};

subtest 'domain_web_tpl: the template Hestia records for the domain' => sub {
    my $wc = 'hestia/data/users/siteuser/web.conf';
    my $with = sub {
        my $text = shift;
        return ( setup => sub { spit( $_[0]->path($wc), $text ) } );
    };

    my $r = $fx->parity( 'the domain\'s line', says('domain_web_tpl'), fixture => { tpl => 'lazysite-fcgi' } );
    is( $r->{perl}{out}, "lazysite-fcgi\n", 'its TPL=' );

    $r = $fx->parity( 'the right domain among several', says('domain_web_tpl'),
        $with->("DOMAIN='other.test' IP='1' TPL='default'\nDOMAIN='example.test' IP='1' TPL='lazysite-cgi' PROXY_TPL='x'\nDOMAIN='example.test' IP='1' TPL='second'\n") );
    is( $r->{perl}{out}, "lazysite-cgi\n", 'the first line for it, not the other domain\'s' );

    $r = $fx->parity( 'a domain whose name starts with this one\'s', says('domain_web_tpl'),
        $with->("DOMAIN='example.test.other' IP='1' TPL='nope'\n") );
    is( $r->{perl}{out}, '', 'is not it (the quote and the space end the name)' );

    $r = $fx->parity( 'no web.conf', says('domain_web_tpl'), setup => sub { unlink $_[0]->path($wc) or die } );
    is( $r->{perl}{out} . $r->{perl}{rc}, '0', 'nothing printed, success' );

    $r = $fx->parity( 'the domain has no line', says('domain_web_tpl'), $with->("DOMAIN='other.test' IP='1' TPL='x'\n") );
    is( $r->{perl}{out}, '', 'nothing printed' );

    $r = $fx->parity( 'a line with no TPL=', says('domain_web_tpl'), $with->("DOMAIN='example.test' IP='1' PROXY_TPL='x'\nDOMAIN='example.test' TPL='later'\n") );
    is( $r->{perl}{out}, '', 'ends the search with nothing (the shell returns at that line)' );

    $r = $fx->parity( 'an empty TPL', says('domain_web_tpl'), $with->("DOMAIN='example.test' TPL='' PROXY_TPL='x'\n") );
    is( $r->{perl}{out}, "\n", 'is a printed empty line' );

    $r = $fx->parity( 'a last line with no newline is not read', says('domain_web_tpl'), $with->("DOMAIN='example.test' IP='1' TPL='lazysite-fcgi'") );
    is( $r->{perl}{out}, '', 'as the shell\'s read loop leaves it' );

    $r = $fx->parity( 'the users directory from LAZYSITE_HESTIA_USERS, else under HESTIA', says('domain_web_tpl'),
        env => { LAZYSITE_HESTIA_USERS => '' }, fixture => { tpl => 'lazysite-app' } );
    is( $r->{perl}{out}, "lazysite-app\n", 'with the knob empty it is $HESTIA/data/users' );
};

subtest 'registry_pool_get: the pool= key of the registry entry' => sub {
    my $with = sub { my $text = shift; return ( fixture => { registry => $text } ) };
    my $base = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";

    my $r = $fx->parity( 'an entry with pool=on', captured('registry_pool_get'), $with->( $base . "pool=on\n" ) );
    is( $r->{perl}{out}, "on\n", 'on' );
    $r = $fx->parity( 'pool=off, the opt-out', captured('registry_pool_get'), $with->( $base . "pool=off\n" ) );
    is( $r->{perl}{out}, "off\n", 'off' );
    $r = $fx->parity( 'an entry with no pool key', captured('registry_pool_get'), $with->($base) );
    is( $r->{perl}{out}, "\n", 'an empty value' );
    $r = $fx->parity( 'no entry', captured('registry_pool_get'), $with->('') );
    is( $r->{perl}{out}, "\n", 'an empty value' );
    is( $r->{perl}{rc}, 0, 'success' );
    $r = $fx->parity( 'two pool lines: the last', captured('registry_pool_get'), $with->( $base . "pool=on\npool=off\n" ) );
    is( $r->{perl}{out}, "off\n", 'off' );
    $r = $fx->parity( 'an empty value', captured('registry_pool_get'), $with->( $base . "pool=\n" ) );
    is( $r->{perl}{out}, "\n", 'is a printed empty line' );
    $r = $fx->parity( 'a last line with no newline is read (sed reads it)', captured('registry_pool_get'), $with->( $base . 'pool=on' ) );
    is( $r->{perl}{out}, "on\n", 'on' );
    $r = $fx->parity( 'a key that only ends in pool= is not it', captured('registry_pool_get'), $with->( $base . "xpool=on\n  pool=on\n" ) );
    is( $r->{perl}{out}, "\n", 'only a line that starts with it counts' );
};

subtest 'registry_pool_set: the key is set or removed, an entry is made when there is none' => sub {
    my $reg  = 'etc/lazysite/sites.d/example.test';
    my $conf = 'home/siteuser/web/example.test/public_html/lazysite/lazysite.conf';
    my $base = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";
    my %o    = ( outvars => [qw(REGISTRY_PATH REGISTRY_NOTE)] );
    my $set  = sub { my ( $v, %x ) = @_; return ( fn => 'registry_pool_set', args => [$v], %o, %x ) };
    my $mode = sprintf '%04o', 0644;

    my $r = $fx->parity( 'on, for an entry with no key', $set->( 'on', fixture => { registry => $base } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\n${base}pool=on\n", 'the key follows the five lines' );
    is( $r->{perl}{out} . $r->{perl}{err} . $r->{perl}{calls}, '', 'silently' );

    $r = $fx->parity( 'off, replacing on', $set->( 'off', fixture => { registry => $base . "pool=on\n" } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\n${base}pool=off\n", 'one key, the new value' );

    $r = $fx->parity( 'two keys become one', $set->( 'on', fixture => { registry => "pool=off\n$base" . "pool=on\n" } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\n${base}pool=on\n", 'with the old ones gone' );

    $r = $fx->parity( 'an empty value removes it', $set->( '', fixture => { registry => $base . "pool=on\nextra=1\n" } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\n${base}extra=1\n", 'and keeps the other keys' );

    $r = $fx->parity( 'a last line with no newline is kept, with one', $set->( 'on', fixture => { registry => "docroot=/d\nowner=u" } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\ndocroot=/d\nowner=u\npool=on\n", 'as grep prints it' );

    $r = $fx->parity( 'an entry that was 0600', $set->( 'on', fixture => { registry => $base }, setup => sub { chmod 0600, $_[0]->path($reg) } ) );
    like( $r->{perl}{files}{$reg}, qr/\Afile 0644\n/, 'is 0644 after' );

    $r = $fx->parity( 'no entry and no value: nothing is made', $set->( '', fixture => { registry => '' } ) );
    ok( !exists $r->{perl}{files}{$reg}, 'no entry' );
    is( $r->{perl}{rc}, 0, 'success' );

    my $dom = $fx->dom;
    $r = $fx->parity( 'no entry, a value: one is written, the channel from the site\'s own conf', $set->( 'on', fixture => { registry => '', conf => "update_channel: beta\n" } ) );
    is( $r->{perl}{files}{$reg}, "file $mode\ndocroot=$dom/public_html\ncgibin=$dom/cgi-bin\nowner=siteuser\nchannel=beta\npolicy=manual\npool=on\n", 'the five lines and the key' );
    is( $r->{perl}{vars}{REGISTRY_NOTE}, '', 'and REGISTRY_NOTE is left as it was (the shell wrote it in a subshell)' );

    for my $c ( [ 'a channel the ladder does not have', "update_channel: nightly\n" ], [ 'no update_channel', "site_name: T\n" ],
                [ 'a channel with trailing text', "update_channel: edge # why\n" ] ) {
        $r = $fx->parity( "no entry, $c->[0]: edge", $set->( 'off', fixture => { registry => '', conf => $c->[1] } ) );
        like( $r->{perl}{files}{$reg}, qr/^channel=edge$/m, 'channel=edge' );
        like( $r->{perl}{files}{$reg}, qr/^pool=off$/m, 'and the key' );
    }

    $r = $fx->parity( 'no entry, CHANNEL set: it wins over the conf', $set->( 'on', fixture => { registry => '', conf => "update_channel: beta\n" }, vars => { CHANNEL => 'certified' } ) );
    like( $r->{perl}{files}{$reg}, qr/^channel=certified$/m, 'certified' );

    $r = $fx->parity( 'no entry and no conf', $set->( 'on', fixture => { registry => '' }, setup => sub { unlink $_[0]->path($conf) } ) );
    like( $r->{perl}{files}{$reg}, qr/^channel=edge$/m, 'edge' );
};

subtest 'pool_note: one line for the console, one NOTE for the updater\'s quiet report' => sub {
    my $r = $fx->parity( 'with a findings file', fn => 'pool_note', args => ['switched on: lazysite-fcgi, socket /run/x.sock'] );
    is( $r->{perl}{out}, "    pool: switched on: lazysite-fcgi, socket /run/x.sock\n", 'the console line' );
    is( $r->{perl}{files}{findings}, "file " . sprintf( '%04o', 0666 & ~umask ) . "\nexample.test\tNOTE: pool switched on: lazysite-fcgi, socket /run/x.sock\n", 'and the NOTE: domain, a tab, the text' );

    $r = $fx->parity( 'a second note is appended', shell => "pool_note 'one'; pool_note 'two'", perl => "main::pool_note('one'); main::pool_note('two')" );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool one\nexample\.test\tNOTE: pool two\n\z/, 'in order' );

    $r = $fx->parity( 'without one (the knob empty)', fn => 'pool_note', args => ['x'], env => { LAZYSITE_FINDINGS_FILE => '' } );
    is( $r->{perl}{out}, "    pool: x\n", 'the console line only' );
    ok( !exists $r->{perl}{files}{findings}, 'no file' );

    $r = $fx->parity( 'without one (the knob not set)', fn => 'pool_note', args => ['x'], unset_env => ['LAZYSITE_FINDINGS_FILE'] );
    ok( !exists $r->{perl}{files}{findings}, 'no file' );
    is( $r->{perl}{rc}, 0, 'success' );
};

done_testing();
