package EmailCheckStandIn::NoDns;

# SM1535: a host without Net::DNS, for a CHILD process (PERL5OPT=-MEmailCheckStandIn::NoDns):
# a require of Net/DNS.pm fails as it does where libnet-dns-perl is not installed.
use strict;
use warnings;

BEGIN {
    unshift @INC, sub {
        die "Can't locate Net/DNS.pm in \@INC (you may need to install the Net::DNS module)\n"
            if defined $_[1] && $_[1] eq 'Net/DNS.pm';
        return;
    };
}

1;
