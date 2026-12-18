#!/usr/bin/perl
# SM1578 (slice 2): A SUBMIT CARRYING A KEY OR TOKEN IS REFUSED, NAMING THE FIELD
# AND NOT ECHOING IT.
#
# Each shape the plan lists - a PEM private-key header, lazysite's own machine
# token and connect code, an Authorization header, a bearer token, an AWS access
# key id, a GitHub token, a Slack token and an `sk-` key - in a person's field
# and in the agent's part, is refused with the field named and the class of
# credential said, and the text not in the answer. Ordinary prose that talks of
# a token, a key, a password or an API is not refused. Through the real MCP
# server, the refusal, the audit trail and the error stream - at DEBUG, the most
# they ever say - hold none of the matched text; nothing is stored.
#
# The test strings are built from pieces, so no source line is itself a key.
#
# Sabotage: take the scan out of Fields::check_part and every shape is stored.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form aif_audit_lines aif_error_log aif_ctx);
use Lazysite::Aiforms::Actions ();
use Lazysite::Aiforms::Secrets ();

$ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';

my $hex   = '0123456789abcdef' x 4;
my %SHAPE = (
    'a private key'            => '-----BEGIN ' . 'RSA PRIVATE' . ' KEY-----' . "\nMIIE",
    'a lazysite machine token' => 'lzs' . '_' . $hex,
    'a lazysite connect code'  => 'lzo' . '_' . substr( $hex, 0, 36 ),
    'an Authorization header'  => 'Authorization' . ': Bearer ' . 'abcdEFGH1234ijklMNOP',
    'a bearer token'           => 'Bearer ' . 'abcdEFGH1234ijklMNOPqrstUV',
    'an AWS access key id'     => 'AK' . 'IA' . 'ABCDEFGHIJKLMNOP',
    'a GitHub token'           => 'gh' . 'p_' . 'abcdefghijklmnopqrstuvwxyz0123456789',
    'a Slack token'            => 'xo' . 'xb-' . '1234567890-abcdefghij',
    'an API secret key (sk-)'  => 's' . 'k-' . 'abcdefghijklmnopqrstuvwx',
);

is_deeply( [ sort { $a cmp $b } Lazysite::Aiforms::Secrets::classes() ], [ sort { $a cmp $b } keys %SHAPE ], 'the test covers every class the scan knows' );

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_put_form( $d, aif_bug_form() );
my $ctx = aif_ctx( $d, 'rita', groups => ['reporters'] );

sub base_fields { return { version => '0.17.13', error_text => 'it failed', summary => 'a summary' } }
sub base_agent { return { category => 'errors', area => 'x', text => 'my view' } }

subtest 'each shape is refused in a person\'s field and in the agent\'s, naming the field' => sub {
    for my $class ( sort keys %SHAPE ) {
        my $secret = $SHAPE{$class};
        my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => { %{ base_fields() }, error_text => "pasted: $secret ok" }, agent => base_agent() }, $ctx );
        ok( !$r->{ok}, "$class: refused in error_text" );
        is( $r->{fields}[0]{field},   'error_text', "$class: naming the field" );
        is( $r->{fields}[0]{problem}, 'credential', "$class: as a credential" );
        like( $r->{fields}[0]{say}, qr/\Q$class\E/, "$class: and saying which shape" );
        ok( index( join( '|', %{ $r->{fields}[0] }, $r->{error}, $r->{audit_detail} ), substr( $secret, 14, 8 ) ) < 0, "$class: the text is not in the answer" );
        $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => base_fields(), agent => { %{ base_agent() }, text => $secret } }, $ctx );
        ok( !$r->{ok} && $r->{fields}[0]{part} eq 'agent' && $r->{fields}[0]{field} eq 'text', "$class: refused in the agent part too" );
    }
    my @r = glob("$d/lazysite/aiforms/records/*");
    is( scalar @r, 0, 'nothing was stored' );
};

subtest 'ordinary prose about tokens and keys is not refused' => sub {
    my $prose = 'The token expired, so I pressed the key twice. My password manager and the API key page both loaded; '
        . 'sk is short for skip and AKIA is a word in a story. Authorization failed. Bearer of bad news: lzs_ is a prefix.';
    my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => { %{ base_fields() }, error_text => $prose }, agent => base_agent() }, $ctx );
    ok( $r->{ok}, 'stored' ) or diag explain $r;
};

subtest 'through the door: the refusal, the audit trail and the log hold none of it' => sub {
    my $secret = $SHAPE{'a GitHub token'};
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', { form => 'bug-report', fields => { %{ base_fields() }, error_text => $secret }, agent => base_agent() } );
    ok( !$r->{ok} && $r->{kind} eq 'invalid', 'refused over MCP' ) or diag explain $r;
    is( $r->{fields}[0]{field}, 'error_text', 'naming the field' );
    my $needle = substr( $secret, 4, 20 );
    my $all    = join "\n", aif_audit_lines($d), aif_error_log();
    ok( index( $all, $needle ) < 0, 'the audit trail and the error stream do not carry it' ) or diag $all;
    ok( index( join( '', %$r, map { %$_ } @{ $r->{fields} } ), $needle ) < 0, 'nor does the answer' );
    ok( ( grep { /\| rita \| aiforms_submit \|.*\| fail \|/ } aif_audit_lines($d) ), 'the refusal is audited' ) or diag join "\n", aif_audit_lines($d);
};

done_testing();
