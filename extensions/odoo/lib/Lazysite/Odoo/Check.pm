package Lazysite::Odoo::Check;

# SM1369 X6, H-6 (ruling 55): WHAT `lazysite check` SAYS ABOUT THE ODOO EXTENSION.
#
# These were five functions of tools/lazysite-check.pl that knew the extension by
# name. They are the extension's own now, declared in its `hooks.checks`, and
# core calls run() for an enabled Odoo extension, through the hook loader, and
# prints each finding with its own report() - the same lines in the same order
# as before. A finding is { level => OK|WARN|FAIL, text, fix }. The extension
# installed and off is core's one line ("installed, off"); none of these runs
# then.
#
# Each reads what it read before and asks Odoo nothing: the scheduled accounts'
# expiry as odoo-status last read it (SM1161), the OOM the site loads (SM1244),
# oomd's state (SM1164 D4), the Odoo sign-in's group map (SM1160) and the read
# bindings saved at the old form default (SM1173). No key is read, shown or
# named by file.
use strict;
use warnings;
use JSON::PP ();
use POSIX    ();

# SM1244 (#376): OOM 0.37 AND EARLIER CAN SEND A WRITE AGAIN WHEN ITS ANSWER TIMED
# OUT, so a change can be made twice in Odoo. 0.38 calls such a change `unknown`
# and does not repeat it (runs-38, SM1216).
our $OOM_SAFE_RESEND = q{0.38};

# The hook: ( $docroot, $lazysite_dir ) -> [ findings ].
sub run {
    my ( $docroot, $lz ) = @_;
    my @out;
    my $say = sub { my ( $level, $text, $fix ) = @_; push @out, { level => $level, text => $text, fix => $fix } };
    scheduled_keys( $lz, $say );
    oom_version($say);
    daemon( $docroot, $lz, $say );
    warm_fork( $docroot, $say );
    service_credential( $docroot, $say );
    data_cache( $docroot, $say );
    cache_keys( $docroot, $say );
    basket( $docroot, $say );
    abandoned( $docroot, $say );
    readcache( $docroot, $say );
    site_signin( $lz, $say );
    read_caps( $docroot, $say );
    return \@out;
}

