#!/usr/bin/perl
# lazysite-site-create.pl - make a site from a brief (SM1361, "create from a brief").
#
# A brief is one JSON file saying what a new site is: its name, the layout and
# theme it wears, who owns it, the pages it opens with, and any rows a wizard
# preloads. This tool applies it to an INSTALLED site (a container's `add` or
# `lazysite provision` makes the site; this fills it), and prints what it made.
# `lazysite-sites create NAME DOMAIN BRIEF` runs `add` and then this.
#
# Usage:
#   lazysite-site-create.pl --docroot D --brief FILE [--catalogue DIR] [--dry-run]
#     --catalogue DIR  a read-only folder of layouts (DIR/LAYOUT/layout.json ...); a
#                      layout the brief names that the site lacks is copied from it.
#
# The brief (every key optional; a key not listed here is refused, so a typo is
# never silently ignored):
#   { "site_name": "Cafe Roma",
#     "layout": "LAYOUT", "theme": "THEME",          (installed on the site)
#     "owner": "jo",                                  (a sysop account, no password)
#     "pages": [ { "path": "index.md", "content": "..." },
#                { "path": "menu.md",  "file": "pages/menu.md" } ],
#     "data":  { "TABLE": [ { "field": "value" }, ... ] } }
#
# It is repeatable. What is already as the brief says is `kept`: the same site
# name, the active layout and theme, an existing owner account (no second
# claim link is issued), a page with identical bytes, a table that already has
# rows. A page that exists with DIFFERENT bytes is a conflict, and the tool
# refuses (it never overwrites a page an owner may have edited), naming every
# one, before it writes anything. The same is true of a layout that is not
# installed, an unknown table, a page the engine's validator refuses, and any
# unreadable brief.
#
# Exit 0 done (or, with --dry-run, would be); 1 refused, nothing changed (a
# step that fails after another has written undoes what this run made); 2 usage.
use strict;
use warnings;
use Cwd            ();
use File::Basename qw(dirname basename);
use File::Path     qw(make_path);
use JSON::PP       ();

BEGIN {
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}
use Lazysite::Paths   ();
use Lazysite::Private ();

my $TOOLS = dirname( Cwd::abs_path(__FILE__) );

sub usage {
    my ($rc) = @_;
    open my $fh, '<', __FILE__ or exit 2;
    while (<$fh>) {
        next if $. == 1;
        last unless /^# ?(.*)$/;
        print { $rc ? *STDERR : *STDOUT } "$1\n";
    }
    exit $rc;
}

sub refuse {
    my (@why) = @_;
    print {*STDERR} "lazysite-site-create: $_\n" for @why;
    print {*STDERR} "nothing was changed.\n";
    exit 1;
}

my ( $docroot, $brief_file, $dry, $catalogue );
while (@ARGV) {
    my $a = shift @ARGV;
    if    ( $a eq '--docroot' ) { $docroot    = shift @ARGV }
    elsif ( $a eq '--brief' )   { $brief_file = shift @ARGV }
    elsif ( $a eq '--dry-run' ) { $dry        = 1 }
    elsif ( $a eq '--catalogue' ) { $catalogue = shift @ARGV }
    else                        { print {*STDERR} "lazysite-site-create: unknown argument '$a'\n"; usage(2) }
}
usage(2) unless defined $docroot && length $docroot && defined $brief_file && length $brief_file;
$docroot =~ s{/+\z}{};
refuse("refusing to run as root: what it makes would be root's. Run it as the site's user.") if $> == 0;

my $lz = Lazysite::Paths::lazysite_dir($docroot);
refuse("no installed site at $docroot ($lz/lazysite.conf is missing); make the site first (lazysite-sites add, or lazysite provision)")
    unless -f "$lz/lazysite.conf";

