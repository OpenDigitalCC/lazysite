package PayTest;

# SM1158 S4: THE FIXTURE FOR THE PAYMENTS ENDPOINT'S TESTS. A site with the
# payments extension on, its configuration and its four secrets set, the fake
# Stripe injected as the transport, and the endpoint (lazysite-pay.pl) driven
# IN-PROCESS - the script is loaded and its main() called per request with the
# request's environment - because the transport is the fake, which a child
# process would not have. Nothing reaches a network; every webhook is signed in
# the test with Digest::SHA.
use strict;
use warnings;
use Exporter 'import';
use File::Path qw(make_path);
use JSON::PP   qw(encode_json decode_json);
use TestHelper qw(site_tempdir repo_root link_engine_extensions build_site_index);
use FakeStripe qw(event_json signed_header);
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Keys     ();

our @EXPORT_OK = qw(pay_site hit visitor start webhook webhook_secret);

our $TEST_KEY  = 'sk_test_PayTestKey0001';
our $LIVE_KEY  = 'sk_live_PayTestKey0002';
our $TEST_WH   = 'whsec_PayTestTestSecret01';
our $LIVE_WH   = 'whsec_PayTestLiveSecret02';

my $LOADED;

sub _spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

# pay_site( %config ) -> { d, lz, fake, class }. %config overrides payments.conf's
# keys (undef removes one).
sub pay_site {
    my (%cfg) = @_;
    my $d  = site_tempdir();
    my $lz = "$d/lazysite";
    link_engine_extensions($d);
    make_path("$lz/auth");
    _spit( "$lz/lazysite.conf", "site_name: Shop\nsite_url: https://shop.example.test\ncontrol_api_enabled: true\nextensions:\n  - extensions/payments.pl\n" );
    my %c = ( payments_mode => 'test', payments_return_page => '/payment', payments_order_reference => 'SO0042',
        payments_order_amount => 1999, payments_order_currency => 'EUR', %cfg );
    _spit( "$lz/payments.conf", join( '', map { "$_: $c{$_}\n" } grep { defined $c{$_} } sort keys %c ) );
    build_site_index($d);
    my ($class) = Lazysite::Payments::Provider::class_for('stripe');
    for my $slot ( [ test => secret => $TEST_KEY ], [ test => webhook => $TEST_WH ], [ live => secret => $LIVE_KEY ], [ live => webhook => $LIVE_WH ] ) {
        my ( $ok, $why ) = Lazysite::Payments::Keys::set( $lz, $class, @$slot );
        die "secret @$slot[0,1]: $why" unless $ok;
    }
    my $fake = FakeStripe->new;
    no warnings 'once';
    $Lazysite::Payments::Stripe::TRANSPORT = $fake->transport;
    return { d => $d, lz => $lz, fake => $fake, class => $class };
}

sub _load {
    return if $LOADED++;
    my $root = repo_root();
    { package main; require "$root/lazysite-pay.pl"; }    # the endpoint is the main program: its subs are main::
}

# hit( $site, method, qs, json | body, type, cookie, csrf, sig, https, ip ) -> ( status, data, head, raw )
sub hit {
    my ( $site, %o ) = @_;
    _load();
    my $body = defined $o{json} ? encode_json( $o{json} ) : ( $o{body} // '' );
    my $out  = '';
    {
        local %ENV = (
            PATH           => $ENV{PATH},
            DOCUMENT_ROOT  => $site->{d},
            REQUEST_METHOD => $o{method} // 'GET',
            QUERY_STRING   => $o{qs}     // '',
            CONTENT_LENGTH => $o{length} // length $body,
            REMOTE_ADDR    => $o{ip}     // '203.0.113.5',
            LAZYSITE_LOG_LEVEL => 'FATAL',
            ( defined $o{json} ? ( CONTENT_TYPE => 'application/json' ) : () ),
            ( defined $o{type}   ? ( CONTENT_TYPE => $o{type} )         : () ),
            ( defined $o{cookie} ? ( HTTP_COOKIE => $o{cookie} )        : () ),
            ( defined $o{csrf}   ? ( HTTP_X_CSRF_TOKEN => $o{csrf} )    : () ),
            ( defined $o{sig}    ? ( HTTP_STRIPE_SIGNATURE => $o{sig} ) : () ),
            ( $o{https}          ? ( HTTPS => 'on' )                    : () ),
        );
        local *STDIN;
        open STDIN, '<', \$body or die $!;
        local *STDOUT;
        open STDOUT, '>', \$out or die $!;
        main::main();
    }
    my ( $head, $json ) = split /\r\n\r\n/, $out, 2;
    my ($st) = ( $head // '' ) =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $json // '' ) } || {} ), $head // '', $json // '' );
}

# A visitor: ( cookie, token ) from ?csrf=1.
sub visitor {
    my ( $site, %o ) = @_;
    my ( $st, $r, $head ) = hit( $site, qs => 'csrf=1', %o );
    my ($cookie) = $head =~ /Set-Cookie: (lzs_payments_visitor=[^;]+)/;
    return ( $cookie, $r->{visitor_token}, $head );
}

# A start by a visitor: ( status, data, head ).
sub start {
    my ( $site, $cookie, $token, %o ) = @_;
    my %body = ( visitor_token => $token, %{ $o{body} || {} } );
    return hit( $site, method => 'POST', qs => 'start=1', cookie => $cookie, json => \%body, %{ $o{hit} || {} } );
}

# A signed delivery to the webhook: ( status, data ). %o: mode (which secret signs
# it, default test), t (the signature's time, default now), secrets (an array to
# sign with instead), body (raw override), plus the event_json options.
sub webhook {
    my ( $site, %o ) = @_;
    my $body = $o{body} // event_json( %{ $o{event} || {} } );
    my $t    = $o{t} // time;
    my @sec  = $o{secrets} ? @{ $o{secrets} } : ( ( $o{mode} // 'test' ) eq 'live' ? $LIVE_WH : $TEST_WH );
    my $sig  = exists $o{sig} ? $o{sig} : signed_header( $body, $t, @sec );
    return hit( $site, method => 'POST', qs => 'webhook=stripe', body => $body, sig => $sig, %{ $o{hit} || {} } );
}

sub webhook_secret { return ( test => $TEST_WH, live => $LIVE_WH ) }

1;
