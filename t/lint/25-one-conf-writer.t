#!/usr/bin/perl
# SM255 (completion): lazysite.conf has exactly ONE writer.
#
# WHY THIS EXISTS. SM255 unified the two writers it found - config-set's and the
# domain verbs' - and its commit message asserted that all callers now shared a
# single path. That assertion was wrong: Lazysite::Manager::Extensions wrote the
# same file twice more by hand, once without committing and once with a private
# commit of its own, which is precisely the split SM255 set out to remove. It
# reached main and was caught by an unrelated test, three commits later.
#
# The lesson is not "look harder next time". A property asserted in a commit
# message is worth nothing; a property a test enforces cannot silently stop being
# true. So: no module may write lazysite.conf except Common's writer, and no
# module may commit that path itself.
#
# WHAT COUNTS AS A WRITE. Opening the path for output, or handing it to
# write_file_checked / a rename. Reads are fine and common - plenty of code
# parses the conf, and this test must not make that awkward.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);
use File::Find ();

my $root = repo_root();

# Common owns the writer; Git owns the commit primitive. The extension that
# implements content history legitimately manages its own conf key at
# adoption time, before the writer is reachable.
my %EXEMPT = (
    'lib/Lazysite/Manager/Common.pm' => 'owns the single writer',
    'lib/Lazysite/Git.pm'            => 'owns the commit primitive',

    # Builds a throwaway site in a temp dir to measure against. There is no
    # live conf to lock against and no history to record into - it is creating
    # the file, not editing one.
    'tools/bench.pl' => 'creates a benchmark fixture, not a live site conf',

    # SM1643: the lab measurement harness, the same case: it writes the conf of a
    # throwaway site it makes under /var/tmp on the lab VM and removes at the end.
    'tools/spike/sm1643/bench.pl' => 'creates a measurement fixture, not a live site conf',
);

my @sources;
File::Find::find(
    { no_chdir => 1,
        wanted => sub {
            return unless /\.(?:pm|pl)\z/;
            # Matched on the path below $root: the checkout itself may sit under
            # a tmp/ (a git worktree, the release staging clone in /tmp).
            ( my $rel = $File::Find::name ) =~ s{\A\Q$root\E}{};
            return if $rel =~ m{/(?:t|tmp|dist|man|node_modules)/};
            push @sources, $File::Find::name;
        },
    },
    "$root/lib",
    "$root/tools",
    "$root/lazysite-processor",    # SM944: the processor's parts
    ( -d "$root/extensions" ? "$root/extensions" : () ),
);
# The CGI entry points live at the top level, not under lib/.
push @sources, grep { -f } map { "$root/$_" } qw(
    lazysite-manager-api.pl lazysite-mcp.pl lazysite-dav.pl
    lazysite-processor.pl install.pl
);

ok( scalar @sources, 'found sources to scan' );
ok( ( grep { m{/lib/Lazysite/Manager/Common\.pm\z} } @sources ),
    'and the scan reaches lib/, not only the top-level scripts' );

my ( @writers, @committers );
for my $file (@sources) {
    my $rel = $file;
    $rel =~ s{\A\Q$root\E/}{};
    next if $EXEMPT{$rel};

    open my $fh, '<', $file or die "$file: $!";
    my $src = do { local $/; <$fh> };
    close $fh;

    # PER-SUB, not per-file. $conf_path is a common local name and several
    # modules use it for a DIFFERENT file in a different sub - Extensions writes a
    # extension's own config_file that way. Judging a whole file at once cannot
    # tell those apart and reports the innocent sub alongside the guilty one.
    my @subs = split /^(?=sub\s+\w+)/m, $src;
    for my $body (@subs) {
        my ($sub) = $body =~ /\Asub\s+(\w+)/;
        $sub //= 'file scope';

        # Which local names hold the conf path IN THIS SUB, plus the literal.
        my @held   = $body =~ /(\$\w+)\s*=\s*"[^"]*lazysite\/lazysite\.conf"/g;
        my $names  = join '|', map { quotemeta } @held;
        my $target = $names
            ? qr/(?:\Q"\E[^"]*lazysite\/lazysite\.conf\Q"\E|$names)/
            : qr/"[^"]*lazysite\/lazysite\.conf"/;

        push @writers, "$rel: $sub (open for output)"
            if $body =~ /\bopen\s+my\s+\$\w+\s*,\s*'>[^']*'\s*,\s*$target/;
        push @writers, "$rel: $sub (write_file_checked)"
            if $body =~ /\bwrite_file_checked\s*\(\s*$target/;
    }

    # Committing the conf path directly re-creates the divergence even if the
    # write itself goes through the writer.
    push @committers, $rel
        if $src =~ /Lazysite::Git::commit_\w+\s*\([^)]*lazysite\/lazysite\.conf/s;
}

is_deeply( \@writers, [],
    'nothing writes lazysite.conf outside Common\'s single writer' )
    or diag( "Route these through Common::write_conf_key / write_conf_content:\n  "
        . join( "\n  ", @writers ) );

is_deeply( \@committers, [],
    'nothing commits lazysite.conf itself - the writer records it' )
    or diag( "Drop the private commit; the writer already records the change:\n  "
        . join( "\n  ", @committers ) );

# The exemptions must stay honest: Common really must contain the writer.
{
    open my $fh, '<', "$root/lib/Lazysite/Manager/Common.pm" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    like( $src, qr/sub _write_conf\b/,        'Common still defines the single writer' );
    like( $src, qr/sub write_conf_key\b/,     'and its per-key shape' );
    like( $src, qr/sub write_conf_content\b/, 'and its whole-file shape' );
}

# install.pl is core-Perl by design (ADR 0001) and cannot reach Common's
# writer, so it carries its own - and for a long time it carried TWO, the same
# read / replace-or-append / temp+rename algorithm with OPPOSITE return
# conventions (0 meant ok in one and failure in the other) and the SM215
# owner-preserve block copied verbatim into both. The rule this file states for
# modules holds inside the installer too: one writer.
{
    open my $fh, '<', "$root/install.pl" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    like( $src, qr/sub _write_conf_key\b/, 'install.pl defines its one conf-key writer' );
    unlike( $src, qr/sub _set_conf_key\b/,
        'and not a second one beside it with the opposite return convention' );
    # SM1632: the temp and the rename are _put_nofollow's; the conf's replace is its one call.
    my @temp_renames = $src =~ /^(\s+my \( \$ok, \$why, \$refused \) = _put_nofollow\( \$conf, undef,.*)$/mg;
    is( scalar @temp_renames, 1,
        'the temp-then-rename conf replace is written once' )
        or diag( 'copies: ' . scalar @temp_renames );

    # The guard this file always held: no hand-rolled temp-then-rename writer of the conf exists
    # anywhere in install.pl (the old form named its temp "$conf.tmp.$$" and renamed it by path).
    my @hand_rolled = $src =~ /^(.*(?:"\$conf\.tmp\.\$\$"|\brename\s+\$tmp\s*,\s*\$conf\b).*)$/mg;
    is( scalar @hand_rolled, 0,
        'no hand-rolled temp-then-rename writer of the conf is left in install.pl' )
        or diag( join "\n", @hand_rolled );
}

done_testing();
