#!/usr/bin/perl
# Phase 0 item 3 (MIGRATION.md phase 0, D18): classify every test file.
#
#   perl docs/plans/refactor/phase0/classify-tests.pl [--root DIR] [--out FILE]
#
# Regenerates the mechanical part of test-classification.tsv, then applies the
# hand-judged rows of test-classification-judged.tsv (path, class, reason) on
# top. Output columns: path, class, basis (mechanical|judged), reason.
# Offline, read only over t/, deterministic (sorted).
#
# Scope: every *.t under t/ except t/vendor/ (the pinned OOM snapshot, not
# lazysite's own tests). t/lib helpers are not test files and are not listed.
#
# Classes (see README.md in this directory for the plan's wording):
#   journey   t/journey/*.t
#   smoke     t/smoke/*.t
#   lint      t/lint/*.t
#   white-box uses/requires Lazysite::*, loads engine source in process,
#             calls an underscore-private sub, or reads engine source text
#   black-box drives only a CGI, CLI or HTTP surface as a child process or
#             socket, with none of the white-box signals
#   (unresolved files get class "unclassified" until a judged row names them)
use strict;
use warnings;
use File::Find;
use Getopt::Long;
use FindBin;

my $root = "$FindBin::Bin/../../../..";
my $out;
GetOptions( 'root=s' => \$root, 'out=s' => \$out ) or die "usage\n";
$out //= "$FindBin::Bin/test-classification.tsv";

my @files;
find(
    {   no_chdir => 1,
        wanted   => sub {
            my $p = $File::Find::name;
            return if $p =~ m{^\Q$root\E/t/vendor(/|\z)};
            push @files, substr( $p, length($root) + 1 ) if -f $p && $p =~ /\.t\z/;
        },
    },
    "$root/t"
);
@files = sort @files;

# A path under the repo that is engine code: read as text, it pins internals.
my $code_path = qr{(?:lib/|extensions/|tools/|lazysite-[\w-]+\.pl|install\.pl|[\w/.-]+\.pm\b|[\w/.-]+\.sh\b)};

# Doubles the assessment (05) names as tied to current internals: a test that
# loads one pins those internals.
my %INTERNAL_DOUBLE = map { $_ => 1 } qw(FakeOomPay FakeOomShop OdooInject RecorderCopy FileScope DavDieBeforeRename CrashHook);

