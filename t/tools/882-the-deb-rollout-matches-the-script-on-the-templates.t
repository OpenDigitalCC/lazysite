#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE TEMPLATES
# AND THE REPORT'S SMALL PARTS.
#
# Hestia's copies of the lazysite templates (refreshed from the release by the rule the updater
# states, with the old copy kept), which domains are on a template, the check column, and the
# lines of the two tables, run here as the shell function of lazysite-hestia-update-all.sh and
# the Perl sub of the same name in lazysite-hestia-domain against one fixture
# (t/lib/DeployParity.pm, `rollout => 1`): the same files, calls, lines, status and globals for
# each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );
my $FPM = 'hestia/data/templates/web/apache2/php-fpm';

# The release's copy of one template, in the fixture: three files, the hook executable.
# It is kept beside the fixture, not in it (a test makes one of its files unreadable, which the
# fixture's snapshot could not then read).
sub rel { return "$_[0]->{H}/rel" }

sub release {
    my $x = shift;
    File::Path::remove_tree( rel($x) );
    spit( rel($x) . '/foo.tpl',  "# lazysite-template-rev: R1\nNEW tpl\n" );
    spit( rel($x) . '/foo.stpl', "# lazysite-template-rev: R1\nNEW stpl\n" );
    spit( rel($x) . '/foo.sh',   "#!/bin/sh\necho NEW\n", 0755 );
}

