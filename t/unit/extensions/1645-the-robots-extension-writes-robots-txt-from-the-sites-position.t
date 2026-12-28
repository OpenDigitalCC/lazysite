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
#   - the descriptor: a contract unit, three boolean settings (training, search
#     indexers, agents), the note, the hooks, the one read, the choices;
#   - the default file, and each of the eight combinations of the three settings;
#   - the search class: allow_search off writes the seven indexers and changes
#     nothing else; CCBot is a training crawler; the list holds no name twice;
#   - a block of the previous release is out of date, and a write replaces it;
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
use Fcntl      qw(:flock);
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

    # `remove` is the on_disable hook, which the manager runs after the extension's
    # entry has gone from lazysite.conf; so the rig takes the entry out first, and
    # the refusal while it is on is its own test (raw()).
    if ( $action eq 'remove' ) {
        my $c = t_slurp("$d/lazysite/lazysite.conf");
        $c =~ s/extensions:\n  - extensions\/robots\.pl\n//;
        t_spit( "$d/lazysite/lazysite.conf", $c );
    }
    return ext( '--action', $action, @more, '--docroot', $d );
}

# The labels in the left list, as the extension keeps them.
sub _left {
    my ($d) = @_;
    my $c = t_slurp("$d/lazysite/robots/left.list");
    return () unless defined $c;
    return grep { length } split /\n/, $c;
}

