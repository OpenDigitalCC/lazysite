#!/usr/bin/perl
# Phase 0 item 4 (MIGRATION.md phase 0): a corpus for the parity runner, taken
# from the requests the integration tests make.
#
#   perl docs/plans/refactor/phase0/extract-parity-corpus.pl [--root DIR] [--outdir DIR]
#
# Writes parity-corpus.jsonl (one request per line) and
# parity-corpus-gaps.tsv (every file with no extracted request, and why), and
# prints the counts. Offline, read only over t/, deterministic.
#
# STATIC extraction. The tests build their site at run time, so a corpus line
# is a request SHAPE plus the file whose setup it needs ("fixture"); it is not
# a self-contained replayable request. See the README.md here for the format.
#
# Request shapes recognised (each is one call site, not one runtime request):
#   run_processor  run_processor($docroot, $uri, ENVKEY => v, ...)   GET unless overridden
#   run_dav        run_dav($docroot, METHOD, PATH, HTTP_* => v, body => ...)
#   run_script     run_script('lazysite-x.pl', env => {...}, stdin => ...)
#   env_child      run_child/qx/run_cmd of a CGI program after a %ENV block
#   manager_call   ManagerSession ->call(USER, ACTION, query => ..., body => ...)
#
# A value that is a literal string or number is stored as is. A value that
# needs the test's variables is stored as {"expr": "<perl text>"} and the
# record gets "dynamic": true.
use strict;
use warnings;
use File::Find;
use Getopt::Long;
use FindBin;
use JSON::PP;

my $root   = "$FindBin::Bin/../../../..";
my $outdir = $FindBin::Bin;
GetOptions( 'root=s' => \$root, 'outdir=s' => \$outdir ) or die "usage\n";

my $json = JSON::PP->new->canonical->utf8;

my @files;
for my $d (qw(integration journey smoke)) {
    find( { no_chdir => 1, wanted => sub { push @files, substr( $File::Find::name, length($root) + 1 ) if -f $_ && /\.t\z/ } }, "$root/t/$d" );
}
@files = sort @files;

my $CGI = qr/(?:lazysite-(?:processor|auth|manager-api|mcp|dav|oauth|data)[\w-]*\.pl|extensions\/form-handler\.pl)/;

# ---- a small Perl-literal toolkit -----------------------------------------

# Index of the bracket closing the one opened at $open; honours quotes.
sub close_of {
    my ( $t, $open ) = @_;
    my %pair = ( '(' => ')', '{' => '}', '[' => ']' );
    my $o    = substr $t, $open, 1;
    my $c    = $pair{$o};
    my $d    = 0;
    for ( my $i = $open ; $i < length $t ; $i++ ) {
        my $ch = substr $t, $i, 1;
        if ( $ch eq '\\' ) { $i++; next }
        if ( $ch eq "'" || $ch eq '"' ) {
            my $q = $ch;
            for ( $i++ ; $i < length $t ; $i++ ) {
                my $x = substr $t, $i, 1;
                if ( $x eq '\\' ) { $i++; next }
                last if $x eq $q;
            }
            next;
        }
        $d++ if $ch eq $o;
        if ( $ch eq $c ) { $d--; return $i if $d == 0 }
    }
    return -1;
}

