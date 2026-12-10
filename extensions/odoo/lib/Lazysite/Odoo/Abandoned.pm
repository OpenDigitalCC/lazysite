package Lazysite::Odoo::Abandoned;

# SM1480 decision 7, ruling 372 (item 1): THE READING OF shop.abandoned'S ANSWER.
#
# lazysite runs shop.abandoned from the site's schedule (a schedule.conf entry running an Odoo
# binding, once a day, `days` 30 and `limit` 200 fixed) as the service login, and the pack cancels
# the quotations nobody has touched and no payment is on. The answer is one entry for each order
# it looked at: `cancelled` 1, or `cancelled` 0 with the reason in `skipped`. This module counts them
# and says so in one log line - `shop.abandoned cancelled N, skipped M` - and never copies the plan's
# lines, which carry the partner's display name.
#
# A quotation that Odoo cancelled needs nothing here: a visitor's record ends when it is next read
# (Basket::Copy: the order is `cancelled`, so the payable answer ends it).
use strict;
use warnings;
use Lazysite::Util qw(log_event);

# counts( $answer ) -> { cancelled => N, skipped => M } from the changes of a call's answer.
sub counts {
    my ($r) = @_;
    my %n = ( cancelled => 0, skipped => 0 );
    return \%n unless ref $r eq 'HASH' && ref $r->{result} eq 'HASH' && ref $r->{result}{changes} eq 'ARRAY';
    for my $c ( @{ $r->{result}{changes} } ) {
        next unless ref $c eq 'HASH' && ref $c->{returned} eq 'HASH';
        my $x = $c->{returned};
        next unless exists $x->{cancelled};
        if   ( $x->{cancelled} ) { $n{cancelled}++ }
        else                     { $n{skipped}++ }
    }
    return \%n;
}

# note( $answer ) - the one log line of a run that answered; none for a refusal (the call record says so).
sub note {
    my ($r) = @_;
    return unless ref $r eq 'HASH' && $r->{ok};
    my $n = counts($r);
    log_event( 'INFO', 'odoo', "shop.abandoned cancelled $n->{cancelled}, skipped $n->{skipped}" );
    return $n;
}

1;
