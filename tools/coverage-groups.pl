#!/usr/bin/perl
# tools/coverage-groups.pl - coverage in parts (SM1083, "Coverage in parts").
#
#   perl tools/coverage-groups.pl --list            GROUP<TAB>PREFIX...
#   perl tools/coverage-groups.pl --files GROUP     the GATED files of the group that exist
#   perl tools/coverage-groups.pl --code GROUP      every .pl/.pm file of the group, gated or not (SM1606: a nothing-gated
#                                                   group's numbers are reported for these)
#   perl tools/coverage-groups.pl --tests GROUP     the .t files the area map selects for it
#   perl tools/coverage-groups.pl --floor GROUP     the group's floor lines, flat, as coverage.sh reads them
#   perl tools/coverage-groups.pl --digest GROUP    "DIGEST GROUP" (or `all`: one digest over every group's)
#   perl tools/coverage-groups.pl --state [STORE]   GROUP<TAB>DIGEST<TAB>pass|stale|nothing-gated<TAB>note
#                                                   cheapest first (SM1449 R3: by the recorded time of the
#                                                   group's last pass; groups never timed after, in map order);
#                                                   a split group is its parts GROUP-1..N (SM1449 R2)
#   perl tools/coverage-groups.pl --stamp FILE SECS add "seconds" to a pass record (coverage-parts.sh does)
#
# THE RULING (release manager, 2026-10-15): "maybe it can be broken down into
# smaller parts, as i am sure it all isnt needed for every change." A full
# instrumented suite is five hours on this host. The measured files fall into a
# few areas, each exercised by the tests tools/precheck-areas.pl already names
# for it, so each area is measured on its own, from its own inputs digest, into
# its own cover DB, and keeps its own recorded pass under
# tmp/release-gate/coverage-passes/GROUP/DIGEST.json. A run measures only the
# groups whose digest has no recorded pass; the gate needs every group matched.
#
# WHAT A GROUP'S DIGEST COVERS: every code file under the group's prefixes, the
# tests the area map selects for those prefixes, the group's floor lines, and
# the coverage scripts themselves. It does NOT cover the shared modules another
# group owns (lib/Lazysite/*.pm is the `lib` group): a change there re-stales
# `lib`, not every group that calls it. That is the trade the ruling asks for,
# and it is written here so nobody reads a reused pass as more than it is.
#
# THE GROUPS ARE THE AREA MAP'S ROWS, gathered: a prefix belongs to the group
# that names it; `lib` and `tools` take the files no longer prefix claims.
#
# SM1449 R2, A GROUP THAT RUNS OVER AN HOUR IS SPLIT. A group named in %SPLIT is run
# as parts, GROUP-1 .. GROUP-N; every command here takes a part's name like a
# group's, and each part has its own digest, cover DB, floor lines and pass record.
# What is split is the group's TESTS: a test belongs to the part its path hashes to,
# so a new test moves one part's digest and not all of them. Every part gates the
# group's whole file set, so the parts together gate the files the group did, and no
# floor moves (a part reads the group's floor section, and its own if it has one).
# A group is never cut into parts of fewer than $MINPART tests, so a small tree (or a
# group whose tests have thinned out) is simply not split. --list stays the map's rows.
use strict;
use warnings;
use Digest::SHA qw(sha256 sha256_hex);
use File::Find  qw(find);

my $ROOT = $0 =~ m{^(.*)/tools/[^/]+$} ? $1 : '.';

