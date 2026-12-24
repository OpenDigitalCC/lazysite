#!/usr/bin/perl
# SM144: on the Users page, SELECTING an account and CONFIGURING it must stay
# two distinct surfaces - field feedback was that operators could not tell
# whether they were editing a top-level or a sub-user account, and that nesting
# shrank the editor. The fix is structural: the tree carries only summaries +
# an identity banner + an Edit control (NO inline settings), and editing
# happens in a single full-width editor with a header naming the account -
# identical size at any tree depth. SM1653: that editor is its own page
# (starter/manager/user.md, /manager/user?name=NAME) and the row's Edit is a
# link to it, not a sheet over the list. This gate pins the load-bearing
# markers so a refactor that puts settings back inline (re-introducing the
# shrinking-and-ambiguous panels) fails the build.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $page = repo_root() . '/starter/manager/users.md';
open my $fh, '<', $page or TestHelper::cannot_run("cannot read $page: $!");
my $src = do { local $/; <$fh> };
close $fh;
my $acct = repo_root() . '/starter/manager/user.md';
open my $af, '<', $acct or TestHelper::cannot_run("cannot read $acct: $!");
my $asrc = do { local $/; <$af> };
close $af;

# Selecting: ONE line per account (name + role + lineage), with the Edit link
# on the row itself - no expand-to-reveal step - and sub-users nested.
like( $src, qr/mg-acc-line/, 'accounts render as a single line' );
like( $src, qr/mg-acc-kids/, 'sub-users nest as an indented tree' );
like( $src, qr/mg-acc-leaf/, 'a leaf account is a plain one-line row (no disclosure)' );
like( $asrc, qr/sub-user of /, 'lineage names a sub-user\'s parent' );
like( $src, qr/mg-configbtn" data-cfg="[^>]*href="/, 'the Edit link carries the account it opens, and the address of its page' );
like( $src, qr/<a class="mg-btn[^"]*mg-configbtn"[^>]*onclick="event\.stopPropagation\(\)"/,
    'Edit goes to the account page without toggling the subtree' );
unlike( $src, qr/configureUser|cfg-sheet|renderConfigSheet/, 'the list opens no editor over itself' );

# The tree row must NOT build the settings inline - those ids belong only in the
# editor (accountSettingsHtml, on the account page).
my ($rowfn) = $src =~ /function renderUserRow\(.*?\n\}/s;
ok( defined $rowfn, 'renderUserRow is present' );
unlike( $rowfn // '', qr/id="note-|id="scope-|sec\('Account'/,
    'the tree row renders NO settings fields (they live on the account page only)' );
unlike( $src, qr/function accountSettingsHtml\(/, 'the list does not build the editor' );

# Configuring: one page of its own, with a header naming the account, filled from the one account.
like( $asrc, qr/id="account-card"/, 'the account page has its card' );
like( $asrc, qr/id="account-title"/, 'with a header' );
like( $asrc, qr/function accountSettingsHtml\(/, 'settings are built by a dedicated function' );
like( $asrc, qr/function renderAccount\(/, 'the page is filled by renderAccount' );
like( $asrc, qr/Configuring ' \+ escHtml\(user\)/, 'the header names the account being configured' );
like( $asrc, qr/href="\/manager\/users"/, 'and the way back to the list is there' );

# Hierarchy reads from the nesting indent (no row tint - removed as a distraction).
like( $src, qr/mg-acc-kids/, 'sub-users nest under an indented tree container' );

# The CSS backs it: a fixed, accent-headed sheet (not a nested shrinking panel).
my $css = repo_root() . '/starter/lazysite/manager/assets/manager-classic.css';
open my $cf, '<', $css or TestHelper::cannot_run("cannot read $css: $!");
my $csrc = do { local $/; <$cf> };
close $cf;
like( $csrc, qr/\.mg-sheet\s*\{[^}]*position:\s*fixed/s, 'the sheet is a fixed overlay (consistent position)' );
like( $csrc, qr/\.mg-sheet-panel\s*\{[^}]*width:\s*min\(/s, 'the sheet has a fixed width (consistent at any depth)' );
# SM-DS1: the head is no longer an accent bar - the design moved the manager to
# same-surface headers. The PROPERTY this was protecting survives: the sheet's
# head must be visually separated from its body, so a sheet reads as one object
# at any nesting depth. Separation by a rule is as good as separation by fill,
# and pinning the fill refused a legitimate design change while proving nothing
# the border does not.
like( $csrc, qr/\.mg-sheet-head\s*\{[^}]*(border-bottom|background):/s,
    'the head is separated from the body it sits above' );
like( $csrc, qr/\.mg-sheet-head\s*\{[^}]*position:\s*sticky/s,
    'and stays visible while the sheet scrolls' );
like( $csrc, qr/\.mg-acc-kids\s*\{[^}]*border-left/s, 'nested sub-trees are indented with a rule' );

# Create-user group staging (field report 2026-07-13): a group picked in the
# input but not committed with Enter / the picker's Add was silently dropped
# when "Add user" was clicked - the account was created with no groups. The
# create flow must flush the pending input (and refuse an unresolvable name)
# BEFORE it snapshots the staged list.
{
    my ($adduser) = $src =~ /function addUser\(\)\s*\{(.*?)\n\}/s;
    ok( defined $adduser, 'addUser() body found' );
    like( $adduser, qr/new-group-input/,
        'addUser() reads the pending group input (flush-before-create)' );
    like( $adduser, qr/allGroups\[pending\]/,
        'an unresolvable pending group name blocks the create (no silent drop)' );
    ok( $adduser =~ /new-group-input.*newUserGroups\.slice\(\)/s,
        'the pending input is flushed BEFORE the staged list is snapshotted' );
}

done_testing();