# ( $hash, 'ok' ), ( undef, 'absent' ), ( undef, 'unreadable', $! ) or
# ( undef, 'undecodable' ): absent and unreadable are different answers.
sub _read_json_state {
    my ($path) = @_;
    open my $fh, '<:raw', $path or return $!{ENOENT} ? ( undef, 'absent' ) : ( undef, 'unreadable', "$!" );
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $d = eval { JSON::PP::decode_json( length( $raw // '' ) ? $raw : '{}' ) };
    return ref $d eq 'HASH' ? ( $d, 'ok' ) : ( undef, 'undecodable' );
}

sub _read_json {
    my ($path) = @_;
    my ($d)    = _read_json_state($path);
    return $d;
}

# SM1161 (L5): A SCHEDULED BINDING'S OWN ODOO KEY EXPIRES, AND NOTHING ELSE
# WOULD SAY SO UNTIL THE NIGHT'S RUN FAILED. The date is what `odoo-status` last
# read from OOM (lazysite/odoo/scheduled-expiry.json) - no call to Odoo - and the
# days left are worked out here, so a key that expired after the last read is
# still found. WARN within 14 days and when past; an expiry never read, or not
# reported for this Odoo, is said so at ok.
sub scheduled_keys {
    my ( $lz, $say ) = @_;
    my $dir = "$lz/odoo";
    my ( $sched, $st, $err ) = _read_json_state("$dir/scheduled.json");
    if ( $st eq 'unreadable' ) {
        $say->( 'WARN', "the Odoo scheduled-binding accounts cannot be read ($err), so their keys' expiry is not checked",
            'run the check as the web server user, or fix the file\'s group access' );
        return;
    }
    return unless $st eq 'ok' && %$sched;
    my $seen = _read_json("$dir/scheduled-expiry.json") || {};
    my $now  = time;
    for my $b ( sort keys %$sched ) {
        my $login = $sched->{$b}{login} // '?';
        my $e     = $seen->{$b};
        my $what  = "the Odoo key for scheduled binding '$b' (login $login)";
        if ( ref $e ne 'HASH' || ( $e->{key} // '' ) ne ( $sched->{$b}{id} // '' ) ) {
            $say->( 'OK', "$what: expiry not yet read - the Odoo status page reads it" );
            next;
        }
        unless ( defined $e->{expires_by} ) {
            $say->( 'OK', "$what: expiry not reported (" . ( $e->{expiry} // 'unknown' ) . ')' );
            next;
        }
        my $left = int( ( $e->{expires_by} - $now ) / 86400 );
        my $when = POSIX::strftime( '%Y-%m-%d', gmtime $e->{expires_by} );
        my $hint = 'issue a new key in Odoo for that login and set it again on the Odoo page '
            . "(odoo-secret-set with scheduled=$b)";
        if ( $e->{expires_by} <= $now ) {
            $say->( 'WARN', "$what has expired ($when): its scheduled runs are refused by Odoo", $hint );
        }
        elsif ( $left < 14 ) {
            $say->( 'WARN', "$what expires $when ($left day" . ( $left == 1 ? '' : 's' ) . ' left)', $hint );
        }
        else {
            $say->( 'OK', "$what expires $when ($left days left)" );
        }
    }
    return;
}

# n973: OOM's data cache, which a binding's max_age needs. Said only when a setting
# is there. A value OOM would refuse is a FAIL by name: it is never passed on, and
# every Odoo call is refused while it stands.
sub data_cache {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    require Lazysite::Odoo::Daemon;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my $kv = Lazysite::Odoo::read_conf() or return;
    my ( $v, $refused, $spelled ) = Lazysite::Odoo::cache_settings_from($kv);
    my ( $on, $mb ) = @$v{qw(data_cache data_cache_max_mb)};
    my $fix  = 'set it on the Odoo page, or clear it';
    my @mine = grep { /\b(?:odoo_)?data_cache(?:_max_mb)?\b/ } @$refused;
    for my $w (@mine) {
        $say->( 'FAIL', "the Odoo data cache setting is refused, so every Odoo call is refused: $w", $fix );
    }
    return if @mine;
    if ($on) {
        my $dir    = Lazysite::Odoo::store_dir() . '/cache';
        my $parent = Lazysite::Odoo::store_dir();
        my $usable = -d $dir ? -w _ : -e $dir ? 0 : ( -d $parent && -w _ );
        if ($usable) {
            $say->( 'OK', 'the Odoo data cache is on: a read whose binding says max_age is answered from a file in lazysite/odoo/cache '
                    . 'while Odoo\'s signal holds; entries are kept per Odoo address, database and login, so one person\'s are never '
                    . 'served to another' . ( defined $mb ? " ($mb MB per login)" : '' ) );
        }
        else {
            $say->( 'WARN', 'the Odoo data cache is on but lazysite/odoo/cache cannot be made or written, so it stays off and every read reaches Odoo',
                'make lazysite/odoo writable by the web server user' );
        }
    }
    elsif ( defined $mb ) {
        $say->( 'OK', "$spelled->{data_cache_max_mb} is set ($mb) but the data cache is off, so a binding's max_age does nothing" );
    }
    return;
}

# SM1480 (ruling 371): THE BASKET'S SETTINGS. Said only when one of them is there. It reads odoo.conf and
# asks Odoo nothing. A number the basket would not take is a FAIL by name (the hold is 1 to 7 days, never
# more: lazysite holds a visitor's lines no longer than that), a binding the engine does not know is a
# WARN naming the part of the basket that stays unavailable, and a quotation binding whose own rate caps
# are the engine's default (20 and 200 an hour) is a WARN, because a basket is changed more often than that.
our @BASKET_ROLES = qw(create member_create set member_set read member_read payable price bands match);

sub basket {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my $kv  = Lazysite::Odoo::read_conf() or return;
    my @set = grep { /\Abasket_/ } sort keys %$kv;
    return unless @set;
    my $fix = 'set it on the Odoo page, or clear it';
    for my $k (qw(basket_hold_days basket_cache_ceiling basket_max_records basket_rate_per_visitor_hour basket_rate_per_hour)) {
        next unless defined $kv->{$k};
        my $v = $kv->{$k};
        $v =~ s/^\s+|\s+$//g;
        if ( $v !~ /\A\d{1,9}\z/ ) { $say->( 'FAIL', "$k is '$v', not a whole number, so the basket uses its default", $fix ); next }
        if ( $k eq 'basket_hold_days' && ( $v < 1 || $v > 7 ) ) {
            $say->( 'FAIL', "basket_hold_days is $v: a visitor's lines are held 1 to 7 days and never longer, so a larger number is refused and 7 is used", 'set a number from 1 to 7, or clear it' );
            next;
        }
        $say->( 'OK', "$k is $v" );
    }
    my @bound;
    for my $r (@BASKET_ROLES) {
        my $id = $kv->{"basket_binding_$r"};
        next unless defined $id && length $id;
        $id =~ s/^\s+|\s+$//g;
        my ( $b, $why ) = Lazysite::Odoo::find_binding($id);
        unless ($b) {
            $say->( 'WARN', "basket_binding_$r names '$id', which the Odoo engine does not know ($why), so that part of the basket is unavailable", 'name an Odoo binding that exists, or clear it' );
            next;
        }
        push @bound, $r;
        $say->( 'WARN', "the binding '$id' that basket_binding_match names runs as the $b->{credential} login: shop.guest_match runs as the service login and refuses any other", 'give it credential: service' )
            if $r eq 'match' && ( $b->{credential} // '' ) ne 'service';
        $say->( 'WARN', "the binding '$id' that basket_binding_$r names also names a read cache class (@{ $b->{cache} }): the basket is never kept by the cache, so it is read live", 'take the cache field off that binding, or use another for the basket' )
            if ref $b->{cache} eq 'ARRAY' && @{ $b->{cache} };
        require Lazysite::Odoo::Binding;
        my ($per) = Lazysite::Odoo::Binding::rate_limits( $b, 1 );
        if ( $r =~ /\A(?:create|member_create|set|member_set)\z/ && $per < 240 ) {
            $say->( 'WARN', "the binding '$id' that basket_binding_$r names allows $per calls per visitor per hour: a basket is changed more often, so a visitor will be refused",
                'set its rate_per_visitor_hour to 240 or more, and rate_per_hour to 5000 or more' );
        }
    }
    $say->( 'OK', 'the basket has bindings for: ' . join( ', ', @bound ) ) if @bound;
    $say->( 'WARN', 'the basket has settings but no basket_binding_read, so the payment start skips its stock check', 'name the binding that reads the quotation (shop.basket)' )
        unless grep { $_ eq 'read' } @bound;
    $say->( 'WARN', 'the basket has settings but no basket_binding_create, so a guest can hold lines and never start a quotation', 'name the binding that makes a quotation (shop.guest_basket)' )
        unless grep { $_ eq 'create' } @bound;
    return;
}

# SM1480 decision 7, ruling 372 (item 1): A SHOP THAT MAKES QUOTATIONS HAS SOMETHING THAT CANCELS THE
# ONES NOBODY PAYS FOR. Said only when the basket makes quotations (basket_binding_create is set). Reads
# handlers.conf and schedule.conf; asks Odoo nothing.
#  - no enabled schedule entry runs an enabled binding of shop.abandoned: WARN, naming how to make one;
#  - the binding that does is not `credential: service` and has no login of its own (SM1161): WARN, as
#    Odoo refuses it `service-only` every day it runs.
sub abandoned {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    require Lazysite::Handlers;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT     = $docroot;
    local $Lazysite::Handlers::DOCROOT = $docroot;
    my $kv     = Lazysite::Odoo::read_conf() or return;
    my $create = $kv->{basket_binding_create};
    return unless defined $create && length $create;
    my $all   = Lazysite::Handlers::read_handlers() // return;
    my $sched = Lazysite::Handlers::read_schedule() // [];
    my %is = map { $_->{id} => $_ } grep { ( $_->{type} // '' ) eq 'odoo' && ( $_->{operation} // '' ) eq 'shop.abandoned' && Lazysite::Handlers::enabled($_) } @$all;
    my @run = grep { $_->{handler} && $is{ $_->{handler} } && Lazysite::Handlers::enabled($_) } @$sched;
    unless (@run) {
        $say->( 'WARN', 'the basket makes quotations (basket_binding_create is set) and no schedule entry runs shop.abandoned, so a quotation nobody pays for stays open in Odoo for ever',
            'bind shop.abandoned with credential service, modes scheduled, apply immediate and days=30, limit=200 as fixed fields, and add a schedule entry for it every 86400 seconds' );
        return;
    }
    my $bad;
    for my $e (@run) {
        my $h = $is{ $e->{handler} };
        next if ( $h->{credential} // '' ) eq 'service';
        my ( $acct, $why ) = Lazysite::Odoo::account_for_scheduled( $h->{id} );
        next if $acct;
        $say->( 'WARN', "the schedule entry '$e->{id}' runs shop.abandoned through the binding '$h->{id}', which has neither credential service nor a scheduled login of its own, so Odoo refuses it service-only every time it runs",
            "set credential: service on '$h->{id}' (with odoo_service_login and odoo_service_key_file), or give it a login with odoo-secret-set (scheduled=$h->{id})" );
        $bad = 1;
    }
    $say->( 'OK', 'shop.abandoned runs from the schedule: ' . join( ', ', map { $_->{id} } @run ) ) unless $bad;
    return;
}

# SM1513 (ruling 327, ruling 373): THE SHOP READ CACHE'S SETTINGS. Said only when a setting is there or a
# binding names a class. A value the cache would not take is a FAIL naming its key and its line (the default is
# used); the classes that are on, and for how long, are one OK line. It reads odoo.conf and the handler store and
# asks Odoo nothing.
sub readcache {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    require Lazysite::Odoo::ReadCache::Class;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my $kv = Lazysite::Odoo::read_conf() or return;
    my $s = Lazysite::Odoo::ReadCache::Class::settings( $kv, {%Lazysite::Odoo::CONF_LINE} );
    my @set = grep { defined $kv->{$_} && length $kv->{$_} } @Lazysite::Odoo::ReadCache::Class::KEYS;
    my @named = _bindings_naming_a_class($docroot);
    return unless @set || @named;
    for my $p ( @{ $s->{problems} } ) {
        $say->( 'FAIL', "$p->{key} is refused ($p->{why})" . ( $p->{line} ? ", line $p->{line} of lazysite/odoo.conf" : '' ) . ', so the read cache uses its default',
            'set it on the Odoo page, or clear it' );
    }
    if ( !$s->{on} ) {
        $say->( 'OK', 'the read cache is off (readcache is 0): every read reaches Odoo' );
        return;
    }
    my @on = grep { $s->{ttl}{$_} } @Lazysite::Odoo::ReadCache::Class::CLASSES;
    $say->( 'OK', 'the read cache classes that are on: ' . ( @on ? join( ', ', map { "$_ ($s->{ttl}{$_} s)" } @on ) : 'none' )
            . "; most $s->{max_mb} MB and $s->{max_entries} entries (the entry count is provisional until SM1516 measures it)" );
    $say->( 'OK', 'bindings that name a read cache class: ' . join( ', ', map { "$_->[0] ($_->[1])" } @named ) ) if @named;
    require Lazysite::Paths;
    my $dir = Lazysite::Paths::lazysite_dir($docroot) . "/odoo/readcache";
    if ( -d $dir ) {
        my $mode = ( stat $dir )[2] & 07777;
        $say->( 'WARN', sprintf( 'lazysite/odoo/readcache is mode %04o: it holds what the shop shows, and the cache wants 0700', $mode ), 'chmod 700 lazysite/odoo/readcache' )
            if $mode & 077;
    }
    return;
}

# [ [ id, 'price,stock' ], ... ] of the Odoo bindings whose definition names a cache class.
sub _bindings_naming_a_class {
    my ($docroot) = @_;
    my @out;
    eval {
        require Lazysite::Handlers;
        no warnings 'once';
        local $Lazysite::Handlers::DOCROOT = $docroot;
        my $all = Lazysite::Handlers::read_handlers();
        for my $h ( ref $all eq 'ARRAY' ? @$all : () ) {
            next unless ref $h eq 'HASH' && ( $h->{type} // '' ) eq 'odoo' && length( $h->{cache} // '' );
            push @out, [ $h->{id} // $h->{name} // '?', $h->{cache} ];
        }
        1;
    };
    return @out;
}

# n988: THE OOM CACHE KEYS A SITE SETS, and the one gap a shop with oomd leaves. Reads
# odoo.conf and the OOM version the site loads (a stat of its ops config); asks Odoo
# nothing. Said only when the daemon is on or a key is set.
#  - a key OOM would refuse is a FAIL naming it and its line (the data cache's two
#    are said by data_cache above);
#  - which of the five are set, by value (the stamp config by its name);
#  - a key OOM before 0.50 does not know (the two lifetimes) is a WARN: oomd refuses
#    a config with a key it does not know;
#  - cache_stamp_conf whose file is not there is a WARN: OOM then reads no state
#    through it, and oomd's own credential is not used instead;
#  - odoo_daemon on, neither cache_stamp_conf nor cache_ttl_fields_unstamped set:
#    said as a note. Whether the connection login may read ir.model.fields is not
#    known without a call to Odoo, so it is not a WARN; a login that may not (a
#    portal user) has its field definitions fetched again every 300 s.
sub cache_keys {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    require Lazysite::Odoo::Daemon;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my $kv = Lazysite::Odoo::read_conf() or return;
    my ( $v, $refused, $spelled ) = Lazysite::Odoo::cache_settings_from($kv);
    for my $w ( grep { !/\b(?:odoo_)?data_cache(?:_max_mb)?\b/ } @$refused ) {
        $say->( 'FAIL', "an Odoo cache setting is refused, so every Odoo call is refused: $w", 'set it on the Odoo page, or clear it' );
    }
    my @set = grep { exists $v->{$_} } qw(data_cache data_cache_max_mb cache_ttl_fields_unstamped cache_ttl_stamp_denied cache_stamp_conf);
    $say->( 'OK', 'the Odoo site sets these OOM cache keys: ' . join( ', ', map { "$spelled->{$_} = $v->{$_}" } @set ) ) if @set;

    if ( grep { exists $v->{$_} } qw(cache_ttl_fields_unstamped cache_ttl_stamp_denied) ) {
        my $have = eval { require Odoo::Ops::Version; $Odoo::Ops::Version::VERSION };
        require version;
        if ( defined $have && !eval { version->parse($have) >= version->parse('0.50') } ) {
            $say->( 'WARN',
                "the Odoo site sets odoo_cache_ttl_fields_unstamped or odoo_cache_ttl_stamp_denied and the OOM it loads is $have: "
                    . 'OOM older than 0.50 does not know them and refuses a config that carries one',
                'install OOM 0.50 or later (libodoo-oom-perl and odoo-oom-tools), or clear them' );
        }
    }
    if ( defined $v->{cache_stamp_conf} ) {
        my $p = Lazysite::Odoo::stamp_conf_path( $v->{cache_stamp_conf} );
        unless ( -r $p ) {
            $say->( 'WARN',
                "odoo_cache_stamp_conf names the ops config '$v->{cache_stamp_conf}' and lazysite/odoo/ops/$v->{cache_stamp_conf}.conf "
                    . 'is not there or cannot be read, so OOM reads the schema state through no login and keeps no field definitions for a login that may not read it',
                "place the ops config at lazysite/odoo/ops/$v->{cache_stamp_conf}.conf, readable by the web server user only, or clear odoo_cache_stamp_conf" );
        }
    }
    my ($mode) = Lazysite::Odoo::Daemon::mode_from( $kv->{odoo_daemon} );
    if ( defined $mode && $mode ne 'off' && !exists $v->{cache_stamp_conf} && !exists $v->{cache_ttl_fields_unstamped} ) {
        $say->( 'OK',
            "odoo_daemon is $mode and neither odoo_cache_stamp_conf nor odoo_cache_ttl_fields_unstamped is set: if the connection login may not "
                . 'read ir.model.fields (a portal user), oomd fetches every model\'s field definitions again after 300 s of quiet '
                . '(the check does not ask Odoo which login this is); odoo_cache_stamp_conf, or odoo_cache_ttl_fields_unstamped and odoo_cache_ttl_stamp_denied at 3600, keep them longer' );
    }
    return;
}

# SM1538 (rulings 351, 352): THE SERVICE CREDENTIAL OF AN OPERATION THAT ACTS FOR A
# PERSON. Said only when one of its two settings is there. It reads the config and
# stats the key file; it never opens the file and never signs in, so a login that
# Odoo would refuse is not found here.
sub service_credential {
    my ( $docroot, $say ) = @_;
    require Lazysite::Odoo;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my $kv = Lazysite::Odoo::read_conf() or return;
    my ( $login, $key ) = map { my $v = $kv->{$_} // ''; $v =~ s/^\s+|\s+$//g; $v } qw(odoo_service_login odoo_service_key_file);
    return unless length $login || length $key;
    my $fix = 'set odoo_service_login and odoo_service_key_file on the Odoo page, or clear both';
    unless ( length $login && length $key ) {
        my $missing = length $login ? 'odoo_service_key_file' : 'odoo_service_login';
        $say->( 'FAIL', "the Odoo service credential is half set: $missing is missing, so every Odoo call is refused", $fix );
        return;
    }
    $say->( 'OK', 'the Odoo service credential is on: odoo_service_login and odoo_service_key_file are both set' );
    my $conn = ( $kv->{odoo_login} // '' );
    $conn =~ s/^\s+|\s+$//g;
    if ( $login eq $conn ) {
        $say->( 'FAIL', 'odoo_service_login is the same login as odoo_login, so every operation that acts for a person is refused (no-person)',
            'give odoo_service_login a login of its own, never an administrator' );
    }
    else {
        $say->( 'OK', 'odoo_service_login differs from odoo_login' );
    }
    my $why = Lazysite::Odoo::service_key_problem($key);
    if ( length $why ) {
        $say->( 'FAIL', "the Odoo service credential's key file is not usable: $why",
            'the key file is owned by the web server\'s user and readable by it alone (chmod 600)' );
    }
    else {
        $say->( 'OK', 'the Odoo service credential\'s key file is a file only its owner can read' );
    }
    return;
}

# SM1244: the OOM the site loads, asked the way any Perl asks - `require
# Odoo::Ops` on its @INC - and the file it found named.
sub oom_version {
    my ($say) = @_;
    my ( $have, $file );
    if ( eval { require Odoo::Ops::Version; 1 } ) {
        no warnings 'once';
        ( $have, $file ) = ( $Odoo::Ops::Version::VERSION, $INC{'Odoo/Ops/Version.pm'} );
    }
    elsif ( eval { require Odoo::Ops; 1 } ) {
        ( $have, $file ) = ( eval { Odoo::Ops->VERSION }, $INC{'Odoo/Ops.pm'} );
    }
    else {
        $say->( 'WARN', 'the Odoo extension is on and OOM cannot be loaded (Odoo::Ops), so every Odoo call is refused',
            'install OOM ' . $OOM_SAFE_RESEND . ' or later (libodoo-oom-perl)' );
        return;
    }
    require version;
    my $old = !defined $have || !eval { version->parse($have) >= version->parse($OOM_SAFE_RESEND) };
    unless ($old) {
        $say->( 'OK', "the Odoo extension loads OOM $have ($file)" );
        return;
    }
    $say->( 'WARN',
        'the Odoo extension is on and the OOM it loads is ' . ( $have // 'unversioned' ) . " ($file): "
            . "OOM older than $OOM_SAFE_RESEND can send a write again when its answer timed out, "
            . 'so a change can be made twice in Odoo',
        "install OOM $OOM_SAFE_RESEND or later (libodoo-oom-perl >= $OOM_SAFE_RESEND, and odoo-oom-tools "
            . 'for oomd)' );
    return;
}

# SM1576 (ruled 17 December 2026): A POOLED SITE WITH NO WARM-FORK PARENT. A call to the
# endpoint of a site behind a pool is answered by a fresh child of a warm-fork parent when
# lazysited runs one (the daemon extension, enabled; the supervisor starts it for a site with
# a pool conf and this extension on). With none, the pool's worker starts a perl for every
# call and the endpoint's modules are compiled in it. Nothing is wrong, so an INFO note: it
# names the socket looked for and what starts the parent. Said only for a site with a pool conf
# (a plain-CGI site always pays the program start and has no pool to say it of), and only when
# the socket path fits (a longer one is no socket, which the supervisor logs).
sub warm_fork {
    my ( $docroot, $say ) = @_;
    require Lazysite::Paths;
    require Lazysite::WarmFork::Wire;
    return unless defined Lazysite::Paths::pool_conf_for($docroot);
    my ($sock) = Lazysite::WarmFork::Wire::socket_for( Lazysite::Paths::lazysite_dir($docroot), 'lazysite-odoo.pl' );
    return unless defined $sock;
    return if -S $sock;
    $say->( 'INFO',
        "the Odoo extension is on and the site runs behind a pool, but no warm-fork parent answers on $sock: "
            . 'every Odoo call starts a perl of its own',
        'lazysited starts the parent, with the daemon extension enabled and its runtime running; '
            . 'the guide\'s "Where a call pays a program start" says what each front end costs' );
    return;
}

# SM1472 (ruling 273): A POOLED SITE WITH odoo_daemon OFF. A site behind a pool
# (the host has a pool conf for its docroot - SM1226's own test for "a front end
# is here") is one that serves people, and a call a person waits for is faster
# through oomd, which remembers who a session is and the field-definition stamp.
# Nothing is wrong, so it is an INFO note and not a WARN: it names the setting
# and nothing else, and an existing site is not made to report a warning.
sub pool_note {
    my ( $docroot, $say ) = @_;
    require Lazysite::Paths;
    return unless defined Lazysite::Paths::pool_conf_for($docroot);
    $say->( 'INFO',
        'the Odoo extension has odoo_daemon: off on a site that runs behind a pool: every Odoo call takes the '
            . 'in-process path, which asks Odoo who a signed-in person is on each call',
        'for any Odoo call a person waits for, set odoo_daemon: on on the Odoo page (lazysite/odoo.conf); '
            . 'it needs the daemon extension and the odoo-oom-tools package' );
    return;
}

# SM1164 D4: a site that sets odoo_daemon to on or required has asked for oomd.
# When it is not running a call falls back to the slower in-process path (on) or
# is refused (required), and nothing says so until a page is slow or fails: so
# this names the site, the socket it should answer on, and why it is not there
# when the supervisor knows.
sub daemon {
    my ( $docroot, $lz, $say ) = @_;
    return unless -r "$lz/odoo.conf";
    my $st = eval {
        require Lazysite::Odoo;
        require Lazysite::Odoo::Daemon;
        no warnings 'once';
        local $Lazysite::Odoo::DOCROOT = $docroot;
        Lazysite::Odoo::Daemon::status($docroot);
    };
    return unless ref $st eq 'HASH';
    return pool_note( $docroot, $say ) if $st->{mode} eq 'off';
    my $where = $st->{socket_in} eq 'site'
        ? "its socket is under the site ($st->{socket})"
        : "the site path is too long for a socket, so it uses oomd's default directory ($st->{socket})";
    if ( $st->{running} ) {
        my $h = $st->{health} || {};
        $say->( 'OK', "the Odoo extension's oomd is running ($st->{name}, OOM $h->{version}, $h->{workers} workers); $where" );
        # SM1244: a call oomd answers runs in oomd's OOM, not the one the site
        # loads, so its version is asked the same question.
        # SM1581: an immediate write is one request where oomd lists run-apply (boom 0.65)
        $say->( 'OK', ( grep { defined $_ && $_ eq 'run-apply' } @{ ref $h->{phases} eq 'ARRAY' ? $h->{phases} : [] } )
            ? "the Odoo extension's oomd offers run-apply: an immediate write is one request"
            : "the Odoo extension's oomd (OOM @{[ $h->{version} // 'unknown' ]}) does not offer run-apply (boom 0.65 does): an immediate write is three requests" );
        require version;
        $say->( 'WARN',
            "the Odoo extension's oomd runs OOM $h->{version}: OOM older than $OOM_SAFE_RESEND can send a write "
                . 'again when its answer timed out, so a change can be made twice in Odoo',
            "install OOM $OOM_SAFE_RESEND or later (odoo-oom-tools and libodoo-oom-perl >= $OOM_SAFE_RESEND) "
                . 'and restart oomd' )
            if defined $h->{version}
            && !eval { version->parse( $h->{version} ) >= version->parse($OOM_SAFE_RESEND) };
        return;
    }
    my $level = $st->{mode} eq 'required' ? 'FAIL' : 'WARN';
    my $why
        = !$st->{installed} ? 'oomd is not installed (the odoo-oom-tools package)'
        : $st->{failed}     ? "the supervisor stopped restarting it: $st->{reason}"
        :   'the daemon extension is not running it - it must be enabled and its runtime running';
    $say->( $level,
        "the Odoo extension has odoo_daemon: $st->{mode} and oomd ($st->{name}) is not running; $why",
        ( $st->{mode} eq 'required' ? 'every Odoo call is refused until it runs' : 'Odoo calls take the slower in-process path until it runs' )
            . "; $where" );
    return;
}

# SM1160: on a site that opted in (odoo_site_signin: on) the mapping of Odoo
# groups to site groups is part of who can see what. Each entry refused is
# named: it grants nothing and is the operator's to correct. Reads the config;
# asks Odoo nothing.
sub site_signin {
    my ( $lz, $say ) = @_;
    require Lazysite::Odoo::SiteSignin;
    my $r = Lazysite::Odoo::SiteSignin::report($lz);
    return unless $r->{enabled};
    $say->( 'OK', "the Odoo sign-in is the site sign-in; $r->{mapped} Odoo group" . ( $r->{mapped} == 1 ? '' : 's' ) . ' mapped'
            . ( defined $r->{unknown_note} ? " ($r->{unknown_note})" : '' ) );
    for my $x ( @{ $r->{refused} } ) {
        $say->( 'WARN', "odoo_group_map: '$x->{xmlid} = $x->{group}' is refused and grants nothing - $x->{why}",
            'correct the entry on the Odoo page; a site group that carries a capability cannot be given by an Odoo group' );
    }
    return;
}

# SM1173: READ BINDINGS SAVED WITH THE OLD FORM DEFAULT (20 and 200 per hour, which
# the form used to save into every binding). A WARN that names the binding and
# changes nothing; whether a binding reads is the operation's own answer, and
# when OOM or the connection cannot be asked the binding is not named.
sub read_caps {
    my ( $docroot, $say ) = @_;
    my $list = eval {
        require Lazysite::Handlers;
        no warnings 'once';
        local $Lazysite::Handlers::DOCROOT = $docroot;
        Lazysite::Handlers::read_handlers();
    };
    return unless ref $list eq 'ARRAY';
    my @old = grep {
        ( $_->{type} // '' ) eq 'odoo'
            && ( $_->{rate_per_visitor_hour} // '' ) eq '20'
            && ( $_->{rate_per_hour}         // '' ) eq '200'
    } @$list;
    return unless @old;
    return unless eval { require Lazysite::Odoo; 1 };
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    for my $b ( sort { $a->{id} cmp $b->{id} } @old ) {
        my $w = eval { Lazysite::Odoo::writes_of($b) };
        next unless defined $w && !$w;
        $say->( 'WARN',
            "binding $b->{id} is a read capped at 20/200 per hour, the old form default; "
                . 'clear its two Cap fields in the manager to take 2000/20000',
            'the Handlers page: empty rate_per_visitor_hour and rate_per_hour on that binding' );
    }
    return;
}

1;
