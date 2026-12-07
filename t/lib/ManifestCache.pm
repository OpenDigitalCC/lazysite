package ManifestCache;

# n984: THE RELEASE MANIFEST IS BUILT ONCE PER TREE STATE, NOT ONCE PER TEST FILE.
#
# About 54 test files built the manifest (26 s each, 38 of them one at a time under
# an exclusive lock). The build is a pure function of the tree, so the first test
# that needs it builds it into a cache and the rest copy it.
#
#   cached_manifest()                  -> path of a manifest for THIS tree, built
#                                         if no cache entry matches its state
#   cached_manifest( root => $dir )    -> the same for another tree (a scratch tree)
#
# THE KEY is a digest of what the builder reads: every file under the root that
# the classification does not exclude (path and content, by the same rules the
# builder applies), the classification file itself, the builder script and the
# VERSION file. Add, remove or edit any one and the key changes: the old entry is
# not trusted, it is not looked at. A cache file that does not parse is rebuilt too.
#
# A REFUSED BUILD IS A FAILURE THAT NAMES ITS CAUSE. This dies with the builder's
# own words (the unclassified files it lists), never returns nothing for a caller
# to turn into a skip.
#
# The cache lives outside the tree: $LAZYSITE_MANIFEST_CACHE, else a per-user
# directory under the temp dir. Entries are <root digest>-<tree digest>.json; a
# build removes the other entries of its own root, so the directory does not grow.

use strict;
use warnings;
use Exporter 'import';
use Cwd            ();
use Digest::SHA    ();
use Fcntl          qw(:flock);
use File::Basename qw(dirname);
use File::Copy     ();
use File::Find     ();
use File::Path     qw(make_path);
use File::Spec     ();
use JSON::PP       ();
use POSIX          ();

our @EXPORT_OK = qw(cached_manifest manifest_cache_key manifest_cache_dir);

sub manifest_cache_dir {
    return $ENV{LAZYSITE_MANIFEST_CACHE}
        if defined $ENV{LAZYSITE_MANIFEST_CACHE} && length $ENV{LAZYSITE_MANIFEST_CACHE};
    return File::Spec->catdir( File::Spec->tmpdir, "lazysite-manifest-cache-$<" );
}

sub _slurp {
    my ($p) = @_;
    open my $fh, '<:raw', $p or die "ManifestCache: cannot read $p: $!\n";
    local $/;
    return <$fh>;
}

# The digest of the tree state the builder reads.
sub manifest_cache_key {
    my (%o) = @_;
    my $root = Cwd::abs_path( $o{root} ) // die "ManifestCache: no such root $o{root}\n";
    my $cfgf = $o{config} // "$root/dist/config/classification.json";
    my $cfg  = JSON::PP::decode_json( _slurp($cfgf) );
    my @exclude = @{ $cfg->{exclude} || [] };

    my $d = Digest::SHA->new('sha256');
    $d->add( "root\0$root\0" );
    my @rel;
    File::Find::find(
        {
            no_chdir => 1,
            # Do not descend into .git: the classification excludes it, and it is large.
            preprocess => sub { return grep { $_ ne '.git' } @_ },
            wanted => sub {
                return unless -f $_;
                ( my $r = $_ ) =~ s{^\Q$root\E/?}{};
                return unless length $r;
                return if $r =~ m{\A\.[^/]*\z};    # a root dotfile is tooling state
                for my $pat (@exclude) { return if $r =~ /$pat/ }
                push @rel, $r;
            },
        },
        $root,
    );
    for my $r ( sort @rel ) {
        my $f = Digest::SHA->new('sha256');
        $f->addfile( "$root/$r", 'b' );
        $d->add( "$r\0" . $f->hexdigest . "\0" );
    }
    # The inputs that are excluded from the manifest but decide it.
    for my $x ( $cfgf, "$root/tools/build-manifest.pl", "$root/VERSION" ) {
        next unless -f $x;
        my $f = Digest::SHA->new('sha256');
        $f->addfile( $x, 'b' );
        $d->add( "input\0$x\0" . $f->hexdigest . "\0" );
    }
    return $d->hexdigest;
}

sub cached_manifest {
    my (%o) = @_;
    my $root = Cwd::abs_path( $o{root} // _own_root() ) // die "ManifestCache: no such root\n";
    my $dir  = $o{cache_dir} // manifest_cache_dir();
    make_path( $dir, { mode => 0700 } ) unless -d $dir;
    my $tag  = substr( Digest::SHA::sha256_hex($root), 0, 12 );
    my $key  = manifest_cache_key( %o, root => $root );
    my $hit  = "$dir/$tag-$key.json";
    return $hit if _valid($hit);

    # One builder at a time per cache; the second waits, then finds the first's entry.
    open my $lk, '>>', "$dir/lock" or die "ManifestCache: cannot open $dir/lock: $!\n";
    flock( $lk, LOCK_EX ) or die "ManifestCache: cannot lock $dir/lock: $!\n";
    return $hit if _valid($hit);

    my $tmp = "$hit.tmp.$$";
    my $err = "$hit.err.$$";
    my $rc  = _build( $root, $tmp, $err );
    my $said = -f $err ? _slurp($err) : '';
    unlink $err;
    if ( $rc != 0 || !_valid($tmp) ) {
        unlink $tmp;
        die "ManifestCache: tools/build-manifest.pl refused to build the manifest for $root "
            . "(exit " . ( $rc >> 8 ) . "), so every test that needs one cannot run. "
            . "Its own words:\n$said";
    }
    rename $tmp, $hit or die "ManifestCache: cannot place $hit: $!\n";
    for my $old ( glob("$dir/$tag-*.json") ) { unlink $old unless $old eq $hit }
    return $hit;
}

sub _own_root {
    return dirname( dirname( dirname( Cwd::abs_path(__FILE__) ) ) );
}

sub _valid {
    my ($p) = @_;
    return 0 unless -s $p;
    my $m = eval { JSON::PP::decode_json( _slurp($p) ) };
    return ref $m eq 'HASH' && ref $m->{files} eq 'ARRAY' && @{ $m->{files} } ? 1 : 0;
}

sub _build {
    my ( $root, $out, $err ) = @_;
    my $pid = fork;
    die "ManifestCache: cannot fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        open STDOUT, '>', '/dev/null' or POSIX::_exit(127);
        open STDERR, '>', $err        or POSIX::_exit(127);
        { no warnings 'exec'; exec $^X, "$root/tools/build-manifest.pl", '--staged', $root, '--out', $out; }
        POSIX::_exit(127);
    }
    waitpid $pid, 0;
    return $?;
}

1;
