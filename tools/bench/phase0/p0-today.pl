#!/usr/bin/perl
# tools/bench/phase0/p0-today.pl - phase 0 items that run today's engine code in the installed
# site: the dispatch cost of an empty hook point (today's mechanism, Lazysite::Extensions::Hooks),
# Cpanel::JSON::XS against JSON::PP at the registry's size, and the content-history commit that
# a content save pays (U-3 / D20).
#
#   p0-today.pl --env DIR/env.json --out RESULTS_DIR [--items hook,json,history] [--self-test]
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use File::Basename ();
use File::Path     qw(make_path);
use Getopt::Long   ();
use IPC::Open3     ();
use JSON::PP       qw(decode_json);
use Symbol         ();

use P0 qw(now stats row status_row time_calls);

my %opt = ( env => '', out => '', items => 'hook,json,history', self_test => 0, hist_reps => 60 );
Getopt::Long::GetOptions( 'env=s' => \$opt{env}, 'out=s' => \$opt{out}, 'items=s' => \$opt{items},
    'hist-reps=i' => \$opt{hist_reps}, 'self-test' => \$opt{self_test} )
    or die "usage: p0-today.pl --env FILE --out DIR [--items a,b] [--self-test]\n";
P0::init( out => $opt{out}, self_test => $opt{self_test} );
my %want = map { ( $_ => 1 ) } split /,/, $opt{items};

if ( $opt{self_test} ) {
    my $xs  = eval { require Cpanel::JSON::XS; 1 } ? 'present' : 'absent';
    my $git = system( 'git', '--version' ) == 0    ? 'present' : 'absent';
    print "self-test ok: p0-today.pl; Cpanel::JSON::XS $xs; git $git\n";
    exit 0;
}
die "p0-today: --env and --out are required\n" unless length $opt{env} && length $opt{out};
my $E = decode_json( do { open my $f, '<', $opt{env} or die "$opt{env}: $!\n"; local $/; <$f> } );
unshift @INC, "$E->{site}/lib";    # the installed engine's library
my $scratch = File::Basename::dirname( $E->{site} ) . "/today-tmp";
make_path($scratch);

# ---------------------------------------------------------------- hook points
if ( $want{hook} ) {
    require Lazysite::Paths;
    require Lazysite::Extensions::Hooks;
    my $H = 'Lazysite::Extensions::Hooks';

    # A site whose index declares nothing: the cost of a hook point nobody uses.
    my $edoc = "$scratch/empty/public_html";
    make_path($edoc);
    my $elz = Lazysite::Paths::lazysite_dir($edoc);
    make_path($elz);
    open my $ef, '>', "$elz/" . do { require Lazysite::Extensions::Hooks; $Lazysite::Extensions::Hooks::INDEX_FILE } or die $!;
    print {$ef} '{"format":1,"extensions":{},"declared":{}}';
    close $ef;
    open my $ec, '>', "$elz/lazysite.conf" or die $!;
    print {$ec} "site_name: empty\n";
    close $ec;

    my $rlz = $E->{lz};
    my $rd  = $E->{docroot};
    my $idx = -f $E->{index} ? decode_json( do { open my $f, '<:raw', $E->{index} or die $!; local $/; <$f> } ) : { extensions => {} };
    my $n_ext = scalar keys %{ $idx->{extensions} };

    my @cases = (
        [ 'hook.empty.read_index_hit', 'index empty; memoised read: one stat and a signature compare', sub { $H->can('read_index')->($elz) } ],
        [ 'hook.empty.page_sources', 'index empty; the consumer the processor calls per page', sub { $H->can('page_sources')->($elz) } ],
        [ 'hook.empty.identity_providers', 'index empty', sub { $H->can('identity_providers')->($elz) } ],
        [ 'hook.empty.warm_endpoints', 'index empty; also reads lazysite.conf (enabled_keys)', sub { $H->can('warm_endpoints')->($elz) } ],
        [ 'hook.empty.call_hook_unknown', 'index empty; call_hook for an id not in the index (refused at the first lookup)', sub { $H->can('call_hook')->( $edoc, 'nobody', 'X::y' ) } ],
        [ 'hook.real.read_index_hit', "today's index ($n_ext extensions with hooks); memoised read", sub { $H->can('read_index')->($rlz) } ],
        [ 'hook.real.page_sources', "today's index; walks every entry", sub { $H->can('page_sources')->($rlz) } ],
        [ 'hook.real.identity_providers', "today's index; walks every entry and checks each provider", sub { $H->can('identity_providers')->($rlz) } ],
        [ 'hook.real.warm_endpoints', "today's index; walks every entry and reads lazysite.conf", sub { $H->can('warm_endpoints')->($rlz) } ],
    );
# A real declared function, called through the full gate (index, enabled_keys, locate, payload lib, require, call).
    my ( $cid, $cfn );
    for my $id ( sort keys %{ $idx->{extensions} } ) {
        my $f = $idx->{extensions}{$id}{functions};
        if ( ref $f eq 'ARRAY' && @{$f} ) { ( $cid, $cfn ) = ( $id, $f->[0] ); last }
    }
    if ( defined $cid ) {
        my @r = $H->can('call_hook')->( $rd, $cid, $cfn );
        push @cases, [ 'hook.real.call_hook_declared', "call_hook($cid, $cfn): " . ( $r[0] ? 'ran' : "refused or died ($r[1])" )
                . '; every gate check per call, module already loaded', sub { $H->can('call_hook')->( $rd, $cid, $cfn ) } ];
    }
    else {
        status_row( 'hook.real.call_hook_declared', 'skipped', 'no extension in the index declares a function' );
    }
    for my $c (@cases) {
        my ( $item, $note, $code ) = @{$c};
        my @t = time_calls( $code, warmup => 300, reps => 1500, budget_s => 15 );
        row( item => $item, stats => stats(@t), unit => 'us', warmup => 300, reps => scalar(@t),
            note => "today's mechanism; $note; per call (batch means when under 5 us)" );
    }
}

