package Lazysite::Odoo::ReadCache;

# SM1513 (ruling 327, ruling 373, ruling 370; plan sections 4 and 5): THE SHOP READ CACHE.
#
# A SHORT-LIVED, SHARED, READ-THROUGH FILE CACHE for the reads a shop page makes of Odoo, held in the Odoo
# extension (core changes nothing but the one hook in Lazysite::Odoo::call that asks this module). It is the layer
# ABOVE the call: OOM's own data cache (odoo_data_cache) cannot hold a shop price or a stock status and is not
# touched.
#
# WHAT MAY BE CACHED. Only a binding whose definition names a class (`cache: price,stock`; Lazysite::Odoo::Binding),
# and only a read that one visitor may see and every visitor may see: the binding has no visitor_param, no secrets, no
# address_param, no session credential and no engine parameter (refused at save, and refused again here), and writes
# nothing. Only a `public` call looks an entry up; a `scheduled` call reads live and STORES (the refresh, ruling 373
# item 5); an `authenticated` call reads live and stores nothing.
#
# THE KEY is a SHA-256 of the binding id and its digest (editing a binding invalidates what it filled), the
# operation, the assembled parameters, the connection (url, database, login) and the class list. Every parameter the
# request chose must be bounded (a whole number, a decimal or [A-Za-z0-9_-]{1,32}); free text reads live, so a
# visitor cannot widen the key space. The key never holds a visitor key, a session id, an address or a header.
#
# AN ENTRY LIVES as long as the SHORTEST lifetime of the classes it names (a mixed answer is never staler than its
# freshest class; ruling 373 item 1) and is served only while each class's generation is the one it was filled under
# (a purge adds 1; a change of the stock map adds 1 to `stock`).
#
# THE REFILL LOCK. The one request that takes the key's lock refills it. A request that finds the entry expired and the
# lock taken serves the expired entry once, marked `stale`; a request that finds no entry and the lock taken reads
# live and stores nothing. Never during an outage: a read that fails stores nothing and serves nothing stale.
#
# STOCK IS A STATUS (Lazysite::Odoo::ReadCache::Map): a classed answer's stock rows are changed in place into a
# `status` worked out from the site's own map, and the counts are removed, BEFORE the answer is stored and before it
# is returned, on a hit, a miss and a live read alike.
#
# NEVER ACTED ON. A cached value may be shown and may never decide an add, a price, a payment or a write: the basket's
# bindings are refused a class, and the payment start reads live.
#
# NOTHING IS HELD IN MEMORY BETWEEN REQUESTS (the warm-fork rule, lint 272): every function takes what it needs;
# the only package variable is the test seam $FETCH.
#
# FOR TESTS ONLY: $FETCH is a code ref standing in for the read behind a miss, called as ( $binding, \%params ) and
# answering what Lazysite::Odoo::call's read answers ( { ok => 1, report => {...} } ); see through() and
# t/lib/FakeReadSource.pm. Nothing in production sets it.
use strict;
use warnings;
use Digest::SHA                      qw(sha256_hex);
use JSON::PP                         ();
use Lazysite::Util                   qw(log_event);
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Store ();
use Lazysite::Odoo::ReadCache::Map   ();

our $FETCH;

my $J       = JSON::PP->new->canonical->utf8;
my $BOUNDED = qr/\A(?:-?[0-9]{1,15}(?:\.[0-9]{1,6})?|[A-Za-z0-9_-]{1,32})\z/;
my $S       = 'Lazysite::Odoo::ReadCache::Store';

sub _phase {
    return unless $INC{'Lazysite/Timing.pm'};
    Lazysite::Timing::to( $_[0] );
    return;
}

sub _desc {
    return unless $INC{'Lazysite/Timing.pm'};
    Lazysite::Timing::desc( 'cache', $_[0] );
    return;
}

# ---- the key ---------------------------------------------------------------------------------------

sub binding_digest { my ($b) = @_; return sha256_hex( $J->encode($b) ) }

