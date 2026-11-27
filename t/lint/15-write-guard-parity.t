#!/usr/bin/perl
# SECURITY GUARANTEE (adversarial breadth, 2026-07): the reserved control tree
# (lazysite/auth secrets + hashes + ACLs + sessions, logs, cache, backups, the
# built-in templates, the manager chrome, lazysite.conf, form-config secrets)
# must be unwritable from every CONTENT channel. The guard itself is pinned by
# t/unit/manager/28-file-editor-confinement.t (is_blocked_path/validate_path);
# what THIS test pins is that every write channel actually ROUTES THROUGH a
# guard - the failure mode being a new handler or a new channel that writes a
# file without calling the guard, silently reopening the tree.
#
# Channels:
#   - control-API + MCP file writes -> the shared Lazysite::Manager::Files
#     action_* handlers, which each call validate_path + is_blocked_path;
#   - git-restore -> action_save (the same guarded path);
#   - WebDAV -> lazysite-dav.pl, which denies the whole lazysite/ subtree bar
#     the documented carve-outs.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
sub slurp { open my $fh, '<', $_[0] or die "open $_[0]: $!"; local $/; <$fh> }

# Return the source of sub $name from $src (up to the next top-level 'sub ').
sub sub_body {
    my ( $src, $name ) = @_;
    return $1 if $src =~ /\nsub \Q$name\E\b(.*?)(?=\nsub \w)/s;
    return $1 if $src =~ /\nsub \Q$name\E\b(.*)/s;
    return '';
}

# --- 1. every file-mutating handler is CLASSIFIED, and the guarded ones guard --
#
# SM418: this list used to be five names in Files.pm, hand-maintained. The
# upload handler lives in Upload.pm, was never added, and shipped without
# validate_path - the traversal that let an upload overwrite the cookie-signing
# secret. A parity lint that enumerates proves only what somebody remembered to
# enumerate, which is the failure mode it exists to prevent, one level up.
#
# So it DISCOVERS instead. Every `action_*` handler in every Manager module
# whose body writes (open '>', rename, unlink, make_path) must appear in
# exactly one of the two registers below. A handler in neither FAILS THIS LINT
# until somebody classifies it - which is the point: adding a file-writing
# handler should require a decision about its path guard, not an omission.
#
# GUARDED: takes a caller-supplied content path, so it must call validate_path
# (which rejects `..`, collapses symlinks and yields the canonical rel the
# blocklist string-matches) and is_blocked_path.
my %GUARDED = map { $_ => 1 } qw(
    action_save action_save_binary action_delete action_mkdir action_move
    action_copy action_migrate_to_local action_file_upload
    action_brief_append
);