# Split on top-level commas (or fat commas when $fat).
sub split_top {
    my ( $t, $fat ) = @_;
    my @out;
    my ( $cur, $d ) = ( '', 0 );
    for ( my $i = 0 ; $i < length $t ; $i++ ) {
        my $ch = substr $t, $i, 1;
        if ( $ch eq '\\' ) { $cur .= substr( $t, $i, 2 ); $i++; next }
        if ( $ch eq "'" || $ch eq '"' ) {
            my $q = $ch;
            $cur .= $ch;
            for ( $i++ ; $i < length $t ; $i++ ) {
                my $x = substr $t, $i, 1;
                $cur .= $x;
                if ( $x eq '\\' ) { $i++; $cur .= substr( $t, $i, 1 ); next }
                last if $x eq $q;
            }
            next;
        }
        $d++ if $ch =~ /[(\[{]/;
        $d-- if $ch =~ /[)\]}]/;
        if ( $d == 0 && $ch eq ',' ) { push @out, $cur; $cur = ''; next }
        $cur .= $ch;
    }
    push @out, $cur if $cur =~ /\S/;
    return map { s/\A\s+|\s+\z//gr } @out;
}

# A scalar expression -> ( value, dynamic ).
sub val {
    my ($e) = @_;
    $e =~ s/\A\s+|\s+\z//g;
    return ( $1, 0 ) if $e =~ /\A'((?:[^'\\]|\\.)*)'\z/s;
    if ( $e =~ /\A"((?:[^"\\]|\\.)*)"\z/s ) {
        my $s = $1;
        return ( $s, 1 ) if $s =~ /[\$\@]/ && $s !~ /\A[^\$\@]*\z/;
        $s =~ s/\\n/\n/g;
        $s =~ s/\\r/\r/g;
        $s =~ s/\\t/\t/g;
        $s =~ s/\\(["\\\$\@])/$1/g;
        return ( $s, 0 );
    }
    return ( $e + 0, 0 ) if $e =~ /\A-?\d+\z/;
    return ( { expr => $e }, 1 );
}

# "K => v, ..." text -> ( \%pairs, dynamic ).
sub pairs {
    my ($t) = @_;
    my ( %h, $dyn );
    my @items = split_top($t);
    for my $it (@items) {
        next unless $it =~ /\A(?:'([^']*)'|"([^"]*)"|(\w+))\s*=>\s*(.*)\z/s;
        my $k = $1 // $2 // $3;
        my ( $v, $d ) = val($4);
        $h{$k} = $v;
        $dyn ||= $d;
    }
    return ( \%h, $dyn );
}

sub line_of { my ( $t, $pos ) = @_; return 1 + ( () = substr( $t, 0, $pos ) =~ /\n/g ) }

# Split an env-ish pair set into headers (HTTP_*) and the rest.
sub shape_env {
    my ($env) = @_;
    my ( %hdr, %rest );
    for my $k ( keys %$env ) {
        if   ( $k =~ /\AHTTP_(.+)\z/ ) { $hdr{ join '-', map { ucfirst lc } split /_/, $1 } = $env->{$k} }
        elsif ( $k =~ /\A(?:CONTENT_TYPE|CONTENT_LENGTH)\z/ ) { $hdr{ join '-', map { ucfirst lc } split /_/, $k } = $env->{$k} }
        else { $rest{$k} = $env->{$k} }
    }
    return ( \%hdr, \%rest );
}

# ---- per-file extraction ---------------------------------------------------

my ( @records, %gap, %reqs_per_file, %shape_count );

