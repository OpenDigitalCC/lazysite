#!/usr/bin/perl
# SM1527 R4: the manager's spam-keyword actions - `spam-keywords-read`,
# `spam-keywords-site-save` (the site list) and `form-spam-save` (a form's own
# words and its opt-out) - driven through the live control API as a signed-in
# account, so the capability gate is the real one.
#
# They are gated manage_forms, the capability that saves a form's settings today
# (form-notify-save, form-uploads-save); no new grant is added.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper     qw(repo_root);
use ManagerSession qw(new_site);

TestHelper::cannot_run( 'a file the repository ships is missing: ' . repo_root() . '/lazysite-manager-api.pl' ) unless -f repo_root() . '/lazysite-manager-api.pl';

my @ALL = qw(ui manage_forms read_submissions manage_content manage_config);
my $s   = new_site( root => repo_root() );
$s->add_user('clerk');
sub hold { $s->grant( 'clerk', 'formfolk', [ 'ui', @_ ], \@ALL ) }

my $lz   = $s->docroot . '/lazysite';
my $LIST = "$lz/forms/spam-keywords.json";
my $CONF = "$lz/forms/contact.conf";
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
use File::Path qw(make_path);
make_path("$lz/forms");
spit( $CONF, "targets:\n  - handler: local-storage\nnotify: full\nrate_limit: 9\n" );

my $refused = sub { ManagerSession->refused_for_capability( $_[0] ) };