open my $bf, '<:raw', $brief_file or refuse("cannot read the brief $brief_file: $!");
my $raw = do { local $/; <$bf> };
close $bf;
my $brief = eval { JSON::PP::decode_json($raw) };
refuse("the brief $brief_file is not valid JSON: " . ( $@ =~ s/ at .*//sr ) ) unless ref $brief eq 'HASH';

my %KNOWN = map { $_ => 1 } qw(site_name layout theme owner pages data);
my @unknown = grep { !$KNOWN{$_} } sort keys %$brief;
refuse( "the brief has a key this tool does not know: " . join( ', ', @unknown ) . " (known: " . join( ', ', sort keys %KNOWN ) . ")" )
    if @unknown;

# ---- plan: every check, nothing written ----

my @problems;
my @plan;    # [ kind, text ]

sub conf_value {
    my ($key) = @_;
    open my $fh, '<', "$lz/lazysite.conf" or return undef;
    while (<$fh>) { return $1 if /^\Q$key\E\s*:\s*(.*?)\s*$/ }
    return undef;
}

my $name = $brief->{site_name};
if ( defined $name ) {
    if ( ref $name || $name !~ /\S/ || $name =~ /[\r\n]/ || length $name > 200 ) {
        push @problems, 'site_name must be one line of text (up to 200 characters)';
    }
    elsif ( ( conf_value('site_name') // '' ) eq $name ) { push @plan, [ kept => "site_name '$name'" ] }
    else                                                  { push @plan, [ set  => "site_name '$name'" ] }
}

my ( $cur_layout, $cur_theme ) = ( conf_value('layout') // '', conf_value('theme') // '' );
my ( $layout, $theme ) = map { $brief->{$_} } qw(layout theme);
for my $v ( [ layout => $layout ], [ theme => $theme ] ) {
    next unless defined $v->[1];
    push @problems, "$v->[0] must be a name (letters, digits, - and _)" if ref $v->[1] || $v->[1] !~ /^[A-Za-z0-9_-]+$/;
}
if ( !@problems && ( defined $layout || defined $theme ) ) {
    my $l = defined $layout ? $layout : $cur_layout;
    if ( !length $l ) {
        push @problems, 'theme named, and the site has no active layout: name the layout too';
    }
    elsif ( !-d "$lz/layouts/$l" && !( defined $catalogue && -f "$catalogue/$l/layout.json" ) ) {
        push @problems, "layout '$l' is not installed on this site"
            . ( defined $catalogue ? " and the catalogue $catalogue has no layout of that name" : '; give --catalogue DIR (a folder of layouts), or install it from the manager\'s Layouts page, then run this again' );
    }
    elsif ( defined $theme && !-d "$lz/layouts/$l/themes/$theme" && !( !-d "$lz/layouts/$l" && -d "$catalogue/$l/themes/$theme" ) ) {
        push @problems, "theme '$theme' is not installed under layout '$l'";
    }
    else {
        my $t = defined $theme ? $theme : $cur_theme;
        if ( $l eq $cur_layout && $t eq $cur_theme ) { push @plan, [ kept => "layout $l, theme $t" ] }
        else {
            push @plan, [ install => "layout $l, copied from the catalogue", $l ] unless -d "$lz/layouts/$l";
            push @plan, [ set => "layout $l" . ( length $t ? ", theme $t" : '' ), $l, $t ];
        }
    }
}

my $owner = $brief->{owner};
if ( defined $owner ) {
    if ( ref $owner || $owner !~ /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/ ) {
        push @problems, 'owner must be an account name (letters, digits, . _ -, up to 64)';
    }
    else {
        my $has = 0;
        if ( open my $uf, '<', "$lz/auth/users" ) {
            while (<$uf>) { $has = 1 if /^\Q$owner\E:/ }
            close $uf;
        }
        push @plan, [ ( $has ? 'kept' : 'make' ), "owner account '$owner'" . ( $has ? ' (already there)' : ' (a sysop, with a single-use link to set a password)' ) ];
    }
}

my @pages;
if ( defined $brief->{pages} ) {
    if ( ref $brief->{pages} ne 'ARRAY' ) { push @problems, 'pages must be a list' }
    else {
        require Lazysite::Validate;
        my %seen;
        my $i = 0;
        for my $pg ( @{ $brief->{pages} } ) {
            $i++;
            if ( ref $pg ne 'HASH' ) { push @problems, "pages[$i] must be an object with a path and content or file"; next }
            my $path = $pg->{path};
            if ( !defined $path || ref $path || $path !~ m{\A[A-Za-z0-9_][A-Za-z0-9_./-]*\.md\z}
                || $path =~ m{(?:\A|/)\.\.?(?:/|\z)} || $path =~ m{(?:\A|/)\.} || $path =~ m{\A(?:lazysite|manager|cgi-bin)(?:/|\z)} )
            {
                push @problems, "pages[$i]: '" . ( $path // '' ) . "' is not a page path (a relative .md path, outside lazysite/, manager/ and cgi-bin/, with no hidden or .. part)";
                next;
            }
            if ( $seen{$path}++ ) { push @problems, "pages: '$path' is listed twice"; next }
            if ( ( defined $pg->{content} ? 1 : 0 ) == ( defined $pg->{file} ? 1 : 0 ) ) {
                push @problems, "page '$path': give content or file, one of them";
                next;
            }
            my $text;
            if ( defined $pg->{content} ) {
                $text = $pg->{content};
                if ( ref $text ) { push @problems, "page '$path': content must be text"; next }
            }
            else {
                my $f = $pg->{file};
                if ( ref $f || $f =~ m{\A/} || $f =~ m{(?:\A|/)\.\.(?:/|\z)} ) {
                    push @problems, "page '$path': file must be a path inside the brief's folder";
                    next;
                }
                my $abs = dirname( Cwd::abs_path($brief_file) ) . "/$f";
                my $pf;
                if ( !open $pf, '<:raw', $abs ) { push @problems, "page '$path': cannot read $f: $!"; next }
                $text = do { local $/; <$pf> };
                close $pf;
            }
            utf8::encode($text) if utf8::is_utf8($text);
            my $v = Lazysite::Validate::validate_content( content => $text, docroot => $docroot, path => $path );
            if ( !$v->{valid} ) {
                push @problems, "page '$path': " . join( '; ', map { "$_->{kind}: $_->{message}" } @{ $v->{issues} } );
                next;
            }
            my ( $abs, $tree ) = Lazysite::Private::resolve_for_write( $docroot, $path );
            $abs //= "$docroot/$path";
            if ( -e $abs ) {
                open my $ef, '<:raw', $abs or do { push @problems, "page '$path': cannot read what is there: $!"; next };
                my $have = do { local $/; <$ef> };
                close $ef;
                if ( $have eq $text ) { push @plan, [ kept => "page $path" ] }
                else { push @problems, "page '$path' exists and differs from the brief's; it is not overwritten (delete it, or take it out of the brief)" }
                next;
            }
            push @plan, [ page => "page $path", $abs, $text ];
        }
    }
}

my @tables;
if ( defined $brief->{data} ) {
    if ( ref $brief->{data} ne 'HASH' ) { push @problems, 'data must be an object of table name to rows' }
    else {
        require Lazysite::Data::Tables;
        for my $tbl ( sort keys %{ $brief->{data} } ) {
            my $rows = $brief->{data}{$tbl};
            if ( ref $rows ne 'ARRAY' || grep { ref $_ ne 'HASH' } @$rows ) { push @problems, "data '$tbl': rows must be a list of objects"; next }
            if ( !-f "$lz/db/tables/$tbl.yaml" ) { push @problems, "data '$tbl': the site declares no table of that name ($lz/db/tables/$tbl.yaml)"; next }
            my $r = Lazysite::Data::Tables::read_rows( $docroot, $tbl, as => 'operator' );
            if ( !$r->{ok} ) { push @problems, "data '$tbl': the table cannot be read: " . ( $r->{error} // 'unknown' ); next }
            my $have = scalar @{ $r->{rows} || [] };
            if ($have) { push @plan, [ kept => "data $tbl ($have rows already)" ] }
            else       { push @plan, [ rows => "data $tbl (" . scalar(@$rows) . " rows)", $tbl, $rows ] }
        }
    }
}

refuse(@problems) if @problems;

sub report {
    printf "%s %s\n", ( $_->[0] eq 'kept' ? 'kept   ' : $dry ? 'would  ' : 'made   ' ), $_->[1] for @plan;
}
if ($dry) { report(); print "dry run: nothing written\n"; exit 0 }

# ---- apply: data, pages, then the conf and the layout, then the owner ----

my ( @made_files, @made_rows, @made_dirs, $old_name );
sub undo {
    File::Path::remove_tree($_) for @made_dirs;
    unlink $_ for @made_files;
    set_conf( 'site_name', $old_name ) if defined $old_name;
    for my $r (@made_rows) { eval { Lazysite::Data::Tables::delete_row( $docroot, $r->[0], $r->[1], as => 'operator', actor => 'system:site-create' ) } }
}
sub fail_undo {
    my ($why) = @_;
    undo();
    print {*STDERR} "lazysite-site-create: $why\n";
    print {*STDERR} "what this run made was undone.\n";
    exit 1;
}

for my $p ( grep { $_->[0] eq 'rows' } @plan ) {
    my ( undef, undef, $tbl, $rows ) = @$p;
    for my $row (@$rows) {
        my $r = Lazysite::Data::Tables::insert_row( $docroot, $tbl, $row, actor => 'system:site-create' );
        fail_undo("data '$tbl': a row was refused: " . ( $r->{error} // 'unknown' ) ) unless $r->{ok};
        push @made_rows, [ $tbl, $r->{key} ];
    }
}
for my $p ( grep { $_->[0] eq 'page' } @plan ) {
    my ( undef, undef, $abs, $text ) = @$p;
    make_path( dirname($abs) ) unless -d dirname($abs);
    open my $out, '>:raw', $abs or fail_undo("cannot write $abs: $!");
    print {$out} $text;
    close $out or fail_undo("cannot write $abs: $!");
    push @made_files, $abs;
}

for my $p ( grep { $_->[0] eq 'set' && $_->[1] =~ /^site_name/ } @plan ) {
    $old_name = conf_value('site_name') // '';
    set_conf( 'site_name', $name ) or fail_undo("cannot write $lz/lazysite.conf: $!");
}

if ( my ($ip) = grep { $_->[0] eq 'install' } @plan ) {
    my $l = $ip->[2];
    system( 'cp', '-R', '--no-preserve=ownership', "$catalogue/$l", "$lz/layouts/$l" ) == 0
        or do { File::Path::remove_tree("$lz/layouts/$l"); fail_undo("cannot copy layout '$l' from the catalogue") };
    push @made_dirs, "$lz/layouts/$l";
}

if ( my ($p) = grep { $_->[0] eq 'set' && $_->[1] =~ /^layout/ } @plan ) {
    require Lazysite::Manager::Themes;
    require Lazysite::Manager::Common;
    require Lazysite::Manager::Files;
    no warnings 'once';
    $Lazysite::Manager::Themes::DOCROOT      = $docroot;
    $Lazysite::Manager::Themes::LAZYSITE_DIR = $lz;
    $Lazysite::Manager::Themes::auth_user    = 'system:site-create';
    $Lazysite::Manager::Themes::action       = 'cli';
    $Lazysite::Manager::Common::DOCROOT      = $docroot;
    $Lazysite::Manager::Files::DOCROOT       = $docroot;
    $Lazysite::Manager::Files::LOCK_DIR      = "$lz/locks";
    make_path("$lz/locks") unless -d "$lz/locks";
    my ( $l, $t ) = @{$p}[ 2, 3 ];
    my $r = Lazysite::Manager::Themes::action_layout_activate( $l, ( length $t ? { theme => $t } : {} ) );
    fail_undo( "the layout was not activated: " . ( $r->{error} // 'unknown' ) ) unless $r->{ok};
}

if ( grep { $_->[0] eq 'make' } @plan ) {
    my @cmd = ( $^X, "$TOOLS/lazysite-users.pl", '--docroot', $docroot, 'setup-sysop', '--user', $owner );
    report();
    print "\n";
    my $rc = system(@cmd);
    fail_undo("the owner account was not made (lazysite-users exit " . ( $rc >> 8 ) . ")") if $rc;
}
report() unless grep { $_->[0] eq 'make' } @plan;
exit 0;

# One `key: value` line of the site conf, replaced or appended.
sub set_conf {
    my ( $key, $val ) = @_;
    my $f = "$lz/lazysite.conf";
    open my $in, '<:raw', $f or return 0;
    my @lines = <$in>;
    close $in;
    my $done = 0;
    for (@lines) { if ( /^\Q$key\E\s*:/ ) { $_ = "$key: $val\n"; $done = 1; last } }
    push @lines, "$key: $val\n" unless $done;
    my $tmp = "$f.create.$$";
    open my $out, '>:raw', $tmp or return 0;
    print {$out} @lines;
    close $out or return 0;
    my $mode = ( stat $f )[2];
    chmod $mode & 07777, $tmp if defined $mode;
    return rename $tmp, $f;
}
