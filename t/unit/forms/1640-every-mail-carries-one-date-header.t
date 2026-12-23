#!/usr/bin/perl
# SM1640: EVERY MAIL THE FORM SMTP EXTENSION SENDS CARRIES ONE Date HEADER.
#
# A reset or claim mail went out with From, To, Subject, Content-Type and
# MIME-Version and no Date (RFC 5322 requires one). Both writers - the sendmail
# pipe and the Net::SMTP DATA - now write it, in UTC with a numeric zone, whether
# the mail is a form's or a composed message (the notify rules' and the reset
# link's path). The message the closed header list lets a rule add cannot add a
# second Date.
#
# sendmail is a fake that keeps the message; Net::SMTP is a stand-in module that
# keeps what is written to DATA. Nothing leaves the host.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir run_child env_passthrough);

my $script = repo_root() . '/extensions/form-smtp.pl';
my $d      = site_tempdir();
make_path( "$d/lazysite/forms", "$d/stub/Net" );
sub spit  { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }

# The date function itself, from a fixed instant (the 1st of January 1970 was a Thursday).
my $src = slurp($script);
my ($sub) = $src =~ m{^(sub message_date \{.*?^\})}ms;
ok( defined $sub, 'form-smtp.pl has message_date' );
my $date = eval "package DateProbe; $sub; \\&message_date" or die $@;
is( $date->(0),          'Thu, 01 Jan 1970 00:00:00 +0000', 'epoch 0 is the RFC 5322 form, UTC' );
is( $date->(1797984000), 'Wed, 23 Dec 2026 00:00:00 +0000', 'a December date: weekday, month name and zone' );
{
    local $ENV{LC_ALL} = 'de_DE.UTF-8';
    is( $date->(1797984000), 'Wed, 23 Dec 2026 00:00:00 +0000', 'the names do not follow the locale' );
}

my $RFC5322 = qr/^Date: (?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d\d (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4} \d\d:\d\d:\d\d [+-]\d{4}$/m;

sub send_it {
    my ($payload) = @_;
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $d );
    my $res = run_child( [ $^X, $script, '--pipe' ], stdin => encode_json($payload) )->{out};
    return decode_json( $res || '{}' );
}
sub dates { my ($m) = @_; return scalar( () = $m =~ /^Date:/mg ) }

# --- sendmail ----------------------------------------------------------
spit( "$d/sendmail", "#!$^X\nlocal \$/; my \$m = <STDIN>;\nopen my \$o, '>', '$d/got-sendmail' or die; print {\$o} \$m;\n" );
chmod 0755, "$d/sendmail";
spit( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $d/sendmail\nfrom: site\@example.org\n" );

my $r = send_it( { config => { to => 'ada@example.net' }, form => { message => 'hi' } } );
ok( $r->{ok}, 'a form mail by sendmail is sent' ) or diag encode_json($r);
my $m = slurp("$d/got-sendmail");
like( $m, $RFC5322, 'sendmail, a form mail: a Date header in the RFC 5322 form' );
is( dates($m), 1, '...and exactly one' );

$r = send_it( { config => { to => 'ada@example.net' }, form => {}, message => { subject => 'Set your password', text => "hello\n" } } );
ok( $r->{ok}, 'a composed message by sendmail is sent' ) or diag encode_json($r);
$m = slurp("$d/got-sendmail");
like( $m, $RFC5322, 'sendmail, a composed message: a Date header' );
is( dates($m), 1, '...and exactly one' );
like( $m, qr/^Subject: Set your password$/m, '...beside the subject it had' );

$r = send_it( { config => { to => 'ada@example.net' }, form => {},
        message => { subject => 'x', text => 'y', headers => { Date => 'Mon, 01 Jan 2001 00:00:00 +0000' } } } );
ok( !$r->{ok}, 'a message cannot add a Date of its own (the closed list refuses it)' );

# --- Net::SMTP ---------------------------------------------------------
spit( "$d/stub/Net/SMTP.pm", <<"STUB" );
package Net::SMTP;
sub new { my \$c = shift; return bless { data => '' }, \$c }
sub mail { 1 } sub to { 1 } sub data { 1 } sub quit { 1 } sub auth { 1 }
sub code { 250 } sub message { 'ok' }
sub datasend { my ( \$s, \$t ) = \@_; \$s->{data} .= \$t; 1 }
sub dataend { my \$s = shift; open my \$o, '>', '$d/got-smtp' or die; print {\$o} \$s->{data}; close \$o; 1 }
1;
STUB
spit( "$d/lazysite/forms/smtp.conf", "method: smtp\nhost: mail.example\nfrom: site\@example.org\n" );
{
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $d, PERL5OPT => "-I$d/stub " . ( $ENV{PERL5OPT} // '' ) );
    for my $payload (
        [ 'a form mail',         { config => { to => 'ada@example.net' }, form => { message => 'hi' } } ],
        [ 'a composed message', { config => { to => 'ada@example.net' }, form => {}, message => { subject => 'S', text => 'T' } } ],
    ) {
        unlink "$d/got-smtp";
        my $res = decode_json( run_child( [ $^X, $script, '--pipe' ], stdin => encode_json( $payload->[1] ) )->{out} || '{}' );
        ok( $res->{ok}, "$payload->[0] by SMTP is sent" ) or diag encode_json($res);
        my $got = slurp("$d/got-smtp");
        like( $got, $RFC5322, "SMTP, $payload->[0]: a Date header" );
        is( dates($got), 1, '...and exactly one' );
    }
}

done_testing;
