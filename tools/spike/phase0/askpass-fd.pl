#!/usr/bin/perl
# Phase 0 isolation spike: the stand-in for core's `askpass-fd` helper
# (MODULE-SPEC 9.5, credential channel). git calls it with a prompt; it answers
# from the program's descriptor 3, a pipe the exec service filled and closed.
# Descriptor 3 carries two tagged lines, "U:<user name>" then "P:<secret>".
# The helper also records, without the value, whether the secret is visible in
# its own environment or in git's command line (the spec: never).
use strict;
use warnings;

my $prompt = $ARGV[0] // '';
my $want   = $prompt =~ /^Username/i ? 'U' : $prompt =~ /^Password/i ? 'P' : '';
exit 1 unless length $want;
open( my $in, '<&=', 3 ) or exit 1;

sub read_line {
    my $l = '';
    while ( sysread( $in, my $c, 1 ) ) {
        last if $c eq "\n";
        $l .= $c;
    }
    return $l;
}

my $value;
while (1) {
    my $l = read_line();
    last unless length $l;
    if ( $l =~ /^\Q$want\E:(.*)$/ ) { $value = $1; last; }
}
my $log = ( $ENV{HOME} // '/work' ) . '/.askpass.log';
my ( $env_leak, $argv_leak ) = ( 0, 0 );
if ( defined $value && $want eq 'P' && length $value ) {
    for my $v ( values %ENV ) { $env_leak = 1 if index( $v, $value ) >= 0; }
    if ( open( my $cl, '<', '/proc/' . getppid() . '/cmdline' ) ) {
        local $/;
        my $c = <$cl>;
        $argv_leak = 1 if defined $c && index( $c, $value ) >= 0;
        close $cl;
    }
}
if ( open( my $lg, '>>', $log ) ) {
    print {$lg} 'prompt=', ( $want eq 'U' ? 'Username' : 'Password' ), ' answered=', ( defined $value ? 1 : 0 ), " env_leak=$env_leak argv_leak=$argv_leak\n";
    close $lg;
}
exit 1 unless defined $value;
print "$value\n";
exit 0;
