#!/usr/bin/perl
# SM1560: the build image (tools/build-host/Dockerfile) is what the suite runs in, so a test that skips for a
# missing command or module skips for nothing there. This lint reads every skip reason in t/ that says a
# thing is not installed / not available / not found / missing, names the thing, and fails when the
# Dockerfile installs nothing for it. A new skip reason with no Dockerfile entry fails here; one that the
# image deliberately does not meet is in %ALLOWED below, with its reason. The tests that skip for root are
# met differently: the image runs them as the user `build`, uid 1000, with a second group.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $self = 'the-build-image-installs-what-the-suite-skips-without';

sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

my $docker = slurp("$root/tools/build-host/Dockerfile");
ok( length $docker, 'the Dockerfile is there' );

# The packages the Dockerfile's apt-get install lists.
my %installed;
{
    ( my $flat = $docker ) =~ s/^\s*#.*$//mg;
    my ($block) = $flat =~ /apt-get install -y --no-install-recommends\s*\\\n(.*?)&& rm -rf/s;
    $block //= '';
    $installed{$_} = 1 for grep { /^[a-z0-9][a-z0-9+.-]+$/ } split /[\s\\]+/, $block;
}
cmp_ok( scalar keys %installed, '>', 30, 'the Dockerfile lists its packages (' . scalar( keys %installed ) . ')' );

# A thing a skip reason names -> what the image must hold for it. `pkg` is an apt package in the install
# list; `deb:` is a tenant package image-build requires and the Dockerfile installs from debs/;
# `re:` is a regex the Dockerfile text must match.
my %NEEDS = (
    'node'                => 'nodejs',
    'nodejs'              => 'nodejs',
    'fcgi.pm'             => 'libfcgi-perl',
    'fcgi'                => 'libfcgi-perl',
    'fcgi::procmanager'   => 'libfcgi-procmanager-perl',
    'setsid'              => 'util-linux',
    'flock'               => 'util-linux',
    'taskset'             => 'util-linux',
    'git'                 => 'git',
    'cryptx'              => 'libcryptx-perl',
    'dbi'                 => 'libdbi-perl',
    'dbd::sqlite'         => 'libdbd-sqlite3-perl',
    'sqlite'              => 'libdbd-sqlite3-perl',
    'yaml::pp'            => 'libyaml-pp-perl',
    'the data layer'      => 'libdbd-sqlite3-perl',
    'apache2'             => 'apache2',
    'apache2 modules'     => 'apache2',
    'apache binary'       => 'apache2',
    'apache'              => 'apache2',
    'apache mod_ssl'      => 'apache2',
    'dpkg-deb'            => 'dpkg-dev',
    'bash'                => 're:^FROM \$\{BASE\}',         # Essential in the debian base
    'json::pp'            => 'perl',
    'md-to-pdf'           => 'deb:pandoc-wrapper',
    'nginx'               => 'nginx',
    'db_file'             => 'perl',
    'net::smtp'           => 'perl',
    'archive::zip'        => 'libarchive-zip-perl',
    'net::dns'            => 'libnet-dns-perl',
    'perlcritic'          => 'libperl-critic-perl',
    'text::multimarkdown' => 'libtext-multimarkdown-perl',
    'http::daemon'        => 'libhttp-daemon-perl',
    'lwp'                 => 'libwww-perl',
    'template'            => 'libtemplate-perl',
    'template toolkit'    => 'libtemplate-perl',
    'curl'                => 'curl',
    'strace'              => 'strace',
    'shellcheck'          => 'shellcheck',
    'openssl'             => 'openssl',
    'ppi'                 => 'libppi-perl',
    'io::socket::ssl'     => 'libio-socket-ssl-perl',
    'authen::sasl'        => 'libauthen-sasl-perl',
    'sha256sum'           => 'coreutils',
    'chromium'            => 'chromium',
    'apt-ftparchive'      => 'apt-utils',
    'oom (odoo::error)'   => 'deb:libodoo-oom-perl',
    'supplementary group' => 're:--groups\s+\d+',
);

# Reasons the image deliberately does not meet. Each is a subject and why.
my %ALLOWED = (
    'systemd' => 'two subtests of t/tools/79 read what systemctl answers about a unit template; a container runs no systemd, and check says it cannot ask',
    'systemd-analyze' => 'one test checks unit files with it; a container has no systemd, and installing systemd into the build image only for it would give the suite a second init to confuse',
);

