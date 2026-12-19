package Lazysite::Payments::Check;

# SM1369 X6, H-6, n962 (ruling 353): WHAT `lazysite check` SAYS ABOUT THE PAYMENTS
# EXTENSION. The hand-off to Odoo runs `pay.settle` as the Odoo service credential
# ALONE (SM1538: odoo_service_login and odoo_service_key_file), so one line says
# whether it can run: whether that credential is set. It reads the Odoo extension's
# config, as the Odoo extension's own check does, and asks Odoo nothing; the key file's
# mode and the login's difference from odoo_login are that check's lines.
#
# A finding is { level => OK|WARN|FAIL, text, fix }. Nothing here reads a key.
#
# SM1158 S7: FOUR MORE LINES, each only when it finds something, so a healthy site is still the one
# line above: no webhook signing secret for the mode in use; live mode on a site whose address is
# plain http://; no webhook seen in the mode for seven days while attempts are opening; a payment
# taken more than a day ago that Odoo has not been told of.
use strict;
use warnings;

# The hook: ( $docroot, $lazysite_dir ) -> [ findings ].
sub run {
    my ( $docroot, $lz ) = @_;
    require Lazysite::Payments::Config;
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return [ { level => 'FAIL', text => "the payments hand-off cannot run: the payments configuration is faulty ($why)", fix => 'fix the setting it names on the payments page' } ]
        unless $cfg;
    my $rows = _handoff_rows( $docroot, $lz, $cfg );
    return [ @$rows, @{ _shop_rows( $cfg, _odoo_conf($lz), $docroot ) }, @{ _page_rows( $docroot, $cfg ) }, @{ _watch_rows( $docroot, $lz, $cfg ) } ];
}

# SM1587: THE PAY PAGE the extension ships, each line only when it finds something. A path core cannot
# serve a page at serves nothing (the pay link would open a 404); a page of the site's own at the path
# is served instead of the extension's, and is the site's to keep up.
sub _page_rows {
    my ( $docroot, $cfg ) = @_;
    require Lazysite::Payments::Pages;
    my $path = $cfg->{payments_pay_page} // '/pay';
    return [ { level => 'WARN', text => "payments_pay_page ($path) is not a path the extension's pay page can be served at, so the page does not appear and a pay link opens a 404",
            fix => 'use letters, digits, hyphens and underscores in segments, such as /pay or /shop/pay' } ]
        unless Lazysite::Payments::Pages::servable($path);
    my ($rel) = $path =~ m{\A/(.+)\z};
    return [ { level => 'INFO', text => "the site's own page at $path is served, not the extension's pay page: it is the site's to keep up, and it stays when payments is turned off" } ]
        if defined $docroot && grep { -e "$docroot/$rel.$_" } qw(md url);
    return [];
}

# SM1480: the stock check at paid and the pay link are opt-in (a binding each), so a site with neither says nothing.
# A setting that has no effect without the confirm binding is named.
# The problem with the named confirm binding, as words, or '' (no Odoo extension, or a fit one): unsafe, or not loadable.
sub _confirm_binding_problem {
    my ( $docroot, $id ) = @_;
    my $why = eval {
        require Lazysite::Odoo;
        require Lazysite::Odoo::Binding;
        no warnings 'once';
        local $Lazysite::Odoo::DOCROOT = $docroot;
        my ( $b, $why ) = Lazysite::Odoo::find_binding($id);

# a binding that does not parse (an unsafe confirm_paid one is refused by parse) cannot be loaded: the call is refused, so say so
        $b ? Lazysite::Odoo::Binding::confirm_paid_problem($b) : "it cannot be loaded ($why)";
    };
    return $why // '';
}

