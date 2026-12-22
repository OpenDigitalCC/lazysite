#!/usr/bin/perl
# SM1615: AN ACCOUNT MADE JUST BEFORE A CUT IS COUNTED, ON A REAL USERS STORE.
#
# The apply saves `inflight` (the row and the account) before each
# account-approve and clears it, with the index advance, after the account's
# audit row and claim mail. A request cut off after the account was made and
# before that save leaves `inflight` in the file. On resume the account is
# counted as made by this run whatever the plan now says; its audit row is
# written if it was not; a fresh claim link is issued through the users tool's
# claim-create, and shown or mailed as the run's mail choice says. If it cannot
# be mailed, the account is listed as needing "forgot password", with the reason.
# No `_now` or `plan` is stubbed here: the accounts are in a real users store,
# and only the cut itself is simulated.
use strict;
use warnings;
no warnings qw(once redefine);
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper     qw(repo_root);
use ManagerSession qw(new_site);

my $root = repo_root();
local $ENV{LAZYSITE_USERS_TOOL} = "$root/tools/lazysite-users.pl";
require Lazysite::Manager::AccountImport;
require Lazysite::Manager::Common;
require Lazysite::Auth::Acl;
require Lazysite::Auth::Settings;

sub fresh_site {
    my $s = new_site( root => $root, conf => "control_api_enabled: true\n" );
    my $d = $s->docroot;
    $Lazysite::Manager::Common::DOCROOT = $d;
    $Lazysite::Auth::Acl::DOCROOT       = $d;
    return $d;
}

sub _file {
    my ( $d, $id ) = @_;
    open my $fh, '<', "$d/lazysite/auth/import/$id.json" or return undef;
    local $/;
    return JSON::PP::decode_json(<$fh>);
}

