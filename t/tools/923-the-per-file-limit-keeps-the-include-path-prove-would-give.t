#!/usr/bin/perl
# n984: `prove --exec tools/test-file-limit.sh` must give a test file the @INC that prove's own
# switches would. With --exec prove runs the program with the file name alone and drops its `-l`
# and `-I DIR`; a test that relies on them (no `use lib` of its own) died with "Can't locate
# Scratch/Mod.pm in @INC" (exit 2) in every runner - t/tools/60's stub `02-needs-lib.t` was the
# first. The build machine's own `prove -lr` does not use --exec, so it never showed.
#
# Proved with scratch tests run through the real wrapper, the way the runners run it:
#   - relying only on `-l` (lib/ loaded by name), also after the test changes directory;
#   - relying only on `-I extra`, through tools/heavy-run.sh (which hands prove's -I to the
#     wrapper) and through HARNESS_PERL_SWITCHES (the documented way for a direct prove).
#
# Sabotage: remove the `-I$PWD/lib` lines from tools/test-file-limit.sh and the `-l` cases
# fail; remove the -I loop from tools/heavy-run.sh and the `-I extra` case through it fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd qw(getcwd);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $wrap = "$root/tools/test-file-limit.sh";
my $run  = "$root/tools/heavy-run.sh";
ok( -x $wrap, 'tools/test-file-limit.sh exists and is executable' )
    or TestHelper::cannot_run('no wrapper');

my $d = tempdir( CLEANUP => 1 );
make_path( "$d/lib/Scratch", "$d/extra/Other", "$d/t" );
sub put {
    my ( $path, $body ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $body;
    close $fh;
    chmod 0755, $path;
}
put( "$d/lib/Scratch/Mod.pm",  "package Scratch::Mod;\nsub name { 'from lib' }\n1;\n" );
put( "$d/extra/Other/Mod.pm",  "package Other::Mod;\nsub name { 'from extra' }\n1;\n" );
put( "$d/t/needs-l.t",
    "#!/usr/bin/perl\nuse strict; use warnings; use Test::More tests => 1;\n"
  . "use Scratch::Mod;\nis( Scratch::Mod::name(), 'from lib', 'loaded through -l' );\n" );
# Changes directory before it loads the module: only an absolute lib path survives.
put( "$d/t/needs-l-after-chdir.t",
    "#!/usr/bin/perl\nuse strict; use warnings; use Test::More tests => 1;\n"
  . "chdir '/' or die; require Scratch::Mod;\nis( Scratch::Mod::name(), 'from lib', 'loaded after chdir' );\n" );
put( "$d/t/needs-i.t",
    "#!/usr/bin/perl\nuse strict; use warnings; use Test::More tests => 1;\n"
  . "use Other::Mod;\nis( Other::Mod::name(), 'from extra', 'loaded through -I' );\n" );

# prove runs in the scratch tree, as a runner runs in its checkout.
sub in_scratch {
    my ($argv) = @_;
    my $cwd = getcwd();
    chdir $d or die "chdir $d: $!";
    my $r = run_child( $argv, stderr => 'merge', timeout => 60 );
    chdir $cwd or die "chdir $cwd: $!";
    return $r;
}

local $ENV{LAZYSITE_SUITE_CPUS} = '';
delete local $ENV{HARNESS_PERL_SWITCHES};
delete local $ENV{PERL5LIB};
delete local $ENV{PERL5OPT};

# The control: the file really does fail without any help, so a pass below is the fix's.
{
    my $r = in_scratch( [ 'prove', 't/needs-l.t' ] );
    isnt( $r->{status} >> 8, 0, 'control: the file fails when nothing gives it lib/' );
    like( $r->{out}, qr/Can't locate Scratch\/Mod\.pm/, 'control: for the reason in the fault' );
}

# -l through the wrapper, directly.
{
    my $r = in_scratch( [ 'prove', '-l', '--exec', $wrap, 't/needs-l.t', 't/needs-l-after-chdir.t' ] );
    is( $r->{status} >> 8, 0, 'prove -l --exec test-file-limit.sh: a test that relies on -l passes' )
        or diag( $r->{out} );
    like( $r->{out}, qr/Result: PASS/, 'and prove says so' );
}

# -l through heavy-run.sh, as the Makefile runs it.
{
    my $r = in_scratch( [ 'bash', $run, 'prove', '-lr', 't/needs-l.t' ] );
    like( $r->{out}, qr/needs-l\.t \.+ ok/, 'heavy-run.sh prove -lr: the -l test passes' )
        or diag( $r->{out} );
}

# -I DIR through heavy-run.sh, in both spellings.
for my $spell ( [ '-I', 'extra' ], ['-Iextra'], [ '-I', "$d/extra" ] ) {
    my $r = in_scratch( [ 'bash', $run, 'prove', @$spell, 't/needs-i.t' ] );
    is( $r->{status} >> 8, 0, "heavy-run.sh prove @$spell: a test that relies on -I passes" )
        or diag( $r->{out} );
}

# -I DIR from a direct prove: the dir goes in HARNESS_PERL_SWITCHES, which the wrapper forwards.
{
    local $ENV{HARNESS_PERL_SWITCHES} = "-I$d/extra";
    my $r = in_scratch( [ 'prove', '--exec', $wrap, 't/needs-i.t' ] );
    is( $r->{status} >> 8, 0, 'HARNESS_PERL_SWITCHES=-I/abs/dir reaches the test through the wrapper' )
        or diag( $r->{out} );
}

done_testing();
