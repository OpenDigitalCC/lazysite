#!/usr/bin/perl
# lazysite-site-move.pl - move ONE site, with everything it holds, as one file
# (SM1361, "move to a domain"; rulings 201, 205, 208, 210).
#
# A site in a container is a folder of three trees (NAME/html, NAME/html-lazysite,
# NAME/html-lazysite-private); a site on Hestia is the same three beside its
# public_html. This tool packs those three into one .tar.gz and lays them again,
# anywhere, so the same file moves a site to its own domain, to Hestia, or back.
# What it carries is everything: pages, content history, accounts and their
# secrets, data tables, form submissions, the client room, settings. The
# package is therefore as secret as the site's own tree: keep it as that.
#
# Usage:
#   lazysite-site-move.pl export --docroot D --out FILE [--host H] [--dry-run]
#       Pack the site at D. Refuses (writes nothing) when a tree cannot be read,
#       holds a symlink, or the install state is damaged. --dry-run lists what
#       would move.
#   lazysite-site-move.pl import --docroot D --package FILE [--domain H] [--dry-run]
#       Lay a package at D. The target is a site that does not exist, or a
#       fresh one (no accounts, no content history). Every check runs before
#       anything is touched; the trees are then swapped in, and put back if any
#       swap fails. What the target held is kept beside it as
#       NAME.before-import-STAMP (delete it yourself when you are sure).
#       --domain rewrites the old host in site_name, site_url and domain.
#   lazysite-site-move.pl rehost --docroot D [--from OLD] --to NEW [--dry-run]
#       The same rewrite alone, for a site that changes its domain in place.
#       Without --from, OLD is the host the site's conf names (site_url's host,
#       else site_name). `install.pl --restore-full --domain NEW` runs this verb
#       too (SM1600), so a restored site is renamed as `lazysite-sites move` renames
#       one: one implementation.
#
# Exit 0 done; 1 refused or failed (the message says what and the remedy, and
# nothing was changed); 2 bad usage. Runs as the site user, never root (`install.pl --restore-full`,
# run as root, runs `rehost` as the owner of the site's conf).
use strict;
use warnings;
use Cwd            ();
use File::Basename qw(dirname basename);
use File::Find     ();
use File::Path     qw(make_path remove_tree);
use JSON::PP       ();
use POSIX          qw(strftime);
use Fcntl          qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);

BEGIN {
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}
use Lazysite::Paths   ();
use Lazysite::Private ();

my $ENGINE_ROOT = Cwd::abs_path( dirname( Cwd::abs_path(__FILE__) ) . '/..' );

sub usage {
    my ($rc) = @_;
    open my $fh, '<', __FILE__ or exit 2;
    while (<$fh>) {
        next if $. == 1;
        last unless /^# ?(.*)$/;
        print { $rc ? *STDERR : *STDOUT } "$1\n";
    }
    exit $rc;
}

sub refuse {
    my ($msg) = @_;
    $msg =~ s/\n?\z/\n/;
    print {*STDERR} "lazysite-site-move: $msg";
    exit 1;
}

my $verb = shift @ARGV // '';
usage(2) if $verb eq '' || $verb =~ /^-/;
my %opt;
while (@ARGV) {
    my $a = shift @ARGV;
    if ( $a eq '--dry-run' ) { $opt{dry} = 1; next }
    if ( $a =~ /^--(docroot|out|host|package|domain|from|to)$/ ) {
        $opt{$1} = shift @ARGV;
        usage(2) unless defined $opt{$1};
        next;
    }
    print {*STDERR} "lazysite-site-move: unknown argument '$a'\n";
    usage(2);
}
usage(2) unless defined $opt{docroot} && length $opt{docroot};
refuse("refusing to run as root: the trees would be made root's. Run it as the site's user.")
    if $> == 0 || $ENV{LAZYSITE_SITE_MOVE_FAKE_ROOT}; # the variable is a test seam: it only refuses more
( my $docroot = $opt{docroot} ) =~ s{/+\z}{};

if    ( $verb eq 'export' ) { do_export() }
elsif ( $verb eq 'import' ) { do_import() }
elsif ( $verb eq 'rehost' ) { do_rehost() }
else { print {*STDERR} "lazysite-site-move: unknown verb '$verb'\n"; usage(2) }
exit 0;

# ---------------------------------------------------------------------------

