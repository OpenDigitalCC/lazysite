#!/usr/bin/perl
# SM1643: a synthetic first-party visitor log of the shape the testing report
# described (written for this filing; the shape was read from the tester's own
# generator, which is not copied):
#
#   genlog.pl --dir LOGDIR --days N --lines N [--tokens N] [--paths N]
#             [--host H] [--accounts N] [--account-every N] [--end-days-ago N]
#
# LINES lines in each of DAYS UTC days, as access-YYYYMMDD.jsonl, ending
# --end-days-ago days before today (default 1, so "the 20 days before today").
# Fields: t p s ch h ms ua v b, and u on every --account-every th line when
# --accounts is given. 2% of lines are 404, three user agents, TOKENS distinct
# visitor tokens a day (a token is salted per day, so a token never repeats on
# another day), PATHS paths.
#
# Deterministic: the same arguments write the same bytes, so two runs of
# different code read the same log. Run it on the lab VM for a large log; on
# ai-dev only for a fixture of a few thousand lines.
use strict;
use warnings;

my %o = ( days => 20, lines => 100_000, tokens => 20_000, paths => 500, host => 'example.test',
    accounts => 0, 'account-every' => 40, 'end-days-ago' => 1 );
while (@ARGV) {
    my $k = shift @ARGV;
    $k =~ s/\A--// or die "usage: genlog.pl --dir D [--days N] [--lines N] ...\n";
    exists $o{$k} || $k eq 'dir' or die "unknown option --$k\n";
    $o{$k} = shift @ARGV;
}
-d ( $o{dir} // '' ) or die "genlog: --dir must name an existing directory\n";

my $today = int( time / 86400 ) * 86400;
my @ua = (
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36',
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0',
);
my ( $total, $bytes ) = ( 0, 0 );
for my $n ( reverse 0 .. $o{days} - 1 ) {
    my $ago   = $o{'end-days-ago'} + $n;
    my $start = $today - $ago * 86400;
    my @t     = gmtime $start;
    my $file  = sprintf '%s/access-%04d%02d%02d.jsonl', $o{dir}, $t[5] + 1900, $t[4] + 1, $t[3];
    open my $fh, '>', $file or die "$file: $!\n";
    for my $i ( 0 .. $o{lines} - 1 ) {
        my $ts   = $start + int( $i * 86400 / $o{lines} );
        my $s    = ( $i % 50 == 7 ) ? 404 : 200;
        my $acct = '';
        if ( $o{accounts} && $i % $o{'account-every'} == 3 ) {
            $acct = sprintf ',"u":"acct-%d"', ( $i * 31 + $n ) % $o{accounts};
        }
        my $l = sprintf
            qq({"t":%d,"p":"/page-%d","s":%d,"ch":"page","h":"%s","ms":%.2f,"ua":"%s","v":"%016x","b":%d%s}\n),
            $ts, ( $i * 7919 ) % $o{paths}, $s, $o{host}, 3 + ( $i % 40 ), $ua[ $i % 3 ],
            ( $ago * 1000003 + ( $i * 104729 ) % $o{tokens} ), 2000 + ( $i % 9000 ), $acct;
        print {$fh} $l;
        $bytes += length $l;
    }
    close $fh or die "$file: $!\n";
    $total += $o{lines};
}
printf "wrote %d lines, %d bytes, in %d files under %s\n", $total, $bytes, $o{days}, $o{dir};