subtest 'without manage_forms all three are refused, naming it' => sub {
    hold('manage_content');
    for my $c (
        [ 'spam-keywords-read' ],
        [ 'spam-keywords-site-save', body => { words => ['x'] } ],
        [ 'form-spam-save',          body => { form  => 'contact', site_spam_keywords => 'off' } ],
        )
    {
        my ( $act, @o ) = @$c;
        my $r = $s->call( 'clerk', $act, @o );
        ok( $refused->($r), "$act is refused" ) or diag( 'got: ' . ( $r->{error} // '(no error)' ) );
        like( $r->{error} // '', qr/manage_forms/, '  naming the capability' );
    }
    ok( !-e $LIST, 'and nothing was written' );
    is( slurp($CONF), "targets:\n  - handler: local-storage\nnotify: full\nrate_limit: 9\n", 'the form conf is untouched' );
};

hold('manage_forms');

subtest 'read: a missing list is empty and says nothing is wrong' => sub {
    my $r = $s->call('clerk', 'spam-keywords-read');
    ok( $r->{ok}, 'reads' ) or diag explain $r;
    is_deeply( $r->{site}{words}, [], 'an empty list' );
    ok( !exists $r->{site}{problem}, 'with no problem named' );
    ok( !exists $r->{form}, 'and no form unless one was asked for' );
};

subtest 'site save: whole-list replace, trimmed, de-duplicated, private' => sub {
    my $r = $s->call( 'clerk', 'spam-keywords-site-save',
        body => { words => [ ' Casino ', 'loans', 'casino', '', 'Free Gift' ] } );
    ok( $r->{ok}, 'saved' ) or diag explain $r;
    is_deeply( $r->{words}, [ 'Casino', 'loans', 'Free Gift' ], 'trimmed, empty dropped, a repeat in another case dropped' );
    is_deeply( decode_json( slurp($LIST) ), [ 'Casino', 'loans', 'Free Gift' ], 'the file is the JSON array' );
    is( ( stat $LIST )[2] & 0007, 0, 'and no other user can read it (the store writers hold 0660)' );
    $r = $s->call('clerk', 'spam-keywords-read');
    is_deeply( $r->{site}{words}, [ 'Casino', 'loans', 'Free Gift' ], 'read returns what was saved' );
    $r = $s->call( 'clerk', 'spam-keywords-site-save', body => { words => [] } );
    ok( $r->{ok}, '[] empties the list' );
    is_deeply( decode_json( slurp($LIST) ), [], 'the file is []' );
    $s->call( 'clerk', 'spam-keywords-site-save', body => { words => ['keep'] } );
};

subtest 'site save: refusals leave the list as it was' => sub {
    my $before = slurp($LIST);
    for my $case (
        [ 'no words key',  {} ],
        [ 'not a list',    { words => { a => 1 } } ],
        [ 'a nested item', { words => [ 'ok', ['x'] ] } ],
        [ 'a line break',  { words => ["a\nb"] } ],
        [ 'too long',      { words => [ 'x' x 201 ] } ],
        [ 'too many',      { words => [ map { "w$_" } 1 .. 501 ] } ],
        )
    {
        my ( $label, $body ) = @$case;
        my $r = $s->call( 'clerk', 'spam-keywords-site-save', body => $body );
        ok( !$r->{ok}, "$label: refused" ) or diag explain $r;
        ok( !$refused->($r), '  by the action, past the capability gate' );
    }
    is( slurp($LIST), $before, 'the list is unchanged after every refusal' );
};

subtest 'read: a malformed list is reported, and read as empty' => sub {
    my $keep = slurp($LIST);
    spit( $LIST, '{not json' );
    my $r = $s->call('clerk', 'spam-keywords-read');
    ok( $r->{ok}, 'the read still answers' );
    is_deeply( $r->{site}{words}, [], 'as an empty list' );
    like( $r->{site}{problem}, qr/not valid JSON.*treats it as empty/s, 'and says why, and what the handler does' );
    spit( $LIST, $keep );
};

subtest 'form save: the opt-out and the own words, beside every other line' => sub {
    my $r = $s->call( 'clerk', 'form-spam-save',
        body => { form => 'contact', site_spam_keywords => 'off', spam_keywords => [ 'pills', 'free money' ] } );
    ok( $r->{ok}, 'saved' ) or diag explain $r;
    is( $r->{site_spam_keywords}, 'off', 'the answer says the form opts out' );
    is_deeply( $r->{spam_keywords}, [ 'pills', 'free money' ], 'and its own words' );
    my $conf = slurp($CONF);
    like( $conf, qr/^site_spam_keywords: off$/m, 'the conf carries the opt-out' );
    like( $conf, qr/^spam_keywords: pills, free money$/m, 'and the words' );
    like( $conf, qr/^notify: full$/m,    'a line it does not own is kept' );
    like( $conf, qr/^rate_limit: 9$/m,   'and another' );
    like( $conf, qr/handler: local-storage/, 'and the bindings' );

    $r = $s->call('clerk', 'spam-keywords-read', query => 'action=spam-keywords-read&form=contact');
    is( $r->{form}{site_spam_keywords}, 'off', 'read with a form shows its opt-out' );
    is_deeply( $r->{form}{spam_keywords}, [ 'pills', 'free money' ], 'and its words' );

    # One key alone leaves the other as it is.
    $r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', site_spam_keywords => 'on' } );
    ok( $r->{ok}, 'on alone' );
    $conf = slurp($CONF);
    unlike( $conf, qr/site_spam_keywords/, 'on is the default, so the line is removed' );
    like( $conf, qr/^spam_keywords: pills, free money$/m, 'and the own words stay' );
    $r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', spam_keywords => [] } );
    ok( $r->{ok}, 'an empty own list' );
    unlike( slurp($CONF), qr/spam_keywords/, 'removes the line' );
    like( slurp($CONF), qr/^notify: full$/m, 'and still keeps the others' );
};

subtest 'form save: refusals write nothing' => sub {
    my $before = slurp($CONF);
    for my $case (
        [ 'an unknown form',    { form => 'nosuchform', site_spam_keywords => 'off' } ],
        [ 'a reserved name',    { form => 'handlers',   site_spam_keywords => 'off' } ],
        [ 'neither key',        { form => 'contact' } ],
        [ 'a bad opt-out',      { form => 'contact', site_spam_keywords => 'maybe' } ],
        [ 'a comma in a word',  { form => 'contact', spam_keywords => ['a, b'] } ],
        [ 'a nested word',      { form => 'contact', spam_keywords => [ ['x'] ] } ],
        )
    {
        my ( $label, $body ) = @$case;
        my $r = $s->call( 'clerk', 'form-spam-save', body => $body );
        ok( !$r->{ok}, "$label: refused" ) or diag explain $r;
    }
    is( slurp($CONF), $before, 'the conf is unchanged' );
    ok( !-e "$lz/forms/nosuchform.conf", 'and no conf was made for a form that does not exist' );
};

done_testing();
