package Lazysite::Mod::ContactRelay::Message;

# The contact relay's message rules. PURE - no I/O, no context, no clock, no
# state - so every rule is tested on its own (t/10-message.t runs with only
# Test::More) and the handlers stay thin.

use strict;
use warnings;

our $VERSION = '1.0.0';

my %MAX = ( name => 100, email => 254, message => 5000 );
my $EMAIL_RE = qr/\A[^\s\@<>()\[\],;:"\\]{1,64}\@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\z/;
my $REF_RE   = qr/\ACR-([0-9]{9,11})-([0-9a-f]{32})-([0-9a-f]{32})\z/;
my @OUTCOMES = qw(sent rate invalid retry unavailable);

# normalise(\%form) -> ( \%message, \@errors, $spam )
# %form is core's parsed body (name -> characters). The honeypot field
# "website" is hidden from people; anything in it marks the post as spam,
# which the caller answers exactly like a success and relays nowhere.
sub normalise {
    my ($form) = @_;
    $form = {} unless ref $form eq 'HASH';
    my $spam = ( defined $form->{website} && length $form->{website} ) ? 1 : 0;
    my ( %m, @errors );
    for my $f (qw(name email message)) {
        my $v = $form->{$f};
        $v = $v->[0] if ref $v eq 'ARRAY';    # a repeated field: the first value counts
        $v = '' unless defined $v && !ref $v;
        if ( $f eq 'message' ) {
            $v =~ s/\r\n?/\n/g;
            $v =~ s/[^\P{Cc}\n\t]//g;         # control characters other than line feed and tab
        }
        elsif ( $v =~ /[\r\n]/ ) {
            push @errors, { field => $f, code => 'line_break' };
            next;
        }
        else { $v =~ s/\p{Cc}//g }
        $v =~ s/\A\s+|\s+\z//g;
        if ( !length $v )              { push @errors, { field => $f, code => 'required' }; next }
        if ( length $v > $MAX{$f} )    { push @errors, { field => $f, code => 'too_long' }; next }
        if ( $f eq 'email' && $v !~ $EMAIL_RE ) { push @errors, { field => $f, code => 'email' }; next }
        $m{$f} = $v;
    }
    return ( \%m, \@errors, $spam );
}

# The body sent to the webhook. Core encodes it as JSON ($ctx->http->post json =>).
sub payload {
    my ( $msg, $ref, $host, $received ) = @_;
    return { site => $host, ref => $ref, received => $received, name => $msg->{name}, email => $msg->{email}, message => $msg->{message} };
}

# A reference: issue time, a random nonce, and a tag core computes
# with this module's "ref" key. ref_message is what the tag signs.
sub ref_message {
    my ( $issued, $nonce_hex ) = @_;
    return "contact-relay-ref|$issued|$nonce_hex";
}

sub format_ref {
    my ( $issued, $nonce_hex, $tag_hex ) = @_;
    return "CR-$issued-$nonce_hex-$tag_hex";
}

# parse_ref($text) -> { issued, nonce_hex, tag_hex } or undef
sub parse_ref {
    my ($ref) = @_;
    return undef unless defined $ref && !ref $ref && $ref =~ $REF_RE;
    return { issued => $1 + 0, nonce_hex => $2, tag_hex => $3 };
}

# The page to return to: a same-site absolute path, never '//host', never a
# scheme, never '..'; anything else gives '/'. The value comes from the request,
# so this is the only check between it and a Location header (MODULE-SPEC S-12).
sub safe_return {
    my ($p) = @_;
    return '/' unless defined $p && !ref $p;
    return '/' unless $p =~ m{\A/(?!/)[A-Za-z0-9._~/-]{0,500}\z};
    return '/' if $p =~ m{(?:\A|/)\.\.(?:/|\z)};
    return $p;
}

sub valid_outcome {
    my ($o) = @_;
    return ( defined $o && grep { $_ eq $o } @OUTCOMES ) ? 1 : 0;
}

# The "done" page's query: outcome from a closed set, the reference if any, the
# page to go back to.
sub done_location {
    my ( $outcome, $ref, $back ) = @_;
    die "unknown outcome\n" unless valid_outcome($outcome);
    my $q = "outcome=$outcome";
    $q .= "&ref=$ref" if defined $ref;
    $q .= '&back=' . _pct( safe_return($back) );
    return "/contact-relay/done?$q";
}

sub _pct {
    my ($s) = @_;
    $s =~ s/([^A-Za-z0-9._~\/-])/sprintf('%%%02X', ord $1)/ge;
    return $s;
}

# A webhook URL the operator may save: https, a host name, no user part.
sub valid_webhook {
    my ($url) = @_;
    return 0 unless defined $url && !ref $url;
    return 0 if $url =~ /[\s"'<>\\]/;
    return $url =~ m{\Ahttps://[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?(?::443)?(?:/[^?#]*)?(?:\?[^#]*)?\z} ? 1 : 0;
}

1;