# EXEMPT: writes only to a location the ENGINE names, never a caller-supplied
# path - so validate_path has no request to validate. Each carries its reason,
# because "exempt" without one is indistinguishable from "forgotten".
my %EXEMPT = (
    # SM918: the notice seen-marker. It writes ONE engine-named file,
    # lazysite/logs/notices-seen.json, whose path is built entirely from the
    # engine tree - no caller-supplied component reaches it, so there is no path
    # to validate. The caller's only contribution is a principal, used as a HASH
    # KEY inside the JSON and never as a path segment.
    #
    # It appears here now because the reader moved out of lazysite-manager-api.pl
    # into lib/ so MCP could share it, which brought it into this lint's scope for
    # the first time - the write is not new, its classification is.
    action_notices_seen =>
        'writes only lazysite/logs/notices-seen.json, an engine-named path; the caller '
        . 'supplies a principal used as a JSON key, never as a path segment',
    action_brief_delete =>
        'SM508: deliberately does NOT validate_path - an orphan\'s content '
        . 'path may no longer validate (its directory can be gone), and '
        . 'refusing to delete precisely the entries that most need deleting '
        . 'would be the gap again. It writes only inside lazysite/briefs/ '
        . 'via _store_path, refuses .., and t/integration/72 pins the guard.',
    # SM245: the migration enumerates sidecars from its own docroot walk and
    # writes store entries at paths IT derives - no caller-supplied path
    # exists to validate.
    action_briefs_migrate => 'engine-walked sidecars into the engine-named store',
    action_data_safety_export_delete => 'SM512: unlinks only under lazysite/db/rebuilds, the name validated to the exact minted shape (no separators can reach it); t/unit/data/25 pins the refusals',
    action_backup_delete   => 'backups dir, name validated by _valid_name',
    # SM944 S32: the users area moved out of lazysite-manager-api.pl into
    # lib/Lazysite/Manager/Users.pm, which brought it into this lint's scope for
    # the first time - the writes are not new, their classification is.
    action_users => 'hands the request to the users tool over a pipe; the tool owns the '
        . 'account store, and no caller-supplied path reaches a file here',
    action_rotate_auth_secret => 'writes only lazysite/auth/.secret (through a temp file '
        . 'and a rename) and unlinks lazysite/manager/.csrf-secret, both engine-named paths',
    # SM944 S28: the site-package verbs moved out of lazysite-manager-api.pl into
    # lib/Lazysite/Manager/SiteBackup.pm, which brought them into this lint's
    # scope for the first time - the writes are not new, their classification is.
    action_site_backup_delete => 'unlinks only under lazysite/backups/; _site_package_path '
        . 'admits only lazysite-site-[A-Za-z0-9._-]+.tar.gz with no .., so no separator reaches it',
    action_site_backup_upload => 'stores only under lazysite/backups/, at a name it mints '
        . '(lazysite-site-uploaded-<stamp>.tar.gz); the uploaded filename never reaches the path',
    # SM632: unlinks only lazysite/forms/<name>.conf. The name is validated to
    # [A-Za-z0-9_-]+ before it is used, so no separator and no .. can reach the
    # path, and handlers/smtp are refused by name - there is no caller-supplied
    # PATH here to validate, only a bare name the action turns into one.
    # t/unit/manager/129 pins the traversal and reserved-name refusals.
    action_form_delete =>
        'SM632: unlinks under lazysite/forms/ only; the bare name is validated '
        . 'to [A-Za-z0-9_-]+ before a path is built from it, so no separator '
        . 'reaches it, and handlers/smtp are refused outright',
    # SM1354: a page's copy is written at lazysite/copies/pages/<page>, a path the engine
    # derives (Lazysite::PageCopy::copy_of) from a page path that _page_target has put
    # through validate_path, is_blocked_path and is_blocked_config first.
    action_page_copy => 'SM1354: writes the copy at Lazysite::PageCopy::copy_of(rel), rel from validate_path + '
        . 'is_blocked_path in _page_target; the copies records are engine-named; t/unit/mcp/76 pins the refusals',
    # SM1355: a wizard definition, at lazysite/db/wizards/<name>.yaml, the bare name
    # validated to [a-z][a-z0-9_]* before a path is built from it.
    action_data_wizard_save => 'SM1355: writes only lazysite/db/wizards/<name>.yaml; the name is '
        . 'validated to [a-z][a-z0-9_]{0,63} (Data::Wizard::valid_name), so no separator reaches it',
    action_backup_create   => 'backups dir, name minted by _claim_name',
    action_backup_start    => 'SM1446: backups dir, name minted by _claim_name; the detached worker writes through action_backup_create',
    action_backup_restore  => 'extracts into the docroot; name validated, tar confined',
    action_git_show        => 'reads git objects; writes only a temp file it names',
    action_git_restore     => 'routes its write through action_save (asserted below)',
    action_layouts_install => 'layouts dir, name validated by the layout rules',
    action_layouts_release_contents     => 'layouts dir, engine-named paths',
    action_layout_install               => 'layouts dir, name validated',
    action_nav_save                     => 'the single fixed nav file',
    action_extension_list                  => 'writes only its own listing cache',
    action_extension_save                  => 'extension config file named by the descriptor',
    action_form_targets_save            => 'forms dir, engine-named',
    action_form_submission_delete       => 'submission store, id validated',
    action_form_submission_confirm      => 'submission store, id validated',
    action_form_submissions_delete_bulk => 'submission store, ids validated',
    action_create_theme     => 'themes dir, name validated by the theme rules',
    action_theme_copy       => 'themes dir, both names validated',
    action_theme_upload     => 'themes dir, archive members validated on extract',
    action_cache_invalidate => 'render cache, engine-named paths',

    # SM470: the descriptor directory, one fixed place, and the NAME is the
    # only caller-chosen part - validated twice before it reaches a path
    # (explicitly here, and again by load_descriptor's _bad_ident, which is
    # what actually refuses a traversal). It cannot address the docroot at
    # all, so the content write guard has nothing to say about it.
    action_data_table_save => 'descriptor dir, name validated to [a-z][a-z0-9_]*',
);

