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

# SM1158 S7: THE OPERATOR'S VIEW OF THE PAYMENTS, read-only, under manage_payments. No secret, no
# order token, no event body, no customer detail: an attempt is shown as the operator needs it to
# find a payment in the provider's dashboard and in Odoo (its ids, its order, its amount) and to
# see why Odoo has not been told of it.
#
#   payments-list   the attempts by state, the hand-off's failures, the flags and the last
#                   webhook seen per mode, and a filtered, paged list of attempts
#   payments-calls  the call record: the provider's events, the calls the start made and the
#                   hand-off's own, newest first, filtered
our @STATES    = qw(started open paid processing failed expired refused);
our @HANDOFFS  = qw(pending done failed flagged);
our $LIST_MAX  = 200;
our $CALLS_MAX = 500;

# What of an attempt the operator is shown: named, copied one by one, so a field added to the
# record later (its `access_token`, its `actor`, its events) is never shown by accident.
sub _view {
    my ( $att, $now ) = @_;
    my $h = ref $att->{handoff} eq 'HASH' ? $att->{handoff} : undef;
    return {
        ( map { defined $att->{$_} && !ref $att->{$_} ? ( $_ => $att->{$_} ) : () } qw(id order_ref order_version state mode provider amount currency created updated payment_id session_id) ),
        flags => [ grep { !ref $_ } @{ ref $att->{flags} eq 'ARRAY' ? $att->{flags} : [] } ],
        ( ref $att->{refund} eq 'HASH' && defined $att->{refund}{state} ? ( refund => $att->{refund}{state} ) : () ),
        ( $h ? ( handoff => { map { defined $h->{$_} && !ref $h->{$_} ? ( $_ => $h->{$_} ) : () } qw(state attempts reason last kind setting message since at next posted post_gave_up config_gave_up notified) } ) : () ),
        late => Lazysite::Payments::Record::handoff_late( $att, $now ) ? 1 : 0,

# SM1480: the stock check at paid, named field by field (never the token, which is not in it)
        ( $h && ref $h->{confirm} eq 'HASH' ? ( confirm => _confirm_view( $h->{confirm} ) ) : () ),
    };
}

sub _confirm_view {
    my ($c) = @_;
    my %v = map { defined $c->{$_} && !ref $c->{$_} ? ( $_ => $c->{$_} ) : () } qw(state kind reason setting message flagged already_flagged confirmed_now flag_note notified tries at next);
    $v{short} = [ map { { variant => $_->{variant}, short => $_->{short} } } grep { ref $_ eq 'HASH' } @{ $c->{short} } ] if ref $c->{short} eq 'ARRAY';
    return \%v;
}

sub _bad { my ( $field, $error ) = @_; return { ok => 0, kind => 'invalid', field => $field, error => $error } }

# A whole number in a range, or the default when none is given.
sub _num {
    my ( $v, $def, $max ) = @_;
    return $def  unless defined $v && length $v;
    return undef unless !ref $v    && $v =~ /\A[0-9]{1,9}\z/;
    return $v > $max ? $max : $v + 0;
}

