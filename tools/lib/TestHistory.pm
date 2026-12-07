package TestHistory;

# SM1548: a prove formatter that records each test file's result, test count and wall time
# in the test history (tools/lib/TestHistory/Store.pm). The runners give it to prove:
#
#   prove -I<tools>/lib --formatter TestHistory -lr -j2 t/
#
# It is TAP::Formatter::File - prove's own output for a log, unchanged - and adds one thing:
# when a file's TAP ends, one row goes to the store. The data is the parser's own (its plan,
# its tests, its exit, its clock), so nothing extra runs and no TAP is read twice.
#
# It writes only where a runner said: LAZYSITE_TEST_HISTORY names the store (empty or "off":
# nowhere). LAZYSITE_TEST_RUN_KIND (nightly, branch, gate, local), LAZYSITE_TEST_RUN_HOST and
# LAZYSITE_TEST_RUN_COMMIT say which run it was. A store that cannot be written is one warning,
# never a failed run.
use strict;
use warnings;
use parent 'TAP::Formatter::File';
use TAP::Formatter::File::Session ();
use TestHistory::Store            ();

our $VERSION = '1';

sub _initialize {
    my ( $self, $args ) = @_;
    $self->SUPER::_initialize($args);
    $self->{th_ctx} = TestHistory::Store::run_context();
    if ( $self->{th_ctx} ) {
        eval { TestHistory::Store::prune( $self->{th_ctx}{dir} ); 1 } or $self->_th_warn($@);
    }
    return $self;
}

sub open_test {
    my ( $self, $test, $parser ) = @_;
    my $session = $self->SUPER::open_test( $test, $parser );
    bless $session, 'TestHistory::Session';
    return $session;
}

sub _th_warn {
    my ( $self, $why ) = @_;
    return if $self->{th_warned}++;
    $why = 'unknown' unless defined $why && length $why;
    chomp $why;
    warn "test-history: the run is not being recorded: $why\n";
    return;
}

sub _th_record {
    my ( $self, $name, $parser, $timeout ) = @_;
    my $ctx  = $self->{th_ctx} or return;
    my $skip = $parser->skip_all;
    my $result =
        $timeout        ? 'timeout'
        : defined $skip ? 'skip'
        : ( $parser->has_problems || !defined $parser->plan || !$parser->is_good_plan ) ? 'fail'
        :   'pass';
    my $tests = defined $skip ? 0 : $parser->tests_run;
    $tests = '-' if $result eq 'timeout';
    my ( $t0, $t1 ) = ( $parser->start_time, $parser->end_time );
    my $secs = ( defined $t0 && defined $t1 ) ? sprintf( '%.3f', $t1 - $t0 ) : '-';
    eval {
        TestHistory::Store::append( $ctx->{dir},
            [ TestHistory::Store::iso( TestHistory::Store::now() ), @{$ctx}{qw(kind host commit)}, $name, $result, $tests, $secs ] );
        1;
    } or $self->_th_warn($@);
    return;
}

package TestHistory::Session;

use parent -norequire, 'TAP::Formatter::File::Session';

# tools/test-file-limit.sh reports a file it killed as a failed test that says so.
sub result {
    my ( $self, $result ) = @_;
    if ( $result->is_test && !$result->is_ok && ( $result->description // '' ) =~ /timed out after \d+ s \(LAZYSITE_TEST_FILE_LIMIT\)/ ) {
        $self->{th_timeout} = 1;
    }
    return $self->SUPER::result($result);
}

sub close_test {
    my $self = shift;
    $self->formatter->_th_record( $self->name, $self->parser, $self->{th_timeout} );
    return $self->SUPER::close_test(@_);
}

1;