# ---------------------------------------------------------------- JSON
if ( $want{json} ) {
    my $have_xs = eval { require Cpanel::JSON::XS; Cpanel::JSON::XS->VERSION(4.0); 1 } ? 1 : 0;
    require JSON::PP;
  # The registry's size: today's index when it is that big (SM1552: about 60 KB), else the
  # index's entries repeated until it is, so the figure is for a registry of that size.
    my $real = -f $E->{index} ? do { open my $f, '<:raw', $E->{index} or die $!; local $/; <$f> } : '';
    my $doc       = length $real ? decode_json($real) : { format => 1, extensions => {} };
    my $enc       = JSON::PP->new->utf8->pretty->canonical;
    my $sized     = $enc->encode($doc);
    my $note_size = 'today\'s index, ' . length($real) . ' bytes';
    if ( length $sized < 60_000 && %{ $doc->{extensions} } ) {
        my %ext = %{ $doc->{extensions} };
        my $i   = 0;
        while ( length( $enc->encode($doc) ) < 60_000 && $i < 50 ) {
            $i++;
            $doc->{extensions}{"$_-copy$i"} = $ext{$_} for keys %ext;
        }
        $sized = $enc->encode($doc);
        $note_size = 'today\'s index (' . length($real) . ' bytes) repeated to ' . length($sized) . ' bytes';
    }
    elsif ( !length $real ) {
        $sized = $enc->encode( { format => 1, extensions => { map { ( "ext$_" => { key => "extensions/e$_.pl", functions => [ map { "Mod::f$_" } 1 .. 20 ], hooks => { page_sources => [ { prefix => "p$_", func => 'X::y' } ] } } ) } 1 .. 150 } } );
        $note_size = 'synthetic index (no real index found), ' . length($sized) . ' bytes';
    }
    my $file = "$scratch/registry-size.json";
    open my $o, '>:raw', $file or die $!;
    print {$o} $sized;
    close $o;

    if ( !$have_xs ) {
        status_row( 'json.xs', 'skipped', 'Cpanel::JSON::XS (4.0 or later) is not installed on this host; this script does not install it. JSON::PP rows follow.' );
    }
    my %dec = ( pp => sub { JSON::PP->new->utf8->decode( $_[0] ) } );
    $dec{xs} = sub { Cpanel::JSON::XS->new->utf8->decode( $_[0] ) } if $have_xs;
    for my $k ( 'xs', 'pp' ) {
        next unless $dec{$k};
        my $name = $k eq 'xs' ? 'Cpanel::JSON::XS' : 'JSON::PP';
        # warm decode in this process
        my @t = time_calls( sub { $dec{$k}->($sized) }, warmup => ( $k eq 'xs' ? 20 : 3 ), reps => ( $k eq 'xs' ? 400 : 40 ), budget_s => 20 );
        row( item => "json.parse_warm.$k", stats => stats( map { $_ / 1000 } @t ), unit => 'ms', warmup => ( $k eq 'xs' ? 20 : 3 ),
            reps => scalar(@t), note => "$name decode of $note_size, module already loaded, one process" );
        # cold: a fresh perl each time: load the module, then decode once
        my ( @load, @first );
        my $code = 'use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC); my ($m,$f)=@ARGV; open my $h,"<:raw",$f or die; local $/; my $raw=<$h>; '
            . 'my $t0=clock_gettime(CLOCK_MONOTONIC); my $d; if($m eq "xs"){require Cpanel::JSON::XS; $d=Cpanel::JSON::XS->new->utf8} else {require JSON::PP; $d=JSON::PP->new->utf8} '
            . 'my $t1=clock_gettime(CLOCK_MONOTONIC); my $x=$d->decode($raw); my $t2=clock_gettime(CLOCK_MONOTONIC); printf "%.4f %.4f\n",($t1-$t0)*1e3,($t2-$t1)*1e3;';
        my $reps = $k eq 'xs' ? 25 : 15;
        for ( 1 .. $reps ) {
            my $err = Symbol::gensym();
            my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, '-e', $code, $k, $file );
            close $in;
            my $l = <$out>;
            { local $/; my $e = <$err>; }
            waitpid $pid, 0;
            next unless defined $l && $l =~ /^([\d.]+) ([\d.]+)/;
            push @load,  $1;
            push @first, $2;
        }
        row( item => "json.load.$k", stats => stats(@load), unit => 'ms', warmup => 0, reps => scalar(@load),
            note => "$name: require plus constructor, fresh perl each; includes cold file cache on the first" );
        row( item => "json.parse_first.$k", stats => stats(@first), unit => 'ms', warmup => 0, reps => scalar(@first),
            note => "$name: the first decode in a fresh perl of $note_size (what a CGI request pays)" );
    }
}

