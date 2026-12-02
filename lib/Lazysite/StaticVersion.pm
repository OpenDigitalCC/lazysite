package Lazysite::StaticVersion;

# SM1533: IS THIS `?v=` THIS FILE'S OWN HASH? One answer, asked by every path that
# serves a static file and sets its Cache-Control: the processor's static handler
# and its extension-asset handler (which the pool, the CGI and the auth wrapper
# all run), and the dev server's own static path.
#
# A URL whose `?v=` is the first 12 hex characters of the file's SHA-256 names
# THESE BYTES: a changed file has another hash, so another URL, and the one asked
# for can be kept for a year. A `?v=` that is anything else - a stale hash, a
# typed number, an empty value - names nothing the server can check and gets the
# ordinary revalidating header. The hash is the file's content, never its time
# stamp, so no file is cached past a change.
#
# THE HASH IS NOT COMPUTED PER REQUEST. It is kept by the file's identity
# (device, inode, size, mtime and ctime, the last two at the clock's own
# resolution, as the pooled worker keys its parsed conf: SM1512 R3's
# _conf_snapshot): in this process, and - because the dev server and the CGI
# start a process per request and a memo that dies with it saves nothing - in one
# small JSON file the caller names (`lazysite/cache/static-hash.json`). A stat
# that differs from the kept one recomputes; a file that cannot be written is not
# an error, the answer is the same and the next request pays again.
#
# A FILE WRITTEN IN THE LAST QUARTER SECOND IS NOT KEPT (two seconds where
# Time::HiRes is missing): a second write of the same size inside the clock's
# tick would leave the key as it was, and the old hash would then be taken for
# the new bytes and kept a year at an address that no longer names them.
#
# WHAT THIS DOES NOT DECIDE. Whether the file may be cached by anyone at all.
# A path the access rules protect, or an address limit governs, is `no-store`
# before this is asked (_static_cache_control), and never `public`: a hash that
# matches is a statement about the bytes, not about who may read them.
#
# LOADED ONLY WHEN A STATIC IS ASKED FOR WITH A 12-HEX `v=`: the processor's
# cached-page path does not load it (ADR 0001, t/lint/215), and a request with
# no such token never reaches it.
use strict;
use warnings;
use Digest::SHA ();

# The engine's own assets that the layout and the app shell link with the engine
# version (processor _is_engine_asset's list, without the extensions').
my @ENGINE_ASSETS = qw(lazysite-chrome.css lazysite-chrome.js lazysite-data.js
    lazysite-account.js lazysite-app.js);

# Not about a request: what a stat said and what the bytes hashed to, so a file
# that has not changed is not read again. Checked against the file's stat on
# every use, never trusted past it.
my %MEMO;     # path => [ key (5 strings), hash12 ]
my %DISK;     # cache file => { path => [ key (5 strings), hash12 ] }
my $MAX_KEPT = 2000;
my $HIRES;    # 1 when Time::HiRes::stat is there, 0 when not, undef: not asked yet

# The identity of the file now, as five strings, and the newer of its two times.
sub _stat_key {
    my ($path) = @_;
    $HIRES //= eval { require Time::HiRes; defined &Time::HiRes::stat ? 1 : 0 } || 0;
    my @st = $HIRES ? Time::HiRes::stat($path) : stat $path;
    return unless @st && ( $st[2] & 0170000 ) == 0100000;    # a regular file
    my @key = ( $st[0], $st[1], $st[7], sprintf( '%.9f', $st[9] ), sprintf( '%.9f', $st[10] ) );
    return ( \@key, $st[9] > $st[10] ? $st[9] : $st[10] );
}

