#!/usr/bin/perl
# lazysite-form-handler.pl - form POST receiver, validation, dispatch
use strict;
use warnings;
use POSIX       qw(strftime);
use Digest::SHA qw(hmac_sha256_hex);
use Fcntl       qw(:flock O_RDWR O_CREAT O_WRONLY O_EXCL);
use DB_File;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(encode_json decode_json);

my $LOG_COMPONENT = 'form-handler';

if ( grep { $_ eq '--describe' } @ARGV ) {
    print encode_json( {
            id   => 'form-handler',
            name => 'Form Handler',
            # SM842: the handler types, and which form calls which handler, are
            # the handler contract's (Lazysite::Handlers) - listed by
            # handler-list and configured on the Handlers page - rather than
            # this extension's to declare. It receives a POST and hands it on.
            description => 'Receives form submissions and hands each to the handlers its form '
                . 'names. Delivery is configured on the Handlers page. Switched off, the '
                . 'site\'s forms stop: the handler answers not found.',
            version       => '2.0',
            config_file   => '',
            config_schema => [],
            actions       => [],
    } );
    exit 0;
}

my $DOCROOT = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT}
    or die "DOCUMENT_ROOT not set\n";

# SM842: DELIVERY IS THE HANDLER CONTRACT'S, SO THE MODULE TREE IS REQUIRED.
#
# This extension used to be module-free, so that a missing lib cost a member a
# rate-limit waiver and never anybody a submission. That held only for the
# file, email and webhook targets it carried copies of; the table and connector
# targets needed the lib all along. There is one implementation of delivery
# now, in Lazysite::Handlers, which the timer calls too - two copies would be
# two answers to "where did this submission go". A host where the tree cannot
# be found refuses the submission with the message below, which is the honest
# outcome: the visitor is not thanked for something that was not delivered.
_locate_lib();
my $HANDLERS_OK  = eval { require Lazysite::Handlers; require Lazysite::Paths; 1 };
my $HANDLERS_ERR = $HANDLERS_OK ? '' : ( $@ || 'unknown' );
# SM850: the engine tree is wherever the resolver finds it - a site that moved it
# out of the docroot keeps its form configs there. Without the modules nothing
# below runs: the submission is refused before any of it is read.
my $LAZYSITE_DIR = $HANDLERS_OK ? Lazysite::Paths::lazysite_dir($DOCROOT) : undef;
# SM929: THE request address for this request - the visitor, not the front proxy.
# One reader, cached, because everything below asks the same question about one
# request. Behind a front proxy REMOTE_ADDR is a single constant for every visitor
# a site will ever have, so an address column held the infrastructure's identity
# and anything keyed on it shared one bucket with the world.
{
    my $request_ip;

    sub _request_ip {
        return $request_ip if defined $request_ip;
        require Lazysite::Util;
        $request_ip = Lazysite::Util::request_address(
            Lazysite::Util::trusted_proxy_spec($LAZYSITE_DIR) );
        return $request_ip;
    }
}

my $FORMS_DIR = defined $LAZYSITE_DIR ? "$LAZYSITE_DIR/forms" : undef;
{
    no warnings 'once';    # SM557: set at runtime, read by the module
    $Lazysite::Handlers::DOCROOT = $DOCROOT if $HANDLERS_OK;
}
# SM415: where a native (no-JS) post redirects back to, captured after
# parse_post and consumed by respond_ok/respond_error at the bottom -
# declared here because the capture site precedes them in file order.
our ( $REDIRECT_PAGE, $REDIRECT_FORM ) = ( '', '' );
# SM888 A7: which anti-spam control refused this POST, set by reject() /
# reject_user() and read once by the catch at the bottom of the main eval.
# Declared HERE for the same reason as the pair above - the catch precedes the
# subs in file order, and `our` scopes from its point of declaration, so
# declaring it beside the subs is a compile error under strict rather than a
# silent empty value. The reasoning for the mechanism is with those subs.
our $BLOCK_REASON = '';

# SM934 FV4: A VALIDATION REFUSAL IS NOT AN ANTI-SPAM BLOCK.
#
# $BLOCK_REASON feeds the `blocked` counter, and that counter's own comment says
# what it means: "an anti-spam control blocked this POST - count it so the report
# shows `controls stopped N`". A visitor who mistyped their email address did not
# meet a control, and folding the two together would tell an operator their spam
# defences stopped twenty things when twenty people made a typo - two populations
# in one number, which is the fault SM941 spent a release removing from the
# visitor report.
#
# So validation refusals travel on their own channel and are counted under their
# own outcome. Nothing is lost and nothing is conflated.
our $INVALID_REASON = '';

# SM579: THE SENTENCES A SUCCESSFUL SUBMISSION MAY BE TOLD, keyed by the outcome
# token that selects one. Declared HERE for the third time for the same
# file-order reason as the two above - the main flow chooses a sentence long
# before respond_ok defines how it is delivered, and `our` beside respond_ok is a
# compile error under strict rather than a silent empty value. (SM912 spent ten
# failing assertions on exactly that shape, with `our $PROBE_NOBODY` sitting below
# a main flow that ran at the top.)
#
# THE PROCESSOR'S BANNER HOLDS THE SAME TWO SENTENCES. It has to: the JS path
# takes them from here in JSON, the no-JS path gets a redirect carrying only the
# TOKEN, and the render path is module-free (ADR 0001) so it cannot read this
# file. That is the situation _acl_allows_read is in, and it gets the same
# treatment - carry the copy, and make t/lint/156 responsible for the agreement.
our %OUTCOME_SAID = (
    ok => 'Thank you - your message has been sent.',
    # A connector delivered: the submission left for a service rather than
    # reaching a person. True whether or not the connector keeps an answer, and it
    # promises neither a reply nor a page.
    'ok-processing' =>
        'Thank you - your submission has been received and sent for processing.',
    # SM761: a confirmed opt-in form held it. It promises nothing but the message.
    'ok-verify' =>
        'Thank you - we have sent a message to your email address. Open the link in it to complete your request.',
);

# SM1124 F-3: THE SENTENCES A REFUSAL MAY BE TOLD, keyed by a CODE. A no-JS
# refusal used to put its sentence in `?outcome=` on the redirect back, and the
# page printed whatever that held - so a crafted link made a site's own page say
# anyone's words (the 0.15.9 walk: `outcome=zz59+probe+text`). Now the redirect
# carries the code and, where the sentence has a number or a field name in it, a
# separate plain parameter (`retry`, `n`, `field`); the page owns the wording.
# The JSON (fetch) path is not a URL anyone can forge into a link and keeps
# returning the whole message. `{retry}`, `{n}`, `{field}` are the slots (`{unit}`
# follows `retry`). THE PROCESSOR HOLDS THE SAME TABLE as `my %REFUSED` for the
# reason %OUTCOME_SAID is mirrored, and t/lint/156 holds the two together.
our %REFUSAL_SAID = (
    'unavailable' => 'This form is not accepting submissions right now. Please contact the site owner.',
    'undelivered' => 'This form is not accepting submissions right now (nothing accepted the submission: its delivery is switched off or refused it - the site owner can see why in the event log). Please contact the site owner.',
    'maintenance' => 'This site is in maintenance, so the form was not sent and nothing was stored. Please try again later.',
    'no-uploads'     => 'This form does not accept file uploads.',
    'too-many-files' => 'Too many files (max {n}).',
    'file-too-large' => 'A file is too large (max {n} KiB).',
    'file-type'      => 'A file is of a type this form does not accept.',
    'empty'          => 'Please fill in the form before submitting.',
    'too-fast'       => 'That was too quick - please try again in a moment.',
    'expired' => 'This form was open too long and has expired - please reload the page and send it again.',
    'rate' => 'Too many submissions of this form from your address in the last hour. Please try again in about {retry} {unit}.',
    'field-long' => 'The \'{field}\' field is too long (limit {n} KB). Nothing was saved - shorten it and send the form again.',
    'field-required'   => 'The \'{field}\' field is required.',
    'field-email'      => 'The \'{field}\' field needs an email address.',
    'field-url'        => 'The \'{field}\' field needs a web address.',
    'field-number'     => 'The \'{field}\' field needs a number.',
    'field-max-length' => 'The \'{field}\' field is too long (limit {n}).',
    'field-max'        => 'The \'{field}\' field must be {n} or less.',
    'field-min'        => 'The \'{field}\' field must be {n} or more.',
    'field-pattern'    => 'The \'{field}\' field is not in the expected format.',
    'field-option'     => 'The \'{field}\' field must be one of the choices offered.',
    'email-undeliverable' => 'That email address cannot receive mail. Please check it.',
    'error'            => 'An error occurred - please try again.',
);
# What the redirect may carry besides the code, and the shape each must have; the
# processor applies the same shapes before it prints anything.
our %REFUSAL_PARAM_SHAPE = (
    retry => qr/\A\d{1,6}\z/,
    n     => qr/\A-?\d{1,15}(?:\.\d{1,6})?\z/,
    field => qr/\A[A-Za-z0-9_.-]{1,64}\z/,
);
our ( $REFUSAL_CODE, %REFUSAL_PARAMS ) = ('');

# Hard ceiling on a POST body, so a hostile upload can't exhaust memory before the
# per-form size limits are even checked. Generous; real limits are per-form.
my $MAX_POST_BYTES = 64 * 1024 * 1024;

# N141B: the largest a single submitted FIELD may be.
#
# There was no such constant. Every field was passed through
# sanitise_header($v, 10000), which TRUNCATES - so a value longer than ten
# thousand characters was silently cut and the row stored with ok. A signature
# captured as a data URL arrived with a valid PNG header and no IEND: not a
# rejected submission, a corrupt one recorded as good. A corrupt value stored
# with an ok is worse than a refused one, because nothing downstream can tell
# it happened.
#
# Ten thousand bytes was 0.015% of the request this handler already accepts,
# so it protected nothing that $MAX_POST_BYTES was not already protecting - it
# only decided, silently, which submissions would be damaged rather than
# refused.
#
# One mebibyte, and it REFUSES, naming the field. Generous enough that no
# ordinary text field, long essay or captured signature reaches it, small
# enough to stay a sane per-field bound well inside the request cap.
my $MAX_FIELD_BYTES = 1024 * 1024;

# SM928: the longest a single field may be IN A NOTICE, which is a different
# question from the longest it may be in a submission ($MAX_FIELD_BYTES, a
# mebibyte). A textarea holds a great deal and a chat room is a poor place to
# discover that - so a notice truncates with a marker and the link carries the
# rest, while the STORED submission keeps every character. Deliberately generous
# enough that an ordinary paragraph arrives whole.
my $MAX_NOTICE_FIELD_CHARS = 400;
# SM523: the underscore keys a CLIENT may send (see parse_post).
my %PROTOCOL_KEY = map { $_ => 1 } qw(_form _page _hp _ts _tk);

# --- Main ---

# SM1673 (ruled by the owner, 28 December 2026): THE HANDLER IS ON WHEN IT IS LISTED.
#
# The installer lists `extensions/form-handler.pl` in lazysite.conf once, on install and on
# the first upgrade that knows of it, like the login rate limiter; an operator who removes
# the line has switched the site's forms off. Off, this program answers every request as a
# path that does not exist, before it reads the body, the query string or the form's
# configuration, and changes nothing. The engine's own not-found answer is a rendered page
# of the site; a program with no layout answers the plain 404.
unless ( _handler_enabled() ) {
    print "Status: 404 Not Found\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nNot Found\n";
    exit 0;
}