sub connection_digest {
    my ($conn) = @_;
    $conn = {} unless ref $conn eq 'HASH';
    return sha256_hex( join "\0", map { $conn->{$_} // '' } qw(url db login) );
}

# key_inputs( \%binding, \%params, \%conn, \@classes ) -> ( \@inputs, '' ) or ( undef, 'shape' ).
# The list the key is made of, so a test can scan it for what must never be in it.
sub key_inputs {
    my ( $b, $params, $conn, $names ) = @_;
    $params = {} unless ref $params eq 'HASH';
    my %fed = map { $_ => 1 } values %{ $b->{params} || {} };
    for my $p ( sort keys %fed ) {
        next unless exists $params->{$p};
        my $v = $params->{$p};
        return ( undef, 'shape' ) if !defined $v || ref $v || $v !~ $BOUNDED;
    }
    return ( undef, 'shape' ) if grep { ref $params->{$_} } keys %$params;
    return ( [ 'odoo-readcache|1', $b->{id} // '', binding_digest($b), $b->{operation} // '', $J->encode($params), connection_digest($conn), join( ',', @$names ) ], '' );
}

sub key_for {
    my ($inputs) = @_;
    return sha256_hex( join "\x1f", @$inputs );
}

# ---- the stages ------------------------------------------------------------------------------------

# begin( binding, params, ctx (the call's), conn, lz [, now, settings, writes, engine, files, secrets] ) -> \%state or undef.
#
# undef: the binding names no class (or cannot be cached at all): the call goes on exactly as it did.
# state->{state}: `off` (no lookup, no store; a stock answer is still projected), `skip` (read live, store nothing),
# `miss` (read live, then finish() stores), `hit` or `stale` (state->{answer} is the answer; the call stops there).
sub begin {
    my (%o)   = @_;
    my $b     = $o{binding};
    my $names = ref $b eq 'HASH' && ref $b->{cache} eq 'ARRAY' ? $b->{cache} : [];
    return undef unless @$names;
    return undef if $o{writes} || $o{engine} || $o{files} || ( ref $o{secrets} eq 'HASH' && %{ $o{secrets} } );
    my $lz  = $o{lz};
    my $now = $o{now} // time;
    my %st = ( names => $names, project => ( grep { $_ eq 'stock' } @$names ) ? 1 : 0, lz => $lz, now => $now, state => 'off', binding => $b );
    my $set = $o{settings} // Lazysite::Odoo::ReadCache::Class::settings_from_file($lz);
    $st{set} = $set;
    my $life = Lazysite::Odoo::ReadCache::Class::lifetime( $set, $names );
    return \%st unless $life;
    my $mode   = $o{mode} // '';
    my $lookup = $mode eq 'public' ? 1 : 0;
    return \%st unless $lookup || $mode eq 'scheduled';

    my ( $inputs, $why ) = key_inputs( $b, $o{params}, $o{conn}, $names );
    unless ($inputs) {    # a shape that is not bounded reads live and keeps nothing
        $st{state} = 'skip';
        _phase('cache');
        _desc('skip');
        _phase('call');
        return \%st;
    }
    my $key = key_for($inputs);
    my %gen;
    for my $c (@$names) {
        my $g = $S->can('gen')->( $lz, $c );
        return \%st unless defined $g;    # a generation that cannot be read: no cache
        $gen{$c} = $g;
    }
    @st{qw(key gen life)} = ( $key, \%gen, $life );
    $st{max_kb} = $o{max_kb};

    _phase('cache');
    if ( !$lookup ) {    # scheduled: the refresh reads live and stores
        @st{qw(state fill)} = ( 'miss', 1 );
        _phase('call');
        return \%st;
    }
    my ( $e, $est ) = $S->can('get')->( $lz, $key );
    if ($e) {
        my $age = $now - $e->{at};
        my $cur = _same_gen( $e->{gen}, \%gen, $names );
        if ( $cur && $age >= 0 && $age < $life ) {
            $st{answer} = _decorate( $e->{answer}, hit => 1, at => $e->{at}, age => $age );
            $st{state}  = 'hit';
            _desc('hit');
            _phase('render');
            return \%st;
        }
        if ( !$cur ) { _drop_counted( $lz, $key ); $e = undef }
    }
    my $lock = $S->can('lock_try')->( $lz, $key );
    if ($lock) {
        @st{qw(lock state fill)} = ( $lock, 'miss', 1 );
        _desc('miss');
        _phase('call');
        return \%st;
    }
    if ($e) {    # lost the refill lock to an expired entry: serve it once
        $st{answer} = _decorate( $e->{answer}, hit => 1, at => $e->{at}, age => $now - $e->{at}, stale => 1 );
        $st{state} = 'stale';
        _desc('stale');
        _phase('render');
        return \%st;
    }
    $st{state} = 'skip';    # lost the lock and nothing to serve: read live, store nothing
    _desc('skip');
    _phase('call');
    return \%st;
}

sub _same_gen {
    my ( $have, $now, $names ) = @_;
    for my $c (@$names) { return 0 unless defined $have->{$c} && $have->{$c} == $now->{$c} }
    return 1;
}

# A copy of a stored answer carrying how it was served: cached, cached_at, age (and stale).
sub _decorate {
    my ( $answer, %o ) = @_;
    my %a = %$answer;
    $a{ok} = 1;
    if ( ref $a{report} eq 'HASH' ) {
        my %r = %{ $a{report} };
        @r{qw(cached cached_at age)} = ( 1, $o{at}, $o{age} );
        $r{stale}                    = 1 if $o{stale};
        $a{report}                   = \%r;
    }
    return \%a;
}

sub _drop_counted {
    my ( $lz, $key ) = @_;
    my ($size) = $S->can('stat_entry')->( $lz, $key );
    $S->can('drop')->( $lz, $key ) or return;
    $S->can('count_add')->( $lz, -1, -( $size // 0 ) );
    return;
}

# finish( \%state, $answer ) -> $answer, projected and, when the state says so, stored. Called for every classed call
# that read live, whatever came of it; the lock is released here.
sub finish {
    my ( $st, $ans ) = @_;
    return $ans unless $st;
    my $ok = ref $ans eq 'HASH' && $ans->{ok} && ref $ans->{report} eq 'HASH';
    unless ($ok) { _release($st); return $ans } # a failure is never stored and never projected
    my $nostore = 0;
    if ( $st->{project} ) {
        my ( $map, $mst ) = Lazysite::Odoo::ReadCache::Map::load( $st->{lz} );
        if ( !$map ) { $map = Lazysite::Odoo::ReadCache::Map::builtin(); $nostore = 1 }
        Lazysite::Odoo::ReadCache::Map::project( $map, $ans->{report}, {} );
    }
    else { Lazysite::Odoo::ReadCache::Map::strip( $ans->{report} ) }
    if ( $st->{fill} && !$nostore ) {
        _phase('cache');
        my $why = _store( $st, $ans );
        if ( length $why ) {
            $st->{state} = 'skip';
            _desc('skip');
        }
        _phase('render');
    }
    _release($st);
    my %a = %$ans;
    my %r = %{ $a{report} };
    $r{cached} = 0;
    $a{report} = \%r;
    return \%a;
}

sub _release {
    my ($st) = @_;
    close delete $st->{lock} if $st->{lock};
    return;
}

# Stores the answer; '' when it was, else the reason it was not (the answer is served live either way).
sub _store {
    my ( $st, $ans ) = @_;
    my $lz     = $st->{lz};
    my $set    = $st->{set};
    my %answer = ( report => $ans->{report} );
    $answer{fields}  = $ans->{fields}  if ref $ans->{fields};
    $answer{refused} = $ans->{refused} if ref $ans->{refused};
    my $entry = { v => 1, key => $st->{key}, classes => $st->{names}, at => $st->{now} + 0, gen => $st->{gen}, answer => \%answer };
    my $json   = $J->encode($entry);
    my $max_kb = $st->{max_kb} // 2048;
    return _declined( $st, 'size', 'a read cache entry was over odoo_max_kb and is not kept' ) if length $json > $max_kb * 1024;
    my ( $n, $bytes ) = $S->can('count')->($lz);
    return _declined( $st, 'count', 'the read cache count cannot be read, so nothing is kept' ) unless defined $n;
    my ($old_size) = $S->can('stat_entry')->( $lz, $st->{key} );
    my $new = defined $old_size ? 0 : 1;
    return _declined( $st, 'entries', 'the read cache is at its entry cap; the sweep removes the oldest' ) if $new && $n >= $set->{max_entries};
    return _declined( $st, 'bytes', 'the read cache is at its byte cap; the sweep removes the oldest' ) if $bytes + length($json) - ( $old_size // 0 ) > $set->{max_mb} * 1048576;
    my ( $ok, $why, $len ) = $S->can('put')->( $lz, $st->{key}, $entry );
    return _declined( $st, 'write', 'a read cache entry could not be written' ) unless $ok;
    $S->can('count_add')->( $lz, $new, $len - ( $old_size // 0 ) );
    require Lazysite::Odoo::ReadCache::Sweep; # loaded, so the endpoint's housekeeping claims the sweep
    return '';
}

# One WARN per cause per hour, naming the cause and never a value (the stamp is a file's mtime).
sub _declined {
    my ( $st, $cause, $text ) = @_;
    my $stamp = $S->can('root')->( $st->{lz} ) . "/warn-$cause";
    my @s     = stat $stamp;
    if ( !@s || $s[9] < $st->{now} - 3600 ) {
        if ( open my $fh, '>', $stamp ) { close $fh; utime $st->{now}, $st->{now}, $stamp }
        log_event( 'WARN', 'odoo-readcache', $text, cause => $cause );
    }
    if ( $cause eq 'entries' || $cause eq 'bytes' ) {
        require Lazysite::Odoo::ReadCache::Sweep;
        Lazysite::Odoo::ReadCache::Sweep::run_if_due( $st->{lz}, now => $st->{now}, max => 50, settings => $st->{set} );
    }
    return $cause;
}

# through( binding, params, %o ) -> answer. A whole read through the cache with the $FETCH stand-in behind a miss: for
# tests, and for any caller that has the read as a code ref (o{fetch}). %o as begin()'s.
sub through {
    my ( $b, $params, %o ) = @_;
    my $st = begin( binding => $b, params => $params, %o );
    return wantarray ? ( $st->{answer}, $st ) : $st->{answer} if $st && $st->{answer};
    my $fetch = $o{fetch} || $FETCH or die "ReadCache::through has nothing to read with\n";
    my $res   = eval { $fetch->( $b, $params ) };
    my $err   = $@;
    if ($err) { finish( $st, undef ) if $st; die $err }
    $res = finish( $st, $res ) if $st;
    return wantarray ? ( $res, $st ) : $res;
}

# The state words as the call record and Server-Timing carry them.
sub state_of { my ($st) = @_; return $st ? $st->{state} : '' }

1;