{
    my @unclassified;
    for my $mod ( sort glob("$root/lib/Lazysite/Manager/*.pm") ) {
        my $src = slurp($mod);
        ( my $short = $mod ) =~ s{.*/}{};
        while ( $src =~ /\nsub (action_\w+)\b(.*?)(?=\nsub \w|\z)/gs ) {
            my ( $fn, $body ) = ( $1, $2 );

            # CODE, not the prose about it. The first version matched the word
            # "rename" inside a comment describing an atomic write and flagged
            # a read-only handler - a lint that reads commentary reports on
            # what the file SAYS rather than what it DOES, which is the exact
            # confusion this file exists to prevent.
            ( my $code = $body ) =~ s/^\s*#.*$//mg;
            next unless $code =~ /\b(?:rename|unlink|make_path)\b/
                || $code =~ m{open \s+ my \s+ \S+ \s* , \s* '>>?'}x;
            next if $EXEMPT{$fn};
            unless ( $GUARDED{$fn} ) {
                push @unclassified, "$short:$fn";
                next;
            }
            like( $code, qr/validate_path\(/,
                "$fn confines the path under the docroot (validate_path)" );
            like( $code, qr/is_blocked_path\(/,
                "$fn refuses the reserved lazysite/ tree (is_blocked_path)" );
        }
    }
    is_deeply( \@unclassified, [],
        'every file-writing action handler is classified guarded or exempt' )
        or diag( "Unclassified file-writing handler(s):\n  "
            . join( "\n  ", @unclassified )
            . "\n\nAdd each to %GUARDED (and make it call validate_path +"
            . " is_blocked_path) or to %EXEMPT with the reason it needs no"
            . " path guard. SM418 shipped because this list was hand-kept." );
}

# --- 2. git-restore writes through the guarded save path -----------------------
my $files = slurp("$root/lib/Lazysite/Manager/Files.pm");
like( sub_body( $files, 'action_git_restore' ), qr/action_save\(/,
    'git-restore routes its write through action_save (inherits the guard)' );

# --- 3. MCP: content writes go through the guarded handlers, not raw opens ------
my $mcp = slurp("$root/lazysite-mcp.pl");
like( $mcp, qr/(?:use Lazysite::Manager::Files\b[^;]*|'Lazysite::Manager::Files'\s*=>\s*\[qw\([^)]*)\baction_save\b/s,
    'MCP imports the guarded action_save' );
like( $mcp, qr/(?:use Lazysite::Manager::Files\b[^;]*|'Lazysite::Manager::Files'\s*=>\s*\[qw\([^)]*)\baction_delete\b/s,
    'MCP imports the guarded action_delete' );
# No raw write-open in the MCP server may target a user-supplied CONTENT path -
# those must go through action_save. (The only permitted raw writes are to fixed,
# name-validated control locations: a form .conf and a server-id'd feedback file.)
my @raw_writes = $mcp =~ /open\s+my\s+\$\w+\s*,\s*'>'\s*,\s*("[^"]*"|[^;]+?)\s*(?:or\b|;)/g;
my @content_bypass = grep { /->\{\s*(?:path|to|rel|rel_path)\s*\}/ } @raw_writes;
is( "@content_bypass", '',
    'no raw write-open in the MCP server builds its path from a user content path (writes route through action_save)' )
    or diag "raw MCP write targets a content path: @content_bypass";

# --- 4. WebDAV denies the whole lazysite/ subtree (bar documented carve-outs) ---
my $dav = slurp("$root/lazysite-dav.pl");
like( $dav,
    qr/if \(\s*\$rel eq 'lazysite'\s*\|\|\s*\$rel =~ m\{\^lazysite\/\}/,
    'WebDAV authorise gates the entire lazysite/ subtree' );
like( $dav, qr/only lazysite\/layouts\/ is writable over WebDAV/,
    'WebDAV write carve-out is limited to lazysite/layouts/ (auth/config/etc. stay denied)' );

done_testing;