sub _shop_rows {
    my ( $cfg, $odoo, $docroot ) = @_;
    my @r;
    push @r, { level => 'WARN', text => 'payments_oversold_assign_to or payments_confirm_notify is set and payments_confirm_binding is not: the stock is not checked again at paid, so neither is used',
        fix => 'create an Odoo binding for shop.confirm_paid (scheduled mode, apply: immediate, boom 0.63) and name it in payments_confirm_binding on the Payments page' }
        if !defined $cfg->{payments_confirm_binding} && ( defined $cfg->{payments_oversold_assign_to} || Lazysite::Payments::Config::notify_on( $cfg->{payments_confirm_notify} ) );

# SM1480 (review): a shop.confirm_paid binding that a request could reach confirms an unpaid order as the service login.
    if ( defined $cfg->{payments_confirm_binding} && defined $docroot ) {
        my $why = _confirm_binding_problem( $docroot, $cfg->{payments_confirm_binding} );
        push @r, { level => 'FAIL', text => "payments_confirm_binding ($cfg->{payments_confirm_binding}) is unusable: $why",
            fix => 'save the binding again with the scheduled mode only and no order, access_token, assign_to or notify mapped or fixed: the payments extension gives them' }
            if length $why;
    }

# SM1480: shop.confirm_paid runs as the Odoo service credential alone, and the Odoo extension writes `service_only_allow`
# (which boom 0.63 needs to run it) only when that credential is set: a confirm binding with no credential is refused.
    if ( defined $cfg->{payments_confirm_binding} && defined $odoo && !( length( $odoo->{odoo_service_login} // '' ) && length( $odoo->{odoo_service_key_file} // '' ) ) ) {
        push @r, { level => 'WARN',
            text => 'payments_confirm_binding is set and the Odoo service credential is not: shop.confirm_paid runs as it alone, and service_only_allow, which lets boom 0.63 run it, is written only with it, so the stock is not checked again at paid',
            fix => 'set odoo_service_login and odoo_service_key_file on the Odoo page, or name a shop.confirm binding (boom 0.62) in payments_confirm_binding' };
    }
    return \@r;
}

# The one line about the hand-off (the credential), as it was.
sub _handoff_rows {
    my ( $docroot, $lz, $cfg ) = @_;

    # A site that pays a fixed order has no Odoo to tell.
    return [ { level => 'OK', text => 'the payments hand-off to Odoo is not in use: no Odoo order binding (payments_order_binding) is set' } ]
        unless defined $cfg->{payments_order_binding} || defined $cfg->{payments_handoff_binding};

    my $kv = _odoo_conf($lz);
    return [ { level => 'WARN', text => 'the payments hand-off may not run: the Odoo extension\'s config exists and cannot be read by this process, so the Odoo service credential is not checked',
            fix => 'run the check as the web server user, or fix the file\'s group access' } ] unless $kv;
    my ( $login, $key ) = map { my $v = $kv->{$_} // ''; $v =~ s/^\s+|\s+$//g; $v } qw(odoo_service_login odoo_service_key_file);
    my $fix = 'set odoo_service_login and odoo_service_key_file on the Odoo page (the Odoo extension guide says which groups that login holds; never an administrator)';

    return [ { level => 'FAIL', text => 'the payments hand-off cannot run: the Odoo service credential is not set (odoo_service_login and odoo_service_key_file), and pay.settle runs as it alone', fix => $fix } ]
        unless length $login && length $key;
    return [ { level => 'OK', text => 'the payments hand-off can run: the Odoo service credential is set (odoo_service_login and odoo_service_key_file), which pay.settle (boom 0.51, pay pack 1.1.0) runs as' } ];
}

# SM1158 S7: WHAT THE SITE'S OWN RECORD SAYS IS WRONG, each line only when it is. Reads the
# payments config, the secrets' presence (never a value) and the attempt record; asks nobody.
sub _watch_rows {
    my ( $docroot, $lz, $cfg, %o ) = @_;
    my $now  = $o{now} // time;
    my $mode = $cfg->{payments_mode};
    my @rows;
    require Lazysite::Payments::Keys;
    require Lazysite::Payments::Provider;
    require Lazysite::Payments::Record;
    my ($class) = Lazysite::Payments::Provider::class_for( $cfg->{payments_provider} );

    if ($class) {
        my $has = Lazysite::Payments::Keys::has( $lz, $class, $mode, 'webhook' );
        push @rows, { level => 'FAIL', text => "the payments webhook cannot be verified: no $mode webhook signing secret is set, so no payment will be recorded as paid",
            fix => "set the $mode webhook signing secret (payments-secret-set, mode $mode, kind webhook) from the provider's endpoint" }
            if defined $has && !$has;
        push @rows, { level => 'WARN', text => "the payments $mode webhook signing secret exists and cannot be read by this process",
            fix => 'run the check as the web server user, or fix the file\'s group access' }
            unless defined $has;
    }

    if ( $mode eq 'live' ) {
        require Lazysite::Notify;
        my $base = Lazysite::Notify::site_base($docroot);
        push @rows, { level => 'FAIL', text => "payments_mode is live and the site's address ($base) is plain http://, so every payment request is refused",
            fix => 'serve the site over https and set site_url to its https:// address' }
            if $base =~ m{\Ahttp://}i;
    }

    my ( $all, $bad ) = Lazysite::Payments::Record::all_attempts($lz);
    my $week = 7 * 86400;
    my $opened = grep { ( $_->{mode} // '' ) eq $mode && ( $_->{created} // 0 ) > $now - $week && ( $_->{state} // '' ) ne 'refused' } @$all;
    my $seen = Lazysite::Payments::Record::last_webhooks($lz)->{$mode};
    push @rows, { level => 'WARN', text => "no payments webhook has been seen in $mode mode " . ( defined $seen ? 'for more than seven days' : 'at all' ) . ", and $opened payment" . ( $opened == 1 ? ' was' : 's were' ) . ' started in that time',
        fix => "check the provider's webhook endpoint for $mode mode points at this site's payments address and sends the checkout events" }
        if $opened && ( !defined $seen || $seen < $now - $week );

    my @late = grep { Lazysite::Payments::Record::handoff_late( $_, $now ) } @$all;
    push @rows, { level => 'FAIL', text => scalar(@late) . ' payment' . ( @late == 1 ? '' : 's' ) . ' taken more than a day ago '
            . ( @late == 1 ? 'has' : 'have' ) . ' not been recorded in Odoo (the hand-off has failed or is held)',
        fix => 'open the Payments page in the manager: it names each order and why' }
        if @late;
    push @rows, { level => 'WARN', text => "$bad payment record" . ( $bad == 1 ? '' : 's' ) . ' cannot be read by this process, so the lines above may be incomplete',
        fix => 'run the check as the web server user, or fix the files\' group access' }
        if $bad;
    return \@rows;
}

# The Odoo extension's own config (lazysite/odoo.conf, `key: value` lines), read here and not through
# Lazysite::Odoo: the check runs with this extension's payload on @INC and the Odoo extension's may be
# off. {} when there is none, undef when it cannot be read.
sub _odoo_conf {
    my ($lz) = @_;
    open my $fh, '<:utf8', "$lz/odoo.conf" or return $!{ENOENT} ? {} : undef;
    my %kv;
    while ( my $l = <$fh> ) {
        chomp $l;
        $l =~ s/^\s+|\s+$//g;
        next if $l =~ /^#/ || !length $l;
        my ( $k, $v ) = split /\s*:\s*/, $l, 2;
        $kv{$k} = $v // '' if defined $k && length $k;
    }
    close $fh;
    return \%kv;
}

1;
