#!/usr/bin/perl
# SM1518 R2: THE POOL CREATES STORE FILES 0660 OR NARROWER.
#
# The unit set no UMask=, so the pool ran under systemd's 0022 and a store file a
# worker made with a bare open (a form submission, on edge) came out 0644 - readable
# by every account on the host. The launcher now sets umask 007 itself before it
# execs the engine, so a pool started any other way (the container entrypoint, a
# hand start) is covered as well as the unit.
#
# The launcher is started as the unit starts it, under the umask the unit used to
# leave (0022), against a site laid as install.pl lays one. The site's processor is
# a stand-in whose worker creates a file with a bare open on its first request, the
# way an unguarded store write does, and reports the mode it got.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Basename qw(dirname);
use TestHelper qw(repo_root env_passthrough site_tempdir);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };

my $root = repo_root();
my $doc  = site_tempdir();
my $dom  = dirname($doc);
my $base = dirname($dom);
my $me   = getpwuid($>);

sub spew {
    my ( $path, $text ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh or die "$path: $!";
}

my $pkg = "$base/pkg";
make_path("$pkg/tools");
copy( "$root/tools/lazysite-pool.pl",    "$pkg/tools/lazysite-pool.pl" )    or die "copy: $!";
copy( "$root/tools/pool-limits.defaults", "$pkg/tools/pool-limits.defaults" ) or die "copy: $!";    # the launcher's defaults go where it goes (n974)

# The site's own processor (ruling 203): a stand-in that makes one file with a bare
# open and answers with its mode and the umask it ran under.
my $made = "$doc/made-by-the-worker";
make_path( "$dom/cgi-bin/lazysite-processor", "$dom/lib/Lazysite" );
spew( "$dom/cgi-bin/lazysite-processor.pl", <<"SITE" );
#!/usr/bin/perl
require FCGI;
my \$r = FCGI::Request();
while ( \$r->Accept() >= 0 ) {
    open my \$m, '>', '$made' or die; close \$m;
    printf "Content-Type: text/plain\\r\\n\\r\\nmode=%04o umask=%04o\\n", ( stat '$made' )[2] & 07777, umask;
}
SITE

sub pool_request {
    my $sock = "$base/pool.sock";
    my $log  = "$base/pool.log";
    my $pid  = fork() // die "fork: $!";
    if ( !$pid ) {
        umask 022;    # the umask the unit left the pool under
        %ENV = ( env_passthrough(), PATH => $ENV{PATH}, DOCROOT => $doc, USER => $me,
            WORKERS => 0, SOCKET => $sock );
        open STDERR, '>', $log or die $!;
        exec $^X, "$pkg/tools/lazysite-pool.pl", '--instance', 't-umask';
        die "exec: $!";
    }
    my $res;
    for ( 1 .. 100 ) {
        $res = eval {
            fcgi_request( $sock,
                { REQUEST_METHOD => 'GET', REDIRECT_URL => '/', REMOTE_ADDR => '198.51.100.1',
                    DOCUMENT_ROOT => $doc } );
        };
        last if $res;
        select( undef, undef, undef, 0.1 );
    }
    kill 'TERM', $pid;
    waitpid $pid, 0;
    my $err = do { open my $fh, '<', $log or die $!; local $/; <$fh> } // '';
    return ( $res ? $res->{stdout} : '', $err );
}

my ( $out, $err ) = pool_request();
like( $out, qr/umask=0007/, 'the worker runs under umask 007' ) or diag("$out\n$err");
ok( -e $made, 'the worker made its file' );
my $mode = ( stat $made )[2] & 07777;
is( $mode & 0007, 0, sprintf( 'a file the worker made with a bare open has nothing for others (%04o)', $mode ) );
is( $mode, 0660, 'it is 0660' );

done_testing();
