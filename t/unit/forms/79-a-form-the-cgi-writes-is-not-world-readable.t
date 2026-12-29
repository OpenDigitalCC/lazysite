#!/usr/bin/perl
# SM1518 follow-up (edge, 0.17.8): A STORE FILE THE CGI WRITES IS 0660 OR NARROWER.
#
# On edge, before the vhost rebuild, a form submission wrote zz82-form.jsonl at 0644 and
# the form's creation wrote zz82-form.conf at 0664, both www-data:www-data. 0.17.8 set
# umask 007 in the pool launcher only. A form POST goes to /cgi-bin/form-handler.pl and a
# manager call to /cgi-bin/lazysite-manager-api.pl through the auth wrapper: both are CGIs
# the web server runs as www-data under its own umask (0022), never the pool.
#
#   - the submission: extensions/form-handler.pl opens the store with a bare `open '>>'`,
#     so its mode is the process umask's. Ruling 313: the store writers (Util::store_umask,
#     around the submission append, the store lock, the registration, the auth stores) narrow
#     the umask for the write and put it back; the CGI entry points set nothing, so a page,
#     an upload or a DAV put the same process writes keeps the web server's 022.
#   - the form's registration: Handlers::_write_text chmods a NEW file explicitly, and
#     the mode it chose was 0664, which a umask does not narrow. It is 0660.
#
# (The derived NAME.rules is chmod 0640 by the render, explicitly, and is not a fault.)
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir);

my $root      = repo_root();
my $EXTENSION = "$root/extensions/form-handler.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $EXTENSION ) unless -f $EXTENSION;

my $SECRET   = 'test-secret-1518-abcdefghij';
my $BOUNDARY = 'Sbnd1518';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub mode { return sprintf '%04o', ( stat $_[0] )[2] & 07777 }

my $d = site_tempdir();
make_path( "$d/lazysite/forms/submissions", "$d/lazysite/logs", "$d/lazysite/auth" );
spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
spit( "$d/lazysite/lazysite.conf", "site_name: Bakery\nsite_url: https://bakery.example.org\n" );
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/contact.conf", "targets:\n  - handler: local-storage\n" );

my $ts   = time() - 10;
my $body = '';
for my $pair ( [ '_form', 'contact' ], [ '_ts', $ts ], [ '_tk', TestHelper::bound_form_token( $SECRET, $ts, 'contact', '' ) ], [ '_hp', '' ],
    [ name => 'Ada' ], [ email => 'ada@example.net' ], [ message => 'hello there, please reply' ] )
{
    $body .= "--$BOUNDARY\r\nContent-Disposition: form-data; name=\"$pair->[0]\"\r\n\r\n$pair->[1]\r\n";
}
$body .= "--$BOUNDARY--\r\n";
spit( "$d/post.bin", $body );

# The web server's umask, which the CGI inherits.
my $old = umask 022;
{
    local $ENV{REQUEST_METHOD}    = 'POST';
    local $ENV{CONTENT_TYPE}      = "multipart/form-data; boundary=$BOUNDARY";
    local $ENV{CONTENT_LENGTH}    = length $body;
    TestHelper::list_form_handler($d);    # SM1673: the handler is on when it is listed
    local $ENV{DOCUMENT_ROOT}     = $d;
    local $ENV{REMOTE_ADDR}       = '10.0.64.9';
    local $ENV{GATEWAY_INTERFACE} = 'CGI/1.1';
    qx($^X \Q$EXTENSION\E < \Q$d/post.bin\E 2>>\Q$d/stderr.log\E);
}
my $store = "$d/lazysite/forms/submissions/contact.jsonl";
ok( -f $store, 'the submission was stored' ) or diag( -f "$d/stderr.log" ? do { local ( @ARGV, $/ ) = "$d/stderr.log"; <> } : 'no stderr' );
is( mode($store), '0660', 'the submissions file the CGI made is 0660 under the web server\'s 0022' );
is( mode("$d/lazysite/forms/submissions/.contact.jsonl.lock"), '0660', 'and its lock is' ) if -e "$d/lazysite/forms/submissions/.contact.jsonl.lock";

# The registration of a new form.
require Lazysite::Handlers;
my $conf = "$d/lazysite/forms/zz82-form.conf";
my ( $ok, $why ) = Lazysite::Handlers::_write_text( $conf, "targets:\n  - handler: local-storage\n" );
ok( $ok, 'a new form registration is written' ) or diag $why;
is( mode($conf), '0660', 'a new registration is 0660, not 0664' );
umask $old;

# Ruling 313: the narrowing is around the STORE WRITE, not the process. The same process,
# the same umask 022, writing a content file afterwards (a page, an upload, a DAV put)
# gets the web server's default, and the guard puts the caller's umask back.
require Lazysite::Util;
$old = umask 022;
{
    my $guard = Lazysite::Util::store_umask();
    is( sprintf( '%04o', umask ), '0007', 'inside a store write the umask is 007' );
}
is( sprintf( '%04o', umask ), '0022', 'and the caller\'s umask is back after it' );
{
    my $died = eval { my $g = Lazysite::Util::store_umask(); die "boom\n"; 1 };
    is( sprintf( '%04o', umask ), '0022', 'also when the write dies' );
}
my $lock = Lazysite::Util::store_lock("$d/lazysite/forms/submissions/other.jsonl");
ok( $lock, 'a store lock is taken' );
close $lock;
is( mode("$d/lazysite/forms/submissions/.other.jsonl.lock"), '0660', 'and made 0660 under 022' );
is( sprintf( '%04o', umask ), '0022', 'the lock left the umask as it found it' );
my $page = "$d/page.md";
spit( $page, "# content\n" );
is( mode($page), '0644', 'a content file written by the same process afterwards keeps the web server\'s 022 result' );
my ( $w, $why2 ) = Lazysite::Handlers::_write_text( "$d/lazysite/forms/second.conf", "targets: []\n" );
is( mode("$d/lazysite/forms/second.conf"), '0660', 'a second registration is 0660' );
my $page2 = "$d/page2.md";
spit( $page2, "# more\n" );
is( mode($page2), '0644', 'and content after it is still 0644' );
umask $old;

# No CGI entry point narrows the process any more: only the store writers do.
for my $f (qw(lazysite-auth.pl lazysite-data.pl lazysite-dav.pl lazysite-front.pl lazysite-manager-api.pl lazysite-mcp.pl
    lazysite-oauth.pl lazysite-oidc.pl lazysite-pay.pl lazysite-odoo.pl lazysite-processor.pl
    extensions/form-handler.pl extensions/payment-demo.pl))
{
    open my $fh, '<', "$root/$f" or do { fail("cannot read $f"); next };
    my $src = do { local $/; <$fh> };
    unlike( $src, qr/^umask 007\b/m, "$f does not set a process-wide umask" );
}

done_testing();

