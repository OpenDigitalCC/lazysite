#!/usr/bin/perl
# SM1578 (slice 2): THE EXTENSION'S DIRECTORY IS NOT SERVED AND IS CLASSIFIED.
#
# What a person's AI reported lives in lazysite/aiforms/, and no URL reaches it:
# through the real processor, a request for a record, a form definition, the
# rate state and the directory itself is never answered with their contents,
# whether or not the extension is on. And the new files are classified, so a
# package builds: dist/config/classification.json covers the extension's
# descriptor, its payload and its manager page (the manifest builder, which lint
# 676 runs over the whole tree, refuses an unclassified file).
#
# Sabotage: put a record's text in a page under the docroot's public tree and the
# first subtest finds the marker in an answer - this fails; delete the
# extensions rule from classification.json and the second subtest fails.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_put_form aif_bug_form);
use TestHelper     qw(run_processor repo_root run_child);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();

my $d = aif_site();
make_path( "$d/lazysite/layouts/default", "$d/lazysite/aiforms/records", "$d/lazysite/aiforms/rate" );
open my $ly, '>', "$d/lazysite/layouts/default/layout.tt" or die $!;
print {$ly} '<html><body>[% content %]</body></html>';
close $ly;
aif_put_form( $d, aif_bug_form() );
my $MARK = 'ZEBRA-MARKER-5530';
my $id   = '20261217T101500Z-0123456789abcdef';
for my $f ( [ "$d/lazysite/aiforms/records/$id.json", qq({"id":"$id","fields":{"note":"$MARK"}}) ],
    [ "$d/lazysite/aiforms/rate/rita.json", qq({"submits":{"x":[1]},"note":"$MARK"}) ] )
{
    open my $fh, '>', $f->[0] or die $!;
    print {$fh} $f->[1];
    close $fh;
}
open my $fh, '>', "$d/lazysite/aiforms/forms/bug-report.json.bak" or die $!;
print {$fh} $MARK;
close $fh;

subtest 'no request reaches a record, a form, the rate state or the directory' => sub {
    for my $uri (
        "/lazysite/aiforms/records/$id.json", "/lazysite/aiforms/records/$id", '/lazysite/aiforms/rate/rita.json',
        '/lazysite/aiforms/forms/bug-report.json', '/lazysite/aiforms/forms/bug-report.json.bak', '/lazysite/aiforms/', '/lazysite/aiforms',
        "/lazysite/aiforms/records/..%2f..%2faiforms/records/$id.json", "/aiforms/records/$id.json"
        )
    {
        my $out = run_processor( $d, $uri );
        my ($status) = $out =~ /Status:\s*(\d+)/;
        ok( ( $status // 200 ) != 200 || $out !~ /\Q$MARK\E|"fields"|"name":"bug-report"/, "$uri: none of it is served" )
            or diag substr( $out, 0, 300 );
        ( my $rest = $out ) =~ s/\Q$uri\E//g; # the 404 page names the path that was asked for
        unlike( $rest, qr/\Q$MARK\E|\Q$id\E/, "$uri: and nothing of a record is in the answer" );
    }
};

subtest 'the files are classified, so a package builds' => sub {
    my $r = run_child( [ $^X, "$root/tools/build-manifest.pl", '--staged', $root, '--out', "$d/m.json" ], stderr => 'merge' );
    is( $r->{status}, 0, 'the manifest builds: every file of the tree, the new ones too, is classified' ) or diag $r->{out};
    ok( -s "$d/m.json", 'and it wrote a manifest' );
    open my $m, '<', "$d/m.json" or die $!;
    local $/;
    my $json = <$m>;
    close $m;
    like( $json, qr{extensions/aiforms\.pl}, 'which carries the descriptor' );
    like( $json, qr{extensions/aiforms/lib/Lazysite/Aiforms/Store\.pm}, 'and the payload' );
    like( $json, qr{extensions/aiforms/manager/forms\.md}, 'and the manager page' );
};

subtest 'the installer is told to create the extension\'s directories' => sub {
    require JSON::PP;
    open my $c, '<', "$root/dist/config/classification.json" or die $!;
    local $/;
    my $cfg = JSON::PP::decode_json( scalar <$c> );
    close $c;
    my %have = map { $_->{path} => $_ } @{ $cfg->{install_dirs} };
    for my $dir (qw(aiforms aiforms/lib aiforms/lib/Lazysite aiforms/lib/Lazysite/Aiforms aiforms/manager)) {
        my $e = $have{"{DOCROOT}/../extensions/$dir"};
        ok( $e, "extensions/$dir is an install directory" );
        is( $e->{mode}, '0755', "and is code, read-only (0755)" ) if $e;
    }
};

done_testing();
