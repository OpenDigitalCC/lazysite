#!/usr/bin/perl
# SM1685: every shipped web server template that guards the engine tree
# (`<docroot>/lazysite/`) answers 404 for it, not 403.
#
# THE FINDING. On a Hestia host the nginx proxy template and the Apache web
# templates refused the tree themselves (`deny all`, `Require all denied`), so a
# request for it never reached the engine's front door and got a 403, where the
# front door's own answer (SM1638) is a 404. The owner ruled on 29 December 2026
# that the templates answer 404 for the tree in every spelling, as the front door
# does.
#
# WHAT THIS PINS, by text (no web server is started here; t/lint/34 parses the
# nginx configs with `nginx -t`, t/integration/42 asks a running nginx):
#
#   nginx   the `location ^~ /lazysite/` block holds `return 404;` and no
#           `deny all`, and an exact `location = /lazysite` block holds
#           `return 404;` too (the bare name is not matched by the prefix);
#   Apache  a `RewriteRule ^/+lazysite(?:/|$) - [R=404,L]` stands after the
#           first `RewriteEngine On` and before every other RewriteRule, so no
#           rule that routes elsewhere can claim the tree first. The
#           `<Location /lazysite/>` deny stays, behind it.
#
# The files are found by what they contain, so a template added later that
# guards the tree is held to the same rule without anybody editing this list.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my @files = sort grep { -f $_ } (
    glob("$root/installers/hestia/*.tpl"),
    glob("$root/installers/hestia/*.stpl"),
    glob("$root/installers/apache/*"),
    glob("$root/installers/nginx/*"),
    glob("$root/installers/docker/nginx.conf"),
    glob("$root/installers/docker/front.conf.example"),
);

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

# The file without its comment lines, so a comment that names a directive is not one.
sub code_of { my ($t) = @_; return join '', grep { !/^\s*#/ } split /^/m, $t }

my ( @nginx, @apache );
for my $f (@files) {
    my $code = code_of( slurp($f) );
    push @nginx,  $f if $code =~ m{location\s+\^~\s+/lazysite/\s*\{};
    push @apache, $f if $code =~ m{<Location\s+/lazysite/>};
}

cmp_ok( scalar @nginx,  '>=', 4, 'the canary: found the nginx templates that guard the engine tree' );
cmp_ok( scalar @apache, '>=', 10, 'the canary: found the Apache templates that guard the engine tree' );

sub short { my ($f) = @_; $f =~ s{\A\Q$root/\E}{}; return $f }

for my $f (@nginx) {
    my $code = code_of( slurp($f) );
    my ($block) = $code =~ m{location\s+\^~\s+/lazysite/\s*\{([^{}]*)\}};
    subtest short($f) . ' (nginx)' => sub {
        like( $block // '', qr/\breturn\s+404\s*;/, 'the guard of the tree answers 404' );
        unlike( $block // '', qr/\bdeny\s+all\b/, 'and does not deny with a 403' );
        my ($bare) = $code =~ m{location\s+=\s+/lazysite\s*\{([^{}]*)\}};
        like( $bare // '', qr/\breturn\s+404\s*;/, 'the bare name /lazysite answers 404 as well' );
    };
}

my $RULE = qr{^[ \t]*RewriteRule[ \t]+\^/\+lazysite\(\?:/\|\$\)[ \t]+-[ \t]+\[R=404,L\][ \t]*$}m;
for my $f (@apache) {
    my $code = code_of( slurp($f) );
    subtest short($f) . ' (Apache)' => sub {
        my $at = $code =~ $RULE ? $-[0] : -1;
        cmp_ok( $at, '>=', 0, 'a RewriteRule answers 404 for /lazysite and /lazysite/...' );
        my $engine = index( $code, 'RewriteEngine On' );
        cmp_ok( $engine, '>=', 0, 'the file turns the rewrite engine on' );
        cmp_ok( $at, '>', $engine, 'the rule stands after RewriteEngine On' ) if $at >= 0 && $engine >= 0;
        my $first = -1;
        while ( $code =~ /^[ \t]*RewriteRule[ \t]/mg ) { $first = $-[0]; last }
        is( $at, $first, 'and it is the first RewriteRule of the file, ahead of every rule that routes elsewhere' )
            if $at >= 0;
        like( $code, qr{<Location\s+/lazysite/>\s*Require all denied\s*</Location>},
            'the Location deny stays as the second layer' );
    };
}

# --- the documents that show an operator how to write the guard --------------
#
# An operator who wires a web server by hand copies these. They show the 404 form; a 403-style
# guard of the engine tree (nginx `deny all`, Caddy `respond ... 403`, Apache `Require all
# denied`, a `/lazysite/*` -> 403 line) is what they must not teach. lighttpd's `url.access-deny`
# is the one form this guide has no 404 for: it is allowed only where the text says that server
# answers 403 there.
for my $rel (qw(docs/reference/webserver-wiring.md docs/FEATURES.md)) {
    my $text = slurp("$root/$rel");
    my @lines = split /\n/, $text;
    my @bad;
    for my $i ( 0 .. $#lines ) {
        my $l = $lines[$i];
        if (   $l =~ m!location\s+(?:\^~\s+)?/lazysite/?\s*[{][^}]*\bdeny\s+all\b!
            || $l =~ m!respond\s+/lazysite\S*\s+403\b!
            || $l =~ m!/lazysite/\*.{0,12}(?:\xe2\x86\x92|->)\s*403\b!
            || $l =~ m!<Location\s+/lazysite/?>.*Require all denied! )
        {
            push @bad, "$rel line " . ( $i + 1 ) . ": $l";
        }
        if ( $l =~ m{/lazysite/.*url\.access-deny} ) {
            my $near = join "\n", @lines[ ( $i > 5 ? $i - 5 : 0 ) .. $i ];
            push @bad, "$rel line " . ( $i + 1 ) . ": a lighttpd guard of the tree that does not say the server answers 403" unless $near =~ /answers 403/;
        }
    }
    is_deeply( \@bad, [], "$rel teaches no 403-style guard of the engine tree" ) or diag join "\n", @bad;
    like( $text, qr{location\s+\^~\s+/lazysite/\s*\{\s*return 404;\s*\}}, "$rel" . ' shows the nginx guard as return 404' ) if $rel =~ /wiring/;
    like( $text, qr{respond\s+/lazysite/\*\s+404}, "$rel" . ' shows the Caddy guard as respond 404' ) if $rel =~ /wiring/;
}

done_testing();