# Group => prefixes (every prefix is a row of the area map; t/lint checks that).
our @GROUPS = (
    [ processor => qw(lazysite-processor.pl lazysite-processor/) ],
    [ manager => qw(lazysite-manager-api.pl lib/Lazysite/Manager/ lib/Lazysite/ControlApi/) ],
    [ auth => qw(lazysite-auth.pl lib/Lazysite/Auth/ lazysite-oauth.pl tools/lazysite-users.pl lazysite-oidc.pl extensions/oidc/lib/) ],
    [ data   => qw(lazysite-data.pl lib/Lazysite/Data/) ],
    [ front  => qw(lazysite-dav.pl lazysite-mcp.pl lazysite-front.pl) ],
    [ daemon => qw(lib/Lazysite/Daemon/) ],
    [ odoo => qw(lazysite-odoo.pl extensions/odoo/lib/ lib/Lazysite/Extensions/ extensions/) ],
    [ payments => qw(lazysite-pay.pl extensions/payments/lib/) ],
    [ lib   => qw(lib/Lazysite/ lib/Lazysite/WarmFork.pm lib/Lazysite/WarmFork/) ],
    [ tools => qw(tools/ tools/lazysite-bundle-apply.pl) ],
);

# SM1449 R2: group => the most parts it is run as. Set by hand, from a recorded time:
# coverage-parts.sh says when a group or part took over an hour. The processor group
# ran for hours as one `prove` of some 280 tests.
our %SPLIT   = ( processor => 6 );
our $MINPART = 20;

# The files coverage.sh gates (its list, and the parts P19 added), as patterns.
my @GATED = (
    qr{^lazysite-(?:dav|processor|manager-api|auth|mcp|oauth)\.pl$},
    qr{^tools/lazysite-(?:users|bundle-apply)\.pl$},
    qr{^lazysite-processor/[^/]+\.pm$},
    qr{^lib/Lazysite/Manager/[^/]+\.pm$},
);

my $FLOOR_GROUPS = "$ROOT/dist/config/coverage-floor-groups";
my $FLOOR        = "$ROOT/dist/config/coverage-floor";

my %TESTS;    # a group's whole test list, read from the tree once a process

# The map row a name belongs to and, for a part (processor-3), its number.
sub resolve {
    my ($name) = @_;
    my ( $base, $part ) = $name =~ /^(.+)-([0-9]+)$/ && $SPLIT{$1} ? ( $1, $2 + 0 ) : ($name);
    my ($g) = grep { $_->[0] eq $base } @GROUPS;
    die "coverage-groups: no group '$name' (see --list)\n" unless $g;
    die "coverage-groups: no part '$name' (it runs as " . parts_of($base) . " part(s))\n"
        if defined $part && ( $part < 1 || $part > parts_of($base) );
    return ( $g, $part );
}

sub group_row { return ( resolve( $_[0] ) )[0] }

