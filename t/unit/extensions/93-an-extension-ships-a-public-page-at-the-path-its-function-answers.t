#!/usr/bin/perl
# SM1587: AN EXTENSION SHIPS A PUBLIC PAGE AT THE PATH ITS OWN FUNCTION ANSWERS.
#
# `hooks.site_pages` - { page, path } - names a page in the extension's payload
# (pages/<name>.md) and a function that answers the site path it is served at.
# Through a real index and the real processor, as a child:
#
#   * the page is served at the path the function answers, from the payload,
#     while the extension is on (T1);
#   * with the extension off in the conf, or at a path it does not answer, the
#     path is a 404 (T2);
#   * the site's own page at the path wins, a .md or a .url (T3);
#   * the path follows the function: a new answer serves the new path and the
#     old path is a 404 (T4);
#   * a path the engine owns, or a malformed one, serves nothing from the
#     extension; a page that is not a file in the payload is refused at the
#     build (T5);
#   * the page's render is never kept (the source at a path is whatever the
#     function answers now), so none is served once the extension is off (T6);
#   * two extensions that answer one path: the first by id serves (T7);
#   * the new code names no extension (T8), and `site_pages` is live while
#     `system_pages` stays reserved (T9).
#
# Sabotage: the block in lazysite-processor.pl run without its -f guards and T3
# fails; _site_page_base without its owned-path refusal and T5 fails; the block
# without its LAZYSITE_NOCACHE line and T6 and T7 fail; the enabled list ignored
# in _extension_entries AND in call_hook and T2 and T6 fail (either alone is
# held by the other: the call's own check is the second defence).
use strict;
use warnings;
use Test::More;
use File::Find     ();
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir index_extensions run_processor);
use Lazysite::Extensions::Hooks ();
use Lazysite::Extensions::Owns  ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub slurp { my ($p) = @_; open my $fh, '<', $p or die "$p: $!"; local $/; my $c = <$fh>; close $fh; return $c }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

