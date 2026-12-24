#!/usr/bin/perl
# SM1645: the robots extension (extensions/robots.pl) writes robots.txt from the
# site's position on AI readers.
#
# Driven as the manager drives an extension: a child process, `--action <id>
# --docroot DIR`, JSON on stdout (run_child, as t/unit/extensions/04 does), and
# then through the manager's own seam (action_extension_enable / _save /
# _disable / _action) so the hooks - on_enable, on_save, on_disable - are shown to
# reach the file.
#
# What is held:
#   - the descriptor: a contract unit, two boolean settings and no third, the note,
#     the hooks, the one read, the choices;
#   - the default file, and each of the four settings;
#   - an operator's lines before and after the block survive, byte for byte,
#     including a file with no final newline and one with CRLF line ends;
#   - a hand-written file (no block; two blocks; a BEGIN with no END) is not changed
#     by enable or save, and status says why; each `adopt` choice;
#   - disable removes only the block and deletes a file left with nothing;
#   - two content roots; a symlink, a directory and a root outside the docroot are
#     refused for that root and the others are written; the file is replaced by rename;
#   - nothing from a request reaches the file; a crawler name that holds a line
#     break, a #, a : or a space fails the list test;
#   - the off extension touches nothing, and a save while it is off writes nothing.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(decode_json);
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(run_child site_tempdir);

my $ROOT      = "$FindBin::Bin/../../..";
my $EXTENSION = "$ROOT/extensions/robots.pl";
ok( -f $EXTENSION, 'the robots extension is present' );

use lib "$FindBin::Bin/../../../extensions/robots/lib";
require Lazysite::Robots;
require Lazysite::Robots::Crawlers;

sub t_spit {
    my ( $f, $c ) = @_;
    open my $fh, '>:raw', $f or die "$f: $!";
    print {$fh} $c;
    close $fh;
}

sub t_slurp {
    open my $fh, '<:raw', $_[0] or return undef;
    local $/;
    my $c = <$fh>;
    close $fh;
    return $c;
}

# The extension as the manager runs it: a child process, JSON on stdout.
sub ext {
    my (@args) = @_;
    my $out = run_child( [ $^X, $EXTENSION, @args ], stderr => 'inherit' )->{out};
    my $r = eval { decode_json($out) };
    return $r // { ok => 0, error => 'no JSON output: ' . ( $out // '' ) };
}

sub act {
    my ( $action, $d, @more ) = @_;
    return ext( '--action', $action, @more, '--docroot', $d );
}