for my $f (@files) {
    open my $fh, '<', "$root/$f" or die "$f: $!";
    my $raw = do { local $/; <$fh> };
    close $fh;
    ( my $t = $raw ) =~ s/\A(.*?)^__(?:END|DATA)__.*/$1/ms;
    $t =~ s/^=\w+.*?^=cut\s*$//msg;

    my @hits;    # [pos, record]

    # run_processor( docroot, uri, k => v ... )
    while ( $t =~ /\brun_processor\s*\(/g ) {
        my $o = $+[0] - 1;
        my $c = close_of( $t, $o );
        next if $c < 0;
        next if substr( $t, $o - 20, 25 ) =~ /\bsub\s+run_processor/;
        my @a = split_top( substr $t, $o + 1, $c - $o - 1 );
        next if @a < 2;
        my ( $uri, $ud ) = val( $a[1] );
        my ( $env, $ed ) = pairs( join ',', @a[ 2 .. $#a ] );
        my ( $hdr, $rest ) = shape_env($env);
        my $method = delete $rest->{REQUEST_METHOD} // 'GET';
        my $q      = delete $rest->{QUERY_STRING};
        delete $rest->{DOCUMENT_ROOT};
        my $body = delete $rest->{body};
        push @hits, [ $o, { shape => 'run_processor', program => 'lazysite-processor.pl', method => $method, path => $uri, ( defined $q ? ( query => $q ) : () ), headers => $hdr, env => $rest, ( defined $body ? ( body => $body ) : () ), dynamic => ( $ud || $ed || ref $method ? 1 : 0 ) } ];
    }

    # run_dav( docroot, METHOD, PATH, opts )
    while ( $t =~ /\brun_dav\s*\(/g ) {
        my $o = $+[0] - 1;
        next if substr( $t, $o - 20, 25 ) =~ /\bsub\s+run_dav/;
        my $c = close_of( $t, $o );
        next if $c < 0;
        my @a = split_top( substr $t, $o + 1, $c - $o - 1 );
        next if @a < 3;
        my ( $m, $md ) = val( $a[1] );
        my ( $p, $pd ) = val( $a[2] );
        my ( $env, $ed ) = pairs( join ',', @a[ 3 .. $#a ] );
        my $body = delete $env->{body};
        my ( $hdr, $rest ) = shape_env($env);
        push @hits, [ $o, { shape => 'run_dav', program => 'lazysite-dav.pl', method => $m, path => $p, headers => $hdr, env => $rest, ( defined $body ? ( body => $body ) : () ), dynamic => ( $md || $pd || $ed ? 1 : 0 ) } ];
    }

    # run_script( 'lazysite-x.pl', env => {...}, stdin => ... )
    while ( $t =~ /\brun_script\s*\(/g ) {
        my $o = $+[0] - 1;
        next if substr( $t, $o - 20, 25 ) =~ /\bsub\s+run_script/;
        my $c = close_of( $t, $o );
        next if $c < 0;
        my $inner = substr $t, $o + 1, $c - $o - 1;
        my @a     = split_top($inner);
        my ( $prog, $pd ) = val( $a[0] // '' );
        next unless !ref $prog && $prog =~ $CGI;
        my ( $opt, $od ) = pairs( join ',', @a[ 1 .. $#a ] );
        my ( $env, $ed ) = ( {}, 0 );
        if ( $inner =~ /\benv\s*=>\s*\{/ ) {
            my $eo = $-[0] + length($&) - 1;
            my $ec = close_of( $inner, $eo );
            ( $env, $ed ) = pairs( substr $inner, $eo + 1, $ec - $eo - 1 ) if $ec > 0;
        }
        my ( $hdr, $rest ) = shape_env($env);
        my $method = delete $rest->{REQUEST_METHOD} // 'GET';
        my $path   = delete $rest->{PATH_INFO} // delete $rest->{REDIRECT_URL};
        my $q      = delete $rest->{QUERY_STRING};
        delete $rest->{DOCUMENT_ROOT};
        push @hits, [ $o, { shape => 'run_script', program => $prog, method => $method, path => $path, ( defined $q ? ( query => $q ) : () ), headers => $hdr, env => $rest, ( defined $opt->{stdin} ? ( body => $opt->{stdin} ) : () ), dynamic => ( $ed || $od || !defined $path ? 1 : 0 ) } ];
    }

    # run_child / run_cmd / qx of a CGI program after a %ENV block
    while ( $t =~ /\b(?:run_child|run_cmd)\s*\(\s*\[?\s*\$\^X\s*,\s*([^,\)\]]*$CGI[^,\)\]]*)|qx\s*\(?[^\n]*?(\S*$CGI\S*)|`[^`\n]*?(\S*$CGI\S*)/g ) {
        my $pos  = $-[0];
        my $arg  = $1 // $2 // $3;
        my ($prog) = $arg =~ /($CGI)/;
        next unless $prog;
        next if substr( $t, $pos - 25, 25 ) =~ /\bsub\s+\w+\s*\{[^}]*\z/ && 0;
        my $start = $pos - 4000;
        $start = 0 if $start < 0;
        my $before = substr $t, $start, $pos - $start;
        my %env;
        my $dyn = 0;
        # the last `%ENV = (` block, then single assignments after it
        my $blk = -1;
        while ( $before =~ /%ENV\s*=\s*\(/g ) { $blk = $+[0] - 1 }
        my $from = 0;
        if ( $blk >= 0 ) {
            my $bc = close_of( $before, $blk );
            if ( $bc > 0 ) {
                my ( $e, $d ) = pairs( substr $before, $blk + 1, $bc - $blk - 1 );
                %env = %$e;
                $dyn ||= $d;
                $from = $bc;
            }
        }
        my $after = substr $before, $from;
        while ( $after =~ /\$ENV\{\s*['"]?(\w+)['"]?\s*\}\s*=\s*([^;\n]+);/g ) {
            my ( $v, $d ) = val($2);
            $env{$1} = $v;
            $dyn ||= $d;
        }
        next unless exists $env{REQUEST_METHOD} || exists $env{DOCUMENT_ROOT} || exists $env{REDIRECT_URL};
        # the stdin argument of the call
        my $call_end = index( $t, "\n", $pos );
        my $stmt = substr $t, $pos, 600;
        my ($stdin) = $stmt =~ /\bstdin\s*=>\s*([^,\)\n]+)/;
        my ( $hdr, $rest ) = shape_env( \%env );
        my $method = delete $rest->{REQUEST_METHOD} // 'GET';
        my $path   = delete $rest->{REDIRECT_URL} // delete $rest->{PATH_INFO} // delete $rest->{SCRIPT_NAME};
        my $q      = delete $rest->{QUERY_STRING};
        delete $rest->{DOCUMENT_ROOT};
        my $body;
        if ( defined $stdin ) { my ( $v, $d ) = val($stdin); $body = $v; $dyn ||= $d }
        $dyn ||= 1 if !defined $path && $prog !~ /auth|mcp|data|manager-api/;
        push @hits, [ $pos, { shape => 'env_child', program => $prog, method => $method, ( defined $path ? ( path => $path ) : () ), ( defined $q ? ( query => $q ) : () ), headers => $hdr, env => $rest, ( defined $body ? ( body => $body ) : () ), dynamic => ( $dyn ? 1 : 0 ) } ];
    }

    # ManagerSession ->call( user, action, query => .., body => .. )
    while ( $t =~ /->call\s*\(/g ) {
        my $o = $+[0] - 1;
        my $c = close_of( $t, $o );
        next if $c < 0;
        my @a = split_top( substr $t, $o + 1, $c - $o - 1 );
        next if @a < 2 || $t !~ /ManagerSession/;
        my ( $u, $ud ) = val( $a[0] );
        my ( $act, $ad ) = val( $a[1] );
        my ( $opt, $od ) = pairs( join ',', @a[ 2 .. $#a ] );
        my $q = $opt->{query};
        $q = "action=$act" . ( defined $q && length $q ? "&$q" : '' ) if !defined $q && !ref $act;
        push @hits, [ $o, { shape => 'manager_call', program => 'lazysite-manager-api.pl', method => ( defined $opt->{body} ? 'POST' : 'GET' ), path => '/cgi-bin/lazysite-manager-api.pl', ( defined $q ? ( query => $q ) : () ), headers => { 'X-Remote-User' => $u }, env => {}, ( defined $opt->{body} ? ( body => $opt->{body} ) : () ), dynamic => ( $ud || $ad || $od ? 1 : 0 ) } ];
    }

    @hits = sort { $a->[0] <=> $b->[0] } @hits;

    # de-duplicate the same position matched by two patterns
    my @uniq;
    for my $h (@hits) {
        next if @uniq && abs( $h->[0] - $uniq[-1][0] ) < 4;
        push @uniq, $h;
    }
    @hits = @uniq;

    if ( !@hits ) {
        my $why;
        if    ( $t =~ /ApacheHarness|NginxHarness|MiniFcgi|IO::Socket|HTTP::Tiny/ ) { $why = 'HTTP harness: the request is made over a socket by the harness helper, not by a literal call' }
        elsif ( $t =~ /ManagerSession|setup_\w+_site|run_child|run_cmd|run_script/ ) { $why = 'a request helper or fixture function the extractor does not model; the request is built inside it' }
        elsif ( $t !~ /$CGI/ )                                                         { $why = 'names no CGI program; drives a tool, a unit in process or the file system' }
        else                                                                          { $why = 'names a CGI program but no request environment was found before the call' }
        $gap{$f} = $why;
        next;
    }

    # expectations: the assertion lines after each request, up to the next one
    for my $i ( 0 .. $#hits ) {
        my ( $pos, $r ) = @{ $hits[$i] };
        my $end = $i < $#hits ? $hits[ $i + 1 ][0] : $pos + 2500;
        $end = $pos + 2500 if $end - $pos > 2500;
        my $seg = substr $t, $pos, $end - $pos;
        my @as;
        for my $l ( split /\n/, $seg ) {
            next unless $l =~ /^\s*(?:like|unlike|is|isnt|ok|cmp_ok|is_deeply)\s*\(/ || $l =~ /\b(?:like|unlike|is|ok)\s*\(\s*\$\w+/;
            ( my $x = $l ) =~ s/^\s+//;
            $x = substr( $x, 0, 160 );
            push @as, $x;
            last if @as >= 6;
        }
        my ($status) = $seg =~ /Status:\s*(\d{3})/;
        ($status) = $seg =~ /->\{(?:code|status)\}\s*,\s*(\d{3})\b/ unless $status;
        ($status) = $seg =~ /\bis\(\s*\$\w+->\{(?:code|status)\}\s*,\s*['"]?(\d{3})/ unless $status;
        $r->{expect} = { status => ( defined $status ? $status + 0 : undef ), assertions => \@as };
        $r->{file}    = $f;
        $r->{line}    = line_of( $t, $pos );
        $r->{id}      = sprintf '%s#%d', $f =~ s{^t/}{}r, $i + 1;
        $r->{fixture} = $f;
        push @records, $r;
        $reqs_per_file{$f}++;
        $shape_count{ $r->{shape} }++;
    }
}

# ---- write -----------------------------------------------------------------

open my $of, '>', "$outdir/parity-corpus.jsonl" or die $!;
for my $r (@records) {
    $r->{dynamic} = $r->{dynamic} ? JSON::PP::true : JSON::PP::false;
    print $of $json->encode($r), "\n";
}
close $of;

open my $gf, '>', "$outdir/parity-corpus-gaps.tsv" or die $!;
print $gf "# path\treason no request was extracted\n";
print $gf "$_\t$gap{$_}\n" for sort keys %gap;
close $gf;

my ( %fdir, %gdir );
for my $f ( keys %reqs_per_file ) { my ($d) = $f =~ m{^t/(\w+)/}; $fdir{$d}{files}++; $fdir{$d}{reqs} += $reqs_per_file{$f} }
for my $f ( keys %gap )           { my ($d) = $f =~ m{^t/(\w+)/}; $gdir{$d}++ }
my $dyn = grep { $_->{dynamic} } @records;
my $st  = grep { defined $_->{expect}{status} } @records;
print "requests: ", scalar(@records), " from ", scalar( keys %reqs_per_file ), " of ", scalar(@files), " files\n";
printf "  %-10s %5d\n", $_, $shape_count{$_} for sort keys %shape_count;
printf "  with a literal method and path: %d; with a dynamic part: %d; with an expected status: %d\n", scalar(@records) - $dyn, $dyn, $st;
printf "by dir: %s files=%d reqs=%d no-request=%d\n", $_, $fdir{$_}{files} // 0, $fdir{$_}{reqs} // 0, $gdir{$_} // 0 for sort( keys %{ { map { $_ => 1 } keys %fdir, keys %gdir } } );
my %why;
$why{$_}++ for values %gap;
printf "gap %4d  %s\n", $why{$_}, $_ for sort keys %why;
