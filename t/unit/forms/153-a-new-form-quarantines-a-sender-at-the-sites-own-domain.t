#!/usr/bin/perl
# SM1536 (ruling 343): A NEW FORM QUARANTINES A SENDER AT THE SITE'S OWN DOMAIN.
#
# `spam_own_domain` (SM930) was off unless a form's conf turned it on. A conf is
# made by four writers (form-targets-save, form-notify-save, form-uploads-save,
# form-spam-save); each now writes `spam_own_domain: on` when the conf did not
# exist. An existing conf is left as it is, and a conf without the key still means
# off. `spam_own_domain: off` is the per-form opt-out.
#
# Each subtest fails against main: its writers wrote no key, so the form
# delivered the own-domain sender, and form-spam-save knew no spam_own_domain.
use strict;
use warnings;
use Test::More;
use JSON::PP    qw(decode_json);
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir);
use Lazysite::Handlers ();

my $EXTENSION = repo_root() . '/extensions/form-handler.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $EXTENSION ) unless -f $EXTENSION;

my $d = site_tempdir();
make_path( "$d/lazysite/forms", "$d/subs" );
my $SECRET = 'test-secret-1234567890';

sub spit  { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return undef; local $/; my $t = <$fh>; close $fh; return $t }

spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\nsite_url: https://example.com\n" );
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: jsonl\n    type: file\n    name: Local\n    path: $d/subs\n" );
$Lazysite::Handlers::DOCROOT = $d;

