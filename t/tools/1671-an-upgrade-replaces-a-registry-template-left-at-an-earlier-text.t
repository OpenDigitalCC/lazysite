#!/usr/bin/perl
# SM1671: AN UPGRADE REPLACES A REGISTRY TEMPLATE LEFT AT AN EARLIER RELEASE'S TEXT.
#
# The four registry templates (llms.txt.tt, sitemap.xml.tt, feed.rss.tt, feed.atom.tt) are seed
# files: install.pl replaces one on upgrade when its checksum equals its entry in the site's
# .install-state.json, and keeps one that differs. A copy with NO entry (laid by the hand-run
# Hestia hook, or copied in) was kept at its first upgrade, its baseline became the release's
# checksum, and it was kept at every upgrade after: an earlier release's text for good, though
# nobody had changed it. SM1665 and SM1669 changed all four templates, so such a site showed
# none of either.
#
# install.pl now lists the checksum of every version a release shipped (n953's list), and a copy
# that is byte for byte one of them is replaced whatever the state file says. By the real
# install.pl:
#
#   - every earlier version, with no state entry: replaced, and the summary names it;
#   - the same with the entry an older install wrote, and with a baseline a preserve moved;
#   - a changed copy, with or without an entry: kept byte for byte;
#   - a template the site does not have: laid.
#
# The earlier versions are the files under t/fixtures/registry-templates-shipped/NAME/, each
# named by its sha256; the first group holds them and install.pl's list together.
#
# Sabotage: with the four template entries taken out of _old_shipped_sha, the list group and the
# no-entry and moved-baseline groups fail.
use strict;
use warnings;
use Test::More;
use Digest::SHA ();
use JSON::PP    ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper    qw(repo_root repo_manifest_guard);
use PreRenameSite qw(new_site install slurp spit);

my $root     = repo_root();
my $MF_GUARD = repo_manifest_guard();
my $FIX      = "$root/t/fixtures/registry-templates-shipped";
my $SRC      = 'starter/lazysite/templates/registries';
my @NAMES    = qw(llms.txt.tt sitemap.xml.tt feed.rss.tt feed.atom.tt);

sub raw {
    my ($p) = @_;
    open my $fh, '<:raw', $p or die "$p: $!";
    local $/;
    my $s = <$fh>;
    close $fh;
    return $s;
}

sub put_raw {
    my ( $p, $s ) = @_;
    open my $fh, '>:raw', $p or die "$p: $!";
    print {$fh} $s;
    close $fh;
}