sub _same_key {
    my ( $a, $b ) = @_;
    return 0 unless ref $a eq 'ARRAY' && ref $b eq 'ARRAY' && @$a == @$b;
    return ( grep { !defined $a->[$_] || !defined $b->[$_] || $a->[$_] ne $b->[$_] } 0 .. $#$a ) ? 0 : 1;
}

# Too new to tell from the next write of the same size.
sub _racy {
    my ($newest) = @_;
    return $HIRES ? ( Time::HiRes::time() - $newest < 0.25 ? 1 : 0 ) : ( time - $newest < 2 ? 1 : 0 );
}

sub _load_disk {
    my ($cache_file) = @_;
    return $DISK{$cache_file} if $DISK{$cache_file};
    my $h = {};
    if ( open my $fh, '<', $cache_file ) {
        local $/;
        my $j = <$fh>;
        close $fh;
        require JSON::PP;
        my $d = eval { JSON::PP::decode_json($j) };
        $h = $d if ref $d eq 'HASH';
    }
    return $DISK{$cache_file} = $h;
}

sub _store_disk {
    my ( $cache_file, $h ) = @_;
    ( my $dir = $cache_file ) =~ s{/[^/]*\z}{};
    return unless -d $dir && -w _;
    %$h = () if keys %$h > $MAX_KEPT;
    require JSON::PP;
    my $tmp = "$cache_file.$$.tmp";
    open my $fh, '>', $tmp or return;
    my $ok = print {$fh} JSON::PP->new->canonical->encode($h);
    $ok = close($fh) && $ok;
    if ($ok) { rename $tmp, $cache_file or unlink $tmp }
    else     { unlink $tmp }
    return;
}

# The first 12 hex characters of the file's SHA-256, or undef when it is not a
# readable file. $cache_file is optional.
sub file_hash {
    my ( $path, $cache_file ) = @_;
    return undef unless defined $path && length $path;
    my ( $key, $newest ) = _stat_key($path) or return undef;

    my $m = $MEMO{$path};
    return $m->[1] if $m && _same_key( $m->[0], $key );

    my $disk;
    if ( defined $cache_file && length $cache_file ) {
        $disk = _load_disk($cache_file);
        my $d = $disk->{$path};
        if ( ref $d eq 'ARRAY' && @$d == 6
            && _same_key( [ @{$d}[ 0 .. 4 ] ], $key )
            && ( $d->[5] // '' ) =~ /\A[0-9a-f]{12}\z/ )
        {
            $MEMO{$path} = [ $key, $d->[5] ];
            return $d->[5];
        }
    }

    open my $fh, '<:raw', $path or return undef;
    my $sha = Digest::SHA->new(256);
    $sha->addfile($fh);
    close $fh;
    my $hash = substr( $sha->hexdigest, 0, 12 );

    # The file may have been written while it was read: keep the answer only for
    # the stat it was read under, and only for a file old enough that a later
    # write must move the stat.
    my ($after) = _stat_key($path);
    if ( $after && _same_key( $after, $key ) && !_racy($newest) ) {
        delete $MEMO{$path} if keys %MEMO > $MAX_KEPT;
        $MEMO{$path} = [ $key, $hash ];
        if ($disk) {
            $disk->{$path} = [ @$key, $hash ];
            _store_disk( $cache_file, $disk );
        }
    }
    return $hash;
}

# True when $v is exactly the 12-hex hash of the file at $path.
sub hash_matches {
    my ( $path, $v, $cache_file ) = @_;
    return 0 unless defined $v && $v =~ /\A[0-9a-f]{12}\z/;
    my $h = file_hash( $path, $cache_file );
    return ( defined $h && $h eq $v ) ? 1 : 0;
}

# R3: THE VERSION OF A SITE THAT HAS NO .install-state.json (the dev server, a
# checkout run in place). The installed version is what the layout links the
# engine's assets with; with none installed the link carried an empty `?v=` and
# no URL could ever be kept. This is the same job done from the bytes: a string
# that is stable while the engine's assets are, and different when any of them
# changes - so a year-long cache is safe. 'dev-' and 12 hex of a hash over each
# asset's name and own hash, in the order above; an asset the site does not have
# is left out. Empty when the site has none of them.
sub dev_version {
    my ( $docroot, $cache_file ) = @_;
    return '' unless defined $docroot && length $docroot;
    my @parts;
    for my $name (@ENGINE_ASSETS) {
        my $h = file_hash( "$docroot/assets/$name", $cache_file );
        push @parts, "$name:$h\n" if defined $h;
    }
    return '' unless @parts;
    return 'dev-' . substr( Digest::SHA::sha256_hex( join '', @parts ), 0, 12 );
}

1;