# The two sides, each its own way of being told where the release's copies are.
sub rt {
    my (%o) = @_;
    my $src = rel($fx);
    return (
        env  => { LAZYSITE_TEMPLATE_SRC => $src },
        vars => { TPL_SRC => $src, TPL_NEW => 1, TPL_FAILURES => 0, %{ $o{vars} // {} } },
        setup => sub { my $x = shift; release($x); $o{setup}->( $x, @_ ) if $o{setup} },
        outvars => [qw(TPL_FAILURES CH)],
    );
}

# refresh_template DIR NAME EXT..., then the globals it keeps, read back as scalars.
sub refresh {
    my ( $dir_rel, $name, @exts ) = @_;
    my $dir = $fx->path($dir_rel);
    my $sh = join ' ',  map {"'$_'"} $dir, $name, @exts;
    my $pl = join ', ', map {"'$_'"} $dir, $name, @exts;
    return (
        shell => "refresh_template $sh; _rc=\$?; CH=\"\${TPL_CHANGED[*]:-}\"; (exit \$_rc)",
        perl  => "my \$ok = main::refresh_template($pl); \$main::CH = join(' ', \@main::TPL_CHANGED); 1",
    );
}

subtest 'refresh_template: a template Hestia lacks is installed, a changed one replaced with the old kept' => sub {
    my $mode = sub { my ( $r, $f ) = @_; $r->{files}{"$FPM/$f"} =~ /\Afile (\d{4})\n/ ? $1 : '?' };

    my $r = $fx->parity( 'none in Hestia, --templates: all three are installed', refresh( $FPM, 'foo', qw(tpl stpl sh) ), rt() );
    is( $r->{perl}{files}{"$FPM/foo.tpl"}, "file 0644\n# lazysite-template-rev: R1\nNEW tpl\n", 'the .tpl, 0644' );
    is( $mode->( $r->{perl}, 'foo.sh' ), '0755', 'the hook, 0755' );
    my $d = $fx->path($FPM);
    is( $r->{perl}{out}, "    installed: $d/foo.tpl\n    installed: $d/foo.stpl\n    installed: $d/foo.sh\n", 'a line each' );
    is( $r->{perl}{vars}{CH}, 'foo', 'the name is in TPL_CHANGED, once' );
    is( $r->{perl}{vars}{TPL_FAILURES}, '0', 'no failure' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{perl}{files} } ), 0, 'no backup' );

    $r = $fx->parity( 'none in Hestia, no --templates: nothing is installed', refresh( $FPM, 'foo', qw(tpl stpl sh) ), rt( vars => { TPL_NEW => 0 } ) );
    is( $r->{perl}{out}, '', 'silently' );
    is( $r->{perl}{vars}{CH}, '', 'nothing changed' );
    ok( !exists $r->{perl}{files}{"$FPM/foo.tpl"}, 'and no file' );

    $r = $fx->parity( 'TPL_NEW unset counts as 0', refresh( $FPM, 'foo', qw(tpl) ), rt( vars => { TPL_NEW => '' } ) );
    is( $r->{perl}{out}, '', 'nothing is installed' );

    my $cur = sub { my $x = shift; release($x); spit( $x->path("$FPM/foo.$_"), slurp( rel($x) . "/foo.$_" ), $_ eq 'sh' ? 0755 : 0644 ) for qw(tpl stpl sh) };
    $r = $fx->parity( 'all current: nothing is touched', refresh( $FPM, 'foo', qw(tpl stpl sh) ), rt( setup => $cur ) );
    is( $r->{perl}{out}, '', 'silently' );
    is( $r->{perl}{vars}{CH}, '', 'nothing changed' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{perl}{files} } ), 0, 'no backup' );

    $r = $fx->parity(
        'one differs: replaced, the old copy kept as .bak-STAMP',
        refresh( $FPM, 'foo', qw(tpl stpl sh) ),
        rt( setup => sub { $cur->( $_[0] ); spit( $_[0]->path("$FPM/foo.stpl"), "an old copy\n", 0600 ) } )
    );
    my ($bak) = grep {m{foo\.stpl\.bak-}} keys %{ $r->{perl}{files} };
    ok( $bak, 'the old copy is beside it' ) and is( $r->{perl}{files}{$bak}, "file 0600\nan old copy\n", 'with its content, and its mode (cp -p)' );
    is( $r->{perl}{files}{"$FPM/foo.stpl"}, "file 0644\n# lazysite-template-rev: R1\nNEW stpl\n", 'the release\'s copy is in place, 0644' );
    like( $r->{perl}{out}, qr/^    refreshed: \S+\/foo\.stpl \(differed from the release; old copy kept as \S+\/foo\.stpl\.bak-\d{14}\)\n\z/, 'one line says so' );
    is( $r->{perl}{vars}{CH}, 'foo', 'and the name is changed' );

    $r = $fx->parity( 'the hook differs: it stays executable', refresh( $FPM, 'foo', qw(sh) ), rt( setup => sub { $cur->( $_[0] ); spit( $_[0]->path("$FPM/foo.sh"), "old hook\n", 0644 ) } ) );
    is( $mode->( $r->{perl}, 'foo.sh' ), '0755', '0755' );

    $r = $fx->parity( 'the release lacks a file: it is skipped', refresh( $FPM, 'foo', qw(tpl stpl sh) ), rt( setup => sub { release( $_[0] ); unlink rel( $_[0] ) . '/foo.sh' } ) );
    unlike( $r->{perl}{out}, qr/foo\.sh/, 'no line for it' );
    like( $r->{perl}{out}, qr/foo\.tpl.*\n.*foo\.stpl/s, 'the others are installed' );

    $r = $fx->parity( 'two calls for one name: it is in TPL_CHANGED once', (
        shell => "refresh_template '" . $fx->path($FPM) . "' foo tpl; refresh_template '" . $fx->path($FPM) . "' foo stpl; _rc=\$?; CH=\"\${TPL_CHANGED[*]:-}\"; (exit \$_rc)",
        perl  => "main::refresh_template('" . $fx->path($FPM) . "', 'foo', 'tpl'); main::refresh_template('" . $fx->path($FPM) . "', 'foo', 'stpl'); \$main::CH = join(' ', \@main::TPL_CHANGED); 1",
        rt(),
    ) );
    is( $r->{perl}{vars}{CH}, 'foo', 'once' );

    $r = $fx->parity( 'two names', (
        shell => "refresh_template '" . $fx->path($FPM) . "' foo tpl; refresh_template '" . $fx->path($FPM) . "' bar tpl; _rc=\$?; CH=\"\${TPL_CHANGED[*]:-}\"; (exit \$_rc)",
        perl  => "main::refresh_template('" . $fx->path($FPM) . "', 'foo', 'tpl'); main::refresh_template('" . $fx->path($FPM) . "', 'bar', 'tpl'); \$main::CH = join(' ', \@main::TPL_CHANGED); 1",
        rt( setup => sub { release( $_[0] ); spit( rel( $_[0] ) . '/bar.tpl', "BAR\n" ) } ),
    ) );
    is( $r->{perl}{vars}{CH}, 'foo bar', 'both, in order' );
};