# A site: its conf (the extension on, unless said), a sitemap template, a summary
# template, and an address written out in full.
sub mksite {
    my (%o) = @_;
    my $d = site_tempdir();
    make_path( "$d/lazysite/templates/registries", "$d/lazysite/robots" );
    my $ext = $o{off} ? '' : "extensions:\n  - extensions/robots.pl\n";
    my $url = exists $o{site_url} ? $o{site_url} : 'https://example.org';
    t_spit( "$d/lazysite/lazysite.conf",
        "site_name: T\n" . ( defined $url ? "site_url: $url\n" : '' ) . ( $o{conf} // '' ) . $ext );
    t_spit( "$d/lazysite/templates/registries/sitemap.xml.tt", "x\n" ) unless $o{no_sitemap};
    t_spit( "$d/lazysite/templates/registries/llms.txt.tt",    "x\n" ) unless $o{no_llms};
    t_spit( "$d/lazysite/robots/robots.conf", $o{settings} ) if defined $o{settings};
    t_spit( "$d/index.md", "home\n" );
    return $d;
}

sub names { my ($class) = @_; return map { $_->{name} } grep { $_->{class} eq $class } Lazysite::Robots::Crawlers::list() }

my $BEGIN = '# BEGIN lazysite robots';
my $END   = '# END lazysite robots';

# --- the descriptor -------------------------------------------------------------
{
    my $desc = ext('--describe');
    is( $desc->{id},       'robots', 'describe: id' );
    is( $desc->{contract}, 1,        'describe: a contract unit (off until an operator enables it)' );
    is_deeply( $desc->{owns}{storage}, ['lazysite/robots/'], 'describe: it owns lazysite/robots/ and nothing else' );
    is( $desc->{config_file}, 'lazysite/robots/robots.conf', 'describe: the config file' );
    my @keys = map { $_->{key} } @{ $desc->{config_schema} };
    is_deeply( \@keys, [qw(allow_training allow_agents)], 'describe: two settings only - no third class' );
    my %f = map { $_->{key} => $_ } @{ $desc->{config_schema} };
    is( $f{allow_training}{type},    'boolean', 'allow_training is a boolean' );
    is( $f{allow_training}{default}, 'false',   'allow_training defaults to false' );
    is( $f{allow_agents}{type},      'boolean', 'allow_agents is a boolean' );
    is( $f{allow_agents}{default},   'true',    'allow_agents defaults to true' );
    for my $k (@keys) {
        like( $f{$k}{note}, qr/robots\.txt only/,   "$k: the note says the setting governs robots.txt only" );
        like( $f{$k}{note}, qr/request/,            "$k: and that robots.txt is a request" );
        like( $f{$k}{note}, qr/several vendors say their agent fetcher may not/, "$k: and that agent fetchers may not follow it" );
    }
    my %a = map { $_->{id} => $_ } @{ $desc->{actions} };
    ok( $a{status}{read}, 'status is a declared read (it answers while the extension is off)' );
    is( $a{status}{run}, 'action', 'status runs in action mode' );
    is_deeply( [ map { $_->{id} } @{ $a{adopt}{choices} } ], [qw(add replace leave)], 'adopt has the choices add, replace, leave' );
    is( $desc->{on_enable},  'write',  'on_enable writes' );
    is( $desc->{on_save},    'write',  'on_save writes' );
    is( $desc->{on_disable}, 'remove', 'on_disable removes the block' );
    like( $desc->{description}, qr/document root/, 'the description says the files are in the document root' );
    my %setting = map { $_->{setting} => 1 } Lazysite::Robots::Crawlers::classes();
    is_deeply( [ sort keys %setting ], [ sort @keys ], 'the class table and the descriptor name the same settings' );
}

# --- the default file ----------------------------------------------------------------
{
    my $d = mksite();
    ok( !-e "$d/robots.txt", 'no robots.txt before the write' );
    my $r = act( 'write', $d );
    ok( $r->{ok}, 'write ok' ) or diag explain $r;
    is( $r->{roots}[0]{state}, 'created', 'the file is created' );
    my $c = t_slurp("$d/robots.txt");
    my @l = split /\n/, $c;
    is( $l[0],  $BEGIN, 'it opens with the BEGIN line' );
    is( $l[-1], $END,   'and closes with the END line' );
    is( scalar( grep { $_ eq $BEGIN || $_ eq $END } @l ), 2, 'exactly two marker lines' );
    like( $c, qr/crawler list of \Q@{[ Lazysite::Robots::Crawlers::release() ]}\E/, 'the block names the release of the list' );
    for my $n ( names('training') ) { like( $c, qr/^User-agent: \Q$n\E$/m, "default: $n is blocked" ) }
    for my $n ( names('agents') )   { unlike( $c, qr/\Q$n\E/, "default: $n is not named (agents are allowed)" ) }
    is( scalar( () = $c =~ /^Disallow: \/$/mg ), 1, 'one Disallow, for the one blocked class' );
    unlike( $c, qr/^Allow:/m, 'no Allow line is written' );
    like( $c, qr/^# AI agent fetchers[^\n]*: allowed\.$/m, 'the allowed class is a comment naming it' );
    like( $c, qr{^# For agents: this site describes itself at /\.well-known/ai-partner$}m, 'the ai-partner guidance is named' );
    like( $c, qr{^# For agents: a summary of this site is at /llms\.txt$}m, 'llms.txt is named when it is not off' );
    like( $c, qr{^Sitemap: https://example\.org/sitemap\.xml$}m, 'the Sitemap line carries the configured address' );
    unlike( $c, qr/\r/, 'no carriage return in a new file' );

    my $again = act( 'write', $d );
    is( $again->{roots}[0]{state}, 'unchanged', 'a second write changes nothing' );
    is( t_slurp("$d/robots.txt"), $c, 'and the file is the same' );
    my $st = act( 'status', $d );
    is( $st->{roots}[0]{state}, 'written', 'status: written' );
}

# --- guidance conditions ------------------------------------------------------------------
{
    my $d = mksite( conf => "llms_txt: off\n" );
    act( 'write', $d );
    my $c = t_slurp("$d/robots.txt");
    unlike( $c, qr{/llms\.txt}, 'llms_txt: off - no llms.txt line' );
    like( $c, qr{^Sitemap:}m, 'the sitemap line stays' );

    my $d2 = mksite( no_sitemap => 1 );
    act( 'write', $d2 );
    unlike( t_slurp("$d2/robots.txt"), qr/^Sitemap:/m, 'a site with no sitemap writes no Sitemap line' );

    my $d3 = mksite( site_url => '${REQUEST_SCHEME}://${SERVER_NAME}' );
    act( 'write', $d3 );
    my $c3 = t_slurp("$d3/robots.txt");
    unlike( $c3, qr/^Sitemap:/m, 'an address filled from the request is not written' );
    unlike( $c3, qr/REQUEST_SCHEME|SERVER_NAME|\$\{/, 'and nothing of it is in the file' );

    my $d4 = mksite( site_url => undef );
    act( 'write', $d4 );
    unlike( t_slurp("$d4/robots.txt"), qr/^Sitemap:/m, 'a site with no address writes no Sitemap line' );

    my $d5 = mksite( no_llms => 1 );
    act( 'write', $d5 );
    unlike( t_slurp("$d5/robots.txt"), qr{/llms\.txt}, 'a site that serves no summary names none' );
}

# --- each of the four settings ----------------------------------------------------------------
for my $t ( 0, 1 ) {
    for my $a ( 0, 1 ) {
        my $d = mksite( settings => 'allow_training: ' . ( $t ? 'true' : 'false' ) . "\nallow_agents: " . ( $a ? 'true' : 'false' ) . "\n" );
        act( 'write', $d );
        my $c   = t_slurp("$d/robots.txt");
        my $tag = "training " . ( $t ? 'allowed' : 'blocked' ) . ', agents ' . ( $a ? 'allowed' : 'blocked' );
        for my $n ( names('training') ) {
            ok( $t ? $c !~ /\Q$n\E/ : $c =~ /^User-agent: \Q$n\E$/m, "$tag: $n" );
        }
        for my $n ( names('agents') ) {
            ok( $a ? $c !~ /\Q$n\E/ : $c =~ /^User-agent: \Q$n\E$/m, "$tag: $n" );
        }
        is( scalar( () = $c =~ /^Disallow: \/$/mg ), ( $t ? 0 : 1 ) + ( $a ? 0 : 1 ), "$tag: one Disallow for each blocked class" );
    }
}

# --- an operator's lines before and after the block survive -------------------------------------
{
    my $d = mksite();
    my $before = "# my rules\nUser-agent: *\nDisallow: /private/\n";
    my $after  = "\nUser-agent: SomeBot\nDisallow: /x\n";
    my $hand   = "$before$after";
    t_spit( "$d/robots.txt", $hand );
    act( 'adopt', $d, '--choice', 'add' );
    my $c = t_slurp("$d/robots.txt");
    is( substr( $c, 0, length $hand ), $hand, 'adopt add keeps the operator\'s file whole, byte for byte, in front of the block' );

    # now text on both sides of the block, then change the settings and write again
    my ($blk) = $c =~ /^(\Q$BEGIN\E\n.*?\n\Q$END\E\n)/ms;
    ok( defined $blk, 'the block is in the file' );
    my $both = "$before$blk# after the block\nUser-agent: LastBot\nDisallow: /y\n";
    t_spit( "$d/robots.txt", $both );
    t_spit( "$d/lazysite/robots/robots.conf", "allow_training: true\nallow_agents: false\n" );
    my $r = act( 'write', $d );
    is( $r->{roots}[0]{state}, 'written', 'the block is replaced' );
    my $n = t_slurp("$d/robots.txt");
    is( substr( $n, 0, length $before ), $before, 'lines before the block are as they were' );
    like( $n, qr/\# after the block\nUser-agent: LastBot\nDisallow: \/y\n\z/, 'lines after the block are as they were' );
    like( $n, qr/^User-agent: Claude-User$/m, 'and the block follows the new settings' );
    unlike( $n, qr/^User-agent: GPTBot$/m, 'training is now allowed' );
    my $st = act( 'status', $d );
    is( $st->{roots}[0]{state}, 'written', 'status after the write' );
    t_spit( "$d/lazysite/robots/robots.conf", "allow_training: false\nallow_agents: false\n" );
    is( act( 'status', $d )->{roots}[0]{state}, 'out-of-date', 'status: out of date against the setting' );
}

# --- no final newline, and CRLF -------------------------------------------------------------------
{
    my $d = mksite();
    my $hand = "User-agent: *\nDisallow: /private/";    # no final newline
    t_spit( "$d/robots.txt", $hand );
    act( 'adopt', $d, '--choice', 'add' );
    my $c = t_slurp("$d/robots.txt");
    is( substr( $c, 0, length $hand ), $hand, 'no final newline: every original byte kept' );
    is( substr( $c, length $hand, 1 ), "\n", 'and exactly one line break added, so the block starts on its own line' );
    like( $c, qr/\A\Q$hand\E\n\Q$BEGIN\E\n/, 'the BEGIN line follows it' );
    act( 'remove', $d );
    is( t_slurp("$d/robots.txt"), "$hand\n", 'removing the block leaves the file and the one added line break' );

    # the block is the last thing in a file whose END has no final newline
    my $e = mksite();
    act( 'write', $e );
    my $w = t_slurp("$e/robots.txt");
    ( my $cut = $w ) =~ s/\n\z//;
    t_spit( "$e/robots.txt", $cut );
    t_spit( "$e/lazysite/robots/robots.conf", "allow_training: true\n" );
    act( 'write', $e );
    my $nn = t_slurp("$e/robots.txt");
    unlike( $nn, qr/\n\z/, 'a block that ended the file without a final newline is rewritten without one' );
    like( $nn, qr/\Q$END\E\z/, 'ending at the END line' );

    # CRLF
    my $f    = mksite();
    my $crlf = "User-agent: *\r\nDisallow: /a\r\n";
    t_spit( "$f/robots.txt", $crlf );
    act( 'adopt', $f, '--choice', 'add' );
    my $x = t_slurp("$f/robots.txt");
    is( substr( $x, 0, length $crlf ), $crlf, 'CRLF: the original bytes are kept' );
    my $blockpart = substr( $x, length $crlf );
    is( scalar( () = $blockpart =~ /(?<!\r)\n/g ), 0, 'CRLF: the block uses CRLF throughout (no bare line feed)' );
    like( $blockpart, qr/\A\Q$BEGIN\E\r\n/, 'CRLF: the BEGIN line ends with CRLF' );
    t_spit( "$f/lazysite/robots/robots.conf", "allow_training: true\n" );
    act( 'write', $f );
    my $y = t_slurp("$f/robots.txt");
    is( substr( $y, 0, length $crlf ), $crlf, 'CRLF: a rewrite keeps the operator\'s lines' );
    is( scalar( () = $y =~ /(?<!\r)\n/g ), 0, 'CRLF: and still no bare line feed' );
    act( 'remove', $f );
    is( t_slurp("$f/robots.txt"), $crlf, 'CRLF: remove leaves exactly the operator\'s bytes' );
}

# --- a hand-written file is not changed by a write ---------------------------------------------------
{
    my $d    = mksite();
    my $hand = "User-agent: *\nDisallow: /private/\n";
    t_spit( "$d/robots.txt", $hand );
    my $r = act( 'write', $d );
    ok( $r->{ok}, 'write ok on a hand-written file' ) or diag explain $r;
    is( $r->{roots}[0]{state}, 'hand-written', 'the answer says the root is hand-written' );
    like( $r->{roots}[0]{why}, qr/no lazysite block/, 'and why' );
    is( t_slurp("$d/robots.txt"), $hand, 'the file is not changed' );
    my $st = act( 'status', $d );
    is( $st->{roots}[0]{state}, 'hand-written', 'status: hand-written' );
    is( $st->{roots}[0]{would_add}[0], $BEGIN, 'status shows the lines that would be added' );
    is( $st->{roots}[0]{would_add}[-1], $END, 'through the END line' );

    # two blocks
    my $two = "$BEGIN\nold\n$END\nmine\n$BEGIN\nold2\n$END\n";
    t_spit( "$d/robots.txt", $two );
    my $r2 = act( 'write', $d );
    is( $r2->{roots}[0]{state}, 'hand-written', 'two blocks: treated as hand-written' );
    is( t_slurp("$d/robots.txt"), $two, 'two blocks: the file is not changed' );
    like( act( 'status', $d )->{roots}[0]{why}, qr/more than one/, 'two blocks: status says why' );

    # a BEGIN with no END
    my $open = "mine\n$BEGIN\nstuff\n";
    t_spit( "$d/robots.txt", $open );
    my $r3 = act( 'write', $d );
    is( $r3->{roots}[0]{state}, 'hand-written', 'a BEGIN with no END: hand-written' );
    is( t_slurp("$d/robots.txt"), $open, 'a BEGIN with no END: the file is not changed' );
    like( act( 'status', $d )->{roots}[0]{why}, qr/BEGIN.*no END/, 'a BEGIN with no END: status says why' );

    my $rm = act( 'remove', $d );
    is( $rm->{roots}[0]{state}, 'hand-written', 'remove leaves a malformed file alone too' );
    is( t_slurp("$d/robots.txt"), $open, 'and does not change it' );
    my $ad = act( 'adopt', $d, '--choice', 'add' );
    is( $ad->{roots}[0]{state}, 'refused', 'adopt add refuses a malformed file (it would be a second block)' );
    is( t_slurp("$d/robots.txt"), $open, 'and does not change it' );
}

# --- adopt: each choice ---------------------------------------------------------------------------------------
{
    my $hand = "User-agent: *\nDisallow: /private/\n";

    my $d = mksite();
    t_spit( "$d/robots.txt", $hand );
    my $r = act( 'adopt', $d, '--choice', 'add' );
    ok( $r->{ok}, 'adopt add ok' ) or diag explain $r;
    my $c = t_slurp("$d/robots.txt");
    like( $c, qr/\A\Q$hand\E\Q$BEGIN\E\n/, 'add: the block follows the operator\'s lines' );
    is( act( 'status', $d )->{roots}[0]{state}, 'written', 'add: status says written' );

    my $e = mksite();
    t_spit( "$e/robots.txt", $hand );
    my $re = act( 'adopt', $e, '--choice', 'replace' );
    ok( $re->{ok}, 'adopt replace ok' ) or diag explain $re;
    my $ec = t_slurp("$e/robots.txt");
    like( $ec, qr/\A\Q$BEGIN\E\n/, 'replace: the file opens with the block' );
    unlike( $ec, qr/Disallow: \/private\//, 'replace: the operator\'s lines are gone' );
    like( $ec, qr/\Q$END\E\n\z/, 'replace: and it closes with the block' );

    my $f = mksite();
    t_spit( "$f/robots.txt", $hand );
    my $rl = act( 'adopt', $f, '--choice', 'leave' );
    ok( $rl->{ok}, 'adopt leave ok' ) or diag explain $rl;
    is( t_slurp("$f/robots.txt"), $hand, 'leave: the file is not changed' );
    my $w = act( 'write', $f );
    is( $w->{roots}[0]{state}, 'left', 'leave: write skips the root' );
    unlike( $w->{message}, qr/hand-written/, 'leave: without remark' );
    is( t_slurp("$f/robots.txt"), $hand, 'leave: and the file is still the operator\'s' );
    is( act( 'status', $f )->{roots}[0]{state}, 'left', 'leave: status says so' );
    my $take = act( 'adopt', $f, '--choice', 'add' );
    is( $take->{roots}[0]{state}, 'written', 'leave is undone by a later add' );
    is( act( 'write', $f )->{roots}[0]{state}, 'unchanged', 'and write then manages the root' );

    my $none = act( 'adopt', $f );
    ok( !$none->{ok}, 'adopt with no choice is refused' );
    my $bad = act( 'adopt', $f, '--choice', 'delete' );
    ok( !$bad->{ok}, 'adopt with a choice it does not offer is refused' );
}

# --- disable removes only the block --------------------------------------------------------------------------------
{
    my $d = mksite();
    my $before = "User-agent: *\nDisallow: /a/\n";
    my $after  = "# end of mine\n";
    t_spit( "$d/robots.txt", $before );
    act( 'adopt', $d, '--choice', 'add' );
    my $c = t_slurp("$d/robots.txt");
    t_spit( "$d/robots.txt", $c . $after );
    my $r = act( 'remove', $d );
    ok( $r->{ok}, 'remove ok' ) or diag explain $r;
    is( $r->{roots}[0]{state}, 'removed', 'the block is removed' );
    is( t_slurp("$d/robots.txt"), "$before$after", 'only the block: the operator\'s lines before and after are untouched' );

    my $e = mksite();
    act( 'write', $e );
    ok( -f "$e/robots.txt", 'a file the extension created' );
    my $re = act( 'remove', $e );
    is( $re->{roots}[0]{state}, 'deleted', 'a file left with nothing is deleted' );
    ok( !-e "$e/robots.txt", 'and it is gone' );

    my $f = mksite();
    act( 'write', $f );
    my $fc = t_slurp("$f/robots.txt");
    t_spit( "$f/robots.txt", "\n  \n$fc\n\n" );
    act( 'remove', $f );
    ok( !-e "$f/robots.txt", 'a file left with only whitespace is deleted' );

    my $g = mksite();
    is( act( 'remove', $g )->{roots}[0]{state}, 'absent', 'remove with no file is a no-op' );
}

# --- two content roots ------------------------------------------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: shop.example.org\nalias.shop.example.org.content_root: shop\n"
            . "alias.shop.example.org.site_url: https://shop.example.org\n" );
    make_path("$d/shop");
    my $r = act( 'write', $d );
    ok( $r->{ok}, 'write ok with two roots' ) or diag explain $r;
    is( scalar @{ $r->{roots} }, 2, 'two roots answered' );
    is_deeply( [ map { $_->{root} } @{ $r->{roots} } ], [ '.', 'shop' ], 'the docroot and the domain\'s content root' );
    my $a = t_slurp("$d/robots.txt");
    my $b = t_slurp("$d/shop/robots.txt");
    ok( defined $a && defined $b, 'both files written' );
    like( $a, qr{^Sitemap: https://example\.org/sitemap\.xml$}m, 'the main root carries the main address' );
    like( $b, qr{^Sitemap: https://shop\.example\.org/sitemap\.xml$}m, 'the other root carries its own address' );
    ( my $a2 = $a ) =~ s/^Sitemap:.*\n//m;
    ( my $b2 = $b ) =~ s/^Sitemap:.*\n//m;
    is( $a2, $b2, 'every other line is the same: one position for the site' );
    my $off = act( 'remove', $d );
    ok( !-e "$d/robots.txt" && !-e "$d/shop/robots.txt", 'remove clears both roots' );
}

# --- refused roots ------------------------------------------------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: a.example.org,b.example.org\nalias.a.example.org.content_root: a\nalias.b.example.org.content_root: b\n" );
    make_path( "$d/a", "$d/b" );

    # a symlink at robots.txt
    t_spit( "$d/elsewhere.txt", "not mine\n" );
    symlink( "$d/elsewhere.txt", "$d/a/robots.txt" ) or die "symlink: $!";
    my $r = act( 'write', $d );
    my %by = map { $_->{root} => $_ } @{ $r->{roots} };
    is( $by{a}{state}, 'refused', 'a symlink at robots.txt is refused for that root' );
    like( $by{a}{why}, qr/symbolic link/, 'and the reason is named' );
    is( t_slurp("$d/elsewhere.txt"), "not mine\n", 'the link\'s target is not written through' );
    ok( -l "$d/a/robots.txt", 'and the link is still a link' );
    ok( !$r->{ok}, 'the answer is not ok' );
    is( $by{'.'}{state}, 'created', 'the docroot is still written' );
    is( $by{b}{state},   'created', 'and so is the next root' );

    # robots.txt is a directory
    unlink "$d/a/robots.txt";
    unlink "$d/b/robots.txt";
    make_path("$d/b/robots.txt");
    my $r2 = act( 'write', $d );
    my %by2 = map { $_->{root} => $_ } @{ $r2->{roots} };
    is( $by2{b}{state}, 'refused', 'a robots.txt that is a directory is refused' );
    like( $by2{b}{why}, qr/directory/, 'and the reason is named' );
    ok( -d "$d/b/robots.txt", 'and it is still a directory' );
    is( $by2{a}{state}, 'created', 'the other roots are written' );

    # a content root that is not inside the docroot
    my $out = tempdir( CLEANUP => 1 );
    my $e = mksite( conf => "alias_hosts: o.example.org\nalias.o.example.org.content_root: outside\n" );
    symlink( $out, "$e/outside" ) or die "symlink: $!";
    my $r3 = act( 'write', $e );
    my %by3 = map { $_->{root} => $_ } @{ $r3->{roots} };
    is( $by3{outside}{state}, 'refused', 'a content root that is not inside the docroot is refused' );
    like( $by3{outside}{why}, qr/not inside the docroot/, 'and the reason is named' );
    ok( !-e "$out/robots.txt", 'nothing is written outside the docroot' );
    is( $by3{'.'}{state}, 'created', 'the docroot is still written' );

    # the answer to a symlink root through status
    my $st = act( 'status', $d );
    my %s = map { $_->{root} => $_ } @{ $st->{roots} };
    ok( $s{a}{state} ne 'refused', 'status: the root whose link was removed is no longer refused' );
}

# --- the file is replaced by rename -----------------------------------------------------------------------------------------
{
    my $d = mksite();
    act( 'write', $d );
    my @before = stat "$d/robots.txt";
    chmod 0640, "$d/robots.txt";
    t_spit( "$d/lazysite/robots/robots.conf", "allow_training: true\n" );
    my $r = act( 'write', $d );
    is( $r->{roots}[0]{state}, 'written', 'rewritten' );
    my @after = stat "$d/robots.txt";
    isnt( $after[1], $before[1], 'a new inode: the file was renamed into place, not edited in place' );
    is( $after[2] & 07777, 0640, 'the mode of the old file is kept' );
    opendir my $dh, $d or die;
    my @tmp = grep { /\.tmp\z/ } readdir $dh;
    closedir $dh;
    is_deeply( \@tmp, [], 'no temporary file is left behind' );
}

# --- nothing from a request reaches the file -----------------------------------------------------------------------------------
{
    my $d = mksite( site_url => '${REQUEST_SCHEME}://${SERVER_NAME}' );
    local $ENV{HTTP_HOST}      = 'evil.example.net';
    local $ENV{SERVER_NAME}    = 'evil.example.net';
    local $ENV{REQUEST_SCHEME} = 'https';
    local $ENV{QUERY_STRING}   = "x=Disallow:%20/%0aUser-agent:%20*";
    local $ENV{HTTP_USER_AGENT} = "Bot\nDisallow: /";
    local $ENV{REQUEST_URI}    = '/robots.txt?x=1';
    act( 'write', $d );
    my $c = t_slurp("$d/robots.txt");
    unlike( $c, qr/evil|x=1|User-agent: Bot\b/, 'no request value is in the file' );
    unlike( $c, qr/^Sitemap:/m, 'the request-derived address is not written' );
    my @lines = split /\n/, $c;
    my @bad   = grep { !( /\A#/ || /\AUser-agent: [A-Za-z0-9][A-Za-z0-9._-]*\z/ || /\ADisallow: \/\z/ || /\A\z/ ) } @lines;
    is_deeply( \@bad, [], 'every line is a comment, a listed User-agent, the Disallow, or empty' );
}

# --- the list test ----------------------------------------------------------------------------------------------------------------
{
    my @list = Lazysite::Robots::Crawlers::list();
    is_deeply( [ Lazysite::Robots::Crawlers::list_problems(@list) ], [], 'the shipped list passes the list test' );
    cmp_ok( scalar @list, '>=', 14, 'the list holds the fourteen names read' );
    for my $e (@list) {
        for my $f (qw(name vendor class url read)) {
            ok( defined $e->{$f} && length $e->{$f}, "$e->{name} has a $f" );
        }
        like( $e->{url}, qr{\Ahttps://}, "$e->{name}: the vendor's page is an https address" );
    }
    my %have = map { $_->{name} => 1 } @list;
    for my $not (qw(CCBot OAI-SearchBot Claude-SearchBot PerplexityBot meta-webindexer Amzn-SearchBot MistralAI-Index DuckAssistBot
        Applebot Bytespider GoogleOther OAI-AdsBot meta-externalads facebookexternalhit Google-CloudVertexBot)) {
        ok( !$have{$not}, "$not is not in the list" );
    }
    my %expect = map { $_ => 1 } qw(GPTBot ClaudeBot MistralAI-Training Google-Extended Applebot-Extended meta-externalagent Amazonbot
        ChatGPT-User Claude-User Google-Agent Perplexity-User meta-externalfetcher Amzn-User MistralAI-User);
    is_deeply( [ sort keys %have ], [ sort keys %expect ], 'exactly the fourteen names the vendor table gives' );

    my %ok = ( name => 'GoodBot', vendor => 'V', class => 'training', url => 'https://example.org/p', read => '2026-12-24' );
    is_deeply( [ Lazysite::Robots::Crawlers::entry_problems( {%ok} ) ], [], 'a plain entry passes' );
    for my $bad ( "Bad\nBot", "Bad\rBot", 'Bad#Bot', 'Bad:Bot', 'Bad Bot', 'Bad/Bot', '', '#', ' ', "Good\n" ) {
        my @p = Lazysite::Robots::Crawlers::entry_problems( { %ok, name => $bad } );
        (my $show = $bad) =~ s/\n/\\n/g; $show =~ s/\r/\\r/g;
        ok( scalar @p, "a name '$show' fails the list test" );
    }
    for my $f (qw(vendor class url read)) {
        my %e = %ok;
        delete $e{$f};
        ok( scalar Lazysite::Robots::Crawlers::entry_problems( \%e ), "an entry missing $f fails the list test" );
    }
    ok( scalar Lazysite::Robots::Crawlers::list_problems( \%ok, {%ok} ), 'a name given twice fails the list test' );

    # a list with a bad entry is never written
    my $ok = eval {
        Lazysite::Robots::block_lines( settings => { allow_training => 0, allow_agents => 1 }, list => [ { %ok, name => "Evil\nDisallow: /" } ] );
        1;
    };
    ok( !$ok, 'block_lines refuses a list with a bad entry' );
    like( $@, qr/cannot be used/, 'and says so' );

    # a third class is one entry in a table
    my $lines = Lazysite::Robots::block_lines(
        settings => { allow_training => 1, allow_agents => 1, allow_search => 0 },
        classes  => [ Lazysite::Robots::Crawlers::classes(), { id => 'search', setting => 'allow_search', default => 1, label => 'AI search' } ],
        list     => [ Lazysite::Robots::Crawlers::list(), { %ok, name => 'SearchBotX', class => 'search' } ],
    );
    ok( ( grep { $_ eq 'User-agent: SearchBotX' } @$lines ), 'a third class is one more entry in each table' );
}

# --- off means off -----------------------------------------------------------------------------------------------------------------------
{
    my $d = mksite( off => 1 );
    my $r = act( 'write', $d );
    ok( $r->{ok} && $r->{skipped}, 'write while the extension is off says it did nothing' ) or diag explain $r;
    ok( !-e "$d/robots.txt", 'and writes nothing' );
    my $a = act( 'adopt', $d, '--choice', 'replace' );
    ok( $a->{skipped}, 'adopt while off does nothing' );
    my $st = act( 'status', $d );
    ok( $st->{ok}, 'status answers while the extension is off' ) or diag explain $st;
    ok( !$st->{enabled}, 'and says it is off' );
}

# --- through the manager: the hooks reach the file ---------------------------------------------------------------------------------------
{
    require Lazysite::Manager::Extensions;
    no warnings 'once';
    my $base = tempdir( CLEANUP => 1 );
    symlink( "$ROOT/extensions", "$base/extensions" ) or die "symlink: $!";
    my $site = "$base/site";
    make_path("$site/lazysite/templates/registries");
    t_spit( "$site/lazysite/lazysite.conf", "site_name: T\nsite_url: https://example.org\n" );
    t_spit( "$site/lazysite/templates/registries/sitemap.xml.tt", "x\n" );
    t_spit( "$site/index.md", "home\n" );
    local $Lazysite::Manager::Extensions::DOCROOT = $site;
    local $Lazysite::Manager::Common::auth_user   = 'bob';
    my $K = 'extensions/robots.pl';

    my $list = Lazysite::Manager::Extensions::action_extension_list();
    my ($me) = grep { $_->{id} eq 'robots' } @{ $list->{extensions} };
    ok( $me, 'the extension list finds robots' );

    # saved while off: the hook runs, and writes nothing
    my $s0 = Lazysite::Manager::Extensions::action_extension_save( 'robots', $K, { allow_training => 'true' } );
    ok( $s0->{ok}, 'a save while the extension is off is accepted' ) or diag explain $s0;
    ok( !-e "$site/robots.txt", 'and writes no robots.txt' );
    like( t_slurp("$site/lazysite/robots/robots.conf"), qr/^allow_training: true$/m, 'the setting is kept' );

    my $stoff = Lazysite::Manager::Extensions::action_extension_action( 'robots', $K, 'status', {} );
    ok( $stoff->{ok} && !$stoff->{enabled}, 'status answers while off, through the manager' ) or diag explain $stoff;
    my $wroff = Lazysite::Manager::Extensions::action_extension_action( 'robots', $K, 'write', {} );
    ok( !$wroff->{ok} && $wroff->{error} =~ /disabled/, 'the manager refuses write while off' ) or diag explain $wroff;

    my $en = Lazysite::Manager::Extensions::action_extension_enable($K);
    ok( $en->{ok}, 'enable ok' ) or diag explain $en;
    ok( $en->{hook} && $en->{hook}{ok}, 'the toggle ran the on_enable hook' ) or diag explain $en;
    ok( -f "$site/robots.txt", 'robots.txt exists after the one switch' );
    my $c = t_slurp("$site/robots.txt");
    unlike( $c, qr/^User-agent: GPTBot$/m, 'it follows the setting saved earlier (training allowed)' );

    my $sv = Lazysite::Manager::Extensions::action_extension_save( 'robots', $K, { allow_training => 'false', allow_agents => 'false' } );
    ok( $sv->{ok} && $sv->{hook} && $sv->{hook}{ok}, 'a save runs the on_save hook' ) or diag explain $sv;
    my $c2 = t_slurp("$site/robots.txt");
    like( $c2, qr/^User-agent: GPTBot$/m,     'the save reached the file: training blocked' );
    like( $c2, qr/^User-agent: ChatGPT-User$/m, 'and agents blocked' );

    my $ad = Lazysite::Manager::Extensions::action_extension_action( 'robots', $K, 'adopt', { choice => 'leave' } );
    ok( $ad->{ok}, 'adopt runs through the manager with a declared choice' ) or diag explain $ad;
    my $bad = Lazysite::Manager::Extensions::action_extension_action( 'robots', $K, 'adopt', { choice => 'nope' } );
    ok( !$bad->{ok}, 'a choice the extension did not declare is refused' );

    t_spit( "$site/robots.txt", "mine\n$c2" );
    my $dis = Lazysite::Manager::Extensions::action_extension_disable($K);
    ok( $dis->{ok} && $dis->{hook} && $dis->{hook}{ok}, 'the disable toggle ran the on_disable hook' ) or diag explain $dis;
    is( t_slurp("$site/robots.txt"), "mine\n", 'disable removed the block and kept the operator\'s line' );

    my $s2 = Lazysite::Manager::Extensions::action_extension_save( 'robots', $K, { allow_training => 'true' } );
    is( t_slurp("$site/robots.txt"), "mine\n", 'a save after disabling writes nothing' );
}

# --- the document that said regenerate-registries clears robots.txt -------------------------------------------------------------------------------
{
    my $doc = t_slurp("$ROOT/starter/lazysite/templates/docs/ai-briefing-publishing.md");
    unlike( $doc, qr/regenerate-registries`\s+clears\s+`sitemap\.xml`,\s+`llms\.txt`,\s+`robots\.txt`/s,
        'the briefing no longer says regenerate-registries clears robots.txt' );
    like( $doc, qr/regenerate-registries.{0,300}never deletes a file in the document\s+root/s, 'and says it never deletes a file in the docroot' );
}

done_testing();
