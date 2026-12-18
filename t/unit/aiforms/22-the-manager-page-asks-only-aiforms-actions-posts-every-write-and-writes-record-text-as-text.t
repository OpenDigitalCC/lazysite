#!/usr/bin/perl
# SM1578 (slice 4): THE MANAGER PAGE ASKS ONLY AIFORMS ACTIONS, POSTS EVERY WRITE AND
# WRITES RECORD TEXT AS TEXT.
#
# The page is read as source: every control-API action it names is one the extension
# declares (so it cannot reach a core action by mistake), every one that changes
# something is sent as a POST and every one that only reads as a GET, and a record's
# text, a form's text and a person's account reach the page only through textContent -
# there is no innerHTML, outerHTML, insertAdjacentHTML or document.write anywhere in it.
# The page is the one the descriptor's panel names, gated aiforms_manage.
#
# Sabotage: add `el.innerHTML = r.account` anywhere in the page and the markup test
# fails; send aiforms-reply as a GET and the method test fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $t = <$fh>; close $fh; return $t }

my $page = slurp("$root/extensions/aiforms/manager/forms.md");
my $r    = run_child( [ $^X, "$root/extensions/aiforms.pl", '--describe' ], stderr => 'merge' );
my $desc = decode_json( $r->{out} );
my %row  = map { $_->{name} => $_ } @{ $desc->{owns}{hooks}{api_actions} };

subtest 'every action it names is the extension\'s own, read by GET and written by POST' => sub {
    my %named;
    $named{$1}++ while $page =~ /action:\s*'(aiforms-[a-z-]+)'/g;
    $named{$1}++ while $page =~ /(?:post|get)\(\s*'(aiforms-[a-z-]+)'/g;
    $named{$1}++ while $page =~ /\?action=(aiforms-[a-z-]+)/g;
    cmp_ok( scalar keys %named, '>=', 8, 'the page names its actions' );
    my @all = ( $page =~ /action:\s*'([^']+)'/g, $page =~ /post\(\s*'([^']+)'/g, $page =~ /\?action=([a-z-]+)/g );
    is( scalar( grep { !/\Aaiforms-/ } @all ), 0, 'and names no action that is not aiforms-' );
    ok( $row{$_}, "$_ is declared by the extension" ) for sort keys %named;
    my %posted;
    $posted{$1}++ while $page =~ /post\(\s*'(aiforms-[a-z-]+)'/g;
    for my $a ( sort keys %named ) {
        my $mut = $row{$a} && $row{$a}{mutates} ? 1 : 0;
        if   ($mut) { ok( $posted{$a}, "$a changes something and is posted" ) }
        else        { ok( !$posted{$a}, "$a only reads and is not posted" ) }
    }
};

subtest 'record text reaches the page only as text' => sub {
    unlike( $page, qr/innerHTML|outerHTML|insertAdjacentHTML|document\.write|createContextualFragment|\beval\(/, 'no markup sink' );
    my $writes = () = $page =~ /\.textContent\s*=/g;
    cmp_ok( $writes, '>=', 8, 'text goes in through textContent' );
    like( $page, qr/function line\(.*?s\.textContent = /s, 'a record\'s lines are written with textContent' );
};

subtest 'it is the page the panel names, behind the staff capability' => sub {
    my ($panel) = grep { $_->{page} eq 'forms.md' } @{ $desc->{owns}{hooks}{panels} };
    ok( $panel, 'the descriptor declares it' );
    is( $panel->{cap}, 'aiforms_manage', 'for aiforms_manage' );
    like( $page, qr/\Aauth: manager\b|^auth: manager$/m, 'and the page itself wants a manager' );
};

done_testing();
