package Lazysite::Mod::ContactRelay::Handlers;

# The contact relay's handlers, each named in module.json and called as
# ( $ctx, $args ). The module is in-process (it holds no socket, program or
# io_deps; MODULE-SPEC 10.3 T-1). Nothing here opens a file or a socket, reads
# %ENV, prints, or holds a key: the webhook call is made by core ($ctx->http),
# the reference is signed by core ($ctx->crypto), the visitor token is minted
# and checked by core (csrf: visitor_token).

use strict;
use warnings;
use Lazysite::Module::API qw(esc_html esc_attr);
use Lazysite::Mod::ContactRelay::Message ();

our $VERSION = '1.0.0';

my $FORM_ID = 'contact-relay';
my $BUCKET  = 'contact_relay_sent';

# --- markdown.block "contact-relay" ----------------------------------------
#
# Baked into the page cache (bakes: true): the markup is the same for every
# visitor, the token included (core's hourly token, MODULE-SPEC 8.5).
sub block {
    my ( $ctx, $args ) = @_;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $args->{page}{path} );
    my $t    = sub { esc_html( $ctx->t( 'contact-relay.form.' . $_[0] ) ) };
    my $html = join "\n",
        '<form class="lazysite-form contact-relay" method="post" action="/contact-relay/send">',
        '<fieldset>',
        '<legend>' . $t->('legend') . '</legend>',
        $ctx->visitor_token->field($FORM_ID),
        '<input type="hidden" name="return" value="' . esc_attr($back) . '">',
        '<label for="cr-name">' . $t->('name') . '</label>',
        '<input id="cr-name" type="text" name="name" maxlength="100" required autocomplete="name">',
        '<label for="cr-email">' . $t->('email') . '</label>',
        '<input id="cr-email" type="email" name="email" maxlength="254" required autocomplete="email">',
        '<label for="cr-message">' . $t->('message') . '</label>',
        '<textarea id="cr-message" name="message" maxlength="5000" rows="6" required></textarea>',
        '<div class="lazysite-visually-hidden" aria-hidden="true">',
        '<label for="cr-website">' . $t->('leave_empty') . '</label>',
        '<input id="cr-website" type="text" name="website" tabindex="-1" autocomplete="off">',
        '</div>',
        '<button type="submit">' . $t->('send') . '</button>',
        '</fieldset>',
        '</form>';
    return { html => $html };
}

# --- request.route POST /contact-relay/send ----------------------------------
#
# Core has already: capped the body (16 KB), checked the visitor token (MAC,
# host, form, this hour or the previous one), checked Origin and
# Sec-Fetch-Site, and put the token's facts in $args->{visitor_token}.
sub send {
    my ( $ctx, $args ) = @_;
    my $req  = $ctx->request;
    my $form = $req->body_form;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $form->{return} );
    my $go   = sub { $ctx->response->redirect( 303, Lazysite::Mod::ContactRelay::Message::done_location( $_[0], $_[1], $back ) ) };

    # Unknown addresses share one allowance (MODULE-SPEC 8.5): never a bypass.
    my $who   = $req->address // '-';
    my $limit = $ctx->config->get('contact_relay_per_hour');
    my ($count) = $ctx->rate->peek( $BUCKET, $who );
    return $go->('rate') if $count >= $limit;

    my ( $msg, $errors, $spam ) = Lazysite::Mod::ContactRelay::Message::normalise($form);
    if ($spam) {
        $ctx->log->info('contact-relay honeypot filled; nothing relayed');
        return $go->('sent');    # the same answer as a success: no hint which control fired
    }
    return $go->('invalid') if @$errors;

    my $url = $ctx->config->get('contact_relay_webhook_url');
    return $go->('unavailable') unless $ctx->secrets->has('webhook_token') && Lazysite::Mod::ContactRelay::Message::valid_webhook($url);

    my $now   = $ctx->now;
    my $nonce = unpack 'H*', $ctx->random_bytes(16);
    my $tag   = $ctx->crypto->sign( 'ref', Lazysite::Mod::ContactRelay::Message::ref_message( $now, $nonce ), bytes => 16 );
    my $ref   = Lazysite::Mod::ContactRelay::Message::format_ref( $now, $nonce, $tag );

    my $res = eval {
        $ctx->http->post(
            $url,
            json    => Lazysite::Mod::ContactRelay::Message::payload( $msg, $ref, $req->host, $now ),
            headers => { Authorization => 'Bearer ' . $ctx->secrets->get('webhook_token') },
        );
    };
    if ( !$res ) {
        my $err  = $@;
        my $kind = ref $err ? $err->kind : 'internal';
        die $err unless $kind =~ /\Aegress_/;    # rethrow: anything but a remote failure is a fault
        $ctx->log->warn( 'contact-relay webhook unreachable', kind => $kind );
        return $go->('retry');
    }
    if ( $res->{status} < 200 || $res->{status} > 299 ) {
        $ctx->log->warn( 'contact-relay webhook refused', status => $res->{status} );
        return $go->('retry');
    }

    # Only a relayed message spends the visitor's allowance (peek, then hit).
    $ctx->rate->hit( $BUCKET, $who, limit => $limit );
    $ctx->log->info( 'contact-relay relayed', ref => $ref );
    return $go->( 'sent', $ref );
}

# --- request.route GET /contact-relay/done -----------------------------------
sub done {
    my ( $ctx, $args ) = @_;
    my $req     = $ctx->request;
    my $outcome = $req->query('outcome');
    $outcome = 'invalid' unless Lazysite::Mod::ContactRelay::Message::valid_outcome($outcome);
    my $ref  = Lazysite::Mod::ContactRelay::Message::parse_ref( $req->query('ref') ) ? $req->query('ref') : undef;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $req->query('back') );
    my $body = join "\n",
        '<p>' . esc_html( $ctx->t("contact-relay.outcome.$outcome") ) . '</p>',
        ( $ref ? '<p>' . esc_html( $ctx->t( 'contact-relay.outcome.ref', ref => $ref ) ) . '</p>' : () ),
        '<p><a href="' . esc_attr($back) . '">' . esc_html( $ctx->t('contact-relay.outcome.back') ) . '</a></p>';
    return $ctx->response->html( $outcome eq 'rate' ? 429 : 200, $body );
}

# --- api.action contact-relay-check ------------------------------------------
sub check {
    my ( $ctx, $args ) = @_;
    my $p = Lazysite::Mod::ContactRelay::Message::parse_ref( $args->{params}{ref} )
        or return $ctx->refuse( invalid => $ctx->t('contact-relay.err.ref_format'), field => 'ref' );
    my $ok = $ctx->crypto->verify( 'ref', Lazysite::Mod::ContactRelay::Message::ref_message( $p->{issued}, $p->{nonce_hex} ), $p->{tag_hex} );
    return $ctx->ok( genuine => $ok ? 1 : 0, issued => $ok ? $p->{issued} : undef );
}

# --- config.keys validate ------------------------------------------------------
sub validate_webhook {
    my ( $ctx, $args ) = @_;
    my $v = $args->{value};
    return $ctx->decline if !defined $v || $v eq '' || Lazysite::Mod::ContactRelay::Message::valid_webhook($v);
    return $ctx->refuse( invalid => $ctx->t('contact-relay.err.webhook_https'), field => $args->{key} );
}

1;