# How many parts a group runs as: the most %SPLIT allows with $MINPART tests to a
# part; 1 (not split) when that comes to fewer than two.
sub parts_of {
    my ($base) = @_;
    my $max    = $SPLIT{$base} or return 1;
    my $n      = int( scalar( @{ $TESTS{$base} //= [ tests_for($base) ] } ) / $MINPART );
    $n = $max if $n > $max;
    return $n < 2 ? 1 : $n;
}

# The groups as they are RUN: a split group as its parts, the others as themselves.
sub group_names {
    return map { my $b = $_->[0]; my $n = parts_of($b); $n > 1 ? ( map { "$b-$_" } 1 .. $n ) : $b } @GROUPS;
}

# Which of $n parts a test belongs to: its path's hash.
sub part_of_test {
    my ( $path, $n ) = @_;
    return 1 + unpack( 'N', sha256($path) ) % $n;
}

# Every prefix of every OTHER group that is longer than $prefix and starts with
# it: files under those belong elsewhere.
sub claimed_elsewhere {
    my ( $name, $prefix ) = @_;
    return grep { length $_ > length $prefix && index( $_, $prefix ) == 0 }
        map { @{$_}[ 1 .. $#$_ ] } grep { $_->[0] ne $name } @GROUPS;
}

sub code_files {
    my ($name) = @_;
    my $g = group_row($name);
    $name = $g->[0];
    my %f;
    for my $p ( @{$g}[ 1 .. $#$g ] ) {
        my @other = claimed_elsewhere( $name, $p );
        if ( $p =~ m{/$} ) {
            next unless -d "$ROOT/$p";
            find(
                {
                    no_chdir => 1,
                    wanted   => sub {
                        return unless -f $_ && /\.(?:pl|pm)$/;
                        my $rel = $_ =~ s{^\Q$ROOT\E/}{}r;
                        return if grep { index( $rel, $_ ) == 0 } @other;
                        $f{$rel} = 1;
                    },
                },
                "$ROOT/$p"
            );
        }
        elsif ( -f "$ROOT/$p" ) { $f{$p} = 1 }
    }
    my @files = sort keys %f;
    return @files;
}

sub gated_files {
    my ($name) = @_;
    return grep { my $f = $_; grep { $f =~ $_ } @GATED } code_files($name);
}

sub tests_for {
    my ($name) = @_;
    my ( $g, $part ) = resolve($name);
    if ( defined $part ) {
        my $n = parts_of( $g->[0] );
        return grep { part_of_test( $_, $n ) == $part } @{ $TESTS{ $g->[0] } //= [ tests_for( $g->[0] ) ] };
    }
    require "$ROOT/tools/precheck-areas.pl";    ## no critic (RequireBarewordIncludes)
    my %t;
    for my $row ( main::rows() ) {
        next unless grep { $_ eq $row->[0] } @{$g}[ 1 .. $#$g ];
        $t{$_} = 1 for map { main::select_tests($_) } @{$row}[ 1 .. $#$row ];
    }
    my @tests = sort keys %t;
    return @tests;
}

sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }

# The group's floor lines, flat. General `floor=`/`branch_floor=` come from
# coverage-floor unless the group's section sets its own; `status=` and the
# per-file lines come from the section. A part reads its group's section too.
sub floor_lines {
    my ($name) = @_;
    my ( %gen, @sect, $in );
    my $base = group_row($name)->[0];
    for ( split /\n/, slurp($FLOOR) ) {
        $gen{$1} = $_ if /^(floor|branch_floor)=\d+/;
    }
    for ( split /\n/, slurp($FLOOR_GROUPS) ) {
        if (/^\[(\S+)\]\s*$/) { $in = $1 eq $name || $1 eq $base; next }
        next unless $in && /^\S/ && !/^#/;
        if (/^(floor|branch_floor)=\d+/) { $gen{$1} = $_; next }
        push @sect, $_;
    }
    return ( ( map { $gen{$_} } grep { $gen{$_} } qw(floor branch_floor) ), @sect );
}

sub digest {
    my ($name) = @_;
    if ( $name eq 'all' ) {
        return sha256_hex( join "\n", map { digest($_) . " $_" } group_names() );
    }
    my @parts;
    for my $f ( code_files($name), tests_for($name) ) {
        push @parts, "$f\0" . slurp("$ROOT/$f") . "\0";
    }
    push @parts, "floor\0" . join( "\n", floor_lines($name) ) . "\0";
    for my $s (qw(tools/coverage.sh tools/coverage-groups.pl tools/coverage-parts.sh)) {
        push @parts, "$s\0" . slurp("$ROOT/$s") . "\0" if -f "$ROOT/$s";
    }
    return sha256_hex( join '', @parts );
}

sub recorded_pass {
    my ( $store, $name, $d ) = @_;
    my $t = slurp("$store/$name/$d.json") or return;
    return unless $t =~ /"result"\s*:\s*"pass"/;
    return $t =~ /"captured"\s*:\s*"([^"]*)"/ ? $1 : 'recorded';
}

# SM1449 R3: how long the group's last pass took. coverage-parts.sh stamps the
# seconds a measured group took into its record (--stamp); the newest record of
# the group that carries one is its last pass. undef: never timed.
sub last_seconds {
    my ( $store, $name ) = @_;
    my ($newest) = sort { ( stat $b )[9] <=> ( stat $a )[9] || $b cmp $a }
        grep { ( slurp($_) =~ /"seconds"\s*:\s*[0-9]+/ ) && ( slurp($_) =~ /"result"\s*:\s*"pass"/ ) } glob "$store/$name/*.json";
    return unless $newest;
    return slurp($newest) =~ /"seconds"\s*:\s*([0-9]+)/ ? $1 + 0 : undef;
}

# Add "seconds" to a group's pass record, whole file or nothing.
sub stamp {
    my ( $file, $secs ) = @_;
    die "--stamp FILE SECONDS\n" unless defined $file && defined $secs && $secs =~ /^[0-9]+$/;
    require JSON::PP;
    my $j = eval { JSON::PP->new->decode( slurp($file) ) };
    die "$file: not a JSON object, so not stamped\n" unless ref $j eq 'HASH';
    $j->{seconds} = $secs + 0;
    open my $o, '>', "$file.$$" or die "$file: $!\n";
    print {$o} JSON::PP->new->canonical->pretty->encode($j);
    close $o or die "$file: $!\n";
    rename "$file.$$", $file or die "$file: $!\n";
    return;
}

# CHEAPEST FIRST: groups with a timed last pass, shortest first; the rest after
# them, in the order of @GROUPS.
sub by_cost {
    my ( $store, @rows ) = @_;
    my $i = 0;
    my @k = map { [ $_, $i++, last_seconds( $store, $_->[0] ) ] } @rows;
    return map { $_->[0] } sort {
        defined $a->[2] && defined $b->[2] ? ( $a->[2] <=> $b->[2] || $a->[1] <=> $b->[1] )
            : defined $a->[2]              ? -1
            : defined $b->[2]              ? 1
            : $a->[1] <=> $b->[1]
    } @k;
}

sub group_state {
    my ($store) = @_;
    my @out;
    for my $g ( by_cost( $store, map { [$_] } group_names() ) ) {
        my $name = $g->[0];
        my $d    = digest($name);
        my @gf   = gated_files($name);
        if ( !@gf ) { push @out, [ $name, $d, 'nothing-gated', 'no file of this group is floor-checked' ]; next }
        my $when = recorded_pass( $store, $name, $d );
        push @out, [ $name, $d, $when ? 'pass' : 'stale', $when ? "captured $when" : scalar(@gf) . ' gated file(s) to measure' ];
    }
    return @out;
}

sub run {
    my ( $cmd, $arg ) = @_;
    $cmd //= '';
    if ( $cmd eq '--list' ) { print join( "\t", @$_ ), "\n" for @GROUPS; return 0 }
    if ( $cmd eq '--files' ) { print "$_\n" for gated_files( $arg // die "--files GROUP\n" ); return 0 }
    if ( $cmd eq '--code' ) { print "$_\n" for code_files( $arg // die "--code GROUP\n" ); return 0 }
    if ( $cmd eq '--tests' ) { print "$_\n" for tests_for( $arg // die "--tests GROUP\n" ); return 0 }
    if ( $cmd eq '--floor' ) { print "$_\n" for floor_lines( $arg // die "--floor GROUP\n" ); return 0 }
    if ( $cmd eq '--digest' ) { $arg // die "--digest GROUP|all\n"; print digest($arg), " $arg\n"; return 0 }
    if ( $cmd eq '--stamp' ) { stamp( $arg, $_[2] ); return 0 }
    if ( $cmd eq '--state' ) {
        my $store = $arg // $ENV{LAZYSITE_COVER_STORE} // "$ROOT/tmp/release-gate/coverage-passes";
        print join( "\t", @$_ ), "\n" for group_state($store);
        return 0;
    }
    print STDERR "usage: coverage-groups.pl --list | --files G | --code G | --tests G | --floor G | --digest G|all | --state [STORE] | --stamp FILE SECS\n";
    return 2;
}

exit run(@ARGV) unless caller;
1;
