package Lazysite::Aiforms::Secrets;

# SM1578: THE SECOND CONTROL AGAINST A CREDENTIAL IN A REPORT. The first is the
# form's instructions, which tell the AI to leave passwords, tokens and keys out.
# This refuses a text that has the SHAPE of one, naming the field and never the
# match, so a person's AI that ignores the instructions does not leave a key in a
# file the operator and staff read.
#
# THE LIST (the plan's, which the owner may extend): a PEM private-key header;
# lazysite's own credential prefixes (`lzs_` for a machine token, `lzo_` for a
# connect code); an `Authorization: Bearer` line; and the widely used provider token
# shapes - AWS access key ids (AKIA...), GitHub tokens (ghp_...), Slack tokens
# (xoxb-, xoxp-) and `sk-` keys. The provider shapes are from general knowledge, not
# from this tree. A false positive is cheap - the AI is told which field to rewrite;
# a false negative is not caught, which is why the instructions stay the main control.
#
# It answers a CLASS name (a short fixed phrase), never a position or a piece of the
# text.
use strict;
use warnings;

# [ class, pattern ]. Ordinary prose that contains "token" or "key" matches none.
my @SHAPES = (
    [ 'a private key',            qr/-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----/ ],
    [ 'a lazysite machine token', qr/(?<![A-Za-z0-9_])lzs_[0-9A-Za-z]{16,}/ ],
    [ 'a lazysite connect code',  qr/(?<![A-Za-z0-9_])lzo_[0-9A-Za-z]{12,}/ ],
    [ 'an Authorization header', qr/\bAuthorization\s*:\s*(?:Bearer|Basic|Token)\s+[A-Za-z0-9._~+\/=-]{8,}/ix ],
    [ 'a bearer token',       qr/\bBearer\s+[A-Za-z0-9._~+\/=-]{20,}/ ],
    [ 'an AWS access key id', qr/(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])/ ],
    [ 'a GitHub token',          qr/(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{20,}/ ],
    [ 'a Slack token',           qr/(?<![A-Za-z0-9])xox[bpars]-[A-Za-z0-9-]{10,}/ ],
    [ 'an API secret key (sk-)', qr/(?<![A-Za-z0-9_])sk-[A-Za-z0-9_-]{20,}/ ],
);

# The class of the first credential-shaped thing in $text, or undef.
sub scan {
    my ($text) = @_;
    return undef unless defined $text && !ref $text && length $text;
    for my $s (@SHAPES) {
        return $s->[0] if $text =~ $s->[1];
    }
    return undef;
}

# The classes the scan knows, for the docs and the test.
sub classes { return map { $_->[0] } @SHAPES }

1;
