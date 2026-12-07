#!/usr/bin/perl
# n929: A CHOOSER'S NON-ASCII OPTION REACHES THE BROWSER AS UTF-8, ON EVERY RUNTIME.
#
# Seen on edge 0.17.9: a select's option "Zürich" was sent as the single byte 0xFC,
# value and label, on a page declaring UTF-8. A browser guessed the Latin-1 byte and
# posted Z%C3%BCrich, so the form worked; a strict client saw U+FFFD.
#
# NOT the options and NOT SM1526. _form_options and the sidecar hold the right
# characters (checked below); the page's own text went wrong too. The pool's STDOUT
# is FCGI's stream, which ignores binmode(':utf8') and sends a string that fits in
# Latin-1 as Latin-1, while a page with a character above U+00FF was sent whole as
# UTF-8 - so the fault showed only on pages whose non-ASCII is all below U+0100.
# Plain CGI was always right.
#
# THE TWO HALVES TOGETHER: the page's option bytes, decoded as a browser decodes a
# UTF-8 page, are posted to the handler's own validator and accepted; a value
# nobody offered is refused.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      qw(dup2);
use Socket     qw(AF_UNIX SOCK_STREAM sockaddr_un);
use JSON::PP   qw(decode_json);
use Encode     qw(decode);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir setup_test_site run_processor env_passthrough);
use MiniFcgi   qw(fcgi_request);

my $root = repo_root();

# Every non-ASCII character is below U+0100: the case the pool got wrong.
my @CITIES = ( "Z\x{fc}rich", 'Basel' );
my @SIZES  = ( "Gr\x{f6}\x{df}e", 'Klein' );
my @EXTRAS = ( "Caf\x{e9}", "Cr\x{e8}me br\x{fb}l\x{e9}e", 'Tea' );

sub make_site {
    my $doc = site_tempdir();
    setup_test_site($doc);
    make_path("$doc/lazysite/forms");
    open my $cf, '>', "$doc/lazysite/forms/poll.conf" or die $!;
    print {$cf} "targets:\n  - handler: local-storage\n";
    close $cf;
    open my $pg, '>:utf8', "$doc/poll.md" or die $!;
    print {$pg} "---\ntitle: Poll\nform: poll\n---\nSch\x{f6}n hier\n\n:::form\n"
        . "city  | City  | required select:" . join( ', ', @CITIES ) . "\n"
        . "size  | Size  | required radio:" . join( ', ', @SIZES ) . "\n"
        . "extra | Extra | checklist:" . join( ', ', @EXTRAS ) . "\n"
        . "submit | Send |\n:::\n";
    close $pg;
    return $doc;
}

# The handler's own validator, lifted as t/unit/forms/150 does.
my $src = do { open my $fh, '<:raw', "$root/extensions/form-handler.pl" or die $!; local $/; <$fh> };
my %lift;
for my $n (qw(reject_invalid validate_fields refuse refusal_text value_is_offered)) {
    ( $lift{$n} ) = $src =~ /^(sub \Q$n\E \{.*?^\})/ms or TestHelper::cannot_run("could not lift $n");
}
my ($table) = $src =~ /^(our %REFUSAL_SAID = \(.*?\n\);)/ms or TestHelper::cannot_run('no %REFUSAL_SAID');
our @REJECTED;
{
    ## no critic
    eval "package FV;
        use strict; use warnings;
        use JSON::PP;
        our \$FORMS_DIR;
        our \$INVALID_REASON = '';
        sub reject_user { push \@main::REJECTED, [ \$_[0], \$INVALID_REASON ]; die \"USER\\n\" }
        $table
        $lift{refusal_text}
        $lift{refuse}
        $lift{reject_invalid}
        $lift{value_is_offered}
        $lift{validate_fields}
        1;
    " or TestHelper::cannot_run("could not compile the lifted subs: $@");
}
unshift @INC, "$root/lib";

sub refusals {
    my ( $doc, %post ) = @_;
    @REJECTED = ();
    {
        no warnings 'once';
        $FV::FORMS_DIR = "$doc/lazysite/forms";
    }
    eval { FV::validate_fields( 'poll', \%post ) };
    return [@REJECTED];
}

# The bytes a runtime sent -> the checks.
sub check_page {
    my ( $label, $doc, $out ) = @_;
    my ($body) = $out =~ /\r?\n\r?\n(.*)\z/s;
    $body = $out unless defined $body;

    subtest "$label: the page carries UTF-8" => sub {
        like( $out, qr/charset=utf-8/i, 'declared as UTF-8' );
        my $chars = eval { decode( "UTF-8", $body, Encode::FB_CROAK() | Encode::LEAVE_SRC() ) };
        ok( defined $chars, 'the whole page decodes as strict UTF-8' ) or diag($@);
        for my $o ( @CITIES, @SIZES, @EXTRAS ) {
            my $b = $o;
            utf8::encode($b);
            ok( index( $body, qq(value="$b") ) >= 0, "option value as UTF-8 bytes: $o" );
        }
        ok( index( $body, "Sch\xc3\xb6n hier" ) >= 0, 'and the paragraph beside the form' );
    };

    subtest "$label: what the browser posts is accepted, an invented value is not" => sub {
        my %GOOD = ( city => 'Basel', size => 'Klein' );

        # Read the page as a browser does: UTF-8 bytes to characters, then HTML-unescape.
        my $text = decode( 'UTF-8', $body );
        my @offered = $text =~ /<option value="([^"]+)">/g;
        push @offered, $text =~ /<input type="radio" name="size"[^>]*value="([^"]*)"/g;
        cmp_ok( scalar @offered, '>=', 4, 'the page offers its options' );
        is_deeply( refusals( $doc, %GOOD ), [], 'a good submission passes' );
        for my $v (@CITIES) {
            is_deeply( refusals( $doc, %GOOD, city => $v ), [], "city posted as the page offered it: $v" );
        }
        for my $v (@SIZES) {
            is_deeply( refusals( $doc, %GOOD, size => $v ), [], "size posted as the page offered it: $v" );
        }
        is_deeply( refusals( $doc, %GOOD, extra => "Caf\x{e9}; Cr\x{e8}me br\x{fb}l\x{e9}e" ), [], 'a checklist of two non-ASCII options' );

        # The value the page really sent, decoded as a browser decodes it.
        my ($zb) = $out =~ /value="(Z\xc3\xbcrich)"/;
        ok( defined $zb, 'the page sent Zürich as two bytes' ) or return;
        is_deeply( refusals( $doc, %GOOD, city => decode( 'UTF-8', $zb ) ), [], 'the browser\'s decoding of those bytes is accepted' );

        for my $bad ( "Z\x{fc}rich2", "Z\x{fc}rIch", "Zurich", "Z\x{c3}\x{bc}rich", "Gen\x{e8}ve" ) {
            my $r = refusals( $doc, %GOOD, city => $bad );
            is( scalar @$r, 1, 'refused: ' . join( '', map { $_ > 127 ? sprintf( '\\x{%x}', $_ ) : chr } unpack 'U*', $bad ) );
            is( $r->[0][1] // '', 'field_option', 'as an option breach' ) if @$r;
        }
    };
}

