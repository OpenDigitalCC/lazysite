#!/usr/bin/perl
# n986: Lazysite::Timing::register_phases accepts a phase name of lower-case
# letters, digits and '-', 1 to 32 characters. Lazysite::AccessLog::record keeps
# a `tm` object only when every key fits its own pattern, so the two must agree:
# a registered name with a digit must not make the line silently drop its phases.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use File::Temp qw(tempdir);
use JSON::PP ();
use Lazysite::AccessLog ();

my $dir = tempdir( CLEANUP => 1 );

sub last_line {
    opendir my $dh, "$dir/logs" or return undef;
    my ($f) = grep { /^access-\d{8}\.jsonl\z/ } readdir $dh;
    closedir $dh;
    return undef unless defined $f;
    open my $fh, '<', "$dir/logs/$f" or return undef;
    my @l = <$fh>;
    close $fh;
    return JSON::PP::decode_json( $l[-1] );
}

my $name32 = 'a' x 30 . '-9';
my %cases  = (
    'a digit in a registered name' => '{"call":1.5,"step2":0.25}',
    'a 32-character name'          => qq({"call":1.5,"$name32":0.25}),
    'the Odoo phases'              => '{"plan":1,"plan-store":0.5,"prune":0.1,"approve":0.9,"apply":1.2}',
);
for my $what ( sort keys %cases ) {
    ok( Lazysite::AccessLog::record( dir => $dir, path => '/x', status => 200, channel => 'odoo', ms => 3, tm => $cases{$what} ),
        "$what: a line is written" );
    my $j = last_line();
    is_deeply( $j && $j->{tm}, JSON::PP::decode_json( $cases{$what} ), "$what: the line keeps its phases" );
}

# What the hook refuses, the line refuses too: no tm, but the line is still written.
ok( Lazysite::AccessLog::record( dir => $dir, path => '/x', status => 200, channel => 'odoo', tm => '{"Upper":1}' ),
    'a name the hook refuses: the line is written' );
ok( !exists last_line()->{tm}, 'a name the hook refuses: the line has no tm' );
ok( Lazysite::AccessLog::record( dir => $dir, path => '/x', status => 200, channel => 'odoo', tm => '{"' . 'a' x 33 . '":1}' ),
    'a 33-character name: the line is written' );
ok( !exists last_line()->{tm}, 'a 33-character name: the line has no tm' );

done_testing();