sub run_cut {
    my ( $d, $mail, $set_password ) = @_;
    my ( @audit, @actions, @mails );
    my $r = Lazysite::Manager::AccountImport::stage(
        { accounts => [ map { { username => sprintf( 'rs%02d', $_ ), email => "rs$_\@example.org" } } 1 .. 8 ] },
        actor => 'op' );
    ok( $r->{ok}, 'eight accounts staged' ) or diag( $r->{error} // '' );
    my $id   = $r->{id};
    my $orig = \&Lazysite::Manager::Common::users_api;
    my $cut  = 1;
    local *Lazysite::Manager::Common::users_api = sub {
        my ($p) = @_;
        push @actions, $p->{action};
        my $res = $orig->($p);    # the real users tool: the account is made
        die "cut off after $p->{username}\n" if $cut && $p->{action} eq 'account-approve' && $p->{username} eq 'rs04';
        return $res;
    };
    my %who = ( operator => 1, actor => 'op', audit => sub { push @audit, [@_] }, mail => $mail );
    my $first = eval { Lazysite::Manager::AccountImport::apply( $id, $id, %who ) };
    ok( !$first && $@ =~ /cut off after rs04/, 'the request was cut off after rs04 was made' );
    my $f = _file( $d, $id );
    is_deeply( $f->{inflight}, { row => 3, username => 'rs04' }, 'the file names the row and the account' );
  # The cut is taken to have come after the save that records the account as made by this
  # run (a request cannot be cut between that save and the clearing when no mail is sent).
    $f->{inflight}{made} = 1;
    open my $wf, '>', "$d/lazysite/auth/import/$id.json" or die $!;
    print {$wf} JSON::PP->new->canonical->encode($f);
    close $wf;
    is( $f->{next}, 3, 'the index is at the row that was in flight' );
    is( scalar( grep { $_->[1] eq 'rs04' } @audit ), 0, 'rs04 has no audit row yet' );
    $cut = 0;
    if ($set_password) {
        my $pw = $orig->( { action => 'passwd', username => 'rs04', password => 'a-long-enough-password-123' } );
        ok( $pw->{ok}, 'rs04 sets a password after the cut' ) or diag( $pw->{error} // '' );
        @actions = ();
    }
    my $mail_orig = \&Lazysite::Manager::AccountImport::_mail_claim;
    local *Lazysite::Manager::AccountImport::_mail_claim = sub { push @mails, $_[0]; return $mail_orig->(@_) };
    my $res = Lazysite::Manager::AccountImport::apply( $id, $id, %who, run => $f->{run} );
    return ( $res, \@audit, $id, \@actions, \@mails );
}

subtest 'mail off: the account counts as made, has its audit row once, and its fresh link is shown' => sub {
    my $d = fresh_site();
    my ( $res, $audit, $id ) = run_cut( $d, 0 );
    ok( $res->{ok} && $res->{finished}, 'the resume finishes' ) or diag( $res->{error} // '' );
    is( $res->{totals}{created}, 8, 'all eight count as made' );
    is( $res->{totals}{failed},  0, 'none failed' );
    is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' && $_->[2] } @$audit ), 1, 'rs04 has its audit row exactly once' );
    is( scalar( grep { $_->[0] eq 'user-account-approve' } @$audit ), 8, 'eight approval rows in all' );
    my ($rs04) = grep { $_->{username} eq 'rs04' } @{ $res->{created} };
    ok( $rs04 && $rs04->{resumed}, 'rs04 is in the answer, marked as made before the cut' );
    like( $rs04->{claim_path}, qr{\A/claim\?u=rs04&c=\w+}, 'with a fresh claim link' );
    ok( !$res->{needs_link}, 'nobody needs forgot password' );
    my $f = _file( $d, $id );
    ok( $f->{applied_at} && !$f->{inflight}, 'applied, and nothing in flight' );
    is_deeply( $f->{result}{made_before_cut}, ['rs04'], 'the result records it as made before the cut' );
};

subtest 'mail on, no address to link with: the account is listed as needing forgot password' => sub {
    my $d = fresh_site();
    my ( $res, $audit ) = run_cut( $d, 1 );
    ok( $res->{finished}, 'the resume finishes' );
    is( $res->{totals}{created}, 8, 'all eight count as made' );
    is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' } @$audit ), 1, 'one audit row for rs04' );
    my ($n) = grep { $_->{username} eq 'rs04' } @{ $res->{needs_link} || [] };
    ok( $n, 'rs04 is listed as needing a link' ) or return;
    like( $n->{why}, qr/forgot password|not handed over/, 'with the reason' );
};

subtest 'claimed since the cut: counted once, no link and no mail' => sub {
    my $d = fresh_site();
    my ( $res, $audit, $id, $actions, $mails ) = run_cut( $d, 1, 1 );
    ok( $res->{finished}, 'the resume finishes' ) or diag( $res->{error} // '' );
    is( $res->{totals}{created}, 8, 'the account counts as made, once' );
    is( scalar( grep { $_ eq 'claim-create' && 1 } @$actions ), 0, 'no claim link was issued for it' );
    ok( !( grep { $_ eq 'rs04' } @$mails ), 'and none was mailed' );
    is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' } @$audit ), 1, 'its audit row exists once' );
    ok( !( grep { $_->{username} eq 'rs04' } @{ $res->{needs_link} || [] } ), 'it is not listed as needing a link' );
    is_deeply( $res->{claimed_since_cut}, ['rs04'], 'the answer says it was claimed since the cut' );
    my ($c) = grep { $_->{username} eq 'rs04' } @{ $res->{created} };
    ok( !$c->{claim_path} && !$c->{mailed}, 'and carries no link' );
    is_deeply( _file( $d, $id )->{result}{claimed_since_cut}, ['rs04'], 'the result records it' );
};

sub stage_eight {
    my $r = Lazysite::Manager::AccountImport::stage(
        { accounts => [ map { { username => sprintf( 'rs%02d', $_ ), email => "rs$_\@example.org" } } 1 .. 8 ] },
        actor => 'op' );
    ok( $r->{ok}, 'eight accounts staged' ) or diag( $r->{error} // '' );
    return $r->{id};
}

subtest 'a cut before account-approve, the account made by someone else: no link, no mail, not counted as made' => sub {
    my $d  = fresh_site();
    my $id = stage_eight();
    my ( @audit, @actions, @mails );
    my $orig = \&Lazysite::Manager::Common::users_api;
    my $cut  = 1;
    local *Lazysite::Manager::Common::users_api = sub {
        my ($p) = @_;
        push @actions, $p->{action};
        die "cut off before $p->{username}\n" if $cut && $p->{action} eq 'account-approve' && $p->{username} eq 'rs04';
        return $orig->($p);
    };
    my %who = ( operator => 1, actor => 'op', audit => sub { push @audit, [@_] }, mail => 1 );
    my $first = eval { Lazysite::Manager::AccountImport::apply( $id, $id, %who ) };
    ok( !$first && $@ =~ /cut off before rs04/, 'cut off before rs04 was made' );
    my $f = _file( $d, $id );
    is_deeply( $f->{inflight}, { row => 3, username => 'rs04' }, 'inflight is saved, without made' );
    # Someone else makes rs04 through another path; it has no password.
    ok( $orig->( { action => 'account-approve', username => 'rs04', groups => [] } )->{ok}, 'rs04 is made elsewhere' );
    $cut     = 0;
    @actions = ();
    my $mail_orig = \&Lazysite::Manager::AccountImport::_mail_claim;
    local *Lazysite::Manager::AccountImport::_mail_claim = sub { push @mails, $_[0]; return $mail_orig->(@_) };
    my $res = Lazysite::Manager::AccountImport::apply( $id, $id, %who, run => $f->{run} );
    ok( $res->{finished}, 'the resume finishes' ) or diag( $res->{error} // '' );
    is( scalar( grep { $_ eq 'claim-create' } @actions ), 0, 'no claim link was issued' );
    ok( !( grep { $_ eq 'rs04' } @mails ), 'and none was mailed' );
    is_deeply( [ map { $_->{username} } @{ $res->{exists_after_cut} || [] } ], ['rs04'], 'rs04 is in exists_after_cut' );
    like( $res->{exists_after_cut}[0]{why}, qr/forgot password/, 'with the forgot-password reason' );
    ok( !( grep { $_->{username} eq 'rs04' } @{ $res->{created} } ), 'it is not in created' );
    is( $res->{totals}{created}, 7, 'and is not counted as made by the run' );
    my @rows = grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' } @audit;
    is( scalar @rows, 1, 'one audit row for rs04' );
    like( $rows[0][3], qr/found existing after a cut; no claim link was issued/, 'of the found-existing kind' );
};

subtest 'a resumed account that was made: one mail with the new link, and its mail audit row' => sub {
    my $d  = fresh_site();
    my $id = stage_eight();
    my ( @audit, @sent );
    my $mail_cut = 1;
    {
        no warnings 'redefine';
        *Lazysite::Notify::site_base = sub { 'https://www.example.org' };
        local *Lazysite::Notify::send_mail = sub { my ( $docroot, %m ) = @_; push @sent, \%m; return '' };
        my $orig = \&Lazysite::Manager::AccountImport::_mail_claim;
        local *Lazysite::Manager::AccountImport::_mail_claim = sub {
            die "cut off in the mail for $_[0]\n" if $mail_cut && $_[0] eq 'rs04';
            return $orig->(@_);
        };
        my %who = ( operator => 1, actor => 'op', audit => sub { push @audit, [@_] }, mail => 1 );
        my $first = eval { Lazysite::Manager::AccountImport::apply( $id, $id, %who ) };
        ok( !$first && $@ =~ /cut off in the mail for rs04/, 'cut off while mailing rs04' );
        my $f = _file( $d, $id );
        ok( $f->{inflight}{made} && $f->{inflight}{audited}, 'the file says rs04 was made and audited' );
        is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' } @audit ), 1, 'its approval row is written' );
        $mail_cut = 0;
        @sent     = ();
        my $res = Lazysite::Manager::AccountImport::apply( $id, $id, %who, run => $f->{run} );
        ok( $res->{finished}, 'the resume finishes' ) or diag( $res->{error} // '' );
        my @to_rs04 = grep { $_->{to} eq 'rs4@example.org' } @sent;
        is( scalar @to_rs04, 1, 'one mail went to rs04' );
        like( $to_rs04[0]{text}, qr{https://www\.example\.org/claim\?u=rs04&c=\w+}, 'carrying the new link' );
        is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'accounts-import-mail' && $_->[2] } @audit ), 1, 'and its accounts-import-mail audit row' );
        is( scalar( grep { $_->[1] eq 'rs04' && $_->[0] eq 'user-account-approve' } @audit ), 1, 'the approval row is not written again' );
        ok( !$res->{needs_link}, 'nobody needs a link' );
    }
};


done_testing();
