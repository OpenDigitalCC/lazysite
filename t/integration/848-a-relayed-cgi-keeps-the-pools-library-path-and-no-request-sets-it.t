#!/usr/bin/perl
# SM1561: a CGI the pool relays runs under the POOL'S library path, and a request cannot set it.
#
# THE FAULT. The pool relays a CGI (the Odoo endpoint among them) as a child that execs a
# fresh perl whose environment was the FastCGI request's parameters alone, so the pool's own
# PERL5LIB (and SSL_CERT_FILE) was gone: a site's odoo_packs namespace that lived only on
# PERL5LIB was unknown to the endpoint's registry and every call to it was refused
# no-operation. The dev server passes PERL5LIB; the pool did not.
#
# WHAT THIS PINS, with a probe CGI standing in for the endpoint (the pass is generic, any
# relayed CGI gets it): the probe reports its @INC, PERL5LIB and SSL_CERT_FILE, and a module
# it can `require` from the pool's library directory.
#   - the pool's PERL5LIB directory is on the relayed child's @INC, and its module loads;
#   - SSL_CERT_FILE of the pool reaches it;
#   - a request carrying PERL5LIB or SSL_CERT_FILE as parameters changes neither: the
#     request's directory is not on @INC and its file is not the one reported.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      qw(dup2);
use Socket     qw(AF_UNIX SOCK_STREAM sockaddr_un);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the plain-CGI path is the fallback)'
    unless eval { require FCGI; 1 };

my $root = repo_root();
my $d    = site_tempdir();
my $base = $d =~ s{/site/public_html\z}{}r;   # site_tempdir keeps its scratch parent here
make_path("$d/lazysite/auth");

sub spit {
    my ( $p, $t ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/index.md",               "---\ntitle: Home\n---\nHOME BODY\n" );

# The pool's library directory, holding a small namespace module (the shape of an odoo_packs
# operation namespace), and a directory a request will claim as its own.
my $poollib = "$base/poollib";
my $evil    = "$base/evillib";
make_path( "$poollib/Acme/Ops", $evil );
spit( "$poollib/Acme/Ops/Orders.pm", "package Acme::Ops::Orders;\nuse strict;\nuse warnings;\n1;\n" );
spit( "$base/pool-ca.pem", "pool\n" );
spit( "$base/evil-ca.pem", "evil\n" );

my $cgibin = "$base/cgi-bin";
make_path($cgibin);
spit( "$cgibin/lazysite-lib-probe.pl", <<'PROBE' );
#!/usr/bin/perl
use strict;
use warnings;
print "Status: 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n";
print "INC=$_\n" for @INC;
print 'PERL5LIB=', ( $ENV{PERL5LIB}     // '-' ), "\n";
print 'CERT=',     ( $ENV{SSL_CERT_FILE} // '-' ), "\n";
print 'LOADS=', ( eval { require Acme::Ops::Orders; 1 } ? 'yes' : 'no' ), "\n";
PROBE
chmod 0755, "$cgibin/lazysite-lib-probe.pl";

my $sock_path = "$base/fcgi.sock";
socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
bind( $lsock, sockaddr_un($sock_path) )      or die "bind: $!";
listen( $lsock, 5 )                          or die "listen: $!";

my $pid = fork();
die "fork: $!" unless defined $pid;
if ( $pid == 0 ) {
    my %pass = env_passthrough();
    my $lib  = join ':', $poollib, ( defined $pass{PERL5LIB} ? $pass{PERL5LIB} : () );
    %ENV = (
        %pass,
        PERL5LIB                   => $lib,
        SSL_CERT_FILE              => "$base/pool-ca.pem",
        DOCUMENT_ROOT              => $d,
        LAZYSITE_FCGI_MAX_REQUESTS => 100,
        LAZYSITE_FRONT_DOOR        => 1,
        LAZYSITE_CGIBIN            => $cgibin,
    );
    dup2( fileno($lsock), 0 ) or die "dup2: $!";
    open STDERR, '>', "$base/worker-stderr.log" or die $!;
    exec $^X, "$root/lazysite-processor.pl";
    die "exec: $!";
}
close $lsock;

sub req {
    my ($params) = @_;
    return fcgi_request(
        $sock_path,
        { REQUEST_METHOD => 'GET',
            REMOTE_ADDR   => '198.51.100.1',
            DOCUMENT_ROOT => $d,
            REDIRECT_URL  => '/cgi-bin/lazysite-lib-probe.pl',
            REQUEST_URI   => '/cgi-bin/lazysite-lib-probe.pl',
            %{ $params || {} },
        },
        ''
    );
}

my $up;
for ( 1 .. 50 ) {
    $up = eval { req() };
    last if $up && length $up->{stdout};
    select( undef, undef, undef, 0.1 );
}
ok( $up && $up->{stdout}, 'the pool answers a relayed CGI' ) or do {
    kill 'TERM', $pid;
    waitpid $pid, 0;
    done_testing;
    exit;
};

sub incs { return grep { defined } map { /^INC=(.*)/ ? $1 : undef } split /\n/, $_[0] }

subtest "the pool's own PERL5LIB and SSL_CERT_FILE reach the relayed child" => sub {
    my $out = $up->{stdout};
    ok( ( grep { $_ eq $poollib } incs($out) ), "the pool's library directory is on the child's \@INC" )
        or diag $out;
    like( $out, qr/^LOADS=yes$/m, 'a namespace module living only there loads' );
    like( $out, qr/^CERT=\Q$base\E\/pool-ca\.pem$/m, "the pool's SSL_CERT_FILE reaches it" );
};

subtest 'a request cannot set or extend them' => sub {
    my $r = req( { PERL5LIB => $evil, SSL_CERT_FILE => "$base/evil-ca.pem", HTTP_PERL5LIB => $evil } );
    my $out = $r->{stdout};
    ok( !( grep { $_ eq $evil } incs($out) ), "a request's PERL5LIB parameter is not on the child's \@INC" )
        or diag $out;
    unlike( $out, qr/evil/, 'nor does its SSL_CERT_FILE or a header of that name show anywhere' );
    ok( ( grep { $_ eq $poollib } incs($out) ), "the pool's directory is still there" );
    like( $out, qr/^CERT=\Q$base\E\/pool-ca\.pem$/m, "and the certificate file is the pool's" );
};

kill 'TERM', $pid;
waitpid $pid, 0;

done_testing;
