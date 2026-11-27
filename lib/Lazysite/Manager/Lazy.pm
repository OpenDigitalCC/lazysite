package Lazysite::Manager::Lazy;

# n879 (SM1497): A DOOR LOADS A MANAGER MODULE WHEN AN ACTION THAT NEEDS IT RUNS.
#
# lazysite-manager-api.pl compiled thirty Manager modules (and Handlers) on every
# call, so a whoami paid for the theme installer, the backup writer and the
# domain checker. Perl's `use Module qw(names)` is compile-and-import at start-up;
# this is the same declaration with the compile deferred:
#
#     use Lazysite::Manager::Lazy
#         'Lazysite::Manager::Themes' => [qw(action_theme_list action_theme_activate)];
#
# Each named function is installed in the caller as a stub that requires the
# module on its first call, then jumps to the real function (and replaces the
# stub with it, so the next call is direct). The module's package also gets an
# AUTOLOAD, so a fully-qualified call (Lazysite::Manager::Data::action_data_table(...))
# loads it the same way. Call sites do not change.
#
# ONE THING NEEDS CARE, and it is what the load does around the require: the
# script sets package variables of these modules before dispatch
# ($Lazysite::Manager::Files::LOCK_DIR, ::DOCROOT, ::auth_user ...), and a module
# that declares `our $DOCROOT = '';` would reset one set before it was loaded. The
# values the script set are read off the package before the require and put back
# after it, so a module sees the same context whether it loaded early or late.
#
# `loaded()` and `declared()` are for the test that holds the table: every
# declared function must be found in its module (t/unit/manager).

use strict;
use warnings;

## no critic (TestingAndDebugging::ProhibitNoStrict, TestingAndDebugging::ProhibitProlongedStrictureOverride)
# The whole job is symbolic: naming a package's subs and variables by string.

my %DECLARED;    # module => [names]
my %LOADED;

sub import {
    my ( $class, @decl ) = @_;
    my $caller = caller;
    while (@decl) {
        my ( $mod, $names ) = splice @decl, 0, 2;
        die "Lazysite::Manager::Lazy: $mod needs a list of names\n" unless ref $names eq 'ARRAY';
        push @{ $DECLARED{$mod} }, @$names;
        no strict 'refs';
        for my $name (@$names) {
            my $stub = _stub( $mod, $name, $caller );
            *{"${caller}::$name"} = $stub;
        }
        _install_autoload($mod);
    }
}

sub _stub {
    my ( $mod, $name, $caller ) = @_;
    return sub {
        load($mod);
        no strict 'refs';
        my $real = \&{"${mod}::$name"};
        die "Lazysite::Manager::Lazy: $mod has no function $name\n" unless defined &$real;
        no warnings 'redefine';
        *{"${caller}::$name"} = $real;
        goto &$real;
    };
}

sub _install_autoload {
    my ($mod) = @_;
    no strict 'refs';
    return if defined &{"${mod}::AUTOLOAD"};
    *{"${mod}::AUTOLOAD"} = sub {
        our $AUTOLOAD;
        my $full   = $AUTOLOAD;
        my ($name) = $full =~ /::([^:]+)\z/;
        return if $name =~ /\A(?:DESTROY|import|unimport)\z/;
        load($mod);
        no strict 'refs';
        my $real = defined &{"${mod}::$name"} ? \&{"${mod}::$name"} : undef;
        die "Undefined subroutine &$full called\n" unless $real;
        goto &$real;
    };
}

# Require $mod once, keeping what the script set on its package - and on the package of every
# other declared module this require pulls in: a module that `use`s another one loads it
# straight away, not through here, and its own `our $DOCROOT = '';` would otherwise reset
# what the script set on that one before it was loaded.
sub load {
    my ($mod) = @_;
    return 1 if $LOADED{$mod};
    no strict 'refs';
    my %not_yet = map { $_ => 1 } grep { !$INC{ _file($_) } } keys %DECLARED;
    $not_yet{$mod} = 1;
    my %keep = map { $_ => { _snapshot($_) } } keys %not_yet;
    delete ${"${mod}::"}{AUTOLOAD}; # the stub goes: the module's own subs answer from here
    $LOADED{$mod} = 1;
    my $file = _file($mod);
    require $file;
    for my $m ( keys %not_yet ) {
        next unless $INC{ _file($m) };
        delete ${"${m}::"}{AUTOLOAD} if $m ne $mod;
        $LOADED{$m} = 1;
        _restore( $m, %{ $keep{$m} } );
    }
    return 1;
}

sub _file {
    my ($mod) = @_;
    ( my $file = "$mod.pm" ) =~ s{::}{/}g;
    return $file;
}

sub _snapshot {
    my ($mod) = @_;
    no strict 'refs';
    my %keep;
    for my $sym ( keys %{"${mod}::"} ) {
        next if $sym eq 'AUTOLOAD' || $sym =~ /\A(?:BEGIN|ISA|EXPORT|EXPORT_OK|VERSION)\z/ || $sym =~ /::\z/;
        my $glob = \*{"${mod}::$sym"};
        $keep{$sym}{scalar} = ${ *$glob{SCALAR} }   if defined ${ *$glob{SCALAR} };
        $keep{$sym}{array} = [ @{ *$glob{ARRAY} } ] if *$glob{ARRAY} && @{ *$glob{ARRAY} };
        $keep{$sym}{hash}  = { %{ *$glob{HASH} } }  if *$glob{HASH}  && %{ *$glob{HASH} };
        delete $keep{$sym} unless %{ $keep{$sym} || {} };
    }
    return %keep;
}

sub _restore {
    my ( $mod, %keep ) = @_;
    no strict 'refs';
    for my $sym ( keys %keep ) {
        my $k = $keep{$sym};
        ${"${mod}::$sym"} = $k->{scalar}     if exists $k->{scalar};
        @{"${mod}::$sym"} = @{ $k->{array} } if exists $k->{array};
        %{"${mod}::$sym"} = %{ $k->{hash} }  if exists $k->{hash};
    }
}

sub declared { return map { $_ => [ @{ $DECLARED{$_} } ] } keys %DECLARED }
sub loaded {
    my @m = sort grep { $LOADED{$_} } keys %LOADED;
    return @m;
}

1;
