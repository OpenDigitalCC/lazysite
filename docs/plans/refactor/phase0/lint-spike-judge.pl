#!/usr/bin/perl
# Phase 0 item 6, second step: judge each hit of lint-spike.pl a true or a false
# positive and say why. The rules below are the judgement written down; the
# hits were read by group (op, function or class) before the rules were fixed,
# and the sources of every group were read, not only the first line.
#
#   perl lint-spike-judge.pl hits.tsv > lint-spike-hits.tsv
#
# The judge assigns each verdict by rule, per group (the rules are the code below);
# the false-positive rate follows from those rules. A person read the sources of every
# group, and read every `name` hit's source line; see SPIKE-LINT.md.
#
# Verdicts:
#   TP  the hit finds code that does what the rule behind the op forbids, or
#       that the spec routes through a service (the reason names the rule and
#       the replacement)
#   FP  the hit refuses code that does nothing the rules aim to stop and for
#       which the spec names no replacement; the fix is an allowlist entry
# `unlisted` rows are not hits: they are reported with verdict NOTE.
use strict;
use warnings;

my %why_name = (
    open      => 'F-01 file open; use $ctx->storage or $ctx->fs',
    sysopen   => 'F-01 file open; use $ctx->storage',
    open_dir  => 'F-01 directory read; use $ctx->storage list',
    readdir   => 'F-01 directory read; use $ctx->storage list',
    unlink    => 'F-01 file removal; use $ctx->storage',
    rename    => 'F-01 file rename; use $ctx->storage (atomic write)',
    mkdir     => 'F-01 directory creation; use $ctx->storage',
    chmod     => 'F-01 permission change; core sets modes',
    utime     => 'F-01 timestamp change; use $ctx->storage',
    truncate  => 'F-01 file truncate; use $ctx->storage',
    stat      => 'F-01 stat; use $ctx->storage',
    glob      => 'F-01 glob; use $ctx->storage list',
    kill      => 'F-02 signal to a process; a program module or $ctx->exec',
    fork      => 'F-02 fork; a program module or $ctx->exec',
    exec      => 'F-02 exec; a program module or $ctx->exec',
);
my @ft = qw(ftrread ftrwrite ftrexec fteread ftewrite fteexec ftis ftsize ftmtime ftatime ftctime ftrowned fteowned ftzero ftsock ftchr ftblk ftfile ftdir ftpipe ftsuid ftsgid ftsvtx ftlink fttty fttext ftbinary);
$why_name{$_} = 'F-01 file test; use $ctx->storage exists or stat' for @ft;

print join( "\t", qw(file line op check detail verdict reason source) ), "\n";
my ( %n, %fp );
open my $fh, '<', $ARGV[0] or die "$ARGV[0]: $!";
while (<$fh>) {
    chomp;
    next if /^#/ || /^file\t/;
    my ( $file, $line, $op, $check, $detail, $src ) = split /\t/, $_, 6;
    my ( $v, $r ) = ( 'TP', '' );
    if ( $check eq 'name' ) {
        $r = $why_name{$op} // "refused op $op";
        if ( $op eq 'open' && $src =~ /open\s*\(?\s*(?:my\s+)?\$\w+\s*,\s*['"][<>+]+[^'"]*['"]\s*,\s*\\/ ) { $v = 'FP'; $r = 'open on an in-memory scalar: no file' }
    }
    elsif ( $check eq 'require' ) { $r = 'F-06 require of a non-constant name' }
    elsif ( $check eq 'entereval' ) { $r = 'F-06 string eval' }
    elsif ( $check eq 'env' ) { $r = 'F-04 %ENV; use $ctx->request or $ctx->config' }
    elsif ( $check eq 'stdin' ) { $r = 'F-01 read of STDIN; use the request body readers' }
    elsif ( $check eq 'unlisted' ) { $v = 'NOTE'; $r = "op $op is not on the 17.1 list" }
    elsif ( $check eq 'entersub' ) {
        if    ( $detail =~ /^Lazysite::Odoo(?:::|$)/ && $file =~ m{^extensions/payments/} ) { $r = 'F-08 call from the payments extension into the odoo extension, which is not core; use $ctx->service($id) of a declared service' }
        elsif ( $detail =~ /^Lazysite::/ )                       { $r = 'F-08 call into a core package; use a $ctx service' }
        elsif ( $detail =~ /^File::Path::/ )                     { $r = 'F-01 builds or removes directories; use $ctx->storage' }
        elsif ( $detail =~ /^Cwd::/ )                            { $r = 'F-01 resolves a path through the file system; use $ctx->fs' }
        elsif ( $detail eq 'Time::HiRes::sleep' )                { $r = 'F-16 sleep or busy wait; use a job or check_deadline' }
        elsif ( $detail eq 'Time::HiRes::time' )                 { $r = 'F-21 clock read; use $ctx->now (a lock-wait poll is also F-16)' }
        elsif ( $detail eq 'POSIX::_exit' )                      { $r = 'F-05 exit, and POSIX::_exit is outside the POSIX list of F-23' }
        elsif ( $detail =~ /^JSON::PP::/ )                       { $r = 'F-23 JSON::PP is not allowed; use Lazysite::Module::API json_encode, json_decode, json_true, json_false' }
        elsif ( $detail eq 'Digest::SHA::hmac_sha256_hex' )      { $r = 'F-23 and D33: keyed hashing goes through $ctx->crypto' }
        elsif ( $detail =~ /^File::Basename::/ )                 { ( $v, $r ) = ( 'FP', 'pure string function not on the F-23 list; the spec names no replacement' ) }
        elsif ( $detail eq 'Digest::SHA::sha256' )               { ( $v, $r ) = ( 'FP', 'pure hash (raw digest) not on the F-23 Digest::SHA list, which has only the hex and base64 forms' ) }
        else                                                     { $r = 'F-23 function outside the allowlists' }
    }
    elsif ( $check eq 'method' ) {
        if    ( $detail =~ /^JSON::PP->/ )                       { $r = 'F-23 and F-07 JSON::PP is not allowed; use Lazysite::Module::API json_encode and json_decode' }
        elsif ( $detail =~ /^version->/ )                        { ( $v, $r ) = ( 'FP', 'version->parse is pure and not on the F-23 list; the spec names no replacement' ) }
        elsif ( $detail =~ /^(?:LWP::UserAgent|HTTP::Request)->/ ) { $r = 'F-03 own HTTP client; use $ctx->http' }
        elsif ( $detail =~ /^IO::Select->/ )                     { $r = 'F-03 socket multiplexing; io_deps in an isolated module' }
        elsif ( $detail =~ /->can$/ )                            { $r = 'F-07 ->can on a class, and the class is outside the allowlist' }
        elsif ( $detail =~ /^Odoo::/ )                           { $r = 'F-07 and F-23 call into the OOM library, which needs a reviewed deps.perl entry' }
        else                                                     { $r = 'F-07 method call on a constant class outside the allowlist' }
    }
    else { $r = "check $check" }
    $n{$v}++;
    $fp{"$check:$detail"}++ if $v eq 'FP';
    $src =~ s/\t/ /g;
    print join( "\t", $file, $line, $op, $check, $detail, $v, $r, $src ), "\n";
}
close $fh;
print STDERR join( ' ', map { "$_=$n{$_}" } sort keys %n ), "\n";