# --- plain CGI ---------------------------------------------------------------
{
    my $doc = make_site();
    my $out = run_processor( $doc, '/poll' );
    like( $out, qr/<form /, 'cgi: the page rendered a form' ) or TestHelper::cannot_run($out);

    subtest 'the sidecar holds the characters, as UTF-8' => sub {
        my $raw  = do { open my $fh, '<:raw', "$doc/lazysite/forms/poll.rules" or die $!; local $/; <$fh> };
        my $spec = decode_json($raw);
        my %by   = map { $_->{name} => $_ } @{ $spec->{fields} };
        is_deeply( $by{city}{options}, \@CITIES, 'the select options' );
        is_deeply( $by{size}{options}, \@SIZES,  'the radio options' );
        is_deeply( $by{extra}{options}, \@EXTRAS, 'the checklist options' );
    };
    check_page( 'cgi', $doc, $out );
}

# --- the pool: a real FCGI worker over a unix socket ----------------------------
SKIP: {
    skip 'FCGI.pm not installed', 1 unless eval { require FCGI; 1 };
    my $doc  = make_site();
    my $sock = "$doc/fcgi.sock";
    socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    bind( $lsock, sockaddr_un($sock) ) or die "bind: $!";
    listen( $lsock, 5 ) or die "listen: $!";
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( $pid == 0 ) {
        %ENV = ( env_passthrough(), DOCUMENT_ROOT => $doc, LAZYSITE_FCGI_MAX_REQUESTS => 50 );
        dup2( fileno($lsock), 0 ) or die "dup2: $!";
        open STDERR, '>', "$doc/worker-stderr.log" or die $!;
        exec $^X, "$root/lazysite-processor.pl";
        die "exec: $!";
    }
    close $lsock;

    my $r;
    for ( 1 .. 50 ) {
        $r = eval {
            fcgi_request( $sock,
                { REQUEST_METHOD => 'GET', REDIRECT_URL => '/poll', REMOTE_ADDR => '198.51.100.1',
                    HTTP_USER_AGENT => 'Mozilla/5.0 FcgiTest', DOCUMENT_ROOT => $doc } );
        };
        last if $r;
        select( undef, undef, undef, 0.1 );
    }
    kill 'TERM', $pid;
    my $reaped = 0;
    for ( 1 .. 50 ) {
        if ( waitpid( $pid, 1 ) == $pid ) { $reaped = 1; last }
        select( undef, undef, undef, 0.1 );
    }
    if ( !$reaped ) { kill 'KILL', $pid; waitpid( $pid, 0 ) }
    ok( $r, 'pool: the worker answered' ) or TestHelper::cannot_run('no answer from the pool worker');
    check_page( 'pool', $doc, $r->{stdout} );
}

done_testing();
