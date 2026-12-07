#!/usr/bin/perl
# SM1536 R2: the Handlers page shows `spam_own_domain` beside the spam-keyword
# opt-out and turns it off and on through the same action, `form-spam-save`,
# gated manage_forms as that action is. The page reads the state from handler-list.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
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
my $CONF = "$lz/forms/contact.conf";
sub spit  { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
make_path("$lz/forms");
spit( $CONF, "targets:\n  - handler: local-storage\nnotify: full\n" );

sub shown {
    my $r = $s->call( 'clerk', 'handler-list' );
    die "handler-list gave no quarantine state for contact: " . ( $r->{error} // '' ) unless ref $r->{form_quarantine}{contact};
    return $r->{form_quarantine}{contact}{own_domain};
}

hold('manage_content');
my $r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', spam_own_domain => 'on' } );
ok( ManagerSession->refused_for_capability($r), 'without manage_forms the key is refused' );
unlike( slurp($CONF), qr/spam_own_domain/, 'and nothing was written' );

hold( 'manage_forms', 'read_submissions' );
ok( !shown(), 'a conf without the key is shown as off' );
$r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', spam_own_domain => 'on' } );
ok( $r->{ok}, 'on' ) or diag explain $r;
is( $r->{spam_own_domain}, 'on', 'the answer says on' );
like( slurp($CONF), qr/^spam_own_domain: on$/m, 'the conf carries it' );
like( slurp($CONF), qr/^notify: full$/m,        'beside a line it does not own' );
ok( shown(), 'the page reads it as on' );

$r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', spam_own_domain => 'off' } );
ok( $r->{ok}, 'off' ) or diag explain $r;
like( slurp($CONF), qr/^spam_own_domain: off$/m, 'the conf carries off' );
ok( !shown(), 'the page reads it as off' );

$r = $s->call( 'clerk', 'form-spam-save', body => { form => 'contact', spam_own_domain => 'sometimes' } );
ok( !$r->{ok}, 'a value that is not on or off is refused' );
like( $r->{error}, qr/spam_own_domain must be on or off/, 'naming the key' );

my $page = slurp( repo_root() . '/starter/manager/handlers.md' );
like( $page, qr/id="sp-od-f-'/,                  'the form card has the control' );
like( $page, qr/body\.spam_own_domain = od\.checked/, 'and Save sends it through form-spam-save' );

done_testing;
