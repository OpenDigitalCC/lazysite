#!/usr/bin/perl
# SM1158 S1 / T17 / T18 (the inspection half): the four secrets (test and live,
# the API key and the webhook signing secret) are each set into a slot that
# takes only its own prefix, refused by name at set AND at use, so a live key
# never runs in test mode and the reverse. Set and cleared through the actions,
# never read back: the status says 1, 0 or null, and no answer, log line or file
# but the secret's own carries a value.
use strict;
use warnings;
use Test::More;
use File::Find ();
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Paths ();
use Lazysite::Payments::Actions ();
use Lazysite::Payments::Keys    ();

my $d   = site_tempdir();
my $lz  = Lazysite::Paths::lazysite_dir($d);
my $ctx = { docroot => $d };
sub act { my ( $fn, %p ) = @_; my $log = ''; open my $fh, '>', \$log or die; my $r; { local *STDERR = $fh; $r = Lazysite::Payments::Actions->can($fn)->( {%p}, $ctx ) } return ( $r, $log ) }

my %OK = ( 'test/secret' => 'sk_test_AAAA1111', 'test/webhook' => 'whsec_TESTsign1', 'live/secret' => 'rk_live_BBBB2222', 'live/webhook' => 'whsec_LIVEsign2' );

# the status of a site with nothing set
my ($s) = act('status');
is( $s->{provider}, 'stripe', 'the provider' );
is( $s->{mode},     'test',   'the mode' );
is_deeply( $s->{has_secret}, { test => { secret => 0, webhook => 0 }, live => { secret => 0, webhook => 0 } }, 'none set: all 0' );

# each slot takes its own value, and is 0600 in its own file
for my $slot ( sort keys %OK ) {
    my ( $m, $k ) = split m{/}, $slot;
    my ( $r, $log ) = act( 'secret_set', mode => $m, kind => $k, secret => $OK{$slot} );
    ok( $r->{ok}, "set $slot" ) or diag explain $r;
    unlike( encode_json($r) . $log, qr/\Q$OK{$slot}\E/, '... the answer and the log do not carry it' );
    my $p = "$lz/payments/keys/stripe-$m-$k.key";
    ok( -f $p, "... in its own file stripe-$m-$k.key" );
    is( sprintf( '%04o', ( stat $p )[2] & 07777 ), '0600', '... 0600' );
}
is( sprintf( '%04o', ( stat "$lz/payments/keys" )[2] & 07777 ), '0700', 'the directory is 0700' );
( $s ) = act('status');
is_deeply( $s->{has_secret}, { test => { secret => 1, webhook => 1 }, live => { secret => 1, webhook => 1 } }, 'all four 1' );
unlike( encode_json($s), qr/\Q$_\E/, 'the status never carries a value' ) for values %OK;

# a key in the wrong slot is refused, by name, at set; nothing is written over the good one
my @wrong = (
    [ 'test', 'secret',  'sk_live_CCCC3333', qr/live key.*sk_test_ or rk_test_/ ],
    [ 'live', 'secret',  'sk_test_DDDD4444', qr/test key.*sk_live_ or rk_live_/ ],
    [ 'test', 'secret',  'rk_live_EEEE5555', qr/live key/ ],
    [ 'test', 'secret',  'whsec_notAnApiKey', qr/must start sk_test_ or rk_test_/ ],
    [ 'test', 'webhook', 'sk_test_notAWebhook', qr/must start whsec_/ ],
    [ 'live', 'webhook', 'whsec_', qr/must start whsec_/ ],
    [ 'test', 'secret',  'sk_test_has space', qr/no spaces/ ],
    [ 'test', 'secret',  "sk_test_two\nlines", qr/no spaces/ ],
    [ 'test', 'secret',  'sk_test_' . ( 'x' x 520 ), qr/longer than 512/ ],
);
for my $w (@wrong) {
    my ( $m, $k, $v, $re ) = @$w;
    my ( $r, $log ) = act( 'secret_set', mode => $m, kind => $k, secret => $v );
    ok( !$r->{ok}, "refused: $m $k " . substr( $v =~ s/\n/\\n/r, 0, 20 ) );
    is( $r->{field}, 'secret', '... naming the field' );
    like( $r->{error}, $re, '... saying why' );
    unlike( $r->{error} . $log, qr/\Q$v\E/, '... without repeating it' ) if length $v > 12;
}
my ($v) = Lazysite::Payments::Keys::get( $lz, 'Lazysite::Payments::Stripe', 'test', 'secret' );
is( $v, $OK{'test/secret'}, 'the refused keys left the good one in place' );

