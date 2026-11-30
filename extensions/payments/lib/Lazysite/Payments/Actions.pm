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

# SM1158 S6: ONE RUN OF THE HAND-OFF, on demand (the operator's button) and as the
# daemon's `payments-handoff` job runs it (Lazysite::Daemon::Jobs::payments_handoff
# reaches this function through the hook loader, so it runs only while the extension
# is on). The body is Lazysite::Payments::Handoff::run.
sub handoff_run {
    my ( $p, $ctx ) = @_;
    require Lazysite::Payments::Handoff;
    return Lazysite::Payments::Handoff::run( docroot => $ctx->{docroot}, now => $ctx->{now} );
}

# SM1158 S6 (ruling 338, with 328): WHAT THE SETTINGS OFFER THE POSTINGS FROM. The
# lists are Odoo's own, read through the site's pay.choices binding with the
# service login (ids and names, nothing chosen or ranked); lazysite keeps the
# selection in its own config. Nothing is selected for the site.
sub choices {
    my ( $p, $ctx ) = @_;
    my $lz = _lz($ctx);
    my ( $cfg, $why ) = _provider($lz);
    return { ok => 0, kind => 'payments-config', error => "the payments configuration is faulty: $why" } unless $cfg;
    return { ok => 0, kind => 'payments-config', error => 'payments_choices_binding is not set: name the Odoo binding that runs pay.choices' }
        unless defined $cfg->{payments_choices_binding};
    require Lazysite::Payments::Oom;
    my $r = Lazysite::Payments::Oom::choices( $ctx->{docroot}, $cfg->{payments_choices_binding},
        mode => 'authenticated', actor => ( $ctx->{user} // 'payments-settings' ), groups => [], caps => {}, host => ( $ctx->{host} // '' ) );
    return { ok => 0, kind => 'unavailable', error => 'Odoo did not answer the choices: ' . ( $r->{reason} // $r->{kind} ) } unless $r->{ok};
    return { ok => 1, journals => $r->{journals}, method_lines => $r->{method_lines}, providers => $r->{providers},
        providers_readable => ( $r->{providers} ? 1 : 0 ),
        ( defined $r->{providers_reason} ? ( providers_reason => $r->{providers_reason} ) : () ),
        selected => { map { $_ => $cfg->{$_} } grep { defined $cfg->{$_} } Lazysite::Payments::Config::posting_keys() } };
}

# Select the postings from what Odoo offers. The CHOSEN THING IS THE METHOD LINE: its
# `payment_provider_id` is the provider the payment is recorded under, so `provider_id`
# does not depend on reading providers (Odoo 18.0 lets only administrators read
# payment.provider, and the service login is not one). The journal must be the one the method
# line belongs to, and a line with no provider is refused by name. The three are written to
# payments.conf together, the rest of the file as it was.
sub postings_set {
    my ( $p, $ctx ) = @_;
    for my $f (qw(journal_id payment_method_line_id)) {
        return { ok => 0, kind => 'invalid', field => $f, error => "$f is a whole number" } unless defined $p->{$f} && !ref $p->{$f} && $p->{$f} =~ /\A[1-9][0-9]{0,8}\z/;
    }
    my $c = choices( {}, $ctx );
    return $c unless $c->{ok};
    my ($line) = grep { $_->{id} == $p->{payment_method_line_id} } @{ $c->{method_lines} };
    return { ok => 0, kind => 'invalid', field => 'payment_method_line_id', error => 'payment_method_line_id is not one Odoo offers' } unless $line;
    my $named = "payment method line $line->{id}" . ( length $line->{name} ? " ($line->{name})" : '' );
    return { ok => 0, kind => 'invalid', field => 'payment_method_line_id', error => "$named has no payment provider" } unless defined $line->{payment_provider_id};
    return { ok => 0, kind => 'invalid', field => 'journal_id', error => "journal_id is not one Odoo offers" } unless grep { $_->{id} == $p->{journal_id} } @{ $c->{journals} };
    return { ok => 0, kind => 'invalid', field => 'journal_id', error => "journal_id is not the journal of $named" }
        unless defined $line->{journal_id} && $line->{journal_id} == $p->{journal_id};
    $p = { %$p, provider_id => $line->{payment_provider_id} };
    my $lz   = _lz($ctx);
    my $file = Lazysite::Payments::Config::conf_file($lz);
    my %set = ( payments_provider_id => $p->{provider_id}, payments_journal_id => $p->{journal_id}, payments_payment_method_line_id => $p->{payment_method_line_id} );
    my @lines;
    if ( open my $fh, '<:utf8', $file ) { @lines = <$fh>; close $fh }
    elsif ( !$!{ENOENT} ) { return { ok => 0, kind => 'unavailable', error => 'the payments config exists and cannot be read' } }
    @lines = grep { my ($k) = /\A\s*([^\s:#]+)\s*:/; !( defined $k && exists $set{$k} ) } @lines;
    push @lines, "\n" if @lines && $lines[-1] !~ /\n\z/;
    push @lines, map { "$_: $set{$_}\n" } sort keys %set;
    require Lazysite::Util;
    my ( $ok, $werr ) = Lazysite::Util::write_private_atomic( $file, join( '', @lines ), 0660 );
    return { ok => 0, kind => 'unavailable', error => "the payments config cannot be written: $werr" } unless $ok;
    return { ok => 1, selected => {%set} };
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
