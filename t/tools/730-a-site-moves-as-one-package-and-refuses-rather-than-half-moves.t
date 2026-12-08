#!/usr/bin/perl
# SM1361 (ruling 205): MOVE A SITE TO A DOMAIN, AS ONE FILE, KEEPING WHAT IT HOLDS.
#
# tools/lazysite-site-move.pl packs a site's three trees (docroot, engine tree,
# private store) into one package and lays it again - in a container folder
# (the engine tree beside the docroot) or on Hestia (inside it). The claims:
#
#   - everything moves: pages, content history, accounts with their store modes,
#     data, form submissions, the private store; the caches and backups do not;
#   - the old host in site_name and site_url becomes the new one, and nothing else
#     in the conf changes;
#   - a target is laid only when it is a site that does not exist or a fresh one:
#     accounts or a content history there refuse the import;
#   - a package that is newer than this engine, that does not match its digest,
#     that holds a link or a member outside its trees, or that is not a site
#     package, is refused, and the target is as it was (the tree listing is equal);
#   - a swap that fails half way is undone: the trees it laid are removed and the
#     ones it moved aside are put back.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path remove_tree);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $tool = "$root/tools/lazysite-site-move.pl";
my $base = site_tempdir() =~ s{/site/public_html\z}{}r;
my ($version) = do { open my $v, '<', "$root/VERSION" or die; <$v> } =~ /(\S+)/;