# The conf entry back, as the manager's enable leaves it.
sub on_again {
    my ($d) = @_;
    my $c = t_slurp("$d/lazysite/lazysite.conf");
    t_spit( "$d/lazysite/lazysite.conf", $c . "extensions:\n  - extensions/robots.pl\n" ) unless $c =~ /robots\.pl/;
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
    is_deeply( \@keys, [qw(allow_training allow_search allow_agents)], 'describe: three settings - training, search indexers, agents' );
    my %f = map { $_->{key} => $_ } @{ $desc->{config_schema} };
    is( $f{allow_search}{type},    'boolean', 'allow_search is a boolean' );
    is( $f{allow_search}{default}, 'true',    'allow_search defaults to true' );
    like( $desc->{description}, qr/Three choices/, 'the description says three choices' );
    unlike( $desc->{description}, qr/Two choices/, 'and no longer two' );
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
    is_deeply( [ map { $_->{id} } @{ $a{adopt}{choices} } ], [qw(add replace leave ask)], 'adopt has the choices add, replace, leave, ask' );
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
    for my $n ( names('search') )   { unlike( $c, qr/\Q$n\E/, "default: $n is not named (search indexers are allowed)" ) }
    like( $c, qr/^User-agent: CCBot$/m, 'default: CCBot is blocked with the training crawlers' );
    like( $c, qr/^# AI search indexers[^\n]*: allowed\.$/m, 'the allowed search class is a comment naming it' );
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

# --- each of the eight settings ----------------------------------------------------------------
for my $t ( 0, 1 ) {
    for my $s ( 0, 1 ) {
        for my $a ( 0, 1 ) {
            my $d = mksite( settings => 'allow_training: ' . ( $t ? 'true' : 'false' )
                    . "\nallow_search: " . ( $s ? 'true' : 'false' ) . "\nallow_agents: " . ( $a ? 'true' : 'false' ) . "\n" );
            act( 'write', $d );
            my $c   = t_slurp("$d/robots.txt");
            my $tag = "training " . ( $t ? 'allowed' : 'blocked' ) . ', search ' . ( $s ? 'allowed' : 'blocked' ) . ', agents ' . ( $a ? 'allowed' : 'blocked' );
            for my $n ( names('training') ) {
                ok( $t ? $c !~ /\Q$n\E/ : $c =~ /^User-agent: \Q$n\E$/m, "$tag: $n" );
            }
            for my $n ( names('search') ) {
                ok( $s ? $c !~ /\Q$n\E/ : $c =~ /^User-agent: \Q$n\E$/m, "$tag: $n" );
            }
            for my $n ( names('agents') ) {
                ok( $a ? $c !~ /\Q$n\E/ : $c =~ /^User-agent: \Q$n\E$/m, "$tag: $n" );
            }
            is( scalar( () = $c =~ /^Disallow: \/$/mg ), ( $t ? 0 : 1 ) + ( $s ? 0 : 1 ) + ( $a ? 0 : 1 ), "$tag: one Disallow for each blocked class" );
        }
    }
}

# --- the search class on its own: allow_search off changes nothing else ------------------------------
{
    my $on  = mksite();
    my $off = mksite( settings => "allow_search: false\n" );
    act( 'write', $on );
    act( 'write', $off );
    my $c_on  = t_slurp("$on/robots.txt");
    my $c_off = t_slurp("$off/robots.txt");
    my @s     = names('search');
    is( scalar @s, 7, 'seven search indexers are listed' );
    for my $n (@s) {
        is( scalar( () = $c_off =~ /^User-agent: \Q$n\E$/mg ), 1, "allow_search off: $n is on a User-agent line of its own" );
        unlike( $c_on, qr/\Q$n\E/, "allow_search on: $n is not named" );
    }
    for my $n ( names('training') ) { like( $c_off, qr/^User-agent: \Q$n\E$/m, "allow_search off: $n is still blocked" ) }
    for my $n ( names('agents') )   { unlike( $c_off, qr/\Q$n\E/, "allow_search off: $n is still not named" ) }
    is( scalar( () = $c_off =~ /^Disallow: \/$/mg ), 2, 'allow_search off: two Disallow lines (training and search)' );

    # Taking the search group out of the file with search off gives the file with search on.
    ( my $cut = $c_off ) =~ s/^# AI search indexers[^\n]*: blocked\.\n(?:User-agent: [^\n]+\n)+Disallow: \/\n/# AI search indexers (a vendor's index for its AI search results): allowed.\n/m;
    # ...and in the Content-Signal line: with search off and agents on the two differ, so ai-input is left out.
    like( $c_on,  qr/^Content-Signal: search=yes, ai-input=yes, ai-train=no$/m, 'allow_search on: the signal line says ai-input=yes' );
    like( $c_off, qr/^Content-Signal: search=yes, ai-train=no$/m,               'allow_search off, agents on: the signal line leaves ai-input out' );
    $cut =~ s/^Content-Signal: search=yes, ai-train=no$/Content-Signal: search=yes, ai-input=yes, ai-train=no/m;
    is( $cut, $c_on, 'nothing else changes: the two files differ only in the search group and the signal line' );

    # The three classes are written in the table's order.
    my @pos = map { index( $c_on, $_ ) } ( '# AI training crawlers', '# AI search indexers', '# AI agent fetchers' );
    ok( $pos[0] >= 0 && $pos[0] < $pos[1] && $pos[1] < $pos[2], 'the block writes training, then search, then agents' );
}

# --- a block written by the previous release is out of date, and a write brings it up to date ---------
{
    my $d = mksite();
    act( 'write', $d );
    my $new = t_slurp("$d/robots.txt");
    ( my $old = $new ) =~ s/crawler list of \d{4}-\d\d-\d\d/crawler list of 2026-12-24/;
    $old =~ s/^# AI search indexers[^\n]*\n\n//m;
    $old =~ s/^User-agent: CCBot\n//m;
    $old =~ s/^# What a reader may do[^\n]*\nContent-Signal: [^\n]*\n\n//m;
    unlike( $old, qr/Content-Signal/, 'and it holds no Content-Signal line, as the previous release wrote none' );
    isnt( $old, $new, 'a block of the previous release is built for the test' );
    t_spit( "$d/robots.txt", $old );
    is( act( 'status', $d )->{roots}[0]{state}, 'out-of-date', 'status: a block of an older release is out of date' );
    my $r = act( 'write', $d );
    is( $r->{roots}[0]{state}, 'written', 'a write replaces the old block' );
    is( t_slurp("$d/robots.txt"), $new, 'with the block of this release' );
}

# --- a block written before search=yes was added is out of date, and the next write rewrites it ----------
{
    my $d = mksite();
    act( 'write', $d );
    my $new = t_slurp("$d/robots.txt");
    ( my $old = $new ) =~ s/^Content-Signal: search=yes, /Content-Signal: /m;
    isnt( $old, $new, 'a block whose Content-Signal line has no search=yes is built for the test' );
    unlike( $old, qr/search=/, 'and it holds no search signal' );
    t_spit( "$d/robots.txt", $old );
    is( act( 'status', $d )->{roots}[0]{state}, 'out-of-date', 'status: a block written before search=yes is out of date' );
    my $r = act( 'write', $d );
    is( $r->{roots}[0]{state}, 'written', 'the next write replaces it' );
    is( t_slurp("$d/robots.txt"), $new, 'with the block that begins its line with search=yes' );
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
    on_again($d);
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
    my $skip = act( 'adopt', $f, '--choice', 'add' );
    is( $skip->{roots}[0]{state}, 'left', 'a root that was left is not touched by add' );
    is( t_slurp("$f/robots.txt"), $hand, 'and its file is the operator\'s still' );
    my $skipr = act( 'adopt', $f, '--choice', 'replace' );
    is( $skipr->{roots}[0]{state}, 'left', 'nor by replace' );
    is( t_slurp("$f/robots.txt"), $hand, 'and its file is the operator\'s still' );
    my $q = act( 'adopt', $f );
    ok( $q->{ok} && !$q->{needs_choice}, 'with every root left, adopt has nothing to ask' );
    like( $q->{message}, qr/Left to you: the site's own robots\.txt\./, 'and names the root left, in words' );
    my $ask = act( 'adopt', $f, '--choice', 'ask' );
    ok( $ask->{ok} && $ask->{needs_choice}, 'ask forgets the leave and asks again' ) or diag explain $ask;
    my $take = act( 'adopt', $f, '--choice', 'add' );
    is( $take->{roots}[0]{state}, 'written', 'after ask, add acts on the root' );
    is( act( 'write', $f )->{roots}[0]{state}, 'unchanged', 'and write then manages the root' );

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
    my @bad   = grep { !( /\A#/ || /\AUser-agent: [A-Za-z0-9][A-Za-z0-9._-]*\z/ || /\ADisallow: \/\z/ || /\AContent-Signal: search=yes, (?:ai-input=(?:yes|no), )?ai-train=(?:yes|no)\z/ || /\A\z/ ) } @lines;
    is_deeply( \@bad, [], 'every line is a comment, a listed User-agent, the Disallow, or empty' );
}

# --- the list test ----------------------------------------------------------------------------------------------------------------
{
    my @list = Lazysite::Robots::Crawlers::list();
    is_deeply( [ Lazysite::Robots::Crawlers::list_problems(@list) ], [], 'the shipped list passes the list test' );
    cmp_ok( scalar @list, '==', 22, 'the list holds the twenty-two names read' );
    is( Lazysite::Robots::Crawlers::release(), '2026-12-25', 'the release is 2026-12-25' );
    my %seen;
    my @twice = grep { $seen{ lc $_->{name} }++ } @list;
    is_deeply( [ map { $_->{name} } @twice ], [], 'no name is in the list twice' );
    is_deeply( [ map { $_->{id} } Lazysite::Robots::Crawlers::classes() ], [qw(training search agents)], 'the class table holds three classes' );
    for my $e (@list) {
        for my $f (qw(name vendor class url read)) {
            ok( defined $e->{$f} && length $e->{$f}, "$e->{name} has a $f" );
        }
        like( $e->{url}, qr{\Ahttps://}, "$e->{name}: the vendor's page is an https address" );
    }
    my %have = map { $_->{name} => 1 } @list;
    for my $not (qw(Applebot Bytespider GoogleOther OAI-AdsBot meta-externalads facebookexternalhit Google-CloudVertexBot
        Cohere-ai cohere-training-data-crawler bingbot Bingbot Bytedance TikTokSpider)) {
        ok( !$have{$not}, "$not is not in the list" );
    }
    my %expect = map { $_ => 1 } qw(GPTBot ClaudeBot MistralAI-Training Google-Extended Applebot-Extended meta-externalagent Amazonbot CCBot
        OAI-SearchBot Claude-SearchBot PerplexityBot meta-webindexer Amzn-SearchBot MistralAI-Index DuckAssistBot
        ChatGPT-User Claude-User Google-Agent Perplexity-User meta-externalfetcher Amzn-User MistralAI-User);
    is_deeply( [ sort keys %have ], [ sort keys %expect ], 'exactly the twenty-two names the vendor table gives' );
    my %by = map { $_->{name} => $_ } @list;
    is( $by{CCBot}{class},  'training',                       'CCBot is under training' );
    is( $by{CCBot}{vendor}, 'Common Crawl',                   'CCBot: the vendor' );
    is( $by{CCBot}{url},    'https://commoncrawl.org/ccbot',  'CCBot: the vendor\'s page' );
    is( $by{CCBot}{read},   '2026-12-25',                     'CCBot: the date read' );
    is( $by{DuckAssistBot}{url},  'https://duckduckgo.com/duckduckgo-help-pages/results/duckassistbot', 'DuckAssistBot: the vendor\'s page' );
    is( $by{DuckAssistBot}{read}, '2026-12-24', 'DuckAssistBot: the date read' );
    is_deeply( [ sort( names('search') ) ], [ sort qw(OAI-SearchBot Claude-SearchBot PerplexityBot meta-webindexer Amzn-SearchBot MistralAI-Index DuckAssistBot) ],
        'the search class holds the seven indexers' );
    ok( !( grep { $_->{caveat} } grep { $_->{class} eq 'search' } @list ), 'no search indexer carries a caveat' );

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

    # a further class is one entry in a table
    my $lines = Lazysite::Robots::block_lines(
        settings => { allow_training => 1, allow_search => 1, allow_agents => 1, allow_extra => 0 },
        classes  => [ Lazysite::Robots::Crawlers::classes(), { id => 'extra', setting => 'allow_extra', default => 1, label => 'AI extra' } ],
        list     => [ Lazysite::Robots::Crawlers::list(), { %ok, name => 'ExtraBotX', class => 'extra' } ],
    );
    ok( ( grep { $_ eq 'User-agent: ExtraBotX' } @$lines ), 'a further class is one more entry in each table' );
}

# --- the Content-Signal line (point 5, ruled 27 December 2026) -----------------------------------------------------------------------------
# One line from the three settings. ai-train is the training setting. ai-input (content used in an AI answer) covers both
# the search indexers and the agent fetchers, so it is yes when both are allowed, no when neither is, and left out when
# they differ. `search` is always written as yes (ruled 28 December 2026): the line states that ordinary search engines are welcome.
{
    my %want = (
        '0 0 0' => 'Content-Signal: search=yes, ai-input=no, ai-train=no',
        '0 1 1' => 'Content-Signal: search=yes, ai-input=yes, ai-train=no',
        '1 1 1' => 'Content-Signal: search=yes, ai-input=yes, ai-train=yes',
        '1 0 0' => 'Content-Signal: search=yes, ai-input=no, ai-train=yes',
        '0 1 0' => 'Content-Signal: search=yes, ai-train=no',
        '0 0 1' => 'Content-Signal: search=yes, ai-train=no',
        '1 1 0' => 'Content-Signal: search=yes, ai-train=yes',
        '1 0 1' => 'Content-Signal: search=yes, ai-train=yes',
    );
    for my $k ( sort keys %want ) {
        my ( $t, $s, $a ) = split / /, $k;
        my $set = { allow_training => $t, allow_search => $s, allow_agents => $a };
        is( Lazysite::Robots::content_signal($set), $want{$k}, "training $t, search $s, agents $a: $want{$k}" );
        my $lines = Lazysite::Robots::block_lines( settings => $set );
        my @sig   = grep { /\AContent-Signal:/ } @$lines;
        is_deeply( \@sig, [ $want{$k} ], "the block holds that line once ($k)" );
        my ($at)    = grep { $lines->[$_] =~ /\AContent-Signal:/ } 0 .. $#$lines;
        my ($first) = grep { $lines->[$_] =~ /\AUser-agent:/ } 0 .. $#$lines;
        ok( !defined $first || $at < $first, "before any User-agent line of the block, so it joins no group of the block ($k)" );
    }
    my $lines = Lazysite::Robots::block_lines( settings => { allow_training => 0, allow_search => 1, allow_agents => 1 } );
    ok( !( grep { /\AUser-agent: \*|\AAllow:/ } @$lines ) && ( grep { /\AContent-Signal: search=yes, / } @$lines ) == 1, 'search=yes is the first signal, no group for every crawler and no Allow line is written' );
    ok( !( grep { /Article 4|2019\/790|reservation/i } @$lines ), 'and the proposal\'s legal text is not' );
    is( Lazysite::Robots::content_signal( {} ), 'Content-Signal: search=yes, ai-input=no, ai-train=no', 'unset settings read as not allowed' );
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

# --- adopt with no choice answers as the manager page draws it ---------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: shop.example.org\nalias.shop.example.org.content_root: shop\n" );
    make_path("$d/shop");
    my $hand = "User-agent: *\nDisallow: /a/\n";
    my $open = "$BEGIN\nx\n";
    t_spit( "$d/robots.txt",      $hand );
    t_spit( "$d/shop/robots.txt", $open );
    my $r = act( 'adopt', $d );
    ok( $r->{ok}, 'adopt with no choice is answered, not refused' ) or diag explain $r;
    ok( $r->{needs_choice}, 'the answer asks for a choice (needs_choice)' );
    is( scalar @{ $r->{conflicts} }, 2, 'one conflict line for each hand-written root' );
    like( $r->{conflicts}[0], qr/\Athe site's own robots\.txt: hand-written - it has no lazysite block \(2 lines of yours\)\. Add: keeps your lines/, 'the first names its root, why, and what Add does' );
    like( $r->{conflicts}[0], qr/Replace: writes the block alone and keeps a copy of your file in lazysite\/robots\/replaced\/\. Leave: keeps it yours and skips it\.\z/, 'and what Replace and Leave do' );
    like( $r->{conflicts}[1], qr/\Ashop: hand-written - it has a BEGIN lazysite robots line and no END line\. Add: not possible here/, 'a malformed root says why and that Add cannot be done' );
    like( $r->{message}, qr/\A2 hand-written robots\.txt files wait for a choice: the site's own robots\.txt, shop\. The choice applies to all of them at once/, 'the message names the roots and that a choice applies to all' );
    is_deeply( [ map { $_->{root} } @{ $r->{roots} } ], [ '.', 'shop' ], 'roots, for a caller that reads JSON' );
    is( $r->{roots}[0]{would_add}[0], $BEGIN, 'with the lines each would be given' );
    is( t_slurp("$d/robots.txt"),      $hand, 'nothing is written by the question' );
    is( t_slurp("$d/shop/robots.txt"), $open, 'in either root' );

    # What the page reads of an action's answer (starter/manager/extension-config.md):
    #   if (data.needs_choice && action.choices && action.choices.length) {  - runAction_go
    #   renderActionChoice(extension, action, data);
    #   '<div class="mg-extension-desc">' + esc(data.message || 'A choice is needed.') + '</div>'
    #   data.conflicts.forEach(function(c) { html += '<li>' + esc(c) + '</li>'; });
    #   (action.choices || []).forEach(... one button per declared choice ...)
    # The page shows `message` and one list item for each of `conflicts`, and
    # nothing else of the answer: the lines `would_add` are in `status`, and a
    # `conflicts` item carries the root, the reason and what each choice does.
    my $page = t_slurp("$ROOT/starter/manager/extension-config.md");
    like( $page, qr/if \(data\.needs_choice && action\.choices && action\.choices\.length\)/, 'the page still draws choices on needs_choice' );
    like( $page, qr/esc\(data\.message \|\| 'A choice is needed\.'\)/, 'and shows the message' );
    like( $page, qr/data\.conflicts\.forEach\(function\(c\) \{ html \+= '<li>' \+ esc\(c\)/, 'and one item for each conflict' );
    my $desc = ext('--describe');
    my ($adopt) = grep { $_->{id} eq 'adopt' } @{ $desc->{actions} };
    ok( $adopt->{choices} && @{ $adopt->{choices} }, 'adopt declares the choices the page draws' );
    is_deeply( [ map { $_->{id} } @{ $adopt->{choices} } ], [qw(add replace leave ask)], 'add, replace, leave and ask' );
    ok( !$adopt->{hidden}, 'and it is a button on the page' );
    is_deeply( [ sort grep { $_ ne 'ok' } keys %$r ], [qw(conflicts message needs_choice roots)], 'the answer holds only the fields above' );

    # A choice then acts on every undecided hand-written root at once.
    my $go = act( 'adopt', $d, '--choice', 'leave' );
    is( $go->{roots}[0]{state}, 'left', 'leave: the first root' );
    is( $go->{roots}[1]{state}, 'left', 'leave: and the second, at once' );
    my $none = act( 'adopt', $d );
    ok( $none->{ok} && !$none->{needs_choice} && !@{ $none->{conflicts} || [] }, 'once all are left there is nothing to ask' );
}

# --- adopt after leave, across two roots -----------------------------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: shop.example.org\nalias.shop.example.org.content_root: shop\n" );
    make_path("$d/shop");
    my $hand = "mine\n";
    t_spit( "$d/robots.txt", $hand );
    act( 'adopt', $d, '--choice', 'leave' );
    is( join( '|', _left($d) ), '.', 'the docroot is left' );
    t_spit( "$d/shop/robots.txt", "shop's own\n" );    # a second hand-written file, new
    my $r = act( 'adopt', $d, '--choice', 'add' );
    my %by = map { $_->{root} => $_ } @{ $r->{roots} };
    is( $by{'.'}{state},   'left',    'add leaves the root the operator left' );
    is( $by{shop}{state},  'written', 'and acts on the undecided one' );
    is( t_slurp("$d/robots.txt"), $hand, 'the left file is the operator\'s' );
    like( t_slurp("$d/shop/robots.txt"), qr/\Ashop's own\n\Q$BEGIN\E\n/, 'the other has the block after its lines' );
    my $r2 = act( 'adopt', $d, '--choice', 'ask' );
    ok( $r2->{needs_choice}, 'ask: the forgotten root is undecided again' );
    like( $r2->{message}, qr/Every Leave is forgotten \(1\)/, 'and says how many were forgotten' );
    is( join( '|', _left($d) ), '', 'the left list is empty' );
    my $r3 = act( 'adopt', $d, '--choice', 'replace' );
    is( $r3->{roots}[0]{state}, 'written', 'replace now acts on it' );
}

# --- replace keeps what it replaces ------------------------------------------------------------------------------------------
{
    my $d    = mksite();
    my $hand = "User-agent: *\nDisallow: /p/\r\nlast";
    t_spit( "$d/robots.txt", $hand );
    my $r = act( 'adopt', $d, '--choice', 'replace' );
    ok( $r->{ok}, 'replace ok' ) or diag explain $r;
    my $k = $r->{roots}[0]{kept};
    like( $k, qr{\Alazysite/robots/replaced/docroot-\d{8}T\d{6}Z\.txt\z}, 'the answer names the kept copy, by label and UTC time' );
    is( t_slurp("$d/$k"), $hand, 'the copy is the old file, byte for byte' );
    is( ( stat "$d/$k" )[2] & 07777, 0600, 'the copy is 0600' );
    is( ( stat "$d/lazysite/robots/replaced" )[2] & 07777, 0700, 'and its folder 0700' );
    like( $r->{message}, qr/\Q$k\E/, 'the message names it too' );
    unlike( t_slurp("$d/robots.txt"), qr/Disallow: \/p\//, 'the file itself is the block alone' );

    my $e = mksite();
    t_spit( "$e/lazysite/robots/replaced", "a file where the folder should be\n" );
    t_spit( "$e/robots.txt",               $hand );
    my $f = act( 'adopt', $e, '--choice', 'replace' );
    ok( !$f->{ok}, 'a copy that cannot be kept refuses the replace' );
    is( $f->{roots}[0]{state}, 'refused', 'for that root' );
    like( $f->{roots}[0]{why}, qr/not replaced/, 'saying so' );
    is( t_slurp("$e/robots.txt"), $hand, 'and the file is as it was' );
}

# --- leave goes stale ------------------------------------------------------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: a.example.org,b.example.org,c.example.org\nalias.a.example.org.content_root: a..b\n"
            . "alias.b.example.org.content_root: b\nalias.c.example.org.content_root: c\n" );
    make_path( "$d/a..b", "$d/b", "$d/c" );
    t_spit( "$d/$_", "mine\n" ) for qw(robots.txt a..b/robots.txt b/robots.txt c/robots.txt);
    act( 'adopt', $d, '--choice', 'leave' );
    is( join( '|', _left($d) ), '.|a..b|b|c', 'a root named a..b is a valid label, and all four are left' );
    ok( !Lazysite::Robots::label_ok($_), "'$_' is not a label" ) for ( '..', '../x', 'a/../b', '/abs', 'a//b', '' );
    ok( Lazysite::Robots::label_ok($_), "'$_' is a label" ) for ( '.', 'a..b', 'a/b', '..a' );

    unlink "$d/b/robots.txt";                                         # its file is gone
    t_spit( "$d/a..b/robots.txt", "$BEGIN\nx\n$END\n" );             # it now holds one block
    unlink "$d/c/robots.txt";
    rmdir "$d/c";                                                     # its root is gone
    open my $lf, '>>', "$d/lazysite/robots/left.list" or die;
    print {$lf} "..\n../etc\nghost\n/abs\n";                          # entries that name no root
    close $lf;
    my $was = t_slurp("$d/lazysite/robots/left.list");

    # status and write never rewrite the list; they only decide which entries apply
    my $st = act( 'status', $d );
    ok( $st->{ok}, 'status ok' ) or diag explain $st;
    is( t_slurp("$d/lazysite/robots/left.list"), $was, 'status leaves the left list exactly as it was' );
    my %by = map { $_->{root} => $_ } @{ $st->{roots} };
    is( $by{'.'}{state}, 'left', 'the live entry is left' );
    isnt( $by{'a..b'}{state}, 'left', 'an entry whose file now holds a block does not apply' );
    is( $by{b}{state}, 'absent', 'nor one whose file is gone: it is written next' );
    my $wr = act( 'write', $d );
    ok( $wr->{ok}, 'write ok' ) or diag explain $wr;
    is( t_slurp("$d/lazysite/robots/left.list"), $was, 'write leaves the left list exactly as it was too' );
    ok( -f "$d/b/robots.txt", 'a left root whose file was deleted is written at the next write' );
    is( t_slurp("$d/robots.txt"), "mine\n", 'while the live one is still the operator\'s' );

    # a root that comes back is still left: its file goes, then returns, hand-written
    unlink "$d/b/robots.txt";
    act( 'write', $d );
    unlink "$d/b/robots.txt";
    t_spit( "$d/b/robots.txt", "mine again\n" );
    my $back = act( 'write', $d );
    my %bb = map { $_->{root} => $_ } @{ $back->{roots} };
    is( $bb{b}{state}, 'left', 'a root that comes back hand-written is still left' );
    is( t_slurp("$d/b/robots.txt"), "mine again\n", 'and untouched' );

    # adopt alone removes entries, each for a reason seen in this run
    act( 'adopt', $d, '--choice', 'add' );
    is( t_slurp("$d/lazysite/robots/left.list"), ".\nb\n", 'adopt drops the missing root, the block-holding file and the bad names; keeps the live ones' );
    t_spit( "$d/lazysite/robots/left.list", ".\nzzz\n" );
    act( 'adopt', $d );
    is( t_slurp("$d/lazysite/robots/left.list"), ".\n", 'adopt with no choice drops an entry that names no root' );

    # an error that is not "no such file" keeps the entry
    t_spit( "$d/lazysite/robots/left.list", ".\nb\n" );
    unlink "$d/b/robots.txt";
    chmod 0000, "$d/b";
    SKIP: {
        skip 'the directory is still readable (running as root)', 2 if -r "$d/b";
        act( 'adopt', $d, '--choice', 'add' );
        like( t_slurp("$d/lazysite/robots/left.list"), qr/^b$/m, 'adopt keeps an entry when the directory cannot be read' );
        chmod 0755, "$d/b";
        pass('directory restored');
    }
    chmod 0755, "$d/b";
    act( 'adopt', $d, '--choice', 'add' );
    is( t_slurp("$d/lazysite/robots/left.list"), ".\n", 'once the directory answers "no such file" adopt drops it' );
}

# --- status is a pure read ---------------------------------------------------------------------------------------------------
{
    my $d = mksite();
    t_spit( "$d/robots.txt", "mine\n" );
    act( 'adopt', $d, '--choice', 'leave' );
    t_spit( "$d/lazysite/robots/left.list", ".\nghost\n" );
    open my $lk, '>>', "$d/lazysite/robots/lock" or die "lock: $!";
    flock( $lk, LOCK_EX ) or die;
    my $r;
    {
        local $ENV{LAZYSITE_ROBOTS_LOCK_WAIT} = 0;
        $r = act( 'status', $d );
    }
    ok( $r->{ok} && !$r->{refused}, 'status answers while another action holds the lock' ) or diag explain $r;
    is( t_slurp("$d/lazysite/robots/left.list"), ".\nghost\n", 'and writes nothing' );
    close $lk;
    my $off = mksite( off => 1 );
    t_spit( "$off/lazysite/robots/left.list", "zzz\n" );
    act( 'status', $off );
    is( t_slurp("$off/lazysite/robots/left.list"), "zzz\n", 'status with the extension off writes nothing either' );
    ok( !-e "$off/lazysite/robots/lock", 'and takes no lock' );
}

# --- the disable hook waits longer, and says how to finish --------------------------------------------------------------
{
    my $d = mksite();
    act( 'write', $d );
    open my $lk, '>>', "$d/lazysite/robots/lock" or die "lock: $!";
    flock( $lk, LOCK_EX ) or die;
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        # the manager has taken the conf entry out before the hook runs
        my $c = t_slurp("$d/lazysite/lazysite.conf");
        $c =~ s/extensions:\n  - extensions\/robots\.pl\n//;
        t_spit( "$d/lazysite/lazysite.conf", $c );
        open STDOUT, '>', "$d/out-remove" or exit 127;
        exec $^X, $EXTENSION, '--action', 'remove', '--docroot', $d or exit 127;
    }
    select( undef, undef, undef, 7 );    # past the 5 seconds the others wait
    flock( $lk, LOCK_UN );
    waitpid( $pid, 0 );
    my $o = eval { decode_json( t_slurp("$d/out-remove") ) } || {};
    ok( $o->{ok}, 'remove was still waiting after 5 seconds and then did its work' ) or diag explain $o;
    ok( !-e "$d/robots.txt", 'the block is gone' );
    close $lk;

    my $e = mksite();
    act( 'write', $e );
    open my $lk2, '>>', "$e/lazysite/robots/lock" or die;
    flock( $lk2, LOCK_EX ) or die;
    my $c = t_slurp("$e/lazysite/lazysite.conf");
    $c =~ s/extensions:\n  - extensions\/robots\.pl\n//;
    t_spit( "$e/lazysite/lazysite.conf", $c );
    local $ENV{LAZYSITE_ROBOTS_LOCK_WAIT} = 1;
    my $r = ext( '--action', 'remove', '--docroot', $e );
    ok( !$r->{ok} && $r->{refused}, 'a busy lock refuses remove' );
    like( $r->{error}, qr/block was LEFT/, 'the refusal says the block was left' );
    like( $r->{error}, qr/enable the robots extension and disable it again/, 'and how to finish' );
    ok( -f "$e/robots.txt", 'and the file still holds the block' );
    close $lk2;
}

# --- a link is not followed to the lock, the list or the copies ---------------------------------------------------------------
{
    my $d = mksite();
    t_spit( "$d/robots.txt", "mine\n" );
    my $target = "$d/elsewhere";
    t_spit( $target, "keep\n" );
    symlink $target, "$d/lazysite/robots/lock" or die;
    for my $a ( [ 'write' ], [ 'adopt', '--choice', 'leave' ] ) {
        my $r = act( $a->[0], $d, @{$a}[ 1 .. $#$a ] );
        ok( !$r->{ok}, "$a->[0] is refused with a symlink at the lock" );
        like( $r->{error}, qr/lock file is not a plain file/, 'and says so' );
    }
    is( t_slurp($target), "keep\n", 'the link target is untouched' );
    unlink "$d/lazysite/robots/lock";

    # a symlinked storage folder
    my $e = mksite();
    t_spit( "$e/robots.txt", "mine\n" );
    my $real = "$e/real-robots";
    make_path($real);
    rmdir "$e/lazysite/robots";
    unlink "$e/lazysite/robots";
    symlink $real, "$e/lazysite/robots" or die;
    my $r2 = act( 'adopt', $e, '--choice', 'leave' );
    ok( !$r2->{ok}, 'adopt is refused with a symlink at lazysite/robots' );
    like( $r2->{error}, qr/storage folder is a symbolic link/, 'and says so' );
    ok( !-e "$real/left.list" && !-e "$real/lock", 'nothing was written through it' );

    # left.list is replaced by rename, never written through
    my $f = mksite();
    t_spit( "$f/robots.txt", "mine\n" );
    t_spit( "$f/elsewhere", "keep\n" );
    symlink "$f/elsewhere", "$f/lazysite/robots/left.list" or die;
    act( 'adopt', $f, '--choice', 'leave' );
    is( t_slurp("$f/elsewhere"), "keep\n", 'a symlink at left.list is not written through' );
    ok( !-l "$f/lazysite/robots/left.list", 'it is replaced by a plain file' );
    is( join( '|', _left($f) ), '.', 'which holds the entry' );
}

# --- the kept-copy folder -------------------------------------------------------------------------------------------------------
{
    my $d = mksite();
    t_spit( "$d/robots.txt", "mine\n" );
    my $real = "$d/other";
    make_path($real);
    symlink $real, "$d/lazysite/robots/replaced" or die;
    my $r = act( 'adopt', $d, '--choice', 'replace' );
    ok( !$r->{ok}, 'replace is refused when the copies folder is a symlink' );
    like( $r->{roots}[0]{why}, qr/folder for the kept copy is a symbolic link/, 'and says so' );
    like( $r->{roots}[0]{why}, qr/robots\.txt is not replaced/, 'that the file was not replaced' );
    is( t_slurp("$d/robots.txt"), "mine\n", 'the file is kept' );
    my @in = glob("$real/*");
    is( scalar @in, 0, 'and nothing was written through the link' );
    like( $r->{message}, qr/the site's own robots\.txt|robots\.txt/, 'the message is plain' );
    my $q = act( 'adopt', $d );
    unlike( $q->{conflicts}[0] // '', qr/\A\.:/, 'the question names the docroot without a bare dot' );
    like( $q->{conflicts}[0] // '', qr/\Athe site's own robots\.txt: hand-written/, 'as "the site\'s own robots.txt"' );
    like( $q->{message}, qr/for a choice: the site's own robots\.txt\./, 'in the sentence too' );
    is( $q->{roots}[0]{root}, '.', 'while the roots list keeps the label' );
}

# --- one lock ----------------------------------------------------------------------------------------------------------------------
{
    my $d    = mksite();
    my $hand = "mine\n";
    t_spit( "$d/robots.txt", $hand );
    open my $lk, '>>', "$d/lazysite/robots/lock" or die "lock: $!";
    flock( $lk, LOCK_EX ) or die;
    {
        local $ENV{LAZYSITE_ROBOTS_LOCK_WAIT} = 1;
        for my $a ( [ 'write' ], [ 'adopt', '--choice', 'leave' ] ) {
            my $r = act( $a->[0], $d, @{$a}[ 1 .. $#$a ] );
            ok( !$r->{ok} && $r->{refused}, "$a->[0] is refused while the lock is held" ) or diag explain $r;
            like( $r->{error}, qr/Another robots action is running/, 'with a plain sentence' );
        }
        t_spit( "$d/robots.txt", $hand );
    }
    is( join( '|', _left($d) ), '', 'and nothing was changed' );

    # Two runs that wait their turn: neither is lost.
    local $ENV{LAZYSITE_ROBOTS_LOCK_WAIT} = 20;
    my @pid;
    for my $job ( [ 'out1', 'adopt', '--choice', 'leave' ], [ 'out2', 'write' ] ) {
        my ( $out, $action, @more ) = @$job;
        my $pid = fork;
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            open STDOUT, '>', "$d/$out" or exit 127;
            exec $^X, $EXTENSION, '--action', $action, @more, '--docroot', $d or exit 127;
        }
        push @pid, $pid;
    }
    select( undef, undef, undef, 0.5 );    # let both reach the lock
    flock( $lk, LOCK_UN );
    waitpid( $_, 0 ) for @pid;
    my $o1 = eval { decode_json( t_slurp("$d/out1") ) } || {};
    my $o2 = eval { decode_json( t_slurp("$d/out2") ) } || {};
    ok( $o1->{ok} && $o2->{ok}, 'both runs completed once the lock was free' ) or diag explain [ $o1, $o2 ];
    is( join( '|', _left($d) ), '.', 'the leave was kept' );
    is( t_slurp("$d/robots.txt"), $hand, 'and the left file is the operator\'s' );
    close $lk;
}

# --- remove is the disable hook: refused while the extension is on --------------------------------------------------------------------
{
    my $d = mksite();
    act( 'write', $d );
    my $before = t_slurp("$d/robots.txt");
    my $r = ext( '--action', 'remove', '--docroot', $d );
    ok( !$r->{ok}, 'remove while the extension is on is refused' );
    like( $r->{error}, qr/switched off/, 'saying when it is done' );
    is( t_slurp("$d/robots.txt"), $before, 'and the file is as it was' );
}

# --- a site_url that is not an address -------------------------------------------------------------------------------------------------
for my $u ( 'https://exa mple.org', 'https://example.org #x', 'https://example.org#frag', "https://exa\rmple.org", 'https://example.org\nDisallow: /', 'ftp://example.org', 'https://-bad.example.org/x y' ) {
    my $d = mksite( site_url => $u );
    act( 'write', $d );
    my $c = t_slurp("$d/robots.txt");
    ( my $show = $u ) =~ s/\r/\\r/g;
    unlike( $c, qr/^Sitemap:/m, "site_url '$show': no Sitemap line" );
    my @bad = grep { !( /\A#/ || /\AUser-agent: [A-Za-z0-9][A-Za-z0-9._-]*\z/ || /\ADisallow: \/\z/ || /\AContent-Signal: search=yes, (?:ai-input=(?:yes|no), )?ai-train=(?:yes|no)\z/ || /\A\z/ ) } split /\n/, $c;
    is_deeply( \@bad, [], "site_url '$show': every line is one the block writes" );
}

# --- an unwritable root --------------------------------------------------------------------------------------------------------------------
{
    my $d = mksite( conf => "alias_hosts: shop.example.org\nalias.shop.example.org.content_root: shop\n" );
    make_path("$d/shop");
    act( 'write', $d );
    my $shop = t_slurp("$d/shop/robots.txt");
    t_spit( "$d/lazysite/robots/robots.conf", "allow_training: true\n" );
    isnt( $>, 0, 'the test runs as a user a directory mode binds' );
    chmod 0555, "$d/shop";
    my $r = act( 'write', $d );
    chmod 0755, "$d/shop";
    my %by = map { $_->{root} => $_ } @{ $r->{roots} };
    is( $by{shop}{state}, 'refused', 'a root whose directory cannot be written is refused' );
    like( $by{shop}{why}, qr/temporary file/, 'and the reason is named' );
    is( t_slurp("$d/shop/robots.txt"), $shop, 'its old file is intact' );
    opendir my $dh, "$d/shop" or die;
    my @tmp = grep { /\.tmp\z/ } readdir $dh;
    closedir $dh;
    is_deeply( \@tmp, [], 'no temporary file is left' );
    is( $by{'.'}{state}, 'written', 'the other root is still written' );
    ok( !$r->{ok}, 'and the answer is not ok' );
}

# --- a file with lone CR line ends ------------------------------------------------------------------------------------------------------------
{
    my $d  = mksite();
    my $cr = "User-agent: *\rDisallow: /a\r";
    t_spit( "$d/robots.txt", $cr );
    act( 'adopt', $d, '--choice', 'add' );
    my $x = t_slurp("$d/robots.txt");
    is( substr( $x, 0, length $cr ), $cr, 'CR: the original bytes are kept' );
    my $blk = substr( $x, length $cr );
    unlike( $blk, qr/\n/, 'CR: the block has no line feed' );
    like( $blk, qr/\A\Q$BEGIN\E\r/, 'CR: it opens with the BEGIN line and a CR' );
    is( act( 'status', $d )->{roots}[0]{state}, 'written', 'CR: the block is found' );
    t_spit( "$d/lazysite/robots/robots.conf", "allow_training: true\n" );
    act( 'write', $d );
    my $y = t_slurp("$d/robots.txt");
    is( substr( $y, 0, length $cr ), $cr, 'CR: a rewrite keeps the operator\'s lines' );
    unlike( $y, qr/\n/, 'CR: and still no line feed' );
    act( 'remove', $d );
    is( t_slurp("$d/robots.txt"), $cr, 'CR: remove leaves exactly the operator\'s bytes' );

    my $e = mksite();
    t_spit( "$e/robots.txt", "a\rb" );
    act( 'adopt', $e, '--choice', 'add' );
    like( t_slurp("$e/robots.txt"), qr/\Aa\rb\r\Q$BEGIN\E\r/, 'CR: a last line with no end gets a CR' );
}

# --- the document names three settings, the search names and CCBot --------------------------------------------------------------
{
    my $doc = t_slurp("$ROOT/starter/lazysite/templates/docs/robots.md");
    like( $doc, qr/There are three choices/, 'the document says three choices' );
    unlike( $doc, qr/There are two choices/, 'and no longer two' );
    for my $k (qw(allow_training allow_search allow_agents)) { like( $doc, qr/^`\Q$k\E` \(default: (?:on|off)\)$/m, "the document names $k with its default" ) }
    like( $doc, qr/^`allow_search` \(default: on\)$/m, 'allow_search is on by default in the document' );
    for my $n ( names('search'), 'CCBot' ) { like( $doc, qr/`\Q$n\E`/, "the document names $n" ) }
    like( $doc, qr/2026-12-25/, 'the document shows the release of the list' );
    like( $doc, qr/ByteDance, Cohere and Microsoft/, 'the document says where the three vendors stand' );
}

# --- the document that said regenerate-registries clears robots.txt -------------------------------------------------------------------------------
{
    my $doc = t_slurp("$ROOT/starter/lazysite/templates/docs/ai-briefing-publishing.md");
    unlike( $doc, qr/regenerate-registries`\s+clears\s+`sitemap\.xml`,\s+`llms\.txt`,\s+`robots\.txt`/s,
        'the briefing no longer says regenerate-registries clears robots.txt' );
    like( $doc, qr/regenerate-registries.{0,300}never deletes a file in the document\s+root/s, 'and says it never deletes a file in the docroot' );
}

done_testing();