subtest 'refresh_template: what fails is a FAILURE line and a count, and nothing is left half done' => sub {
    my $r = $fx->parity( 'the directory cannot be written, nothing there yet: could not write', refresh( $FPM, 'foo', qw(tpl) ), rt( setup => sub { chmod 0555, $_[0]->path($FPM) } ) );
    my $d = $fx->path($FPM);
    like( $r->{perl}{out}, qr/^FAILURE: could not write \Q$d\E\/foo\.tpl - the template was NOT refreshed, so a rebuild renders the old one; copy \S+\/rel\/foo\.tpl over it by hand, then rebuild the domains on it\n\z/, 'named, with the remedy' );
    is( $r->{perl}{vars}{TPL_FAILURES}, '1', 'counted' );
    is( $r->{perl}{vars}{CH}, '', 'not changed' );
    chmod 0755, $fx->path($FPM);

    $r = $fx->parity( 'the old copy cannot be backed up: could not back up', refresh( $FPM, 'foo', qw(tpl) ),
        rt( setup => sub { spit( $_[0]->path("$FPM/foo.tpl"), "old\n" ); chmod 0555, $_[0]->path($FPM) } ) );
    like( $r->{perl}{out}, qr/^FAILURE: could not back up \Q$d\E\/foo\.tpl to \Q$d\E\/foo\.tpl\.bak-\d{14} - the template was NOT refreshed; copy \S+\/rel\/foo\.tpl over it by hand, then rebuild the domains on it\n\z/, 'named' );
    is( $r->{perl}{vars}{TPL_FAILURES}, '1', 'counted' );
    is( $r->{perl}{files}{"$FPM/foo.tpl"}, "file 0644\nold\n", 'the old copy is as it was' );
    chmod 0755, $fx->path($FPM);

    $r = $fx->parity( 'the release\'s copy cannot be read: the backup is taken back', refresh( $FPM, 'foo', qw(tpl) ),
        rt( setup => sub { spit( $_[0]->path("$FPM/foo.tpl"), "old\n" ); chmod 0000, rel( $_[0] ) . '/foo.tpl' } ) );
    like( $r->{perl}{out}, qr/^FAILURE: could not write \S+\/foo\.tpl - the template was NOT refreshed/, 'could not write' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{perl}{files} } ), 0, 'and the backup it took is removed' );
    is( $r->{perl}{files}{"$FPM/foo.tpl"}, "file 0644\nold\n", 'the old copy is as it was' );
    is( $r->{perl}{vars}{TPL_FAILURES}, '1', 'counted' );

    $r = $fx->parity( 'two failures add up (the count starts where it was)', refresh( $FPM, 'foo', qw(tpl stpl) ),
        rt( vars => { TPL_FAILURES => 3 }, setup => sub { chmod 0555, $_[0]->path($FPM) } ) );
    is( $r->{perl}{vars}{TPL_FAILURES}, '5', 'three and two' );
    chmod 0755, $fx->path($FPM);
};

subtest 'domains_on_template: every user/domain Hestia records on a template' => sub {
    my $users = sub {
        my %u = @_;
        return sub { my $x = shift; for my $n ( keys %u ) { spit( $x->path("hestia/data/users/$n/web.conf"), $u{$n} ) } };
    };
    my $run = sub { my ( $tpl, %o ) = @_; return ( shell => "domains_on_template '$tpl'", perl => "print \"\$_\\n\" for main::domains_on_template('$tpl'); 1", %o ) };
    my $r   = $fx->parity( 'the domains on the web template', $run->('lazysite-app') );
    is( $r->{perl}{out}, "siteuser/example.test\nsiteuser/other.test\n", 'the fixture\'s two' );
    $r = $fx->parity( 'the proxy template counts too', $run->('lazysite-proxy') );
    is( $r->{perl}{out}, "siteuser/example.test\nsiteuser/other.test\n", 'by PROXY_TPL=' );
    $r = $fx->parity( 'a template no domain is on', $run->('lazysite-cgi') );
    is( $r->{perl}{out}, '', 'none' );
    $r = $fx->parity(
        'several users, in order, with odd lines',
        $run->(
            'lazysite-fcgi',
            setup => $users->(
                aaa => "DOMAIN='a.test' TPL='lazysite-fcgi'\nDOMAIN='b.test' TPL='x'\n",
                bbb => "DOMAIN='c.test' TPL='x' PROXY_TPL='lazysite-fcgi'\nDOMAIN='' TPL='lazysite-fcgi'\nTPL='lazysite-fcgi' no domain here\nDOMAIN='d.test' TPL='lazysite-fcgi'",
                siteuser => "DOMAIN='e.test' TPL='lazysite-fcgi'\n",
            ),
        )
    );
    is( $r->{perl}{out}, "aaa/a.test\nbbb/c.test\nbbb/TPL=\nsiteuser/e.test\n", 'a domain per matching line, an empty one skipped, a last line with no newline not read' ) or diag $r->{perl}{out};
    $r = $fx->parity( 'no web.conf anywhere', $run->( 'lazysite-app', setup => sub { File::Path::remove_tree( $_[0]->path('hestia/data/users') ); File::Path::make_path( $_[0]->path('hestia/data/users') ) } ) );
    is( $r->{perl}{out} . $r->{perl}{rc}, '0', 'nothing, and success' );
};
done_testing();