sub put {
    my ( $path, $text, $mode ) = @_;
    make_path( $path =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $path if defined $mode;
}

sub get { my ($p) = @_; open my $fh, '<', $p or return undef; local $/; return scalar <$fh> }

# Run a tool: ( exit, stdout and stderr together ).
sub run {
    my (@cmd) = @_;
    my $r = run_child( [@cmd], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

# A listing of a tree: path, mode and content digest, for "as it was".
sub listing {
    my (@roots) = @_;
    my @l;
    for my $r (@roots) {
        next unless -e $r;
        my ( $rc, $o ) = run( 'find', $r, '-printf', '%P %m %y %s\n' );
        push @l, "$r:", sort split /\n/, $o;
    }
    return join "\n", @l;
}

# A site. $layout is 'external' (the container's) or 'internal' (Hestia's).
sub site {
    my ( $dir, $layout, %o ) = @_;
    my $d  = "$dir/html";
    my $lz = $layout eq 'external' ? "$dir/html-lazysite" : "$d/lazysite";
    my $pv = "$dir/html-lazysite-private";
    put( "$d/index.md",          "---\ntitle: Home\n---\nHello $dir\n" );
    put( "$d/menu/index.md",     "---\ntitle: Menu\n---\nCoffee\n" );
    put( "$lz/lazysite.conf",    "site_name: $o{host}\nsite_url: \${REQUEST_SCHEME}://$o{host}\nupdate_channel: stable\nlayout: cafe\n" );
    put( "$lz/.install-state.json", encode_json( { version => ( $o{version} // $version ), files => {} } ) );
    unless ( $o{fresh} ) {
        put( "$lz/auth/users",        "kim:hashed\n", 0600 );
        put( "$lz/git/HEAD",          "ref: refs/heads/main\n" );
        put( "$lz/git/objects/aa/bb", "object\n" );
        put( "$lz/db/tables/hours.yaml", "key: day\nfields:\n  day:\n    type: text\n" );
        put( "$lz/db/store.sqlite",   "SQLite format 3\n" );
        put( "$lz/forms/contact/s1.json", "{\"name\":\"a\"}\n" );
        put( "$pv/members/index.md",  "---\ntitle: Members\n---\nPrivate\n" );
    }
    put( "$lz/cache/x.html",      "cached\n" );
    put( "$lz/backups/old.tar.gz", "backup\n" );
    make_path($pv);
    return { dir => $dir, d => $d, lz => $lz, pv => $pv };
}

my $n = 0;
sub fresh_dir { return "$base/case" . ++$n }

# ---- export: external layout (the container's) ---------------------------------
my $src = site( fresh_dir(), 'external', host => 'cafe.pre.example.test' );
my $pkg = "$base/cafe.tar.gz";
my ( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $src->{d}, '--out', $pkg, '--dry-run' );
is( $rc, 0, 'export --dry-run: exits 0' ) or diag $out;
like( $out, qr/carries: the accounts, the content history, 1 data tables, 1 form submission files/, 'dry run: says what the site carries' );
ok( !-e $pkg, 'dry run: writes nothing' );

( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $src->{d}, '--out', $pkg );
is( $rc, 0, 'export: exits 0' ) or diag $out;
ok( -s $pkg && -s "$pkg.sha256", 'export: a package and its digest' );
is( sprintf( '%04o', ( stat $pkg )[2] & 07777 ), '0600', 'export: the package is private to its owner' );
my @members = split /\n/, ( run( 'tar', '-tzf', $pkg ) )[1];
is( $members[0], 'MANIFEST.json', 'export: the manifest first' );
for my $want (qw(docroot/index.md docroot/menu/index.md engine/lazysite.conf engine/auth/users engine/git/HEAD engine/git/objects/aa/bb
    engine/db/store.sqlite engine/forms/contact/s1.json private/members/index.md))
{
    ok( ( grep { $_ eq $want } @members ), "export: carries $want" );
}
is( scalar( grep { m{cache|backups} } @members ), 0, 'export: the cache and the backups are left out' );
my $m = decode_json( ( run( 'tar', '-xzOf', $pkg, 'MANIFEST.json' ) )[1] );
is( $m->{host},    'cafe.pre.example.test', 'manifest: the host the site had' );
is( $m->{version}, $version,                'manifest: the version' );
ok( $m->{carries}{accounts} && $m->{carries}{history}, 'manifest: says it carries accounts and history' );
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $src->{d}, '--out', $pkg );
isnt( $rc, 0, 'export: a file that exists is not overwritten' );

# ---- import: a new site, the container's layout ---------------------------------
my $tgt = fresh_dir();
( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', "$tgt/html", '--package', $pkg, '--domain', 'cafe.example.test', '--dry-run' );
is( $rc, 0, 'import --dry-run: exits 0' ) or diag $out;
like( $out, qr/host: cafe\.pre\.example\.test -> cafe\.example\.test/, 'dry run: names the rename' );
ok( !-e "$tgt/html", 'dry run: lays nothing' );
( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', "$tgt/html", '--package', $pkg, '--domain', 'cafe.example.test' );
is( $rc, 0, 'import: exits 0' ) or diag $out;
is( get("$tgt/html/index.md"), get("$src->{d}/index.md"), 'import: the pages are there' );
is( get("$tgt/html-lazysite/git/objects/aa/bb"), "object\n", 'import: the content history is there' );
is( get("$tgt/html-lazysite/auth/users"),        "kim:hashed\n", 'import: the accounts are there' );
is( sprintf( '%04o', ( stat "$tgt/html-lazysite/auth/users" )[2] & 07777 ), '0600', 'import: with the store modes they had' );
is( get("$tgt/html-lazysite-private/members/index.md"), get("$src->{pv}/members/index.md"), 'import: the private store is there' );
ok( !-e "$tgt/html-lazysite/cache/x.html" && !-e "$tgt/html-lazysite/backups", 'import: no cache, no backups' );
is( get("$tgt/html-lazysite/lazysite.conf"),
    "site_name: cafe.example.test\nsite_url: \${REQUEST_SCHEME}://cafe.example.test\nupdate_channel: stable\nlayout: cafe\n",
    'import: the host is renamed in site_name and site_url, and nothing else changes' );
is( get("$src->{lz}/lazysite.conf") =~ /cafe\.pre\.example\.test/ ? 1 : 0, 1, 'the source site is untouched' );

# ---- Hestia's layout: the engine tree inside the docroot ----------------------------
my $hs = site( fresh_dir(), 'internal', host => 'old.example.test' );
my $hpkg = "$base/hestia.tar.gz";
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $hs->{d}, '--out', $hpkg );
is( $rc, 0, 'internal layout: exports' ) or diag $out;
my @hm = split /\n/, ( run( 'tar', '-tzf', $hpkg ) )[1];
is( scalar( grep { m{^docroot/lazysite} } @hm ), 0, 'internal layout: the engine tree is not also in the docroot tree' );
my $fresh = site( fresh_dir(), 'internal', host => 'blank.example.test', fresh => 1 );
my $before = listing( $fresh->{d}, $fresh->{pv} );
( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', $fresh->{d}, '--package', $hpkg, '--domain', 'new.example.test' );
is( $rc, 0, 'internal layout: imports over a fresh site' ) or diag $out;
is( get("$fresh->{lz}/auth/users"),    "kim:hashed\n",         'internal layout: accounts, inside the docroot' );
is( get("$fresh->{d}/menu/index.md"),  get("$hs->{d}/menu/index.md"), 'internal layout: pages' );
like( get("$fresh->{lz}/lazysite.conf"), qr/^site_name: new\.example\.test$/m, 'internal layout: renamed' );
my @aside = glob("$fresh->{d}.before-import-*");
is( scalar @aside, 1, 'internal layout: what the fresh site held is kept beside it' );

# ---- refusals leave the target as it was --------------------------------------------
sub refused {
    my ( $label, $target_d, @cmd ) = @_;
    my $pv = $target_d =~ s{/html\z}{/html-lazysite-private}r;
    my $was = listing( $target_d, $target_d =~ s{/html\z}{/html-lazysite}r, $pv );
    my ( $r, $o ) = run(@cmd);
    is( $r, 1, "$label: refused (exit 1)" ) or diag $o;
    is( listing( $target_d, $target_d =~ s{/html\z}{/html-lazysite}r, $pv ), $was, "$label: the target is as it was" );
    return $o;
}

my $withacc = site( fresh_dir(), 'external', host => 'a.example.test' );
$out = refused( 'accounts there', $withacc->{d}, $^X, $tool, 'import', '--docroot', $withacc->{d}, '--package', $pkg );
like( $out, qr/has accounts/, 'accounts there: says why' );
my $withhist = site( fresh_dir(), 'external', host => 'a.example.test', fresh => 1 );
put( "$withhist->{lz}/git/HEAD", "ref\n" );
$out = refused( 'history there', $withhist->{d}, $^X, $tool, 'import', '--docroot', $withhist->{d}, '--package', $pkg );
like( $out, qr/content history/, 'history there: says why' );

my $fr = site( fresh_dir(), 'external', host => 'f.example.test', fresh => 1 );

my $newer = site( fresh_dir(), 'external', host => 'n.example.test', version => '99.0.0' );
my $npkg  = "$base/newer.tar.gz";
run( $^X, $tool, 'export', '--docroot', $newer->{d}, '--out', $npkg );
$out = refused( 'a newer package', $fr->{d}, $^X, $tool, 'import', '--docroot', $fr->{d}, '--package', $npkg );
like( $out, qr/version 99\.0\.0 .* never run on newer state/, 'a newer package: says why' );

my $tamper = "$base/tamper.tar.gz";
run( 'cp', $pkg, $tamper );
run( 'cp', "$pkg.sha256", "$tamper.sha256" );
open my $ap, '>>', $tamper or die;
print {$ap} "x";
close $ap;
$out = refused( 'a changed package', $fr->{d}, $^X, $tool, 'import', '--docroot', $fr->{d}, '--package', $tamper );
like( $out, qr/finished archive|does not match its digest/, 'a changed package: says why' );

my $stash = "$base/stash";
put( "$stash/MANIFEST.json", encode_json( { lazysite_site_package => 1, version => $version, host => 'x' } ) );
put( "$stash/docroot/index.md", "x\n" );
put( "$stash/engine/lazysite.conf", "site_name: x\n" );
put( "$stash/engine/.install-state.json", "{}" );
symlink '/etc', "$stash/docroot/evil" or die;
my $lnk = "$base/link.tar.gz";
run( 'tar', '-czf', $lnk, '-C', $stash, 'MANIFEST.json', 'docroot', 'engine' );
$out = refused( 'a symlink member', $fr->{d}, $^X, $tool, 'import', '--docroot', $fr->{d}, '--package', $lnk );
like( $out, qr/holds a 'l' member/, 'a symlink member: says why' );
unlink "$stash/docroot/evil";
put( "$stash/outside.md", "x\n" );
my $esc = "$base/escape.tar.gz";
run( 'tar', '-czf', $esc, '-C', $stash, '--transform=s,^outside.md,docroot/../../escape.md,', 'MANIFEST.json', 'docroot', 'engine', 'outside.md' );
$out = refused( 'a member that leaves its trees', $fr->{d}, $^X, $tool, 'import', '--docroot', $fr->{d}, '--package', $esc );
like( $out, qr/leaves the site's trees/, 'a member that leaves its trees: says why' );
my $plain = "$base/plain.tar.gz";
run( 'tar', '-czf', $plain, '-C', $stash, 'docroot' );
$out = refused( 'a tar that is not a site package', $fr->{d}, $^X, $tool, 'import', '--docroot', $fr->{d}, '--package', $plain );
like( $out, qr/not a lazysite site package/, 'a tar that is not a site package: says why' );

# ---- export refusals --------------------------------------------------------------------
my $bad = site( fresh_dir(), 'external', host => 'b.example.test' );
symlink '/etc/hostname', "$bad->{d}/link.md" or die;
my $o1 = "$base/bad1.tar.gz";
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $bad->{d}, '--out', $o1 );
is( $rc, 1, 'export: a tree with a symlink is refused' );
like( $out, qr/holds a symlink/, 'export: says which' );
ok( !-e $o1 && !glob("$o1*"), 'export: and writes nothing' );
unlink "$bad->{d}/link.md";
put( "$bad->{lz}/.install-state.json", '{ damaged' );
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $bad->{d}, '--out', $o1 );
is( $rc, 1, 'export: a damaged install state is refused' );
like( $out, qr/install state .* cannot be read/, 'export: says which, and the remedy' );
ok( !-e $o1, 'export: and writes nothing' );

# ---- a swap that fails half way is undone ---------------------------------------------------
# The package's docroot is read-only, so the engine tree cannot be laid inside it (Hestia's
# layout): the docroot has been swapped in by then, and must go back.
my $ro = site( fresh_dir(), 'internal', host => 'ro.example.test' );
chmod 0555, $ro->{d};
my $rpkg = "$base/ro.tar.gz";
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $ro->{d}, '--out', $rpkg );
is( $rc, 0, 'rollback: the read-only docroot exports' ) or diag $out;
chmod 0755, $ro->{d};
my $tg = site( fresh_dir(), 'internal', host => 'tg.example.test', fresh => 1 );
my $was = listing( $tg->{d}, $tg->{pv} );
( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', $tg->{d}, '--package', $rpkg );
is( $rc, 1, 'rollback: the import is refused' ) or diag $out;
like( $out, qr/Everything moved was put back/, 'rollback: says it put things back' );
is( listing( $tg->{d}, $tg->{pv} ), $was, 'rollback: the site is as it was' );
is( scalar( () = glob("$tg->{d}.before-import-*") ), 0, 'rollback: nothing is left beside it' );
chmod 0755, $_ for glob("$base/*/html");

# ---- SM1547 item 7: a site the dev server runs (no install state) exports ----------------------
my $dev = site( fresh_dir(), 'external', host => 'dev.example.test', fresh => 1 );
unlink "$dev->{lz}/.install-state.json";
my $dpkg = "$base/dev.tar.gz";
( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $dev->{d}, '--out', $dpkg );
is( $rc, 0, 'dev site: a site with a conf and no install state exports' ) or diag $out;
like( $out, qr/no install state in the site/, 'dev site: says the package carries one' );
ok( !-e "$dev->{lz}/.install-state.json", 'dev site: and the site itself is not given one' );
( $rc, $out ) = run( 'tar', '-tzf', $dpkg );
like( $out, qr{^engine/\.install-state\.json$}m, 'dev site: the package holds an install state in its engine tree' );
my $dstate = eval { decode_json( scalar qx(tar -xzOf \Q$dpkg\E engine/.install-state.json 2>/dev/null) ) } // {};
is( $dstate->{version}, $version, 'dev site: at this engine\'s version' );
my $dt = "$base/devt";
( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', "$dt/html", '--package', $dpkg );
is( $rc, 0, 'dev site: the package imports as a site' ) or diag $out;
ok( -f "$dt/html-lazysite/.install-state.json" && -f "$dt/html/index.md", 'dev site: laid with its state and its pages' );
{
    my $none = site( fresh_dir(), 'external', host => 'none.example.test', fresh => 1 );
    unlink "$none->{lz}/.install-state.json", "$none->{lz}/lazysite.conf";
    ( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $none->{d}, '--out', "$base/none.tar.gz" );
    is( $rc, 1, 'dev site: a folder with no conf is still refused' );
    like( $out, qr/holds no installed site/, 'dev site: says so' );
}

# ---- SM1547 item 6: the import makes key files 0600 -------------------------------------------
{
    my $kd = "$base/keyt";
    my $ks = site( fresh_dir(), 'external', host => 'key.example.test', fresh => 1 );
    put( "$ks->{lz}/odoo/keys/shop.key", "secret\n", 0644 );
    put( "$ks->{pv}/secrets/service.key", "secret2\n", 0664 );
    put( "$ks->{lz}/odoo.conf", "odoo_service_login: svc\nodoo_service_key_file: $kd/html-lazysite-private/secrets/service.key\n" );
    put( "$ks->{d}/note.md", "x\n", 0644 );
    my $kpkg = "$base/key.tar.gz";
    ( $rc, $out ) = run( $^X, $tool, 'export', '--docroot', $ks->{d}, '--out', $kpkg );
    is( $rc, 0, 'keys: the site exports' ) or diag $out;
    ( $rc, $out ) = run( $^X, $tool, 'import', '--docroot', "$kd/html", '--package', $kpkg );
    is( $rc, 0, 'keys: the package imports' ) or diag $out;
    is( sprintf( '%04o', ( stat "$kd/html-lazysite/odoo/keys/shop.key" )[2] & 07777 ), '0600', 'keys: a key file under the engine tree is 0600' );
    is( sprintf( '%04o', ( stat "$kd/html-lazysite-private/secrets/service.key" )[2] & 07777 ), '0600', 'keys: the file odoo_service_key_file names is 0600' );
    like( $out, qr/key files made 0600: (?=[^\n]*shop\.key)(?=[^\n]*service\.key)/, 'keys: the import names each file it changed' );
    isnt( sprintf( '%04o', ( stat "$kd/html/note.md" )[2] & 07777 ), '0600', 'keys: a page is left as it was' );
}

# ---- rehost ----------------------------------------------------------------------------------
my $rh = site( fresh_dir(), 'external', host => 'one.example.test' );
put( "$rh->{lz}/lazysite.conf", "site_name: Cafe Roma\nsite_url: \${REQUEST_SCHEME}://one.example.test\ndomain: one.example.test\nnote: one.example.test.au\n" );
( $rc, $out ) = run( $^X, $tool, 'rehost', '--docroot', $rh->{d}, '--from', 'one.example.test', '--to', 'two.example.test' );
is( $rc, 0, 'rehost: exits 0' ) or diag $out;
is( get("$rh->{lz}/lazysite.conf"),
    "site_name: Cafe Roma\nsite_url: \${REQUEST_SCHEME}://two.example.test\ndomain: two.example.test\nnote: one.example.test.au\n",
    'rehost: the host in site_url and domain, a title and a longer name left alone' );

done_testing();