# The three trees of a site at $d: name => path, and whether the engine tree is
# inside the docroot (the Hestia default) or beside it (the container's).
sub trees_of {
    my ($d) = @_;
    my $e = Lazysite::Paths::lazysite_dir($d);
    return {
        docroot  => $d,
        engine   => $e,
        private  => Lazysite::Private::private_root($d),
        internal => ( $e eq Lazysite::Paths::internal_lazysite_dir($d) ? 1 : 0 ),
    };
}

# Files, bytes and the first symlink in a tree (a link is never packed: it
# could point anywhere on the machine that lays the package).
sub survey {
    my ( $root, @skip ) = @_;
    my %r = ( files => 0, bytes => 0, link => undef );
    return \%r unless -d $root;
    File::Find::find(
        { no_chdir => 1,
            wanted => sub {
                my $p = $File::Find::name;
                for my $s (@skip) {
                    if ( $p eq $s || index( $p, "$s/" ) == 0 ) { $File::Find::prune = 1; return }
                }
                my @st = lstat $p or return;
                if ( -l _ ) { $r{link} //= $p; return }
                return if -d _;
                $r{files}++;
                $r{bytes} += $st[7];
            },
        },
        $root
    );
    return \%r;
}

sub slurp_json {
    my ($f) = @_;
    open my $fh, '<:raw', $f or return undef;
    local $/;
    my $raw = <$fh>;
    close $fh;
    return eval { JSON::PP::decode_json($raw) };
}

sub conf_value {
    my ( $conf, $key ) = @_;
    open my $fh, '<', $conf or return undef;
    while (<$fh>) {
        return $1 if /^\Q$key\E\s*:\s*(.*?)\s*$/;
    }
    return undef;
}

# The host a site's conf names: site_url's host, else site_name when it is one.
sub host_of_conf {
    my ($conf) = @_;
    my $u = conf_value( $conf, 'site_url' );
    return $1 if defined $u && $u =~ m{^[^/\s]*://([A-Za-z0-9][A-Za-z0-9.-]*)};
    my $n = conf_value( $conf, 'site_name' );
    return $n if defined $n && $n =~ /^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}$/;
    return '';
}

sub vercmp {
    my ( $x, $y ) = @_;
    my @x = split /\./, $x;
    my @y = split /\./, $y;
    while ( @x || @y ) {
        my ( $p, $q ) = ( shift(@x) // 0, shift(@y) // 0 );
        $p =~ s/\D.*//;
        $q =~ s/\D.*//;
        return $p <=> $q if ( $p || 0 ) != ( $q || 0 );
    }
    return 0;
}

sub engine_version {
    open my $fh, '<', "$ENGINE_ROOT/VERSION" or return '';
    my $v = <$fh> // '';
    $v =~ s/\s+//g;
    return $v;
}

# What a tree holds that an operator would grieve over: said before a move.
sub facts_of {
    my ($t) = @_;
    my $e = $t->{engine};
    my %f;
    $f{accounts} = ( -s "$e/auth/users" ) ? 1 : 0;
    $f{history}  = ( -f "$e/git/HEAD" )   ? 1 : 0;
    my @tables = glob("$e/db/tables/*.yaml");
    $f{tables}      = scalar @tables;
    $f{submissions} = scalar( () = glob("$e/forms/*") );
    return \%f;
}

# ---------------------------------------------------------------------------
# export

sub do_export {
    my $out = $opt{out} // '';
    usage(2)                                        unless length $out;
    refuse("no site at $docroot (not a directory)") unless -d $docroot;
    my $t = trees_of($docroot);
    my $e = $t->{engine};
    refuse("$docroot holds no installed site: $e has no lazysite.conf")
        unless -f "$e/lazysite.conf";
    my $state;
    my $synth = 0;
    if ( -e "$e/.install-state.json" ) {
        $state = slurp_json("$e/.install-state.json");
        refuse( "the install state ($e/.install-state.json) cannot be read as a lazysite install state.\n"
                . "  Run: lazysite check --docroot $docroot  (it names the fault); nothing was packed." )
            unless ref $state eq 'HASH' && length( $state->{version} // '' );
    }
    else {
        # SM1547 item 7: a site the dev server runs (lazysite-server.pl) has a conf and
        # no install state. It is packed at this engine's version, with a state written
        # into the package (never into the site), so the import and the container's
        # first start read it as any other site's.
        my $v = engine_version();
        refuse( "$docroot has a lazysite.conf and no install state ($e/.install-state.json), and this engine's version cannot be read\n"
                . "  ($ENGINE_ROOT/VERSION). Run: perl install.pl --docroot $docroot --mode provision  to install it, then export again;\n"
                . "  nothing was packed." )
            unless length $v;
        $state = { version => $v, files => {}, exported_without_install_state => JSON::PP::true };
        $synth = 1;
    }
    refuse("$out exists; name a file that does not") if -e $out;
    refuse("the package would be written into the site's own tree ($out)")
        if index( Cwd::abs_path( dirname($out) ) // '', $docroot ) == 0
        || index( Cwd::abs_path( dirname($out) ) // '', $e ) == 0;

    my @skip_e = ( "$e/cache", "$e/backups" );
    my %svy    = (
        docroot => survey( $docroot, ( $t->{internal} ? ($e) : () ) ),
        engine  => survey( $e,       @skip_e ),
        private => survey( $t->{private} ),
    );
    for my $k (qw(docroot engine private)) {
        refuse( "the $k tree holds a symlink ($svy{$k}{link}); a link is never moved.\n"
                . "  Replace it with the real file, then export again. Nothing was packed." )
            if defined $svy{$k}{link};
    }
    my $host  = $opt{host} // host_of_conf("$e/lazysite.conf");
    my $facts = facts_of($t);

    printf "site %s (version %s, host %s)\n", $docroot, $state->{version}, $host || '-';
    printf "  %-8s %7d files %10d bytes  %s\n", $_, $svy{$_}{files}, $svy{$_}{bytes}, $t->{$_} for qw(docroot engine private);
    print "  note: no install state in the site (a dev-server site): the package carries one at version $state->{version}\n" if $synth;
    printf "  carries: %s accounts, %s content history, %d data tables, %d form submission files\n",
        ( $facts->{accounts} ? 'the' : 'no' ), ( $facts->{history} ? 'the' : 'no' ), $facts->{tables}, $facts->{submissions};
    if ( $opt{dry} ) {
        print "dry run: nothing written\n";
        return;
    }

    my $manifest = {
        lazysite_site_package => 1,
        version               => $state->{version},
        host                  => $host,
        created               => strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
        layout                => ( $t->{internal} ? 'internal' : 'external' ),
        trees => { map { $_ => { files => $svy{$_}{files}, bytes => $svy{$_}{bytes} } } keys %svy },
        carries => $facts,
    };
    my $part = "$out.part.$$";
    my $mdir = "$part.manifest";
    make_path($mdir) or refuse("cannot make $mdir: $!");
    open my $mf, '>', "$mdir/MANIFEST.json" or refuse("cannot write the manifest: $!");
    print {$mf} JSON::PP->new->canonical->pretty->encode($manifest);
    close $mf;
    if ($synth) {
        open my $sf, '>', "$mdir/.install-state.json" or refuse("cannot write the install state: $!");
        print {$sf} JSON::PP->new->canonical->encode($state), "\n";
        close $sf;
    }

    my ( $eleaf, $pleaf ) = ( basename($e), basename( $t->{private} ) );
    for my $leaf ( $eleaf, $pleaf ) {
        refuse("the name '$leaf' has characters a package cannot carry (use letters, digits, . _ -). Nothing was packed.")
            unless $leaf =~ /^[A-Za-z0-9._-]+$/;
    }
    my ( @excl, @members );
    if ( $t->{internal} ) {
        @excl = ( '--exclude=./lazysite', '--exclude=lazysite/cache', '--exclude=lazysite/backups' );
        @members = ( '.', 'lazysite' );
    }
    else {
        @excl    = ( "--exclude=../$eleaf/cache", "--exclude=../$eleaf/backups" );
        @members = ( '.',                         "../$eleaf" );
    }
    push @members, "../$pleaf" if -d $t->{private};
    ( my $pq = quotemeta $pleaf ) =~ s/\\-/-/g;
    ( my $eq = quotemeta $eleaf ) =~ s/\\-/-/g;
    my @tr = (
        q{--transform=s,^\.install-state\.json$,engine/.install-state.json,},
        q{--transform=s,^\.\(/\|$\),docroot\1,},
        "--transform=s,^\\(\\.\\./\\)\\?$pq\\(/\\|\$\\),private\\2,",
        "--transform=s,^\\(\\.\\./\\)\\?$eq\\(/\\|\$\\),engine\\2,",
        q{--transform=s,^lazysite\(/\|$\),engine\1,},
    );
    my @args = ( 'tar', '-czf', $part, '--exclude=*.tmp.[0-9]*', @excl, @tr,
        '-C', $mdir, 'MANIFEST.json', ( $synth ? '.install-state.json' : () ), '-C', $docroot, @members );

    my $rc = run_tar(@args);
    remove_tree($mdir);
    if ( $rc > 1 || !-s $part ) {
        unlink $part;
        refuse("tar failed (exit $rc); nothing was written to $out");
    }
    unless ( system( 'gzip', '-tq', $part ) == 0 ) {
        unlink $part;
        refuse("the package did not verify as a finished archive; nothing was written to $out");
    }
    chmod 0600, $part;    # it holds the accounts and their secrets
    rename $part, $out or do { unlink $part; refuse("cannot place $out: $!") };
    require Digest::SHA;
    my $sha = Digest::SHA->new(256)->addfile( $out, 'b' )->hexdigest;
    if ( open my $sf, '>', "$out.sha256" ) { print {$sf} "$sha  " . basename($out) . "\n"; close $sf }
    printf "wrote %s (%d bytes, sha256 %s)\n", $out, -s $out, substr( $sha, 0, 16 );
    return;
}

# tar's own warnings ("removing leading ../") are not faults; its exit is.
sub run_tar {
    my @args = @_;
    my $pid  = fork();
    refuse("cannot fork tar: $!") unless defined $pid;
    if ( !$pid ) {
        open STDERR, '>', '/dev/null' or exit 127;
        exec(@args) or exit 127;
    }
    waitpid $pid, 0;
    return $? >> 8;
}

# ---------------------------------------------------------------------------
# import

sub do_import {
    my $pkg = $opt{package} // '';
    usage(2)                     unless length $pkg;
    refuse("no package at $pkg") unless -f $pkg;
    refuse("'$pkg' is not a finished archive (it is empty, or stops part way). Nothing was changed.")
        unless -s $pkg && system( 'gzip', '-tq', $pkg ) == 0;
    if ( -f "$pkg.sha256" ) {
        require Digest::SHA;
        open my $sf, '<', "$pkg.sha256" or refuse("cannot read $pkg.sha256: $!");
        my ($want) = ( <$sf> // '' ) =~ /^([0-9a-f]{64})/;
        close $sf;
        my $got = Digest::SHA->new(256)->addfile( $pkg, 'b' )->hexdigest;
        refuse("the package does not match its digest ($pkg.sha256): it changed after it was written. Nothing was changed.")
            unless defined $want && $want eq $got;
    }

    my $mraw = qx(tar -xzOf \Q$pkg\E MANIFEST.json 2>/dev/null);
    my $m    = eval { JSON::PP::decode_json($mraw) };
    refuse("'$pkg' is not a lazysite site package (no readable MANIFEST.json). Nothing was changed.")
        unless ref $m eq 'HASH' && $m->{lazysite_site_package};

    # Every member named, and vetted, before one is written.
    open my $lh, '-|', 'tar', '-tzvf', $pkg or refuse("cannot list $pkg: $!");
    my $n = 0;
    while ( my $l = <$lh> ) {
        chomp $l;
        my ( $type, $name ) = $l =~ /^(.)\S{9}\s+\S+\s+\d+\s+\d{4}-\d\d-\d\d\ \d\d:\d\d(?::\d\d)?\s(.*)$/x
            or refuse("cannot read the package listing line: $l");
        refuse("the package holds a '$type' member ($name); only files and directories are laid. Nothing was changed.")
            unless $type eq '-' || $type eq 'd';
        refuse("the package holds the member '$name', which leaves the site's trees. Nothing was changed.")
            if $name =~ m{(?:^|/)\.\.(?:/|$)} || $name =~ m{^/}
            || $name !~ m{^(?:MANIFEST\.json|\./?|docroot(?:/|$)|engine(?:/|$)|private(?:/|$))}x;
        $n++;
    }
    close $lh;
    refuse("the package is empty. Nothing was changed.") unless $n;

    my ( $have, $want ) = ( engine_version(), $m->{version} // '' );
    refuse( "the package is at version $want and this engine is $have: an older engine is never run on newer state.\n"
            . "  Move it to a site on $want or later. Nothing was changed." )
        if length $have && length $want && vercmp( $want, $have ) > 0;

    # The target.
    my $t = trees_of($docroot);
    my ( $d, $e, $p ) = ( $docroot, $t->{engine}, $t->{private} );
    if ( !-d $d ) {
        $e = Lazysite::Paths::external_lazysite_dir($d); # a new site is laid beside, as the container does
    }
    elsif ( ( $m->{layout} // '' ) eq 'internal' || $t->{internal} ) {
        $e = Lazysite::Paths::internal_lazysite_dir($d) if $t->{internal};
    }
    if ( -d $d ) {
        refuse( "the target has accounts ($e/auth/users): a package is laid over a fresh site only.\n"
                . "  Nothing was changed. Provision an empty site and import into that." )
            if -s "$e/auth/users";
        refuse("the target has a content history ($e/git): a package is laid over a fresh site only. Nothing was changed.")
            if -f "$e/git/HEAD";
    }

    my $domain = $opt{domain};
    refuse("'$domain' is not a host name") if defined $domain && $domain !~ /^[A-Za-z0-9][A-Za-z0-9.-]*$/;

    printf "package %s (version %s, from %s, written %s)\n", $pkg, $want, ( $m->{host} || '-' ), $m->{created} // '?';
    for my $k (qw(docroot engine private)) {
        my $tr = $m->{trees}{$k} // {};
        printf "  %-8s %7d files %10d bytes  -> %s%s\n", $k, $tr->{files} // 0, $tr->{bytes} // 0,
            ( $k eq 'docroot' ? $d : $k eq 'engine' ? $e : $p ), ( -d ( $k eq 'docroot' ? $d : $k eq 'engine' ? $e : $p ) ? '  (replaces what is there; kept beside)' : '' );
    }
    printf "  host: %s\n", ( defined $domain ? ( $m->{host} || '-' ) . " -> $domain" : 'kept as the package has it' );
    if ( $opt{dry} ) {
        print "dry run: nothing written\n";
        return;
    }

    my $parent = dirname($d);
    make_path($parent) unless -d $parent;
    my $stage = "$parent/.import-" . basename($d) . ".$$";
    refuse("$stage exists") if -e $stage;
    make_path($stage) or refuse("cannot make $stage: $!");
    my $rc = system( 'tar', '-xzpf', $pkg, '-C', $stage, '--no-same-owner' );
    if ($rc) {
        remove_tree($stage);
        refuse( "the package did not unpack (tar exit " . ( $rc >> 8 ) . "). Nothing was changed." );
    }
    for my $need ( 'engine/lazysite.conf', 'engine/.install-state.json', 'docroot' ) {
        next if -e "$stage/$need";
        remove_tree($stage);
        refuse("the package holds no $need. Nothing was changed.");
    }
    if ( defined $domain && length( $m->{host} // '' ) ) {
        set_host( "$stage/engine/lazysite.conf", $m->{host}, $domain );
    }

    # Swap, and put back what was moved if a step fails.
    my $stamp = strftime( '%Y%m%dT%H%M%SZ', gmtime ) . ".$$";
    my @done;
    my %at = ( docroot => $d, engine => $e, private => $p );
    my $failed;
    for my $k (qw(docroot engine private)) {
        next unless -d "$stage/$k";
        my $dst = $at{$k};
        my $aside;
        if ( -e $dst ) {
            $aside = "$dst.before-import-$stamp";
            unless ( rename $dst, $aside ) { $failed = "cannot move $dst aside: $!"; last }
            push @done, [ 'aside', $dst, $aside ];
        }
        make_path( dirname($dst) ) unless -d dirname($dst);
        unless ( rename "$stage/$k", $dst ) {
            $failed = "cannot lay $dst: $!";
            last;
        }
        push @done, [ 'laid', $dst, undef ];
    }
    if ( defined $failed ) {
        for my $s ( reverse @done ) {
            if    ( $s->[0] eq 'laid' )  { remove_tree( $s->[1] ) }
            elsif ( $s->[0] eq 'aside' ) { rename $s->[2], $s->[1] }
        }
        remove_tree($stage);
        refuse("$failed. Everything moved was put back; the site is as it was.");
    }
    my @keys = @{ tighten_keys( $e, $p, $d ) };
    remove_tree($stage);
    printf "key files made 0600: %s\n", join( ', ', @keys ) if @keys;
    printf "laid %s\n", join ', ', map { $at{$_} } grep { -d $at{$_} } qw(docroot engine private);
    for my $s (@done) { printf "kept beside it: %s\n", $s->[2] if $s->[0] eq 'aside' }
    return;
}

# SM1547 item 6: a key file is 0600 whatever the package's tar left it (a package made by
# hand, or unpacked by a umask that widened it), and the health check refuses one that is
# not. Every `*.key` file in a laid tree is made so, wherever in the tree it is and whichever
# extension keeps it: core names no extension. Returns the paths.
sub tighten_keys {
    my (@roots) = @_;
    my %seen;
    my @done;
    my $fix = sub {
        my ($p) = @_;
        my @st = lstat $p or return;
        return if -l _ || !-f _ || $seen{$p}++;
        return unless ( $st[2] & 07777 ) != 0600;
        push @done, $p if chmod 0600, $p;
    };
    for my $r ( grep { defined && -d } @roots ) {
        File::Find::find( { no_chdir => 1, wanted => sub { $fix->($File::Find::name) if /\.key\z/ } }, $r );
    }
    my @sorted = sort @done;
    return \@sorted;
}

# ---------------------------------------------------------------------------
# rehost: the old host in site_name, site_url and domain, as the new one.

sub set_host {
    my ( $conf, $from, $to ) = @_;
    open my $in, '<:raw', $conf or refuse("cannot read $conf: $!");
    my @lines = <$in>;
    close $in;
    my @changed;
    for (@lines) {
        next unless /^(site_name|site_url|domain)(\s*:\s*)(.*?)(\s*)$/;
        my ( $k, $sep, $v, $tail ) = ( $1, $2, $3, $4 );
        my $n = $v =~ s/(?<![A-Za-z0-9.-])\Q$from\E(?![A-Za-z0-9.-])/$to/g;
        next unless $n;
        $_ = "$k$sep$v$tail";
        $_ .= "\n" unless /\n\z/;
        push @changed, $k;
    }
    return () unless @changed;
    # SM1600: the temp file is made new (O_EXCL) and never through a link (O_NOFOLLOW): a
    # name planted for it is refused, not written through. Mode and group are set on the
    # handle, from the conf as lstat saw it.
    my $tmp = "$conf.rehost.$$";
    sysopen( my $out, $tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600 ) or refuse("cannot write $tmp: $!");
    binmode $out;
    my @st = lstat $conf;
    print {$out} @lines;
    if (@st) {
        chmod $st[2] & 07777, $out;
        chown( -1, $st[5], $out );
    }
    close $out or do { unlink $tmp; refuse("cannot write $tmp: $!") };
    rename $tmp, $conf or do { unlink $tmp; refuse("cannot replace $conf: $!") };
    return @changed;
}

sub do_rehost {
    my ( $from, $to ) = @opt{qw(from to)};
    usage(2) unless defined $to;
    my $conf = trees_of($docroot)->{engine} . '/lazysite.conf';
    refuse("$conf is a symbolic link; it is not rewritten through a link") if -l $conf;
    refuse("no site conf at $conf") unless -f $conf;
    $from = host_of_conf($conf)     unless defined $from;
    if ( !length $from ) {
        print "changed: nothing (the conf names no host to replace)\n";
        return;
    }
    for ( $from, $to ) { refuse("'$_' is not a host name") unless /^[A-Za-z0-9][A-Za-z0-9.-]*$/ }
    if ( lc $from eq lc $to ) {
        print "changed: nothing ($from is already the host)\n";
        return;
    }
    if ( $opt{dry} ) {
        my @would = grep { defined conf_value( $conf, $_ ) && conf_value( $conf, $_ ) =~ /\Q$from\E/ } qw(site_name site_url domain);
        printf "would change: %s\n", @would ? join( ', ', @would ) : 'nothing';
        return;
    }
    my @c = set_host( $conf, $from, $to );
    printf "changed: %s\n", @c ? join( ', ', @c ) : 'nothing (no key names ' . $from . ')';
    return;
}