# Pages that bind a form whose conf is not there yet.
for my $f (qw(viabind vianotify viaupload viaspam)) {
    spit( "$d/$f.md", "---\ntitle: $f\nform: $f\n---\n:::form\nname | Name | required\n:::\n" );
}
sub conf { slurp("$d/lazysite/forms/$_[0].conf") // '' }

my $BOUNDARY = 'Sbnd1536';
my $ip       = 0;

sub submit {
    my ( $form, %fields ) = @_;
    unlink "$d/subs/$form.jsonl";
    $ip++;
    my $ts   = time() - 10;
    my $body = '';
    for my $pair ( [ '_form', $form ], [ '_ts', $ts ], [ '_tk', TestHelper::bound_form_token( $SECRET, $ts, $form, '' ) ], [ '_hp', '' ],
        map { [ $_, $fields{$_} ] } sort keys %fields )
    {
        $body .= "--$BOUNDARY\r\nContent-Disposition: form-data; name=\"$pair->[0]\"\r\n\r\n$pair->[1]\r\n";
    }
    $body .= "--$BOUNDARY--\r\n";
    my $in = "$d/post.bin";
    spit( $in, $body );
    local $ENV{REQUEST_METHOD} = 'POST';
    local $ENV{CONTENT_TYPE}   = "multipart/form-data; boundary=$BOUNDARY";
    local $ENV{CONTENT_LENGTH} = length $body;
    TestHelper::list_form_handler($d);    # SM1673: the handler is on when it is listed
    local $ENV{DOCUMENT_ROOT}  = $d;
    local $ENV{REMOTE_ADDR}    = "203.0.113.$ip";
    local $ENV{HTTP_HOST}      = 'www.example.com';
    qx($^X \Q$EXTENSION\E < \Q$in\E 2>/dev/null);
    open my $fh, '<', "$d/subs/$form.jsonl" or return undef;
    my @lines = <$fh>;
    close $fh;
    return @lines ? decode_json( $lines[-1] ) : undef;
}

sub own_sender { submit( $_[0], name => 'Posture Corrector', email => 'sales@example.com', message => 'Best posture corrector, 50% off.' ) }

subtest 'every writer that makes a conf writes the key' => sub {
    my $r = Lazysite::Handlers::action_form_targets_save( 'viabind', ['jsonl'] );
    ok( $r->{ok}, 'bind_form / form-targets-save' ) or diag explain $r;
    like( conf('viabind'), qr/^spam_own_domain: on$/m, '  wrote spam_own_domain: on' );
    like( conf('viabind'), qr/handler: jsonl/,         '  and the binding' );

    $r = Lazysite::Handlers::action_form_notify_save( 'vianotify', 'full' );
    ok( $r->{ok}, 'form-notify-save' ) or diag explain $r;
    like( conf('vianotify'), qr/^spam_own_domain: on$/m, '  wrote spam_own_domain: on' );
    like( conf('vianotify'), qr/^notify: full$/m,        '  and the notice' );

    $r = Lazysite::Handlers::action_form_uploads_save( 'viaupload', 1, { max_kb => 100 } );
    ok( $r->{ok}, 'form-uploads-save' ) or diag explain $r;
    like( conf('viaupload'), qr/^spam_own_domain: on$/m, '  wrote spam_own_domain: on' );

    $r = Lazysite::Handlers::action_form_spam_save( 'viaspam', 'off', undef );
    ok( $r->{ok}, 'form-spam-save' ) or diag explain $r;
    like( conf('viaspam'), qr/^spam_own_domain: on$/m, '  wrote spam_own_domain: on' );
    is( $r->{spam_own_domain}, 'on', '  and says so' );
};

subtest 'a form made by those writers quarantines an own-domain sender' => sub {
    Lazysite::Handlers::action_form_targets_save( 'viabind', ['jsonl'] );    # a second save: still on
    my $r = own_sender('viabind');
    ok( $r, 'the submission was stored' ) or return;
    ok( $r->{_quarantined}, 'quarantined' );
    like( $r->{_spam_reason}, qr/sender claims an address at this site's own domain/, 'with the reason an own-domain match always had' );
};

subtest 'an existing conf without the key is left as it is, and does not quarantine' => sub {
    spit( "$d/lazysite/forms/old.conf", "targets:\n  - handler: jsonl\n" );
    for my $act (
        sub { Lazysite::Handlers::action_form_notify_save( 'old', 'full' ) },
        sub { Lazysite::Handlers::action_form_targets_save( 'old', ['jsonl'] ) },
        sub { Lazysite::Handlers::action_form_uploads_save( 'old', 1, { max_kb => 100 } ) },
        sub { Lazysite::Handlers::action_form_spam_save( 'old', 'on', ['pills'] ) },
        )
    {
        ok( $act->()->{ok}, 'a save on an existing form' );
        unlike( conf('old'), qr/spam_own_domain/, '  adds no key' );
    }
    my $r = own_sender('old');
    ok( $r, 'the submission was stored' ) or return;
    ok( !$r->{_quarantined}, 'not quarantined: a missing key still means off' );
};

subtest 'spam_own_domain: off lets the sender through, and on holds it again' => sub {
    my $r = Lazysite::Handlers::action_form_spam_save( 'viabind', undef, undef, 'off' );
    ok( $r->{ok}, 'turned off' ) or diag explain $r;
    is( $r->{spam_own_domain}, 'off', 'the answer says off' );
    like( conf('viabind'), qr/^spam_own_domain: off$/m, 'the conf says off' );
    unlike( conf('viabind'), qr/spam_own_domain: on/, 'with no second line' );
    like( conf('viabind'), qr/handler: jsonl/, 'the binding is kept' );
    my $s = own_sender('viabind');
    ok( $s, 'the submission was stored' ) or return;
    ok( !$s->{_quarantined}, 'not quarantined' );

    $r = Lazysite::Handlers::action_form_spam_save( 'viabind', undef, undef, 'on' );
    ok( $r->{ok} && $r->{spam_own_domain} eq 'on', 'turned on again' );
    ok( Lazysite::Handlers::form_quarantine_state( conf('viabind') )->{own_domain}, 'the manager reads it as on' );
    ok( own_sender('viabind')->{_quarantined}, 'and it holds again' );

    $r = Lazysite::Handlers::action_form_spam_save( 'viabind', undef, undef, 'maybe' );
    ok( !$r->{ok} && $r->{field} eq 'spam_own_domain', 'a value that is not on or off is refused, naming the field' );
};

subtest 'a first save that sets the key itself keeps what it set' => sub {
    spit( "$d/viaupload2.md", "---\ntitle: x\nform: fresh\n---\n:::form\nname | Name | required\n:::\n" );
    my $r = Lazysite::Handlers::action_form_spam_save( 'fresh', undef, undef, 'off' );
    ok( $r->{ok}, 'saved' ) or diag explain $r;
    is( ( () = conf('fresh') =~ /spam_own_domain/g ), 1, 'one line' );
    like( conf('fresh'), qr/^spam_own_domain: off$/m, 'and it is the one asked for' );
};

done_testing;
