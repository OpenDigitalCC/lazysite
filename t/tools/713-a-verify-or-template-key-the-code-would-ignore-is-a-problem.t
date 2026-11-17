#!/usr/bin/perl
# SM761 / SM762: A KEY THE CODE WOULD IGNORE IS A PROBLEM, SAID AT SAVE.
#
# form_conf_problems (what the WebDAV surface refuses a PUT on, and the binding actions check)
# and validate_handler name what is wrong with the new keys, so a typo is found by its author
# and not by the first visitor:
#
#   * verify_* keys without verify_field: the form is not an opt-in, and the keys would be dead;
#   * an expiry that is not 1 to 168 whole hours; a done/expired path that is not a site path;
#   * verify_message and verify_template together;
#   * a template (verify_, acknowledge_ or an smtp handler's) that is not a name or not there;
#   * an smtp handler with a template and attach_files on.
#
# Fails against the old code: nothing checks any of them.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use lib repo_root() . '/lib';
use Lazysite::Handlers;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $d = site_tempdir();
make_path("$d/lazysite/forms/templates");
spit( "$d/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: S\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/templates/confirm.md", "Please {{confirm_link}}\n" );
$Lazysite::Handlers::DOCROOT = $d;

sub problems { my ($extra) = @_; return Lazysite::Handlers::form_conf_problems( "targets:\n  - handler: store\n" . $extra )->@* }

is_deeply( [ problems('') ], [], 'a plain form has no problem' );
is_deeply( [ problems("verify_field: email\nverify_template: confirm\nverify_expiry_hours: 48\nverify_done: /thanks\nverify_expired: /late\n") ],
    [], 'a well-formed opt-in has none' );

like( join( '|', problems("verify_done: /thanks\n") ), qr/verify_done set without verify_field/, 'a verify key without verify_field is named' );
like( join( '|', problems("verify_field: email\nverify_expiry_hours: 0\n") ), qr/verify_expiry_hours/, 'an expiry of 0 is refused' );
like( join( '|', problems("verify_field: email\nverify_expiry_hours: 500\n") ), qr/verify_expiry_hours/, '  and one over 168' );
like( join( '|', problems("verify_field: email\nverify_expiry_hours: soon\n") ), qr/verify_expiry_hours/, '  and a word' );
like( join( '|', problems("verify_field: email\nverify_done: http://evil.example/\n") ), qr/verify_done: must be a path/, 'a done URL that leaves the site is refused' );
like( join( '|', problems("verify_field: email\nverify_expired: //evil.example\n") ), qr/verify_expired: must be a path/, '  as is a protocol-relative one' );
like( join( '|', problems("verify_field: email\nverify_message: hi\nverify_template: confirm\n") ), qr/both set/, 'message and template together are refused' );
like( join( '|', problems("verify_field: email\nverify_template: nope\n") ), qr/verify_template: there is no template 'nope'/, 'a verify template that is not there is named' );
like( join( '|', problems("acknowledge_field: email\nacknowledge_template: ../x\n") ), qr/acknowledge_template: '\.\.\/x' is not a template name/, 'a path is not a template name' );
like( join( '|', problems("acknowledge_field: email\nacknowledge_template: nope\n") ), qr/acknowledge_template: there is no template/, 'an acknowledge template that is not there is named' );

my %smtp = ( id => 'mail', type => 'smtp', name => 'Mail', from => 'a@example.org', to => 'b@example.org' );
my ( $h, $why, $field ) = Lazysite::Handlers::validate_handler( { %smtp, template => 'confirm' } );
ok( $h && $h->{template} eq 'confirm', 'an smtp handler takes a template that exists' ) or diag $why;
( $h, $why, $field ) = Lazysite::Handlers::validate_handler( { %smtp, template => 'nope' } );
ok( !$h && $field eq 'template' && $why =~ /no template 'nope'/, 'one that does not exist is refused, naming the field' ) or diag $why;
( $h, $why, $field ) = Lazysite::Handlers::validate_handler( { %smtp, template => '../etc' } );
ok( !$h && $field eq 'template', 'a path is refused' );
( $h, $why, $field ) = Lazysite::Handlers::validate_handler( { %smtp, template => 'confirm', attach_files => 'true' } );
ok( !$h && $why =~ /no attachments/, 'a template with attach_files on is refused: the attachments would be dropped silently' ) or diag $why;

done_testing;
