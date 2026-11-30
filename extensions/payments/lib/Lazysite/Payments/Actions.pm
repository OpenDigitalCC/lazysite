package Lazysite::Payments::Actions;

# SM1158 S1: THE PAYMENTS EXTENSION'S CONTROL-API ACTIONS, as core runs them
# (SM1369 X2: Lazysite::Extensions::Hooks::call_hook loads this module from the
# payload lib, only while the extension is on, and calls the function as
# function( \%params, \%ctx )).
#
# Three actions, all gated by manage_payments, none with an MCP twin: setting a
# credential, and reading where the money goes, is an operator's act (SM1158,
# "The extension and its configuration"). The secrets are set and cleared and
# NEVER read back: the status answers 1, 0 or null (cannot tell) per secret, and
# nothing else about it; no answer, log line or error carries a value.
use strict;
use warnings;
use Lazysite::Paths ();

sub _lz {
    my ($ctx) = @_;
    return Lazysite::Paths::lazysite_dir( $ctx->{docroot} );
}

# The provider the config names, or the first one when the config is faulty: the
# action still answers, with the fault named beside it, so an operator can set
# a secret before the config is right.
sub _provider {
    my ($lz) = @_;
    require Lazysite::Payments::Config;
    require Lazysite::Payments::Provider;
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    no warnings 'once'; # a single mention of the package's own table, read after its module is loaded
    my $id = $cfg ? $cfg->{payments_provider} : $Lazysite::Payments::Config::DEFAULT{payments_provider};
    my ($class) = Lazysite::Payments::Provider::class_for($id);
    return ( $cfg, $why, $id, $class );
}

sub status {
    my ( $p, $ctx ) = @_;
    my $lz = _lz($ctx);
    require Lazysite::Payments::Keys;
    my ( $cfg, $why, $id, $class ) = _provider($lz);
    my %out = ( ok => 1, provider => $id );
    if ($cfg) {
        $out{mode} = $cfg->{payments_mode};
        $out{config} = { map { $_ => $cfg->{$_} } grep { defined $cfg->{$_} } sort keys %$cfg };
    }
    else { $out{config} = { problem => $why } }
    return \%out unless $class;
    $out{has_secret} = {
        map {
            my $m = $_;
            ( $m => { map { ( $_ => Lazysite::Payments::Keys::has( $lz, $class, $m, $_ ) ) } Lazysite::Payments::Keys::kinds() } )
        } Lazysite::Payments::Keys::modes()
    };
    require Lazysite::Payments::Record;
    $out{last_webhook} = Lazysite::Payments::Record::last_webhooks($lz); # SM1158 S3: when a verified delivery last arrived, per mode
    $out{warning} = 'a secret file exists and cannot be read by this process - see the event log'
        if grep { !defined $_ } map { values %$_ } values %{ $out{has_secret} };
    return \%out;
}

sub _slot_params {
    my ($p)  = @_;
    my $mode = $p->{mode} // '';
    my $kind = $p->{kind} // '';
    return ( undef, { ok => 0, kind => 'invalid', field => 'mode', error => 'mode is test or live' } )
        unless $mode =~ /\A(?:test|live)\z/;
    return ( undef, { ok => 0, kind => 'invalid', field => 'kind', error => 'kind is secret or webhook' } )
        unless $kind =~ /\A(?:secret|webhook)\z/;
    return ( [ $mode, $kind ], undef );
}

sub secret_set {
    my ( $p,    $ctx ) = @_;
    my ( $slot, $bad ) = _slot_params($p);
    return $bad if $bad;
    my $lz = _lz($ctx);
    require Lazysite::Payments::Keys;
    my ( undef, undef, undef, $class ) = _provider($lz);
    return { ok => 0, kind => 'payments-config', error => 'the configured provider is not one this extension has' } unless $class;
    my ( $ok, $why ) = Lazysite::Payments::Keys::set( $lz, $class, @$slot, $p->{secret} );
    return { ok => 0, kind => 'invalid', field => 'secret', error => $why } unless $ok;
    return { ok => 1, mode => $slot->[0], secret_kind => $slot->[1], has_secret => 1 };
}

sub secret_clear {
    my ( $p,    $ctx ) = @_;
    my ( $slot, $bad ) = _slot_params($p);
    return $bad if $bad;
    my $lz = _lz($ctx);
    require Lazysite::Payments::Keys;
    my ( undef, undef, undef, $class ) = _provider($lz);
    return { ok => 0, kind => 'payments-config', error => 'the configured provider is not one this extension has' } unless $class;
    my ( $ok, $why ) = Lazysite::Payments::Keys::clear( $lz, $class, @$slot );
    return { ok => 0, error => $why } unless $ok;
    return { ok => 1, mode => $slot->[0], secret_kind => $slot->[1], has_secret => 0 };
}

1;
