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
    # THE ONLY WAY the address guard is switched off, and the per-host interval: the
    # stand-in servers are on 127.0.0.1 and one mail host is asked many times a minute.
    $Lazysite::EmailCheck::ALLOW_PRIVATE     = 1;
    $Lazysite::EmailCheck::HOST_MIN_INTERVAL = 0;
}

1;
