#!/usr/bin/perl
# n957 / SM1540 step 1: THE CLI'S REGISTRY READER AND WRITER CARRY pool=.
#
# `pool=on|off` is the Hestia flows' own registry key (the tarball deploy's `--pool`; absent = unset).
# The CLI's reader dropped it and its writer never wrote it, so a deb tool that went through the CLI
# lost an operator's opt-out. The registry subs are read out of the CLI source (the file dispatches on
# load) and run against a temp registry.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Basename qw(basename dirname);
use Cwd qw(abs_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $ROOT = repo_root();
my $T    = site_tempdir();

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }
sub spit  { my ( $p, $b ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; return }

my ($code) = slurp("$ROOT/tools/lazysite-cli.pl") =~ /^(sub registry_dir \{.*?)^sub site_owner \{/ms;
ok( $code, 'found the registry subs' ) or TestHelper::cannot_run('the CLI changed shape');
{
    ## no critic
    eval "package CliRegistry; use File::Basename qw(basename dirname); use Cwd qw(abs_path);\n"
        . "my \$DEFAULT_REGISTRY_DIR = '/nonexistent/sites.d';\n$code\n1;" or die $@;
}

make_path( "$T/registry", "$T/doc" );
local $ENV{LAZYSITE_REGISTRY_DIR} = "$T/registry";

my %e = ( name => 'a.test', docroot => "$T/doc", cgibin => "$T/cgi", owner => 'u', channel => 'edge', policy => 'manual' );

subtest 'the writer carries pool= when given, and writes nothing for it otherwise' => sub {
    CliRegistry::registry_record(%e);
    is( slurp("$T/registry/a.test"), "docroot=$T/doc\ncgibin=$T/cgi\nowner=u\nchannel=edge\npolicy=manual\n",
        'no pool: the five lines, as before' );
    CliRegistry::registry_record( %e, name => 'b.test', pool => 'on' );
    like( slurp("$T/registry/b.test"), qr/^policy=manual\npool=on\n\z/m, 'pool=on follows the five' );
    CliRegistry::registry_record( %e, name => 'c.test', pool => 'off' );
    like( slurp("$T/registry/c.test"), qr/^pool=off\n\z/m, 'pool=off' );
    CliRegistry::registry_record( %e, name => 'd.test', pool => 'maybe' );
    unlike( slurp("$T/registry/d.test"), qr/pool/, 'a value that is neither is not written' );
};

subtest 'the reader keeps pool=' => sub {
    spit( "$T/registry/e.test", "docroot=$T/doc\ncgibin=$T/cgi\nowner=u\nchannel=beta\npolicy=auto\npool=off\n" );
    spit( "$T/registry/f.test", "docroot=$T/doc\npool=bogus\n" );
    my %by = map { $_->{name} => $_ } @{ CliRegistry::read_registry() };
    is( $by{'b.test'}{pool}, 'on',  'pool=on read back' );
    is( $by{'c.test'}{pool}, 'off', 'pool=off read back' );
    is( $by{'e.test'}{pool}, 'off', 'from a hand-written entry' );
    ok( !defined $by{'a.test'}{pool}, 'absent reads as unset' );
    ok( !defined $by{'f.test'}{pool}, 'a bad value reads as unset' );
    is( $by{'e.test'}{channel}, 'beta', 'the other keys are read as before' );
};

subtest 'a read and a write again loses nothing' => sub {
    my ($s) = grep { $_->{name} eq 'e.test' } @{ CliRegistry::read_registry() };
    my $before = slurp("$T/registry/e.test");
    CliRegistry::registry_record( %$s );
    is( slurp("$T/registry/e.test"), $before, 'the entry round-trips, pool= included' );
};

done_testing();
