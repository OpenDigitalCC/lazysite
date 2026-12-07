#!/usr/bin/perl
# SM762: A FORM'S MAIL IS WORDED IN A MARKDOWN TEMPLATE, AND EVERY VALUE IN IT IS DATA.
#
# Lazysite::FormMail renders one source to a text part and an HTML part. The value of a
# placeholder is attacker-controlled text, so:
#   * it is never turned into markup (a value of `[x](http://evil)` is not a link; `<b>` is
#     escaped in the HTML part);
#   * a value with a line break is refused in the Subject (no header injection);
#   * a template naming a variable the send does not have is refused, and so is a stray `{{`;
#   * a link the message must carry is added when the template does not place it.
#
# Fails against the old code: there is no Lazysite::FormMail, so the first test fails to load it.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

use lib repo_root() . '/lib';
use_ok('Lazysite::FormMail') or TestHelper::cannot_run('no Lazysite::FormMail');

my $TPL = "Subject: Thanks {{name}}\n\nHello **{{name}}**.\n\nYou wrote: {{message}}\n\n[Confirm]({{confirm_link}})\n";
my %V = (
    name    => 'Ada',
    message => "[click](http://evil.example/) <script>alert(1)</script>\nsecond line",
    confirm_link => 'https://site.example/cgi-bin/form-handler.pl?verify=abc&x=1',
);

subtest 'one source, a text part and an HTML part' => sub {
    my $r = Lazysite::FormMail::render( $TPL, \%V );
    ok( $r, 'it renders' ) or return;
    is( $r->{subject}, 'Thanks Ada', 'the Subject line is the first line, values put in' );
    like( $r->{text}, qr/^Hello \*\*Ada\*\*\./m, 'the text part is the template with the values put in' );
    like( $r->{html}, qr{<strong>Ada</strong>}, 'the HTML part is the template rendered' );
    like( $r->{html}, qr{<a href="https://site\.example/cgi-bin/form-handler\.pl\?verify=abc&amp;x=1">Confirm</a>},
        '  with the link in a real href, escaped' );
};

subtest 'a value is data, never markup' => sub {
    my $r = Lazysite::FormMail::render( $TPL, \%V );
    unlike( $r->{html}, qr{href="http://evil}, 'a markdown link in a value is not a link' );
    unlike( $r->{html}, qr{<script},           'a tag in a value is not a tag' );
    like( $r->{html}, qr{&lt;script&gt;alert\(1\)&lt;/script&gt;}, '  it is escaped text' );
    like( $r->{html}, qr{\[click\]\(http://evil\.example/\)}, '  and the markdown stays as typed' );
    like( $r->{html}, qr{second line}, '  a line break stays a line break' );
    like( $r->{text}, qr{\[click\]\(http://evil\.example/\) <script>}, 'the text part carries it as typed' );
};

subtest 'nothing a value holds reaches the Subject as a line break' => sub {
    my ( $r, $why ) = Lazysite::FormMail::render( "Subject: Re {{name}}\n\nbody\n", { name => "Ada\r\nBcc: victim\@example.org" } );
    ok( !$r, 'a value with a line break in the Subject is refused' );
    like( $why, qr/line break/, '  and the reason says so' );
    ( $r, $why ) = Lazysite::FormMail::render( "Subject: Re {{name}}\n\nbody {{name}}\n", { name => "Ada\tB" } );
    is( $r->{subject}, 'Re Ada B', 'a tab in the Subject becomes a space' );
    ( $r, $why ) = Lazysite::FormMail::render( "body {{name}}\n", { name => "a\nb" } );
    ok( $r, 'a line break in a value is fine in the body' );
};

subtest 'a template that cannot be filled is refused' => sub {
    my ( $r, $why ) = Lazysite::FormMail::render( "Hi {{nope}} and {{name}}\n", { name => 'x' } );
    ok( !$r, 'a variable the send does not have refuses the message' );
    like( $why, qr/\{\{nope\}\}/, '  naming the variable' );
    ( $r, $why ) = Lazysite::FormMail::render( "Hi {{ not a name }}\n", {} );
    ok( !$r, 'a "{{" that is not a placeholder refuses the message' );
    ( $r, $why ) = Lazysite::FormMail::render( "Subject: {{nope}}\n\nbody\n", {} );
    ok( !$r, 'a missing variable in the Subject refuses it too' );
};

subtest 'the link the message is for is always there' => sub {
    my $opt = { link => { var => 'confirm_link', words => 'To confirm, open this link:' } };
    my $r = Lazysite::FormMail::render( "Please confirm.\n", { confirm_link => 'https://s.example/c?v=1&w=2' }, %$opt );
    like( $r->{text}, qr{\APlease confirm\.\n\nTo confirm, open this link: https://s\.example/c\?v=1&w=2\n}, 'the text carries the link' );
    like( $r->{html}, qr{<a href="https://s\.example/c\?v=1&amp;w=2">}, 'the HTML carries it as a link' );
    $r = Lazysite::FormMail::render( "Go [here]({{confirm_link}}).\n", { confirm_link => 'https://s.example/c' }, %$opt );
    my $n = () = $r->{html} =~ m{https://s\.example/c}g;
    is( $n, 1, 'a template that places the link has it once, not twice' );
};

subtest 'templates are the engine\'s, found by a name' => sub {
    my $d = site_tempdir();
    make_path("$d/lazysite/forms/templates");
    open my $fh, '>', "$d/lazysite/forms/templates/ack.md" or die $!;
    print {$fh} "Hello {{name}}\n";
    close $fh;
    my ($t) = Lazysite::FormMail::load( $d, 'ack' );
    like( $t, qr/Hello/, 'a template under lazysite/forms/templates is read' );
    my ( $x, $why ) = Lazysite::FormMail::load( $d, '../ack' );
    ok( !defined $x, 'a path is not a template name' );
    ( $x, $why ) = Lazysite::FormMail::load( $d, 'absent' );
    like( $why, qr/no template 'absent'/, 'a template that is not there is named as missing' );
};

done_testing;
