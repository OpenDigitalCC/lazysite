#!/usr/bin/perl
# SM1535 (ruling 342): THE PAGE SAYS IT IS CHECKING, AND HOLDS THE BUTTON.
#
# The check can take up to six seconds, so a form that sets `email_check` shows
# "Checking your email address…" and disables its submit button until the reply comes
# back; a form that does not keeps "Sending...". When the address is refused the form
# keeps what the visitor typed (the form is not replaced), shows the one sentence, and
# the button is live again.
#
#   - the processor marks a form whose conf sets domain or mailbox (data-email-check)
#     and no other;
#   - the page's script (starter/assets/lazysite-chrome.js), run under node against a
#     stand-in document, says it and disables the button while the reply is awaited.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir load_processor setup_minimal_site run_child);

my $root = repo_root();

subtest 'the processor marks a form that checks its addresses' => sub {
    my $docroot = site_tempdir();
    setup_minimal_site($docroot);
    load_processor($docroot);
    make_path("$docroot/lazysite/forms");
    my $render = sub {
        my ($conf) = @_;
        if ( defined $conf ) {
            open my $fh, '>', "$docroot/lazysite/forms/contact.conf" or die $!;
            print {$fh} "targets:\n  - handler: jsonl\n$conf";
            close $fh;
        }
        else { unlink "$docroot/lazysite/forms/contact.conf" }
        return main::convert_fenced_form(
            "::: form\nname | Name | required\nemail | Email | required email\nsubmit | Send\n:::\n",
            { form => 'contact' } );
    };
    like( $render->("email_check: domain\n"),  qr/<form\b[^>]*data-email-check="1"/, 'domain: marked' );
    like( $render->("email_check: mailbox\n"), qr/<form\b[^>]*data-email-check="1"/, 'mailbox: marked' );
    unlike( $render->("email_check: off\n"),   qr/data-email-check/, 'off: not marked' );
    unlike( $render->(''),                     qr/data-email-check/, 'no key: not marked' );
    unlike( $render->(undef),                  qr/data-email-check/, 'no conf at all: not marked' );
};

SKIP: {
    chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
    skip 'node not installed', 1 unless length $node;
    subtest 'the page script says it, and holds the button while the reply is awaited' => sub {
        my $r = run_child( [ $node, "$root/t/lib/form-submit-harness.js", "$root/starter/assets/lazysite-chrome.js" ],
            stderr => 'merge' );
        my $f = eval { decode_json( $r->{out} ) } or TestHelper::cannot_run( "the harness said: $r->{out}" );

        is( $f->{checking}{during}{status}, "Checking your email address\x{2026}",
            'a form that checks: "Checking your email address…" while it waits' )
            or diag explain $f->{checking};
        ok( $f->{checking}{during}{disabled}, '...and the button is disabled' );
        is( $f->{plain}{during}{status}, 'Sending...', 'a form that does not check: unchanged, "Sending..."' );
        ok( $f->{plain}{during}{disabled}, '...button disabled as before' );

        is( $f->{checking}{refused}{status}, 'That email address cannot receive mail. Please check it.',
            'a refusal shows the one sentence' );
        ok( !$f->{checking}{refused}{disabled}, '...the button is live again' );
        like( $f->{checking}{refused}{html}, qr/a\@example\.org/, '...and the form keeps what was typed' );

        like( $f->{accepted}{html}, qr/Thank you/, 'an accepted one is replaced by the thanks' );
    };
}

done_testing();