sub list {
    my ( $p, $ctx ) = @_;
    my $lz  = _lz($ctx);
    my $now = $ctx->{now} // time;
    require Lazysite::Payments::Record;
    my $limit = _num( $p->{limit}, 50, $LIST_MAX ) // return _bad( 'limit', 'limit is a whole number' );
    my $offset = _num( $p->{offset}, 0, 1_000_000 ) // return _bad( 'offset', 'offset is a whole number' );
    $limit = 1 if $limit < 1;
    my %f;
    if ( defined $p->{state} && length $p->{state} ) {
        return _bad( 'state', 'state is one of ' . join( ', ', @STATES ) ) unless !ref $p->{state} && grep { $_ eq $p->{state} } @STATES;
        $f{state} = $p->{state};
    }
    if ( defined $p->{handoff} && length $p->{handoff} ) {
        return _bad( 'handoff', 'handoff is one of ' . join( ', ', @HANDOFFS, 'none', 'late' ) )
            unless !ref $p->{handoff} && grep { $_ eq $p->{handoff} } @HANDOFFS, 'none', 'late';
        $f{handoff} = $p->{handoff};
    }
    if ( defined $p->{flag} && length $p->{flag} ) {
        return _bad( 'flag', 'flag is a flag name, such as amount-mismatch' ) unless !ref $p->{flag} && $p->{flag} =~ /\A[a-z][a-z-]{0,31}\z/;
        $f{flag} = $p->{flag};
    }
    if ( defined $p->{order} && length $p->{order} ) {
        return _bad( 'order', 'order is an order reference' ) unless !ref $p->{order} && $p->{order} =~ /\A[\x21-\x7e]{1,128}\z/;
        $f{order} = $p->{order};
    }

    my ( $all, $unreadable ) = Lazysite::Payments::Record::all_attempts($lz);
    my ( %by_state, %by_handoff, %by_flag, @failures, $late );
    for my $att (@$all) {
        $by_state{ $att->{state} // 'unknown' }++;
        my $h = ref $att->{handoff} eq 'HASH' ? $att->{handoff}{state} : undef;
        $by_handoff{$h}++ if defined $h;
        $by_flag{$_}++ for grep { !ref $_ } @{ ref $att->{flags} eq 'ARRAY' ? $att->{flags} : [] };
        my $is_late = Lazysite::Payments::Record::handoff_late( $att, $now );
        $late++ if $is_late;
        push @failures, $att if defined $h && ( $h eq 'failed' || $h eq 'flagged' );
    }
    my $match = sub {
        my ($att) = @_;
        my $h = ref $att->{handoff} eq 'HASH' ? $att->{handoff}{state} : undef;
        return 0 if defined $f{state} && ( $att->{state} // '' ) ne $f{state};
        if ( defined $f{handoff} ) {
            return 0 if $f{handoff} eq 'none' ? defined $h : $f{handoff} eq 'late' ? !Lazysite::Payments::Record::handoff_late( $att, $now ) : ( $h // '' ) ne $f{handoff};
        }
        return 0 if defined $f{flag} && !grep { ( $_ // '' ) eq $f{flag} } @{ ref $att->{flags} eq 'ARRAY' ? $att->{flags} : [] };
        return 0 if defined $f{order} && ( $att->{order_ref} // '' ) ne $f{order};
        return 1;
    };
    my $newest = sub { ( $b->{created} // 0 ) <=> ( $a->{created} // 0 ) || ( $b->{id} // '' ) cmp( $a->{id} // '' ) };
    my @hit = sort $newest grep { $match->($_) } @$all;
    my @page = @hit > $offset ? @hit[ $offset .. ( $offset + $limit - 1 < $#hit ? $offset + $limit - 1 : $#hit ) ] : ();
    my @fail = sort { ( ( $a->{handoff}{since} // $a->{updated} // 0 ) <=> ( $b->{handoff}{since} // $b->{updated} // 0 ) ) || $a->{id} cmp $b->{id} } @failures;
    splice @fail, 50 if @fail > 50;
    return {
        ok => 1,
        counts => { total => scalar @$all, state => \%by_state, handoff => \%by_handoff, flags => \%by_flag, late => $late // 0 },
        failures     => [ map { _view( $_, $now ) } @fail ],
        last_webhook => Lazysite::Payments::Record::last_webhooks($lz),
        unreadable   => $unreadable,
        matched      => scalar @hit,
        limit        => $limit,
        offset       => $offset,
        filter       => {%f},
        attempts     => [ map { _view( $_, $now ) } @page ],
    };
}

sub calls {
    my ( $p, $ctx ) = @_;
    my $lz = _lz($ctx);
    require Lazysite::Payments::Record;
    my $limit = _num( $p->{limit}, 100, $CALLS_MAX ) // return _bad( 'limit', 'limit is a whole number' );
    $limit = 1 if $limit < 1;
    my %f;
    if ( defined $p->{attempt} && length $p->{attempt} ) {
        return _bad( 'attempt', 'attempt is an attempt id' ) unless Lazysite::Payments::Record::valid_id( $p->{attempt} );
        $f{attempt} = $p->{attempt};
    }
    for my $k (qw(kind outcome)) {
        next unless defined $p->{$k} && length $p->{$k};
        return _bad( $k, "$k is a short word, such as handoff" ) unless !ref $p->{$k} && $p->{$k} =~ /\A[A-Za-z0-9:_.-]{1,64}\z/;
        $f{$k} = $p->{$k};
    }
    my ( $rows, $why ) = Lazysite::Payments::Record::read_calls($lz);
    return { ok => 0, kind => 'unavailable', error => $why } unless $rows;
    my @hit = grep {
        my $r = $_;
        !grep { ( $r->{$_} // '' ) ne $f{$_} } keys %f
    } reverse @$rows;
    my $n = @hit;
    splice @hit, $limit if @hit > $limit;
    return { ok => 1, matched => $n, limit => $limit, filter => {%f}, calls => \@hit };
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

# SM1480 decision 5 (plan D3): STAFF MAKE A PAY LINK for a quotation. The answer carries the url once; the audit
# line, the call record and the log hold the order's name and the outcome, never the url or the token.
sub pay_link {
    my ( $p, $ctx ) = @_;
    my $order = $p->{order};
    return _bad( 'order', 'order is the quotation\'s name, such as S00042' ) unless defined $order && !ref $order && $order =~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
    my $site = $p->{website};
    return _bad( 'website', 'website is an Odoo website id' ) if defined $site && length $site && ( ref $site || $site !~ /\A[1-9][0-9]{0,8}\z/ );
    my $lz = _lz($ctx);
    my ( $cfg, $why ) = _provider($lz);
    return { ok => 0, kind => 'payments-config', error => "the payments configuration is faulty: $why" } unless $cfg;
    return { ok => 0, kind => 'payments-config', error => 'payments_link_binding is not set: name the Odoo binding that runs pay.link' }
        unless defined $cfg->{payments_link_binding};
    require Lazysite::Payments::Oom;
    my $r = Lazysite::Payments::Oom::pay_link( $ctx->{docroot}, $cfg->{payments_link_binding},
        { order => $order, path => ( $cfg->{payments_pay_page} // '/pay' ), ( defined $site && length $site ? ( website => $site + 0 ) : () ) },
        mode => 'authenticated', actor => ( $ctx->{user} // 'payments-link' ), groups => [], caps => {}, host => ( $ctx->{host} // '' ) );
    Lazysite::Payments::Record::log_event( ( $r->{ok} ? 'INFO' : 'WARN' ), 'payments', 'a pay link was ' . ( $r->{ok} ? 'made' : 'refused' ),
        order => $order, outcome => ( $r->{ok} ? 'made' : ( $r->{reason} // $r->{kind} ) ) );
    return { ok => 0, kind => $r->{kind}, reason => $r->{reason}, error => ( $r->{message} // "Odoo did not make the link: $r->{reason}" ) } unless $r->{ok};
    return { ok => 1, order => $order, url => $r->{url} };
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
