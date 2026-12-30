#!/usr/bin/perl
# SM1679 (fourth pass): WebDAV refuses a link at the name it is about to create or write
# in the private store. The manager's writers (save, move, and acl-set, which moves a file
# into the store) took `-e` as false for a DANGLING link, treated the name as free and
# answered ok, replacing the link (a link that leads somewhere was replaced as well). They
# now refuse as WebDAV does, whether the link dangles or not, and nothing is written, moved
# or replaced. The same through MCP, which runs the same functions.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_child);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s = new_site( root => $root, conf => "control_api_enabled: true\nmcp_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my @ALL  = qw(ui manage_content webdav api mcp);
my $T    = JSON::PP::true;

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }

$s->add_user('ann');
$s->grant( 'ann', 'g-ann', [qw(ui manage_content api mcp)], \@ALL );

my $stub = "$d/users-stub.pl";
spit( $stub, join "\n",
    '#!/usr/bin/perl',
    'use strict; use warnings; use JSON::PP qw(encode_json);',
    'my $in = do { local $/; <STDIN> };',
    'print encode_json({ ok => 1, settings => { mcp => 1, manage_content => 1 } });',
    '' );
chmod 0755, $stub;
sub mcp_call {
    my ( $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call', params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{LAZYSITE_USERS_TOOL} = $stub;
    $ENV{HTTP_AUTHORIZATION}  = 'Bearer ann:lzs_tok';
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $r    = ( defined $jb && length $jb ) ? eval { decode_json($jb) }       : undef;
    my $sc   = $r && $r->{result}            ? $r->{result}{structuredContent} : undef;
    return { ok => ( $sc && $sc->{ok} && !$r->{result}{isError} ) ? 1 : 0, raw => $resp };
}

my $away = "$d/../away-$$";
make_path($away);
my %rule = ( owner => 'ann', draft => $T, read => ['ann'], write => ['ann'] );
spit( "$d/lazysite/auth/acls.json", encode_json( { 'pub/d.txt' => {%rule}, 'pub/l.txt' => {%rule}, 'pub/e.txt' => {} } ) );

sub fresh {
    unlink "$priv/pub/d.txt", "$priv/pub/l.txt", "$priv/pub/e.txt", "$d/pub/e.txt", "$d/pub/src.txt", "$away/new.txt", "$away/there.txt";
    make_path("$priv/pub");
    make_path("$d/pub");
    symlink( "$away/new.txt", "$priv/pub/d.txt" ) or die $!;      # dangling
    spit( "$away/there.txt", "THERE\n" );
    symlink( "$away/there.txt", "$priv/pub/l.txt" ) or die $!;    # leads somewhere
    spit( "$d/pub/src.txt", "SRC\n" );
    return;
}
sub intact {
    my ($what) = @_;
    ok( -l "$priv/pub/d.txt" && !-e "$away/new.txt", "$what: the dangling link is still a link and nothing was created behind it" );
    ok( -l "$priv/pub/l.txt" && slurp("$away/there.txt") eq "THERE\n", "$what: the other link is still a link and its target is unchanged" );
    return;
}

for my $name (qw(d.txt l.txt)) {
    my $kind = $name eq 'd.txt' ? 'dangling' : 'live';
    subtest "save onto a $kind link in the store" => sub {
        fresh();
        my $r = $s->call( 'ann', 'save', groups => 1, query => "action=save&path=pub/$name", body => { content => "NEW\n" } );
        ok( !$r->{ok}, 'the control API refuses' ) or diag( explain $r );
        like( $r->{error} // '', qr/link/, 'and names the link' );
        intact('control API');
        my $m = mcp_call( 'write_file', { path => "pub/$name", content => "NEW\n" } );
        ok( !$m->{ok}, 'MCP write_file refuses' ) or diag( $m->{raw} );
        intact('MCP');
    };
    subtest "move onto a $kind link in the store" => sub {
        fresh();
        my $r = $s->call( 'ann', 'move', groups => 1, query => "action=move&path=pub/src.txt&to=pub/$name", body => {} );
        ok( !$r->{ok},           'the control API refuses' ) or diag( explain $r );
        ok( -f "$d/pub/src.txt", 'the source is where it was' );
        intact('control API');
        my $m = mcp_call( 'move_file', { from => 'pub/src.txt', to => "pub/$name" } );
        ok( !$m->{ok} && -f "$d/pub/src.txt", 'MCP move_file refuses' ) or diag( $m->{raw} );
        intact('MCP');
    };
    subtest "copy onto a $kind link in the store" => sub {
        fresh();
        my $r = $s->call( 'ann', 'copy', groups => 1, query => "action=copy&path=pub/src.txt&to=pub/$name", body => {} );
        ok( !$r->{ok}, 'the control API refuses' ) or diag( explain $r );
        intact('control API');
        my $m = mcp_call( 'copy_file', { from => 'pub/src.txt', to => "pub/$name" } );
        ok( !$m->{ok}, 'MCP copy_file refuses' ) or diag( $m->{raw} );
        intact('MCP');
    };
}

subtest 'acl-set that would move a file into the store over a link' => sub {
    fresh();
    spit( "$d/pub/e.txt", "E-BYTES\n" );
    unlink "$priv/pub/e.txt";
    symlink( "$away/new.txt", "$priv/pub/e.txt" ) or die $!;
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/e.txt',
        body => { draft => $T, read => 'ann', write => 'ann' } );
    diag( explain $r ) if $r->{ok};
    ok( -f "$d/pub/e.txt" && slurp("$d/pub/e.txt") eq "E-BYTES\n", 'the file is still in the docroot, unchanged' );
    ok( -l "$priv/pub/e.txt" && !-e "$away/new.txt", 'the link in the store is a link and nothing was created behind it' );
    unlink "$priv/pub/e.txt";
};

done_testing;
