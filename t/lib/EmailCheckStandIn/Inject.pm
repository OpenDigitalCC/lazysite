package EmailCheckStandIn::Inject;

# SM1535: the two seams of Lazysite::EmailCheck, set from the environment of a
# CHILD process (the form handler, the check tool) by
# PERL5OPT=-MEmailCheckStandIn::Inject. Nothing in the product reads these
# variables; only this test file does.
#
#   EMAILCHECK_TEST_DNS_PORT   the stand-in DNS server's UDP port on 127.0.0.1
#   EMAILCHECK_TEST_SMTP_PORT  the stand-in SMTP server's TCP port
use strict;
use warnings;

BEGIN {
    require Lazysite::EmailCheck;
    no warnings 'once';
    if ( my $p = $ENV{EMAILCHECK_TEST_DNS_PORT} ) {
        %Lazysite::EmailCheck::RESOLVER_ARGS = ( nameservers => ['127.0.0.1'], port => $p );
    }
    $Lazysite::EmailCheck::SMTP_PORT = $ENV{EMAILCHECK_TEST_SMTP_PORT}
        if $ENV{EMAILCHECK_TEST_SMTP_PORT};
}

1;