# ---------------------------------------------------------------- history commit
if ( $want{history} ) {
    my $git_ok = system( 'git', '--version' ) == 0 ? 1 : 0;
    if ( !$git_ok ) {
        status_row( 'history.commit', 'skipped', 'git is not installed on this host' );
    }
    else {
        require Lazysite::Git;
        my $doc = $E->{docroot};
        my $r   = Lazysite::Git::init( $doc, 'bench' );
        Lazysite::Git::reset_cache();
        if ( !$r->{ok} ) { status_row( 'history.commit', 'failed', 'Lazysite::Git::init: ' . ( $r->{error} // 'unknown' ) ) }
        else {
# A repository with some weight: 300 small pages in one commit, as a site that has history.
            make_path("$doc/p0-hist");
            for my $i ( 1 .. 300 ) {
                open my $f, '>', "$doc/p0-hist/page$i.md" or die $!;
                print {$f} "---\ntitle: Page $i\n---\n\n" . ( "Line of text for page $i.\n" x 20 );
                close $f;
            }
            Lazysite::Git::commit_all( $doc, 'bench', 'seed' );
            my $target = "$doc/p0-hist/page1.md";
            my $warm   = 5;
            my $reps   = $opt{hist_reps};
            my ( @wall, @kids );
            my $fails = 0;
            for my $i ( 1 .. $warm + $reps ) {
                open my $f, '>>', $target or die $!;
                print {$f} "edit $i\n";
                close $f;
                my @c0 = times;
                my $t0 = now();
                my $ok = Lazysite::Git::commit_paths( $doc, 'bench', "edit p0-hist/page1.md $i", 'p0-hist/page1.md' );
                my $w  = ( now() - $t0 ) * 1000;
                my @c1 = times;
                $fails++ unless $ok;
                next if $i <= $warm;
                push @wall, $w;
                push @kids, ( $c1[2] + $c1[3] - $c0[2] - $c0[3] ) * 1000;
            }
            my $note = 'Lazysite::Git::commit_paths of one changed page in a 301-file repository, as a content save does; '
                . 'the ceiling content.changed is 20 ms (MODULE-SPEC 6.2, D20); commits that returned false: ' . $fails;
            row( item => 'history.commit.wall', stats => stats(@wall), unit => 'ms', warmup => $warm, reps => scalar(@wall), note => $note );
            my $ks = stats(@kids);
            row( item => 'history.commit.cpu_children', n => $ks->{n}, mean => $ks->{mean}, unit => 'ms', warmup => $warm,
                reps => scalar(@kids), note => 'CPU of the git processes (children times, 10 ms ticks: only the mean means anything)' );
        }
    }
}
exit 0;
