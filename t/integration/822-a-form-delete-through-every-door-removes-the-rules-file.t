#!/usr/bin/perl
# SM1509 R1: the manager (a cookie caller), the control API's form-delete (a token)
# and MCP's delete_form each remove the form's rules file and an empty submissions
# file, keep a non-empty one and name it. One routine answers all three
# (Manager::Extensions::action_form_delete); this drives the real doors, as the
# gate decides who may reach each: manage_forms on the cookie and token doors, the
# same capability on the MCP grant (SM1509's SECURITY entry).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP     qw(encode_json decode_json);
use MIME::Base64 qw(encode_base64);
use File::Path   qw(make_path);
use TestHelper   qw(repo_root run_child);
use ManagerSession qw(new_site);

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/lazysite-manager-api.pl" ) unless -f "$root/lazysite-manager-api.pl";
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root, conf => "control_api_enabled: true\nmcp_enabled: true\n" );
my $d = $s->docroot;
make_path("$d/lazysite/forms/submissions");

my @ALL = qw(api ui mcp webdav manage_users manage_forms read_submissions delete_submissions);
my %CHAN = ( cku => 'ui', tku => 'api', mcu => 'mcp' );
for my $u ( sort keys %CHAN ) {
    $s->add_user( $u, "pw-$u-0123456789" );
    $s->grant( $u, "g-$u", [ $CHAN{$u}, 'manage_forms' ], \@ALL );
}
sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}
my %tok = map { $_ => ( uapi( { action => 'token', username => $_ } )->{token} // '' ) } qw(tku mcu);

sub api_token {
    my ( $action, $body ) = @_;
    my $raw = encode_json($body);
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL CONTENT_TYPE)};
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "tku:$tok{tku}", '' );
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{QUERY_STRING}       = "action=$action";
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $raw;
    my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => $raw )->{out};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out };
}

sub mcp_delete {
    my ($args) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => 'delete_form', arguments => $args } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $body;
    $ENV{HTTP_AUTHORIZATION} = "Bearer mcu:$tok{mcu}";
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $j = eval { decode_json( $jb // '' ) } || {};
    return { ok => 0, error => $j->{error}{message} } if $j->{error};
    return $j->{result}{structuredContent} || { ok => 0, error => 'no structured content' };
}

my %door = (
    manager => sub { my ($n) = @_; $s->call( 'cku', 'form-delete', body => { form => $n, confirm => $n } ) },
    api     => sub { my ($n) = @_; api_token( 'form-delete', { form => $n, confirm => $n } ) },
    mcp     => sub { my ($n) = @_; mcp_delete( { form => $n, confirm => $n } ) },
);

sub files {
    my ( $n, $submissions ) = @_;
    spit( "$d/lazysite/forms/$n.conf",  "targets:\n" );
    spit( "$d/lazysite/forms/$n.rules", '{"form":"' . $n . '","fields":[]}' );
    spit( "$d/lazysite/forms/submissions/$n.jsonl", $submissions );
    return;
}

for my $door ( sort keys %door ) {
    my $empty = "zz_${door}_empty";
    files( $empty, '' );
    my $r = $door{$door}->($empty);
    ok( $r->{ok}, "$door: the delete succeeds" ) or diag( encode_json($r) );
    ok( !-e "$d/lazysite/forms/$empty.conf",  "$door: the registration is gone" );
    ok( !-e "$d/lazysite/forms/$empty.rules", "$door: the rules file is gone" );
    ok( !-e "$d/lazysite/forms/submissions/$empty.jsonl", "$door: the empty submissions file is gone" );
    is_deeply(
        [ sort @{ $r->{removed_files} || [] } ],
        [ sort "lazysite/forms/$empty.conf", "lazysite/forms/$empty.rules",
            "lazysite/forms/submissions/$empty.jsonl" ],
        "$door: the answer lists every file removed"
    );

    my $kept = "zz_${door}_kept";
    files( $kept, "\n" );
    $r = $door{$door}->($kept);
    ok( $r->{ok}, "$door: a form whose submissions file is not empty still deletes" ) or diag( encode_json($r) );
    ok( !-e "$d/lazysite/forms/$kept.rules", "$door: its rules file is gone" );
    ok( -e "$d/lazysite/forms/submissions/$kept.jsonl", "$door: the non-empty submissions file is kept" );
    is( join( ',', map { $_->{file} } @{ $r->{kept} || [] } ),
        "lazysite/forms/submissions/$kept.jsonl", "$door: and named, with where it is" );
}

done_testing;
