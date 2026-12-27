#!/usr/bin/perl
# SM1665 item 3: the source alternate `<page>.md` returns the page's date and
# author beside its title and subtitle.
#
# `llms.txt` shows a page's date and author (SM1665) and links to `<page>.md`.
# The alternate built its front matter from an allowlist of three keys (SM825),
# so a reader that followed the link lost both. RULED 27 December 2026: `date`
# and `author` join the allowlist; every other key stays withheld.
#
# Driven through the real request path, on the rig t/unit/processor/81 uses.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_minimal_site site_tempdir run_processor);

my $d = site_tempdir();    # lint 118: not a bare tempdir
setup_minimal_site($d);
make_path("$d/lazysite/auth");
open my $af, '>', "$d/lazysite/auth/acls.json" or die $!;
print {$af} "{}\n";
close $af;

sub put {
    my ( $rel, $body ) = @_;
    open my $fh, '>:utf8', "$d/$rel" or die "$rel: $!";
    print {$fh} $body;
    close $fh;
}

sub body_of {
    my $r = run_processor( $d, $_[0] ) // '';
    $r =~ s/\A.*?\r?\n\r?\n//s;
    return $r;
}

put( 'post.md', <<'MD' );
---
title: A post
subtitle: Its subtitle
date: 2026-12-24
author: Ada "the first" Lovelace
auth: none
author_email: SECRET-ADDRESS
date_internal: SECRET-DATE
editor: SECRET-EDITOR
---

THE-PROSE
MD

subtest 'date and author travel, quoted, in the declared order' => sub {
    my $b = body_of('/post.md');
    like( $b, qr/THE-PROSE/, 'the alternate is served' );
    like( $b, qr/^date: "2026-12-24"$/m, 'date' );
    like( $b, qr/^author: "Ada \\"the first\\" Lovelace"$/m,
        'author, with its quotes escaped' );
    my @order = $b =~ /^([a-z_]+):/mg;
    is_deeply( \@order, [qw(title subtitle date author)],
        'title, subtitle, date, author and nothing else' );
};

subtest 'a key that only begins with date or author is withheld' => sub {
    my $b = body_of('/post.md');
    unlike( $b, qr/SECRET-ADDRESS|author_email/, 'author_email' );
    unlike( $b, qr/SECRET-DATE|date_internal/,   'date_internal' );
    unlike( $b, qr/SECRET-EDITOR|^editor:/m,     'a custom key' );
    unlike( $b, qr/^auth:/m,                     'auth' );
};

subtest 'a directive in an author does not travel as one' => sub {
    put( 'tt.md', "---\ntitle: T\nauthor: By [% client_ip %] someone\n---\n\nProse.\n" );
    my $b = body_of('/tt.md');
    like( $b, qr/^author: "/m, 'the author line is there' );
    unlike( $b, qr/\[%|%\]/, 'with no directive in it' );
};

subtest 'a page with neither gains neither' => sub {
    put( 'plain.md', "---\ntitle: Plain\n---\n\nProse.\n" );
    my $b = body_of('/plain.md');
    like( $b, qr/^title: "Plain"$/m, 'title' );
    unlike( $b, qr/^(?:date|author):/m, 'no date or author line' );
};

subtest 'a date or author written as a block is not read' => sub {
    put( 'block.md', "---\ntitle: Block\nauthor:\n  - SECRET-LIST-ITEM\n---\n\nProse.\n" );
    my $b = body_of('/block.md');
    unlike( $b, qr/SECRET-LIST-ITEM|^author:/m, 'a block value is left out' );

    # `author: |` has the block's marker on the key's own line. The marker is
    # not the value, so the key is left out, where it travelled as "|".
    put( 'scalar.md',
        "---\ntitle: Scalar\nauthor: |\n  SECRET-BODY\ndate: >-\n  SECRET-DATE\nsubtitle: |2+\n  SECRET-SUB\n---\n\nProse.\n" );
    my $s = body_of('/scalar.md');
    like( $s, qr/^title: "Scalar"$/m, 'the one-line title travels' );
    unlike( $s, qr/^(?:author|date|subtitle):/m, 'a key whose value is a block marker is left out' );
    unlike( $s, qr/SECRET-(?:BODY|DATE|SUB)/, 'and so is the block' );
};

done_testing();
