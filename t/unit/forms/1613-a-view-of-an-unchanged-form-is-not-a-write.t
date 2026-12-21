#!/usr/bin/perl
# SM1613: A PAGE VIEW IS NOT A WRITE. `_write_form_rules` used to rewrite
# lazysite/forms/NAME.rules on every render of a :::form block. It now compares
# the bytes it would write with the file's and writes only on a difference, by an
# atomic temp-and-rename at mode 0640. The rules file also records `page`, the
# docroot-relative source it was rendered from, which `lazysite check` reads.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(load_processor setup_minimal_site site_tempdir);

my $d = site_tempdir();
setup_minimal_site($d);
make_path("$d/lazysite/forms");
sub spit { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} $_[1]; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $t = <$fh>; close $fh; return $t }

load_processor($d);

# A form with no delivery target: no lazysite/forms/partner.conf.
my $page = sub { "---\ntitle: P\nform: partner\n---\n\nHi.\n\n:::form\n$_[0]:::\n" };
spit( "$d/p.md", $page->( "name | Name | required max:40\n" ) );

sub view {
    my $h = main::process_md( "$d/p.md", "$d/p.html", ( stat "$d/p.md" )[9], {} );
    return ref $h eq 'ARRAY' ? $h->[0] : $h;
}

my $rules = "$d/lazysite/forms/partner.rules";
like( view(), qr/name="_form"/i, 'the page renders its form' );
ok( -f $rules, 'the first view writes the rules file' );
my $doc = JSON::PP::decode_json( slurp($rules) );
is( $doc->{page}, 'p.md', 'the file records the page it was rendered from' );
is( sprintf( '%04o', ( stat $rules )[2] & 07777 ), '0640', 'the new file is 0640' );

# Age the file, then view again: an unchanged view neither rewrites nor renames it.
my $past = time() - 86400;
utime $past, $past, $rules or die "utime: $!";
my ( $ino, $mtime, $bytes ) = ( ( stat $rules )[1], ( stat $rules )[9], slurp($rules) );
view() for 1 .. 3;
my @st = stat $rules;
is( $st[1], $ino,   'three more views: the inode is unchanged (no rename)' );
is( $st[9], $mtime, 'and the mtime is unchanged (no write)' ) or diag("mtime $st[9] vs $mtime");
is( slurp($rules), $bytes, 'and the bytes are the same' );
my @tmp = glob("$d/lazysite/forms/partner.rules.*");
is( scalar @tmp, 0, 'no temp file is left behind' );

# A changed form is written, atomically, still 0640.
chmod 0600, $rules;
spit( "$d/p.md", $page->( "name | Name | required max:40\nphone | Phone | max:20\n" ) );
view();
my @st2 = stat $rules;
isnt( $st2[1], $ino, 'a changed form is written by rename (new inode)' );
cmp_ok( $st2[9], '>', $mtime, 'and the mtime moves' );
is( sprintf( '%04o', $st2[2] & 07777 ), '0640', 'the rewritten file is 0640' );
is( scalar @{ JSON::PP::decode_json( slurp($rules) )->{fields} }, 2, 'and holds both fields' );

# A content_root site: the page is recorded relative to the root it was read from,
# and the root is named.
make_path("$d/content");
spit( "$d/content/c.md", "---\ntitle: C\nform: croot-form\n---\n\nHi.\n\n:::form\nname | Name\n:::\n" );
{
    local $main::REQUEST_CROOT = "$d/content";
    main::process_md( "$d/content/c.md", "$d/content/c.html", ( stat "$d/content/c.md" )[9], {} );
}
my $cdoc = JSON::PP::decode_json( slurp("$d/lazysite/forms/croot-form.rules") );
is( $cdoc->{page},      'c.md',    'a content_root page is recorded relative to its root' );
is( $cdoc->{page_root}, 'content', 'and the root is recorded' );
ok( !exists $doc->{page_root}, 'a docroot page records no page_root' );

done_testing();
