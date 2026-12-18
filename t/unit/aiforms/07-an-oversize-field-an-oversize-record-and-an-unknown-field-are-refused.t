#!/usr/bin/perl
# SM1578 (slice 2): AN OVERSIZE FIELD, AN OVERSIZE RECORD AND AN UNKNOWN FIELD ARE
# REFUSED, and the limits are the site's settings.
#
# The defaults are the plan's (a field at most 8,000 characters, a record 32,000;
# a one-line text 200; a field's own `max` may be lower, never higher), read from
# lazysite/aiforms.conf when the site sets them. A field over its limit and a
# record over its total are refused naming the field or the record, storing
# nothing; a field the form does not name is refused, not stored. A setting that
# is not a whole number in its range is a fault the handler says (cannot-tell),
# never a guess.
#
# Sabotage: take the record total out of Actions::submit and the oversize record
# is stored - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_put_form aif_bug_form aif_ctx aif_slurp);
use Lazysite::Aiforms::Actions ();
use Lazysite::Aiforms::Config  ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
my $form = aif_bug_form();
push @{ $form->{fields} }, { name => 'notes', label => 'Notes', type => 'longtext' }, { name => 'more', label => 'More', type => 'longtext', max => 50 };
aif_put_form( $d, $form );
my $ctx = aif_ctx( $d, 'rita', groups => ['reporters'] );
sub conf { open my $fh, '>', "$d/lazysite/aiforms.conf" or die $!; print {$fh} $_[0]; close $fh }
sub records { return scalar( () = glob("$d/lazysite/aiforms/records/*.json") ) }

sub good {
    return ( form => 'bug-report', fields => { version => '0.17.13', error_text => 'x', summary => 's', @_ }, agent => { category => 'errors', area => 'a', text => 't' } );
}
sub problem_of { my ( $r, $f ) = @_; my ($p) = grep { $_->{field} eq $f } @{ $r->{fields} || [] }; return $p ? $p->{problem} : '' }

subtest 'the defaults are the plan\'s' => sub {
    my ($cfg) = Lazysite::Aiforms::Config::load("$d/lazysite");
    is( $cfg->{aiforms_field_max},        8000,  'a field: 8,000' );
    is( $cfg->{aiforms_record_max},       32000, 'a record: 32,000' );
    is( $cfg->{aiforms_message_max},      4000,  'a thread message: 4,000' );
    is( $cfg->{aiforms_thread_max},       100,   'a thread: 100 messages' );
    is( $cfg->{aiforms_submits_per_hour}, 10,    'submits an hour: 10' );
    is( $cfg->{aiforms_submits_per_day},  30,    'submits a day: 30' );
    is( $cfg->{aiforms_answers_per_hour}, 20,    'answers an hour: 20' );
    is( $cfg->{aiforms_open_records},     50,    'open records: 50' );
};

subtest 'a field over its limit is refused naming it' => sub {
    my $r = Lazysite::Aiforms::Actions::submit( { good( error_text => 'e' x 4001 ) }, $ctx );
    is( problem_of( $r, 'error_text' ), 'too-long', 'a field over its own max of 4000' );
    $r = Lazysite::Aiforms::Actions::submit( { good( summary => 's' x 201 ) }, $ctx );
    is( problem_of( $r, 'summary' ), 'too-long', 'a one-line text over 200' );
    $r = Lazysite::Aiforms::Actions::submit( { good( notes => 'n' x 8001 ) }, $ctx );
    is( problem_of( $r, 'notes' ), 'too-long', 'a free-text field with no max over the site\'s 8,000' );
    $r = Lazysite::Aiforms::Actions::submit( { good( more => 'm' x 51 ) }, $ctx );
    is( problem_of( $r, 'more' ), 'too-long', 'a field\'s own lower max' );
    $r = Lazysite::Aiforms::Actions::submit( { good( notes => 'n' x 8000 ) }, $ctx );
    ok( $r->{ok}, 'a field at the limit is stored' ) or diag explain $r;
};

subtest 'the site may lower the limits, and a field\'s max cannot raise them' => sub {
    conf("aiforms_field_max: 100\n");
    my $r = Lazysite::Aiforms::Actions::submit( { good( error_text => 'e' x 101 ) }, $ctx );
    is( problem_of( $r, 'error_text' ), 'too-long', 'the form\'s max of 4000 is held to the site\'s 100' );
    like( $r->{error}, qr/at most 100 characters/, 'saying the limit' );
    $r = Lazysite::Aiforms::Actions::submit( { good( error_text => 'e' x 100 ) }, $ctx );
    ok( $r->{ok}, 'and 100 is stored' ) or diag explain $r;
    conf('');
};

subtest 'a record over its total is refused and nothing is stored' => sub {
    my $before = records();
    conf("aiforms_record_max: 1000\n");
    my $r = Lazysite::Aiforms::Actions::submit( { good( error_text => 'e' x 600, notes => 'n' x 600 ) }, $ctx );
    ok( !$r->{ok}, 'refused' );
    is( $r->{kind}, 'too-large', 'as too large' );
    like( $r->{error}, qr/1000 characters/, 'naming the limit' );
    is( records(), $before, 'nothing stored' );
    $r = Lazysite::Aiforms::Actions::submit( { good( error_text => 'e' x 300, notes => 'n' x 300 ) }, $ctx );
    ok( $r->{ok}, 'a record under its total is stored' ) or diag explain $r;
    conf('');
};

subtest 'an unknown field is refused, not stored' => sub {
    my $before = records();
    my $r = Lazysite::Aiforms::Actions::submit( { good( surprise => 'hello' ) }, $ctx );
    ok( !$r->{ok}, 'refused' );
    is( problem_of( $r, 'surprise' ), 'unknown', 'as unknown' );
    is( records(), $before, 'and no record was made' );
};

subtest 'a setting that is not a whole number in range is a fault, not a guess' => sub {
    for my $bad ( 'aiforms_field_max: lots', 'aiforms_field_max: 5', 'aiforms_submits_per_hour: 0', 'aiforms_record_max: 999999999' ) {
        conf("$bad\n");
        my $r = Lazysite::Aiforms::Actions::submit( { good() }, $ctx );
        is( $r->{kind}, 'cannot-tell', "$bad: refused as faulty" ) or diag explain $r;
        like( $r->{error}, qr/settings are faulty: aiforms_/, "$bad: naming the key" );
    }
    conf('');
    is( Lazysite::Aiforms::Config::validate_field_max('abc') ne '', 1, 'the save-time validator says why' );
    is( Lazysite::Aiforms::Config::validate_field_max('500'), '', 'and accepts a good value' );
};

done_testing();
