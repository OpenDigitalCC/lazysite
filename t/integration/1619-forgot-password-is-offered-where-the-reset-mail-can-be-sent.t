#!/usr/bin/perl
# SM1619: THE SIGN-IN PAGE OFFERS "FORGOT PASSWORD?" WHERE THE RESET MAIL CAN BE SENT.
#
# The reset mail goes through Lazysite::Notify::send_mail, which needs the SMTP
# settings AND the Form SMTP extension listed in the lazysite.conf `extensions:`
# block. The page asked only for the settings, so a site with settings and the
# extension unlisted offered a link whose mail was refused. The page now asks
# Notify's own question (transport_refusal).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_processor);

my $root    = repo_root();
my $docroot = tempdir( CLEANUP => 1 );
make_path("$docroot/lazysite/forms");

sub put {
    my ( $f, $t ) = @_;
    open my $fh, '>', $f or die "$f: $!";
    print {$fh} $t;
    close $fh;
}

put( "$docroot/lazysite/lazysite.conf", "site_name: Test\n" );
copy( "$root/starter/lazysite/templates/system/login.md", "$docroot/login.md" ) or die $!;
put( "$docroot/404.md", "---\ntitle: NF\n---\nNF.\n" );

unlike( run_processor( $docroot, '/login' ), qr/Forgot password/, 'no SMTP settings: the link is hidden' );

put( "$docroot/lazysite/forms/smtp.conf", "host: mail.example\n" );
unlike( run_processor( $docroot, '/login' ), qr/Forgot password/,
    'settings saved but the extension unlisted: the link is hidden (the mail would be refused)' );

put( "$docroot/lazysite/lazysite.conf", "site_name: Test\nextensions:\n  - extensions/form-smtp.pl\n" );
my $yes = run_processor( $docroot, '/login' );
like( $yes, qr/Forgot password/, 'settings saved and the extension listed: the link is shown' );
like( $yes, qr{href="/forgot"}, '...pointing at /forgot' );

done_testing;
