package CoverStore;

# SM1558 (amended 10 December 2026): the coverage store. The per-file coverage run keeps each test
# file's set of covered items (tools/coverage-extract.pl: `kind source item`) in a directory that
# outlives the run, as soon as that file ends, with a stamp beside it:
#
#   STORE/sets/<test file, / as __>.tsv     the set
#   STORE/sets/<test file, / as __>.stamp   what the set was measured on
#
# The stamp is a TSV, one fact a line:
#
#   test      SHA256 of the test file
#   criteria  what Devel::Cover collected (statement,branch,condition: Devel::Cover sees branch arms only with the condition criterion on)
#   result    pass, fail or timeout
#   secs      seconds the file took under cover
#   source    PATH SHA256: one line for each source file the set touches (from the set itself)
#   end       the last line; a stamp without it is not read
#
# A file is CURRENT when its stamp matches the tree: the test file's hash, the criteria and the hash of
# every source in its last set are all unchanged. A set with no readable stamp is never used. A file with
# no set is NEW (never measured); one whose stamp no longer matches is STALE (changed).
#
# Writes are atomic: the set and the stamp are written to dot files beside their names, flushed, and
# renamed, the stamp last (and the old stamp removed first), so a run killed at any point leaves either
# the previous pair or no stamp, never a half-written set that reads as whole.
use strict;
use warnings;
use Digest::SHA ();
use File::Find  ();
use IO::Handle  ();
use Exporter 'import';

our @EXPORT_OK = qw(sha256_file id_of file_of tier_of test_files read_stamp file_state plan save @TIERS $CRITERIA);

# The tiers that are measured: the t/ subdirectory. t/lint is never measured: it covers no product code.
our @TIERS    = qw(unit tools integration journey smoke);
our $CRITERIA = 'statement,branch,condition';

sub sha256_file {
    my ( $path, $cache ) = @_;
    return $cache->{$path} if $cache && exists $cache->{$path};
    my $sha;
    if ( -f $path && open my $f, '<:raw', $path ) {
        $sha = Digest::SHA->new(256)->addfile($f)->hexdigest;
        close $f;
    }
    $cache->{$path} = $sha if $cache;
    return $sha;
}

sub id_of {
    ( my $i = $_[0] ) =~ s{/}{__}g;
    return $i;
}

sub file_of {
    ( my $f = $_[0] ) =~ s{__}{/}g;
    return $f;
}

sub tier_of { return $_[0] =~ m{^t/([^/]+)/} ? $1 : '' }

# The test files of the given tiers (default: all measured tiers) under ROOT, relative, sorted, without
# the files of t/tiers/monthly.list (the suite does not run them).
sub test_files {
    my ( $root, @tiers ) = @_;
    @tiers = @TIERS unless @tiers;
    my %monthly;
    if ( open my $m, '<', "$root/t/tiers/monthly.list" ) {
        while ( my $l = <$m> ) {
            $l =~ s/\s*#.*//;
            $l =~ s/\s+$//;
            $monthly{$l} = 1 if length $l;
        }
        close $m;
    }
    my @files;
    for my $t (@tiers) {
        next unless -d "$root/t/$t";
        File::Find::find(
            {
                no_chdir => 1,
                wanted   => sub {
                    return unless -f $_ && /\.t$/;
                    my $rel = substr( $_, length($root) + 1 );
                    push @files, $rel unless $monthly{$rel};
                },
            },
            "$root/t/$t"
        );
    }
    return sort @files;
}

