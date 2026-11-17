#!/usr/bin/perl
# SM1158 S4 (decision 4): THE ONE EXEMPTION FROM THE POST GUARD IS THE SIGNED BODY.
#
# t/lint/351 holds every declared endpoint to the request kit: a body is read
# through the kit and guarded by post_guard before anything of the extension
# runs. A payment provider's webhook carries no session and no visitor token; it
# answers to a signature, which the provider module checks inside the kit's
# read_signed_body. 351 lets a sub that reads that way go without post_guard and
# nothing else. This holds that line from both sides, by running 351 itself
# against planted endpoints in a scratch tree (LINT351_ROOT):
#
#   passes    a guarded read_body route; a read_signed_body route with a verifier
#   fails     a route with NEITHER guard (read_body, no post_guard)
#             a signed read with no verifier given
#             a signed read with a read_body of its own beside it in the sub
#             an unguarded read_body route in the same script as a good signed one
#             a route that reads STDIN itself
#
# A harness that only ever saw a pass would prove nothing, so the passing cases
# are in it, and each failing one must name what it broke.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $lint = "$root/t/lint/351-every-declared-endpoint-uses-the-request-kit.t";
ok( -f $lint, 'lint 351 is where it should be' );

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

# ( passed, output ) of 351 over a scratch tree whose one endpoint is $script.
sub run351 {
    my ($script) = @_;
    my $t = tempdir( CLEANUP => 1 );
    make_path("$t/extensions");
    spit( "$t/extensions/planted.pl",
        "#!/usr/bin/perl\nprint '{\"id\":\"planted\",\"owns\":{\"hooks\":{\"endpoints\":[{\"script\":\"lazysite-planted.pl\"}]}}}';\n" );
    spit( "$t/lazysite-planted.pl", $script );
    my $out = qx{LINT351_ROOT="$t" $^X "$root/t/lint/351-every-declared-endpoint-uses-the-request-kit.t" 2>&1};
    return ( $? == 0 ? 1 : 0, $out );
}

my $GUARDED = <<'PL';
sub _post {
    my ($len) = @_;
    my ( $raw, $refused ) = Lazysite::Endpoint::read_body( $len, 4096 );
    my $g = Lazysite::Endpoint::post_guard( docroot => '/x', id => 'planted', req => {}, user => '', visitor => '' );
    return $raw;
}
PL
my $SIGNED = <<'PL';
sub _hook {
    my ($len) = @_;
    my ( $raw, $refused ) = Lazysite::Endpoint::read_signed_body( $len, 4096, sub { return undef } );
    return $raw;
}
PL

my ( $ok, $out ) = run351($GUARDED);
ok( $ok, 'a guarded read_body route passes (the harness sees a pass)' ) or diag $out;
( $ok, $out ) = run351($SIGNED);
ok( $ok, 'a read_signed_body route with a verifier passes without post_guard' ) or diag $out;
( $ok, $out ) = run351( $GUARDED . $SIGNED );
ok( $ok, 'both together pass' ) or diag $out;

( $ok, $out ) = run351(<<'PL');
sub _post {
    my ($len) = @_;
    my ( $raw, $refused ) = Lazysite::Endpoint::read_body( $len, 4096 );
    return $raw;
}
PL
ok( !$ok, 'a route with NEITHER guard fails' );
like( $out, qr/post_guard follows the body read/, 'naming the guard it lacks' );

( $ok, $out ) = run351(<<'PL');
sub _hook {
    my ($len) = @_;
    my ( $raw, $refused ) = Lazysite::Endpoint::read_signed_body( $len, 4096 );
    return $raw;
}
PL
ok( !$ok, 'a signed read with no verifier fails' );
like( $out, qr/the signed read is given a verifier/, 'naming it' );

( $ok, $out ) = run351(<<'PL');
sub _hook {
    my ($len) = @_;
    my ( $first, $r1 ) = Lazysite::Endpoint::read_body( $len, 4096 );
    my ( $raw, $refused ) = Lazysite::Endpoint::read_signed_body( $len, 4096, sub { return undef } );
    return $raw;
}
PL
ok( !$ok, 'a signed read with an unguarded read_body beside it in the sub fails' );
like( $out, qr/a signed body is the only body it reads/, 'naming it' );

( $ok, $out ) = run351( $SIGNED . <<'PL');
sub _other {
    my ($len) = @_;
    my ( $raw, $refused ) = Lazysite::Endpoint::read_body( $len, 4096 );
    return $raw;
}
PL
ok( !$ok, 'the exemption is per sub: an unguarded route beside a good signed one still fails' );
like( $out, qr/_other\(\): the kit's post_guard follows the body read/, 'naming that sub' );

( $ok, $out ) = run351( $SIGNED . <<'PL');
sub _raw {
    my $body = '';
    read( STDIN, $body, 10 );
    return $body;
}
PL
ok( !$ok, 'a route that reads STDIN itself fails, signed route or not' );
like( $out, qr/no read of STDIN of its own/, 'naming the rule' );

done_testing();
