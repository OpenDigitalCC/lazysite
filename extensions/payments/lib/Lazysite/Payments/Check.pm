package Lazysite::Payments::Check;

# SM1369 X6, H-6, n962 (ruling 353): WHAT `lazysite check` SAYS ABOUT THE PAYMENTS
# EXTENSION. The hand-off to Odoo runs `pay.settle` as the Odoo service credential
# ALONE (SM1538: odoo_service_login and odoo_service_key_file), so one line says
# whether it can run: whether that credential is set. It reads the Odoo extension's
# config, as the Odoo extension's own check does, and asks Odoo nothing; the key file's
# mode and the login's difference from odoo_login are that check's lines.
#
# A finding is { level => OK|WARN|FAIL, text, fix }. Nothing here reads a key.
use strict;
use warnings;

# The hook: ( $docroot, $lazysite_dir ) -> [ findings ].
sub run {
    my ( $docroot, $lz ) = @_;
    require Lazysite::Payments::Config;
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return [ { level => 'FAIL', text => "the payments hand-off cannot run: the payments configuration is faulty ($why)", fix => 'fix the setting it names on the payments page' } ]
        unless $cfg;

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