# the mode and the kind are named
for my $p ( [ mode => 'staging', kind => 'secret' ], [ mode => 'test', kind => 'token' ], [ kind => 'secret' ], [ mode => 'test' ] ) {
    my ($r) = act( 'secret_set', @$p, secret => 'sk_test_x1' );
    ok( !$r->{ok}, 'refused: ' . join ' ', map { $_ // '' } @$p );
    like( $r->{field}, qr/\A(?:mode|kind)\z/, '... naming mode or kind' );
}
my ($r0) = act( 'secret_set', mode => '../x', kind => 'secret', secret => 'sk_test_x1' );
ok( !$r0->{ok}, 'a mode cannot step out of the keys directory' );

# AT USE: a key put into the wrong file by hand is refused, never used
{
    open my $f, '>', "$lz/payments/keys/stripe-test-secret.key" or die $!;
    print {$f} "sk_live_HANDPLACED9\n";
    close $f;
    chmod 0600, "$lz/payments/keys/stripe-test-secret.key";
    my ( $val, $state ) = Lazysite::Payments::Keys::get( $lz, 'Lazysite::Payments::Stripe', 'test', 'secret' );
    is( $state, 'wrong-slot', 'a live key in the test slot is refused at use' );
    ok( !defined $val, '... and no value is handed back' );
    ( $val, $state ) = Lazysite::Payments::Keys::get( $lz, 'Lazysite::Payments::Stripe', 'live', 'secret' );
    is( $state, 'ok', 'the live slot is untouched' );
    is( $val, $OK{'live/secret'}, '... and its key is read' );
    open $f, '>', "$lz/payments/keys/stripe-live-webhook.key" or die $!;
    print {$f} "sk_test_NotAWebhook\n";
    close $f;
    ( undef, $state ) = Lazysite::Payments::Keys::get( $lz, 'Lazysite::Payments::Stripe', 'live', 'webhook' );
    is( $state, 'wrong-slot', 'a non-whsec_ value in a webhook slot is refused at use' );
    ( undef, $state ) = Lazysite::Payments::Keys::get( $lz, 'Lazysite::Payments::Stripe', 'test', 'webhook' );
    is( $state, 'ok', 'a good webhook secret is read' );
    act( 'secret_set', mode => 'test', kind => 'secret', secret => $OK{'test/secret'} );
    act( 'secret_set', mode => 'live', kind => 'webhook', secret => $OK{'live/webhook'} );
}

# a secret that cannot be read is null, and is never written past
SKIP: {
    skip 'root reads anything', 3 if $> == 0;
    my $p = "$lz/payments/keys/stripe-test-webhook.key";
    chmod 0000, $p;
    my ($st) = act('status');
    my ($r) = act( 'secret_set', mode => 'test', kind => 'webhook', secret => 'whsec_Replacement' );
    chmod 0600, $p;
    is( $st->{has_secret}{test}{webhook}, undef, 'cannot tell: null, not 0' );
    like( $st->{warning}, qr/cannot be read/, '... with a warning' );
    ok( !$r->{ok}, 'a set is refused rather than written past it' );
}

# T18 (the inspection half): each secret is in its file and in no other file under the site
for my $slot ( sort keys %OK ) {
    my ( $m, $k ) = split m{/}, $slot;
    my $secret = $OK{$slot};
    my @holding;
    File::Find::find( sub {
            return unless -f $_;
            open my $fh, '<', $_ or return;
            my $c = do { local $/; <$fh> };
            push @holding, $File::Find::name if index( $c, $secret ) >= 0;
    }, $d );
    is_deeply( [ map { s{\A\Q$d\E/}{}r } @holding ], ["lazysite/payments/keys/stripe-$m-$k.key"], "$slot is in its file and no other" );
}

# clear
my ($rc) = act( 'secret_clear', mode => 'live', kind => 'secret' );
ok( $rc->{ok}, 'cleared' );
is( $rc->{has_secret}, 0, '... 0' );
ok( !-e "$lz/payments/keys/stripe-live-secret.key", '... and the file is gone' );
( $rc ) = act( 'secret_clear', mode => 'live', kind => 'secret' );
ok( $rc->{ok}, 'clearing nothing is not an error' );
( $rc ) = act( 'secret_clear', mode => 'live', kind => 'nope' );
ok( !$rc->{ok}, 'a clear names its kind' );
( $s ) = act('status');
is( $s->{has_secret}{live}{secret}, 0, 'the status agrees' );
is( $s->{has_secret}{test}{secret}, 1, '... and the others stand' );

# the mode in the config does not change what a slot takes
open my $cf, '>', "$lz/payments.conf" or die;
print {$cf} "payments_mode: live\n";
close $cf;
( $s ) = act('status');
is( $s->{mode}, 'live', 'the status follows the configured mode' );
my ($rm) = act( 'secret_set', mode => 'test', kind => 'secret', secret => 'sk_live_StillWrong' );
ok( !$rm->{ok}, 'live mode in the config: a live key in the test slot is still refused' );

# a faulty config does not stop the status, and names the fault
print { do { open my $g, '>', "$lz/payments.conf" or die; $g } } "payments_mode: sandbox\n";
( $s ) = act('status');
like( $s->{config}{problem}, qr/\Apayments_mode:/, 'a faulty config is named in the status' );
ok( $s->{has_secret}, '... and the secrets are still reported' );

done_testing();
