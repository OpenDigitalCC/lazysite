#!/usr/bin/perl
# SM1528: a folder with a space in its name could be made and never opened.
#
# A confined account made "Alone Together" in the manager (mkdir keeps the
# space, validate_path accepts it), then listing it failed:
#
#   '<folder>/AloneTogether' is not a listable folder
#
# because `list` stripped every character outside [a-zA-Z0-9/_.-] before it
# looked, so it asked for a folder the user never typed and named that one in
# the refusal. Every other files action went through validate_path and kept
# the space. This file holds the one rule: a name is taken as sent or refused,
# never rewritten, and the same set of characters is good for list, read,
# rename (move), copy and delete.
#
# Also the three words of the "not a listable folder" refusal (R3): it names
# the path as given and says which cause applies.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Manager::Common qw(validate_path);
use Lazysite::Manager::Files;

my $d = site_tempdir();
make_path( "$d/content", "$d/lazysite/auth", "$d/lazysite/locks" );

no warnings 'once';
$Lazysite::Manager::Files::DOCROOT  = $d;
$Lazysite::Manager::Files::LOCK_DIR = "$d/lazysite/locks";
$Lazysite::Manager::Common::DOCROOT = $d;
$Lazysite::Auth::Acl::DOCROOT       = $d;
use warnings 'once';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

# The old strip removed these: a space, a parenthesis, an apostrophe, a comma,
# an ampersand, an accented letter. Each is a name validate_path accepts.
my @NAMES = ( 'Alone Together', 'Plans (2026)', "Bob's pages", 'Smith, Jones', 'Q&A', "Caf\xc3\xa9" );

for my $name (@NAMES) {
    subtest "a folder named '$name'" => sub {
        my $dir = "/content/$name";

        my $m = Lazysite::Manager::Files::action_mkdir( $dir, 'tester' );
        ok( $m->{ok}, 'mkdir makes it' ) or diag explain $m;

        my $l = Lazysite::Manager::Files::action_list($dir);
        ok( $l->{ok}, 'list opens it' ) or diag explain $l;
        is( $l->{path}, $dir, '...and reports the path it was asked' );

        my $w = Lazysite::Manager::Files::action_save( "$dir/note.md", 'tester', "---\ntitle: n\n---\nbody\n" );
        ok( $w->{ok}, 'a file saves into it' ) or diag explain $w;
        my $l2 = Lazysite::Manager::Files::action_list("$dir/");
        is( ( join ',', map { $_->{name} } @{ $l2->{entries} || [] } ), 'note.md', 'list shows the file, with a trailing slash too' );

        my $r = Lazysite::Manager::Files::action_read( "$dir/note.md", 'tester' );
        ok( $r->{ok}, 'read opens a file inside it' ) or diag explain $r;

        my $mv = Lazysite::Manager::Files::action_move( $dir, "/content/Renamed $name", 'tester' );
        ok( $mv->{ok}, 'rename (move) takes it' ) or diag explain $mv;
        my $l3 = Lazysite::Manager::Files::action_list("/content/Renamed $name");
        ok( $l3->{ok}, '...and the new name lists' ) or diag explain $l3;
        ok( !Lazysite::Manager::Files::action_list($dir)->{ok}, '...and the old one is gone' );

        my $cp = Lazysite::Manager::Files::action_copy( "/content/Renamed $name/note.md", "/content/Renamed $name/copy.md", 'tester' );
        ok( $cp->{ok}, 'copy works inside it' ) or diag explain $cp;

        for my $f (qw(note.md copy.md)) {
            ok( Lazysite::Manager::Files::action_delete( "/content/Renamed $name/$f", 'tester' )->{ok}, "delete takes $f out of it" );
        }
        my $del = Lazysite::Manager::Files::action_delete( "/content/Renamed $name", 'tester' );
        ok( $del->{ok}, 'delete removes it (once its files are deleted)' ) or diag explain $del;
        ok( !-e "$d/content/Renamed $name", '...from disk' );
    };
}

# --- the one rule refuses what it refuses, by naming the character ----------
subtest 'a control character is refused by name, on list and on every other action' => sub {
    my $nl = Lazysite::Manager::Files::action_list("/content/a\nb");
    is( $nl->{ok}, 0, 'list refuses a newline' );
    like( $nl->{error}, qr/newline character \(U\+000A\)/, '...naming the character' );
    like( $nl->{error}, qr/a\\x0Ab/, '...and showing the path with it made visible' );

    my $nul = validate_path("/content/a\0b");
    is( $nul->{ok}, 0, 'validate_path refuses a NUL' );
    like( $nul->{error}, qr/NUL character \(U\+0000\)/, '...naming it' );

    for my $act (qw(action_mkdir action_read action_delete)) {
        my $r = Lazysite::Manager::Files->can($act)->( "/content/x\ty", 'tester' );
        is( $r->{ok}, 0, "$act refuses a tab" );
        like( $r->{error} // '', qr/tab character \(U\+0009\)/, '...naming it' );
    }
    is( $nl->{kind}, 'invalid-path', 'the kind is the existing one' );
};

# --- R3: the three words of the not-listable refusal -----------------------
subtest 'the not-listable refusal says which cause applies' => sub {
    make_path("$d/content/real");
    spit( "$d/content/real/f.md", "---\ntitle: f\n---\nx\n" );

    my $gone = Lazysite::Manager::Files::action_list('/content/No Such Folder');
    is( $gone->{ok},   0,              'a folder that is not there is refused' );
    is( $gone->{kind}, 'invalid-path', '...with the unchanged kind' );
    like( $gone->{error}, qr{'/content/No Such Folder' is not a listable folder: it does not exist},
        'the path as given, and the cause: it does not exist' );
    like( $gone->{error}, qr{[Cc]reate it first .*action=mkdir with path=/content/No Such Folder},
        '...and how to create it' );
    unlike( $gone->{error}, qr/NoSuchFolder/, '...and never a path the user did not type' );
    like( $gone->{audit_detail}, qr{invalid-path: '/content/No Such Folder' is not a listable folder: it does not exist},
        'the audit row says the same' );

    my $file = Lazysite::Manager::Files::action_list('/content/real/f.md');
    like( $file->{error}, qr{'/content/real/f\.md' is not a listable folder: it is a file, not a folder},
        'a file where a folder was asked says so' );

    # A symlink out of the site: the cause is the resolution, not absence.
    my $outside = "$d.outside";
    make_path($outside);
    if ( symlink $outside, "$d/content/escape" ) {
        my $esc = Lazysite::Manager::Files::action_list('/content/escape');
        like( $esc->{error}, qr{'/content/escape' is not a listable folder: it resolves outside the site \(through a symlink or a mount\)},
            'a folder that resolves outside the site says so' );
        unlink "$d/content/escape";
    }

    # An account confined to one folder, asked for another: the scope's own
    # folders are named, and the owner is the one to ask.
    my $out = Lazysite::Manager::Files::action_list( '/content/elsewhere', scopes => ['content/mine'] );
    is( $out->{ok}, 0, 'a folder outside the account\'s scope that is not there is refused' );
    like( $out->{error}, qr{'/content/elsewhere' is not a listable folder: it is outside the folders this account may use \(content/mine/\)},
        'the cause is the scope, and the scope is named' );
    like( $out->{error}, qr/ask them to widen it/, '...and the owner is the one to ask' );
    like( $out->{error}, qr{Domains -> Add domain is an operator action}, '...and a whole new site is an operator action' );
    is( $out->{kind}, 'invalid-path', 'the kind is unchanged' );
};

done_testing();
