package SoakCheck;

# SM1555: what the soak (tools/soak.pl) decides about a run, apart from running it, so a test can
# feed it fabricated answers. Nothing here starts a process or opens a socket.
#
# A result is one request and what came back:
#   { id, surface, method, url, t0, t1, status, body, want_status, want_marker }
#     status 0         no answer (the connection failed or the request ran out its time)
#     want_status      a number, or an array of the statuses that are right for the URL
#     want_marker      text the right body holds
# A window is a disruption the soak caused: { kind, start, end }, in the results' clock.
use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(check over_memory summary_line log_text in_window);

# in_window( \@windows, $t0, $t1, $grace ): the first window the request overlapped, or undef.
# The window is widened by $grace seconds after its end: a request begun in the last moment of a
# restart is answered a moment after it.
sub in_window {
    my ( $windows, $t0, $t1, $grace ) = @_;
    $grace //= 0;
    for my $w ( @{$windows} ) {
        return $w if $t0 <= $w->{end} + $grace && $t1 >= $w->{start};
    }
    return;
}

# check( \@results, \@windows, grace => S ) -> { requests, wrong, lost, fivexx_outside, failures }
# failures: one hash per failed request, in the order they happened: { class, result, why }.
sub check {
    my ( $results, $windows, %o ) = @_;
    my %n = ( requests => 0, wrong => 0, lost => 0, fivexx_outside => 0 );
    my @failures;
    for my $r ( sort { $a->{t0} <=> $b->{t0} } @{$results} ) {
        $n{requests}++;
        my $st = $r->{status} // 0;
        if ( !$st ) {
            $n{lost}++;
            push @failures, { class => 'lost', result => $r, why => "no answer to $r->{method} $r->{url}" };
            next;
        }
        if ( $st >= 500 ) {
            if ( in_window( $windows, $r->{t0}, $r->{t1}, $o{grace} ) ) { next } # a disruption's own
            $n{fivexx_outside}++;
            push @failures, { class => '5xx', result => $r, why => "$st for $r->{method} $r->{url} outside any disruption window" };
            next;
        }
        my @want = ref $r->{want_status} ? @{ $r->{want_status} } : ( $r->{want_status} );
        my $why;
        if ( !grep { $_ == $st } @want ) {
            $why = "status $st, wanted " . join( ' or ', @want );
        }
        elsif ( defined $r->{want_marker} && length $r->{want_marker}
            && index( $r->{body} // '', $r->{want_marker} ) < 0 )
        {
            $why = "the body lacks its marker '$r->{want_marker}'";
        }
        next unless defined $why;
        $n{wrong}++;
        push @failures, { class => 'wrong', result => $r, why => "$r->{method} $r->{url}: $why" };
    }
    $n{failures} = \@failures;
    return \%n;
}

# over_memory( \%rss_bytes_by_pid, $limit_bytes ) -> the pids above the limit ( () when no limit ).
sub over_memory {
    my ( $rss, $limit ) = @_;
    return () unless defined $limit && $limit > 0;
    return sort { $a <=> $b } grep { $rss->{$_} > $limit } keys %{$rss};
}

# summary_line( \%counts, $seconds ): the one line the soak ends on.
sub summary_line {
    my ( $c, $seconds ) = @_;
    my $bad = $c->{wrong} + $c->{lost} + $c->{leaked} + $c->{fivexx_outside};
    return sprintf 'soak: %s requests=%d wrong=%d lost=%d leaked=%d 5xx_outside=%d seconds=%d',
        ( $bad ? 'FAIL' : 'PASS' ), $c->{requests}, $c->{wrong}, $c->{lost}, $c->{leaked}, $c->{fivexx_outside}, $seconds;
}

# log_text( $pass, $seconds ): the line build-run's prove log would carry for a test file named
# soak/soak, so tools/test-history.pl record-log records the soak as one row (tools/lib/TestHistory/Log.pm).
sub log_text {
    my ( $pass, $seconds ) = @_;
    return $pass
        ? sprintf( "soak/soak .. ok   %d ms\n", $seconds * 1000 )
        : "soak/soak .. Dubious, soak failed\n";
}

1;
