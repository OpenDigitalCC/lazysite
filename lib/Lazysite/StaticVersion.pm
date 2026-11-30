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
# THE HASH IS NOT COMPUTED PER REQUEST. It is kept by the file's (size, mtime,
# inode): in this process, and - because the dev server and the CGI start a
# process per request and a memo that dies with it saves nothing - in one small
# JSON file the caller names (`lazysite/cache/static-hash.json`). A stat that
# differs from the kept one recomputes; a file that cannot be written is not an
# error, the answer is the same and the next request pays again.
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
my %MEMO;       # path => [ size, mtime, inode, hash12 ]
my %DISK;       # cache file => { path => [ size, mtime, inode, hash12 ] }
my $MAX_KEPT = 2000;

sub _stat_key {
    my ($path) = @_;
    my @st = stat $path;
    return unless @st && -f _;
    return ( $st[7], $st[9], $st[1] );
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
    if ( $ok ) { rename $tmp, $cache_file or unlink $tmp }
    else       { unlink $tmp }
    return;
}

# The first 12 hex characters of the file's SHA-256, or undef when it is not a
# readable file. $cache_file is optional.
sub file_hash {
    my ( $path, $cache_file ) = @_;
    return undef unless defined $path && length $path;
    my @key = _stat_key($path) or return undef;

    my $m = $MEMO{$path};
    return $m->[3] if $m && $m->[0] == $key[0] && $m->[1] == $key[1] && $m->[2] == $key[2];

    my $disk;
    if ( defined $cache_file && length $cache_file ) {
        $disk = _load_disk($cache_file);
        my $d = $disk->{$path};
        if ( ref $d eq 'ARRAY' && @$d == 4
            && !grep { !defined $d->[$_] || $d->[$_] ne $key[$_] } 0 .. 2
            && ( $d->[3] // '' ) =~ /\A[0-9a-f]{12}\z/ )
        {
            $MEMO{$path} = [ @key, $d->[3] ];
            return $d->[3];
        }
    }

    open my $fh, '<:raw', $path or return undef;
    my $sha = Digest::SHA->new(256);
    $sha->addfile($fh);
    close $fh;
    my $hash = substr( $sha->hexdigest, 0, 12 );

    # The file may have been written while it was read: keep the answer only for
    # the stat it was read under.
    my @after = _stat_key($path);
    if ( @after && !grep { $after[$_] != $key[$_] } 0 .. 2 ) {
        delete $MEMO{$path} if keys %MEMO > $MAX_KEPT;
        $MEMO{$path} = [ @key, $hash ];
        if ($disk) {
            $disk->{$path} = [ @key, $hash ];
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