# --- the list and the fixtures are one set ---
my $installer = raw("$root/install.pl");
my ( %old, %now );
for my $n (@NAMES) {
    opendir my $dh, "$FIX/$n" or die "$FIX/$n: $!";
    my @f = sort grep { /\A[0-9a-f]{64}\z/ } readdir $dh;
    closedir $dh;
    ok( scalar @f, "$n has earlier versions as fixtures" );
    for my $sha (@f) {
        my $bytes = raw("$FIX/$n/$sha");
        is( Digest::SHA::sha256_hex($bytes), $sha, "$n fixture $sha is named by its own checksum" );
        $old{$n}{$sha} = $bytes;
    }
    my ($block) = $installer =~ m{'\Q$SRC/$n\E'\s*=>\s*\{(.*?)\}}s;
    my @listed = sort( ( $block // '' ) =~ /'([0-9a-f]{64})'/g );
    is_deeply( \@listed, \@f, "install.pl lists exactly the earlier versions of $n" );
    $now{$n} = raw("$root/$SRC/$n");
    ok( !$old{$n}{ Digest::SHA::sha256_hex( $now{$n} ) }, "and the $n this release ships is not among them" );
}

# --- a site ---
my ( $docroot, $cgibin ) = new_site();
my ( $rc, $out ) = install( $docroot, $cgibin, 'provision' );
is( $rc, 0, 'the site is provisioned' ) or diag $out;
my $dir = "$docroot/lazysite/templates/registries";
my $sp  = "$docroot/lazysite/.install-state.json";
for my $n (@NAMES) {
    is( raw("$dir/$n"), $now{$n}, "a fresh install lays $n as shipped" );
}

# Make the site look installed by an older release, and set or drop each template's entry.
sub age_state {
    my (%entry) = @_;    # NAME => 'sha256:...' to set, undef to drop
    my $state = JSON::PP::decode_json( slurp($sp) );
    $state->{version} = '0.16.2';
    for my $n ( keys %entry ) {
        if   ( defined $entry{$n} ) { $state->{files}{"$dir/$n"} = $entry{$n} }
        else                        { delete $state->{files}{"$dir/$n"} }
    }
    spit( $sp, JSON::PP->new->canonical->pretty->encode($state) );
    my $c = slurp("$docroot/lazysite/lazysite.conf");
    $c =~ s/^update_channel:.*\n//mg;
    spit( "$docroot/lazysite/lazysite.conf", $c . "update_channel: all\n" );
}

sub upgrade_ok {
    my ($label) = @_;
    my ( $r, $o ) = install( $docroot, $cgibin, 'upgrade' );
    is( $r, 0, "an upgrade runs: $label" ) or diag $o;
    return $o;
}

# --- every earlier version, with no state entry ---
# One round lays one earlier version of each template; llms.txt.tt has the most, and a template
# with fewer goes round again.
my $rounds = 0;
for my $n (@NAMES) { my $k = keys %{ $old{$n} }; $rounds = $k if $k > $rounds }
for my $i ( 0 .. $rounds - 1 ) {
    my %laid;
    for my $n (@NAMES) {
        my @s = sort keys %{ $old{$n} };
        $laid{$n} = $s[ $i % @s ];
        put_raw( "$dir/$n", $old{$n}{ $laid{$n} } );
        chmod 0640, "$dir/$n";
    }
    age_state( map { $_ => undef } @NAMES );
    $out = upgrade_ok("round $i, no state entry");
    for my $n (@NAMES) {
        is( raw("$dir/$n"), $now{$n}, "$n at " . substr( $laid{$n}, 0, 8 ) . ' with no state entry is replaced' );
        is( sprintf( '%04o', ( stat "$dir/$n" )[2] & 07777 ), '0640', 'and keeps its mode' ) if $i == 0;
        like( $out, qr/^\s+- \Q$dir\/$n\E$/m, 'and the summary names it' ) if $i == 0;
    }
}

# --- the entry an older install wrote, and a baseline a preserve moved ---
for my $case ( 'old', 'moved' ) {
    my %entry;
    for my $n (@NAMES) {
        my ($sha) = sort keys %{ $old{$n} };
        put_raw( "$dir/$n", $old{$n}{$sha} );
        $entry{$n} = 'sha256:' . ( $case eq 'old' ? $sha : Digest::SHA::sha256_hex( $now{$n} ) );
    }
    age_state(%entry);
    upgrade_ok("an entry that is $case");
    is( raw("$dir/$_"), $now{$_}, "$_ with an entry that is $case is replaced" ) for @NAMES;
}

# --- a changed copy is kept ---
for my $case ( 'none', 'old' ) {
    my ( %entry, %mine );
    for my $n (@NAMES) {
        my ($sha) = sort keys %{ $old{$n} };
        $mine{$n} = $old{$n}{$sha} . "[%# the site's own line %]\n";
        put_raw( "$dir/$n", $mine{$n} );
        $entry{$n} = $case eq 'old' ? "sha256:$sha" : undef;
    }
    age_state(%entry);
    $out = upgrade_ok("a changed copy, entry $case");
    is( raw("$dir/$_"), $mine{$_}, "a changed $_ is kept byte for byte, entry $case" ) for @NAMES;
    unlike( $out, qr/unedited seed file/, 'and the summary says nothing was replaced' );
}

# --- a template the site does not have is laid ---
unlink "$dir/llms.txt.tt" or die "unlink: $!";
age_state( 'llms.txt.tt' => undef );
upgrade_ok('a missing template');
is( raw("$dir/llms.txt.tt"), $now{'llms.txt.tt'}, 'a template the site does not have is laid' );

done_testing();