# Every skip reason in t/.
my @reasons;
File::Find::find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.t\z/ && -f && index( $_, $self ) < 0;
            my $name = $File::Find::name;
            ( my $rel = $name ) =~ s{^\Q$root\E/}{};
            open my $fh, '<', $name or return;
            my @lines = <$fh>;
            close $fh;
            for my $i ( 0 .. $#lines ) {
                my $l = $lines[$i];
                next if $l     =~ /^\s*#/;
                next unless $l =~ /\bskip(?:_all)?\b/;
                my $text = $l;
                $text .= $lines[ $i + 1 ] // '' if $l =~ /(?:skip_all\s*=>|skip\s*\(?)\s*$/;
                my ($reason) = $text =~ /\bskip(?:_all)?\b[^'"]*?(?:=>\s*)?\(?\s*(?:'([^']+)'|"([^"]+)")/;
                $reason //= $2 if !defined $reason && $text =~ /\bskip(?:_all)?\b[^"']*"([^"]+)"/;
                next unless defined $reason;
                push @reasons, [ $rel, $i + 1, $reason ];
            }
        },
    },
    "$root/t"
);
cmp_ok( scalar @reasons, '>', 100, 'found the skip reasons (' . scalar(@reasons) . ')' );

# The things a reason names; nothing for a reason that is about something else (root, a checkout).
sub subjects {
    my ($r) = @_;
    return ('supplementary group') if $r =~ /supplementary group/;
    my $s;
    if ( $r =~ /^(.*?)\s+(?:is\s+|are\s+)?(?:not|NOT)\s+(?:installed|available|found)\b/ ) { $s = $1 }
    elsif ( $r =~ /^(\S+(?:\s+or\s+\S+|\s+modules)?)\s+missing\b/ ) { $s = $1 }
    elsif ( $r =~ /^no\s+(\S+)(?:\s+binary|\s+on this host)/ )      { $s = $1 }
    elsif ( $r =~ /^the perl (\S+) module is not installed/ )       { $s = $1 }
    return () unless defined $s;
    $s              =~ s/^the perl\s+//;
    $s              =~ s/\s+module\z//;
    return () if $s =~ /^\w+\z/ && -f "$root/t/lib/$s.pm";
    $s              =~ s/\s*\(.*?\)\s*\z// unless $s =~ /^oom/i;
    $s              =~ s/^the\s+(?!data layer)//;
    my @s = split m{\s*/\s*|\s+or\s+}, $s;
    return map { lc } grep { length } @s;
}

my ( %seen, @unknown, %used_allowed );
for my $x (@reasons) {
    my ( $file, $line, $reason ) = @$x;
    for my $s ( subjects($reason) ) {
        $seen{$s}++;
        if ( exists $ALLOWED{$s} ) { $used_allowed{$s}++; next }
        push @unknown, "$file:$line: '$reason' (names '$s')" unless exists $NEEDS{$s};
    }
}
is_deeply( \@unknown, [], 'every skip reason names a thing the table below knows: install it in the Dockerfile and map it, or allow-list it with a reason' )
    or diag( join "\n", @unknown );

for my $s ( sort keys %seen ) {
    my $need = $NEEDS{$s} or next;
    if ( $need =~ /^deb:(.+)/ ) {
        my $deb = $1;
        like( slurp("$root/tools/build-host/bin/image-build"), qr/\Q$deb\E/, "'$s': image-build requires the tenant package $deb" );
        like( $docker, qr/COPY debs\/ .*\n.*apt-get install -y --no-install-recommends \/tmp\/debs\/\*\.deb/s, "'$s': the Dockerfile installs the debs/ packages" );
    }
    elsif ( $need =~ /^re:(.+)/ ) {
        like( $docker, qr/$1/m, "'$s': the Dockerfile says so ($1)" );
    }
    else {
        ok( $installed{$need}, "'$s': the Dockerfile installs $need" );
    }
}

# The optional modules install.pl's print_dep_check names are what a test of a starter feature needs
# without skipping: the build machine's first run of t/smoke/02 found /search-index answering its raw
# template, because libtemplate-plugin-json-escape-perl was on no list the image was built from.
{
    my ($check) = slurp("$root/install.pl") =~ /^sub print_dep_check \{(.*?)^\}/ms;
    my @pkgs    = ( $check // '' ) =~ /\[\s*'[\w:]+',\s*'([a-z0-9][a-z0-9+.-]+)'/g;
    cmp_ok( scalar @pkgs, '>=', 2, 'found the packages install.pl names as optional (' . scalar(@pkgs) . ')' );
    ok( $installed{$_}, "install.pl's optional $_: the Dockerfile installs it" ) for @pkgs;
}

is_deeply( [ sort keys %used_allowed ], [ sort keys %ALLOWED ], 'every allow-listed reason is still a reason the suite has' );
like( $_, qr/.{30}/, 'an allow-listed reason has its why' ) for values %ALLOWED;

like( $docker, qr/^ARG BASE=debian:13\nFROM \$\{BASE\}$/m, 'the base is debian:13, from ARG BASE' );
like( $docker, qr/useradd --uid 1000 .*--create-home .*build/s, 'the tests run as the user build, uid 1000' );
like( $docker, qr/^USER build$/m, 'and the image ends as that user' );
done_testing();