# The stamp of a test file in STORE as a hash, or undef when there is none or it is not whole.
sub read_stamp {
    my ( $store, $file ) = @_;
    my $p = "$store/sets/" . id_of($file) . '.stamp';
    open my $in, '<', $p or return;
    my ( %s, %src, $end );
    while ( my $l = <$in> ) {
        chomp $l;
        my ( $k, @v ) = split /\t/, $l;
        next unless defined $k;
        if    ( $k eq 'source' && @v == 2 ) { $src{ $v[0] } = $v[1] }
        elsif ( $k eq 'end' )               { $end          = 1 }
        elsif ( @v == 1 )                   { $s{$k}        = $v[0] }
    }
    close $in;
    return unless $end && defined $s{test} && -f "$store/sets/" . id_of($file) . '.tsv';
    $s{sources} = \%src;
    return \%s;
}

# file_state(STORE, ROOT, FILE, \%hash_cache): ('current'|'stale'|'new', $stamp).
sub file_state {
    my ( $store, $root, $file, $cache ) = @_;
    my $st = read_stamp( $store, $file );
    return ('new') unless $st;
    my $h = sha256_file( "$root/$file", $cache );
    return ( 'stale', $st ) unless defined $h && $h eq $st->{test};
    return ( 'stale', $st ) unless ( $st->{criteria} // '' ) eq $CRITERIA;
    for my $src ( keys %{ $st->{sources} } ) {
        my $now = sha256_file( "$root/$src", $cache );
        return ( 'stale', $st ) unless defined $now && $now eq $st->{sources}{$src};
    }
    return ( 'current', $st );
}

# plan(STORE, ROOT, FILES): what to measure and in which order.
#   { current => [files], todo => [files in the order to measure them], new => N, stale => N }
# Never-measured files come first, then changed ones; within each, the cheapest known first (the seconds
# in the old stamp; a file with none known comes after those that have), then by name.
sub plan {
    my ( $store, $root, @files ) = @_;
    my ( %cache, @current, @new, @stale, %secs );
    for my $f (@files) {
        my ( $s, $st ) = file_state( $store, $root, $f, \%cache );
        if    ( $s eq 'current' ) { push @current, $f }
        elsif ( $s eq 'new' )     { push @new,     $f }
        else {
            push @stale, $f;
            $secs{$f} = $st->{secs} if defined $st->{secs} && $st->{secs} =~ /^\d+$/;
        }
    }
    my $order = sub {
        my ($x) = @_;
        return sort {
            ( exists $secs{$a} ? 0 : 1 ) <=> ( exists $secs{$b} ? 0 : 1 )
                || ( $secs{$a} // 0 ) <=> ( $secs{$b} // 0 )
                || $a cmp $b
        } @{$x};
    };
    return { current => [ sort @current ], todo => [ sort(@new), $order->( \@stale ) ], new => scalar(@new), stale => scalar(@stale) };
}

# save(STORE, ROOT, FILE, PART, RESULT, SECS): PART is the set the extractor wrote, in STORE/sets (a dot
# file). Writes the stamp and puts both in place. Returns 1, or dies.
sub save {
    my ( $store, $root, $file, $part, $result, $secs ) = @_;
    my $id  = id_of($file);
    my $set = "$store/sets/$id.tsv";
    my $st  = "$store/sets/$id.stamp";
    my $stp = "$store/sets/.$id.stamp.part";
    my %src;
    open my $in, '<', $part or die "$part: $!\n";
    while ( my $l = <$in> ) {
        my ( undef, $s ) = split /\t/, $l;
        $src{$s} = 1 if defined $s;
    }
    close $in;
    my $test = sha256_file("$root/$file") // die "$root/$file: no such test file\n";
    open my $out, '>', $stp or die "$stp: $!\n";
    print {$out} "test\t$test\ncriteria\t$CRITERIA\nresult\t$result\nsecs\t$secs\n";
    for my $s ( sort keys %src ) {
        my $h = sha256_file("$root/$s") // next;
        print {$out} "source\t$s\t$h\n";
    }
    print {$out} "end\n";
    $out->flush;
    $out->sync;
    close $out or die "$stp: $!\n";
    unlink $st;
    rename $part, $set or die "$set: $!\n";
    rename $stp,  $st  or die "$st: $!\n";
    return 1;
}

1;
