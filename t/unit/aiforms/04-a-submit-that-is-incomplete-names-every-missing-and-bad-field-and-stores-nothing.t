#!/usr/bin/perl
# SM1578 (slice 2): A SUBMIT THAT IS INCOMPLETE NAMES EVERY MISSING AND BAD FIELD,
# AND STORES NOTHING.
#
# The handler in process, against a form of every field type. An empty submit
# names every required field of both parts at once, so the AI is told all it must
# put right in one answer. Each type is held to its rule (a version is N.N.N, a
# choice is one of its choices, an integer is a whole number, a bool is true or
# false, a one-line text has no line break); a field the form does not name is
# refused and not stored; a form nobody offers it is "no such form". Whatever the
# refusal, no record is made and no part of the allowance is used.
#
# Sabotage: make Fields::check_part stop after its first problem and the "every
# field at once" subtest names one field - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_put_form aif_bug_form aif_ctx);
use Lazysite::Aiforms::Actions ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_put_form( $d, aif_bug_form() );
my $ctx = aif_ctx( $d, 'rita', groups => ['reporters'] );

sub nothing_stored {
    my ($why) = @_;
    my @r = glob("$d/lazysite/aiforms/records/*");
    is( scalar @r, 0, "$why: nothing was stored" ) or diag "@r";
    ok( !-e "$d/lazysite/aiforms/rate", "$why: and no allowance was used" );
}

sub fields_named { return [ sort map { "$_->{part}:$_->{field}" } @{ $_[0]{fields} } ] }

subtest 'an empty submit names every required field of both parts at once' => sub {
    my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => {} }, $ctx );
    ok( !$r->{ok}, 'refused' );
    is( $r->{kind}, 'invalid', 'as invalid' );
    is_deeply( fields_named($r), [qw(agent:area agent:category agent:text fields:error_text fields:summary fields:version)],
        'every required field of the person\'s part and the agent\'s part' )
        or diag explain $r;
    like( $r->{error}, qr/version is required.*error_text is required|error_text is required.*version is required/, 'the sentence names them too' );
    like( $r->{audit_detail}, qr/\Ainvalid: /, 'the audit detail is the class and the field names' );
    nothing_stored('empty');
};

subtest 'each type is held to its rule, and every bad field is named together' => sub {
    my %f = (
        version => 'seventeen', error_text => 'ok', summary => "two\nlines", retries => 'x', repeatable => 'maybe',
        severity => 'huge', colour => 'red',
    );
    my %a = ( category => 'astrology', area => 'a' x 41, text => 'fine' );
    my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => \%f, agent => \%a }, $ctx );
    is( $r->{kind}, 'invalid', 'refused' );
    my %p = map { ( "$_->{part}:$_->{field}" => $_->{problem} ) } @{ $r->{fields} };
    is( $p{'fields:version'},    'not-a-version',  'a version is N.N.N' );
    is( $p{'fields:summary'},    'one-line',       'a one-line text has no line break' );
    is( $p{'fields:retries'},    'not-an-integer', 'an integer is a whole number' );
    is( $p{'fields:repeatable'}, 'not-a-bool',     'a bool is true or false' );
    is( $p{'fields:severity'},   'not-a-choice',   'a choice is one of its choices' );
    is( $p{'fields:colour'},     'unknown',        'a field the form does not name is refused' );
    is( $p{'agent:category'},    'not-a-choice',   'the agent part is checked the same way' );
    is( $p{'agent:area'},        'too-long',       'and its own limits' );
    ok( !exists $p{'fields:error_text'}, 'a good field is not named' );
    unlike( $r->{error}, qr/seventeen|astrology/, 'no value is echoed back' );
    unlike( $r->{audit_detail}, qr/colour/, 'and the audit detail names no field the caller invented' );
    like( $r->{audit_detail}, qr/\+unknown/, 'but says there was one' );
    nothing_stored('bad');
};

subtest 'the right types are accepted: a bool, an integer, true and false as words' => sub {
    my $good = { version => '0.17.13', error_text => 'boom', summary => 'one line', retries => '3', repeatable => 'true', severity => 'low' };
    my $agent = { category => 'errors', area => 'theme upload', text => 'it was confusing' };
    my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => $good, agent => $agent }, $ctx );
    ok( $r->{ok}, 'stored' ) or diag explain $r;
    $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => { %$good, repeatable => JSON::PP::false(), retries => 0 }, agent => $agent }, $ctx );
    ok( $r->{ok}, 'a JSON false and a zero are values, not absence' ) or diag explain $r;
};

subtest 'a body of the wrong shape, and a form nobody offers' => sub {
    my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => ['a'] }, $ctx );
    is( $r->{kind}, 'invalid', 'fields as a list is invalid' );
    $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => { version => ['1.2.3'] }, agent => 'x' }, $ctx );
    is( $r->{kind}, 'invalid', 'agent as text is invalid' );
    $r = Lazysite::Aiforms::Actions::submit( { form => 'ghost', fields => {} }, $ctx );
    is( $r->{kind}, 'not-found', 'a form that is not there' );
    my $outsider = aif_ctx( $d, 'zed', groups => ['other'] );
    $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => {} }, $outsider );
    is( $r->{kind}, 'not-found', 'and one the caller\'s groups are not named on' );
};

done_testing();