sub signals {
    my ($src, $helpers) = @_;
    my %s;
    my $code = $src;
    $code =~ s/^__(?:END|DATA)__.*//ms;
    $code =~ s/^=\w+.*?^=cut\s*$//msg;
    $code =~ s/^\s*#.*$//mg;

    $s{lazysite}  = 1 if $code =~ /\b(?:use_ok|require_ok)\s*\(\s*['"]Lazysite\b/ || $code =~ /^\s*(?:use|require|use\s+lib[^;]*;\s*require)\s+Lazysite\b/m || $code =~ /\b(?:use|require)\s+Lazysite::/;
    $s{inproc}    = 1 if $code =~ /\bload_processor\s*\(|\bdo\s+(?:\$|"|')[^;]*(?:lib\/|lazysite-[\w-]+\.pl|extensions\/|tools\/)|\brequire\s+(?:\$\w+|"[^"]*(?:lib\/|lazysite-[\w-]+\.pl|extensions\/|tools\/)[^"]*")\s*;/;
    $s{private}   = 1 if $code =~ /\bLazysite::[\w:]*::_\w+|->_[a-z]\w*\s*\(|\\&Lazysite::[\w:]*::_\w+|\bno\s+warnings\s+'redefine'|\*\{?\s*"?Lazysite::/;
    $s{spawn}     = 1 if $code =~ /\b(?:run_child|run_cmd|run_processor|run_script|run_dav|feed_child|IPC::Open[23]|system\s*[(\@\$"']|exec\s*\(|fork\s*\(|open\s*\(?\s*(?:my\s+)?\$?\w+\s*,\s*['"](?:-\||\|-)|open\s*\(?\s*(?:my\s+)?\$?\w+\s*,\s*['"][^'"]*\|\s*['"]|qx\b)|`[^`\n]+`/;
    $s{http}      = 1 if $code =~ /\b(?:HTTP::Tiny|IO::Socket|ApacheHarness|NginxHarness|MiniFcgi|Net::HTTP|LWP)\b/;
    $s{cgi_env}   = 1 if $code =~ /\b(?:DOCUMENT_ROOT|REQUEST_METHOD|REDIRECT_URL)\b/;
    $s{cgi_prog}  = 1 if $code =~ /lazysite-(?:processor|auth|manager-api|mcp|dav|oauth|data|form-handler)[\w-]*\.pl|tools\/lazysite-[\w-]+\.pl|\binstall\.pl\b/;

    # A t/lib helper module the test imports carries its own signals (one level).
    for my $m ( $code =~ /^\s*use\s+([A-Z][\w:]*)/mg, $code =~ /\brequire\s+([A-Z][\w:]*)\s*;/g ) {
        next if $m eq 'TestHelper';    # the shared kit: its calls are matched in the test itself
        if ( $INTERNAL_DOUBLE{$m} ) { $s{inproc} = 1; next }
        my $hs = $helpers->{$m} or next;
        $s{$_} ||= 1 for grep { $hs->{$_} } qw(lazysite inproc private spawn http);
    }

    # Reads engine source text: a code path read as text, either on one line or
    # via a variable assigned that path and then slurped or opened for read.
    my $reader = qr/(?:\w*slurp\w*|read_file|read_text|file_contents|cat_file|src|rd|page_source)/;
    my @lines  = split /\n/, $code;
    my @vars;
    for my $l (@lines) {
        next if $l =~ /\$\^X|run_child|run_script|run_cmd|system|qx|exec\b/;
        next unless $l =~ $code_path;
        if ( $l =~ /\b$reader\s*\(\s*(?:repo_root\(\)\s*\.\s*)?["'][^"']*/ || $l =~ /open\s*\(?\s*(?:my\s+)?\$?\w+\s*,\s*['"]<[^'"]*['"]\s*,\s*(?:repo_root\(\)\s*\.\s*)?["'][^"']*/ ) {
            $s{srcread} = 1;
        }
        push @vars, $1 if $l =~ /^\s*(?:my\s+)?(\$\w+)\s*=\s*(?:repo_root\(\)\s*\.\s*)?["']/;
        push @vars, $1 if $l =~ /\bfor(?:each)?\s+(?:my\s+)?(\$\w+)\s*\(\s*qw/;
    }
    for my $v (@vars) {
        my $q = quotemeta $v;
        $s{srcread} = 1 if $code =~ /\b$reader\s*\(\s*$q\b|open\s*\(?\s*(?:my\s+)?\$?\w+\s*,\s*['"]<[^'"]*['"]\s*,\s*$q\b/;
    }
    return \%s;
}

my %helpers;
{
    my @pm;
    find( { no_chdir => 1, wanted => sub { push @pm, $File::Find::name if -f $_ && /\.pm\z/ } }, "$root/t/lib" );
    for my $pm ( sort @pm ) {
        ( my $mod = substr $pm, length("$root/t/lib/") ) =~ s{\.pm\z}{};
        $mod =~ s{/}{::}g;
        open my $fh, '<', $pm or die "$pm: $!";
        my $src = do { local $/; <$fh> };
        close $fh;
        $helpers{$mod} = signals($src);
    }
}

my %row;
for my $p (@files) {
    my ($dir) = $p =~ m{^t/([^/]+)/};
    open my $fh, '<', "$root/$p" or die "$p: $!";
    my $src = do { local $/; <$fh> };
    close $fh;
    my $s = signals( $src, \%helpers );
    my $sig = join( ',', grep { $s->{$_} } qw(lazysite inproc private srcread spawn http cgi_env cgi_prog) );
    $sig ||= 'none';
    my ( $class, $reason );
    if ( $p =~ m{^t/journey/} ) {
        ( $class, $reason ) = ( 'journey', "t/journey: whole-cycle flow through the CGIs [$sig]" );
    } elsif ( $p =~ m{^t/smoke/} ) {
        ( $class, $reason ) = ( 'smoke', "t/smoke: starter pages and shipped programs as deployed [$sig]" );
    } elsif ( $p =~ m{^t/lint/} ) {
        ( $class, $reason ) = ( 'lint', "t/lint: static check over source, docs or tables [$sig]" );
    } elsif ( $s->{lazysite} || $s->{inproc} || $s->{private} || $s->{srcread} ) {
        my @w = grep { $s->{$_} } qw(lazysite inproc private srcread);
        my %why = (
            lazysite => 'uses/requires Lazysite::*',
            inproc   => 'loads engine source in process',
            private  => 'calls an underscore-private sub or patches a Lazysite:: symbol',
            srcread  => 'reads engine source text',
        );
        ( $class, $reason ) = ( 'white-box', join( '; ', map { $why{$_} } @w ) . " [$sig]" );
    } elsif ( $s->{spawn} || $s->{http} ) {
        my $via = $s->{http} ? 'HTTP/harness' : $s->{cgi_prog} || $s->{cgi_env} ? 'CGI/CLI as a child process' : 'a child process';
        ( $class, $reason ) = ( 'black-box', "drives $via only [$sig]" );
    } else {
        ( $class, $reason ) = ( 'unclassified', "no spawn, HTTP or white-box signal [$sig]" );
    }
    $row{$p} = [ $class, 'mechanical', $reason ];
}

# Hand-judged rows win.
my $judged = "$FindBin::Bin/test-classification-judged.tsv";
if ( -f $judged ) {
    open my $jf, '<', $judged or die "$judged: $!";
    while (<$jf>) {
        chomp;
        next if /^#/ || !length;
        my ( $p, $c, $r ) = split /\t/, $_, 3;
        die "judged row for a file not under t/: $p\n" unless exists $row{$p};
        die "bad class for $p: $c\n" unless $c =~ /\A(?:journey|smoke|black-box|white-box|lint)\z/;
        $row{$p} = [ $c, 'judged', $r ];
    }
    close $jf;
}

open my $of, '>', $out or die "$out: $!";
print $of "# path\tclass\tbasis\treason\n";
for my $p ( sort keys %row ) {
    my ( $c, $b, $r ) = @{ $row{$p} };
    $r =~ s/[\t\n]/ /g;
    print $of join( "\t", $p, $c, $b, $r ), "\n";
}
close $of;

# Summary to stdout.
my ( %by, %dir );
for my $p ( keys %row ) {
    my ($d) = $p =~ m{^(t/[^/]+?)(?:/|\.t\z)};
    ( my $d2 = $p ) =~ s{/[^/]+\z}{};
    $by{ $row{$p}[0] }++;
    $dir{$d2}{ $row{$p}[0] }++;
}
my @cl = qw(journey smoke black-box white-box lint unclassified);
printf "%-28s %s\n", 'directory', join( ' ', map { sprintf '%12s', $_ } @cl, 'total' );
for my $d ( sort keys %dir ) {
    my $t = 0;
    $t += $dir{$d}{$_} // 0 for @cl;
    printf "%-28s %s\n", $d, join( ' ', ( map { sprintf '%12d', $dir{$d}{$_} // 0 } @cl ), sprintf( '%12d', $t ) );
}
printf "%-28s %s\n", 'TOTAL', join( ' ', ( map { sprintf '%12d', $by{$_} // 0 } @cl ), sprintf( '%12d', scalar keys %row ) );
