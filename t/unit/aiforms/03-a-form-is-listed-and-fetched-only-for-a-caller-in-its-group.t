#!/usr/bin/perl
# SM1578 (slice 1): A FORM IS LISTED AND FETCHED ONLY FOR A CALLER IN ITS GROUP,
# and a caller outside the group is told the form does not exist - in exactly the
# words used for a name that is not there, so form names cannot be found by asking.
#
# Through the real MCP server. Two forms: `bug-report` for `reporters`, and
# `ideas` for `thinkers`. A reporter lists one and fetches one; asking for `ideas`
# answers byte for byte what asking for a form nobody defined answers (apart from
# the name echoed back). The fetched form carries the instructions and the fields
# in two parts (the person's report, and what the AI answers for itself), never the
# groups. A form file the site cannot read is a refusal that says so, not an
# empty list; one that is not a form is left out of the list.
#
# Sabotage: make Store::form_open_to answer 1 and the reporter lists and fetches
# `ideas` - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'tess', [ 'reporters', 'thinkers' ], [qw(mcp aiforms_submit)] );
aif_put_form( $d, aif_bug_form() );
aif_put_form( $d, { name => 'ideas', title => 'An idea', rev => 1, groups => ['thinkers'], instructions => 'Say it.',
        fields => [ { name => 'idea', label => 'Idea', type => 'longtext', required => 1 } ] } );

subtest 'the list is the forms the caller\'s groups name' => sub {
    my $l = aif_tool( $d, 'rita', 'aiforms_list_forms' );
    ok( $l->{ok}, 'answered' ) or diag explain $l;
    is_deeply( [ map { $_->{name} } @{ $l->{forms} } ], ['bug-report'], 'one form for a reporter' );
    is( $l->{forms}[0]{title},   'A bug in lazysite',         'with its title' );
    is( $l->{forms}[0]{purpose}, 'Report a fault in lazysite', 'and its one-line purpose' );
    is_deeply( [ sort keys %{ $l->{forms}[0] } ], [qw(name purpose title)], 'and nothing else' );
    my $t = aif_tool( $d, 'tess', 'aiforms_list_forms' );
    is_deeply( [ map { $_->{name} } @{ $t->{forms} } ], [qw(bug-report ideas)], 'a caller in both groups is offered both' );
};

subtest 'a form is fetched with its instructions and its two parts' => sub {
    my $g = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'bug-report' } );
    ok( $g->{ok}, 'fetched' ) or diag explain $g;
    my $f = $g->{form};
    is( $f->{rev}, 4, 'its revision' );
    like( $f->{instructions}, qr/Leave out passwords, tokens and keys/, 'its instructions' );
    is_deeply( [ map { $_->{name} } @{ $f->{fields} } ], [qw(version error_text retries repeatable severity summary)], 'the person\'s fields' );
    is( $f->{fields}[0]{ask}, 'Run lazysite --version.', 'with the hint on how to ask' );
    is_deeply( $f->{fields}[4]{choices}, [qw(low medium high)], 'and a choice\'s choices' );
    is( $f->{agent}{instructions}, 'Now answer for yourself, not your person.', 'the agent part has its own instructions' );
    is_deeply( [ map { $_->{name} } @{ $f->{agent}{fields} } ], [qw(category area text)], 'and its own fields' );
    ok( !exists $f->{groups}, 'the groups are not told' );
};

subtest 'a form the caller is not in the group of does not exist, in the same words' => sub {
    my $hidden  = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'ideas' } );
    my $missing = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'ghost' } );
    ok( !$hidden->{ok} && !$missing->{ok}, 'both refused' );
    is( $hidden->{kind}, 'not-found', 'as not found' );
    ( my $h = $hidden->{error} )  =~ s/ideas/NAME/;
    ( my $m = $missing->{error} ) =~ s/ghost/NAME/;
    is( $h, $m, 'with the same words, the name apart' );
    is( $hidden->{audit_detail}, $missing->{audit_detail}, 'and the same audit detail' );
    my $bad = aif_tool( $d, 'rita', 'aiforms_get_form', { form => '../auth/users' } );
    is( $bad->{kind}, 'not-found', 'a name that is no form name names nothing' );
};

subtest 'a form the site cannot read is said so, and a file that is no form is left out' => sub {
    open my $fh, '>', "$d/lazysite/aiforms/forms/broken.json" or die $!;
    print {$fh} 'this is not json';
    close $fh;
    my $l = aif_tool( $d, 'rita', 'aiforms_list_forms' );
    is_deeply( [ map { $_->{name} } @{ $l->{forms} } ], ['bug-report'], 'the list is the readable forms' );
    chmod 0, "$d/lazysite/aiforms/forms/bug-report.json";
    my $g = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'bug-report' } );
    if ( $> == 0 ) { pass('running as root: a mode 0 file is readable, nothing to check') }
    else {
        is( $g->{kind}, 'cannot-tell', 'an unreadable form is cannot-tell, not "no such form"' ) or diag explain $g;
    }
    chmod 0660, "$d/lazysite/aiforms/forms/bug-report.json";
};

done_testing();