sub status_of { my ($o) = @_; my ($s) = $o =~ /Status:\s*(\d+)/; return $s // 200 }

my $CONF = "site_name: T\nlayout: default\n";
my $N    = 0;

# One extension, `$id`, with a page and a function that answers the path held in
# lazysite/<id>-path.txt (nothing when the file is absent). Returns the module.
sub add_extension {
    my ( $d, $id, $body ) = @_;
    my $base = dirname($d);
    my $M    = 'SitePages' . ++$N;
    make_path( "$base/extensions/$id/pages", "$base/extensions/$id/lib" );
    write_extension( "$base/extensions/$id.pl", {
            id => $id, name => $id, contract => 1,
            owns => { hooks => { site_pages => [ { page => 'hello.md', path => "${M}::where" } ] } } } );
    spit( "$base/extensions/$id/lib/$M.pm",
        "package $M;\nsub where {\n    my (\$ctx) = \@_;\n    open my \$fh, '<', \"\$ctx->{lazysite_dir}/$id-path.txt\" or return;\n"
            . "    my \$p = <\$fh>;\n    chomp \$p;\n    return \$p;\n}\n1;\n" );
    spit( "$base/extensions/$id/pages/hello.md", "---\ntitle: Hello\nauth: none\nsearch: false\n---\n\n<p>$body</p>\n" );
    return $M;
}

sub fixture {
    my (@ids) = @_;
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/layouts/default" );
    spit( "$d/lazysite/layouts/default/layout.tt", '<html><body>[% content %]</body></html>' );
    add_extension( $d, $_, uc($_) . '-PAGE-BODY' ) for @ids;
    set_conf( $d, @ids );
    return ( $base, $d );
}

sub set_conf {
    my ( $d, @on ) = @_;
    spit( "$d/lazysite/lazysite.conf", $CONF . ( @on ? "extensions:\n" . join( '', map {"  - extensions/$_.pl\n"} @on ) : '' ) );
    return;
}

sub answer { my ( $d, $id, $path ) = @_; spit( "$d/lazysite/$id-path.txt", "$path\n" ); return }

subtest 'T1 the page is served at the path the function answers, from the payload' => sub {
    my ( $base, $d ) = fixture('probe');
    my $r = index_extensions($d);
    ok( $r->{ok} && grep( { $_ eq 'probe' } @{ $r->{indexed} } ), 'the declaration is indexed' ) or diag explain $r;
    is( Lazysite::Extensions::Hooks::read_index("$d/lazysite")->{extensions}{probe}{payload}, "$base/extensions/probe",
        'with its payload' );
    answer( $d, 'probe', '/hello-there' );
    my $out = run_processor( $d, '/hello-there' );
    is( status_of($out), 200, 'answered 200' ) or diag( substr( $out, 0, 400 ) );
    like( $out, qr/PROBE-PAGE-BODY/, 'the payload\'s page' );
    ok( !-e "$d/hello-there.md" && !-e "$d/hello-there.html", 'and nothing is written into the content root' );
};

subtest 'T2 off in the conf, or a path it does not answer: 404' => sub {
    my ( $base, $d ) = fixture('probe');
    index_extensions($d);
    answer( $d, 'probe', '/hello-there' );
    is( status_of( run_processor( $d, '/another' ) ), 404, 'a path the function does not answer: 404' );
    unlink "$d/lazysite/probe-path.txt";
    is( status_of( run_processor( $d, '/hello-there' ) ), 404, 'a function that answers nothing: no page' );
    answer( $d, 'probe', '/hello-there' );
    set_conf($d);
    my $out = run_processor( $d, '/hello-there' );
    is( status_of($out), 404, 'the extension off in the conf: 404, whatever the index says' );
    unlike( $out, qr/PROBE-PAGE-BODY/, '...and nothing of it' );
};

subtest 'T3 a page of the site\'s own at the path wins' => sub {
    my ( $base, $d ) = fixture('probe');
    index_extensions($d);
    answer( $d, 'probe', '/hello-there' );
    spit( "$d/hello-there.md", "---\ntitle: Mine\nauth: none\n---\n\nSITE-OWN-BODY\n" );
    my $out = run_processor( $d, '/hello-there' );
    like( $out, qr/SITE-OWN-BODY/, 'the site\'s .md is served' );
    unlike( $out, qr/PROBE-PAGE-BODY/, '...and not the extension\'s' );
    unlink "$d/hello-there.md";
    spit( "$d/hello-there.url", "https://example.invalid/elsewhere\n" );
    $out = run_processor( $d, '/hello-there' );
    unlike( $out, qr/PROBE-PAGE-BODY/, 'a .url page of the site\'s wins as well' );
    unlink "$d/hello-there.url";
    like( run_processor( $d, '/hello-there' ), qr/PROBE-PAGE-BODY/, 'with neither, the extension\'s page again' );
};

subtest 'T4 the path follows the function' => sub {
    my ( $base, $d ) = fixture('probe');
    index_extensions($d);
    answer( $d, 'probe', '/hello-there' );
    like( run_processor( $d, '/hello-there' ), qr/PROBE-PAGE-BODY/, 'served at the first answer' );
    answer( $d, 'probe', '/shop/hello' );
    my $out = run_processor( $d, '/shop/hello' );
    like( $out, qr/PROBE-PAGE-BODY/, 'a new answer, with a folder, serves the new path at once' );
    $out = run_processor( $d, '/hello-there' );
    is( status_of($out), 404, 'the old path is a 404' );
    unlike( $out, qr/PROBE-PAGE-BODY/, '...and shows nothing of the page' );
};

subtest 'T5 a path the engine owns or a malformed one serves nothing; a page not in the payload is refused' => sub {
    my ( $base, $d ) = fixture('probe');
    index_extensions($d);
    for my $path ( '/login', '/404', '/docs/start', '/docs', '/assets/x', '/cgi-bin/x', '/manager', '/manager/x', '/lazysite/x',
        '/index', '/', '/a.b', '/a//b', '/a/', '/pay me', '/../x', 'hello', '/a?b=c', '/a#b' )
    {
        answer( $d, 'probe', $path );
        for my $req ( grep { length } ( $path =~ m{\A/} && $path !~ /[ ?#]/ ? $path : '/hello-there' ) ) {
            my $out = run_processor( $d, $req );
            unlike( $out, qr/PROBE-PAGE-BODY/, "answering '$path' serves nothing of the extension at '$req'" );
        }
    }
    answer( $d, 'probe', '/hello-there' );
    like( run_processor( $d, '/hello-there' ), qr/PROBE-PAGE-BODY/, 'a plain path is served (the control)' );

    my @bad = map { $_->{error} } Lazysite::Extensions::Hooks::validate_hooks( 'probe',
        { site_pages => [ { page => '../x.md', path => 'Probe::where' } ] } );
    ok( ( grep {/page must be a page's file name/} @bad ), 'a path is not a page' ) or diag explain \@bad;
    @bad = map { $_->{error} } Lazysite::Extensions::Hooks::validate_hooks( 'probe', { site_pages => [ { page => 'a.md' } ] } );
    ok( ( grep {/must carry 'path'/} @bad ), 'a declaration without its function' ) or diag explain \@bad;
    @bad = map { $_->{error} } Lazysite::Extensions::Hooks::validate_hooks( 'probe',
        { site_pages => [ { page => 'a.md', path => 'not a function' } ] } );
    ok( ( grep {/names no function/} @bad ), 'a path that is not a function name' ) or diag explain \@bad;
    my ( undef, @why ) = Lazysite::Extensions::Hooks::check_payload_files( 'probe', "$base/extensions/probe.pl",
        { site_pages => [ { page => 'absent.md', path => 'Probe::where' } ] } );
    like( ( $why[0] || {} )->{error} // '', qr/site page pages\/absent\.md is not a file/, 'a page not in the payload' );
    symlink( "$base/extensions/probe/pages/hello.md", "$base/extensions/probe/pages/link.md" ) or die $!;
    ( undef, @why ) = Lazysite::Extensions::Hooks::check_payload_files( 'probe', "$base/extensions/probe.pl",
        { site_pages => [ { page => 'link.md', path => 'Probe::where' } ] } );
    like( ( $why[0] || {} )->{error} // '', qr/site page pages\/link\.md is not a file/, 'a link is not a file in the payload' );
};

subtest 'T6 a render is never kept, so none is served once the extension is off' => sub {
    my ( $base, $d ) = fixture('probe');
    index_extensions($d);
    answer( $d, 'probe', '/hello-there' );
    like( run_processor( $d, '/hello-there' ), qr/PROBE-PAGE-BODY/, 'rendered while on' );
    like( run_processor( $d, '/hello-there' ), qr/PROBE-PAGE-BODY/, 'and again' );
    my @kept;
    File::Find::find( { wanted => sub { push @kept, $File::Find::name if /\Ahello-there\.html\z/ }, no_chdir => 0 }, $d, $base );
    is_deeply( \@kept, [], 'no render of the page is kept anywhere' );
    set_conf($d);
    my $out = run_processor( $d, '/hello-there' );
    is( status_of($out), 404, 'off: 404' );
    unlike( $out, qr/PROBE-PAGE-BODY/, '...and not from the cached render' );
};

subtest 'T7 two extensions that answer one path: the first by id serves' => sub {
    my ( $base, $d ) = fixture( 'beta', 'alpha' );
    index_extensions($d);
    answer( $d, 'beta',  '/hello-there' );
    answer( $d, 'alpha', '/hello-there' );
    my $out = run_processor( $d, '/hello-there' );
    like( $out, qr/ALPHA-PAGE-BODY/, 'alpha serves' );
    unlike( $out, qr/BETA-PAGE-BODY/, '...and beta does not' );
    answer( $d, 'alpha', '/other' );
    like( run_processor( $d, '/hello-there' ), qr/BETA-PAGE-BODY/, 'when alpha answers elsewhere, beta\'s page is served' );
};

subtest 'T8 the code this adds to core names no extension' => sub {
    my $root = "$FindBin::Bin/../../..";
    my $proc = slurp("$root/lazysite-processor/extensions.pm");
    my ($mine) = $proc =~ /(sub _extension_site_page \{.*?)^# THE ONE DOOR TO AN EXTENSION'S OWN CODE/ms;
    ok( defined $mine && length $mine, 'the processor\'s site-page code is found' );
    my $hooks = slurp("$root/lib/Lazysite/Extensions/Hooks.pm");
    my ($decl)  = $hooks =~ /(site_pages => \{.*?\n)\n/s;
    my ($check) = $hooks =~ /(sub _check_site_pages \{.*?\n\}\n)/s;
    my $script = slurp("$root/lazysite-processor.pl");
    my ($blk) = $script =~ /(SM1587: then a public page.*?_extension_site_page\( \$base.*?\n)/s;
    for my $t ( [ processor => $mine ], [ declaration => $decl ], [ check => $check ], [ script => $blk ] ) {
        ok( defined $t->[1] && length $t->[1], "the $t->[0] text is found" );
        unlike( $t->[1] // '', qr/payment|odoo|pay_page|\bpay\b|stripe/i, "the $t->[0] names no extension nor anything of payments" );
    }
};

subtest 'T9 site_pages is live and system_pages stays reserved' => sub {
    ok( $Lazysite::Extensions::Hooks::KINDS{site_pages}{live}, 'site_pages is live' );
    ok( !$Lazysite::Extensions::Hooks::KINDS{system_pages}{live}, 'system_pages is not' );
    my @bad = map { $_->{error} } Lazysite::Extensions::Hooks::validate_hooks( 'probe',
        { system_pages => [ { page => 'a.md' } ] } );
    ok( ( grep {/not built in this engine yet/} @bad ), 'a declaration of system_pages is still refused' ) or diag explain \@bad;
};

done_testing;