# SM761: the confirm link is a GET (or the page's POST) on this CGI, with the
# token in the query - it never reaches the form pipeline below.
if ( ( $ENV{QUERY_STRING} // '' ) =~ /(?:\A|&)verify=([^&]*)/ ) {
    handle_verify($1);
    exit 0;
}

my $name = '';    # hoisted so the catch below can attribute a block to its form
eval {
    reject('Method not allowed')
        unless ( $ENV{REQUEST_METHOD} // '' ) eq 'POST';

    my %form = parse_post();
    $name = $form{_form} // '';
    $name =~ s/[^a-zA-Z0-9_-]//g;
    reject('Missing form name') unless $name;

    # SM415: capture where a native post goes back to, BEFORE any check can
    # die - the redirect answers refusals too. Validation is the whole guard
    # against an open redirect: same-site absolute path or nothing.
    #
    # SM1676: a browser reads `/\evil.example` as `//evil.example` and strips a tab
    # or newline from a URL wherever it stands, so a backslash or any control
    # character (C0, DEL) makes a value that is not a path on this site. Such a
    # value is not redirected to; the answer is the one for no page at all.
    {
        my $pg = $form{_page} // '';
        if ( $pg =~ m{\A/} && $pg !~ m{\A//} && $pg !~ /[\\\x00-\x1f\x7f]/ && length($pg) <= 500 ) {
            $REDIRECT_PAGE = $pg;
            $REDIRECT_FORM = $name;
        }
    }

    # SM402: this handler reads NO identity from the request, because it has no
    # way to verify one.
    #
    # It is not behind the auth wrapper - the shipped templates front only
    # lazysite-processor.pl and lazysite-manager-api.pl, and /cgi-bin/ is
    # otherwise a plain ScriptAlias - so the processor's trust-header stripping
    # never runs for it and HTTP_X_REMOTE_USER arrives exactly as the client
    # sent it. There is no configuration under which it could be trusted here:
    # `auth_proxy_trusted` is consulted by the processor, on the request the
    # processor handles, and this handler cannot tell a proxied identity from an
    # invented one.
    #
    # It used to be recorded twice. `_auth_user` on the submission was DEAD -
    # every delivery target skips _-prefixed keys, so it never reached a stored
    # record, an email or a webhook. The audit entry was not: an unverifiable
    # name went into the actor column of lazysite/logs/audit.log, the shared
    # trail every other surface writes to with an identity it HAS verified.
    # A forged name there is a false record in the one artefact whose whole
    # purpose is to say who did something.
    #
    # A public form submission has no verified actor, so it is recorded as
    # having none. The address is still logged, which is the fact that is
    # actually known. A signed-in member's VERIFIED session is a different
    # thing, and since SM1018 it is the actor (see below).

    unless ($HANDLERS_OK) {
        log_event( 'ERROR', $name,
            'the engine modules could not be loaded, so this form cannot deliver',
            error => $HANDLERS_ERR );
        refuse('unavailable');
    }
    my $conf = load_form_conf($name);

    check_honeypot( $form{_hp} // '' );
    # SM1673: the token vouches for the form name and the page it was issued with, so both
    # ride into the check; the old kind (a stamp alone) is judged against the moment this
    # code first ran on the site.
    check_timestamp( $form{_ts} // '', $form{_tk} // '', load_form_secret(),
        $conf->{timestamp_window}, $name, $form{_page} // '', _old_token_cutoff() );

    # SM425: a signed-in member is not the traffic the anonymous rate limit
    # exists to stop, and meeting it mid-form reads as the site being broken.
    # The session cookie is verified CRYPTOGRAPHICALLY (SM411's shared
    # verifier - HMAC over the payload, registry and account checks inside),
    # which is different in kind from the header identity SM402 rightly
    # stripped: nothing here reads X-Remote-User, and the verified name is
    # used as a BOOLEAN for this one decision - it is not recorded on the
    # submission, not written to the audit actor column, and not passed to
    # any handler. The submission stays actor-less; only the limiter learns
    # that SOME verified member is asking.
    #
    # SM1018 (SM1010 Q1, ruled 2026-10-12 as recommended): THE VERIFIED ACCOUNT
    # IS NOW THE DELIVERY'S ACTOR - in the delivery CONTEXT, never as a field.
    # SM402's objection was to an UNVERIFIABLE name (the client's own header) in
    # the actor column; this one is the HMAC-verified session, the same check
    # the waiver above trusts. A handler then knows who caused the event: a
    # table row is owned by the member who wrote it (`created_by`, SM857's
    # personal rows), a notify rule can leave the commenter out, and the audit
    # row says who. The stored submission still carries no name - nothing here
    # adds a field - and X-Remote-User is still never read.
    # The module tree was located at start-up (SM473: `prove -l` puts lib/ on
    # @INC and a real install does not). The attempt still degrades to
    # ANONYMOUS on any failure, because a broken exemption must cost a member
    # a rate limit, never anybody a form.
    my $signed_in = eval {
        # SM557: the package is require'd at runtime, so this file mentions the
        # variable once by design - t/lint/04 refuses the 'used only once' warning.
        no warnings 'once';
        require Lazysite::Auth::Session;
        local $Lazysite::Auth::Session::LAZYSITE_DIR = $LAZYSITE_DIR;
        my ($session) = Lazysite::Auth::Session::verify_session_cookie();
        ( ref $session eq 'HASH' && defined $session->{user} && length $session->{user} )
            ? $session->{user}
            : 0;
    } // 0;
    my $actor = $signed_in ? $signed_in : '';

    # SM1118 (ruled 2026-10-20, #338): A FORM POSTED DURING MAINTENANCE IS REFUSED
    # with the maintenance message and NOT STORED - ahead of the rate limiter (a
    # refusal must not spend a visitor's quota), the uploads and every delivery.
    # The one exception is a verified session that holds `maintenance_access`
    # (the HMAC-verified cookie above, never a header).
    {
        require Lazysite::Maintenance;
        my $mst = Lazysite::Maintenance::status( lazysite_dir => $LAZYSITE_DIR, host => $ENV{HTTP_HOST} );
        if ( $mst->{on} ) {
            my $held = 0;
            if ($signed_in) {
                no warnings 'once';
                require Lazysite::Auth::Settings;
                local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
                $held = ( Lazysite::Auth::Settings::caps_for($signed_in) || {} )->{maintenance_access} ? 1 : 0;
            }
            refuse('maintenance') unless $held;
        }
    }
    if ($signed_in) {
        log_event( 'INFO', 'form', 'rate limit waived: verified session' );
    }
    else {
        # SM929: per VISITOR. Keyed on REMOTE_ADDR the bucket was "$proxy:$hour",
        # so behind a front end one visitor's submissions spent everybody's quota.
        check_rate_limit( $name, _request_ip() || '0.0.0.0', $conf->{rate_limit} );
    }

    # Binary uploads: reject up front (before any handler runs) if the form does
    # not accept files, or a file breaks the form's size / type / count limits.
    if ( my $files = $form{_files} ) {
        refuse('no-uploads') unless $conf->{upload};
        validate_uploads( $files, $conf->{upload} );
    }

    # Reject a contentless submission - every visible field blank and no file
    # uploaded. HTML5 `required` stops this in a browser, so it is almost always an
    # automated/blank POST; saving a "thank you" + an empty record is worse than an
    # honest error.
    my $has_content = ( $form{_files} && @{ $form{_files} } ) ? 1 : 0;
    unless ($has_content) {
        for my $k ( keys %form ) {
            next if $k =~ /^_/;
            if ( defined $form{$k} && $form{$k} =~ /\S/ ) { $has_content = 1; last }
        }
    }
    refuse('empty') unless $has_content;

    # SM934 FV1: the declared field rules, enforced. See validate_fields.
    validate_fields( $name, \%form );

    # SM216: score the (valid) submission; a suspect one is STORED but flagged so
    # it stays out of the notification bell and lands under the Quarantine filter.
    my ( $quarantined, $spam_reason ) = _spam_assessment( \%form, $conf );
    if ($quarantined) {
        $form{_quarantined} = 1;
        $form{_spam_reason} = $spam_reason;
    }

    # SM1535 (ruling 342): CAN THE ADDRESS BE DELIVERED TO? Only on a submission that is
    # otherwise going to be accepted - after the honeypot, the time token and the rate
    # limit (above, which refuse before anything here runs) and after the spam checks - so
    # a form cannot be used to make this server look up or connect to anything. A
    # quarantined submission is held for the owner and is not looked up either. Only a
    # form that sets `email_check` asks, and the module that does it is not loaded for
    # one that does not.
    if ( !$quarantined && $conf->{email_check} ne 'off' ) {
        my @addresses = _email_typed_values( $name, \%form );
        if (@addresses) {
            my $c = _check_email_addresses( $name, $conf, \@addresses );
            if ( $c->{result} eq 'refused' ) {
                log_event( 'INFO', $name, 'an email address was refused as undeliverable',
                    why => $c->{reason}, ip => ( _request_ip() || 'unknown' ) );
                reject_invalid( 'email_undeliverable', 'email-undeliverable' );
            }
            if ( $c->{result} eq 'unverified' ) {
                $form{_email_unverified} = $c->{reason};
                log_event( 'INFO', $name, 'an email address could not be verified; accepted',
                    why => $c->{reason}, ip => ( _request_ip() || 'unknown' ) );
            }
        }
    }

    # SM761: A CONFIRMED OPT-IN FORM DOES NOT DELIVER YET. The submission is held,
    # the address in verify_field is mailed a link, and the handlers run when the
    # link is followed (handle_verify) - so the confirm link is the only path to
    # whatever they deliver. A QUARANTINED submission is not held and mails
    # nobody: it takes the ordinary path below, where every handler that writes
    # to a submitter refuses a quarantined submission (SM913).
    if ( $conf->{verify} && !$quarantined ) {
        refuse('no-uploads') if $form{_files} && @{ $form{_files} };
        my ( $state, $why ) = Lazysite::Handlers::verify_submission(
            $conf->{verify}, $name, { _visible_fields( \%form ) },
            ip   => _request_ip(),
            page => $REDIRECT_PAGE );
        if ( $state eq 'bad-address' ) {
            reject_invalid( 'field_email', 'field-email', $conf->{verify}{verify_field} );
        }
        if ( $state eq 'unavailable' ) {
            log_event( 'ERROR', $name, 'a confirmation could not be started - nothing was held or sent',
                why => $why // '', ip => ( _request_ip() || 'unknown' ) );
            refuse('unavailable');
        }
        log_event( 'INFO', $name,
            $state eq 'sent' ? 'submission held, confirmation sent' : 'submission held, confirmation already sent',
            ip => ( _request_ip() || 'unknown' ) );
        # Held, not stored - but it cost a mail, so it spends the allowance.
        record_rate_stamp( $name, _request_ip() || '0.0.0.0', $conf->{rate_limit} )
            unless $signed_in;
        return respond_ok( $OUTCOME_SAID{'ok-verify'}, 'ok-verify' );
    }

    my ( $delivered, $processed, $stored ) =
        _deliver_targets( $name, \%form, $conf, $actor, _request_ip() );

    # If NOTHING actually accepted the submission - every target disabled, unknown,
    # or failed (e.g. the form handler / its delivery extension is turned off) - the
    # submission was NOT saved. Fail loudly instead of showing a false "thank you".
    unless ($delivered) {
        log_event( 'ERROR', $name, 'form not delivered - no active target',
            ip => ( _request_ip() || 'unknown' ) );
        # SM781: "no active delivery target" sent the OWNER to the binding
        # when a connector had refused the mode; the record already holds the
        # reason. Say what happened - nothing accepted it - and where to look.
        refuse('undelivered');
    }

    _audit_submission( $name, $actor, _request_ip() );    # SM1018: verified, or none
    _after_delivery( $name, \%form, $conf, $actor, $stored, _request_ip() );
    _record_form_event( $name, $form{_quarantined} ? 'quarantined' : 'stored' ); # SM216-2
        # SM952: stored, so it spends the allowance - quarantined included, since the
        # form kept it. A member's post was waived above and spends nothing.
    record_rate_stamp( $name, _request_ip() || '0.0.0.0', $conf->{rate_limit} )
        unless $signed_in;
    # SM579: WHICH TRUE SENTENCE. A connector delivered means the submission left
    # for a service, so it was received and sent for processing - which is what
    # happened, and it promises neither a reply nor a page, because only the author
    # knows whether the site shows the answer anywhere. Everything else keeps the
    # sentence it had.
    my $outcome = $processed ? 'ok-processing' : 'ok';
    respond_ok( $OUTCOME_SAID{$outcome}, $outcome );
};
if ($@) {
    my $err = $@;
    $err =~ s/\s+$//;
    log_event( 'ERROR', $name, 'processing failed', error => $err, ip => ( _request_ip() || 'unknown' ) );
    # SM216-2: an anti-spam control blocked this POST - count it (per form, by
    # reason) so the report shows "controls stopped N", not silence. The code
    # comes from the control that fired, not from the message it printed.
    if ( length $BLOCK_REASON ) { _record_form_event( $name, 'blocked', $BLOCK_REASON ); }
    # SM934: and a declared-rule breach, under its OWN outcome - see
    # $INVALID_REASON for why it is not counted as a block.
    if ( length $INVALID_REASON ) {
        _record_form_event( $name, 'invalid', $INVALID_REASON );
    }
    # USER: messages (e.g. upload too large / wrong type) are safe to show the
    # submitter; everything else gets a generic message.
    if ( $err =~ /^USER:(.*)/s ) { respond_error( $1, $REFUSAL_CODE, \%REFUSAL_PARAMS ); }
    else                         { respond_error( $REFUSAL_SAID{error}, 'error' ); }
}

# --- Delivery, shared by a submission and by a confirmed one (SM761) ---

# SM842: each target NAMES a handler, and the handler contract delivers - the
# same code the schedule calls, one audit line per handler. Returns
# ( $delivered, $processed, $stored ): how many accepted it, how many were
# connectors, and the row a file handler wrote (SM938 D5: the notice links to it).
sub _deliver_targets {
    my ( $name, $submission, $conf, $actor, $ip ) = @_;
    my %form     = %$submission;
    my $handlers = Lazysite::Handlers::read_handlers();
    my $stored;
    my $delivered = 0;
    my $processed = 0;    # SM579: a connector took it onward, see below
    for my $id ( @{ $conf->{targets} } ) {
        my $r = Lazysite::Handlers::deliver(
            $id, { _visible_fields( \%form ) },
            origin      => 'form',
            source      => "form:$name",
            store       => $name,
            ip          => $ip,                   # SM929: the visitor, not the proxy
            actor       => $actor,                # SM1018: the verified account, or none
            files       => $form{_files},
            quarantined => $form{_quarantined},
            spam_reason => $form{_spam_reason},
            email_unverified => $form{_email_unverified},    # SM1535
            ( defined $handlers ? ( handlers => $handlers ) : () ),
        );
        $delivered++             if $r->{ok};
        $stored //= $r->{stored} if $r->{ok} && ref $r->{stored} eq 'HASH';
        # SM579: DID ANYTHING LEAVE THE SITE FOR A SERVICE? A connector handler
        # sends the submission onward to be processed rather than to a person, so
        # "your message has been sent" is the one thing that did not happen. The
        # type comes from deliver's own answer, not from reading the conf again.
        $processed++ if $r->{ok} && ( $r->{type} // '' ) eq 'connector';
    }
    return ( $delivered, $processed, $stored );
}

# What follows a delivery that was accepted: the log line, the audit row, the
# notice, and the form's own acknowledgement.
sub _after_delivery {
    my ( $name, $form, $conf, $actor, $stored, $ip ) = @_;
    log_event( 'INFO', $name, 'form received', ip => ( $ip || 'unknown' ) );

    # The audit row is the caller's, written beside the delivery that earned it
    # (_audit_submission, SM1018: the verified actor, or none).
    #
    # SM216: a quarantined (suspect) submission is stored but does NOT ring the
    # bell - the sysop finds it under the Submissions Quarantine filter.
    _notify_submission( $name, $conf->{notify_mode}, $form, $stored )
        unless $form->{_quarantined};    # SM113 badge

    # SM1362 (ruling 123): the form's own acknowledgement, when its conf asks for
    # one. Best-effort: the submission is kept whatever becomes of this, so the
    # visitor's answer does not change, and the reason goes to the log.
    if ( $conf->{acknowledge} ) {
        my $ack_why = Lazysite::Handlers::acknowledge_form( $conf->{acknowledge}, { _visible_fields($form) },
            quarantined => $form->{_quarantined}, form => $name );
        log_event( ( length $ack_why ? 'WARN' : 'INFO' ), $name,
            ( length $ack_why ? 'the submitter was not acknowledged' : 'the submitter was acknowledged' ),
            ( length $ack_why ? ( why => $ack_why )                  : () ) );
    }
    return;
}

# SM761: THE CONFIRM LINK, ?verify=<token> on this CGI.
#
#   GET   a page asking to confirm, and changes nothing: a mail scanner fetches
#         links, and a fetch must not confirm anybody (the unsubscribe link's
#         rule, SM1073).
#   POST  uses the token - once - and runs the form's handlers on what was held.
#
# The token is 256 random bits and the store keeps only its hash, so there is
# nothing to guess and a lookup is one bounded file read (the store holds at most
# 500 holds). A used or unknown token says the same thing, so a probe learns
# nothing. If every target refuses the confirmed submission, the hold is put back
# and the link works again: a confirmation must not lose what it confirmed.
sub handle_verify {
    my ($token) = @_;
    my $method = $ENV{REQUEST_METHOD} // 'GET';
    return _verify_page( 405, 'Not allowed', 'This link takes a GET or a POST.' )
        unless $method eq 'GET' || $method eq 'HEAD' || $method eq 'POST';
    return _verify_page( 503, 'Not available', 'This site cannot confirm requests right now. Please try the link again later.' )
        unless $HANDLERS_OK;
    $token = '' unless defined $token && $token =~ /\A[0-9a-f]{64}\z/;
    require Lazysite::FormVerify;
    my $posting = $method eq 'POST';
    my ( $state, $e ) = $posting
        ? Lazysite::FormVerify::take( $DOCROOT, $token )
        : Lazysite::FormVerify::peek( $DOCROOT, $token );

    return _verify_page( 503, 'Not available',
        'This site cannot confirm requests right now. Please try the link again later.' )
        if $state eq 'fault';
    return _verify_page( 400, 'This link is not valid',
        'This link is not one this site is holding, or it has already been used. Nothing was changed.' )
        if $state eq 'unknown';

    my $form = $e->{form} // '';
    $form =~ s/[^a-zA-Z0-9_-]//g;
    my $conf = eval { load_form_conf($form) };
    my $ver  = ref $conf eq 'HASH' ? ( $conf->{verify} || {} ) : {};

    if ( $state eq 'expired' ) {
        return _verify_redirect( $ver->{verify_expired} )
            if $posting && defined $ver->{verify_expired};
        return _verify_page( 410, 'This link has expired',
            'The time to confirm this request has passed. Nothing was done; please send the form again.' );
    }

    # An unexpired hold, not yet used.
    return _verify_page( 200, 'Confirm your request',
        'Confirm that you asked for this. Nothing happens until you do.', $token )
        unless $posting;

    unless ( ref $conf eq 'HASH' ) {
        Lazysite::FormVerify::restore( $DOCROOT, $e );
        log_event( 'ERROR', $form, 'a confirmation could not run: the form is not configured',
            ip => ( _request_ip() || 'unknown' ) );
        return _verify_page( 503, 'Not available', 'This request could not be completed right now. Please try the link again later.' );
    }
    my %form = %{ $e->{fields} || {} };
    my ( $delivered, $processed, $stored ) = _deliver_targets( $form, \%form, $conf, '', $e->{ip} // '' );
    unless ($delivered) {
        Lazysite::FormVerify::restore( $DOCROOT, $e );
        log_event( 'ERROR', $form, 'a confirmed form was not delivered - no active target; the hold is kept',
            ip => ( _request_ip() || 'unknown' ) );
        return _verify_page( 503, 'Not available', 'This request could not be completed right now. Please try the link again later.' );
    }
    _audit_submission( $form, '', $e->{ip} // '' );
    _after_delivery( $form, \%form, $conf, '', $stored, $e->{ip} // '' );

    # THE CONSENT RECORD: the click, kept on purpose.
    my ( $ok, $why ) = Lazysite::FormVerify::consent( $DOCROOT,
        form    => $form,
        page    => $e->{page},
        address => $form{ $ver->{verify_field} // '' },
        sent    => $e->{sent},
        ip      => _request_ip() || '' );
    log_event( 'WARN', $form, 'the consent record could not be written', why => $why // '' ) unless $ok;
    _record_form_event( $form, 'stored' );
    require Lazysite::Audit;
    {
        no warnings 'once';
        local $Lazysite::Audit::LAZYSITE_DIR = $LAZYSITE_DIR;
        eval { Lazysite::Audit::audit_log( '', 'verify', $form, _request_ip() || '', 'ok', 'form', 'confirmed' ); 1 };
    }
    return _verify_redirect( $ver->{verify_done} )
        if defined $ver->{verify_done};
    return _verify_page( 200, 'Confirmed', 'Thank you - your request is confirmed.' );
}

# A site path from the form's conf, or nothing: one /, no scheme, no spaces.
sub _verify_redirect {
    my ($path) = @_;
    return _verify_page( 200, 'Done', 'Thank you.' )
        unless defined $path && $path =~ m{\A/(?!/)[^\s\\\x00-\x1f\x7f]{0,499}\z};
    print "Status: 303 See Other\r\n";
    print "Location: $path\r\n";
    print "Cache-Control: no-store\r\n";
    print "Referrer-Policy: no-referrer\r\n\r\n";
    return;
}

# A page of its own - no layout, script, stylesheet or outside resource, and no
# Referer, because the URL that reached it carries the token.
sub _verify_page {
    my ( $code, $title, $text, $token ) = @_;
    my $esc = sub {
        my $s = shift // '';
        $s =~ s/&/&amp;/g;
        $s =~ s/</&lt;/g;
        $s =~ s/>/&gt;/g;
        $s =~ s/"/&quot;/g;
        $s =~ s/'/&#39;/g;
        return $s;
    };
    my $form = defined $token
        ? '<form method="post" action="?verify=' . $esc->($token) . '">'
        . '<button type="submit" name="confirm" value="1">Confirm</button></form>'
        : '';
    binmode( STDOUT, ':utf8' );
    print "Status: $code\r\n";
    print "Content-Type: text/html; charset=utf-8\r\n";
    print "Cache-Control: no-store\r\n";
    print "Referrer-Policy: no-referrer\r\n";
    print "X-Robots-Tag: noindex\r\n";
    print "Content-Security-Policy: default-src 'none'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'\r\n\r\n";
    print '<!doctype html><html lang="en"><head><meta charset="utf-8">'
        . '<meta name="viewport" content="width=device-width, initial-scale=1">'
        . '<meta name="robots" content="noindex"><title>' . $esc->($title) . '</title></head>'
        . '<body><main><h1>' . $esc->($title) . '</h1><p>' . $esc->($text) . "</p>$form</main></body></html>\n";
    return;
}

# --- Config ---

# SM231, widened by SM928: `notify:` IS THREE STATES, NOT TWO.
#
# It was a boolean - off, or on. The ruling of 2026-09-30 adds `full`, which is
# `on` plus the submitted fields in the notice body, and makes it OPT-IN: a site
# that upgrades keeps the one-line notice it has, because the alternative is that
# every upgrading site starts broadcasting customer-written text into whatever
# chat room it was configured with, on the strength of a setting made when the
# notice was one line long. Nobody re-consents to a change they did not read about.
#
# Absent or unrecognised => 'on', so every existing form behaves exactly as before.
# An unrecognised value is NAMED rather than silently treated as on, because a
# value the code ignores is the shape feedback_a_declaration_the_code_ignores
# refuses - and `notify: fll` failing quietly to the old behaviour is precisely
# how an operator concludes the feature does not work.
#
# SM938 D2: THE PARSE IS Lazysite::Notify::form_notify_mode NOW, so the manager
# can show what a form does with its notices without a second reader of this
# line. The WARN stays here, on the delivery path, where it is news.
sub _conf_notify_mode {
    my ( $text, $form ) = @_;
    my ( $mode, $bad )  = eval {
        unless ( $INC{'Lazysite/Notify.pm'} ) { _locate_lib(); require Lazysite::Notify; }
        Lazysite::Notify::form_notify_mode($text);
    };
    $mode //= 'on';    # the engine modules would not load: the default stands
    log_event( 'WARN', $form // 'form',
        'unrecognised notify: value - the notice stays one line', value => $bad )
        if defined $bad;
    return $mode;
}

# Optional binary-upload constraints. Present any of these keys to enable file
# uploads on the form; absent (undef) = the form accepts no files.
#   upload_max_kb:    <int>           max size of EACH file, KiB
#   upload_max_files: <int>           max number of files per submission
#   upload_accept:    jpg, png, pdf   allowed extensions (also matched loosely
#                                     against the part's Content-Type)
sub _upload_rules {
    my ($text) = @_;
    return undef unless $text =~ /^\s*upload_(?:max_kb|max_files|accept)\s*:/m;
    my ($kb)   = $text =~ /^\s*upload_max_kb\h*:\h*(\d+)/m;
    my ($maxn) = $text =~ /^\s*upload_max_files\h*:\h*(\d+)/m;
    my ($acc)  = $text =~ /^\s*upload_accept\h*:\h*(.+?)\h*$/m;
    my @accept = grep { length }
        map { my $x = lc $_; $x =~ s/^\s+|\s+$//g; $x =~ s/^\.//; $x }
        split /[,\s|]+/, ( $acc // '' );
    return {
        max_kb    => ( $kb   ? $kb + 0   : 5120 ),    # 5 MiB default
        max_files => ( $maxn ? $maxn + 0 : 5 ),
        accept    => \@accept,                        # empty = any type
    };
}

sub load_form_conf {
    my ($name) = @_;
    my $path = "$FORMS_DIR/$name.conf";
    reject("Form '$name' not configured") unless -f $path;

    open( my $fh, '<:utf8', $path ) or reject("Cannot read form config");
    my $text = do { local $/; <$fh> };
    close $fh;

    # SM842: a form's targets name handlers and nothing else. An inline target
    # left in a config the upgrade did not reach is said in the log - it is
    # never delivered, because delivering it would be a second way to name a
    # destination, one no listing shows and nobody with the destination's
    # permission vetted.
    my ( $ids, $inline ) = Lazysite::Handlers::parse_form_conf($text);
    log_event( 'ERROR', $name, 'this form has inline targets, which no longer deliver - '
            . 'run lazysite-handlers.pl convert (SM842)', count => scalar @$inline )
        if @$inline;
    my @targets = @$ids;
    reject("No targets configured for form '$name'") unless @targets;

    my $upload = _upload_rules($text);

    # SM401: per-form submission ceiling, submissions per address per hour.
    # Absent leaves the shipped default of 5; `off` (or 0) removes the limit for
    # a form whose access is already controlled another way.
    my $rate_limit;
    if ( my ($rl) = $text =~ /^\s*rate_limit\h*:\h*(\S+)/m ) {
        $rate_limit = ( lc $rl eq 'off' || lc $rl eq 'none' ) ? 0
            : ( $rl =~ /^\d+$/ ) ? $rl + 0
            :                      undef;
    }

    # SM501: per-form validity window for the render timestamp, in seconds.
    # Absent leaves the shipped 7200 (two hours). A long careful form crosses
    # two hours as the ORDINARY case, and the refusal lands after the typing -
    # which is the worst possible moment for it. `off` removes the age ceiling
    # for a form whose access is controlled another way; the HMAC and the
    # too-fast floor are unaffected either way, so this relaxes staleness and
    # nothing else.
    my $ts_window;
    if ( my ($tw) = $text =~ /^\s*timestamp_window\h*:\h*(\S+)/m ) {
        $ts_window = ( lc $tw eq 'off' || lc $tw eq 'none' ) ? 0
            : ( $tw =~ /^\d+$/ ) ? $tw + 0
            :                      undef;
    }

    # SM216: per-form quarantine scoring config. quarantine defaults ON - a false
    # positive still arrives (just unannounced, under the Quarantine filter), so
    # cheap heuristics are safe on by default. spam_keywords is a comma-separated
    # operator list; spam_url_threshold is the min URL count that flags (default 2).
    my ($q)  = $text =~ /^\s*quarantine\h*:\h*(\S+)/m;
    my ($kw) = $text =~ /^\s*spam_keywords\h*:\h*(.+?)\h*$/m;
    my ($ut) = $text =~ /^\s*spam_url_threshold\h*:\h*(\d+)/m;
    # SM930: OFF BY DEFAULT, unlike the other three. They are content heuristics
    # about what a message says; this one is about WHO IT CLAIMS TO BE FROM, and a
    # form that genuinely is for internal use would start quarantining its real
    # traffic the day it was upgraded. The engine does not change what a site
    # already does without being asked.
    my ($od) = $text =~ /^\s*spam_own_domain\h*:\h*(\S+)/m;

    # SM1535: `email_check: domain | mailbox | off`. A missing key is off, so a form that
    # never asked is unchanged by an upgrade. A spelling this does not know is read as off
    # and said in the log: the check is not made, and the owner should know that.
    my ($ec) = $text =~ /^\s*email_check\h*:\h*(\S+)/m;
    $ec = defined $ec ? lc $ec : 'off';
    if ( $ec !~ /\A(?:domain|mailbox|off)\z/ ) {
        log_event( 'WARN', $name, "email_check: '$ec' is not domain, mailbox or off - read as off, "
                . 'so this form does not check its email addresses' );
        $ec = 'off';
    }

    return {
        targets            => \@targets,
        upload             => $upload,
        notify_mode        => _conf_notify_mode( $text, $name ),    # SM231/SM928
        quarantine         => ( defined $q  ? $q      : 'on' ),
        spam_keywords      => ( defined $kw ? $kw     : '' ),
        # SM1527: whether the site's list applies; the one reader the manager uses.
        site_spam_keywords => Lazysite::Handlers::form_site_keywords_on($text) ? 'on' : 'off',
        spam_url_threshold => ( defined $ut ? $ut + 0 : 2 ),
        spam_own_domain    => ( defined $od ? $od     : 'off' ),    # SM930
        email_check        => $ec,            # SM1535
        rate_limit         => $rate_limit,    # SM401; undef = default
        timestamp_window   => $ts_window,     # SM501; undef = default, 0 = off
        acknowledge        => Lazysite::Handlers::form_acknowledgement($text),    # SM1362
        verify             => Lazysite::Handlers::form_verification($text),       # SM761
    };
}

# SM216: quarantine scoring - store-but-flag a suspect submission (kept out of the
# notification bell, shown under the Submissions Quarantine filter) rather than
# reject it. A false positive costs nothing (the message still arrives, just
# unannounced), which is what makes cheap content heuristics safe on by default.
# Signals: >= spam_url_threshold LINKS in the visible text (see _count_links -
# SM913 S1 widened this from "written with a scheme" to "written by somebody"),
# any operator keyword, and a submission whose fields are one value said three
# times (_one_value_everywhere, SM913 S3).
# Returns (0|1, reason). Content-based and server-side - no tracker, no CAPTCHA.
sub _spam_assessment {
    my ( $form, $conf ) = @_;
    return ( 0, '' )
        if lc( $conf->{quarantine} // 'on' ) =~ /^(?:0|off|no|false|disabled)$/;

    my $text = '';
    for my $k ( keys %$form ) {
        next if $k =~ /^_/;
        $text .= ' ' . $form->{$k}
            if defined $form->{$k} && !ref $form->{$k};
    }

    my @reasons;
    my $threshold = ( $conf->{spam_url_threshold} // 2 ) + 0;
    my $urls      = _count_links($text);
    # The WORD stays "urls" though the counting widened: it is stored in every
    # quarantined record and read back by the Submissions page, and a rename
    # would leave the store holding two spellings of one fact for no gain.
    push @reasons, "$urls urls" if $threshold > 0 && $urls >= $threshold;

    # SM1527: THE UNION OF THE FORM'S OWN WORDS AND THE SITE'S LIST, matched exactly
    # as the form's own always were (same split, same case-blind substring, same
    # reason, first word wins). The form's words go first, so a form that matched
    # on its own list gives the reason it always gave. `site_spam_keywords: off`
    # leaves the form's own words alone.
    my @words;
    @words = split /\s*,\s*/, $conf->{spam_keywords}
        if defined $conf->{spam_keywords} && length $conf->{spam_keywords};
    push @words, _site_spam_keywords() unless lc( $conf->{site_spam_keywords} // 'on' ) eq 'off';
    for my $kw (@words) {
        next unless length $kw;
        if ( $text =~ /\Q$kw\E/i ) { push @reasons, "keyword '$kw'"; last }
    }

    if ( my $host = _disguised_link($text) ) { push @reasons, "a link written as '$host'" }
    if ( my $host = _shortener_link($text) ) { push @reasons, "a link shortener '$host'" }
    if ( my $why  = _one_value_everywhere($form) )       { push @reasons, $why }
    if ( my $why  = _email_field_injection($form) )      { push @reasons, $why }  # SM1379
    if ( my $why  = _own_domain_sender( $form, $conf ) ) { push @reasons, $why }

    return @reasons ? ( 1, join( ' + ', @reasons ) ) : ( 0, '' );
}

# SM1527: the site's spam keywords - lazysite/forms/spam-keywords.json, read through
# Lazysite::Handlers::site_spam_keywords (the manager's reader too). A missing file
# is an empty list. A file that is not a JSON array of strings is logged ONCE and
# read as empty: the owner's typo must never cost a visitor their message.
sub _site_spam_keywords {
    my ( $words, $problem ) = Lazysite::Handlers::site_spam_keywords($FORMS_DIR);
    log_event( 'WARN', 'form', "lazysite/forms/spam-keywords.json $problem - read as an empty list; "
            . 'fix or remove the file (the site keyword list is not applied)' )
        if length $problem;
    return @$words;
}

# SM1535: THE EMAIL ADDRESSES A FORM ASKED TO HAVE CHECKED - every field the form
# declares as type `email` that holds a value, read from the same sidecar the field
# rules are enforced from (see validate_fields). A field that is an address by its name
# or by what it holds, and is not declared one, is not looked up: the declaration is
# what the owner said, and validate_fields has already held these to the address shape.
# The sidecar's declared fields (the file validate_fields enforces, read the same way:
# as bytes, and no file or an unreadable one is no fields). Kept apart from
# validate_fields, which the tests lift whole.
sub _form_rules {
    my ($form_name) = @_;
    return [] unless defined $FORMS_DIR;
    my $path = "$FORMS_DIR/$form_name.rules";
    return [] unless -f $path;
    open my $fh, '<:raw', $path or return [];
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $spec = eval { JSON::PP::decode_json($raw) };
    return [] unless ref $spec eq 'HASH' && ref $spec->{fields} eq 'ARRAY';
    return $spec->{fields};
}

sub _email_typed_values {
    my ( $form_name, $form ) = @_;
    my @out;
    for my $f ( @{ _form_rules($form_name) } ) {
        next unless ref $f eq 'HASH' && ( $f->{type} // '' ) eq 'email';
        my $v = $form->{ $f->{name} // '' };
        next if !defined $v || ref $v;
        $v =~ s/\A\s+//;
        $v =~ s/\s+\z//;
        push @out, $v if length $v;
    }
    return @out;
}

# SM1535: the check itself, in Lazysite::EmailCheck, loaded only now that a check runs.
# The site's own domain is EHLO's name, and the sender MAIL FROM gives is the one the
# site's notify mail goes out as (Lazysite::Mail::site_sender, the mailer's own chain).
sub _check_email_addresses {
    my ( $form_name, $conf, $addresses ) = @_;
    require Lazysite::EmailCheck;
    require Lazysite::Mail;
    require Lazysite::Util;
    my $host = Lazysite::Util::request_host();
    $host = '' unless defined $host;
    $host =~ s/:\d+\z//;
    unless ( length $host ) { ($host) = _site_own_domains() }
    return Lazysite::EmailCheck::check(
        addresses => $addresses,
        level     => $conf->{email_check},
        cache_dir => "$LAZYSITE_DIR/cache/email-check",
        helo      => $host,
        mail_from => Lazysite::Mail::site_sender($DOCROOT),
        log       => sub { log_event( $_[0], $form_name, $_[1] ) },
    );
}

# SM930, RULED 2026-10-01: A SENDER ON THE SITE'S OWN DOMAIN IS A FORGERY SIGNAL,
# shipped as a heuristic and OFF BY DEFAULT behind `spam_own_domain`.
#
# A public enquiry form is for people outside the organisation. Somebody inside it
# has a mailbox, a phone and a colleague; they do not write to themselves through
# the website. The site owner found this one: of six spam submissions to their site,
# one gave its sender address as someone@<that site's own domain>, and simulating
# the rule against the nine stored submissions quarantined 6 of 6 junk and delivered
# 3 of 3 genuine - it was the only signal that caught number four on its own.
#
# THE FILING CONDITIONED THIS ON THE SUBMISSION BEING UNAUTHENTICATED AND THE ENGINE
# CANNOT TELL. A stored submission carries no actor at all, deliberately: SM402
# removed `_auth_user` because it was forgeable and was reaching the audit trail's
# actor column, and SM924 re-measured and confirmed it. So there is no authenticated
# case to exempt, the rule applies to every submission including a staff member
# testing the form from their own desk, and that is the second reason the default is
# off. Quarantine, never refusal: the message is stored and recoverable from the
# Submissions page, so a wrong guess costs nobody the message.
#
# TWO THINGS THIS DELIBERATELY DOES NOT DO.
#
# (1) IT MATCHES THE WHOLE FIELD VALUE, not an address mentioned inside one. "I
# wrote to info@<this site> last week and heard nothing" is a GENUINE enquiry, and
# it is the shape a frustrated customer writes - quarantining it would be the one
# false positive this heuristic cannot afford, because the sender would never know.
#
# (2) IT NEVER STRIPS BEYOND `www.`. The filing asks for the registrable domain and
# getting that right needs a public-suffix list, which this engine does not ship. A
# naive strip of one label would make a site at `mysite.github.io` match every other
# site on `github.io`, and `example.co.uk` match the whole of `.co.uk` - the same
# class of error as a substring match, which is what
# feedback_substring_matching_false_positives names. So the candidates are the host
# itself and the host without a leading `www.`, and a SUBDOMAIN of either matches
# (on a label boundary - `notexample.com` does not match `example.com`). A site on
# `shop.example.com` therefore does not flag `someone@example.com`: a miss, chosen
# over a class of false positive that would quarantine strangers' real mail.
sub _own_domain_sender {
    my ( $form, $conf ) = @_;
    # `// ''` and not `// 'off'`: _load_form_conf is the ONE place that says what
    # the default is, and it always sets this key. A second 'off' here would be a
    # second statement of the same default - and a sabotage proved it was already
    # unreachable, so flipping it changed nothing a test could see. An absent value
    # is simply not in the on-list, which fails safe without claiming to be the
    # default.
    return ''
        unless lc( $conf->{spam_own_domain} // '' ) =~ /^(?:1|on|yes|true|enabled)$/;
    my @own = _site_own_domains();
    return '' unless @own;

    for my $k ( sort keys %$form ) {
        next if $k =~ /^_/;
        my $v = $form->{$k};
        next if !defined $v || ref $v;
        $v             =~ s/\A\s+//;
        $v             =~ s/\s+\z//;
        next unless $v =~ /\A[^\s\@]+\@([A-Za-z0-9.-]+)\z/;
        my $domain = lc $1;
        $domain =~ s/\.\z//;
        for my $own (@own) {
            next unless $domain eq $own || $domain =~ /\.\Q$own\E\z/;
            return "sender claims an address at this site's own domain";
        }
    }
    return '';
}

# The domains this site answers as. BOTH sources, because they can disagree and
# either one being right is enough for this purpose: the host the request actually
# arrived on (SM926 ruled that the presented host IS the host) and `site_url` from
# the site config, interpolated because it ships as
# `${REQUEST_SCHEME}://${SERVER_NAME}` and that resolves through the same request
# host. A bare label with no dot is not a domain and is dropped, so a dev site on
# `localhost` contributes nothing rather than matching oddly.
sub _site_own_domains {
    require Lazysite::Util;
    my @hosts = ( Lazysite::Util::request_host() );
    if ( defined $LAZYSITE_DIR && open my $fh, '<:utf8', "$LAZYSITE_DIR/lazysite.conf" ) {
        while ( my $l = <$fh> ) {
            next unless $l =~ /^site_url\s*:\s*(\S+)/;
            my $url = Lazysite::Util::interpolate_env($1);
            push @hosts, $1 if $url =~ m{^[A-Za-z][A-Za-z0-9+.-]*://([^/:]+)};
            last;
        }
        close $fh;
    }

    my ( %seen, @own );
    for my $h (@hosts) {
        next unless defined $h && length $h;
        my $host = lc $h;
        $host =~ s/:\d+\z//;
        $host =~ s/\.\z//;
        for my $cand ( $host, ( $host =~ s/\Awww\.//r ) ) {
            next unless length $cand && $cand =~ /\./;
            push @own, $cand unless $seen{$cand}++;
        }
    }
    return @own;
}

# SM913 S1: COUNT THE LINKS SOMEBODY WROTE, not the ones written with a scheme.
#
# The count used to be `() = $text =~ m{https?://}gi`, and the spam that arrived
# on a live form for two months wrote its opt-out host as `brnd .li/delist` - a
# link-shortener with a SPACE inserted, which is the shape used to defeat link
# filters and which that pattern cannot see at all. It was the one marker present
# in all three sales pitches.
#
# THREE SHAPES, AND DELIBERATELY NOT A FOURTH. A scheme; a `www.` host; a host
# with a path. A BARE `example.com` in prose is NOT counted, and that omission is
# the whole reason this is safe to turn on for everybody:
#
#   * `photo.png`, `report.pdf`, `Node.js` - a filename is a host-shaped thing
#     with no path and no www, and counting it would flag somebody describing
#     their own attachment.
#   * `ada@example.net` - an address is a host-shaped thing too. Addresses are
#     removed before anything is counted. Measured, that strip is narrower than
#     it first looks: a BARE host is not counted anyway, so an ordinary address
#     was never going to score. What it actually protects against is an address
#     followed by a path - `sales@host.tld/x`, and the free-mail senders in the
#     reported spam - so it is defence in depth rather than the load-bearing
#     guard. Saying so because the first version of this comment claimed more.
#
# Each match counts once however it is written, so a pitch quoting one host three
# ways is one link, not three.
sub _count_links { my @hosts = _link_hosts( $_[0] ); return scalar @hosts }

# The hosts of the links counted above, each once, lower-case, `www.` removed.
sub _link_hosts {
    my ($text) = @_;
    return () unless defined $text && length $text;

    # Addresses first: the local part would otherwise leave a bare host behind.
    ( my $t = $text ) =~ s/\S+@\S+//g;

    # `www.` is stripped from the KEY, or one site named twice - once with the
    # prefix and once without, which is how people actually write - counts as two
    # links and reaches a threshold of two on its own.
    my %seen;
    my $note = sub { ( my $h = lc $_[0] ) =~ s/\Awww\.//; $seen{$h}++ if length $h };

    while ( $t =~ m{https?://([^\s/]+)}gi )                       { $note->($1) }
    while ( $t =~ m{\b((?:www\.)[a-z0-9-]+(?:\.[a-z0-9-]+)+)}gi ) { $note->($1) }
    while ( $t =~ m{\b([a-z0-9-]+(?:\.[a-z0-9-]+)+)/\S}gi )       { $note->($1) }

    # And the shape the field actually found - see _disguised_link.
    if ( my $host = _disguised_link($t) ) { $note->($host) }

    my @hosts = sort keys %seen;
    return @hosts;
}

# SM913 S2 (ruled R2): A LINK SHORTENER IS A REASON ON ITS OWN.
#
# A first-contact message from a stranger that hides its destination behind a
# shortener is close to diagnostic, and the reported spam carried two on one host.
# One link, not two, is enough - the URL threshold stays for ordinary links. A
# shortener is matched as a LINK (a scheme, `www.`, or a path after the host, as
# _link_hosts finds them), so the word `bit.ly` in a sentence is not one.
#
# The list is INSIDE the sub: this CGI runs its request before the file's later
# top-level statements execute, so an `our` list down here would still be empty.
sub _shortener_link {
    my ($text) = @_;
    my %short = map { ( $_ => 1 ) } qw(
        bit.ly      bitly.com tinyurl.com t.co      goo.gl    ow.ly
        is.gd       v.gd      buff.ly     rebrand.ly brnd.li  cutt.ly
        shorturl.at tiny.cc   rb.gy       t.ly      bl.ink    short.io
        s.id        lnkd.in   tr.im       shorte.st adf.ly    soo.gd
    );
    for my $host ( _link_hosts($text) ) {
        return $host if $short{$host};
    }
    return '';
}

# SM913 S1, the part that is a signal on its own rather than a countable link.
#
# `brnd .li/delist` - a host with a SPACE before its top-level domain and a path
# after it. The reported spam wrote its shortener that way twice in one message,
# which is the marker present in all three sales pitches, and the reason is that
# it defeats a link filter while still being readable to a person who retypes it.
#
# COUNTING IT WAS NOT ENOUGH, and the real message is why: both of its links were
# the SAME host, and this counter deduplicates by host on purpose - so a pitch
# quoting one shortener twice scored one link against a threshold of two and
# sailed through. Deduplicating is right (a person naming one site three ways is
# not three links) and so the disguise has to be its own reason.
#
# THE PATH IS WHAT MAKES IT SAFE. Without it, `... at the shop .Then I left` -
# a space before a full stop, which sloppy typing does produce - would match.
# With it, the string has to look like somebody typing a link they did not want
# read as one, and nothing honest has that shape.
sub _disguised_link {
    my ($text) = @_;
    return '' unless defined $text && length $text;
    return lc "$1.$2" if $text =~ m{\b([a-z0-9-]{2,})\s+\.([a-z]{2,6})/\S}i;
    return '';
}

# SM913 S3: A SUBMISSION WHOSE FIELDS ARE ONE THING SAID THREE TIMES is not a
# message anybody wrote.
#
# The gibberish submission on that form carried name, subject and message as
# upper-case letter runs, each containing THE SAME 7-DIGIT NUMBER. No URL rule
# will ever see that, and no dictionary or list has to be maintained to catch it.
#
# Two shapes, both needing at least three filled fields so that a two-field form
# (a name and a message that repeats it) cannot trip:
#
#   * every field reduces to the same text;
#   * one run of five or more digits appears in every field. A reference number
#     legitimately appears in two fields now and then; in all of them, with
#     nothing else shared, it is a bot checking whether the form delivers.
#
# SM1379 (ruling 133, triage T-34): EMAIL FIELDS ARE LEFT OUT. They counted, so a
# bot that put its number in name, subject and message and a RANDOM ADDRESS in
# the email field broke both shapes - the address differs from the others and
# need not carry the run. A sender's address is the one field that is never a
# repetition of the message, so it says nothing about this rule either way.
# See _email_fields for what counts as one.
sub _one_value_everywhere {
    my ($form) = @_;
    my %email  = _email_fields($form);
    my @vals   = map { $form->{$_} }
        grep {
        !/^_/ && !$email{$_} && defined $form->{$_} && !ref $form->{$_} && length $form->{$_}
        }
        sort keys %$form;
    return '' unless @vals >= 3;

    my %norm;
    for my $v (@vals) {
        ( my $n = lc $v ) =~ s/[^a-z0-9]+//g;
        $norm{$n}++ if length $n;
    }
    return 'every field holds the same value' if 1 == keys %norm;

    my @runs = ( $vals[0] =~ /(\d{5,})/g );
    for my $run (@runs) {
        return "the number $run is in every field"
            if @vals == grep { index( $_, $run ) >= 0 } @vals;
    }
    return '';
}

# SM1379: WHICH FIELDS ARE EMAIL FIELDS. Two ways to know, either enough:
#
#   * its name says so - `email`, `e-mail`, `your_email`, `email-address`;
#   * its value is one address and nothing else (the shape a browser's
#     type=email accepts), whatever the field is called.
#
# The name marks a field whatever it holds, which is what the injection check
# below needs: an email field holding SQL with spaces in it is not
# address-shaped. A field the rules sidecar declares `type: email` needs no
# third test: validate_fields has already refused any value of it that is not
# address-shaped, so whatever reaches here is caught by the value test (a
# sabotage disabling a sidecar reader here changed no outcome, which is why
# there is none). Returns a hash of field name => how it was known.
sub _email_fields {
    my ($form) = @_;
    my %email;
    for my $k ( keys %$form ) {
        next if $k =~ /^_/;
        my $v = $form->{$k};
        next if !defined $v || ref $v;
        if ( $k =~ /(?:\A|[_\W])e-?mail(?:\z|[_\W])/i ) { $email{$k} = 'name' }
        elsif ( $v =~ /\A\s*[^\s\@]+\@[^\s\@.]+(?:\.[^\s\@.]+)+\s*\z/ ) { $email{$k} = 'value' }
    }
    return %email;
}

# SM1379: AN EMAIL FIELD HOLDING QUOTES OR SQL is a probe, not an address.
#
# The scanner that found SM934 put its payload into the email field, and a form
# with no rules sidecar has no `type: email` check to refuse it. An address
# needs no quote and no SQL, so either in a field that is an
# email field by declaration or by name is quarantined - stored, kept off the
# bell, recoverable, never refused (SM913's rule: a wrong guess costs nobody the
# message). The reason names the field and never repeats the value, which is
# the probe's own text.
#
# A BARE SEMICOLON IS NOT THIS SIGNAL. `a@x;b@y` names two recipients, and the
# acknowledgement path refuses it by name and records why (t/unit/forms/60); a
# quarantine here would pre-empt that record. A semicolon followed by SQL is
# still caught by the SQL shapes.
#
# ONE APOSTROPHE IN THE LOCAL PART PASSES (ruling 138, 2026-11-06). It is legal
# there and real addresses carry it (o'brien@example.org), so an address with a
# single apostrophe before the @ is not a probe by that alone. A second one, an
# apostrophe in the domain or outside an address, a double quote and a backtick
# still quarantine, as do the SQL comments and shapes below, whatever the quotes.
sub _email_field_injection {
    my ($form) = @_;
    my %email = _email_fields($form);
    for my $k ( sort keys %email ) {
        my $v = $form->{$k};
        next if !defined $v || ref $v || !length $v;
        return "the email field '$k' holds quotes or SQL"
            if $v =~ /["`]/
            || ( $v =~ /'/ && !_one_local_part_apostrophe($v) )
            || $v =~ m{/\*|--(?:\s|\z)}
            || $v =~ m{ \b (?: select \b .* \b from
                        | union \b .* \b select
                        | insert \s+ into
                        | delete \s+ from
                        | drop \s+ (?: table | database )
                        | update \b .+ \b set
                        | sleep \s* \(
                        | benchmark \s* \(
                        | waitfor \s+ delay
                        | (?: or | and ) \s+ \d+ \s* = \s* \d+ ) }xi;
    }
    return '';
}

# SM1379 (ruling 138): is this one address whose only apostrophe is one in its
# local part?
sub _one_local_part_apostrophe {
    my ($v) = @_;
    return 0 unless ( $v =~ tr/'// ) == 1;
    return $v =~ /\A\s*[^\s\@']*'[^\s\@']*\@[^\s\@'.]+(?:\.[^\s\@'.]+)+\s*\z/ ? 1 : 0;
}

# SM115: one line per submission in the audit trail - the submitter is the
# public, so the actor is blank (SM402), or since SM1018 the account a VERIFIED
# session cookie names, and origin is "form". SM842: through
# Lazysite::Audit, now that this extension loads the module tree, so the trail
# has one writer and one reading of its own switch (N13-04's marked copy and
# the lint that pinned the two together are gone with the copy). Each
# handler's outcome is its own line, written by Lazysite::Handlers::deliver.
sub _audit_submission {
    my ( $form, $user, $ip ) = @_;
    eval {
        require Lazysite::Audit;
        no warnings 'once';
        local $Lazysite::Audit::LAZYSITE_DIR = $LAZYSITE_DIR;
        Lazysite::Audit::audit_log( $user, 'submit', $form, $ip, 'ok', 'form' );
        1;
    };
    return;
}

# SM216-2's five reason codes, kept here as the vocabulary rather than as a
# matcher: honeypot, too_fast, expired, token, rate. Each is passed by the
# control that raises the refusal (see `reject` / `reject_user`), and a refusal
# with no code is not an anti-spam control - method, validation, delivery - and
# is deliberately not counted. extensions/stats.pl buckets whatever code arrives
# and has its own `other` fallback, so it needs no matching list.

# SM216-2: append one outcome line so the stats extension can fold blocked-vs-stored
# counts into its day-buckets. Append-only, one line per event, so concurrent
# POSTs never race (O_APPEND under a lock). Counts only - the form name, an
# outcome (stored|quarantined|blocked) and, for a block, a reason code; never any
# submitted field. Best-effort: a stats hiccup must never fail a submission.
sub _record_form_event {
    my ( $form, $outcome, $reason ) = @_;
    ( my $f = defined $form ? "$form" : '' ) =~ s/[^a-zA-Z0-9_-]//g;
    return unless length $f;
    return unless defined $LAZYSITE_DIR;
    my $dir = "$LAZYSITE_DIR/stats/form-events";
    eval {
        make_path($dir) unless -d $dir;
        # Q14g (SM974): the UTC day, the calendar the stats extension keys every
        # day bucket by. The local date put an outcome in the wrong day's
        # bucket for as many hours as the host is from UTC.
        my $day = strftime( '%Y-%m-%d', gmtime );
        my %ev  = ( t => time(), day => $day, form => $f, outcome => "$outcome" );
        $ev{reason} = "$reason" if defined $reason && length $reason;
        if ( open my $fh, '>>', "$dir/$day.jsonl" ) {
            flock $fh, LOCK_EX;
            print {$fh} encode_json( \%ev ) . "\n";
            close $fh;
        }
        1;
    };
    return;
}

# SM113: raise a sysop notification for a new submission. Append-only store
# the manager reads for its unread badge. Best-effort (never blocks delivery).
# SM928 defect 2: THE SUBMITTED FIELDS, AS VALUES.
#
# The notifier used to receive the form's NAME and nothing else, so the documented
# override at lazysite/notify-templates/submission.xmpp.tt could restyle seven
# variables that did not include a single submitted field. The extension point was
# real, reached, and could not express the one thing an operator wanted from it -
# the data never crossed the call.
#
# What crosses now is STRUCTURE, not a formatted block: formatting belongs in a
# template, which is the whole reason the fields have to arrive as values. Notify
# derives the default body from this.
#
# THE LABELS ARE THE FIELD NAMES, HUMANISED, AND THAT IS A KNOWN COMPROMISE. The
# form DEFINITION holds `Your name *` and `What do you need it to do? *`; it lives
# in the page's `:::form` block, which the processor parses and this handler never
# sees - the form's .conf carries targets and upload limits, not fields. So `name`
# becomes `Name` and `what_do_you_need` becomes `What do you need`. Real labels
# need the handler to read the form definition, which is its own piece of work and
# is recorded in SM928 rather than guessed at here.
sub _submitted_fields {
    my ($form) = @_;
    my @out;
    for my $k ( sort keys %$form ) {
        next if $k =~ /^_/;    # _form _page _ts _tk _hp and the downstream marks
        my $v = $form->{$k};

        # A FILE UPLOAD IS A FILENAME, NOT A FILE. `_files` is skipped above with
        # the other internals; any field whose value is a reference is named and
        # not serialised, because a chat room is not where bytes go.
        next if ref $v;
        $v = '' unless defined $v;
        $v =~ s/\A\s+//;
        $v =~ s/\s+\z//;
        next unless length $v;    # an empty optional field is not "Telephone:"

        # Cap it. A textarea holds a great deal and a chat room is a poor place to
        # discover that; the link carries the rest.
        my $capped = 0;
        if ( length($v) > $MAX_NOTICE_FIELD_CHARS ) {
            $v      = substr( $v, 0, $MAX_NOTICE_FIELD_CHARS );
            $capped = 1;
        }

        ( my $label = $k ) =~ s/[_-]+/ /g;
        $label = ucfirst $label;
        push @out, { name => $k, label => $label, value => $v, truncated => $capped };
    }

    # The names of any uploaded files, as one field. The name, never the bytes.
    if ( ref $form->{_files} eq 'ARRAY' && @{ $form->{_files} } ) {
        my @names = grep { length } map { ref $_ eq 'HASH' ? ( $_->{name} // '' ) : "$_" }
            @{ $form->{_files} };
        push @out, { name => '_files', label => 'Files', value => join( ', ', @names ),
            truncated => 0 }
            if @names;
    }
    return \@out;
}

# SM938 D5: where a submission notice links. The submission itself when a file
# handler stored it and said which row; the Handlers page otherwise - a form that
# only emails or writes a table row has no stored row this page can show.
sub _submission_url {
    my ($stored) = @_;
    return '/manager/handlers'
        unless ref $stored eq 'HASH'
        && ( $stored->{id} // '' ) =~ /\A[0-9a-f]{16}\z/
        && length( $stored->{file} // '' );
    ( my $f = $stored->{file} ) =~ s{([^A-Za-z0-9/_.~-])}{sprintf '%%%02X', ord $1}ge;
    return "/manager/submission?file=$f&id=$stored->{id}";
}

sub _notify_submission {
    my ( $form, $notify_mode, $fields, $stored ) = @_;
    $notify_mode = 'on' unless defined $notify_mode && length $notify_mode;
    return unless defined $LAZYSITE_DIR;
    my $logdir = "$LAZYSITE_DIR/logs";
    return unless -d $logdir;
    ( my $f = defined $form ? "$form" : '' ) =~ s/[\r\n]+/ /g;

    # SM231 emission control, PER FORM. A partner's three-day programme
    # established the scale: 46 form steps per participant across 15
    # participants is 690 notices where five were wanted. Batching them would
    # need pending state and a timer lazysite does not have; the answer is that
    # a form says whether it announces itself.
    #
    # Default ON, so every existing form behaves exactly as before and a site
    # that never sets this notices nothing. `notify: off` in the form's own
    # .conf silences that form alone - the other forty-one steps stay quiet
    # while the five that matter still speak. (Site-wide silencing of the whole
    # type is the separate `emit.submission` key in notify.conf.)
    # The VALUE is passed in, never re-read here: load_form_conf calls reject()
    # on a missing or empty config, and aborting a request from inside a
    # best-effort notification would be a spectacular way to fail.
    return if $notify_mode eq 'off';

    # SM928: the fields travel ONLY on `notify: full`, which is the opt-in the
    # ruling requires. On `on` - the default, and every form that has never been
    # touched - the notice stays exactly the one line it has always been, so an
    # upgrade emits nothing it did not emit yesterday.
    my $carry = $notify_mode eq 'full' ? _submitted_fields($fields) : undef;

    # SM136: prefer the shared notify path (bell + optional XMPP delivery). This
    # extension ships without `use lib`, so locate the module tree the same way the
    # processor's lazy-require does; on any failure fall through to the plain
    # bell-store append below so a submission notice is never lost.
    #
    # SM928 defect 4 moved `url` off `/manager/extensions` to the Handlers page; it
    # said a deep link needed the store PATH, which only the handler that stored
    # it knows. SM938 D5 is that plumbing: the file handler reports the row it
    # wrote, and the notice links to that one submission.
    my $url  = _submission_url($stored);
    my $sent = eval {
        unless ( $INC{'Lazysite/Notify.pm'} ) {
            _locate_lib();
            require Lazysite::Notify;
        }
        Lazysite::Notify::notify( $DOCROOT, {
                type    => 'submission',
                message => "New form submission: $f",
                target  => $f,
                url     => $url,
                ( $carry && @$carry ? ( fields => $carry ) : () ),
        } );
    };
    # SM925 X3: $@ WAS DISCARDED HERE. The `require` is inside the eval, so when
    # Net::XMPP was not installed this is where "Can't locate Net/XMPP.pm in @INC"
    # was raised - on every submission - and dropped. The one sentence that would
    # have ended an operator's afternoon in its first minute was produced and
    # thrown away, and the fall-through below made the failure look like success.
    #
    # Falling through to the bell store is still right - a notice must never be
    # lost to a broken delivery path - so this reports and continues rather than
    # aborting. Two states that were one: a delivery that declined (no endpoint
    # configured, nothing to say) and a delivery that DIED.
    log_event( 'WARN', 'form-notify',
        'the shared notify path failed, so this notice reaches the bell only',
        form => $f, error => "$@" )
        if !$sent && length( $@ // '' );
    return if $sent;

    my $line = encode_json( {
            ts      => time(),
            type    => 'submission',
            message => "New form submission: $f",
            target  => $f,
            url     => $url,                        # SM938 D5 - see the notify call
    } );
    open my $fh, '>>', "$logdir/notices.jsonl" or return;
    print {$fh} "$line\n";
    close $fh;
    return;
}

# SM934 FV1: ENFORCE THE RULES THE PAGE DECLARED.
#
# Before this, the handler performed exactly two content checks - uploads, and
# "not entirely blank" - and nothing else. `required`, `email`, `max:N` and
# `pattern:` were rendered into the HTML and enforced by the browser alone, so
# they held for a visitor using a form and not at all for a direct POST, which is
# the traffic that needs them. A scanner put `' OR '1'='1'-- -` in a field
# declared `email` and it was stored: not an injection (the storage path escapes
# correctly) but a declaration the engine ignored.
#
# THE RULES ARRIVE FROM THE RENDER, not from the submission. `_page` is
# visitor-supplied, so a submitter who could name the page holding the rules could
# name one with none; the sidecar is keyed on the same `_form` that already
# selects the conf. See _write_form_rules in the processor for why it is derived
# at render rather than stored in the conf.
#
# NO FILE MEANS NO RULES, AND THAT IS DELIBERATE (FV2's answer, applied to the
# whole set): a form whose page has not been rendered since the upgrade enforces
# nothing rather than refusing everybody. Upgrading a live site must not take its
# forms off the air.
# A declared-rule breach: the submitter's message, and a reason code that lands
# in `invalid` rather than in the anti-spam `blocked` tally.
sub reject_invalid {
    my ( $code, $said, $name, $n ) = @_;
    $INVALID_REASON = defined $code ? $code : '';
    refuse( $said, undef, { field => $name, ( defined $n ? ( n => $n ) : () ) } );
    return;
}

# SM1526: is $v what the chooser $f offered? A select or radio posts exactly one
# option. A checklist posts each ticked option joined by "; " (_field_add), each
# followed by "=N" under checklist-qty (_fold_quantities). An option may itself
# contain "; ", so the list is walked position by position rather than split.
sub value_is_offered {
    my ( $v, $f ) = @_;
    my @opts = grep { defined $_ && !ref $_ && length $_ } @{ $f->{options} };
    return 0 unless @opts;
    if ( ( $f->{choice} // 'one' ) ne 'many' ) {
        return scalar grep { $_ eq $v } @opts;
    }
    my $n     = length $v;
    my %seen  = ( 0 => 1 );
    my @queue = (0);
    while ( defined( my $pos = shift @queue ) ) {
        for my $o (@opts) {
            next unless substr( $v, $pos, length $o ) eq $o;
            my $end = $pos + length $o;
            if ( $f->{qty} && substr( $v, $end ) =~ /\A(=\d+)/ ) {
                $end += length $1;
            }
            return 1 if $end == $n;
            next unless substr( $v, $end, 2 ) eq '; ';
            my $next = $end + 2;
            next if $seen{$next}++;
            push @queue, $next;
        }
    }
    return 0;
}

sub validate_fields {
    my ( $form_name, $form ) = @_;
    return unless defined $FORMS_DIR;
    my $path = "$FORMS_DIR/$form_name.rules";
    return unless -f $path;

    # SM1526: READ AS BYTES. decode_json wants the UTF-8 bytes encode_json wrote;
    # a :utf8 layer handed it characters, and a rules file holding one non-ASCII
    # option ("Café") died in the decode and enforced NOTHING for the whole form.
    open my $fh, '<:raw', $path or return;
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $spec = eval { JSON::PP::decode_json($raw) };
    return unless ref $spec eq 'HASH' && ref $spec->{fields} eq 'ARRAY';

    for my $f ( @{ $spec->{fields} } ) {
        next unless ref $f eq 'HASH';
        my $name = $f->{name};
        next unless defined $name && length $name;

        # A file field's value is a file, and validate_uploads already owns it.
        next if $f->{file};

        my $v = $form->{$name};
        $v = '' unless defined $v && !ref $v;

        # FV3: `required` BINDS ONLY ON A FIELD THE FORM DECLARES, and the
        # sidecar is the list of declarations - so a visitor can never be
        # refused for a field they were not shown. A declared field missing
        # from the post entirely is the same case as one posted empty.
        if ( $f->{required} && $v !~ /\S/ ) {
            reject_invalid( 'field_required', 'field-required', $name );
        }

        # Everything below is a check on a VALUE, so an empty optional field
        # passes - which is also what the browser does: it applies `pattern`,
        # `type` and `maxlength` to a value and leaves emptiness to `required`.
        next unless length $v;

        # SM1526: A CHOOSER'S VALUE IS ONE THE FORM OFFERED. A browser posts an
        # option's value, so anything else is a script posting the placeholder
        # label or a made-up string. An empty value is not reached here: it is
        # `required`'s to refuse above, and an optional chooser accepts it.
        if ( ref $f->{options} eq 'ARRAY' && @{ $f->{options} } ) {
            reject_invalid( 'field_option', 'field-option', $name )
                unless value_is_offered( $v, $f );
        }

        if ( ( $f->{type} // '' ) eq 'email' ) {
            # Deliberately the shape a browser checks, not RFC 5322. `type=email`
            # requires one `@`, a non-empty local part and a dot-bearing domain;
            # matching that keeps the server and the page agreeing, and this is
            # the field the scanner's payload went into.
            reject_invalid( 'field_email', 'field-email', $name )
                unless $v =~ /\A[^\s\@]+\@[^\s\@.]+(?:\.[^\s\@.]+)+\z/;
        }
        elsif ( ( $f->{type} // '' ) eq 'url' ) {
            reject_invalid( 'field_url', 'field-url', $name )
                unless $v =~ m{\Ahttps?://\S+\z}i;
        }
        elsif ( ( $f->{type} // '' ) eq 'number' ) {
            reject_invalid( 'field_number', 'field-number', $name )
                unless $v =~ /\A-?\d+(?:\.\d+)?\z/;
        }

        if ( ( $f->{bound} // '' ) eq 'length' ) {
            reject_invalid( 'field_max', 'field-max-length', $name, $f->{max} )
                if defined $f->{max} && length($v) > $f->{max};
        }
        elsif ( ( $f->{bound} // '' ) eq 'value' && $v =~ /\A-?\d/ ) {
            reject_invalid( 'field_max', 'field-max', $name, $f->{max} )
                if defined $f->{max} && $v > $f->{max};
            reject_invalid( 'field_min', 'field-min', $name, $f->{min} )
                if defined $f->{min} && $v < $f->{min};
        }

        next unless defined $f->{pattern};

        # FV2: A PATTERN THE BROWSER WOULD IGNORE IS IGNORED HERE TOO.
        #
        # This is the hazard SM934 was ruled around, and it is SM921 inverted. A
        # browser compiles `pattern` as new RegExp("^(?:"+p+")$", "v") and the
        # specification's answer to one that will not compile is to IGNORE THE
        # ATTRIBUTE IN FULL - which is how a shipped `tel` pattern validated
        # nothing and said nothing. If the server compiled that same string as a
        # Perl regex and refused on it, the visitor would be refused for a rule
        # their browser accepted; worse, treating "cannot compile" as "nothing
        # matches" would turn a form from accepting everything into accepting
        # nobody, on one bad character.
        #
        # So the browser's own judgement is asked, BY NAME, from the one place it
        # lives. lint 204 holds that Lazysite::Validate::html_pattern_problem is
        # the only copy of it and that every caller reaches it this way; a second
        # copy here is exactly what that lint forbids. A module that will not load
        # means no judgement available, which means no enforcement - the same safe
        # direction as a missing file.
        my $browser_problem = eval {
            require Lazysite::Validate;
            Lazysite::Validate::html_pattern_problem( $f->{pattern} );
        };
        next unless defined $browser_problem;
        next if length $browser_problem;

        # ANCHORED, because the browser anchors: ^(?:...)$ around the whole
        # value. An unanchored match here would accept a value that merely
        # CONTAINS something the pattern describes, which is looser than the page
        # and would let the payload this filing came from through a `pattern`
        # intended to exclude it.
        my $re = eval { qr/\A(?:$f->{pattern})\z/ };
        next unless $re;    # not compilable as Perl either: absent, as above
        reject_invalid( 'field_pattern', 'field-pattern', $name )
            unless $v =~ $re;
    }
    return;
}

# Enforce the form's upload constraints; reject() (die) on the first violation.
sub validate_uploads {
    my ( $files, $cfg ) = @_;
    refuse( 'too-many-files', undef, { n => $cfg->{max_files} } )
        if @$files > $cfg->{max_files};
    my %ok = map { $_ => 1 } @{ $cfg->{accept} };
    for my $f (@$files) {
        my $kb = int( ( length( $f->{data} ) + 1023 ) / 1024 );
        refuse( 'file-too-large', undef, { n => $cfg->{max_kb} },
            "File '$f->{filename}' is too large (max $cfg->{max_kb} KiB)." )
            if $kb > $cfg->{max_kb};
        next unless keys %ok;
        my ($ext) = lc( $f->{filename} ) =~ /\.([a-z0-9]+)$/;
        refuse( 'file-type', undef, {},
            "File type not allowed: $f->{filename} (accepted: "
                . join( ', ', @{ $cfg->{accept} } ) . ').' )
            unless $ext && $ok{$ext};
    }
    return;
}

# --- POST parsing ---

sub parse_post {
    my $len  = $ENV{CONTENT_LENGTH} || 0;
    my $type = $ENV{CONTENT_TYPE}   || '';
    my $data = '';

    reject('Upload too large') if $len > $MAX_POST_BYTES;

    binmode STDIN;    # binary-safe: file parts carry raw bytes
    if ( $len > 0 ) { read( STDIN, $data, $len ); }
    else            { local $/; $data = <STDIN> // ''; }

    my %form;
    my @files;
    if ( $type =~ m{multipart/form-data.*boundary=(.+)}i ) {
        my $boundary = $1;
        $boundary =~ s/^\s+//;
        $boundary =~ s/["\s]+$//;
        for my $part ( split /--\Q$boundary\E/, $data ) {
            # part = optional CRLF, headers, blank line, body, trailing CRLF
            next unless $part =~ /\A\r?\n?(.*?)\r?\n\r?\n(.*)\z/s;
            my ( $head, $body ) = ( $1, $2 );
            next unless $head =~ /name="([^"]*)"/i;
            my $name = $1;
            $body =~ s/\r?\n\z//;    # drop the CRLF that precedes the next boundary
            if ( $head =~ /filename="([^"]*)"/i ) {
                my $filename = $1;
                next unless length $filename;    # an empty file input - skip
                my ($ctype) = $head =~ /Content-Type:\s*([^\r\n]+)/i;
                push @files, {
                    field    => $name,
                    filename => $filename,
                    type     => ( $ctype // 'application/octet-stream' ),
                    data     => $body,
                };
            }
            else {
                _field_add( \%form, _text($name), _text( field_value( $name, $body ) ) );
            }
        }
    }
    else {
        for my $pair ( split /&/, $data ) {
            my ( $k, $v ) = split /=/, $pair, 2;
            next unless defined $k;
            $k =~ s/\+/ /g;
            $k =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
            $v //= '';
            $v =~ s/\+/ /g;
            $v =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
            _field_add( \%form, _text($k), _text( field_value( $k, $v ) ) );
        }
    }
    # SM523: the engine's status meta is ENGINE-OWNED. Every key that reaches a
    # gate, a target or a stored record with a leading underscore is set HERE
    # or downstream (_files, _quarantined, _spam_reason, _submitted, _ip) -
    # except the five protocol keys the renderer emits. A visitor who posted
    # _quarantined=1 used to mute their own notification and skew the counts,
    # because the SM216 block only ever SET the flags on top of what arrived.
    for my $k ( keys %form ) {
        next unless $k =~ /^_/;
        next if $PROTOCOL_KEY{$k};
        delete $form{$k};
    }
    $form{_files} = \@files if @files;
    _fold_quantities( \%form );
    return %form;
}

# SM904: A FIELD IS DECODED ONCE, HERE, AND NOWHERE ELSE.
#
# %XX becomes chr(hex) above and a multipart text part is taken raw, so every
# field left this sub as BYTES - "Hervé" as six code points, C3 and A9 among
# them. Every consumer then treated a byte as a character and encoded it
# again: the >>:utf8 submissions store, insert_row, the JSON payload to the
# SMTP script, the :utf8 STDOUT the thank-you renders through. A live lead
# was stored as "HervÃ©" on 2026-09-24; the API path (a JSON body, decoded
# by decode_json) was never affected, which is how the fault was placed here.
#
# After field_value, so MAX_FIELD_BYTES keeps counting bytes. A body that is
# not valid UTF-8 is left as it was - utf8::decode leaves the string alone
# and that reads it as Latin-1, which is the one reading of a Latin-1 body
# that loses nothing. File parts are not text and stay raw.
sub _text {
    my ($s) = @_;
    return $s unless defined $s;
    utf8::decode($s);
    return $s;
}

# SM401: a REPEATED key accumulates rather than overwriting.
#
# One name submitted several times is how HTML has always expressed a
# multi-select, and a plain assignment kept only the last one - so a checkbox
# group silently lost every tick but the final one. Silently, because the
# submission still arrived and still looked well-formed. SM539: the multipart
# branch kept that assignment after the urlencoded one had learnt better, so
# a form with an upload lost its ticks; both branches now come through here.
sub _field_add {
    my ( $form, $k, $v ) = @_;
    if ( exists $form->{$k} && length $form->{$k} ) {
        $form->{$k} .= "; $v" if length $v;
    }
    else {
        $form->{$k} = $v;
    }
    return;
}

# SM401: fold `field~qty~OPTION` inputs back into their field.
#
# checklist-qty asks a question the flat name/value shape cannot carry: WHICH
# options, and HOW MANY of each. The alternative was to teach this handler the
# form's field types, which it does not have and should not - the page defines
# the form, the handler receives it. Encoding the relationship in the NAME keeps
# the handler generic: it needs no schema, only a rule.
#
# A quantity is kept only when its option was actually ticked, so unticking a box
# and leaving a number behind - which is exactly what a person does when they
# change their mind - does not submit a quantity for something they deselected.
sub _fold_quantities {
    my ($form) = @_;
    my %qty;
    for my $k ( keys %$form ) {
        next unless $k =~ /\A(.+)~qty~(.+)\z/s;
        my ( $base, $opt ) = ( $1, $2 );
        my $v = $form->{$k};
        delete $form->{$k};
        next unless defined $v && $v =~ /\A\s*\d+\s*\z/ && $v + 0 > 0;
        $qty{$base}{$opt} = $v + 0;
    }
    for my $base ( keys %qty ) {
        my @ticked = grep { length } split /\s*;\s*/, ( $form->{$base} // '' );
        my @out;
        for my $opt (@ticked) {
            push @out, exists $qty{$base}{$opt} ? "$opt=$qty{$base}{$opt}" : $opt;
        }
        $form->{$base} = join '; ', @out if @out;
    }
    return;
}

# SM1673: IS THIS EXTENSION LISTED? The reading is the engine's (Lazysite::Manager::Extensions,
# _enabled_map): an entry under the `extensions:` header of lazysite.conf, the list ending at the
# first line that does not begin with a space. It is written out here because the handler loads
# no more of the engine than it needs. Where the engine tree cannot be found the handler cannot
# say, and answers as it always has (its refusal for want of the modules, below).
sub _handler_enabled {
    return 1 unless defined $LAZYSITE_DIR;
    open( my $fh, '<:utf8', "$LAZYSITE_DIR/lazysite.conf" ) or return 0;
    my ( $in, $on ) = ( 0, 0 );
    while ( my $l = <$fh> ) {
        chomp $l;
        if ( $l =~ /^extensions\s*:\s*$/ ) { $in = 1; next }
        if ( $in && $l =~ /^\s+-\s+(.+)$/ ) { ( my $e = $1 ) =~ s/\s+$//; $on = 1 if $e eq 'extensions/form-handler.pl' }
        elsif ( $in && $l !~ /^\s/ ) { $in = 0 }
    }
    close $fh;
    return $on;
}

# --- Security ---

sub check_honeypot {
    my ($hp) = @_;
    reject( 'Spam detected', 'honeypot' ) if defined $hp && length $hp;
}

# SM1673: A FORM'S TIME TOKEN IS BOUND TO ITS FORM AND ITS PAGE.
#
# The token was an HMAC of the stamp alone, so one taken from any public page was good for
# any form's name - a form on a gated page included. It is now an HMAC over a versioned
# encoding of three values, each written as a four byte big-endian length and then its
# bytes (pack N/a*), after the fixed tag `lazysite-form-token`, a NUL, `v2` and a NUL.
#
#   - The length comes first and counts bytes, so where one value ends and the next begins
#     is fixed by the message and not by what a value holds: a form `ab` on page `c` and a
#     form `a` on page `bc` are different messages, and so are values that hold a NUL or
#     any separator one might have chosen.
#   - The tag makes the message start with a letter. The old kind's message was the stamp,
#     digits only, so no message of one kind is a message of the other.
#   - Text is taken as UTF-8 bytes (a decoded string is encoded, a byte string is left), so
#     the render, which has the page's bytes, and this handler, which has decoded them, make
#     the same message for the same page.
#
# The render path makes the same token in lazysite-processor/output.pm (_form_token); it
# loads no module, so the two are written out twice, and t/unit/forms/1690 holds that they
# agree.
sub _token_bytes {
    my ($s) = @_;
    $s = '' unless defined $s;
    utf8::encode($s) if utf8::is_utf8($s);
    return $s;
}

sub form_token {
    my ( $ts, $secret, $form, $page ) = @_;
    my $msg = "lazysite-form-token\0v2\0" . pack( 'N/a* N/a* N/a*', map { _token_bytes($_) } $ts, $form, $page );
    return hmac_sha256_hex( $msg, $secret );
}

# Equal text in a time that does not depend on where the first difference is.
sub _same_token {
    my ( $x, $y ) = @_;
    return 0 unless defined $x && defined $y && length $x == length $y;
    my $d = 0;
    $d |= ord( substr $x, $_, 1 ) ^ ord( substr $y, $_, 1 ) for 0 .. length($x) - 1;
    return $d == 0 ? 1 : 0;
}

# SM1673: TOKENS OF THE OLD KIND ARE GOOD FOR THE WINDOW AFTER AN UPGRADE, AND NO LONGER.
#
# A page open in a browser across the upgrade carries a token made by the old code. The
# code cannot know when it was upgraded, so it records the moment it FIRST RUNS on the
# site, once, in a small file in this handler's own store, and an old-kind token is taken
# only when its stamp is earlier than that moment. The new render makes no old-kind token,
# so none can be later than it. An old-kind token is also taken only while now is no later
# than the record plus the form's window (check_timestamp), or plus 7200 seconds when the
# window is 0: that setting turns the age ceiling off, and an old token must not be kept
# good for ever by it. So old tokens stop working one window (two hours by default) after
# the record.
#
# The record is written under a temporary name and linked into place, so a second request
# cannot overwrite the first's. A record that cannot be read or written is a fault, and
# the answer to a fault is no old tokens: undef here, never a guess.
sub _old_token_cutoff {
    return undef unless defined $FORMS_DIR;
    my $path = "$FORMS_DIR/.token-binding-since";
    unless ( -e $path ) {
        my $tmp = "$path.$$";
        my $old = umask 007;    # a store file is 0660 at most (SM1518)
        _ensure_dir_for($path);
        my $made = sysopen( my $fh, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0660 );
        umask $old;
        if ($made) {
            my $ok = print {$fh} time() . "\n";
            $ok = close($fh) && $ok;
            link( $tmp, $path ) if $ok;    # fails when another request got there first
            unlink $tmp;
        }
        log_event( 'WARN', 'form-token', 'the first-run record could not be written; old-kind tokens are refused', error => "$!" )
            unless -f $path;
    }
    return undef unless -f $path && open( my $in, '<', $path );
    my $line = <$in>;
    close $in;
    return defined $line && $line =~ /\A(\d{1,12})\s*\z/ ? $1 + 0 : undef;
}

sub check_timestamp {
    my ( $ts, $tk, $secret, $window, $form, $page, $old_before ) = @_;
    reject( 'Invalid submission', 'token' ) unless $ts && $tk;
    reject( 'Invalid submission', 'token' ) unless $ts =~ /^\d+$/;

    # SM1673: the token is the one made for THIS form and THIS page. The old kind
    # (the stamp alone) is taken only for a stamp before the recorded moment
    # ($old_before, undef when it cannot be read), and only while now is no later
    # than that moment plus the form's window, or plus 7200 when the window is 0:
    # a window of 0 switches the age ceiling off, which must not keep a token of
    # the old kind good for ever. The same span bounds its age at the record (a
    # first run writes the record now, so a token of any age was "before" it).
    # Both kinds are worked out, so the time taken does not say which matched.
    my $bound  = _same_token( $tk, form_token( $ts, $secret, $form, $page ) );
    my $legacy = _same_token( $tk, hmac_sha256_hex( $ts, $secret ) );
    reject( 'Invalid submission', 'token' )
        unless $bound
        || ( $legacy
        && defined $old_before
        && $ts < $old_before
        && $ts >= $old_before - ( $window || 7200 )
        && time() <= $old_before + ( $window || 7200 ) );
    my $age = time() - $ts;

    # SM888 A7: THE TIMING REFUSALS ARE SHOWN; THE TOKEN ONES ARE NOT.
    #
    # The field reported "a form posted within a second of page load fails with
    # a generic error". It was refusing correctly - the floor is real - and the
    # reason was discarded one word from being shown: reject() dies plain,
    # reject_user() dies USER:, and only USER: reaches the submitter.
    #
    # The two kinds of refusal above and below are not the same kind of event,
    # which is why this is not "make them all visible":
    #
    #   The three `Invalid submission` refusals are TOKEN failures - missing,
    #   malformed, wrong HMAC - and they are what an attacker drives. Telling
    #   them apart tells a forger which half of the attempt was wrong, so they
    #   stay generic.
    #
    #   Too fast and expired happen to REAL PEOPLE holding a token this site
    #   issued: the HMAC has already matched. Nothing is being probed - the
    #   visitor typed quickly or left the page open. Telling them costs nothing
    #   (the floor is three seconds and it is in this file) and saves them
    #   retyping a form they believe ate their answer.
    refuse( 'too-fast', 'too_fast' )
        if $age < 3;

    # SM501: per-form, defaulting to the shipped two hours. 0 disables the age
    # ceiling only - the HMAC above still has to match, so a submission cannot
    # be forged or replayed from another form, and the too-fast floor still
    # applies. Undef is the default rather than "no limit", so a malformed value
    # in a form conf tightens nothing and loosens nothing.
    $window = 7200 unless defined $window;
    # Shown, for the same reason as the floor above: this is a page that sat
    # open, not a token that failed. A visitor told only "an error occurred"
    # re-submits the same stale page and is refused identically.
    refuse( 'expired', 'expired' )
        if $window && $age > $window;
}

# SM401: the limit is PER FORM, and the default is unchanged.
#
# Five an hour per address is right for a public contact form and wrong for an
# authenticated office team working through twenty-five data-entry pages from one
# office address - which is a real deployment, not a hypothetical.
#
# WHY NOT "EXEMPT LOGGED-IN USERS" ON A HEADER - AND WHY THE COOKIE PATH NOW
# DOES (SM425). This handler is NOT behind the auth wrapper: the templates
# front only lazysite-processor.pl and lazysite-manager-api.pl with it, and
# /cgi-bin/ is otherwise a plain ScriptAlias. So HTTP_X_REMOTE_USER arrives
# here exactly as the client sent it, and exempting on it would mean any
# request carrying `X-Remote-User: anything` skipped the limit - a spam
# control one header away from useless. That refusal STANDS for headers. The
# SM425 exemption above is different in kind: it verifies the session COOKIE
# cryptographically (SM411's shared verifier - HMAC, registry, account
# checks), which no client can mint without the site secret. The identity it
# yields waives the limiter and, since SM1018, is the delivery's actor; the
# SM402 line holds for what SM402 was about: no header-derived name is ever
# recorded (t/unit/forms/07 asserts it).
#
# An operator setting `rate_limit:` on the one gated form they built is explicit,
# auditable, and needs no trust decision about a header nobody verified.
# SM1115: A RATE-LIMITED VISITOR IS TOLD SO, AND THE OPERATOR CAN SEE IT. This
# refused with `reject`, so the visitor saw "An error occurred - please try
# again." - which they then did, into the same limit - and nothing reached the
# audit trail (the 0.15.8 edge walk; it is how an earlier walk stored 5 of 8
# events). Like a timing refusal (SM888 A7) it happens to real people, so the
# reason is safe to show: the limit is per form and address, and when the
# oldest counted submission leaves the hour is when the next one is accepted.
sub check_rate_limit {
    my ( $form, $ip, $limit ) = @_;
    my ( $stamps, $limit_n ) = _rate_stamps( $form, $ip, $limit );
    return unless defined $stamps;
    return unless @$stamps >= $limit_n;
    my $wait = ( $stamps->[0] // time() ) + 3600 - time();
    my $mins = $wait <= 60 ? 1 : int( ( $wait + 59 ) / 60 );
    _audit_rate_refusal( $form, $ip, $limit_n, $mins );
    refuse( 'rate', 'rate', { retry => $mins } );
}

# The refusal is audited ONCE per form, address and hour - the first one, when
# the limit is hit. A flood past the limit is what the limit exists to absorb,
# and a trail row per refused request would let it fill the trail instead.
sub _audit_rate_refusal {
    my ( $form, $ip, $limit_n, $mins ) = @_;
    my $db   = _rate_db() or return;
    my $mark = _rate_key( $form, $ip ) . ' refused';
    my $hour = int( time() / 3600 );
    my $seen = ( $db->{$mark} // -1 ) == $hour;
    $db->{$mark} = $hour unless $seen;
    untie %$db;
    return if $seen;
    eval {
        require Lazysite::Audit;
        no warnings 'once';
        local $Lazysite::Audit::LAZYSITE_DIR = $LAZYSITE_DIR;
        Lazysite::Audit::audit_log( '', 'submit', $form, $ip, 'fail', 'form',
            "rate limit: $limit_n an hour from this address; next in about ${mins}m" );
        1;
    };
    return;
}

sub _rate_db {
    _ensure_dir_for("$FORMS_DIR/.rate-limit.db");
    my %db;
    tie( %db, 'DB_File', "$FORMS_DIR/.rate-limit.db", O_RDWR | O_CREAT, 0o600, $DB_HASH )
        or return;
    return \%db;
}

# SM952 (ruled R8): the count is PER FORM AND ADDRESS, and only a STORED
# submission spends it. The check above runs early and only reads, so a flood
# is still refused before any work; this records the time once the submission
# is stored, so a post refused by validation costs the visitor nothing. Before
# SM952 the key was the address alone, so five posts to one form refused the
# next form's first post (the 0.15.2 edge walk, R8).
sub record_rate_stamp {
    my ( $form,   $ip,      $limit ) = @_;
    my ( $stamps, $limit_n, $db )    = _rate_stamps( $form, $ip, $limit, 1 );
    return unless defined $stamps;
    my @stamps = ( @$stamps, time() );

    # Bounded by the limit: a decision only ever needs to know whether there are
    # $limit stamps inside the window, so older ones carry no information.
    shift @stamps while @stamps > $limit_n;
    $db->{ _rate_key( $form, $ip ) } = join ',', @stamps;

    # Purge ONCE PER CLOCK HOUR: this walks every key, the one unbounded thing on
    # the submission path. A row of the old schemes (a bare count, or an address
    # key) holds no time inside the window, so it is cleared - counters start
    # from zero, the safe direction.
    my $now        = time();
    my $clock_hour = int( $now / 3600 );
    if ( ( $db->{_purged_hour} // -1 ) != $clock_hour ) {
        for my $k ( keys %$db ) {
            next if $k eq '_purged_hour';
            my @keep = grep { /\A\d+\z/ && $_ > $now - 3600 }
                split /,/, ( $db->{$k} // '' );
            if (@keep) { $db->{$k} = join ',', @keep }
            else       { delete $db->{$k} }
        }
        $db->{_purged_hour} = $clock_hour;
    }
    untie %$db;
    return;
}

# One key for both halves. A space separates the form from the address: a form
# name is reduced to [a-zA-Z0-9_-] on arrival and an address carries no space.
sub _rate_key { return "$_[0] $_[1]" }

# The submission TIMES inside the rolling hour (SM935: a calendar-hour bucket
# let a limit of five permit ten). Returns nothing when the limit is off.
# Absent = 5, the shipped default; 0 or `off` = no limit, for a form whose
# access is already controlled by something better than an address count.
sub _rate_stamps {
    my ( $form, $ip, $limit, $keep_open ) = @_;
    $limit = defined $limit ? $limit : 5;
    return if $limit <= 0;
    _ensure_dir_for("$FORMS_DIR/.rate-limit.db");
    my %db;
    tie( %db, 'DB_File', "$FORMS_DIR/.rate-limit.db",
        O_RDWR | O_CREAT, 0o600, $DB_HASH ) or return;
    my $now    = time();
    my @stamps = grep { /\A\d+\z/ && $_ > $now - 3600 }
        split /,/, ( $db{ _rate_key( $form, $ip ) } // '' );
    if ($keep_open) { return ( \@stamps, $limit, \%db ) }
    untie %db;
    return ( \@stamps, $limit );
}

sub load_form_secret {
    my $secret_path = "$FORMS_DIR/.secret";
    _ensure_dir_for($secret_path);
    if ( -f $secret_path ) {
        open( my $fh, '<', $secret_path ) or die "Cannot read form secret\n";
        chomp( my $s = <$fh> );
        close($fh);
        return $s if $s;
    }
    die "Form secret not found - render a form page first to generate it\n";
}

# --- Response ---

# SM415: a post WITHOUT JavaScript used to land on raw JSON - with HTTP 200
# on failure. The JS path declares Accept: application/json and keeps
# today's reply byte-for-byte; a native post (a browser says text/html) is
# answered the way login answers: a redirect back to the page it came from,
# carrying the outcome for the form renderer to show as a banner. The page
# rides in the _page hidden field the renderer embeds - validated here as a
# same-site absolute path (no scheme, no protocol-relative, no CRLF), and
# ABSENT means JSON: a stale cached page without the field must never be
# redirected to nowhere.
sub _wants_json {
    return 1 if ( $ENV{HTTP_ACCEPT} // '' ) =~ m{application/json};
    return 1 unless length $REDIRECT_PAGE;
    return 0;
}

sub _redirect_back {
    my ( $outcome, $params ) = @_;
    $outcome =~ s/([^A-Za-z0-9\-. _])/sprintf '%%%02X', ord $1/ge;
    $outcome =~ tr/ /+/;
    my $to = $REDIRECT_PAGE . '?form=' . $REDIRECT_FORM . '&outcome=' . $outcome;

    # SM1124 F-3: only the declared parameters, each of its declared shape. A
    # value that does not fit is dropped here and would be refused by the page
    # again, so neither end prints a stranger's words.
    for my $k ( sort keys %{ $params || {} } ) {
        my $shape = $REFUSAL_PARAM_SHAPE{$k} or next;
        my $v     = $params->{$k};
        next unless defined $v && $v =~ $shape;
        $v =~ s/([^A-Za-z0-9\-._])/sprintf '%%%02X', ord $1/ge;
        $to .= "&$k=$v";
    }
    print "Status: 303 See Other\r\n";
    print "Location: $to\r\n\r\n";
}

sub respond_ok {
    my ( $msg, $outcome ) = @_;
    $outcome = 'ok' unless defined $outcome && exists $OUTCOME_SAID{$outcome};
    binmode( STDOUT, ':utf8' );
    return _redirect_back($outcome) unless _wants_json();
    print "Status: 200 OK\r\n";
    print "Content-Type: application/json; charset=utf-8\r\n\r\n";
    print encode_json( { ok => 1, message => $msg } );
}

sub respond_error {
    my ( $msg, $code, $params ) = @_;
    binmode( STDOUT, ':utf8' );

    # SM1124 F-3: the redirect carries the CODE, never the sentence.
    return _redirect_back( ( $code && exists $REFUSAL_SAID{$code} ? $code : 'error' ), $params )
        unless _wants_json();
    print "Status: 200 OK\r\n";
    print "Content-Type: application/json; charset=utf-8\r\n\r\n";
    print encode_json( { ok => 0, error => $msg } );
}

# SM888 A7 (second half): A REFUSAL CARRIES ITS OWN REASON CODE.
#
# `_block_reason` used to recover the code by matching the refusal's PROSE -
# /Submission too fast/, /Submission expired/ and three more. The first half of
# A7 reworded two of those messages so a real visitor could read them, and left
# the matcher looking for words that no longer exist anywhere in the tree. Both
# refusals then fell through to '' , which the caller reads as "not an anti-spam
# control" and records NOTHING - so the report's "controls stopped N" silently
# dropped two of its five reasons, and no test noticed because none existed.
#
# The fix is not a better regex. The code is now SET where the refusal is
# raised, by the line that knows which control fired, and read once at the
# catch. Rewording a message cannot break it, because nothing reads the words.
#
# $BLOCK_REASON is declared at the top of the file, beside $REDIRECT_PAGE and
# for the same file-order reason stated there.

sub reject {
    $BLOCK_REASON = defined $_[1] ? $_[1] : '';
    die "$_[0]\n";
}

# Like reject(), but the message IS shown to the submitter (upload limits etc.).
sub reject_user {
    $BLOCK_REASON   = defined $_[1]       ? $_[1]      : '';
    $REFUSAL_CODE   = defined $_[2]       ? $_[2]      : '';
    %REFUSAL_PARAMS = ref $_[3] eq 'HASH' ? %{ $_[3] } : ();
    die "USER:$_[0]\n";
}

# SM1124 F-3: the engine's sentence for a refusal code, slots filled.
sub refusal_text {
    my ( $code, $p ) = @_;
    my %p = %{ $p || {} };
    $p{unit} = $p{retry} == 1 ? 'minute' : 'minutes' if defined $p{retry};
    ( my $t = $REFUSAL_SAID{$code} ) =~ s/\{(\w+)\}/defined $p{$1} ? $p{$1} : ''/ge;
    return $t;
}

# A refusal the submitter is shown: the code selects the sentence. $said is the
# JSON path's message where it must say more than the table (a file's name, which
# a URL must never carry); it defaults to the table's sentence.
sub refuse {
    my ( $code, $reason, $params, $said ) = @_;
    reject_user( defined $said ? $said : refusal_text( $code, $params ), $reason, $code, $params );
}

# --- Utilities ---

sub sanitise_header {
    my ( $val, $max ) = @_;
    $max //= 1000;
    $val =~ s/[\r\n]/ /g;
    $val = substr( $val, 0, $max ) if length($val) > $max;
    return $val;
}

# N141B: a submitted field's VALUE - refused when too long, never truncated.
#
# sanitise_header is for header-shaped values, where silently cutting an
# over-long string is the safe thing to do and nobody is storing the result.
# Calling it on every submitted field applied that reasoning to the data, and
# the data is the one place truncation is unsafe: the row is kept, reported ok,
# and nothing downstream can tell the value is not what was typed.
#
# N141C: AND THE NEWLINES ARE KEPT. sanitise_header also folded CR and LF to
# spaces, so a message typed as three paragraphs was stored as one line and the
# visitor was never told. That is the same mistake as the truncation above,
# applied to structure instead of length: a header-shaped rule imposed on the
# data, silently, where the result IS kept.
#
# WHY IT IS SAFE TO STOP. Three consumers, checked rather than assumed:
#
#   * the submission STORE is JSONL, and JSON escapes a newline - a multi-line
#     value has always been representable there, it simply never arrived;
#   * the mail SUBJECT keeps its own fold, in form-smtp.pl, one line before it
#     is used (`$subject =~ s/[\r\n]/ /g`). That is where a header truly cannot
#     hold a newline, and the guard belongs there rather than three layers away
#     on every field that will never become a header;
#   * the mail BODY and the Submissions page want the breaks - showing them is
#     the point.
#
# So the header rule now lives with the header, and the data keeps its shape.
sub field_value {
    my ( $name, $val ) = @_;
    $val = '' unless defined $val;
    if ( length($val) > $MAX_FIELD_BYTES ) {
        my $kb = int( $MAX_FIELD_BYTES / 1024 );
        refuse( 'field-long', undef, { field => $name, n => $kb } );
    }

    # A lone CR (an old Mac line ending, and what a CRLF leaves if the LF is
    # taken separately) is normalised to LF so the store holds one spelling of
    # "line break" rather than three.
    $val =~ s/\r\n?/\n/g;
    return $val;
}

sub _ensure_dir_for {
    my ($path) = @_;
    my $dir = dirname($path);
    make_path($dir) unless -d $dir;
}

sub log_event {
    my ( $level, $context, $message, %extra ) = @_;
    my $min_level = $ENV{LAZYSITE_LOG_LEVEL} // 'INFO';
    my %rank      = ( DEBUG => 0, INFO => 1, WARN => 2, ERROR => 3 );
    return if ( $rank{$level} // 1 ) < ( $rank{$min_level} // 1 );
    my $ts     = strftime( '%Y-%m-%d %H:%M:%S', localtime );
    my $format = $ENV{LAZYSITE_LOG_FORMAT} // 'text';
    if ( $format eq 'json' ) {
        my $pairs = join ',',
            map { '"' . _json_str($_) . '":"' . _json_str( $extra{$_} ) . '"' }
            keys %extra;
        my $json = '{"ts":"' . $ts . '"'
            . ',"level":"' . _json_str($level) . '"'
            . ',"component":"' . _json_str($LOG_COMPONENT) . '"'
            . ',"context":"' . _json_str($context) . '"'
            . ',"message":"' . _json_str($message) . '"'
            . ( $pairs ? ",$pairs" : '' )
            . '}';
        print STDERR "$json\n";
        _forward_diag( $level, $json );
    }
    else {
        my $extras = join ' ',
            map { "$_=" . $extra{$_} } keys %extra;
        my $line = "[$ts] [$level] [$LOG_COMPONENT] [$context] $message";
        $line .= " $extras" if $extras;
        print STDERR "$line\n";
        _forward_diag( $level, $line );
    }
}

# SM540: a best-effort copy of the line to syslog through Lazysite::Util's
# forward_line, so this extension's diagnostics are covered by the
# forward_diagnostics DEFAULT of WARN and above (SM932) as well as by an
# explicit setting - it needed `forward_diagnostics: true` before that, and
# the docs promised syslog either way. The rest of this extension's
# diagnostics as the docs promise. The module tree is located at runtime (the
# SM473 lesson: `prove -l` puts lib/ on @INC and a real install does not) and
# the require is eval-guarded, the SM425 posture: a missing lib costs the
# sysop a syslog copy, never a submission - STDERR has the line either way.
sub _forward_diag {
    my ( $level, $line ) = @_;
    my %prio = ( DEBUG => 'debug', INFO => 'info', WARN => 'warning', ERROR => 'err' );
    eval {
        unless ( $INC{'Lazysite/Util.pm'} ) {
            _locate_lib();
            require Lazysite::Util;
        }
        Lazysite::Util::forward_line( 'diag', $prio{$level} // 'info', $line );
        1;
    };
    return;
}

# Put the engine's module tree on @INC, if it is findable from here - relative
# to the real file, so the cgi-bin symlink finds the lib beside extensions/. The
# SM473 lesson is why it is needed at all: `prove -l` puts lib/ on @INC and a
# real install does not. It runs once at start-up (SM842: delivery needs the
# tree); the notify and forward helpers still call it, harmlessly, for the
# case where that first attempt found nothing.
sub _locate_lib {
    require Cwd;
    require File::Basename;
    # SM1078: then the docroot's ../lib, where install.pl puts it whatever
    # --cgibin was (one rule in every script a cgi-bin runs, t/lint/263).
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    my $doc = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '';
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    return;
}

# The answers a visitor actually gave. Underscore-prefixed keys are the
# handler's own bookkeeping (_form, _files, _page, _quarantined) and never
# belong in a delivered record - which is why _auth_user was harmless when it
# existed, and why every delivery target skips them the same way.
sub _visible_fields {
    my ($form) = @_;
    my %visible;
    for my $k ( sort keys %$form ) {
        next if $k =~ /^_/;
        $visible{$k} = $form->{$k};
    }
    return %visible;
}

sub _json_str {
    my ($s) = @_;
    $s //= '';
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/\n/\\n/g;
    $s =~ s/\r/\\r/g;
    $s =~ s/\t/\\t/g;
    return $s;
}
