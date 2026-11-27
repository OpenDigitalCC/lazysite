#!/usr/bin/perl
# n879 (SM1497): the manager API and MCP declare their Manager modules lazily
# (Lazysite::Manager::Lazy). Held here:
#   1. start-up loads none of them (the 30-module compile the filing measured);
#   2. EVERY name a script declares is in its module, and every fully-qualified
#      call the scripts make (Lazysite::Manager::X::fn) finds fn in X - so no
#      action can reach a stub that dies;
#   3. the loader's own contract: the first call loads and runs, a fully-qualified call
#      loads too, and an unknown function is an "Undefined subroutine", as before;
#   4. every package variable either script sets on a lazy module before it loads is
#      declared there as `our $x;` or `our $x //= default;`, never `our $x = default;`,
#      which would reset what the script set (the loader cannot see who loaded a module).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child site_tempdir);

my $root = repo_root();

# --- 1 and 2, in a child so the scripts' own start-up is what is measured ------
my $dr = site_tempdir();
mkdir "$dr/lazysite";
mkdir "$dr/probe";
my $probe = "$dr/probe/N879Probe.pm";
open my $pf, '>', $probe or die $!;
print {$pf} <<'PERL';
package N879Probe;
use strict; use warnings;
# Runs once the script has compiled (perl -c): what did start-up load, and is every declaration real?
CHECK {
    my %decl = Lazysite::Manager::Lazy::declared();
    my @early = grep { $INC{ ( s{::}{/}gr ) . '.pm' } } grep { $_ ne 'Lazysite::Manager::Common' } keys %decl;
    print "EARLY ", join( ',', sort @early ), "\n";
    my @missing;
    for my $mod ( sort keys %decl ) {
        ( my $f = "$mod.pm" ) =~ s{::}{/}g;
        require $f;
        no strict 'refs';
        for my $n ( @{ $decl{$mod} } ) { push @missing, "$mod\::$n" unless defined &{"${mod}::$n"} }
    }
    print "MISSING ", join( ',', @missing ), "\n";
    print "DECLARED ", scalar( keys %decl ), "\n";
    # a name the script calls as an action or a dispatcher must be a function it has or declared
    open my $sf, '<', $0 or die "$0: $!";
    my $src = do { local $/; <$sf> };
    my %seen;
    my @undeclared = grep { !$seen{$_}++ && !defined &{"main::$_"} } $src =~ /(?<![\w:>$\&])((?:action|dispatch)_\w+)\s*\(/g;
    print "UNDECLARED ", join( ',', @undeclared ), "\n";
}
1;
PERL
close $pf;

for my $script (qw(lazysite-manager-api.pl lazysite-mcp.pl)) {
    local $ENV{DOCUMENT_ROOT} = $dr;
    my $r = run_child( [ $^X, "-I$root/lib", "-I$dr/probe", '-MN879Probe', '-c', "$root/$script" ], stderr => 'merge' );
    my $out = $r->{out};
    like( $out, qr/^DECLARED (\d+)$/m, "$script: loaded and declared its modules" );
    my ($early) = $out =~ /^EARLY (.*)$/m;
    is( $early // '?', '', "$script: start-up loads no lazy module" ) or diag $out;
    my ($missing) = $out =~ /^MISSING (.*)$/m;
    is( $missing // '?', '', "$script: every declared name is in its module" ) or diag $out;
    my ($undeclared) = $out =~ /^UNDECLARED (.*)$/m;
    is( $undeclared // '?', '', "$script: every action or dispatch function it calls is declared" ) or diag $out;

    # every fully-qualified call: Lazysite::(Manager::X|Handlers)::fn(
    open my $sf, '<', "$root/$script" or die $!;
    my $src = do { local $/; <$sf> };
    close $sf;
    my %call;
    $call{ $1 }{ $2 } = 1 while $src =~ /\b(Lazysite::(?:Manager::\w+|Handlers))::([A-Za-z_]\w*)\s*\(/g;
    my $chk = "$dr/chk.pl";
    open my $cf, '>', $chk or die $!;
    print {$cf} "use strict; use warnings;\n";
    for my $m ( sort keys %call ) {
        ( my $f = "$m.pm" ) =~ s{::}{/}g;
        print {$cf} "require '$f';\n";
        print {$cf} "no strict 'refs'; print \"NOFN $m\\::$_\\n\" unless defined &{'$m\::$_'};\n" for sort keys %{ $call{$m} };
    }
    close $cf;
    local $ENV{DOCUMENT_ROOT} = $dr;
    my $c = run_child( [ $^X, "-I$root/lib", $chk ], stderr => 'merge' );
    unlike( $c->{out}, qr/NOFN|Can't locate|syntax error/, "$script: every fully-qualified call finds its function" ) or diag $c->{out};
}

# --- 3, the loader itself -----------------------------------------------------
{
    my $lib = "$dr/lib/Fake/Lazy";
    require File::Path;
    File::Path::make_path($lib);
    open my $mf, '>', "$lib/Mod.pm" or die $!;
    print {$mf} "package Fake::Lazy::Mod;\nuse strict; use warnings;\nour \$DOCROOT //= '';\nour \$KEEP //= 'module-default';\nour \@LIST;\nsub hello { return 'hello ' . \$DOCROOT . ' ' . \$KEEP . ' ' . scalar(\@LIST) }\nsub other { 'other' }\n1;\n";
    close $mf;
    unshift @INC, "$dr/lib";
    require Lazysite::Manager::Lazy;
    package Fake::Caller;
    no warnings 'once';
    Lazysite::Manager::Lazy->import( 'Fake::Lazy::Mod' => [qw(hello)] );
    $Fake::Lazy::Mod::DOCROOT = '/the/site';
    @Fake::Lazy::Mod::LIST    = ( 'a', 'b' );
    package main;
    ok( !$INC{'Fake/Lazy/Mod.pm'}, 'declared, not loaded' );
    is( Fake::Caller::hello(), 'hello /the/site module-default 2', 'the first call loads it; what the script set survives the module\'s own default' );
    ok( $INC{'Fake/Lazy/Mod.pm'}, 'loaded by the call' );
    is( Fake::Lazy::Mod::other(), 'other', 'and the rest of the package answers' );
    ok( !Fake::Lazy::Mod->can('AUTOLOAD'), 'the stub is gone once the module has loaded' );
    ok( !eval { Fake::Lazy::Mod::nothing_here(); 1 } && $@ =~ /Undefined subroutine/, 'an unknown function is still undefined' );

    open $mf, '>', "$lib/Mod2.pm" or die $!;
    print {$mf} "package Fake::Lazy::Mod2;\nsub fq { 'fq-ok' }\n1;\n";
    close $mf;
    Lazysite::Manager::Lazy->import( 'Fake::Lazy::Mod2' => [] );
    is( Fake::Lazy::Mod2::fq(), 'fq-ok', 'a fully-qualified call loads the module as well' );

    # A module that `use`s another declared module loads it straight away, not through the
    # stub: what the script set on the second must survive that load too.
    open $mf, '>', "$lib/Outer.pm" or die $!;
    print {$mf} "package Fake::Lazy::Outer;\nuse strict; use warnings;\nuse Fake::Lazy::Inner ();\nsub ask { Fake::Lazy::Inner::root() }\n1;\n";
    close $mf;
    open $mf, '>', "$lib/Inner.pm" or die $!;
    print {$mf} "package Fake::Lazy::Inner;\nuse strict; use warnings;\nour \$DOCROOT //= '';\nsub root { \$DOCROOT }\n1;\n";
    close $mf;
    {
        package Fake::Caller2;
        no warnings 'once';
        Lazysite::Manager::Lazy->import( 'Fake::Lazy::Outer' => [qw(ask)], 'Fake::Lazy::Inner' => [] );
        $Fake::Lazy::Inner::DOCROOT = '/inner/site';
    }
    is( Fake::Caller2::ask(), '/inner/site', 'a declared module loaded by another keeps what the script set on it' );
}

# --- 4. no module resets what a script set on it before it loaded --------------
for my $script (qw(lazysite-manager-api.pl lazysite-mcp.pl)) {
    open my $sf, '<', "$root/$script" or die $!;
    my $src = do { local $/; <$sf> };
    close $sf;
    my %set;
    $set{"$2 $1$3"} = 1 while $src =~ /([\$])(Lazysite::(?:Manager::\w+|Handlers))::(\w+)\s*=[^=~]/g;
    ok( scalar keys %set, "$script sets package variables of lazy modules ("
            . scalar( keys %set ) . ')' );
    my @resets;
    for my $k ( sort keys %set ) {
        my ( $mod, $v ) = split ' ', $k;
        next if $mod eq 'Lazysite::Manager::Common';    # loaded at start-up, before the assignments
        ( my $mf = "$root/lib/$mod.pm" ) =~ s{::}{/}g;
        $mf =~ s{/lib/Lazysite/Manager/Lazysite}{/lib/Lazysite} if 0;
        ( my $rel = "lib/$mod.pm" ) =~ s{::}{/}g;
        open my $fh, '<', "$root/$rel" or next;
        my $text = do { local $/; <$fh> };
        close $fh;
        ( my $bare = $v ) =~ s/\A.//;
        push @resets, "$rel: our \$$bare = ... resets what $script set"
            if $text =~ /^our\s+\$\Q$bare\E\s*=(?!=)/m;
    }
    is_deeply( \@resets, [], "$script: no lazy module resets a variable the script sets" );
}

done_testing;
