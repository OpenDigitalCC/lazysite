package Lazysite::Manager::Files;

# SM079: the manager's path surface. File CRUD (list / read / save /
# save-binary / delete / mkdir / move / copy / migrate-to-local), the
# registry and render-cache invalidators, the read-only aliases card, the
# edit-lock store, the per-file ACL actions (get / set / remove and the
# protected-sections panel) and the SM085 content-history reads. Context
# ($DOCROOT, $LOCK_DIR, $LOCK_TIMEOUT, $auth_user, $action) is set by the
# dispatcher.

use strict;
use warnings;
use JSON::PP qw(decode_json);
use File::Find;
use File::Path         qw(make_path);
use File::Copy         qw(copy);
use File::Basename     qw(dirname);
use Cwd                qw(realpath);
use POSIX              ();
use Fcntl              qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use Lazysite::Util     qw(log_event unlink_host_copies clear_host_cache);
use Lazysite::Paths    ();
use Lazysite::PageCopy ();    # SM1354: the copies folder's rules
use Lazysite::Manager::Common
    qw(validate_path is_blocked_path is_blocked_config write_file_checked _write_conf_key raw_html_page_refusal page_address_profile_refusal address_profiles_missing page_parse_refusal brief_write_refusal active_artifact_refusal served_artifact_refusal form_bind_refusal form_bind_tree_refusal page_bytes_refusal text_save_refusal text_as_processor_reads refusal_detail load_upload_limits outside_all_scopes
    %params _json_body); # SM944 S33: acl-set's handler reads the request's parameters and body
use Lazysite::Auth::Acl
    qw(load_acls save_acls acls_write_refusal _acl_norm _to_list _acl_allows file_rule_bypass
    _acl_denied may_read_any_rule);
use Lazysite::Manager::Upload qw(is_editable_text);
use Lazysite::Private         ();                    # SM286: where content actually lives
use Lazysite::Auth::Settings  ();                    # SM778: logins -> display names
use Exporter 'import';

our @EXPORT_OK = qw(
    dispatch_acl_set
    action_list action_read action_save action_save_binary
    action_delete action_mkdir action_move action_copy
    action_migrate_to_local action_aliases_list
    acquire_lock release_lock renew_lock _get_lock_info lock_refusal
    action_acl_get action_acl_set action_acl_remove action_protected_sections
    invalidate_registries registry_roots action_regenerate_registries
    action_git_status action_git_history action_git_history_summary
    action_git_show action_git_restore action_git_init
    artifact_write_guard
    form_bind_guard form_bind_tree_guard page_bytes_guard page_bytes_tree_guard copy_target_refusal
    draft_refusal
);

our $DOCROOT;

# SM293: this site's engine tree - beside the docroot once migrated,
# inside it before. Asked, never computed, so both layouts work on one
# code path and a site migrates by moving the directory.
sub _lz { return Lazysite::Paths::lazysite_dir($DOCROOT) }
our $LOCK_DIR;
our $LOCK_TIMEOUT //= 300; ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)
our $auth_user //= '';  ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)
our $action    //= '';  ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)

# SM976 F1: WHOSE REACH the served-artifact rule asks. Undef is the manager
# request (Manager::Common's request context, set by lazysite-manager-api.pl);
# an MCP tool call sets the grant's dav_scopes here, as it sets
# Manager::Data's, because that process establishes no manager request and the
# context there is fail-closed (it reaches nothing).
our $CALLER_SCOPES;

# SM1371: WHAT THE CALLER HOLDS, for the one file rule here that asks a
# capability itself: a form's own configuration (lazysite/forms/<name>.conf) is
# read and written only by a holder of manage_forms. The dispatchers' carve-out
# gate asks the same thing first (Common::carveout_requirement); this is the
# choke point's own answer, so a verb that reaches action_save without passing
# that gate cannot open the file. Set by lazysite-mcp.pl per tool call and by
# lazysite-manager-api.pl on a secured site. Undef - nobody said - refuses.
our $CALLER_CAPS;

# SM085: content-history commit hook. One cheap enabled() check inside
# commit_paths makes every call an instant no-op when the feature is off, and
# Lazysite::Git eval-guards the git work - a git failure never breaks a save.
# $GIT_COMMIT_MESSAGE is a one-shot override localised by action_git_restore so
# the restore's pass through action_save commits as "restore <path> to <sha7>".
our $GIT_COMMIT_MESSAGE;

sub _git_commit {
    my ( $user, $message, @paths ) = @_;
    require Lazysite::Git;
    Lazysite::Git::commit_paths( $DOCROOT, ( $user // $auth_user ), $message, @paths );
    return;
}

# SM175: a rename/move recorded as a first-class move - one commit staging the
# source deletion + the destination (+ sidecars), with a Lazysite-Renamed-From
# trailer naming $from, so content history follows the file across the rename and
# a later file at either path never inherits this one's past.
sub _git_commit_move {
    my ( $user, $message, $from, @paths ) = @_;
    require Lazysite::Git;
    Lazysite::Git::commit_move( $DOCROOT, ( $user // $auth_user ), $message, $from, @paths );
    return;
}

# === moved from lazysite-manager-api.pl (SM079a) ===

# SM286: the same canonical directory in the OTHER tree, or undef. Used only to
# union a listing's children - never to resolve a path, which stays the job of
# Lazysite::Private so there is one answer to "where does this live".
sub _sibling_dir {
    my ( $real, $lroot, $canon ) = @_;
    my $priv = Lazysite::Private::private_root($DOCROOT);
    return undef unless defined $priv && length $priv;
    my $other = ( $lroot eq $DOCROOT ) ? $priv : $DOCROOT;
    return length $canon ? "$other/$canon" : $other;
}

# PC-5/SM516: run $code with Manager::Domains pointed at this docroot.
#
# The require / `no warnings 'once'` / `local $Domains::DOCROOT` / eval bracket,
# written three times (the registry roots, the aliases card, the folder-to-URL
# prefix). `return eval { ... }` propagates the caller's context, so a site
# calling in list context still gets one. The eval is the callers' own: a
# Domains failure has always meant "no domains" here rather than a die, and $@
# is left set exactly as it was.
sub _with_domains {
    my ($code) = @_;
    require Lazysite::Manager::Domains;
    no warnings 'once';
    local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
    return eval { $code->() };
}

# SM581: Manager::Nav owns the answer to "which paths are a navigation"; this
# module is the one that has to ask before it writes. Required at RUNTIME and
# not `use`d: Nav uses Themes, which uses this module, so a compile-time
# dependency would close the loop. Same bracket as _with_domains, and the eval
# is the callers' own - an unreadable conf has always meant "the default nav"
# here rather than a die.
sub _with_nav {
    my ($code) = @_;
    require Lazysite::Manager::Nav;
    no warnings 'once';
    local $Lazysite::Manager::Nav::DOCROOT      = $DOCROOT;
    local $Lazysite::Manager::Nav::LAZYSITE_DIR = _lz();
    return eval { $code->() };
}

# SM581: is this docroot-relative path the resolved nav for some configured
# domain? The cache claim below turns on it, and so does the write refusal.
sub _is_resolved_nav {
    my ($rel) = @_;
    return 0 unless defined $rel && length $rel;
    my $navs = _with_nav( sub { Lazysite::Manager::Nav::resolved_nav_files() } );
    return ( ref $navs eq 'HASH' && $navs->{$rel} ) ? 1 : 0;
}

# SM360: the nearest ACL key that governs a path.
#
# Longest match wins, walking up: a rule on /docs/private beats one on /docs,
# which beats the site-wide /. Returns undef when nothing governs the path at
# all, so an ungoverned file says nothing rather than claiming to be covered by
# a rule that does not exist.
sub _governing_acl_key {
    my ( $acls, $key ) = @_;
    return undef unless ref $acls eq 'HASH' && defined $key && length $key;
    return $key if $acls->{$key};

    my @parts = grep { length } split m{/}, $key;
    while (@parts) {
        pop @parts;
        my $up = @parts ? join( '/', @parts ) : '';
        for my $cand ( $up, "$up/" ) {
            next unless length $cand;
            return $cand if $acls->{$cand};
        }
    }
    return $acls->{'/'} ? '/' : undef;
}

# --- File CRUD ----------------------------------------------------------------
# list / read / save / save-binary / delete / mkdir / move / copy /
# migrate-to-local. Every one of them opens on validate_path and the two
# blocklists before it touches the filesystem.

# SM1308 (ruling 47): A LISTING ASKED FOR NO FOLDER, BY A CALLER CONFINED TO A
# SCOPE, IS ITS SCOPE ROOTS - never the docroot. MCP list_files defaulted a
# missing path to '/', after the scope pass had skipped the argument for not
# being given, so a grant refused '/' when it named it was shown the docroot
# when it named nothing (T-01). The control API's `list` refused instead, its
# '/' default reaching the scope check; both doors now answer this. Each root
# is a folder entry, so one shape serves one scope or several, and a root that
# exists in neither tree is left out. The names are the grant's own, so the
# answer discloses nothing the caller was not given.
sub action_list_scope_roots {
    my ($scopes) = @_;
    my ( %seen, @entries );
    for my $s ( ref $scopes eq 'ARRAY' ? @$scopes : () ) {
        ( my $r = $s // '' ) =~ s{\A/+|/+\z}{}g;
        next unless length $r && !$seen{$r}++;
        my ( $full, $where ) = Lazysite::Private::resolve( $DOCROOT, $r );
        next unless defined $full && -d $full;
        my @st = stat $full;
        push @entries, { name => $r, path => "/$r", type => 'dir', size => 0,
            mtime => $st[9] // 0, store => $where };
    }
    return { ok => 1, path => '/', scope_roots => JSON::PP::true, entries => \@entries };
}

# SM1528 (R3): THE REFUSAL OF A FOLDER THE LISTING CANNOT SHOW NAMES THE PATH AS
# GIVEN AND THE CAUSE THAT APPLIES. It said "does not exist, or it resolves
# outside the site tree" for every case, and named a path after the strip had
# rewritten it. Four causes, asked in this order: the account's own scope (the
# names are the account's, so it discloses nothing), then absence (and how to
# make the folder), then a path that resolves outside the site (a symlink or a
# mount), then a file where a folder was asked. The kind (invalid-path) is
# unchanged; only the words differ.
sub _not_listable {
    my ( $given, $real, $lroot, $scopes ) = @_;
    my ( $why, $remedy );
    # A scope holding a NUL is the "no request" stand-in (NO_REQUEST_CONTEXT),
    # not a folder an account was given: it names nothing to tell anyone.
    my @own = grep { defined && length && !/\0/ } ( ref $scopes eq 'ARRAY' ? @$scopes : () );
    if ( @own && Lazysite::Manager::Common::outside_all_scopes( \@own, $given ) ) {
        my $names = join ', ', map { ( my $s = $_ ) =~ s{^/+|/+$}{}g; "$s/" } @own;
        $why = "is outside the folders this account may use ($names)";
        $remedy = 'list a folder inside your scope. ' . Lazysite::Manager::Common::scope_refusal_advice();
    }
    elsif ( !defined $real || !-e $real ) {
        $why = 'does not exist';
        $remedy = "create it first (the Files page's New folder, or action=mkdir with path=$given), then list it";
    }
    elsif ( $real ne $lroot && index( $real, "$lroot/" ) != 0 ) {
        $why    = 'resolves outside the site (through a symlink or a mount)';
        $remedy = 'list a folder whose real location is inside the site';
    }
    else {
        $why    = 'is a file, not a folder';
        $remedy = 'read it with the read action, or list the folder that holds it';
    }
    return {
        ok   => 0,
        kind => 'invalid-path',
        error => "'$given' is not a listable folder: it $why. " . ucfirst($remedy) . ( $remedy =~ /\.\z/ ? '' : '.' ),
        audit_detail => refusal_detail( 'invalid-path', "'$given' is not a listable folder: it $why", $remedy ),
    };
}

sub action_list {
    my ( $dir_path, %opt ) = @_;
    # SM1372 (ruling 137): the caller's scopes, for leaving out the other
    # domains' content roots below; the request's own unless a door names them.
    my $list_scopes = exists $opt{scopes} ? $opt{scopes} : \@Lazysite::Manager::Common::REQUEST_SCOPES;
    $dir_path //= '/';
    # SM1528: THE PATH IS TAKEN AS SENT OR REFUSED - NEVER REWRITTEN. This line
    # stripped every character outside [a-zA-Z0-9/_.-], so a folder made as
    # "Alone Together" (mkdir keeps the space) was listed as "AloneTogether",
    # refused as not a listable folder, and the refusal named a path the user
    # never typed. The character rule is validate_path's, one rule for every
    # files action (Common::path_char_fault); $given is what the refusal names.
    if ( my $bad = Lazysite::Manager::Common::path_char_fault($dir_path) ) { return $bad }
    my $given = $dir_path;
    # SM019c: collapse a trailing slash so child paths are assembled
    # as "/dir/name" not "/dir//name". The next line keeps "/" itself
    # intact because s{/+$}{}  on "/" yields "", which we re-inflate.
    $dir_path =~ s{/+$}{};
    $dir_path = '/' if $dir_path eq '';

    # N141B-B: THE LEADING SLASH IS OPTIONAL, as it already is on acl-get,
    # acl-set, acl-remove and protected-sections. `list` alone required it, and
    # did not say so: below, $list_rel strips leading slashes to decide which
    # TREE the folder is in, and then the ORIGINAL $dir_path is concatenated
    # onto that root - so "docs" built "<root>docs", realpath failed, and the
    # caller was told the folder "does not exist, or it resolves outside the
    # site tree". Neither was true, which is why the real cause is invisible
    # from the message: nobody debugging it looks at the slash.
    #
    # Normalised HERE, beside the other spelling rules, so every line after
    # this one sees a path in the single shape they all already assume -
    # rather than at the point of use, which would leave the next reader of
    # $dir_path to wonder which shape they have.
    $dir_path = "/$dir_path" unless $dir_path =~ m{\A/};

    # SM286: a listing must show a section that lives in the private store, or
    # the manager reports an empty folder for content that is there.
    #
    # This handler builds its own path rather than going through validate_path,
    # which is why the cross-surface test caught it while read and write were
    # already right - a reminder that "wire the resolver" means finding the
    # places that resolve for themselves, not only the shared helper.
    #
    # The TREE is chosen first and the existing confinement then runs against
    # it unchanged, so SEC-2026-07 H3's boundary test and 04-F5's canonical-key
    # derivation keep their exact shape. A folder is wholly in one tree or the
    # other (the store's invariant), so there is nothing to merge.
    ( my $list_rel = $dir_path ) =~ s{\A/+}{};
    my $lroot = $DOCROOT;
    if ( length $list_rel ) {
        my ( undef, $where )
            = Lazysite::Private::resolve( $DOCROOT, $list_rel );
        $lroot = Lazysite::Private::private_root($DOCROOT)
            if $where eq 'private';
    }

    my $fs_path = "$lroot$dir_path";
    my $real    = realpath($fs_path);
    unless ( $real
        && ( $real eq $lroot || index( $real, "$lroot/" ) == 0 )    # SEC-2026-07 (H3)
        && -d $real )
    {
        return _not_listable( $given, $real, $lroot, $list_scopes );
    }

    # SM268 04-F5: this was the one file handler with no blocklist, and the
    # character strip above PRESERVES `..`. Two consequences, both disclosure.
    #
    # A confined partner spelled `..` through its own scope prefix - the scope
    # gates test the raw request string, so `/content/clientA/../clientB` passed
    # and then resolved elsewhere. And `lazysite/auth` was listable by any
    # manage_content grant, which is reconnaissance on the auth tree. Worse than
    # a plain listing: every entry carries the ACL owner, the read and write
    # user lists, and any live lock holder, so it is a username roster keyed to
    # files.
    #
    # Confine on the CANONICAL path, never the request spelling: $real has the
    # `..` resolved, so deriving the docroot-relative key from it is what closes
    # the traversal rather than another string test.
    my $canon = $real eq $lroot ? q{} : substr( $real, length($lroot) + 1 );
    if ( length $canon ) {
        if ( my $why = is_blocked_path($canon) ) { return _blocked( $canon, $why, 'blocked' ) }
        if ( my $why = is_blocked_config($canon) ) { return _blocked( $canon, $why, 'blocked-config' ) }
    }
    # The listing reports the canonical location, so a `..` spelling cannot be
    # used to make the response describe a directory by a name it does not have.
    $dir_path = length $canon ? "/$canon" : '/';

    my @entries;
    my $acls = load_acls();    # SM074: owner display, read once per listing

    # SM286: a directory's CHILDREN may be split across the two trees even
    # though no single path is in both. The root is the ordinary case: a gated
    # top-level section lives in the private store while its siblings do not,
    # and listing one tree would make that section vanish from the file browser
    # entirely - which is how an operator loses track of content they protected.
    #
    # So the names are unioned. They cannot collide under the store's invariant;
    # where they do, that is the stray-public fault and the private copy wins,
    # for the same fail-safe reason resolution does.
    my %child;    # name => absolute path in whichever tree holds it
    for my $pair ( [ $real, 0 ], [ _sibling_dir( $real, $lroot, $canon ), 1 ] ) {
        my ( $dir, $is_other ) = @$pair;
        next unless defined $dir && -d $dir;
        opendir my $dh, $dir or next;
        for my $name ( readdir $dh ) {
            next if $name =~ /^\./;
            # First writer wins unless the private tree is the second read, in
            # which case it overrides - private is the governed copy.
            $child{$name} = "$dir/$name"
                if !exists $child{$name} || ( $is_other && $lroot eq $DOCROOT );
        }
        closedir $dh;
    }
    return { ok => 0, error => "Cannot read directory" }
        unless %child || -d $real;

    # PCO-1/SM516: the store label needs the private root, which is a pure
    # function of $DOCROOT - and the loop below does not write $DOCROOT. Asked
    # once per ENTRY, a two-hundred-file folder asked it two hundred times.
    my $priv_root = Lazysite::Private::private_root($DOCROOT);

    # PCO-2/SM516: every lock key is "$LOCK_DIR/<key>.lock" and
    # _read_lock_record returns undef unless -f its argument, so with no lock
    # directory there is no lock file to find and every entry answers undef.
    # One stat for the listing rather than one open attempt per file; the
    # `lock` field is set on exactly the entries it was set on before.
    my $have_locks = ( defined $LOCK_DIR && -d $LOCK_DIR ) ? 1 : 0;

    # SM1339 (ruling 81): a host's served copy of a theme says so, with the source
    # an edit belongs in and the hosts that serve it - list_files showed the
    # source and every copy alike, and nothing said which one a host serves.
    # Asked only of paths under a lazysite-assets folder; the configuration is
    # read once for the listing.
    my $mctx        = {};
    my $served_copy = sub {
        my ($rel) = @_;
        return () unless $rel =~ m{(?:\A|/)lazysite-assets(?:/|\z)};
        require Lazysite::Manager::Themes;
        my $m = eval { Lazysite::Manager::Themes::served_mirror( $DOCROOT, $rel, $mctx ) } or return ();
        return ( served_copy => {
                level => $m->{level},
                ( defined $m->{layout} ? ( layout => $m->{layout} ) : () ),
                ( defined $m->{theme}  ? ( theme  => $m->{theme} )  : () ),
                source    => $m->{source},
                served_by => $m->{hosts},
        } );
    };

    my $hidden = 0;    # SM555: entries the blocklist sweep kept out of view
    for my $name ( sort keys %child ) {
        my $full = $child{$name};
        my $rel  = $dir_path eq '/' ? "/$name" : "$dir_path/$name";
        # SM268 04-F5: and per entry, so a listable directory cannot advertise a
        # blocklisted file inside it.
        ( my $entry_key = $rel ) =~ s{^/}{};

        # SM555: THE SWEEP IS QUIET; IT REPORTS ONCE BELOW.
        #
        # is_blocked_path warns on every hit, which is right when a caller
        # addresses a blocked path - that is an attempt, and the WARN is the
        # signal a log review relies on. Asked once per entry here, it wrote
        # six "blocked lazysite tree" lines every time the file browser opened
        # /lazysite, the folder that holds layouts and nav.conf: the filter
        # doing its job, dressed as a traversal attempt, burying the warning
        # that would matter. The log level is the logger's own knob, raised
        # for exactly these two calls, so the blocklist and its decision are
        # untouched (SM516: is_blocked_path is not to be reshaped).
        my $blocked = do {
            local $ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
            is_blocked_path($entry_key) || is_blocked_config($entry_key);
        };
        if ( $blocked
            && !Lazysite::Manager::Common::path_leads_to_carveout($entry_key) )
        {
            $hidden++;
            next;
        }
        # SM1372 (ruling 137): a caller who reaches the primary's content is not
        # shown another domain's content root it is not granted - its folder is
        # left out of the listing, as opening it is refused. The operator, and an
        # account granted the domain, still see it (Common::foreign_root_of).
        next if defined Lazysite::Manager::Common::foreign_root_of( $list_scopes, $entry_key );
        my @st     = stat($full);
        my $is_dir = -d $full ? 1 : 0;
        my $entry  = {
            name  => $name,
            path  => $rel,
            type  => $is_dir ? 'dir' : 'file',
            size  => $is_dir ? 0     : ( $st[7] // 0 ),
            mtime => $st[9] // 0,
            $served_copy->($entry_key),    # SM1339
        };

        # SM286: which tree this entry lives in.
        #
        # Protected content is no longer in the document root, and an operator
        # looking at a listing has no other way to tell - the row looks
        # identical either way. Without this, "is this page actually protected?"
        # can only be answered by reading the ACL and trusting that the move
        # happened, which is the assumption every defect in this programme has
        # been made of.
        #
        # A LABEL, never a path. The standing rule is that filesystem paths are
        # never exposed through any surface, and the store's location is a
        # filesystem fact; 'private' tells the sysop what they need to act on
        # and discloses nothing about the layout of the host.
        $entry->{store} =
            ( defined $priv_root
                && ( $full eq $priv_root || index( $full, "$priv_root/" ) == 0 ) )
            ? 'private'
            : 'public';
        # SM019b: surface emptiness so the client knows whether a
        # dir row should get a delete-selection checkbox. The check
        # matches action_delete's rmdir semantics: any non-dot
        # entry (including hidden files) counts as content. We
        # only count, never stat, so the cost scales with the
        # directory size, not tree depth.
        if ($is_dir) {
            if ( opendir my $dh2, $full ) {
                my @kids = grep { $_ ne '.' && $_ ne '..' } readdir $dh2;
                closedir $dh2;
                $entry->{empty} = @kids ? JSON::PP::false : JSON::PP::true;
            }
        }
        else {
            # File metadata for the Files-page list-by-type and brief view.
            my ($ext) = $name =~ /\.([^.]+)$/;
            $entry->{ext} = defined $ext ? lc $ext : '';

            # A generated cache file is an .html with a .md/.url source
            # beside it - distinguishable from author .html (partials).
            if ( $name =~ /\.html$/ ) {
                ( my $stem = $full ) =~ s/\.html$//;
                $entry->{generated} =
                    ( -f "$stem.md" || -f "$stem.url" )
                    ? JSON::PP::true : JSON::PP::false;
            }

            # SM245: the brief-presence metadata (is_brief / has_brief) is
            # gone with the sidecar itself - briefs live in the extension's
            # store and the listing no longer knows they exist.
            {
                # SM074: surface ownership from the central ACL store.
                # SM077: also surface the read/write lists (for the inline
                # permissions editor) and any live lock (for the lock glyph).
                my $own = _acl_norm($rel);
                my $a   = $acls->{$own};
                if ($a) {
                    $entry->{owner} = $a->{owner} if defined $a->{owner};
                    $entry->{read}  = $a->{read}  if ref $a->{read} eq 'ARRAY';
                    $entry->{write} = $a->{write} if ref $a->{write} eq 'ARRAY';
                # SM1139: the address profiles the rule names, for the permissions editor.
                    for my $af (qw(addresses addresses_deny)) {
                        $entry->{$af} = $a->{$af} if ref $a->{$af} eq 'ARRAY' && @{ $a->{$af} };
                    }
                }

                # SM360: WHICH RULE is in effect, not just whether this file has
                # one of its own.
                #
                # `read` above is the entry's OWN key. A file private because its
                # FOLDER is gated has no key of its own, so it reported
                # `store: private` beside `read: null` - correct, and unable to
                # answer the question somebody looking at that listing is asking.
                #
                # The case this exists for is the one the runbook warns about: a
                # folder-level acl-remove leaves a per-file entry still gating,
                # and from the listing alone "private because of the folder" and
                # "private because of its own stale rule" looked identical.
                # Answering it needed a call per file.
                #
                # An ACL KEY, relative to the docroot - never a filesystem path.
                # Same reason `store` is a label and not a location (SM286).
                my $gov = _governing_acl_key( $acls, $own );
                $entry->{governed_by} = $gov if defined $gov;
                my $lrec
                    = $have_locks
                    ? _read_lock_record( _lock_file($entry_key) )
                    : undef;
                if ( _lock_fresh($lrec) ) {
                    $entry->{lock} =
                        { locked_by => $lrec->{user}, origin => $lrec->{origin} };
                }
            }
        }
        push @entries, $entry;
    }
    log_event( 'INFO', $action, 'listing hid blocked entries',
        path => $dir_path, hidden => $hidden, user => $auth_user )
        if $hidden;

    # SM1404 (triage T-93), n785 (T-113): A LISTING IS ITS ENTRIES, ON EVERY DOOR.
    # The permissions editor's profile choices (SM1139) beside `entries` - a list
    # of `{ name }` with no type - read as an entry named after the rule's address
    # profile. SM1404 kept them on the manager API's listing alone, and the
    # operator's own `list` then showed what MCP list_files did not (0.16.8 edge,
    # zz81-allow). The Files page reads them with the other picker lists
    # (action_principals, address_profile_choices), so no listing carries them.
    return { ok => 1, path => $dir_path, entries => \@entries,
        $served_copy->($canon) };    # SM1339: the folder listed, when it is one
}

# SM1414 (ruling 173): A LISTING ON THE MEMBER CONTENT DOOR. action_list's answer
# for a folder already resolved inside the session's content root ($o{root},
# docroot-relative, '' for the docroot), cut down to what a member may see:
#
# - an entry in the engine's reserved tree, or inside another domain's content
#   root (a domain nested in this one's tree included), is left out;
# - an entry is shown only when a rule governs it and its read admits the
#   caller (Acl::list_rule_admits); an entry no rule governs is left out, so a
#   folder no rule governs shows the member nothing of its unruled content;
# - each entry keeps its name, type, size, time, store label and the file
#   facts, never the rule's lists, owner, lock holder or a served copy's hosts,
#   which name other accounts and domains, and the answer carries no picker
#   lists (SM1404);
# - the paths are the site's, as the member sent them: the root is taken off,
#   so an entry's `path` is what the member reads or saves next.
sub member_listing {
    my ( $res, %o ) = @_;
    return $res unless ref $res eq 'HASH' && $res->{ok};
    ( my $root = $o{root} // '' ) =~ s{\A/+|/+\z}{}g;
    my $shown = sub {
        ( my $r = $_[0] // '' ) =~ s{\A/+|/+\z}{}g;
        if ( length $root ) {
            return '/'                           if $r eq $root;
            $r = substr( $r, length($root) + 1 ) if index( $r, "$root/" ) == 0;
        }
        return "/$r";
    };
    require Lazysite::Manager::Domains;
    my @keep;
    for my $e ( @{ $res->{entries} || [] } ) {
        ( my $key = $e->{path} // '' ) =~ s{\A/+}{};
        next if !length $key || Lazysite::Manager::Common::path_is_reserved($key);
        my ($owner) = Lazysite::Manager::Domains::content_root_for_path($key);
        next if length( $owner // '' ) && $owner ne $root;
        my $state = Lazysite::Auth::Acl::list_rule_admits( $key, $o{user} );
        return { ok => 0, kind => 'cannot-tell', store => 'lazysite/auth/acls.json',
            repair => 'lazysite check --docroot <docroot>',
            error => 'Cannot tell which of these files you may see: lazysite/auth/acls.json '
                . 'exists and cannot be read or does not decode. This is a fault on the host, '
                . 'not a rule about these files; the site operator repairs it.' }
            if $state eq 'cannot-tell';
        next unless $state eq 'readable';
        push @keep, {
            ( map { exists $e->{$_} ? ( $_ => $e->{$_} ) : () } qw(name type size mtime store empty ext generated) ),
            path => $shown->( $e->{path} ),
        };
    }
    return { ok => 1, path => $shown->( $res->{path} ), entries => \@keep };
}

# SM1174: what the editor's status bar says about a page's camera, decided
# here by the validator's own reader so the editor holds no copy of the rule.
# `camera => 'self'` for a page that grants it, `camera_issue` carrying the
# validator's sentence for a value it cannot read, nothing otherwise.
#
# SM1266: and the same for every other feature a page may ask for -
# `permissions => [ ... ]`, the features it allows (the camera among them), and
# `permission_issues => [ ... ]`, the validator's sentence for each other
# feature's value it cannot read or each `<key>: self` that is no feature.
sub _camera_fields {
    my ( $rel, $content ) = @_;
    return () unless defined $rel && $rel =~ /\.md\z/ && defined $content;
    require Lazysite::Validate;
    my ($fm) = Lazysite::Validate::split_front_matter($content);
    my ( $v, $bad ) = Lazysite::Validate::camera_value($fm);
    my $ceil   = Lazysite::Validate::site_permissions_ceiling( _lz() );    # SM1294
    my @pp     = Lazysite::Validate::permissions_allowed( $fm, $ceil );
    my @issues = map { $_->{message} }
        ( grep { $_->{kind} ne 'camera-unreadable' } Lazysite::Validate::permission_issues($fm) ),
        Lazysite::Validate::permission_ceiling_warnings( $fm, $ceil );
    return (
        ( defined $bad ? ( camera_issue => $bad ) : defined $v && $v eq 'self' && ( grep { $_ eq 'camera' } @pp ) ? ( camera => 'self' ) : () ),
        ( @pp     ? ( permissions       => \@pp )     : () ),
        ( @issues ? ( permission_issues => \@issues ) : () ),
    );
}

# SM1371 (ruling 122): manage_forms covers a form's own .conf. The refusal for
# a caller that may not read or write lazysite/forms/<name>.conf, or undef. A
# write also meets the rules every other door applies to that file: its targets
# name existing handlers only (Handlers::form_conf_problems, as WebDAV's PUT),
# a domain-confined caller reaches the form (form_reach_refusal, as WebDAV's
# gate) and binds only handlers it may use (handler_bind_refusal, as
# form-targets-save).
sub _form_conf_refusal {
    my ( $rel, $name, $mode, $content ) = @_;
    unless ( ref $CALLER_CAPS eq 'HASH' && $CALLER_CAPS->{manage_forms} ) {
        return _refused( 'forbidden', "'$rel' is the form '$name''s own configuration, which "
                . 'only the manage_forms capability reads or writes',
            'ask the operator for manage_forms, or use bind_form / set_form_uploads / set_form_notify' );
    }
    my %who = defined $CALLER_SCOPES ? ( scopes => $CALLER_SCOPES ) : ();
    if ( my $r = Lazysite::Manager::Common::form_reach_refusal( $name, %who ) ) {
        return { %$r, audit_detail => refusal_detail( 'forbidden',
                "the form '$name' is outside the caller's reach", 'work on a form of its own domain' ) };
    }
    return undef unless $mode eq 'write';
    require Lazysite::Handlers;
    no warnings 'once';
    local $Lazysite::Handlers::DOCROOT = $DOCROOT;
    my $problems = Lazysite::Handlers::form_conf_problems( $content // '' );
    if (@$problems) {
        return { ok => 0, kind => 'validation', error => join( '; ', @$problems ),
            audit_detail => refusal_detail( 'validation', "the form config for '$name' does not meet the binding rules",
                'name existing handlers only (- handler: <id>)' ) };
    }
    my ($ids) = Lazysite::Handlers::parse_form_conf( $content // '' );
    if ( my $r = Lazysite::Manager::Common::handler_bind_refusal( $ids, %who ) ) {
        return { %$r, audit_detail => refusal_detail( 'forbidden',
                "the form config for '$name' binds a handler of a domain the caller does not reach",
                "bind the instance's handlers or its own domain's" ) };
    }
    return undef;
}

sub action_read {
    my ( $rel_path, $username ) = @_;

    my $result = validate_path($rel_path);
    return $result unless $result->{ok};

    if ( defined( my $form = Lazysite::Manager::Common::form_conf_name( $result->{rel} ) ) ) {
        if ( my $d = _form_conf_refusal( $result->{rel}, $form, 'read' ) ) { return $d }
    }
    else {
        if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
        if ( my $why = is_blocked_config( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    }

    if ( my $d = _acl_denied( $result->{rel}, 'read', $username ) ) { return $d }

    my $full = $result->{full};
    return _refused( 'not-found', "'$result->{rel}' does not exist as a file",
        'list_files or the Files page shows what is there' )
        unless -f $full;

    # SM019: refuse to load binary files as text. The editor handles
    # the binary=1 response by showing a download panel; decoding a
    # PNG as :utf8 here would otherwise emit replacement characters
    # and write the corrupted bytes back on save.
    unless ( is_editable_text( $result->{rel} ) ) {
        return {
            ok     => 0,
            binary => 1,
            kind   => 'binary',
            path   => $rel_path,
            error  => "Binary file - download instead of edit",
        };
    }

    open my $fh, '<:utf8', $full or return { ok => 0, error => "Cannot read file" };
    my $content = do { local $/; <$fh> };
    close $fh;

    my $lock_info = _get_lock_info($rel_path);

    return {
        ok      => 1,
        path    => $rel_path,
        content => $content,
        mtime   => ( stat $full )[9],
        lock    => $lock_info,
        _camera_fields( $result->{rel}, $content ),    # SM1174
    };
}

# SM240: write BYTES. action_save opens '>:utf8' and is text-only, so an MCP-only
# agent could not place a single non-text byte on a site it otherwise had full
# manage_content over - no webfont, no photograph, no favicon.ico. That gap is
# why MCP-built sites import fonts from a CDN, hotlink photography, and never
# have a favicon: each is a rule the agent was given and could not follow.
#
# Same gates as action_save, in the same order, deliberately: validate_path, the
# blocked-path check (which also enforces the DANGEROUS_RE extension blocklist),
# the configurable blocked-extension list, the live-lock check and the per-file
# ACL. Nothing here is a new privilege - it is the same privilege on a file type
# the channel could not express. The two text-only steps are skipped because they
# cannot apply: raw_html_page_refusal parses front matter, and alias indexing
# reads Markdown.
# SM749: a write into the theme or layout being served is refused HERE, at the
# choke point, on every write verb - save, binary save, delete, mkdir, move and
# copy - so the manager, the control API and MCP all answer as WebDAV always
# has. The rule and its message are Common's; this reads the active pointers
# the way the rest of the manager does (Themes owns that reader) and asks.
# Themes is REQUIRED at runtime because it uses this module for its locks; a
# compile-time `use` in both directions would be a cycle.
# SM750: a refusal that echoes the caller's path and names the fix, with the
# same `kind: cause - remedy` line for the trail that the content rules leave.
# "File not found" told an agent nothing it did not know; "'pages/abuot.md'
# does not exist as a file" tells it which of its own arguments to look at.
sub _refused {
    my ( $kind, $cause, $remedy ) = @_;
    return {
        ok           => 0,
        kind         => $kind,
        error        => "$cause. " . ucfirst($remedy) . '.',
        audit_detail => refusal_detail( $kind, $cause, $remedy ),
    };
}

# SM750: a blocked path says WHICH rule and echoes the path. is_blocked_path and
# is_blocked_config have always composed the sentence ("'x' is inside the
# reserved lazysite/ tree, which the file surfaces do not write...") and every
# caller here threw it away for "Path is blocked" - a verdict with no cause,
# which is the fourth filing of one class this week. The caller's own path is
# safe to echo (SM739 forbids HOST paths; this is the path they sent).
sub _blocked {
    my ( $rel, $why, $kind ) = @_;
    # the first clause: up to a full stop followed by space or end (never the
    # dot inside a file name), or a ", which" / ", so" continuation
    my ($cause) = $why =~ /\A(.*?)(?:\.(?=\s|\z)|,\s+which|,\s+so)/s;
    $cause //= $why;
    return {
        ok           => 0,
        error        => $why,
        kind         => $kind,
        audit_detail => refusal_detail( $kind, $cause,
            $kind eq 'blocked-config'
            ? 'the site\'s blocked_paths setting governs it'
            : 'write ordinary content elsewhere, or use the carve-out\'s own action' ),
    };
}

sub _active_artifact_guard {
    my (@rels) = @_;
    # SM1339: and a host's served copy of a theme, wherever its lazysite-assets is.
    return undef unless grep { defined && m{^/?lazysite/layouts/|(?:\A|/)lazysite-assets(?:/|\z)} } @rels;
    require Lazysite::Manager::Themes;

    # A caller that set this module's docroot and not Themes' (a tool, a test)
    # would otherwise read pointers from nowhere and the rule would never fire.
    no warnings 'once';
    local $Lazysite::Manager::Themes::DOCROOT
        = length( $Lazysite::Manager::Themes::DOCROOT // '' )
        ? $Lazysite::Manager::Themes::DOCROOT
        : $DOCROOT;
    my ( $layout, $theme )
        = Lazysite::Manager::Themes::active_layout_and_theme();
    # SM1339 (rulings 109, 120): and the theme and layout each secondary domain serves.
    my $served = Lazysite::Manager::Common::domain_active_artifacts( docroot => $DOCROOT );
    for my $rel (@rels) {
        next unless defined $rel;
        if ( my ( $err, $why ) = active_artifact_refusal( $rel, $layout, $theme, $served ) ) {
            return { ok => 0, error => $err, kind => 'active-artifact-refused', audit_detail => $why };
        }
        # SM976 F1: and a theme or layout another site serves is that site's.
        if ( my ( $err, $why ) = served_artifact_refusal( $rel, docroot => $DOCROOT,
                ( ref $CALLER_SCOPES eq 'ARRAY' ? ( scopes => $CALLER_SCOPES ) : () ) ) )
        {
            return { ok => 0, error => $err, kind => 'served-artifact-refused', audit_detail => $why };
        }
    }
    return undef;
}

# The same guard, for a write path outside this module (Manager::Upload's
# multipart upload, which writes files into a folder it was given).
sub artifact_write_guard { return _active_artifact_guard(@_) }

# SM1335 (ruling 81): a write to a theme's source re-mirrors that theme to every
# host's served copy and drops the renders that use it; a write to a layout's
# files drops its renders (T-38 §1). Asked by every verb here that changes a
# file (save, save_binary, delete, move, copy) and by the multipart upload, once
# per call with every path it wrote, through the one function WebDAV asks too
# (Themes::follow_source_write). The write has happened, so a failure here is
# logged and never fails it. Returns what was followed, for the reply, or ().
sub follow_source {
    my (@rels) = @_;
    return () unless grep { defined && m{\A/*lazysite/layouts/} } @rels;
    require Lazysite::Manager::Themes;
    my $r = eval { Lazysite::Manager::Themes::follow_source_write( $DOCROOT, @rels ) };
    log_event( 'WARN', $action, 'theme source not followed', error => "$@" ) if $@;
    return () unless ref $r eq 'HASH' && @{ $r->{themes} };
    return ( mirrors_refreshed => { themes => $r->{themes}, copies => $r->{copies},
            pages_invalidated => $r->{pages_invalidated} } );
}

# SM976 Q15e ("Refuse new binding"): a page written here may not newly bind a
# form the caller does not reach (Manager::Common::form_bind_refusal). Asked by
# every verb that writes a page's text - action_save (and through it MCP's
# write_file, create_page, replace_text, copy_file, create_form, rename_page's
# link and alias edits, and git-restore / restore_version), action_save_binary
# (upload_file) and action_migrate_to_local - and by the multipart upload.
# Whose reach: $CALLER_SCOPES, as for the served-artifact rule.
sub form_bind_guard {
    my ( $rel, $text ) = @_;
    if ( my ( $err, $why ) = form_bind_refusal( $rel, $text,
            ( ref $CALLER_SCOPES eq 'ARRAY' ? ( scopes => $CALLER_SCOPES ) : () ) ) )
    {
        return { ok => 0, error => $err, kind => 'form-bind-refused', audit_detail => $why };
    }
    return undef;
}

# The same, for a write that carries existing files to $dst_rel - a move, a
# copy, a package's content. Every tree a source path lives in is walked: a
# folder spanning the docroot and the private store moves in both (SM518).
sub form_bind_tree_guard {
    my ( $dst_rel, @src_abs ) = @_;
    my %seen;
    for my $abs ( grep { defined && -e && !$seen{$_}++ } @src_abs ) {
        if ( my ( $err, $why ) = form_bind_tree_refusal( $abs, $dst_rel,
                ( ref $CALLER_SCOPES eq 'ARRAY' ? ( scopes => $CALLER_SCOPES ) : () ) ) )
        {
            return { ok => 0, error => $err, kind => 'form-bind-refused', audit_detail => $why };
        }
    }
    return undef;
}

# SM976 Q15h (ruled 2026-10-09, "Refuse + walker skips"): a .md page arriving as
# raw bytes is written only when they are valid UTF-8
# (Manager::Common::page_bytes_refusal), for every caller. Asked by
# action_save_binary (MCP upload_file) and the multipart upload; WebDAV PUT asks
# the rule itself, and a site package's content through page_bytes_tree_guard.
sub page_bytes_guard {
    my ( $rel, $bytes ) = @_;
    if ( my ( $err, $why ) = page_bytes_refusal( $rel, $bytes ) ) {
        return { ok => 0, error => $err, kind => 'page-encoding-refused', audit_detail => $why };
    }
    return undef;
}

# The same, for every .md file under $src_abs (a package's extracted content),
# judged at the path it will have under $dst_rel. Returns the first refusal.
sub page_bytes_tree_guard {
    my ( $dst_rel, $src_abs ) = @_;
    return undef unless defined $src_abs && -d $src_abs;
    ( my $dst = $dst_rel // '' ) =~ s{^/+|/+$}{}g;
    ( my $src = $src_abs )       =~ s{/+$}{};
    my @pages;
    File::Find::find(
        { no_chdir => 1,
            wanted => sub {
                my $p = $File::Find::name;
                push @pages, $p if $p =~ /\.md\z/ && -f $p && !-l $p;
            },
        },
        $src
    );
    for my $p ( sort @pages ) {
        my $sub = substr( $p, length($src) + 1 );
        my $rel = length $dst ? "$dst/$sub" : $sub;
        open my $fh, '<:raw', $p
            or return { ok => 0, kind => 'page-encoding-refused', error => "The page '$rel' could not be "
                . 'read to check that it is UTF-8, so nothing was written. Fix its permissions in the '
                . 'package and apply it again.' };
        my $bytes = do { local $/; <$fh> };
        close $fh;
        if ( my $g = page_bytes_guard( $rel, $bytes ) ) { return $g }
    }
    return undef;
}

# SM977 (ruled 2026-10-09, "Refuse existing target"): a copy writes a NEW
# file. action_copy refuses an existing destination; MCP copy_file, which reads
# the source and writes it through action_save so every save rule applies,
# overwrote one (tmp/q15g-other-tools-probe.out). This is action_copy's check,
# for that copy: the destination as validate_path resolves it (either tree),
# refused when it exists. write_file is the way to replace a file.
sub copy_target_refusal {
    my ($dst_rel) = @_;
    my $d = validate_path($dst_rel);
    return $d unless $d->{ok};
    return _refused( 'exists', "target '$d->{rel}' already exists",
        'choose another target, or replace it with write_file' )
        if -e $d->{full};
    return undef;
}

# Every tree a docroot-relative path lives in, for form_bind_tree_guard.
sub _both_trees {
    my ($rel) = @_;
    ( my $r = $rel // '' ) =~ s{^/+}{};
    return ( Lazysite::Private::private_path( $DOCROOT, $r ), "$DOCROOT/$r" );
}

# SM1103: A FOLDER IS NEVER WHAT A SAVE WRITES, AND THE SITE ROOT IS NEVER WHAT
# A DELETE, MOVE OR COPY TAKES.
#
# The 0.15.6/0.15.7 edge walk: a save whose path the request never delivered
# resolved to the docroot - validate_path answers '/' as the site root, rightly,
# for a listing - and write_file_checked went on to create `<docroot>.<pid>.tmp`
# in the docroot's PARENT, outside the site (the tester's correction,
# 2026-10-16). The API now refuses the missing path; this is the same rule where
# the write is, for every caller (MCP, the control API, the manager): a save is a
# file, so a target that is a folder - the root included - is refused by its
# name before anything is created. And the root itself is the site: deleting,
# moving or copying it whole is not an operation any surface offers.
sub _folder_target_refusal {
    my ($result) = @_;
    return undef unless -d $result->{full};
    my $name = length $result->{rel} ? "/$result->{rel}" : '/';
    return _refused( 'is-a-folder',
        "'$name' is a folder" . ( length $result->{rel} ? '' : ' (the site root)' )
            . ', and a save writes a file',
        "name the file inside it, such as '" . ( length $result->{rel} ? $name : '' ) . "/page.md'" );
}

sub _site_root_refusal {
    my ( $rel, $what ) = @_;
    return undef if length( $rel // '' );
    return _refused( 'site-root', "'/' is the site root, and $what",
        'name a file or folder inside the site' );
}

# SM1354 (ruling 155): THE COPIES FOLDER HOLDS OPEN COPIES AND NOTHING ELSE.
# A copy is made by page-copy / copy_page, changed by a save of its text
# (action_save, below), and closed by publishing or discarding it - so every
# other verb that would put a file there, take one out or move one about is
# refused by name: an upload, a delete, a folder, a move or a copy's target. A
# copy carried out of the folder by move_file would be a publish that skipped
# the publish (its gate and its stale check).
sub _copy_path_refusal {
    my ( $rel, $what ) = @_;
    return undef unless Lazysite::PageCopy::under_copies($rel);
    return _refused( 'copy-path', "'$rel' is in the page copies folder, and $what",
        'take a copy with copy_page (page-copy), change it with write_file, and close it with '
            . 'publish_copy or discard_copy' );
}

# A save there writes an OPEN copy's text, or is refused.
sub _copy_save_refusal {
    my ($rel) = @_;
    return undef unless Lazysite::PageCopy::under_copies($rel);
    my $page = Lazysite::PageCopy::original_of($rel);
    require Lazysite::Manager::PageCopy;
    return undef if defined $page && Lazysite::Manager::PageCopy::open_copy($page);
    return _refused( 'no-copy',
        defined $page
        ? "'$rel' is the copy of '$page', and that page has no open copy"
        : "'$rel' is in the page copies folder and is not a page's copy",
        'take a copy with copy_page (page-copy) first; it is written there for you' );
}

sub action_save_binary {
    my ( $rel_path, $username, $bytes ) = @_;

    my $result = validate_path($rel_path);
    return $result unless $result->{ok};

    if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
    # check_extensions => 1: the operator's configurable blocked list applies to
    # an upload, exactly as it does to the multipart upload path.
    if ( my $why = is_blocked_config( $result->{rel}, 1 ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    # SM1103: a folder is never what a save writes.
    if ( my $d = _folder_target_refusal($result) ) { return $d }
    # SM1354: a copy is changed as text, through action_save.
    if ( my $d = _copy_path_refusal( $result->{rel}, 'an upload does not write there' ) ) { return $d }
    # The served layout or theme.
    if ( my $d = _active_artifact_guard( $result->{rel} ) ) { return $d }
    # SM976 Q15h: a page's raw bytes are valid UTF-8, or it is not written.
    if ( my $d = page_bytes_guard( $result->{rel}, $bytes ) ) { return $d }
    # SM976 Q15e; Q15f: the bytes land raw, so they are read as the processor will.
    if ( my $d = form_bind_guard( $result->{rel}, text_as_processor_reads($bytes) ) ) { return $d }

    my $limits = load_upload_limits();
    my $max    = $limits->{max_bytes} // ( 10 * 1024 * 1024 );
    if ( length($bytes) > $max ) {
        return { ok => 0, kind => 'too-large',
            error => sprintf(
                'File is %d bytes; this site accepts at most %d (%.1f MB). '
                    . 'Raise manager_upload_max_mb to change it.',
                length($bytes), $max, $max / ( 1024 * 1024 ) ) };
    }

    my $full    = $result->{full};
    my $existed = -f $full;

    my $lock_file = _lock_file( $result->{rel} );    # SM527: canonical key
    my $lrec      = _read_lock_record($lock_file);
    if ( _foreign_live_lock( $lrec, $username ) ) {
        return { ok => 0, locked => 1,
            error => "File is locked by " . ( $lrec->{user} // 'another client' ) };
    }

    if ( my $d = _acl_denied( $result->{rel}, 'write', $username ) ) { return $d }
    if ( my $d = _store_leaf_link_refusal($full) )                   { return $d }

    my $dir = dirname($full);
    my ( $mok, $merr ) = _mkpath_checked($dir);
    return { ok => 0, error => "$merr (parent folder)" } unless $mok;

    my $tmp = "$full.$$.tmp";
    unlink $tmp;    # SM1679: a stale or planted name goes; O_EXCL, O_NOFOLLOW
    sysopen( my $fh, $tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0666 )
        or return { ok => 0, error => "Cannot write file: $!" };
    binmode $fh;
    unless ( print {$fh} $bytes ) {
        my $e = "$!";
        close $fh;
        unlink $tmp;
        return { ok => 0, error => "Write failed: $e" };
    }
    unless ( close $fh ) {
        my $e = "$!";
        unlink $tmp;
        return { ok => 0, error => "Close failed: $e" };
    }
    if     ( my @st = stat $full ) { chmod $st[2] & 07777, $tmp }
    unless ( rename $tmp, $full ) {
        my $e = "$!";
        unlink $tmp;
        return { ok => 0, error => "Rename failed: $e" };
    }

    unlink $lock_file if -f $lock_file;
    log_event( 'INFO', $action, 'binary file saved',
        path => $rel_path, bytes => length($bytes), user => $auth_user );

    _git_commit( $username,
        ( $existed ? 'edit ' : 'create ' ) . $result->{rel}, $result->{rel} );
    my @followed = follow_source( $result->{rel} );    # SM1335

    my @st = stat $full;
    return {
        ok      => 1,
        path    => $result->{rel},
        bytes   => length($bytes),
        created => ( $existed ? JSON::PP::false : JSON::PP::true ),
        mtime   => ( $st[9] // 0 ),
        @followed,
    };
}

# SM1030: the refusals a save makes on what the page SAYS, in the order
# action_save has always asked them, moved here unchanged so action_save and
# draft_refusal ask one list. undef when the content may be written.
sub _content_write_refusal {
    my ( $rel, $content ) = @_;

    # SM1031 (a): the bytes this save would write are UTF-8, as Q15h holds every
    # raw door to - first, because every check below reads the text as text.
    if ( my ( $err, $why ) = text_save_refusal( $rel, $content ) ) {
        return { ok => 0, error => $err, kind => 'page-encoding-refused', audit_detail => $why };
    }

    # SM189: refuse a content page that ships raw HTML/SVG (api:/raw: front matter
    # + a script-capable content_type). It bypasses the layout/theme, is served as
    # plain text (ADR 0006), and evades the no-CDN guard. Because MCP write_file /
    # create_page route through action_save, this covers the manager save AND MCP;
    # the WebDAV PUT path enforces the same guard in lazysite-dav.pl.
    if ( my ( $err, $why ) = raw_html_page_refusal($content) ) {
        return { ok => 0, error => $err, kind => 'raw-content-refused', audit_detail => $why };
    }

    # SM748: a page whose template body does not parse is refused HERE, at the
    # choke point, rather than in one caller.
    #
    # SM708 built this check inline in lazysite-mcp.pl and its own note said the
    # manager editor and WebDAV were left unguarded. SM729 closed the WebDAV
    # half; nobody closed the other, so `action=save` - the path
    # /manager/edit actually saves through - accepted an unparseable body with
    # ok:true for four releases while WebDAV answered 415 to the same bytes.
    #
    # It belongs beside the SM189 guard above for the reason SM189's comment
    # already gives: MCP write_file and create_page route through action_save,
    # so one call here covers the manager, the control API and MCP, and only
    # the separate WebDAV stack needs its own. A guard in a caller protects
    # that caller; a guard here protects whoever is added next.
    if ( my ( $err, $why ) = page_parse_refusal( $rel, $content ) ) {
        return { ok => 0, error => $err, kind => 'template-parse-refused', audit_detail => $why };
    }

    # n812, ruling 234: a page's `addresses:` is a rule, and a rule names profiles that
    # exist. Here, so the manager save, the control API and MCP write_file/create_page
    # are covered at once; WebDAV asks the same function.
    if ( my ( $err, $why ) = page_address_profile_refusal( $rel, $content ) ) {
        return { ok => 0, error => $err, kind => 'address-profile-refused', audit_detail => $why };
    }

    # SM504: a .brief write refuses once the briefs extension owns the record on
    # this site. Covers the manager save AND MCP (write_file / create_page
    # route through here), exactly as the SM189 guard above does.
    if ( my ( $err, $why ) = brief_write_refusal($rel) ) {
        return { ok => 0, error => $err, kind => 'brief-sidecar-refused', audit_detail => $why };
    }

    # SM581: a path ending `lazysite/nav.conf` that is not the resolved nav for
    # any configured domain. It is not blocklisted (the blocklist keys on a
    # LEADING `lazysite/`), so it used to land as ordinary content and report
    # created:1 with a full cache rebuild - a success indistinguishable from the
    # write that would have worked, for a file nothing reads. Nav owns the rule;
    # it names set_nav and the host argument that reaches the real file.
    if ( my ( $err, $why ) = _with_nav(
            sub { Lazysite::Manager::Nav::nav_write_refusal($rel) } ) )
    {
        return { ok => 0, error => $err, kind => 'nav-not-here', audit_detail => $why };
    }

    # P23: a file that IS a domain's navigation (a nav_file under a content
    # root) carries no address that can run script - the rule nav-save applies.
    if ( _is_resolved_nav($rel)
        and my ( $err, $why )
        = _with_nav( sub { Lazysite::Manager::Nav::nav_url_refusal( $rel, $content ) } ) )
    {
        return { ok => 0, error => $err, kind => 'nav-unsafe-url', audit_detail => $why };
    }

    # SM976 Q15e: a page newly binding a form the caller does not reach.
    if ( my $d = form_bind_guard( $rel, $content ) ) { return $d }
    return undef;
}

# SM1030 (ruled 2026-10-12, "yes queue the preview_page draft change"): MCP
# preview_page renders a DRAFT without writing it, and a preview must not render
# something a save would refuse. So a draft is asked what a save of it at that
# path would be asked - the path (validate_path, the blocklists), the content
# (_content_write_refusal) and the per-file ACL write gate - and answers with
# the save's own refusal. Not asked, because nothing is written: the active and
# served artifact rules (a layout's or theme's files, never a page), the edit
# conflict and the lock. undef when a save would be accepted.
sub draft_refusal {
    my ( $rel_path, $username, $content ) = @_;
    my $result = validate_path($rel_path);
    return $result unless $result->{ok};
    if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    if ( my $d = _content_write_refusal( $result->{rel}, $content ) ) { return $d }
    if ( my $d = _acl_denied( $result->{rel}, 'write', $username ) )  { return $d }
    return undef;
}

sub action_save {
    my ( $rel_path, $username, $content, $mtime_check ) = @_;

    my $result = validate_path($rel_path);
    return $result unless $result->{ok};
    if ( my $d = _folder_target_refusal($result) ) { return $d }    # SM1103

    if ( defined( my $form = Lazysite::Manager::Common::form_conf_name( $result->{rel} ) ) ) {
        # SM1371: the bytes are text first, as every save's are (SM1031 a).
        if ( my ( $err, $why ) = text_save_refusal( $result->{rel}, $content ) ) {
            return { ok => 0, error => $err, kind => 'page-encoding-refused', audit_detail => $why };
        }
        if ( my $d = _form_conf_refusal( $result->{rel}, $form, 'write', $content ) ) { return $d }
    }
    else {
        if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
        if ( my $why = is_blocked_config( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    }
    if ( my $d = _active_artifact_guard( $result->{rel} ) ) { return $d }

    # SM1354: a page's copy is saved only while it is open, and is held to what a
    # save of its text at the PAGE would be held to (the page decides the form
    # binding, the nav rule and the rest).
    if ( my $d = _copy_save_refusal( $result->{rel} ) ) { return $d }
    my $copy_of = Lazysite::PageCopy::original_of( $result->{rel} );

    # SM1030: the refusals the CONTENT decides, shared with a draft preview
    # (draft_refusal) so a preview refuses what a save would.
    if ( my $d = _content_write_refusal( $copy_of // $result->{rel}, $content ) ) { return $d }

    my $full = $result->{full};

    # Whether this is a create (new file) or an edit (overwrite) - surfaced in
    # the result so callers can record a meaningful audit action.
    my $existed = -f $full;

    # Conflict check
    if ( -f $full && $mtime_check ) {
        my $current_mtime = ( stat $full )[9];
        if ( $current_mtime != $mtime_check ) {
            return {
                ok       => 0,
                conflict => 1,
                error    => "File was modified since you opened it",
                mtime    => $current_mtime,
            };
        }
    }

    # Lock check. Refuse to overwrite a file held by a live lock that the
    # saver does not own - whether that lock came from WebDAV (origin=dav,
    # opaque to the manager) or another manager user. Mirrors acquire_lock.
    # (The previous inline parser only understood the legacy "user epoch"
    # line format and silently ignored JSON/DAV locks - a lock-propagation
    # hole where a manager save could clobber a WebDAV-locked file.)
    my $lock_file = _lock_file( $result->{rel} );    # SM527: canonical key
    my $lrec      = _read_lock_record($lock_file);
    if ( _foreign_live_lock( $lrec, $username ) ) {
        return {
            ok     => 0,
            locked => 1,
            error  => $lrec->{origin} eq 'dav'
            ? "File is locked via WebDAV by " . ( $lrec->{user} // 'another client' )
            : "File is locked by " . ( $lrec->{user} // 'another user' ),
        };
    }

    # SM074: per-file ACL write gate (sysops bypass).
    if ( my $d = _acl_denied( $result->{rel}, 'write', $username ) ) { return $d }
    if ( my $d = _store_leaf_link_refusal($full) )                   { return $d }

    # Create parent directories
    my $dir = dirname($full);
    my ( $mok, $merr ) = _mkpath_checked($dir);
    return { ok => 0, error => "$merr (parent folder)" } unless $mok;

    my ( $wok, $werr ) = write_file_checked( $full, $content );
    return { ok => 0, error => $werr } unless $wok;

    # SM1354: A COPY'S SAVE IS NOT A PAGE'S. It renders nowhere, so it has no
    # cache to drop and no alias to index; it is no version of anything, so no
    # content-history commit is recorded (discarding it leaves no trace); and it
    # changes no registry. Its record names who changed it.
    if ( defined $copy_of ) {
        unlink $lock_file if -f $lock_file;
        require Lazysite::Manager::PageCopy;
        Lazysite::Manager::PageCopy::note_copy_edit( $copy_of, $username // $auth_user );
        log_event( 'INFO', $action, 'page copy saved', path => $rel_path, user => $auth_user );
        my @cst = stat($full);
        return { ok => 1, path => $rel_path, mtime => $cst[9] // 0, created => $existed ? 0 : 1,
            copy_of => "/$copy_of" };
    }

    # Invalidate cache (only for .md files that have .html cache)
    if ( $full =~ /\.md$/ ) {
        _drop_render_cache($full);
        # SM134: keep the alias-redirect map current for this content page.
        # SM528: keyed by validate_path's rel - the URL the page is served
        # under whichever tree holds it. Stripping the docroot from $full gave
        # a gated page the STORE path as its target, a row that led nowhere.
        require Lazysite::Aliases;
        Lazysite::Aliases::index_page( $DOCROOT, $result->{rel}, $content );
    }

    # Release lock
    unlink $lock_file if -f $lock_file;

    log_event( 'INFO', $action, 'file saved', path => $rel_path, user => $auth_user );

    # SM085: every save is a content-history commit (create vs edit named).
    _git_commit( $username,
        $GIT_COMMIT_MESSAGE
            // ( ( $existed ? 'edit ' : 'create ' ) . $result->{rel} ),
        $result->{rel} );

    _invalidate_registries();
    my @followed = follow_source( $result->{rel} );    # SM1335

    # A nav change shows on every page - clear all caches, and tell the caller.
    #
    # SM581: only for a path that IS a nav, and reporting what was actually
    # dropped. This keyed on ANY path ending nav.conf, against the caller's raw
    # string rather than the canonical rel: an ordinary file with that name
    # deleted every generated render on the instance and the reply claimed
    # `cache_rebuilt: all-pages` for a rebuild the write had nothing to do with.
    # all-pages is a label; the count is the fact.
    my $nav_change = _is_resolved_nav( $result->{rel} );
    my $cleared    = $nav_change ? _invalidate_all_html() : 0;

    # SM936 AO2: A PAGE BORN GATED SAYS SO, ONCE, TO THE PERSON WHO MADE IT.
    #
    # The filing's four-step case - a deleted page's rule inherited by the next
    # page at that path - does NOT reproduce any more: CF-2 above takes the rule
    # with the content, and a move re-keys it. Measured on this tree before
    # building, because a fix for a defect that is already fixed is worse than
    # nothing.
    #
    # What remains is the case the filing's AO2 was really about, and it is by
    # DESIGN rather than a leak: a rule on an ANCESTOR governs a page created
    # under it. Measured - a page written into a folder carrying
    # `read: ["@volunteers"]` answers `gated`, and the save reply said nothing at
    # all. So an author publishes a page meant to be public, it 404s to the
    # world, and the create that caused it reported four fields none of which
    # was the reason.
    #
    # ONLY ON A CREATE, and only when a rule actually gates the path. A save
    # over an existing page is not the moment of surprise - whoever wrote it the
    # first time was told - and reporting it on every write would make the field
    # noise an agent learns to skip.
    #
    # It names WHERE the rule sits, not just that one exists, because the page
    # has no rule of its own and "there is a rule somewhere above you" is the
    # half that costs the time. Failure is silent: a page that saved must not
    # report a failed save because the explanation could not be assembled.
    my @acl_note;
    if ( !$existed ) {
        my $gated = eval { Lazysite::Auth::Acl::gating_for( $DOCROOT, $result->{rel} ) };
        if ( defined $gated && $gated eq 'gated' ) {
            my $where = eval {
                Lazysite::Auth::Acl::governing_key( $DOCROOT, $result->{rel} ) };
            @acl_note = (
                acl_in_force => (
                    defined $where && length $where
                    ? "this path is gated by the rule on '$where'"
                        . ( $where eq $result->{rel} ? '' : ' (an ancestor)' )
                        . ' - it will not serve publicly until that changes'
                    : 'this path is gated by an existing access rule'
                        . ' - it will not serve publicly until that changes'
                ),
            );
        }
    }

    my @st = stat($full);
    return { ok => 1, path => $rel_path, mtime => $st[9] // 0,
        created => $existed ? 0 : 1,
        _camera_fields( $result->{rel}, $content ),    # SM1174
        @acl_note,
        @followed,
        ( $nav_change
            ? ( cache_rebuilt => 'all-pages', cache_cleared => $cleared )
            : () ) };
}

sub action_delete {
    my ( $rel_path, $username ) = @_;

    my $result = validate_path($rel_path);
    return $result unless $result->{ok};
    # SM1103: the site root is never what a delete takes.
    if ( my $d = _site_root_refusal( $result->{rel}, 'a delete does not remove it' ) ) { return $d }

    if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    if ( my $d = _copy_path_refusal( $result->{rel}, 'a copy is closed by discarding it' ) ) { return $d } # SM1354
    if ( my $d = _active_artifact_guard( $result->{rel} ) ) { return $d }

    # SM074: per-file ACL write gate (sysops bypass).
    if ( my $d = _acl_denied( $result->{rel}, 'write', $username ) ) { return $d }

    my $full = $result->{full};

    # SM019b: empty directories are deletable from the manager.
    # Non-empty ones are rejected - no recursive delete.
    if ( -d $full ) {
        opendir my $dh, $full
            or return { ok => 0, error => "Cannot read directory: $!" };
        my @entries = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;
        if (@entries) {
            return _refused( 'not-empty', "'$result->{rel}' is a folder with entries in it",
                'delete its entries first, or move them' );
        }
        rmdir $full
            or return { ok => 0, error => "Cannot remove directory: $!" };
        # CF-2: a directory takes its descendants' entries with it - the paths
        # they name no longer exist.
        Lazysite::Auth::Acl::forget_path( $result->{rel} );
        log_event( 'INFO', $action, 'directory deleted',
            path => $rel_path, user => $auth_user );
        return { ok => 1, path => $rel_path, follow_source( $result->{rel} ) };   # SM1335
    }

    return _refused( 'not-found', "'$result->{rel}' does not exist as a file",
        'list_files or the Files page shows what is there' )
        unless -f $full;

    unlink $full or return { ok => 0, error => "Cannot delete: $!" };

    _drop_render_cache($full);

    # SM134: drop this page's alias-redirect entries. SM528: by the same rel
    # the save indexed them under, so a gated page's rows can be removed.
    if ( $full =~ /\.md$/ ) {
        require Lazysite::Aliases;
        Lazysite::Aliases::deindex_page( $DOCROOT, $result->{rel} );
    }

    # CF-2: the rule goes with the content. An entry outlives the file it
    # governs, so a file created later at the same path - by ANY surface - is
    # born governed by a rule nobody set, owned by whoever owned the file that
    # used to be there. DAV's DELETE has dropped entries since SM212 under a
    # comment saying "the manager's delete has always done this"; it never did,
    # so the fix reached one surface out of four.
    # SM1242: a rule keyed by the page's stem goes too - folded into the page's
    # own key first (Acl::fold_page_stem, shared with every mover and DAV).
    Lazysite::Auth::Acl::fold_page_stem( $DOCROOT, $result->{rel} );
    Lazysite::Auth::Acl::forget_path( $result->{rel} );

    # SM507: the store entry goes with the file - an entry for a deleted
    # page is an orphan nothing can discover (the field proved it with three).
    require Lazysite::Manager::Briefs;
    Lazysite::Manager::Briefs::store_entry_remove( $DOCROOT, $result->{rel} );

    log_event( 'INFO', $action, 'file deleted', path => $rel_path, user => $auth_user );
    # SM085: record the deletion in the content history.
    _git_commit( $username, "delete $result->{rel}", $result->{rel} );
    _invalidate_registries();

    return { ok => 1, path => $rel_path, follow_source( $result->{rel} ) };    # SM1335
}

# SM1679: a name in the private store that is a link, dangling or not, is not written,
# moved onto or replaced by a manager writer, as WebDAV refuses it (the answer is the
# manager's). `-e` is false for a dangling link, so the name looked free and the writer
# replaced the link. Undef when the name is not a link in the store.
sub _store_leaf_link_refusal {
    my ($full) = @_;
    my $sroot = Lazysite::Private::private_root($DOCROOT);
    return undef unless defined $full && defined $sroot && index( $full, "$sroot/" ) == 0 && -l $full;
    return { ok => 0, kind => 'refused',
        error => 'Refused: a link stands at this name in the private store, and nothing is written through a link. Nothing was changed.' };
}

# SM530: make_path that RETURNS rather than dies - the Private::_mkpath shape.
#
# File::Path::make_path CROAKS on failure, so `make_path($full) or return`
# never reached its `or`, and the bare `make_path($dir) unless -d $dir` before
# each write died the same way: the CGI ended with "mkdir ...: Permission
# denied", the caller saw a tool error, and no audit line was written - the
# SM296 lesson, repeated on the manager's own directories. Returns (1) when the
# directory exists afterwards, else (0, message) for a refusal hash.
sub _mkpath_checked {
    my ($dir) = @_;

    # SM1679: a folder in the private store is made by the walk that follows no link,
    # and a store folder that EXISTS is walked too - a link in the chain leads a write
    # outside the store whether or not the folder is there.
    my $sroot = Lazysite::Private::private_root($DOCROOT);
    if ( defined $sroot && ( $dir eq $sroot || index( $dir, "$sroot/" ) == 0 ) ) {
        my ( $ok, $why ) = Lazysite::Private::safe_mkpath( $DOCROOT, $dir );
        return (1) if $ok;
        return ( 0, "Refused: $why" ) if $why;
        return ( 0, "Cannot create directory: $!" );
    }
    return (1) if -d $dir;
    my $err;
    make_path( $dir, { error => \$err } );
    return (1) if -d $dir;
    my $why = '';
    if ( ref $err eq 'ARRAY' && @$err ) {
        my ( $path, $msg ) = %{ $err->[0] };
        $why = $msg // '';
    }
    return ( 0, 'Cannot create directory' . ( length $why ? ": $why" : '' ) );
}

sub action_mkdir {
    my ( $rel_path, $username ) = @_;
    $username //= $auth_user;

    my $result = validate_path($rel_path);
    return $result unless $result->{ok};

    if ( my $why = is_blocked_path( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $result->{rel} ) ) { return _blocked( $result->{rel}, $why, 'blocked-config' ) }
    if ( my $d = _copy_path_refusal( $result->{rel}, 'its folders are made with the copies' ) ) { return $d } # SM1354
    if ( my $d = _active_artifact_guard( $result->{rel} ) ) { return $d }

    # SM979: a folder made is a write at its path, so the path's write rule
    # applies - mkdir asked no rule at all.
    if ( my $d = _acl_denied( $result->{rel}, 'write', $username ) ) { return $d }

    my $full = $result->{full};
    return _refused( 'exists', "'$result->{rel}' already exists",
        'choose another name, or use what is there' )
        if -e $full;

    my ( $mok, $merr ) = _mkpath_checked($full);
    return { ok => 0, error => $merr } unless $mok;

    log_event( 'INFO', $action, 'directory created',
        path => $rel_path, user => $auth_user );

    return { ok => 1, path => $rel_path };
}

# SM077: rename / move a file or directory. Validates + deny-checks both ends,
# refuses an existing target or a live foreign lock on the source, enforces the
# per-file ACL (write on the source), then moves the file and any generated
# .html cache, and re-keys the source's ACL entry AND every entry beneath it
# to the new path (SM518), re-syncing the private store for each.
sub action_move {
    my ( $src_rel, $dst_rel, $username ) = @_;
    my $s = validate_path($src_rel);
    return $s unless $s->{ok};
    my $d = validate_path($dst_rel);
    return $d unless $d->{ok};

    for my $r ( $s->{rel}, $d->{rel} ) {
        if ( my $why = is_blocked_path($r) ) { return _blocked( $r, $why, 'blocked' ) }
        if ( my $why = is_blocked_config($r) ) { return _blocked( $r, $why, 'blocked-config' ) }
        if ( my $g = _copy_path_refusal( $r, 'a copy is published or discarded, never moved' ) ) { return $g } # SM1354
    }
    if ( my $g = _active_artifact_guard( $s->{rel}, $d->{rel} ) ) { return $g }
    # SM1103: nor a move.
    if ( my $g = _site_root_refusal( $s->{rel}, 'a move does not take it' ) ) { return $g }

    my ( $src_full, $dst_full ) = ( $s->{full}, $d->{full} );
    return _refused( 'not-found', "source '$s->{rel}' does not exist",
        'check the path with list_files' )
        unless -e $src_full;
    return _refused( 'exists', "target '$d->{rel}' already exists",
        'choose another target, or delete it first' )
        if -e $dst_full;
    if ( my $dl = _store_leaf_link_refusal($dst_full) ) { return $dl }

    # SM976 Q15e: a page moved is a new binding where it lands.
    if ( my $g = form_bind_tree_guard( $d->{rel}, $src_full, _both_trees( $s->{rel} ) ) ) { return $g }

    # Refuse a live foreign lock on the source (mirror action_save).
    my $lock_file = _lock_file( $s->{rel} );         # SM527: canonical key
    my $lrec      = _read_lock_record($lock_file);
    if ( _foreign_live_lock( $lrec, $username ) ) {
        return { ok => 0, locked => 1,
            error => "Source is locked by " . ( $lrec->{user} // 'another user' ) };
    }

    # Per-file ACL: write access on the source (operators bypass).
    if ( my $deny = _acl_denied( $s->{rel}, 'write', $username ) ) { return $deny }

    # SM979: AND ON THE TARGET. A move writes a file at the destination, and
    # every file write applies that path's write rule - a move asked the
    # source's rule only, so an author could land a file in a folder whose
    # rule names somebody else.
    if ( my $deny = _acl_denied( $d->{rel}, 'write', $username ) ) { return $deny }

    # SM1309 (ruling 46): the rules the move carries land under whatever encloses
    # the target, and are held to it as a rule written there is - or a wide rule
    # written where nothing encloses it could be moved into a protected area.
    if ( my $no = Lazysite::Auth::Acl::move_widening_refusal( $s->{rel}, $d->{rel}, $username,
            bypass => file_rule_bypass() ) )
    {
        return $no;
    }

    my $dst_dir = dirname($dst_full);
    my ( $mok, $merr ) = _mkpath_checked($dst_dir);
    return { ok => 0, error => "$merr (target folder)" } unless $mok;

    # SM518: A FOLDER THAT SPANS BOTH TREES MOVES IN BOTH TREES.
    #
    # A public folder holding one gated file exists in the docroot AND in the
    # private store (SM286 moved the file, and its parent directories came
    # with it). validate_path resolves such a folder to the store half -
    # private wins, the fail-safe direction for a READ - so the single
    # rename below carried the gated half into the public destination and
    # left the public half at the old path: the protected pages exposed, the
    # ordinary ones stranded, ok:1 either way. Each half is renamed within
    # its own tree, so no byte changes tree here; the store sync further
    # down is the one sanctioned mover and settles each rule's placement.
    # A mixed folder bound for a destination INSIDE a gated folder would need
    # the two halves merged into one, and is refused rather than half-done.
    my $priv_src = Lazysite::Private::private_path( $DOCROOT, $s->{rel} );
    my $pub_src  = $s->{public_full};
    my $split    = ( -d $src_full
            && defined $priv_src
            && -d $priv_src
            && defined $pub_src
            && -d $pub_src ) ? 1 : 0;
    if ($split) {
        return { ok => 0,
            error => 'Source folder holds both public and protected content '
                . 'and the target is inside a protected folder; move the '
                . 'protected entries separately first' }
            if ( $d->{store} // '' ) eq 'private';
        my $priv_dst = Lazysite::Private::private_path( $DOCROOT, $d->{rel} );
        return _refused( 'exists', "target '$d->{rel}' already exists in the protected store",
            'choose another target, or delete it first' )
            if !defined $priv_dst || -e $priv_dst;
        my $priv_dir = dirname($priv_dst);
        eval { make_path($priv_dir) unless -d $priv_dir };    # croaks (SM296)
        return { ok => 0,
            error => 'Move failed: cannot create the private store folder '
                . 'for the target' }
            unless -d $priv_dir;
        rename( $priv_src, $priv_dst )
            or return { ok => 0, error => "Move failed: $!" };
        unless ( rename( $pub_src, $dst_full ) ) {
            my $err = $!;
            rename( $priv_dst, $priv_src );    # put the store half back
            return { ok => 0, error => "Move failed: $err" };
        }
    }
    else {
        rename( $src_full, $dst_full )
            or return { ok => 0, error => "Move failed: $!" };
    }

    # Move any generated .html cache alongside.
    if ( $src_full =~ /\.md$/ ) {
        ( my $src_cache = $src_full ) =~ s/\.md$/.html/;
        ( my $dst_cache = $dst_full ) =~ s/\.md$/.html/;
        rename( $src_cache, $dst_cache ) if -f $src_cache;
        # SM110: per-alias-host copies are not moved - drop both the source
        # copies (the page's URL changed) and any lingering ones at the
        # destination path; each host re-renders on its next request.
        unlink_host_copies( $DOCROOT, $src_cache );
        unlink_host_copies( $DOCROOT, $dst_cache );
    }

    # Re-key the ACL entries to the new path.
    #
    # SM518: the key AND EVERY KEY BENEATH IT. This re-keyed the exact source
    # key only, so a folder rename left each per-file rule under it at the
    # old path - docs/team/a.md under read:[alice] became archive/team/a.md
    # with no rule and no report. Acl::rekey_path is the one definition (CF-2)
    # and DAV already used it; this was the copy it missed. The old keys are
    # listed BEFORE the re-key so each new key can be synced below; the same
    # prefix test as rekey_path, so docs-archive is not a child of docs.
    #
    # SM1257: and the rule keyed by the page's STEM. A page drafted through
    # "/about" holds its rule at `about`, which the re-key below never touched:
    # moved to other.md the page left its draft behind and was published. It is
    # folded into the page's own key first, so the re-key carries it.
    Lazysite::Auth::Acl::fold_page_stem( $DOCROOT, $s->{rel} );
    my ( $sk, $dk ) = ( _acl_norm( $s->{rel} ), _acl_norm( $d->{rel} ) );
    my @store_warnings;
    my @old_keys = grep { $_ eq $sk || index( $_, "$sk/" ) == 0 }
        sort keys %{ load_acls() };
    if ( @old_keys && Lazysite::Auth::Acl::rekey_path( $sk, $dk ) ) {
        my $acls = load_acls();

        # SM286: the ACL follows the path, so the CONTENT has to follow the ACL.
        #
        # The rename above puts the bytes wherever the destination resolved,
        # which for a new path under a public folder is the docroot - so moving
        # a protected page would carry its rule to the new key while leaving the
        # content public. The rule would still be enforced by the engine and
        # ignored by any front end serving the file directly: SM283 exactly,
        # reintroduced by a rename.
        #
        # Re-syncing against each NEW key settles it in one place, whichever
        # direction the move went, and covers un-protecting by moving out of a
        # gated folder just as well. Parent before child (sorted), so a folder
        # rule moves the folder and a file rule inside it then finds its
        # bytes already where they belong.
        for my $old (@old_keys) {
            my $new = $old eq $sk ? $dk : $dk . substr( $old, length $sk );
            push @store_warnings, _sync_private_store( $new, $acls->{$new} );
        }
    }

    # SM134 follow-ups: the page's canonical URL changed - re-key its
    # alias-redirect entries too (per page under a moved directory).
    require Lazysite::Aliases;
    Lazysite::Aliases::reindex_move( $DOCROOT, $s->{rel}, $d->{rel} );

    # SM507: the store entry follows the rename - SM245's recorded interim
    # (entry stays under the old key), closed. A rename must not split a
    # page from its own record of intent.
    require Lazysite::Manager::Briefs;
    Lazysite::Manager::Briefs::store_entry_move( $DOCROOT, $s->{rel}, $d->{rel} );

    unlink $lock_file if -f $lock_file;
    log_event( 'INFO', $action, 'file moved',
        from => $src_rel, to => $dst_rel, user => $auth_user );
    # SM085: a move (and its sidecar) is ONE commit; the source deletion and
    # the destination are staged together. SM175: recorded as a first-class move
    # (Lazysite-Renamed-From: $s->{rel}) so content history follows the rename.
    _git_commit_move( $username, "move $s->{rel} -> $d->{rel}", $s->{rel},
        $s->{rel}, $d->{rel},
    );
    _invalidate_registries();
    return { ok => 1, from => $s->{rel}, to => $d->{rel},
        follow_source( $s->{rel}, $d->{rel} ),    # SM1335
        ( @store_warnings ? ( warnings => \@store_warnings ) : () ) };
}

# SM: duplicate a file. Like action_move but copies rather than renames, needs
# only READ on the source, and the duplicate is a fresh file owned by whoever
# made it. The generated .html cache is NOT copied - the copy re-renders on
# first request. (SM245 retired the .brief sidecar; there is none to copy.)
sub action_copy {
    my ( $src_rel, $dst_rel, $username ) = @_;
    my $s = validate_path($src_rel);
    return $s unless $s->{ok};
    my $d = validate_path($dst_rel);
    return $d unless $d->{ok};

    for my $r ( $s->{rel}, $d->{rel} ) {
        if ( my $why = is_blocked_path($r) ) { return _blocked( $r, $why, 'blocked' ) }
        if ( my $why = is_blocked_config($r) ) { return _blocked( $r, $why, 'blocked-config' ) }
    }
    # Only the DESTINATION is a write: copying a file OUT of the theme being
    # served is how a sysop starts a copy by hand, and reading it is fine.
    if ( my $g = _active_artifact_guard( $d->{rel} ) ) { return $g }
    # SM1354: and a page's copy is taken by page-copy, never by a file copy.
    if ( my $g = _copy_path_refusal( $d->{rel}, 'a page is copied there by copy_page' ) ) { return $g }
    # SM1103: nor a copy (the whole site, copied into itself).
    if ( my $g = _site_root_refusal( $s->{rel}, 'a copy does not take it' ) ) { return $g }

    my ( $src_full, $dst_full ) = ( $s->{full}, $d->{full} );
    return _refused( 'not-found', "source '$s->{rel}' does not exist",
        'check the path with list_files' )
        unless -e $src_full;
    return _refused( 'is-a-directory', "'$s->{rel}' is a folder, and copy takes one file",
        'copy the files inside it one at a time, or copy_theme for a theme' )
        if -d $src_full;
    return _refused( 'exists', "target '$d->{rel}' already exists",
        'choose another target, or delete it first' )
        if -e $dst_full;

    # Per-file ACL: READ access on the source (operators bypass).
    if ( my $deny = _acl_denied( $s->{rel}, 'read', $username ) ) { return $deny }

    # SM979: and WRITE access on the target - the copy is a file written there.
    if ( my $deny = _acl_denied( $d->{rel}, 'write', $username ) ) { return $deny }

    # SM976 Q15e: a copy of a binding page is a new binding where it lands.
    if ( my $g = form_bind_tree_guard( $d->{rel}, $src_full ) ) { return $g }

    # Ruling 206: the copy writes its owner rule, so a broken store refuses it
    # before a byte is copied (acls_write_refusal).
    if ( defined $username && length $username ) {
        if ( my $no = acls_write_refusal() ) { return $no }
    }

    my $dst_dir = dirname($dst_full);
    my ( $mok, $merr ) = _mkpath_checked($dst_dir);
    return { ok => 0, error => "$merr (target folder)" } unless $mok;
    return { ok => 0, error => "Refused: a link stands at that name, and nothing is written through a link" } # SM1679
        if -l $dst_full;
    copy( $src_full, $dst_full )
        or return { ok => 0, error => "Copy failed: $!" };

    # The duplicate is a fresh file owned by its creator (fresh ACL, no inherited
    # read/write lists from the source).
    if ( defined $username && length $username ) {
        my $acls = load_acls();
        $acls->{ _acl_norm( $d->{rel} ) } = { owner => $username };
        save_acls($acls);
    }

    # SM134 follow-ups: index the duplicate's aliases now, not on its next save
    # (same last-writer-wins collision rule as a save, since the copy still
    # carries the source's alias list).
    require Lazysite::Aliases;
    Lazysite::Aliases::reindex_copy( $DOCROOT, $d->{rel} );

    log_event( 'INFO', $action, 'file copied',
        from => $src_rel, to => $dst_rel, user => $auth_user );
    # SM085: the duplicate (and its copied sidecar) is one commit.
    _git_commit( $username, "copy $s->{rel} -> $d->{rel}",
        $d->{rel} );
    _invalidate_registries();
    return { ok => 1, from => $s->{rel}, to => $d->{rel}, follow_source( $d->{rel} ) }; # SM1335
}

# SM096: migrate a remote .url page to local ownership. Fetch the remote body
# through the shared GUARDED fetch (Lazysite::Fetch - same SSRF guard the
# processor uses), write it as a sibling .md, then drop the .url. The page becomes
# local content (the .md wins over the .url in the processor anyway); the ACL
# entry is carried across and any cached render is cleared. (SM245 retired the
# .brief sidecar; there is none to carry.)
sub action_migrate_to_local {
    my ( $rel, $username ) = @_;
    my $s = validate_path($rel);
    return $s                                      unless $s->{ok};
    return { ok => 0, error => 'Not a .url page' } unless $s->{rel} =~ /\.url$/;
    if ( my $why = is_blocked_path( $s->{rel} ) ) { return _blocked( $s->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $s->{rel} ) ) { return _blocked( $s->{rel}, $why, 'blocked-config' ) }

    my $url_full = $s->{full};
    return { ok => 0, error => 'Source not found' } unless -f $url_full;

    ( my $md_rel  = $s->{rel} ) =~ s/\.url$/.md/;
    ( my $md_full = $url_full ) =~ s/\.url$/.md/;
    return { ok => 0, error => 'A .md already exists at this path' } if -e $md_full;

    # Per-file ACL: write access on the target page (operators bypass).
    if ( my $deny = _acl_denied( $s->{rel}, 'write', $username ) ) { return $deny }

    # Ruling 206: the migration re-keys the page's rule (acls_write_refusal).
    if ( my $no = acls_write_refusal() ) { return $no }

    open my $uf, '<', $url_full or return { ok => 0, error => 'Cannot read the .url file' };
    my $url = do { local $/; <$uf> };
    close $uf;
    $url =~ s/^\s+|\s+$//g;
    return { ok => 0, error => 'The .url file is empty' } unless length $url;

    require Lazysite::Fetch;
    my $body = Lazysite::Fetch::fetch_url($url);
    return { ok => 0, error => "Could not fetch $url (unreachable, blocked by the "
            . "SSRF guard, or a non-success response)" }
        unless defined $body;

    # SM976 Q15e: the fetched body becomes a local page, and its front matter
    # binds whatever form it names.
    if ( my $g = form_bind_guard( $md_rel, $body ) ) { return $g }

    my ( $wok, $werr ) = write_file_checked( $md_full, $body );
    return { ok => 0, error => "Could not write the local page: $werr" } unless $wok;

    unlink $url_full;    # the page is now local; the .md serves it

    # Re-key the ACL entry from the .url to the .md (ownership carries over).
    my $acls = load_acls();
    my ( $uk, $mk ) = ( _acl_norm( $s->{rel} ), _acl_norm($md_rel) );
    if ( exists $acls->{$uk} ) {
        $acls->{$mk} = delete $acls->{$uk};
        save_acls($acls);
    }

    _drop_render_cache($md_full);

    # SM134 follow-ups: the fetched body may declare aliases - index the new
    # local page now rather than on its next save (same gap as move/copy).
    require Lazysite::Aliases;
    Lazysite::Aliases::index_page( $DOCROOT, $md_rel, $body );

    log_event( 'INFO', $action, 'migrated .url to local .md',
        from => $s->{rel}, to => $md_rel, url => $url, user => $auth_user );
    # SM085: the .url removal and the new local .md are one commit.
    _git_commit( $username, "migrate $s->{rel} -> $md_rel",
        $s->{rel}, $md_rel,
    );
    _invalidate_registries();
    return { ok => 1, from => $s->{rel}, to => $md_rel, url => $url };
}

# --- Registries and the render cache ------------------------------------------
# Invalidation for the generated registries (sitemap.xml, llms.txt, feed.*) and
# for the .html render cache. Called by the CRUD actions above and exposed to
# MCP and the control API through the two public wrappers.

# PC-4/SM516: drop a page's generated render.
#
# The .html beside the .md, plus SM110's per-alias-host copies of it. Written
# three times (save, delete, migrate); this is action_delete's spelling, the
# general one - the host sweep asks whether the path is a page, the local
# unlink cannot delete anything else because a non-.md path leaves $cache
# equal to $full, which the caller has already dealt with.
sub _drop_render_cache {
    my ($full) = @_;
    ( my $cache = $full ) =~ s/\.md$/.html/;
    unlink $cache if -f $cache;
    # SM110: drop the per-alias-host copies of this page's render too.
    unlink_host_copies( $DOCROOT, $cache ) if $full =~ /\.md$/;
    return;
}

# SM087: a content create/delete/move changes the page set (or a page's lastmod),
# so the generated registries (sitemap.xml, llms.txt, feed.*) are now stale.
# Removing the generated outputs makes the processor regenerate them fresh on the
# next request (update_registries rebuilds a missing output) - the cross-process
# refresh that fixes "deleted page still in sitemap/llms".
#
# SM251: and it must clear them for EVERY content root, not just the docroot.
# update_registries (SM110/SM151) writes a domain's registries INTO that domain's
# content root - that is the whole point of per-domain registries - while this
# only ever unlinked "$DOCROOT/$out". So on a multi-domain instance the
# invalidation missed the file it was aiming at: deleting a page under a domain's
# content root left THAT domain's sitemap and llms.txt untouched, and the entry
# survived until the TTL expired. The reported symptom ("a deleted page stays in
# the sitemap") was read as slow convergence; it was the refresh aiming at the
# wrong file.
#
# Over-invalidating is the safe direction here: a registry that is regenerated
# unnecessarily costs one rebuild on the next request, whereas one that is missed
# serves a page that no longer exists.
sub _registry_roots {
    my %seen  = ( $DOCROOT => 1 );
    my @roots = ($DOCROOT);

    # Reuse the domain parser rather than re-reading the conf here - SM255's
    # lesson about one file with several readers applies to parsing too.
    my $r = _with_domains( sub { Lazysite::Manager::Domains::domains_list() } );
    return @roots unless ref $r eq 'HASH' && $r->{ok};

    for my $d ( @{ $r->{domains} || [] } ) {
        my $cr = $d->{content_root} // '';
        next unless length $cr;
        $cr =~ s{^/+|/+$}{}g;
        next if !length $cr || $cr =~ m{(?:^|/)\.\.(?:/|$)};
        my $full = "$DOCROOT/$cr";
        next if $seen{$full}++;
        push @roots, $full if -d $full;
    }
    return @roots;
}

# SM264: the public entry points. The invalidator and its root list are called
# from outside this module now (the regenerate_registries MCP tool), and reaching
# into a private sub from another file is exactly the coupling the leading
# underscore is there to discourage.
sub invalidate_registries { return _invalidate_registries() }

# SM301: the control-API twin of MCP's regenerate_registries (SM264). One
# implementation for both channels, so the two cannot answer differently - the
# thing t/lint/23 exists to prevent.
#
# Clears every content root, not just the docroot's (SM251), so a multi-domain
# instance is handled in one call.
sub action_regenerate_registries {
    my $docroot = $DOCROOT;
    my @roots   = _registry_roots();
    my ( $shadowed, $cleared ) = _invalidate_registries( \@roots );
    my @shadowed = @{$shadowed};
    my @rel      = map {
        my $r = $_;
        $r =~ s{^\Q$docroot\E/*}{};
        length $r ? "/$r" : '/';
    } @roots;
    return {
        ok            => 1,
        cleared_roots => \@rel,
        # SM442: what was actually unlinked, alongside the roots considered.
        # cleared_roots alone could not tell four files from none.
        cleared_files => $cleared,
        cleared_count => scalar @{$cleared},
        # SM433: a file sitting at the old in-docroot location WINS over the
        # generated one, so clearing the cache changes nothing a visitor sees.
        # Say which files, because "I regenerated and nothing changed" is
        # exactly the report this used to produce and could not explain.
        ( @shadowed ? ( shadowed_by_files => \@shadowed ) : () ),
        note => (
            @shadowed
            ? 'The registries are cleared, BUT the file(s) in shadowed_by_files '
                . 'sit in the document root and are served in preference to the '
                . 'generated ones - so regenerating will not change what a '
                . 'visitor sees until they are removed or renamed. They are not '
                . 'deleted here: a sysop may have written them deliberately.'
            : 'The registries are cleared and rebuild on the next '
                . 'request for one. Fetch /sitemap.xml (or the registry you care '
                . 'about) to force it, then verify.'
        ),
    };
}
sub registry_roots { return _registry_roots() }

# SM433: CLEAR WHAT THE SERVER ACTUALLY READS.
#
# SM293 step 3 moved the generated registries OUT of the document root and into
# lazysite/cache/registries/<root-key>/<name>, served on request. This
# invalidator was not moved with them: it went on deleting $root/<name>, the
# pre-SM293 location, so `regenerate-registries` reported cleared_roots and
# cleared nothing the server reads. The artefact then stayed stale for the full
# four-hour TTL while the control said it had done its job - the
# reports-success-does-nothing shape, in the one control an operator reaches
# for when a registry looks wrong. Measured in the field: two regenerate calls,
# both reporting success, the served sitemap unchanged.
#
# AND THE OLD BEHAVIOUR WAS DESTRUCTIVE. Since SM293, _serve_registry returns
# early when $root/<name> exists, because "an operator who wrote their OWN
# sitemap.xml as content keeps it". So the path this used to delete is now a
# supported place for OPERATOR CONTENT - and a regenerate call would have
# deleted a hand-written sitemap without saying so. It no longer touches it.
#
# A leftover engine-written copy from before SM293 still shadows the generated
# registry, and that is now REPORTED rather than silently removed: telling an
# operator which file is winning is better than deleting a file we cannot prove
# we wrote.
# SM442: returns ( \@shadowed, \@cleared ) - the second list being the cache
# files this call ACTUALLY unlinked.
#
# It used to return @shadowed alone, and the caller reported `cleared_roots`
# built from _registry_roots() - the roots CONSIDERED, never the unlinks. So a
# call that removed four files and a call that removed none returned the same
# thing, and "I regenerated and nothing changed" - the exact report SM433 was
# written to explain - came back from the field against a call that may have
# done nothing at all. Every early return below is silent to the caller for the
# same reason: no templates directory means this returns immediately having
# cleared nothing, and the response still listed every root.
#
# Reporting the unlinks makes that visible in the FIRST response instead of
# after an afternoon of probing: zero files against seven roots is a finding.
#
# PCO-3/SM516: takes the root list when the caller already has one.
# action_regenerate_registries derives it to report cleared_roots and then
# called here, which derived it again - two domains_list parses of
# lazysite.conf per regenerate call. Passed nothing (the public wrapper, and
# every save / delete / move) it derives its own, exactly as before.
# SM1152 (SM1082 Q5): A WRITE THAT CHANGES CONTENT TRIGGERS THE REBUILD AFTER
# IT COMPLETES. The invalidation above drops the outputs, so the next request
# for one would build them inside itself - 1.5-3 s on an 1,800-rule fixture
# (SM1069) - and so would the first page render. Dropping records which registry
# is owed; start_registry_rebuild, called when the manager request has finished
# (the END block in lazysite-manager-api.pl), runs the processor, detached, for
# it. That one request builds every missing output; whoever arrives meanwhile
# waits on the processor's own lock, which is one scan, as before.
#
# NOT inside the action. A unit test, the control API and MCP call the actions
# in a process that is not a request and must not leave a process behind them.
# Those paths rebuild on the next request, as they did.
#
# Runs for the host this manager request came in on, which is the primary
# unless the manager is browsed on a domain's own name; another domain's
# registries are rebuilt by its next request.
our $REBUILD_URI;

sub start_registry_rebuild {
    my $uri = $REBUILD_URI;
    return 0 unless defined $uri;
    $REBUILD_URI = undef;

    my $processor = Lazysite::Manager::Common::processor_path();
    return 0 unless defined $processor && -f $processor;

    # Detached: no session, no terminal, no pipe the web server is waiting on
    # (SM1446: the one helper, shared with the full backup).
    my $detached = Lazysite::Util::detach();
    return $detached if defined $detached;

    # A request for the registry, made for nobody: the manager's identity and
    # cookie are not the processor's business, and a preview is no visit.
    delete @ENV{ grep { /\AHTTP_(?:COOKIE|AUTHORIZATION|X_REMOTE_)/ } keys %ENV };
    @ENV{qw(REQUEST_METHOD REDIRECT_URL REQUEST_URI QUERY_STRING DOCUMENT_ROOT LAZYSITE_PREVIEW)}
        = ( 'GET', $uri, $uri, '', $DOCROOT, '1' );
    delete @ENV{qw(CONTENT_LENGTH CONTENT_TYPE)};
    exec {$^X} $^X, $processor or POSIX::_exit(127);
    POSIX::_exit(127);
}

sub _invalidate_registries {
    my ($roots) = @_;
    my @roots = ref $roots eq 'ARRAY' ? @{$roots} : _registry_roots();

    my $rdir = _lz() . "/templates/registries";
    return ( [], [] ) unless -d $rdir;
    opendir my $dh, $rdir or return ( [], [] );
    my @tt = grep { /\.tt$/ } readdir $dh;
    closedir $dh;

    my $cache = _lz() . "/cache/registries";
    my @shadowed;
    my @cleared;
    # SM483: derive the key the way the PROCESSOR derives it - from realpaths
    # on BOTH sides. A symlink anywhere in a content root (or in the docroot
    # itself) used to split the pair: the processor cached under the resolved
    # path's key while this stripped the configured spelling, so regenerate
    # reported cleared_count:0 while the stale registry kept serving until
    # its TTL. Reproduced by rig against HEAD; the mechanism is recorded in
    # the SM483 filing.
    my $real_docroot = Cwd::realpath($DOCROOT) // $DOCROOT;
    for my $root (@roots) {
        my $real_root = Cwd::realpath($root) // $root;
        my $key       = $real_root;
        # Strip whichever docroot spelling prefixes the resolved root - the
        # env's own, or its resolution - so the key matches the processor's
        # for a symlinked docroot AND a symlinked content root alike.
        $key =~ s{\A\Q$real_docroot\E/?}{} or $key =~ s{\A\Q$DOCROOT\E/?}{};
        $key =~ s{[^A-Za-z0-9._-]+}{_}g;
        $key = '_root' unless length $key;

        for my $t (@tt) {
            ( my $out = $t ) =~ s/\.tt$//;
            my $cached = "$cache/$key/$out";
            if ( -f $cached && unlink $cached ) {
                push @cleared, "$key/$out";
                $REBUILD_URI //= "/$out"; # SM1152: owed, started once the request is over
            }

            # Not deleted - reported. See above.
            # SM500: NEVER an absolute filesystem path in a partner-facing
            # report. The docroot case was trimmed site-relative; a non-docroot
            # content root fell through as $root/$out - the full server path,
            # over MCP, precisely on the multi-domain sites where SM483's
            # registry conditions live and people debug them. The path is now
            # docroot-relative for every root (the roots all live under it).
            push @shadowed,
                ( $root eq $DOCROOT
                ? "/$out"
                : do { ( my $rel = "$root/$out" ) =~ s{\A\Q$DOCROOT\E/?}{/}; $rel } )
                if -f "$root/$out";
        }
    }
    return ( \@shadowed, \@cleared );
}

# SM087: a site-wide config change (nav.conf) appears on every rendered page, so
# the per-page cache clear isn't enough - drop every generated .html so all pages
# re-render with the new nav on the next request.
#
# SM581: returns HOW MANY renders it dropped. The caller used to answer a nav
# write with the fixed string `all-pages`, which is a description of the
# intention and not of the outcome - the one thing that distinguishes a rebuild
# from a claim of one is the number of files that went.
sub _invalidate_all_html {
    my $cleared = 0;
    my @stack   = ($DOCROOT);
    while (@stack) {
        my $dir = pop @stack;
        opendir my $dh, $dir or next;
        for my $e ( readdir $dh ) {
            next if $e =~ /^\./;
            my $full = "$dir/$e";
            if ( -d $full ) { push @stack, $full unless $e =~ /^(?:lazysite|lazysite-assets)$/; next }
            next unless $e =~ /\.html$/;
            # SM852: a render only. An .html with no page source beside it is a
            # legacy page or an author's partial, and a nav save deleted them
            # all - the sweep Themes guards (SM072) was never guarded here.
            ( my $base = $full ) =~ s/\.html\z//;
            next unless Lazysite::Manager::Common::render_source_exists($base);
            $cleared++ if unlink $full;
        }
        closedir $dh;
    }
    # SM110: the sweep above skips lazysite/ - drop the per-alias-host cache
    # tree wholesale too (a nav change shows on every page of every host).
    clear_host_cache($DOCROOT);
    return $cleared;
}

# SM134 follow-ups: the current alias-redirect map for the manager's read-only
# Aliases card - rows of { alias, target, code }, sorted by alias. Aliases are
# authored in page front matter (`aliases:` / `aliases_temp:`); there is nothing
# to edit here, so this is a plain read (no path, no ACL - the map holds only
# site-local URL pairs).
sub action_aliases_list {
    my ( $host, $path ) = @_;
    require Lazysite::Aliases;
    # SM440: aliases are per-domain now. Without a host this lists the
    # docroot's map - the primary's, and every single-site instance's.
    my $key;
    if ( defined $host && length $host && $host ne '(default)' ) {
        my $rows
            = _with_domains( sub { Lazysite::Manager::Domains::domains_list() } );
        for my $d ( @{ ( ref $rows eq 'HASH' ? $rows->{domains} : [] ) || [] } ) {
            next unless lc( $d->{host} // '' ) eq lc $host;
            my $cr = $d->{content_root} // '';
            $cr =~ s{^/+|/+$}{}g;
            if ( length $cr ) { ( $key = $cr ) =~ s{[^A-Za-z0-9._-]+}{_}g }
            last;
        }
    }

    # SM976: with no host, a folder inside a domain's content root is THAT
    # domain's, so its map is the one listed. The Files page sends no host, and
    # a manager standing in its own domain's folder was shown the primary's map.
    elsif ( defined $path && length $path ) {
        my ($cr) = _with_domains(
            sub { Lazysite::Manager::Domains::content_root_for_path( $path =~ s{^/+}{}r ) } );
        $cr //= '';
        $cr =~ s{^/+|/+$}{}g;
        ( $key = $cr ) =~ s{[^A-Za-z0-9._-]+}{_}g if length $cr;
    }
    my $rows = Lazysite::Aliases::list_aliases( $DOCROOT, $key );

    # SM447-adjacent (sysop): SCOPE THE LIST TO THE FOLDER BEING BROWSED.
    #
    # The Files page showed every alias on the site regardless of where the
    # sysop was standing, so a site with a hundred redirects answered
    # "which of these belong to the folder I am looking at?" by making them
    # read all hundred. The card sits under a directory listing; it should
    # describe that directory.
    #
    # Done HERE rather than in the browser because the mapping needs the
    # CONTENT ROOT. A page at sites/alpha/blog/post.md answers to /blog/post -
    # the vhost strips the root at request time - so the folder-to-URL
    # translation is exactly the thing SM440 got wrong, and there must not be
    # a second copy of it in JavaScript that can drift from this one.
    if ( defined $path && length $path ) {
        my $prefix = _url_prefix_for_folder($path);
        if ( defined $prefix ) {
            @{$rows} = grep {
                my $t = $_->{target} // '';
                $prefix eq '/' ? 1 : ( $t eq $prefix || index( $t, "$prefix/" ) == 0 );
            } @{$rows};
        }
    }

    return { ok => 1, aliases => $rows, scope => $path };
}

# The URL prefix a docroot-relative FOLDER corresponds to on its own site.
#
# Returns '/' for the site root, or '/blog' for a folder that serves /blog/*.
# The content root is stripped because a domain's pages answer relative to the
# site that serves them, not to the docroot - the SM440 lesson, applied once
# and shared rather than reimplemented per caller.
sub _url_prefix_for_folder {
    my ($folder) = @_;
    return undef unless defined $folder;
    $folder =~ s{^/+}{};
    $folder =~ s{/+$}{};
    return '/' unless length $folder;

    my ($root) = _with_domains(
        sub { Lazysite::Manager::Domains::content_root_for_path($folder) } );
    $root = '' unless defined $root;

    if ( length $root ) {
        return '/' if $folder eq $root;
        $folder =~ s{\A\Q$root\E/}{};
    }
    return length $folder ? "/$folder" : '/';
}

# --- The edit-lock store ------------------------------------------------------
# One lock file per content path under $LOCK_DIR, shared with WebDAV (a record
# carries its origin). SM527: the key is derived from validate_path's rel, so
# every spelling of a path reaches the same lock.

sub _read_lock_record {
    my ($lock_file) = @_;
    return undef unless -f $lock_file;
    open my $fh, '<', $lock_file or return undef;
    my $raw = do { local $/; <$fh> };
    close $fh;
    return undef unless defined $raw;
    $raw =~ s/^\s+//;
    if ( $raw =~ /^\{/ ) {
        my $rec = eval { decode_json($raw) };
        return undef unless ref $rec eq 'HASH';
        $rec->{origin}  ||= 'manager';
        $rec->{timeout} ||= $LOCK_TIMEOUT;
        return $rec;
    }
    my ( $user, $at ) = split /\s+/, $raw, 2;
    return undef unless defined $user;
    $at //= 0;
    $at =~ s/\D.*$//;
    return { user => $user, at => ( $at || 0 ), origin => 'manager',
        timeout => $LOCK_TIMEOUT, token => undef, owner => '' };
}

sub _write_lock_record {
    my ( $lock_file, $rec ) = @_;
    my $tmp = "$lock_file.tmp.$$";
    open my $fh, '>', $tmp or return 0;
    print $fh JSON::PP->new->canonical->encode($rec);
    close $fh;
    chmod 0640, $tmp;
    return rename $tmp, $lock_file;
}

sub _lock_fresh {
    my ($rec) = @_;
    return 0 unless $rec;
    my $age = time() - ( $rec->{at} // 0 );
    return $age < ( $rec->{timeout} // $LOCK_TIMEOUT ) ? 1 : 0;
}

# PC-2/SM516: is this lock LIVE and held by somebody else?
#
# A WebDAV lock is always foreign - its holder is opaque to the manager, so the
# manager never overrides one. A manager lock is foreign when another user took
# it; a user may always take their own lock again. The four write surfaces
# (save, save-binary, move, acquire) asked this in the same words and now ask it
# here. The expression is theirs unchanged, `$username` bare on the right, so a
# caller that passes an undefined username warns exactly where it did before.
sub _foreign_live_lock {
    my ( $rec, $username ) = @_;
    return 0 unless _lock_fresh($rec);
    return ( $rec->{origin} eq 'dav' || ( $rec->{user} // '' ) ne $username )
        ? 1
        : 0;
}

# SM527: THE LOCK IS KEYED BY THE CANONICAL PATH.
#
# The key was minted from the request spelling at seven sites, so a lock taken
# as content/p.md was invisible to a save of /content/p.md, ./content/p.md or
# content//p.md - and MCP (which passes /slug.md) and the API (the path as
# typed) differed by a leading colon by design, never seeing each other's
# locks. Every site now derives the key from validate_path's rel, the one
# spelling a file has; the three entry points that take a raw path validate
# first and return validate_path's own refusal for a spelling it rejects.
#
# validate_path canonicalises the part of a path that EXISTS and re-attaches a
# not-yet-existing tail as spelled (SM510), so a fresh content//q.md still
# arrives here with its doubled slash. The key collapses slash runs and `.`
# segments so that tail cannot mint a second lock either; `..` never reaches
# here (F1 refuses it before any filesystem call).
sub _lock_file {
    my ($rel) = @_;
    ( my $key = $rel ) =~ s{/+}{/}g;
    $key               =~ s{(?:\A|/)\.(?=/|\z)}{}g;
    $key               =~ s{\A/+|/+\z}{}g;
    $key               =~ s{/}{:}g;
    return "$LOCK_DIR/$key.lock";
}

# SM992 (ruled 2026-10-12, Finding 2, "Lock needs write access"): A LOCK IS A
# WRITER'S. lock, renew-lock and unlock asked no file rule, so any manager
# account could lock any file - blocking its writers until the lock expired -
# and release anybody's lock. The manager's lock actions ask this first: the
# caller must be able to write the path under its rule. The operator (and
# `local`, and an unsecured site) passes it as it passes every file rule, so
# its force-unlock is unchanged. A refusal is validate_path's own for a path
# it rejects, or _acl_denied's. Called by the dispatcher, not inside
# acquire_lock, which also takes the theme and layout activations' artefact
# locks on paths no file rule governs.
sub lock_refusal {
    my ( $rel_path, $username ) = @_;
    my $v = validate_path($rel_path);
    return $v unless $v->{ok};
    return _acl_denied( $v->{rel}, 'write', $username );
}

sub acquire_lock {
    my ( $rel_path, $username ) = @_;
    my $v = validate_path($rel_path);
    return $v            unless $v->{ok};
    make_path($LOCK_DIR) unless -d $LOCK_DIR;

    my $lock_file = _lock_file( $v->{rel} );

    my $rec = _read_lock_record($lock_file);
    # A fresh lock blocks if it is held via WebDAV (opaque to the
    # manager) or by a different manager user. The user may refresh
    # their own manager lock.
    if ( _foreign_live_lock( $rec, $username ) ) {
        return {
            ok        => 0,
            locked    => 1,
            locked_by => $rec->{user},
            locked_at => $rec->{at},
            origin    => $rec->{origin},
            expires   => ( $rec->{at} // 0 ) + ( $rec->{timeout} // $LOCK_TIMEOUT ),
        };
    }

    _write_lock_record( $lock_file, {
            user    => $username,     at    => time(), origin => 'manager',
            timeout => $LOCK_TIMEOUT, token => undef,  owner  => '',
    } ) or return { ok => 0, error => "Cannot write lock" };
    return { ok => 1, locked_by => $username };
}

sub release_lock {
    my ( $rel_path, $username ) = @_;
    my $v = validate_path($rel_path);
    return $v unless $v->{ok};
    my $lock_file = _lock_file( $v->{rel} );

    # Never let the manager UI release a live WebDAV lock.
    my $rec = _read_lock_record($lock_file);
    if ( _lock_fresh($rec) && $rec->{origin} eq 'dav' ) {
        return { ok => 0, error => "Locked via WebDAV" };
    }
    unlink $lock_file if -f $lock_file;
    return { ok => 1 };
}

sub renew_lock {
    my ( $rel_path, $username ) = @_;
    return acquire_lock( $rel_path, $username );
}

sub _get_lock_info {
    my ($rel_path) = @_;
    my $v = validate_path($rel_path);
    return {} unless $v->{ok};
    my $lock_file = _lock_file( $v->{rel} );
    my $rec       = _read_lock_record($lock_file);
    return {} unless $rec;
    return {
        locked_by => $rec->{user},
        locked_at => $rec->{at},
        origin    => $rec->{origin},
        active    => _lock_fresh($rec) ? 1 : 0,
    };
}

# --- Per-file ACLs ------------------------------------------------------------
# get / set / remove, the protected-sections panel, and the SM286 private-store
# mover that keeps gated content out of the document root.

# SM778: the logins in an access rule. `read` and `write` are principal lists
# that may name a GROUP (@editors) as well as an account, and a group has no
# display name to resolve - it is dropped here rather than resolved to nothing,
# so the map holds only what it can actually answer for.
sub _acl_logins {
    my ($a) = @_;
    return () unless ref $a eq 'HASH';
    my @p = ( $a->{owner} // () );
    for my $k (qw(read write)) {
        push @p, @{ $a->{$k} } if ref $a->{$k} eq 'ARRAY';
    }
    return grep { defined && length && !/\A\@/ } @p;
}

sub action_acl_get {
    my ( $rel_path, $user, $opt ) = @_;

    # SM310: read the root the same way set and remove write it.
    #
    # SM287 taught the two WRITERS that '/', '', '.' and './' all mean the whole
    # site, and taught protected-sections to list such a rule with site_wide:1.
    # It did not teach this reader, which still went through validate_path and
    # _acl_norm - and _acl_norm strips leading slashes, so the canonical key '/'
    # became the lookup key '' and missed.
    #
    # The result was that asking "what rule governs the site root?" answered
    # `acl: null` while a site-wide rule was in force and being enforced. The
    # sections panel was right and the per-path query was wrong, so the two
    # disagreed about one store - and the wrong one is the one a caller checking
    # a specific path would use.
    #
    # A hand-edited store may hold any of the four spellings, which is why this
    # looks for whichever is present rather than assuming the writer's '/', in
    # the same order and for the same reason as action_acl_remove.
    my $rootish = _acl_root_key($rel_path);
    if ( $rootish eq 'glob' ) {
        return { ok => 0,
            error => "Wildcards are not a path here. To read the rule that "
                . "governs the whole site, use \"/\" as the path." };
    }
    if ( $rootish eq 'root' ) {
        my $acls    = load_acls();
        my $present = _present_root_key($acls);
        my $a       = defined $present ? $acls->{$present} : undef;
        # SM464: reading is the audit half - manage_users (or a sysop, or a
        # token grant carrying manage_users) may read ANY rule. Modifying stays
        # owner-only; the split is the point.
        unless ( may_read_any_rule() ) {
            return { ok => 0, error => "Not the owner of this file" }
                if $a && ( $a->{owner} // '' ) ne ( $user // '' );
        }
        return { ok => 1, path => '/', acl => $a, key => ( $a ? $present : undef ),
            address_profiles => _address_profile_choices(),
            Lazysite::Auth::Settings::display_names_block( _acl_logins($a) ) };
    }

    my $r = validate_path($rel_path);
    return $r unless $r->{ok};
    if ( my $why = is_blocked_path( $r->{rel} ) ) { return _blocked( $r->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $r->{rel} ) ) { return _blocked( $r->{rel}, $why, 'blocked-config' ) }
    # SM1296 (O-3): a page's stem, or the page, answers the rule that governs the
    # page and names the key holding it (Acl::page_rule) - a draft set through
    # /about and folded into about.md by a move answered `acl: null` at /about.
    # `exact` reads the one key as stored, for a caller about to write that key
    # back (acl-set's before-image for the audit, the CLI's re-apply).
    my ( $a, $key, $keys );
    if ( ref $opt eq 'HASH' && $opt->{exact} ) {
        my $k = _acl_norm( $r->{rel} );
        $a = load_acls()->{$k};
        ( $key, $keys ) = ref $a eq 'HASH' ? ( $k, [$k] ) : ( undef, [] );
    }
    else { ( $a, $key, $keys ) = Lazysite::Auth::Acl::page_rule( $DOCROOT, $r->{rel} ) }
    unless ( may_read_any_rule() ) {    # SM464: read-any; write stays owner-only
        return { ok => 0, error => "Not the owner of this file" }
            if $a && ( $a->{owner} // '' ) ne ( $user // '' );
    }
    return { ok => 1, path => $r->{rel}, acl => $a, key => $key, ( @$keys > 1 ? ( keys => $keys ) : () ),
        address_profiles => _address_profile_choices(),
        Lazysite::Auth::Settings::display_names_block( _acl_logins($a) ) };
}

# SM1139: the address profiles a rule may name - names only, no entries. Offered by
# acl-get so the Files page's permissions editor can show a choice to whoever may
# set a rule; the entries are the site's own network and stay with Access -> Address
# profiles (manage_users), as SM1138 holds them. A profile has no kind (SM1343): the
# rule allows or denies it.
sub _address_profile_choices {
    require Lazysite::Auth::AddressProfiles;
    no warnings 'once';
    local $Lazysite::Auth::AddressProfiles::AUTH_DIR = Lazysite::Auth::Acl::settings_dir();
    my $profiles = Lazysite::Auth::AddressProfiles::profiles();
    return [ map { { name => $_ } } sort keys %$profiles ];
}

# n785 (T-113): the same choices for the Files page's pickers, which it reads with
# the principals (Manager::Users::action_principals).
sub address_profile_choices { return _address_profile_choices() }

# SM287: which spellings mean "the whole site", and which are refused.
#
# The root was the one scope that could not be expressed: a root entry was inert
# under every spelling, so a wholly-private site had to enumerate its top-level
# folders - a workaround that fails OPEN as content grows, because a file added
# at the root next month is public with nothing to say so.
#
# '/', '' and '.' all plainly mean the site, so they NORMALISE to the canonical
# '/'. Glob spellings are REFUSED with a message naming the canonical form: the
# store has no glob syntax anywhere else, so accepting '*' would imply a
# matching language that does not exist, and quietly storing it is how this
# started - the old behaviour accepted every one of these and gated nothing.
#
# SM516: the ORDER of the four root spellings is part of the answer, not just
# their membership - the two readers of the store take the FIRST spelling
# present, so '/' beats '' beats '.' beats './'. The list is stated once and the
# lookup map built from it, so the set and the order cannot drift apart.
my @ROOT_SPELLINGS = ( '/', '', '.', './' );
my %ROOT_SPELLING  = map { $_ => 1 } @ROOT_SPELLINGS;
my %ROOT_GLOB      = map { $_ => 1 } ( '*', '/*', '**', '/**', './*' );

# SM1057: the key action_acl_set would write for this path - '/' for the
# site-wide spellings, otherwise validate_path's rel, normalised - or undef when
# it would refuse the path. For the manager's first-rule gate, which must ask
# about the same key the action writes.
sub acl_set_key {
    my ($raw) = @_;
    my $rk = _acl_root_key($raw);
    return '/' if $rk eq 'root';
    return undef unless $rk eq '';
    my $v = validate_path($raw);
    return $v->{ok} ? _acl_norm( $v->{rel} ) : undef;
}

sub _acl_root_key {
    my ($raw) = @_;
    my $t = defined $raw ? $raw : '';
    $t =~ s/\A\s+|\s+\z//g;
    return 'root' if $ROOT_SPELLING{$t};
    return 'glob' if $ROOT_GLOB{$t};
    return '';
}

# PC-6/SM516: which spelling of the site-wide key this store actually holds,
# or undef if it holds none. Both root readers ask this; both took the first
# match, in the order above.
sub _present_root_key {
    my ($acls)    = @_;
    my ($present) = grep { exists $acls->{$_} } @ROOT_SPELLINGS;
    return $present;
}

# SM286: does this ACL record keep the PUBLIC out?
#
# Read semantics come straight from Acl::_acl_allows, and they are the reason the
# question is about `read` alone: an absent or EMPTY read list allows everyone
# ("return 1 unless ref $list eq 'ARRAY' && @$list"). So an entry that names only
# a write list restricts editing and publishes exactly as before - moving that
# content out of the docroot would take a public page offline to express a rule
# about who may edit it.
#
# `draft` counts. A draft section 404s to the public, which is a stronger
# statement than gating, not a weaker one.
sub _acl_gates_public {
    my ($rec) = @_;
    return 0 unless ref $rec eq 'HASH';
    return 1 if $rec->{draft};
    my $read = $rec->{read};
    return ( ref $read eq 'ARRAY' && @$read ) ? 1 : 0;
}

# SM286: put the bytes where the rule says they belong.
#
# This is the point of the whole work item. Until now a gate was a rule the
# ENGINE honoured and every front end had to be told about separately; three
# releases running, a front end was not told, or was told and answered first
# (SM248, SM268 H17, SM283). Moving the content out of the document root makes
# the rule structural: there is nothing for a front end to serve and nothing for
# it to get wrong.
#
# Returns a list of warnings. Deliberately warnings and NOT a failure:
#
#   - A gate whose move failed is still a gate. The ACL is stored, the engine
#     honours it, and the exposure is exactly what it was before this existed.
#     Refusing the ACL because the filesystem misbehaved would leave the content
#     ungoverned, which is worse than governed-but-not-moved.
#
#   - Ungating whose move-out failed leaves content in the store, where the
#     engine still resolves and serves it. Slower, but not wrong, and not a
#     disclosure in either direction.
#
# What must never happen is silence, because either state is invisible from the
# outside: the sysop sees the permission they asked for either way.
# SM313: set to 0 by _sync_private_store when the content could NOT be moved.
# Package-level rather than an extra return value because the helper's return is
# a LIST of warnings that three call sites splice into their own - threading a
# second value through all three would be the kind of change that gets one of
# them wrong.
our $CONTENT_MOVED;

# SM529: which way the content went, 'out' (of the document root, into the
# store) or 'in' (back), set beside the flag so the caller's note can say the
# right thing. undef when the helper had nothing to move.
our $CONTENT_MOVED_DIRECTION;

# SM529 follow-through: content_moved => 0 carries TWO meanings - "nothing
# needed moving" (SM529: a site-wide rule, a write-only rule, content already
# where the rule puts it) and "the move FAILED" (SM313). The sweep must act on
# the second and not the first, so the failure carries its own flag.
our $CONTENT_MOVE_FAILED;

# SM1049: does the private twin of the folder whose rule is $rel hold a file that
# no OTHER rule keeps from the public? A file is kept by a rule other than $rel
# that names it, or names a folder it is in (a key is stored without its
# trailing slash, so a folder's covers what starts with it and '/'), and gates
# (_acl_gates_public). One
# such file makes the move back due; none means the twin is there for other
# rules and nothing is due. The store is read once, after $rel's rule is saved.
sub _private_twin_holds_ungoverned {
    my ( $rel, $priv_src ) = @_;
    my $acls  = load_acls();
    my @gated = grep { $_ ne $rel && _acl_gates_public( $acls->{$_} ) } keys %$acls;
    return 0 if grep { _acl_root_key($_) eq 'root' } @gated;    # the whole site is held
    my $proot = Lazysite::Private::private_root($DOCROOT);
    my $found = 0;
    find(
        { no_chdir => 1,
            wanted => sub {
                return if $found || !-f $File::Find::name;
                ( my $f = $File::Find::name ) =~ s{\A\Q$proot\E/}{};
                $found = 1
                    unless grep { $_ eq $f || index( $f, s{/*\z}{/}r ) == 0 } @gated;
            },
        },
        $priv_src
    );
    return $found;
}

sub _sync_private_store {
    my ( $rel, $rec ) = @_;
    my @warnings;

    # The site-wide rule cannot be expressed as a move. The docroot cannot be
    # moved into its own sibling - it would have to BECOME the store - so a '/'
    # entry stays enforced by the engine alone, exactly as SM287 built it.
    #
    # Said out loud rather than skipped quietly: this is the one scope where the
    # SM283 class of exposure is still reachable if a front end serves files
    # from the docroot without asking the engine, and a sysop choosing to
    # make a whole site private deserves to know that.
    if ( $rel eq '/' ) {
        push @warnings,
            'a site-wide rule is enforced by the engine and does not move any '
            . 'files. Every other path moves out of the document root when it '
            . 'is protected; the site root cannot, because it IS the document '
            . 'root. If a front end serves this site directly, protect '
            . 'individual folders as well.';

        # SM529: and the flag agrees with the warning. It arrives set to 1 for
        # the mover to clear on failure (SM313); returning before the mover
        # ran left it at 1, so the site-wide reply carried content_moved:1
        # and the moved note beside the sentence saying nothing moves.
        $CONTENT_MOVED           = 0;
        $CONTENT_MOVED_DIRECTION = undef;
        return @warnings;
    }

    # Sections are stored with a trailing slash; the mover takes a path.
    ( my $path = $rel ) =~ s{/+\z}{};
    if ( !length $path ) {
        $CONTENT_MOVED           = 0;
        $CONTENT_MOVED_DIRECTION = undef;
        return @warnings;
    }

    # SM981 (ruled 2026-10-11, "Land where save would"): the path's OWN rule, OR
    # any rule that governs it and relocates content - an ancestor folder's read
    # list or draft. Judged by its own record alone, a file carrying an
    # owner-only rule moved INTO a held-back folder was moved straight back OUT
    # of the store into the document root; removing a file's own rule inside a
    # held-back folder did the same. An unreadable store moves nothing out.
    my $placed = eval { Lazysite::Auth::Acl::placement_for( $DOCROOT, $path ) } // 'unknown';
    my $gates = ( _acl_gates_public($rec) || $placed ne 'public' ) ? 1 : 0;

    # SM529: content_moved MEANS the bytes changed tree. The movers treat
    # "nothing on the source side" as success - a write-only rule on a public
    # page asks for a move-out of a store that holds nothing, and a rule
    # re-applied to content already in the store asks for a move-in of a
    # docroot path that is empty - so the reply said content_moved:1 with
    # the "moved out of the document root" note beside reads_unrestricted:1
    # (SM479), the field contradicted by the sentence next to it. Look at the
    # source side BEFORE the move; only a present source can have moved.
    $CONTENT_MOVED_DIRECTION = $gates ? 'out' : 'in';
    my $priv_src = Lazysite::Private::private_path( $DOCROOT, $path );
    my $source_present =
        $gates ? ( -e "$DOCROOT/$path" ) : ( defined $priv_src && -e $priv_src );

    # SM1049 (P-10): A FOLDER WHOSE PRIVATE TWIN HOLDS ONLY OTHER RULES' CONTENT
    # HAS NOTHING TO MOVE BACK. A rule that does not gate a folder brings its
    # content into the document root - but a gated subfolder (or file) beneath
    # it keeps a twin of the folder in the store, and the mover was asked to
    # move that whole twin into a document root that already holds the folder.
    # It refused, rightly, since doing it would publish the gated content; but
    # no move was due, and the reply said `partial`. Due means: something in the
    # twin that no other rule keeps out of the public's reach.
    my $nothing_due = 0;
    if ( !$gates && $source_present && -d $priv_src && -d "$DOCROOT/$path" ) {
        $nothing_due    = !_private_twin_holds_ungoverned( $rel, $priv_src );
        $source_present = 0 if $nothing_due;
    }
    $CONTENT_MOVED = 0 unless $source_present;

    my ( $ok, $err, $notes ) =
        $nothing_due ? ( 1, undef, undef )
        : $gates     ? Lazysite::Private::move_in( $DOCROOT, $path )
        :              Lazysite::Private::move_out( $DOCROOT, $path );

    # SM981: a path held in BOTH trees is merged, and what that did - which copy
    # was kept, where the other went - is said, never silent.
    push @warnings, @$notes if ref $notes eq 'ARRAY';

    # SM286: the companion a page drags along. (The .brief sidecar used to be
    # carried here too; SM245 moved briefs out of band, so the engine no
    # longer knows they exist.)
    #
    #   .html   - the render cache from BEFORE the gate existed. It is a
    #             complete public copy of the page, sitting in the docroot,
    #             which is precisely what SM283 was: a front end serving a file
    #             beside a gated page without asking the engine. Deleted rather
    #             than moved, because it is derived - the next render writes it
    #             into the store (the processor's _private_twin) - and deleting a
    #             regenerable file cannot lose anything.
    if ($ok) {
        if ( $gates && $path =~ /\.md\z/ ) {
            ( my $cache = $path ) =~ s/\.md\z/.html/;
            if ( -f "$DOCROOT/$cache" ) {
                unlink "$DOCROOT/$cache"
                    or push @warnings,
                    'a previously rendered copy of this page is still in the '
                    . 'document root and could not be removed - it is a public '
                    . 'copy of the content just protected.';
            }
        }
    }

    if ( !$ok ) {
        # SM313: a STRUCTURAL signal, not just prose. A caller that has to
        # string-match a warning to learn whether the content moved is a caller
        # that will silently stop matching when the wording improves - and the
        # `lazysite acl reapply` sweep is exactly such a caller, running
        # unattended across a fleet. It counted every ok:1 as a success, so a
        # sweep that moved nothing reported "N re-applied, 0 failed" and exited
        # 0, which is this project's recurring defect wearing the uniform of the
        # tool built to repair it.
        $CONTENT_MOVED       = 0;
        $CONTENT_MOVE_FAILED = 1;    # SM529 follow-through: this 0 is a failure
        my $what = $gates ? 'out of' : 'back into';
        push @warnings,
            "the permission was saved, but the content could not be moved "
            . "$what the document root"
            . ( defined $err && length $err ? ": $err" : '' )
            . '. The rule is in force - the engine honours it - but the files '
            . 'are still where they were, so a front end that serves them '
            . 'without asking the engine would not be covered.';
        log_event( 'ERROR', 'acl-set', 'private store move failed',
            path  => $rel, direction => ( $gates ? 'in' : 'out' ),
            error => ( $err // '' ) );
    }
    return @warnings;
}

# SM944 S33, held branch (1) (approved 2026-10-11, "Approve all three"):
# acl-set's dispatch branch, moved here from lazysite-manager-api.pl. It hands
# back the rule before and after the change with the result, for the audit
# entry the script writes once the chain has finished (SM465): the dispatcher's
# one line is ( $result, $ACL_AUDIT_BEFORE, $ACL_AUDIT_AFTER ) = dispatch_acl_set().
# Its statements are the branch's, with one difference: this module keeps its
# own $auth_user (a log copy, which MCP sets to its own user) and no $path, so
# the two calls that pass the request's path and account read Manager::Common's
# by full name (the S27 ruling, "Read Common's value"). Outside a request the
# path is absent (%params is empty) and the first refusal answers.
sub dispatch_acl_set {
    my ( $result, $ACL_AUDIT_BEFORE, $ACL_AUDIT_AFTER );
    # SM944 S33, the established fail-closed pattern: AN ACCESS RULE IS SET FOR
    # AN ACCOUNT. Inside a request the dispatcher has refused an empty
    # $auth_user before this runs, so it is never empty here. Handed a path and
    # lists with nobody asking, action_acl_set wrote a rule owned by account ''
    # (tmp/sm944-n346-probe.out). Common's, by full name: this module's own
    # $auth_user is a log copy MCP sets to its own user.
    return ( { ok => 0, kind => 'forbidden',
            error => 'An access rule is set by a signed-in account, and no account is asking.' }, undef, undef )
        unless length $Lazysite::Manager::Common::auth_user;
    my $req = _json_body();

    # SM1052 (P-7): one rule for a LIST of paths.
    return _acl_set_many($req) if ref $req eq 'HASH' && exists $req->{paths};

    # SM306: acl-set will not take the whole site private because an argument
    # was left out.
    #
    # $path above defaults to '/' for EVERY action. That is right for `list`,
    # which should list the site root when asked for nothing in particular, and
    # harmless for acl-get and acl-remove. acl-set inherited it, where the same
    # omission applies a site-wide read restriction and returns ok:1. Before
    # SM287 a root entry sat inert, so this was a no-op; SM287 made a root rule
    # take effect, and the default has been hazardous since.
    #
    # SM287 was careful about every OTHER spelling of the root - '/' canonical,
    # '', '.' and './' normalised to it, glob spellings refused with a message
    # naming '/'. That care covered every way of saying "the whole site" except
    # saying nothing at all, so the most destructive available target was the one
    # you got by omitting an argument.
    #
    # An empty path= counts as absent. It is a spelling SM287 accepts elsewhere
    # and still holds there; here it is overwhelmingly a form or client sending
    # a blank field rather than a sysop asking for the site.
    unless ( defined $params{path} && length $params{path} ) {
        $result = { ok => 0,
            error => 'acl-set needs an explicit path. To govern the whole '
                . 'site, including every folder beneath it, pass path=/ - it '
                . 'is deliberately spelled out, because a rule that broad '
                . 'should not be what you get by leaving the argument out.' };
    }
    # The body/query split is what invited the original mistake. `save` takes
    # its content from the body, `domain-add` takes host, content_root and the
    # rest from the body, and acl-set takes its lists from the body and its path
    # from the query string - so a caller who has just used the first two has
    # been taught where arguments go. It was discarded in silence, which cost a
    # live site a minute of 302s. Refusing an argument the action does not read
    # is what SM278 already does on all 51 MCP tools. (That refusal was the
    # branch below until SM1047; it answered after the scope check, which had
    # already refused the '/' the query defaulted to.)
    #
    # SM1047 (P-9): the path may now arrive in either place - the reference
    # published `query_or_body` all along - and the dispatcher resolves it ONCE,
    # into %params, before the scope check reads it, refusing a request whose
    # two paths differ. What reaches here agrees with what was checked; this
    # refuses anything that does not, so a caller that skipped the dispatcher
    # cannot write one path having been checked against another.
    elsif ( exists $req->{path}
        && ( ref $req->{path} || ( $req->{path} // '' ) ne $params{path} ) )
    {
        $result = { ok => 0, kind => 'conflict',
            error => 'acl-set was given a path in the body that is not the path '
                . 'it was checked against. Send the path once. Nothing was changed.' };
    }

    # SM479: AND THE SAME MISTAKE IN THE OTHER DIRECTION, which was not
    # refused and cost far more.
    #
    # The branch above catches a path sent in the body. A LIST sent in the
    # QUERY was silently discarded, and the call still returned ok:1 with
    # `content_moved` - so a caller who asked for a folder to be restricted was
    # told it had succeeded, watched the content move out of the document root,
    # and served the page to the public. The field agent tried seven spellings
    # and every one reported success; the rule stayed owner-only, which
    # restricts no reads at all.
    #
    # Every signal available to them said protected. That is worse than an
    # unimplemented parameter, and it is why this refuses rather than warns.
    elsif ( my @misrouted = grep { exists $params{$_} }
        qw(read write owner draft addresses addresses_deny history) )
    {
        $result = { ok => 0,
            kind  => 'misrouted-argument',
            error => 'acl-set reads its lists from the JSON request body, not '
                . 'the query string, so '
                . join( ' and ', map { "\"$_\"" } @misrouted )
                . ' would have been ignored and the rule written without it. Send the path in the '
                . 'query and the lists in the body: '
                . 'action=acl-set&path=/section with '
                . '{"read":["' . '@' . 'team"]}.' };
    }
    else {
        # SM465: capture the rule BEFORE the change, so the audit entry can say
        # what it became AND what it stopped being. The interval between two
        # changes is the thing an audit of a permission is usually asked about,
        # and once the second write lands the first value exists nowhere: a
        # rule is not versioned the way content is.
        my $before = action_acl_get( $Lazysite::Manager::Common::path, $Lazysite::Manager::Common::auth_user,
            { exact => 1 } );
        $ACL_AUDIT_BEFORE
            = ( ref $before eq 'HASH' && $before->{ok} ) ? $before->{acl} : undef;

        # Each field read ONCE, and individually rather than as a hash slice.
        #
        # t/lint/58 extracts this table from the chain by GREPPING the branch
        # text, so three things matter and each cost a round: reading a field
        # twice makes it look like it arrives from both the query and the body;
        # a hash slice is not a form the grep recognises, so the fields vanish
        # entirely; and the grep does not skip COMMENTS, so an explanatory
        # comment naming a field in the recognised spelling counts as a read.
        # This comment is therefore written without any.
        my $r_read  = $req->{read};
        my $r_write = $req->{write};
        my $r_owner = $req->{owner};
        my $r_draft = $req->{draft};
        my $r_addr  = $req->{addresses};
        my $r_deny  = $req->{addresses_deny};
        my $r_hist  = $req->{history};

        $result = action_acl_set( $Lazysite::Manager::Common::path, $Lazysite::Manager::Common::auth_user,
            $r_read,  $r_write,
            $r_owner, $r_draft, { addresses => $r_addr, addresses_deny => $r_deny, history => $r_hist } );
        # SM1091: the audit's after-state is the rule action_acl_set STORED, not
        # the request that asked for it. The request's lists arrive as an array
        # or as a string ("@g" / "a, b"), and the formatter reads arrays only, so
        # a string-sent list recorded as "no restriction" - and an owner kept
        # from the old rule was missing from it as well. The edge test plan
        # (F7) read the row "read: @g; owner: x -> no restriction" for a rule
        # that restricts read. The request is the fallback for a refusal, which
        # carries no rule and whose row does not print the after-state.
        $ACL_AUDIT_AFTER
            = ( ref $result eq 'HASH' && ref $result->{acl} eq 'HASH' ) ? $result->{acl}
            : {
            read           => $r_read,
            write          => $r_write,
            owner          => $r_owner,
            draft          => $r_draft,
            addresses      => $r_addr,
            addresses_deny => $r_deny,
            };
    }
    return ( $result, $ACL_AUDIT_BEFORE, $ACL_AUDIT_AFTER );
}

# SM1052 (inbox 2026-10-12, P-7), ruled 2026-10-12, "acl-set with a path list":
# ONE RULE FOR A LIST OF PATHS. A partner giving 1,745 posts the same owner rule
# made 1,745 calls. `paths` in the body carries the list and the lists and draft
# carry the rule, as for one path. Each path is checked as one path is - the
# dispatcher scope- and carve-out-checks every element before this runs - and
# then ALL OR NOTHING: every path is validated by action_acl_set itself with
# nothing written (dry_run), and a single refusal refuses the request, naming
# each refused path, with nothing changed. Only then is each rule written, and
# the dispatcher writes one audit row per path (`_acl_audit` below; SM465's
# before and after). A write that fails after validation (the store, or a move -
# SM650's partial) is reported per path; the ones before it stand.
our $ACL_PATHS_MAX = 2000;

sub _acl_set_many {
    my ($req) = @_;
    my $user  = $Lazysite::Manager::Common::auth_user;
    my $ps    = $req->{paths};
    return ( { ok => 0, kind => 'invalid', field => 'paths',
            error => "paths is a list of 1 to $ACL_PATHS_MAX paths, each a non-empty string. "
                . 'Nothing was changed.' }, undef, undef )
        unless ref $ps eq 'ARRAY' && @$ps && @$ps <= $ACL_PATHS_MAX
        && !grep { ref $_ || !defined $_ || !length $_ } @$ps;
    return ( { ok => 0, kind => 'conflict', field => 'paths',
            error => 'acl-set was given a path and a list of paths. Send one of them. '
                . 'Nothing was changed.' }, undef, undef )
        if exists $params{path} || exists $req->{path};
    if ( my @misrouted = grep { exists $params{$_} } qw(read write owner draft addresses addresses_deny history) ) {
        return ( { ok => 0, kind => 'misrouted-argument',
                error => 'acl-set reads its lists from the JSON request body, not the query '
                    . 'string, so ' . join( ' and ', map { "\"$_\"" } @misrouted )
                    . ' would have been ignored. Nothing was changed.' }, undef, undef );
    }
    my %seen;
    my @paths   = grep { !$seen{$_}++ } @$ps;
    my $m_read  = $req->{read};
    my $m_write = $req->{write};
    my $m_owner = $req->{owner};
    my $m_draft = $req->{draft};
    my $m_addr  = $req->{addresses};
    my $m_deny  = $req->{addresses_deny};
    my $m_hist  = $req->{history};

    my @refused;
    for my $p (@paths) {
        my $v = action_acl_set( $p, $user, $m_read, $m_write, $m_owner, $m_draft,
            { dry_run => 1, addresses => $m_addr, addresses_deny => $m_deny, history => $m_hist } );
        push @refused, { path => $p, error => $v->{error} // 'refused',
            ( $v->{kind} ? ( kind => $v->{kind} ) : () ) }
            unless ref $v eq 'HASH' && $v->{ok};
    }
    if (@refused) {
        return ( { ok => 0, kind => 'refused', refused => \@refused,
                error => scalar(@refused) . ' of ' . scalar(@paths) . ' paths would be refused, so '
                    . "nothing was changed. The first: '$refused[0]{path}': $refused[0]{error}" },
            undef, undef );
    }

    my ( @results, @audit, @warnings, %warned );
    my $all_ok = 1;
    for my $p (@paths) {
        my $before = action_acl_get( $p, $user, { exact => 1 } );
        my $r      = action_acl_set( $p, $user, $m_read, $m_write, $m_owner, $m_draft,
            { addresses => $m_addr, addresses_deny => $m_deny, history => $m_hist } );
        my $ok = ref $r eq 'HASH' && $r->{ok} ? 1 : 0;
        $all_ok &&= $ok;
        push @results, { path => ( ref $r eq 'HASH' && $r->{path} ) // $p, ok => $ok,
            ( $ok ? () : ( kind => $r->{kind}, error => $r->{error} ) ),
            ( ref $r eq 'HASH' && $r->{content_moved} ? ( content_moved => 1 ) : () ) };
        # SM1091: the warnings one path's write earned, said once for the request
        # - the same rule is written to every path, so they are the same words,
        # and the single form carries them (the read-without-write one among them).
        if ( ref $r eq 'HASH' && ref $r->{warnings} eq 'ARRAY' ) {
            push @warnings, grep { !$warned{$_}++ } @{ $r->{warnings} };
        }
        # SM1091: the path as the single form audits it ("/two.md", never
        # "two.md"), and the rule as it was stored, not as it was asked for.
        my $apath = ( ref $r eq 'HASH' && $r->{path} ) // $p;
        $apath = "/$apath" unless $apath =~ m{\A/};
        my $was = ( ref $before eq 'HASH' && $before->{ok} ) ? $before->{acl} : undef;
        my $now = { read => $m_read, write => $m_write, owner => $m_owner, draft => $m_draft,
            addresses => $m_addr, addresses_deny => $m_deny };
        $now = $r->{acl} if ref $r eq 'HASH' && ref $r->{acl} eq 'HASH';
        push @audit, [ $apath, $was, $now, $ok,
            ( $ok ? '' : ( $r->{kind} // $r->{error} // '' ) ) ];
    }
    return ( { ok => ( $all_ok ? 1 : 0 ), ( $all_ok ? () : ( kind => 'partial',
                    error => 'some rules could not be written in full; see results' ) ),
            paths => scalar(@paths), results => \@results, _acl_audit => \@audit,
            ( @warnings ? ( warnings => \@warnings ) : () ) },
        undef, undef );
}

# SM1139: the names in an `addresses` / `addresses_deny` value - an array, or a
# comma-separated string as the other lists arrive from a form or the MCP schema.
# ( \@names, undef ) or ( undef, why ). Only the SHAPE is checked here (the
# store's own name rule); whether the profile exists is _address_profile_refusal's.
sub _address_profile_names {
    my ( $v, $field ) = @_;
    my @in = ref $v eq 'ARRAY' ? @$v : ref $v ? () : split( /\s*,\s*/, $v );
    return ( undef, "$field is a list of address profile names - an array, or names separated by commas" )
        if ref $v && ref $v ne 'ARRAY';
    require Lazysite::Auth::AddressProfiles;
    my ( @names, %seen );
    for my $n (@in) {
        next unless defined $n;
        $n =~ s/\A\s+|\s+\z//g if !ref $n;
        next                   if !ref $n && !length $n;
        return ( undef, "'" . ( ref $n ? 'a nested value' : $n ) . "' is not an address profile name in $field "
                . "(lowercase letters, digits, '_' or '-', up to 64). Nothing was changed." )
            unless Lazysite::Auth::AddressProfiles::valid_name($n);
        push @names, $n unless $seen{$n}++;
    }
    return ( \@names, undef );
}

# n812 (O-2): A RULE THAT NAMES AN ADDRESS PROFILE THE STORE DOES NOT HOLD IS
# REFUSED, naming the missing profiles, and nothing is written. [ field, name ]
# pairs in; a refusal or undef out. It was accepted with a warning, and the rule
# then refused every write to the path (a missing profile allowed admits nobody)
# while the call answered ok. A store that cannot be read is a fault, named:
# whether the profile exists is not known, so the rule is not written.
sub _address_profile_refusal {
    my ($pairs) = @_;
    return undef unless @$pairs;
    my ( $names, $fault, $note ) = address_profiles_missing( names => [ map { $_->[1] } @$pairs ] );
    if ( defined $fault ) {
        return { ok => 0, kind => 'invalid', field => $pairs->[0][0],
            error => "Whether the address profiles this rule names exist cannot be told: $fault.$note Nothing was changed." };
    }
    return undef unless @$names;
    my %gone    = map { $_ => 1 } @$names;
    my ($first) = grep { $gone{ $_->[1] } } @$pairs;
    my @n       = @$names;
    return { ok => 0, kind => 'invalid', field => $first->[0], missing => \@n,
        error => ( @n == 1 ? 'This rule names an address profile' : 'This rule names address profiles' )
            . ' the store does not hold: ' . join( ', ', @n )
            . '. Create ' . ( @n == 1 ? 'it' : 'them' )
            . ' first (Access, Address profiles), or correct the name. Nothing was changed.' };
}

sub action_acl_set {
    # SM1052: $opts->{dry_run} validates everything a write would and writes
    # nothing - the list form checks every path before it writes any.
    my ( $rel_path, $user, $read, $write, $owner_req, $draft, $opts ) = @_;

    my $rootish = _acl_root_key($rel_path);
    if ( $rootish eq 'glob' ) {
        return { ok => 0,
            error => "Wildcards are not a path here. To govern the whole site, "
                . "including every folder beneath it, use \"/\" as the path." };
    }

    my ( $r, $rel );
    if ( $rootish eq 'root' ) {
        $rel = '/';    # canonical, and the only key the writer ever produces
    }
    else {
        $r = validate_path($rel_path);
        return $r unless $r->{ok};
        $rel = _acl_norm( $r->{rel} );
        if ( my $why = is_blocked_path($rel) ) { return _blocked( $rel, $why, 'blocked' ) }
        if ( my $why = is_blocked_config($rel) ) { return _blocked( $rel, $why, 'blocked-config' ) }
    }

    # Ruling 206: never a rule written over a broken store (acls_write_refusal).
    if ( my $no = acls_write_refusal() ) { return $no }
    my $acls     = load_acls();
    my $existing = $acls->{$rel};

    # SM979: the bypass is file_rule_bypass ('local', or an unsecured site), not
    # _is_operator. A manage_users holder changing somebody else's rule was the
    # second route to writing their file - rewrite the rule, then save - so the
    # rule's owner decides here as the file's rule decides a write.
    unless ( file_rule_bypass() ) {
        if ($existing) {
            return { ok => 0, error => "Only the owner may change permissions" }
                unless ( $existing->{owner} // '' ) eq ( $user // '' );
        }
        else {
            # Creating the first ACL needs write access to the file.
            return { ok => 0, error => "You cannot set permissions on this file" }
                unless _acl_allows( $rel, 'write', $user );
        }
    }

    # Keep an existing owner; otherwise a sysop may name one, and a
    # normal user always becomes the owner of what they claim.
    my $owner =
        $existing ? $existing->{owner}
        : ( file_rule_bypass() && defined $owner_req && length $owner_req ) ? $owner_req
        :                                                                     $user;
    my %rec = ( owner => $owner );
    my $rl  = _to_list($read);  $rec{read}  = $rl if defined $rl;
    my $wl  = _to_list($write); $rec{write} = $wl if defined $wl;

    # SM1309 (ruling 46): and a rule under an enclosing rule admits nobody that
    # rule does not, unless the operator or its owner writes it. Every surface
    # that writes a rule funnels through here (SM267), so one check covers the
    # manager, the control API, MCP set_permissions and `lazysite acl set`. The
    # record is rebuilt from the request, so a list it leaves out is no list and
    # the enclosing rule governs that mode: only a list given can widen.
    if ( my $no = Lazysite::Auth::Acl::widening_refusal( $acls, $rel, \%rec, $existing, $user,
            bypass => file_rule_bypass() ) )
    {
        return $no;
    }

    # SM1139 (slice B of SM1134): THE RULE MAY NAME ADDRESS PROFILES. `addresses`
    # (allowed) and `addresses_deny` (denied) are lists of profile NAMES from the
    # store SM1138 keeps; which of the two names a profile is the rule's choice
    # (SM1343). Like `draft`, absent means "leave as it is" - this record is rebuilt
    # from scratch, so an existing rule's profiles would otherwise be erased by an
    # unrelated change - and an empty list clears. A name must be a valid profile
    # name (the store's own rule), and a profile the store does not hold is refused
    # (n812), as `lazysite check` reports one a rule names.
    my @addr_names;
    for my $f (qw(addresses addresses_deny)) {
        my $given = ref $opts eq 'HASH' ? $opts->{$f} : undef;
        if ( defined $given ) {
            my ( $names, $why ) = _address_profile_names( $given, $f );
            return { ok => 0, kind => 'invalid', field => $f, error => $why } if defined $why;
            $rec{$f} = $names                                                 if @$names;
            push @addr_names, map { [ $f, $_ ] } @$names;
        }
        elsif ( $existing && ref $existing->{$f} eq 'ARRAY' && @{ $existing->{$f} } ) {
            $rec{$f} = [ @{ $existing->{$f} } ];
            # ruling 234: the names the rule already carries are checked too.
            push @addr_names, map { [ $f, $_ ] } grep { defined && !ref } @{ $existing->{$f} };
        }
    }
    if ( my $no = _address_profile_refusal( \@addr_names ) ) { return $no }

    # SM901: EVERY NAME IN A LIST IS CHECKED AGAINST THE STORE.
    #
    # Measured on edge, 0.14.4: {"read":["agent-ai","edge-testing"]} - two
    # GROUP names written without the @ - was accepted with ok:true and no
    # remark, and a signed-in member of edge-testing got Forbidden. _to_list
    # drops only empty strings; _acl_allows reads a bare name as a LOGIN and
    # @name as a group; nothing here had ever asked whether either existed.
    # The rule stored was "owner, and nobody", and every signal said success.
    #
    # THE RULING (2026-09-23): a login that will exist tomorrow is a legitimate
    # thing to write today - provisioning sets rules before it creates
    # accounts - so an unknown name is REPORTED (`unknown`, and a warning the
    # CLI prints), not refused. A list that resolves to NO known principal at
    # all reads to nobody and can only be a mistake, so that is refused,
    # naming the names. An EMPTY list is not "nobody": it is no restriction
    # (_acl_allows), and clearing a list must stay an ordinary write.
    #
    # The manager UI cannot reach this - SM305 gave it a picker that emits the
    # right spelling. The typed surfaces (control API, MCP set_permissions,
    # `lazysite acl set`) all funnel through here.
    my @unknown;
    # SM912 P4: AND WHETHER THE CHECK RAN AT ALL.
    #
    # `@unknown` empty meant two different things - every name was checked and
    # every name is known, or nothing was checked because the store knows nobody -
    # and the result said the same thing in both cases. That is the four-state
    # boolean on an access control: "accepted" was carrying "accepted, verified"
    # and "accepted, unverified" under one word.
    #
    # It is not hypothetical. SM912 P1 found that EVERY probe fixture in t/ is in
    # the second state, so the suite drove the ACL write only under the condition
    # that exempts it from SM901's check - a vacuous pass nothing could see,
    # because the engine had no way to say which of the two it had done.
    my $unchecked = 0;
    {
        local $Lazysite::Auth::Settings::AUTH_DIR = Lazysite::Auth::Acl::settings_dir();
        my $accounts = Lazysite::Auth::Settings::account_names();
        my $groups   = Lazysite::Auth::Settings::group_names();     # SM1045: either store
        my $peopled  = Lazysite::Auth::Settings::groups_with_members();

        # A site with NO accounts and NO groups - an unsecured dev site, a
        # site being provisioned before its first account - has nothing to
        # check a name against, and refusing every rule there would make a
        # rule impossible to write before an account exists. Nothing known
        # means nothing checked, and nothing reported: "unknown" is a
        # statement about a store, and there is no store to make it about.
        #
        # SM912 P4: nothing REPORTED AS UNKNOWN, but the fact that nothing was
        # checked is itself worth saying - see $unchecked above.
        #
        # SM1045: "no groups" here is no group WITH MEMBERS, as it always was.
        # A group record in groups-settings.json makes that name known below,
        # but the store is seeded on every site, so it does not make a site
        # that keeps no principals of its own into one whose names are checked.
        if ( !( %$accounts || %$peopled ) ) {
            $unchecked = 1;
            last;
        }

        my $known = sub {
            my ($p) = @_;
            return $p =~ /\A\@(.+)\z/ ? $groups->{$1} : $accounts->{$p};
        };
        # SM912 P3: A RE-APPLY OF WHAT IS ALREADY STORED IS NOT AN AUTHORSHIP.
        #
        # SM901's ruling was about writing a rule: "a login that will exist
        # tomorrow is a legitimate thing to write today; a list that reads to
        # nobody can only be a mistake". Re-sending the list that is already on
        # disk is neither - the mistake, if it was one, was made and stored
        # already, and refusing it cannot prevent anything.
        #
        # What refusing DID cost was measured on the 2026-09-28 fleet run:
        # `--reapply-acls`, the command that re-establishes protection when
        # content has drifted back into the document root, stopped at the first
        # rule naming an account that had since been removed - and that command
        # is the repair for exactly the state where content is sitting unprotected.
        # The names are still REPORTED as unknown; they just no longer refuse.
        my $same = sub {
            my ( $field, $list ) = @_;
            return 0 unless $existing && ref $existing->{$field} eq 'ARRAY';
            my @was = @{ $existing->{$field} };
            return 0 unless @was == @{$list};
            my @a = sort @was;
            my @b = sort @{$list};
            return 0 if grep { $a[$_] ne $b[$_] } 0 .. $#a;
            return 1;
        };

        for my $pair ( [ read => $rl ], [ write => $wl ] ) {
            my ( $which, $list ) = @$pair;
            next unless ref $list eq 'ARRAY' && @$list;
            my @miss = grep { !$known->($_) } @$list;
            if ( @miss == @$list && $same->( $which, $list ) ) {
                push @unknown, @miss;
                next;
            }
            if ( @miss == @$list ) {
                return { ok => 0,
                    kind    => 'unknown-principals',
                    unknown => \@miss,
                    error   => "The $which list names nobody who exists: "
                        . join( ', ', @miss )
                        . '. A bare name is an account login and @name is a group '
                        . '(the store knows neither of these), so this rule would be '
                        . "readable by nobody but the owner. Nothing was changed." };
            }
            push @unknown, @miss;
        }
    }
    my %seen_unknown;
    @unknown = grep { !$seen_unknown{$_}++ } @unknown;

    # SM278: `draft` is a FIRST-CLASS field here, not a passenger. SM181 shipped
    # the engine half (a draft prefix 404s to the public and is absent from
    # every listing) but this writer built its record from owner/read/write
    # alone, so a caller setting draft got ok:1 and a stored ACL without it -
    # a security setting that reported success and did nothing. Absent means
    # "leave as it is" on an existing entry, so a caller updating only the read
    # list does not silently publish a draft section; a false value clears it.
    if ( defined $draft ) {
        # SM291: an unrecognised value is REFUSED, not read as false.
        #
        # This coercion used to end in `: 0` - anything it did not recognise
        # cleared the flag and published the section, while reporting ok:1. A
        # site agent measured it: draft => "yes-please" turned a folder that was
        # 404ing to the public into one that bounces to login. Omitting draft is
        # safe and documented as safe, so the malformed spelling was the
        # destructive one, which is the wrong way round for a typo.
        #
        # Refused HERE rather than only in the MCP validator because every
        # surface funnels through this one writer (SM267), and the control API
        # hands it form-encoded strings that no JSON schema ever sees.
        my $on;
        if    ( ref $draft eq 'JSON::PP::Boolean' ) { $on = $draft ? 1 : 0 }
        elsif ( !ref $draft && $draft =~ /\A(?:1|true|yes|on)\z/i )   { $on = 1 }
        elsif ( !ref $draft && $draft =~ /\A(?:0|false|no|off|)\z/i ) { $on = 0 }
        else {
            return { ok => 0,
                error => "The 'draft' setting must be true or false. It was "
                    . "neither, so nothing was changed - an unrecognised value "
                    . "used to clear the flag and publish the section." };
        }
        $rec{draft} = JSON::PP::true() if $on;
    }
    elsif ( $existing && $existing->{draft} ) {
        $rec{draft} = JSON::PP::true();
    }

    # SM1324 (ruling 50): `history` keeps a history of a protected FOLDER, in the
    # private store's own repository (Lazysite::ProtectedHistory). Read as `draft`
    # is: absent leaves it as it is (and inherits, ruling 100), an unrecognised
    # value is refused. Set by whoever may set the rule - the operator or the
    # rule's owner, the check above - on every surface, since they all funnel
    # through here. True on a folder only: the site-wide rule moves nothing into
    # the store, and a single file is not a folder. False may be said anywhere
    # inside one.
    if ( defined( my $hist = ref $opts eq 'HASH' ? $opts->{history} : undef ) ) {
        my $on;
        if    ( ref $hist eq 'JSON::PP::Boolean' )                { $on = $hist ? 1 : 0 }
        elsif ( !ref $hist && $hist =~ /\A(?:1|true|yes|on)\z/i ) { $on = 1 }
        elsif ( !ref $hist && $hist =~ /\A(?:0|false|no|off|)\z/i ) { $on = 0 }
        else {
            return { ok => 0, kind => 'invalid', field => 'history',
                error => "The 'history' setting must be true or false. Nothing was changed." };
        }
        if ( $on && $rel eq '/' ) {
            return { ok => 0, kind => 'invalid', field => 'history',
                error => 'History is kept for a protected folder, and the site-wide rule '
                    . 'is not one: it moves nothing into the private store, so its content '
                    . "is in the site's history already. Set history on the folder's own "
                    . 'rule. Nothing was changed.' };
        }
        my $priv = Lazysite::Private::private_path( $DOCROOT, $rel ) // '';
        if ( $on && !( -d "$DOCROOT/$rel" || ( length $priv && -d $priv ) ) ) {
            # SM1388: a folder that does not exist yet is refused too, and says
            # so: the refusal named only "not a folder", which read as a file.
            return { ok => 0, kind => 'invalid', field => 'history',
                error => ( -e "$DOCROOT/$rel" || ( length $priv && -e $priv ) )
                ? "History is kept for a protected folder, and '$rel' is not a "
                    . 'folder. Set it on the rule of the folder that holds it. Nothing was changed.'
                : "History is kept for a protected folder, and the folder '$rel' does not "
                    . 'exist yet. Create the folder first, then set history on its rule. '
                    . 'Nothing was changed.' };
        }
        # Ruling 100: false is STORED. A folder's history covers the rules nested
        # in it unless one says false, so an explicit false is a statement (this
        # path keeps none) where an absent one inherits.
        $rec{history} = $on ? JSON::PP::true() : JSON::PP::false();
    }
    elsif ( $existing && exists $existing->{history} ) {
        $rec{history} = $existing->{history} ? JSON::PP::true() : JSON::PP::false();
    }
    if ( my $bad = Lazysite::Auth::Acl::key_text_refusal($rel) ) {
        return { ok => 0, kind => 'invalid', field => 'path', error => $bad };
    }
    return { ok => 1, dry_run => 1, path => $rel } if ref $opts eq 'HASH' && $opts->{dry_run};
    $acls->{$rel} = \%rec;
    save_acls($acls) or return { ok => 0, error => "Cannot write the ACL store" };
    log_event( 'INFO', 'acl-set', 'acl set', path => $rel, user => $auth_user );

    # SM243/SM224: an @group entry can NEVER match a token, MCP or WebDAV
    # partner. Those channels deliberately carry no groups (mcp.pl sets
    # user_groups = () and calls it "the safe default", which it is), so a rule
    # granting @editors applies to cookie users and silently to nobody on a
    # remote channel. An agent setting this has no way to discover that its rule
    # is inert, so say it here rather than let it be found the hard way.
    my @warnings;

    # SM286: and now move the bytes to match the rule. AFTER the store is
    # written, deliberately - if the process dies between the two, the surviving
    # state is "rule recorded, content not yet moved", which the engine already
    # enforces correctly. The other order would leave content out of the docroot
    # with nothing recording why.
    local $CONTENT_MOVED       = 1;
    local $CONTENT_MOVE_FAILED = 0;
    push @warnings, _sync_private_store( $rel, \%rec );

    # SM1324: a folder that has just opted in gets its first version now, so
    # its history starts with what it holds rather than with its next edit.
    # Said when nothing will be kept yet, rather than left to be found.
    if ( $rec{history} ) {
        require Lazysite::Git;
        require Lazysite::ProtectedHistory;
        if ( !( $rec{draft} || ( ref $rec{read} eq 'ARRAY' && @{ $rec{read} } ) ) ) {
            push @warnings, "history is set on '$rel', and this rule does not protect it (no read "
                . "list, no draft), so its content stays in the document root and in the site's "
                . 'own history. The setting takes effect when the folder is protected.';
        }
        elsif ( !Lazysite::Git::enabled($DOCROOT) ) {
            push @warnings, "history is set on '$rel', and the site's content history is not "
                . 'enabled, so nothing is recorded yet. It is kept from the moment content '
                . 'history is enabled.';
        }
        elsif ( !( $existing && $existing->{history} ) ) {
            Lazysite::ProtectedHistory::baseline( $DOCROOT, $user, $rel );
        }
    }

    # SM243/SM224 corrected: the old text ended 'Name those accounts
    # individually if they need access', and that remedy CANNOT WORK.
    #
    # Measured in the field on 0.10.19, then confirmed in the source: a
    # rendered page takes its identity from $ENV{HTTP_X_REMOTE_USER}, which
    # the auth wrapper sets after verifying an lzs_session cookie. A partner
    # presenting Basic with an lzs_ token is not a signed-in user on that
    # path at all - $user is EMPTY - so no read-list entry matches it,
    # whether that entry is a @group or the account's own name. Naming the
    # account changes nothing, and the account being the rule's OWNER does not
    # help either.
    #
    # So the warning told an agent to do something that looks like a fix,
    # produces no error, and leaves the page still redirecting to /login. That
    # is worse than saying nothing: it costs a round of work and ends with the
    # agent doubting its own reading rather than the advice.
    #
    # THE NUANCE THAT KEEPS THIS SMALL: the partner is NOT locked out of the
    # content. It reads the same files over WebDAV and the API throughout -
    # verified by reading the very page whose rendered form was refused. Only
    # the RENDERED, session-authenticated view is closed to it, which may well
    # be correct. So this replaces a broken remedy with a statement of fact
    # rather than proposing a feature.
    # FIRES ON @group ONLY, as it always did.
    #
    # An earlier version of this correction also fired whenever an ACCOUNT was
    # named, on the reasoning that an agent who had followed the old advice
    # should be told it had not worked. That was wrong and t/unit/manager/73
    # caught it: `read: [alice]` where alice is a signed-in manager is an
    # ORDINARY, entirely working ACL, and warning about it is noise on the
    # common case. The concern that prompted it dissolves anyway - there is no
    # longer any advice to follow, so there is nothing to report back on.
    # SM462: READ LOCKED, WRITE OPEN - say so, because nothing else will.
    #
    # An empty list means NO RESTRICTION (_acl_allows: `return 1 unless ref
    # $list eq 'ARRAY' && @$list`). So a rule naming a read list and leaving
    # write empty makes a file READABLE BY FEWER PEOPLE THAN CAN WRITE IT.
    #
    # That is not hypothetical. The manager's "add a principal" control
    # defaults to read on, write off, so the ordinary way of restricting a
    # file produces exactly this shape - and it was found only when an
    # operator could not PREVIEW a file they could still SAVE. Enforcement was
    # right in both directions; the rule was surprising.
    #
    # Warned rather than corrected: changing what an empty write list MEANS
    # would alter enforcement for every existing rule on every site, which is
    # not a thing to do in a message-shaped fix. The decision - whether naming
    # a read list should default writes to the same audience - is the
    # operator's, and is recorded in the filing.
    if ( ref $rec{read} eq 'ARRAY' && @{ $rec{read} }
        && !( ref $rec{write} eq 'ARRAY' && @{ $rec{write} } ) )
    {
        push @warnings,
            'READ IS RESTRICTED AND WRITE IS NOT. This rule names who may '
            . 'READ the path, and leaves the write list EMPTY - and an empty '
            . 'list means no restriction, so anyone who can reach the site '
            . 'can still WRITE it. The result is a path readable by fewer '
            . 'people than can change it, which is rarely what was meant. '
            . 'Add the same names to the write list if that is what you '
            . 'intended.';
    }

    # SM901: the names the store does not know, said where the CLI prints
    # warnings and a reader of the JSON looks first. `unknown` on the result
    # carries them as a list for a caller that wants to act on them.
    if (@unknown) {
        push @warnings,
            'this rule names ' . join( ', ', @unknown )
            . ', which the store does not know - no account with that login, '
            . 'no group with that name. Stored as written, so it takes effect '
            . 'the day the name exists; until then it matches nobody. A group '
            . 'is spelt @name.';
    }

    # SM912 P4: said in the same place, for the same reason. A rule written
    # against a store that knows nobody is stored as typed and checked against
    # nothing - correct for a site being provisioned, and worth knowing when it
    # is a site that was supposed to have accounts.
    if ($unchecked) {
        push @warnings,
            'this site has no accounts and no groups, so the names in this rule '
            . 'were not checked against anything. It is stored as written. On a '
            . 'site being provisioned that is expected; on a site that should '
            . 'already have accounts, the rule may name people who are not there.';
    }

    my @grp = grep { defined && /\A\@/ } ( @{ $rec{read} || [] }, @{ $rec{write} || [] } );
    if (@grp) {
        push @warnings,
            'this ACL names ' . join( ', ', @grp )
            . '. A @group entry matches only a '
            # t/unit/mcp/13 matches on this source text and expects
            # "partners carry" contiguous - keep the break after it.
            . 'signed-in manager user: token, MCP and WebDAV partners carry '
            . 'no groups, so it does NOT apply to them. '
            . 'NAMING AN ACCOUNT INDIVIDUALLY DOES NOT HELP ON THE RENDERED '
            . 'PAGE either: rendered pages authenticate by session, and a '
            . 'partner using a token has none, so no read-list entry can '
            . 'match it - not a group, not its own name, not even being the '
            . "rule's owner. This does NOT lock a partner out of the content: "
            . 'it reads the same files over WebDAV and the control API as '
            . 'before. Only the rendered, signed-in view is gated. If the '
            . 'rule is meant to keep the page from PUBLIC visitors, it is '
            . 'working.';
    }

    # $rel, not $r->{rel}: on the root branch $r is never assigned, so this
    # reported path => undef for the one rule that covers the whole site.
    # SM351: `content_moved` is true of the ENGINE and not yet of the world.
    #
    # The bytes leave the document root the moment the rule is written, and the
    # engine serves nothing from the old path afterwards. A front end holding an
    # open file descriptor for a file it served recently can still answer from
    # it until that descriptor ages out - measured on nginx at 60 seconds, its
    # `open_file_cache_valid` default ([[SM331]], closed correctly as a bounded
    # transient).
    #
    # SM331 is about the caching. THIS is about the sentence: for the length of
    # that window the success report is a true statement about the engine and a
    # false one about what a visitor gets, and it said nothing to distinguish
    # them. A caller protecting content after the fact - the SM283 remediation
    # case, and the whole reason `acl reapply` exists - needs to know that the
    # files somebody fetched a minute ago are exactly the ones still reachable.
    # NOT a warning. `warnings` is where this reports things that went wrong,
    # and a caller filtering on it treats an entry as a problem - t/unit/73
    # asserts a successful move carries none, correctly. This is a caveat on a
    # success, so it gets its own field rather than borrowing the one that means
    # something failed.
    # SM529: worded by direction. The cached-descriptor caveat is about a
    # front end that can still see a file that LEFT the docroot; content that
    # came back is simply served again.
    my $moved_note =
        ( $CONTENT_MOVED_DIRECTION // 'out' ) eq 'in'
        ? 'content moved back into the document root and is served from there '
        . 'again; nothing needs changing on the front end.'
        : 'content moved out of the document root. A front end that served one of '
        . 'these files in the preceding minute may keep answering from a cached '
        . 'descriptor until it expires - 60 seconds on a default nginx '
        . '(open_file_cache_valid). The engine serves nothing from the old path '
        . 'from now on; nothing needs changing on the front end.';

    # SM479: SAY WHEN THE RULE RESTRICTS NO READS, because the rest of this
    # reply reads like confirmation that it does.
    #
    # An entry with an owner and no read list is a legitimate rule - it governs
    # WRITES and leaves reading open, and that is documented. But paired with
    # `content_moved` it produces a reply in which every visible signal says
    # protected: ok:1, an acl object, and a note about content leaving the
    # document root. The field agent read exactly that and the page was public.
    #
    # So the reply says so plainly, in its own field rather than in `warnings`
    # - nothing went wrong, and a caller filtering warnings for failures should
    # not find this there. It is the same reasoning content_moved_note is
    # written under, two paragraphs up.
    # SM937: THE READ LIST IS NOT THE READ OUTCOME, and this line used to confuse
    # them. It tested the read list alone, so a rule carrying `draft: true` - which
    # 404s the pages to the public, a STRONGER restriction than gating - answered
    # `reads_unrestricted: 1` and told the operator "anyone may still fetch these
    # pages" about pages nobody could fetch.
    #
    # The sites agent named the shape exactly: the defect that makes a correct
    # operator do the wrong thing. Someone reading that reply adds a read list it
    # does not need, or worse, concludes the draft did not take.
    #
    # `_acl_gates_public` is the definition that already answers this, SM286's, and
    # it already counts draft - with the reasoning written beside it. Asking it is
    # the fix; a second rule in a second place is how the two came apart.
    my $reads_open = !_acl_gates_public( \%rec );

    # SM1242 (#372a): AND NOT ONLY THIS RECORD. A page's own owner-only rule
    # inside a draft folder, or under a folder's read list, was told "anyone may
    # still fetch these pages" about a page that 404s to the public (draft) or
    # bounces to sign-in (read list). The rule that decides is asked by the same
    # walk the engine uses, after the save: the nearest entry carrying `draft`,
    # and the nearest carrying a read list. Their keys are named in the reply.
    my $draft_key = $rec{draft} ? $rel : eval { Lazysite::Auth::Acl::governing_key( $DOCROOT, $rel, 'draft' ) };
    my $read_key = ( ref $rec{read} eq 'ARRAY' && @{ $rec{read} } )
        ? $rel
        : eval { Lazysite::Auth::Acl::governing_key( $DOCROOT, $rel, 'read' ) };
    $reads_open = 0 if defined $draft_key || defined $read_key;

    # SM650: A HALF-APPLIED ACL IS NOT ok:true.
    #
    # The rule is saved and the engine honours it, but the content never left
    # the document root - so a front end that serves those files without asking
    # the engine is not covered. Both facts were in the reply: the first in
    # `ok`, the second in `content_move_failed` and a warning. A caller reads
    # `ok`. `ok` said true, and a security control that is half-applied was
    # indistinguishable from one that is not.
    #
    # `content_move_failed` was already there as a machine-readable count, so a
    # caller COULD have checked it. Nothing documented that they should, and a
    # second field callers must learn about is not a substitute for the first
    # field being right.
    #
    # THE REFUSAL SAYS THE RULE IS IN FORCE, because it is, and a caller that
    # backed the change out on a false would otherwise remove a rule that is
    # working. Retrying is harmless - acl-set rewrites the same rule.
    #
    # The warning text is unchanged: it names the fault as server configuration
    # rather than a permission decision, names the diagnostic and names the
    # repair. It needed a STATUS that makes a script look at it, not new words.
    if ($CONTENT_MOVE_FAILED) {
        return { ok => 0, kind => 'partial', path => $rel, acl => \%rec,
            content_moved       => ( $CONTENT_MOVED ? 1 : 0 ),
            content_move_failed => 1,
            error               => "the rule for '$rel' IS IN FORCE - the engine "
                . 'honours it - but the content could not be moved '
                # SM1049: by direction, as the warning is (SM529); an ungating
                # rule's failure was reported as a move OUT.
                . ( ( $CONTENT_MOVED_DIRECTION // 'out' ) eq 'in' ? 'back into' : 'out of' )
                . ' the document root, so a front end that serves these files without '
                . 'asking the engine would not be covered. This is a server '
                . 'configuration fault, not a decision about your request. See '
                . 'the warnings for the diagnostic and the repair.',
            ( @warnings ? ( warnings => \@warnings ) : () ) };
    }

    return { ok => 1, path => $rel, acl => \%rec,
        ( @unknown ? ( unknown => \@unknown ) : () ),    # SM901
            # SM912 P4: present ONLY when the check did not run, so a caller reading
            # `unknown` as "the names were verified" can tell the difference. A test
            # fixture asserting on it is the visibility this row asked for.
        ( $unchecked ? ( principals_unchecked => 1 ) : () ),
        content_moved => ( $CONTENT_MOVED ? 1 : 0 ),
        content_move_failed => ( $CONTENT_MOVE_FAILED ? 1 : 0 ),
        ( $CONTENT_MOVED ? ( content_moved_note => $moved_note ) : () ),
        ( $reads_open
            ? ( reads_unrestricted => 1,
                reads_unrestricted_note => 'this rule does not restrict '
                    . 'READING: it has no read list, so anyone may still fetch '
                    . "these pages. Pass a read list in the request body - "
                    . '{"read":["' . '@' . 'team"]} - to gate them.' )
            : () ),
        # SM1242: what a draft with no read list does, said instead (the
        # reporter's ask): 404 to the public, a preview for any signed-in account.
        ( defined $draft_key && !defined $read_key
            ? ( draft_note => ( $draft_key eq $rel ? 'this rule holds the pages back as a draft'
                    : "these pages are held back as a draft by the rule on '$draft_key'" )
                    . ': they answer 404 to the public and are left out of the sitemap and '
                    . 'search, and any signed-in account may preview them. Pass a read list - '
                    . '{"read":["' . '@' . 'team"]} - to limit who may preview.' )
            : () ),
        ( @warnings ? ( warnings => \@warnings ) : () ) };
}

# SM267 (carved out of SM181): what is held back right now.
#
# SM181 shipped both policies - a folder ACL entry gates a section, `draft`
# hides it outright - and both are reached by hand-editing acls.json. So the
# product could hold a section back and had no screen that said which sections
# were held back, which is the failure mode of a good hiding mechanism: a
# section left in draft after launch stays invisible and nothing says so.
#
# Read-only, and deliberately SECTIONS only (a key ending in /). Per-file ACLs
# are the Files page's business and answer a different question; mixing them
# here would bury the four entries that matter among hundreds that do not.
sub action_protected_sections {
    my ( $user, $scopes, $path ) = @_;
    my $acls = load_acls();
    my @out;

    for my $key ( sort keys %$acls ) {
        my $a = $acls->{$key} or next;
        next unless ref $a eq 'HASH';

        # SM292: a section is a key that names a FOLDER - which is not the same
        # as a key ending in a slash.
        #
        # This filtered on the trailing slash alone, and validate_path derives
        # `rel` from realpath, which has no trailing slash. So every rule an
        # sysop created through the manager or MCP was stored as `members`
        # and this panel skipped all of them. It listed only hand-edited keys.
        #
        # That is precisely the failure SM267 built this screen to prevent: "the
        # product could hold a section back and had no screen that said which
        # sections were held back". It had the screen, and the screen was empty
        # for everyone who used the supported route. Its tests wrote acls.json
        # by hand with trailing slashes, so they agreed with each other and
        # never with the writer.
        my $is_section = ( $key =~ m{/\z} ) ? 1 : 0;
        ( my $bare = $key ) =~ s{/+\z}{};

        # PCO-4/SM516: this resolve and the one below the scope filter take the
        # same $bare and nothing between them writes to the filesystem, so the
        # first answer is kept rather than asked for twice. A key that already
        # read as a section never reached this call and still resolves once.
        my ( $abs, $where );
        my $resolved = 0;
        if ( !$is_section && length $bare ) {
            ( $abs, $where ) = Lazysite::Private::resolve( $DOCROOT, $bare );
            $resolved   = 1;
            $is_section = 1 if $where && -d $abs;
        }
        next unless $is_section;

        # A scoped manager sees only sections inside their own scope. Listing a
        # section they cannot reach would disclose the existence of content the
        # scope exists to keep from them - the same reasoning that makes a draft
        # section 404 rather than 403.
        # SM1372: an empty scope is asked too (another domain's root is left out).
        next
            if ref $scopes eq 'ARRAY'
            && outside_all_scopes( $scopes, $key );

        my ( $pages, $assets ) = ( 0, 0 );

        # SM286: count where the content actually IS. A protected section now
        # lives outside the docroot, so counting only the docroot would report
        # every gated section as 0 pages / 0 assets / exists:false - "held back
        # and empty" - at the exact moment protecting it succeeded.
        ( $abs, $where ) = Lazysite::Private::resolve( $DOCROOT, $bare )
            unless $resolved;
        my $dir = $where ? $abs : "$DOCROOT/$key";
        if ( -d $dir ) {
            File::Find::find(
                { no_chdir => 1,
                    wanted => sub {
                        return unless -f $File::Find::name;

                        # SM888 P2: AN ASSET IS SOMETHING SOMEBODY PUT THERE.
                        #
                        # Everything that was not a `.md` counted as an asset,
                        # including the engine's own rendered `.html` - so a
                        # folder holding six uploaded files reported eight, and
                        # the number moved when a page was rendered rather than
                        # when anybody uploaded anything. Two renders per page is
                        # the shape it took on the reported site: pages 2,
                        # assets 8, six of them real.
                        #
                        # A rendered page sits beside its source, so `x.html`
                        # next to `x.md` is this engine's output. An `.html` file
                        # with no `.md` beside it was authored, and still counts.
                        if ( $File::Find::name =~ /\.md\z/ ) { $pages++; return }
                        if ( $File::Find::name =~ /^(.*)\.html?\z/
                            && -f "$1.md" )
                        {
                            return;
                        }
                        $assets++;
                    },
                },
                $dir
            );
        }

        push @out, {
            prefix => $key,
            # SM287: the site-wide rule is listed here because it IS a protected
            # section - the widest one - but flagged so the panel can say so.
            # Rendered as one folder row among the others it would read as a
            # folder called "/", which understates a rule covering everything.
            site_wide => ( $key eq '/' ? 1 : 0 ),
            # Two DIFFERENT acts, named differently, because publishing a draft
            # section and un-gating a private one are not the same decision.
            policy => ( $a->{draft} ? 'draft' : 'gated' ),
            owner  => $a->{owner} // '',
            read   => $a->{read}  || [],
            write  => $a->{write} || [],
            pages  => $pages,
            assets => $assets,
            exists => ( -d $dir ) ? 1 : 0,
            # SM1324: whether this folder keeps a private history of its own.
            history => ( $a->{history} ? 1 : 0 ),
        };
    }
    # SM462: scope to the folder being browsed, when one is given.
    #
    # The panel sits under a directory listing and listed every rule on the
    # site, so a sysop standing in one folder read the whole estate's
    # protection to find their own. It is also a small disclosure: the names
    # of protected sections elsewhere are not what this screen is for.
    #
    # A rule COVERING the folder is kept as well as rules inside it - a
    # section gated at /intranet governs /intranet/team, and hiding that from
    # the /intranet/team view would answer "is this protected?" with silence
    # when the answer is yes.
    #
    # Omitting path keeps the whole-site list, which is what the standalone
    # panel and any existing caller expect.
    if ( defined $path && length $path ) {
        ( my $here = $path ) =~ s{^/+|/+$}{}g;
        if ( length $here ) {
            @out = grep {
                my $k = $_->{prefix} // '';
                $k =~ s{^/+|/+$}{}g;
                $_->{site_wide}
                    || $k eq $here
                    || index( $k,    "$here/" ) == 0    # inside the folder
                    || index( $here, "$k/" ) == 0;      # covering the folder
            } @out;
        }
    }

    # SM778: every owner and every named reader/writer across the sections
    # this caller is allowed to see - resolved after the scope filter above, so
    # a name never travels for a section the caller was not shown.
    return { ok => 1, sections => \@out,
        Lazysite::Auth::Settings::display_names_block(
            map { _acl_logins($_) } @out
        ) };
}

# SM1270: the one refusal for acl-remove with no path, asked by the handler and
# by the control API's dispatcher before its scope check (which would otherwise
# judge the '/' an absent path defaults to, and refuse a confined caller about a
# path it never sent).
sub acl_remove_needs_a_path {
    return { ok => 0, kind => 'missing-parameter', field => 'path',
        error => 'acl-remove needs an explicit path. To remove the rule that '
            . 'governs the whole site, pass path=/ - it is spelled out, because '
            . 'publishing everything that rule holds back should not be what you '
            . 'get by leaving the argument out. Nothing was changed.' };
}

sub action_acl_remove {
    my ( $rel_path, $user ) = @_;

    # SM1270 (ruling 17, 2026-10-23): NO PATH IS NOT THE SITE-WIDE RULE. An
    # absent or empty path used to reach '/' (the dispatcher's default, and ''
    # as a root spelling below), so a script that dropped its argument published
    # everything the site-wide rule held back. SM306 had kept that default as
    # the easy way to recover a site; the ruling replaces it: '/' is typed.
    return acl_remove_needs_a_path() unless defined $rel_path && length $rel_path;

    # SM287: remove has to understand the same spellings as set, or a site-wide
    # rule can be created and not taken off - which is a worse trap than not
    # being able to create one. Found by the writer test, not by review.
    #
    # A hand-edited store may hold '' or '.'; the writer only produces '/', but
    # removing the root must clear whichever of them is actually there, or the
    # operator is left with a rule the UI says is gone.
    my $rootish = _acl_root_key($rel_path);
    if ( $rootish eq 'glob' ) {
        return { ok => 0,
            error => "Wildcards are not a path here. To remove the rule that "
                . "governs the whole site, use \"/\" as the path." };
    }
    # Ruling 206: never a rule removed by rewriting a broken store.
    if ( my $no = acls_write_refusal() ) { return $no }
    if ( $rootish eq 'root' ) {
        my $acls    = load_acls();
        my $present = _present_root_key($acls);
        return { ok => 1, path => '/', removed => 0 } unless defined $present;
        my $existing = $acls->{$present};
        unless ( file_rule_bypass()
            || ( $existing->{owner} // '' ) eq ( $user // '' ) )
        {
            return { ok => 0, error => "Only the owner may remove permissions" };
        }
        delete $acls->{$_} for @ROOT_SPELLINGS;
        save_acls($acls)
            or return { ok => 0, error => "Cannot write the ACL store" };
        log_event( 'INFO', 'acl-remove', 'site-wide acl removed',
            path => '/', user => $auth_user );
        return { ok => 1, path => '/', removed => 1 };
    }

    my $r = validate_path($rel_path);
    return $r unless $r->{ok};
    my $rel = _acl_norm( $r->{rel} );
    if ( my $why = is_blocked_path($rel) ) { return _blocked( $rel, $why, 'blocked' ) }
    if ( my $why = is_blocked_config($rel) ) { return _blocked( $rel, $why, 'blocked-config' ) }
    my $acls     = load_acls();
    my $existing = $acls->{$rel};
    return { ok => 1, path => $r->{rel}, removed => 0 } unless $existing;
    unless ( file_rule_bypass() || ( $existing->{owner} // '' ) eq ( $user // '' ) ) {
        return { ok => 0, error => "Only the owner may remove permissions" };
    }
    delete $acls->{$rel};
    save_acls($acls) or return { ok => 0, error => "Cannot write the ACL store" };
    log_event( 'INFO', 'acl-remove', 'acl removed', path => $rel, user => $auth_user );

    # SM286: the rule is gone, so the content comes back into the document root.
    # Passing undef is the whole statement - no record means nothing gates it.
    #
    # Content left in the store would still be SERVED (the resolver looks there
    # first), so this is not a disclosure risk in either direction; it would just
    # be content sitting somewhere its permissions no longer explain, which is
    # how a store drifts out of step with the tree it shadows.
    my @warnings = _sync_private_store( $rel, undef );

    return { ok => 1, path => $r->{rel}, removed => 1,
        ( @warnings ? ( warnings => \@warnings ) : () ) };
}

# --- SM085: content-history manager actions -------------------------------------
# Reads (status/history/show) mirror action_read's gates: path validation, the
# deny lists, and the per-file ACL read gate. Restore never writes divergently -
# it routes the historic content back through action_save, so it inherits the
# lock/ACL checks, cache invalidation (host copies included), alias reindexing,
# the audit entry, and its own history commit.

sub _git_bool { return $_[0] ? JSON::PP::true : JSON::PP::false }

# Shared validation for the per-file history reads. Returns the validate_path
# result or the refusal hash.
sub _git_target {
    my ( $rel_path, $username ) = @_;
    my $r = validate_path($rel_path);
    return $r unless $r->{ok};
    if ( my $why = is_blocked_path( $r->{rel} ) ) { return _blocked( $r->{rel}, $why, 'blocked' ) }
    if ( my $why = is_blocked_config( $r->{rel} ) ) { return _blocked( $r->{rel}, $why, 'blocked-config' ) }
    if ( my $deny = _acl_denied( $r->{rel}, 'read', $username ) ) { return $deny }
    return $r;
}

# SM1324: the repository holding a resolved target's history - the site's for
# content in the docroot, the private store's own for content in the store (a
# protected folder that keeps history, SM683's second repository), or undef
# for content in the store when no folder has ever kept any.
sub _history_root {
    my ($r) = @_;
    return $DOCROOT unless ( $r->{store} // '' ) eq 'private';
    require Lazysite::ProtectedHistory;
    return Lazysite::ProtectedHistory::initialised($DOCROOT)
        ? Lazysite::ProtectedHistory::root($DOCROOT)
        : undef;
}

# SM1354: the same answer for Manager::PageCopy, which names a page's version.
sub history_root_for { return _history_root(@_) }

# Feature status for the Files page's History control (the operator-facing
# enable/status surface is the content-history extension, which drives the same
# Lazysite::Git machinery).
sub action_git_status {
    require Lazysite::Git;
    # A real health probe, not just the conf flag: verdict catches the state where
    # the config says enabled but the repo is missing/unusable (an interrupted
    # enable), so a caller can tell "actually in good shape" from "looks enabled".
    my $h = Lazysite::Git::health($DOCROOT);
    # SM1528 (R2): a caller confined to a scope that does not reach the docroot is
    # told only what the page's History control reads, `enabled`: nothing else
    # about the whole site's history (its health, its commit count, its lock).
    # Every other caller, the operator and an account whose scope reaches the
    # docroot, gets the answer it always had.
    if ( $Lazysite::Manager::Common::REQUEST_CONFINED
        && !Lazysite::Manager::Common::scopes_reach_docroot( \@Lazysite::Manager::Common::REQUEST_SCOPES ) )
    {
        return { ok => 1, enabled => _git_bool( $h->{verdict} eq 'ok' || $h->{verdict} eq 'degraded' ) };
    }
    return {
        ok          => 1,
        verdict     => $h->{verdict},
        healthy     => _git_bool( $h->{healthy} ),
        enabled     => _git_bool( $h->{verdict} eq 'ok' || $h->{verdict} eq 'degraded' ),
        initialised => _git_bool( $h->{initialised} ),
        git_available    => _git_bool( $h->{git_available} ),
        recording_failed => _git_bool( $h->{recording_failed} ),
        lock_present     => _git_bool( $h->{lock_present} ),
        commits          => $h->{commits},
    };
}

# Per-file timeline. Disabled / no repo = an empty list, never an error.
sub action_git_history {
    my ( $rel_path, $username, $limit, $cursor ) = @_;
    my $r = _git_target( $rel_path, $username );
    return $r unless $r->{ok};
    # n919 (SM1361): the paging contract. A call with neither limit nor cursor
    # is the newest 50 (at most 200), as before. A paged call reads one version
    # past its page, so next_cursor is only ever given when another exists.
    require Lazysite::Paging;
    my ( $pg, $refused ) = Lazysite::Paging::request( 'versions', $limit, $cursor );
    return $refused if $refused;
    require Lazysite::Git;
    require Lazysite::ProtectedHistory;
    my $enabled = Lazysite::Git::enabled($DOCROOT);

    # SM286: content in the private store is NOT under version control, and this
    # has to be said rather than shown as an empty list.
    #
    # The history work tree is the docroot; the store is its sibling, so a
    # protected file's history stops at the commit that removed it from the
    # public tree. That is deliberate, not an oversight - Git.pm's own header
    # makes the exclude list a security boundary on the grounds that a history
    # which may be pushed to a remote must never carry personal data, and
    # members-only content is precisely that.
    #
    # What would be wrong is the REPORT. `enabled: 1` with `versions: []` reads
    # as "this file has no history", when the truth is "history does not cover
    # this file". SM261 was this same failure on this same response: an empty
    # result and a wrong answer are indistinguishable to the caller, so the
    # failure mode is a confident wrong conclusion rather than an error.
    my $in_store = ( ( $r->{store} // '' ) eq 'private' ) ? 1 : 0;

    # SM695: THE OTHER WAY A PATH IS NOT COVERED. SM286 said the right thing
    # for the private store and nothing for the paths the REPOSITORY excludes -
    # the auth store, the forms store, the sync token - which equally can never
    # have a commit. The field measured lazysite/forms/submissions/contact
    # answering `versioned:true` with an empty list, indistinguishable from a
    # file awaiting its first commit.
    #
    # Two different reasons, two different sentences: a protected file's
    # history ran up to the point it was protected, while an excluded path was
    # never in the history at all.
    my $excluded = Lazysite::Git::excluded_from_history( $r->{rel} ) ? 1 : 0;

    # SM1324 (ruling 50): AND A PROTECTED FOLDER THAT KEEPS HISTORY BY CHOICE.
    # Its versions are in the private store's own repository; the read rule
    # _git_target applied above is the content's, so the history is no wider.
    # A folder that switched it off keeps what was recorded, listed as before.
    my $kept = $in_store ? Lazysite::ProtectedHistory::recording( $DOCROOT, $r->{rel} ) : 0;
    my $repo = _history_root($r);

    my @page_extra;
    my $listed;
    if ( $pg && $enabled && !$excluded && defined $repo ) {
        my $want = $pg->{offset} + $pg->{limit} + 1;
        my $all  = Lazysite::Git::file_log( $repo, $r->{rel}, $want, $want );
        my @page = @$all > $pg->{offset} ? @{$all}[ $pg->{offset} .. $#$all ] : ();
        my $more = @page > $pg->{limit}  ? 1                                  : 0;
        splice @page, $pg->{limit} if $more;
        $listed     = \@page;
        @page_extra = %{ Lazysite::Paging::extra( $pg, scalar @page, undef, $more ) };
    }
    elsif ($pg) {
        $listed     = [];
        @page_extra = %{ Lazysite::Paging::extra( $pg, 0, 0 ) };
    }

    return {
        ok      => 1,
        path    => $r->{rel},
        enabled => _git_bool($enabled),
        @page_extra,

        # SM261: `versions`, not `entries`. A list response names its CONTENTS,
        # so a caller can predict the key from the tool. A reporting agent read
        # this as returning zero versions and began writing it up as a defect -
        # it was returning two `entries` perfectly well. A wrong key and an
        # empty result are indistinguishable, so the failure mode is not an
        # error but a confident wrong conclusion.
        versions => ( $listed ? $listed
            : $enabled && !$excluded && defined $repo
            ? Lazysite::Git::file_log( $repo, $r->{rel}, $limit )
            : [] ),

        versioned => _git_bool( $enabled && !$excluded && ( !$in_store || $kept ) ),
        ( $in_store && $kept ? ( history_kept_by => '/' . Lazysite::ProtectedHistory::kept_by( $DOCROOT, $r->{rel} ) ) : () ),
        ( $in_store && !$kept
            ? ( notice => 'This content is protected, and protected content is'
                    . ' kept out of the version history - a history can be'
                    . ' pushed to a remote, and this content is not meant to'
                    . ' travel. Its history runs up to the point it was'
                    . ' protected. Its folder can keep a private history of'
                    . ' its own: set history on the folder\'s rule.' )
            : $excluded
            ? ( notice => 'This path is kept out of the version history'
                    . ' entirely - the auth and forms stores, runtime state and'
                    . ' generated files are excluded because a history can be'
                    . ' pushed to a remote. It has no versions because it was'
                    . ' never recorded, not because recording failed.' )
            : ()
        ),
    };
}

# SM199: the file-list / table-of-contents over the history - every path under
# version control with per-file revision stats (count, first/latest date, last
# author) plus a site-level summary (total files, total revisions). A read-only,
# site-level view (the complement of the per-file action_git_history); gated on
# manage_content at the dispatch layer exactly like git-history. Disabled / no
# repo = enabled:false with empty rows, never an error. Reuses the lineage-aware
# engine (SM175), so counts follow renames and never leak across a recreate.
# SM419: the summary answers the same "who may see this path?" question as the
# per-file history, and answered it differently.
#
# git-history / git-show / git-restore are all scope-confined and blocklisted
# via _git_target. The SUMMARY - their site-level complement - was neither: it
# ls-tree'd the whole committed tree and handed back every path, revision
# count, date and last author. So a partner confined to one content root was
# refused clientB's per-file history and given clientB's file inventory and
# edit cadence by the overview beside it, plus engine paths like
# lazysite.conf that a direct read refuses.
#
# Metadata only - content still needs the confined per-file calls - but it is
# the neighbour's file tree on a multi-tenant instance, which is exactly the
# boundary the rest of the feature honours.
#
# An UNSCOPED operator is unchanged: an empty scope list means the whole site,
# as it does everywhere else. The blocklist filter applies to everyone,
# because a blocked path is blocked for its own reasons rather than the
# caller's.
sub action_git_history_summary {
    my ( $scopes, $username, $limit, $cursor ) = @_;
    # n919 (SM1361): the paging contract, over the file list. `summary` keeps
    # describing every file the caller may see, not the page.
    require Lazysite::Paging;
    my ( $pg, $refused ) = Lazysite::Paging::request( 'content-history', $limit, $cursor );
    return $refused if $refused;
    require Lazysite::Git;
    my $enabled = Lazysite::Git::enabled($DOCROOT);
    my $s =
        $enabled
        ? Lazysite::Git::files_summary($DOCROOT)
        : { files => [], summary => { files => 0, revisions => 0 } };

    # SM1324: and the protected folders that keep history, from the private
    # store's own repository - through the same filter below, so a protected
    # file is listed only to a caller its read rule admits (SM683 step one is
    # what made this safe to add).
    require Lazysite::ProtectedHistory;
    if ( $enabled && Lazysite::ProtectedHistory::initialised($DOCROOT) ) {
        my $p = Lazysite::Git::files_summary( Lazysite::ProtectedHistory::root($DOCROOT) );
        my %public = map { $_->{path} => 1 } @{ $s->{files} || [] };
        push @{ $s->{files} }, grep { !$public{ $_->{path} } } @{ $p->{files} || [] };
        @{ $s->{files} } = sort { $a->{path} cmp $b->{path} } @{ $s->{files} };
    }

    # SM683 STEP ONE: THE ACL, WHICH THIS FILTER DID NOT APPLY.
    #
    # Its per-file siblings all resolve through _git_target, which ends in
    # `_acl_denied($rel, 'read', $username)` - so a file's read rule already
    # governs its history, its diffs and its restores. This one filtered by
    # blocked paths and by SCOPE, and by no ACL at all, while carrying a WIDER
    # gate than the readers it summarises (manage_content|manage_config, SM664).
    # A wider gate with a narrower filter is the wrong way round.
    #
    # Harmless only while protected content is absent from the repository. The
    # moment it is versioned - which the release manager has ruled must happen -
    # this hands any manage_config holder in scope the PATH and REVISION COUNT
    # of every protected file. Not the bytes: the existence, and the rhythm of
    # its editing, which for content whose protection is the point is not a
    # small leak.
    #
    # So the reader is closed FIRST, before anything is moved into version
    # control. Doing it the other way round opens a hole and closes it
    # afterwards.
    my @files = grep {
        !is_blocked_path( $_->{path} )
            && !is_blocked_config( $_->{path} )
            && !outside_all_scopes( $scopes, $_->{path} )
            && _acl_allows( $_->{path}, 'read', $username )
    } @{ $s->{files} || [] };

    # Recount, or the totals would describe a set the caller cannot see - a
    # number that disagrees with its own list is its own disclosure.
    my $revisions = 0;
    $revisions += ( $_->{revisions} // 0 ) for @files;

    my %page;
    my $listed = \@files;
    if ($pg) {
        my $x;
        ( $listed, $x ) = Lazysite::Paging::slice( $pg, \@files );
        %page = %$x;
    }
    return {
        ok      => 1,
        enabled => _git_bool($enabled),
        files   => $listed,
        summary => { files => scalar @files, revisions => $revisions },
        %page,
    };
}

# One version: its raw content plus the unified diff against the worktree.
sub action_git_show {
    my ( $rel_path, $username, $sha ) = @_;
    my $r = _git_target( $rel_path, $username );
    return $r unless $r->{ok};
    return { ok => 0, error => 'Invalid version id' }
        unless defined $sha && $sha =~ /\A[0-9a-f]{7,40}\z/;
    # Binary parity with action_read: history content travels as JSON text and
    # a restore would round-trip through the :utf8 save path.
    return { ok => 0, binary => 1, kind => 'binary',
        error => 'Binary file - history view is text-only' }
        unless is_editable_text( $r->{rel} );
    require Lazysite::Git;
    return { ok => 0, error => 'Content history is not enabled' }
        unless Lazysite::Git::enabled($DOCROOT);
    # SM1324: from the repository that holds this file's history.
    my $repo = _history_root($r);
    return { ok => 0, error => 'No such version of this file' } unless defined $repo;
    # SM175: history may have crossed a rename - read from the path this file
    # HAD at $sha (resolved server-side through its own lineage, never a
    # client-supplied path), and diff that historic blob against the current one.
    my $read    = Lazysite::Git::path_at( $repo, $r->{rel}, $sha ) // $r->{rel};
    my $content = Lazysite::Git::file_at( $repo, $sha, $read );
    return { ok => 0, error => 'No such version of this file' }
        unless defined $content;
    my $diff = ( $read eq $r->{rel} )
        ? Lazysite::Git::file_diff( $repo, $sha, $r->{rel} )
        : Lazysite::Git::file_diff_across( $repo, $sha, $read, $r->{rel} );
    return {
        ok   => 1,
        path => $r->{rel},
        ( $read ne $r->{rel} ? ( from_path => $read ) : () ),
        sha     => $sha,
        content => $content,
        diff    => ( $diff // '' ),
    };
}

# Restore = the historic content written back THROUGH action_save (never a
# divergent write path); the save commits it as "restore <path> to <sha7>".
sub action_git_restore {
    my ( $rel_path, $username, $sha ) = @_;
    my $r = _git_target( $rel_path, $username );
    return $r unless $r->{ok};
    return { ok => 0, error => 'Invalid version id' }
        unless defined $sha && $sha =~ /\A[0-9a-f]{7,40}\z/;
    return { ok => 0, binary => 1, kind => 'binary',
        error => 'Binary file - restore from history is text-only' }
        unless is_editable_text( $r->{rel} );
    require Lazysite::Git;
    return { ok => 0, error => 'Content history is not enabled' }
        unless Lazysite::Git::enabled($DOCROOT);
    # SM1324: from the repository that holds this file's history.
    my $repo = _history_root($r);
    return { ok => 0, error => 'No such version of this file' } unless defined $repo;
    # SM175: read from the path this file HAD at $sha (lineage-resolved), so a
    # pre-rename version restores into the CURRENT path rather than 404ing.
    my $read    = Lazysite::Git::path_at( $repo, $r->{rel}, $sha ) // $r->{rel};
    my $content = Lazysite::Git::file_at( $repo, $sha, $read );
    return { ok => 0, error => 'No such version of this file' }
        unless defined $content;
    my $sha7 = substr $sha, 0, 7;
    # SM976 Q15k (ruled 2026-10-10, "Fix both" (1)): A RECORDED VERSION THAT IS
    # NOT UTF-8 IS NOT WRITTEN BACK. history reads it through the lax :utf8
    # layer, so its malformed bytes reached action_save as text and were saved
    # as they were (tmp/q15j-single-page-probe.after.out, hist.md) - a text write
    # producing a page no MCP read answers and the processor renders nothing
    # for. Refused with the encoding error view_version gives the same version,
    # before anything is written, for MCP restore_version and the control API's
    # git-restore alike: the file is left as it is.
    if ( my ( $err, $why ) = Lazysite::Manager::Common::page_read_refusal( $r->{rel}, $content,
            what   => "Version $sha7 of",
            remedy => 'restore another version (list_versions), or save the file as UTF-8 '
                . '(iconv -t UTF-8) and write it whole with upload_file or WebDAV. Nothing was '
                . 'restored: the file is left as it is',
            remedy_short => 'restore another version, or save it as UTF-8 and write it whole' ) )
    {
        return { ok => 0, kind => 'page-encoding-refused', path => "/$r->{rel}", error => $err,
            audit_detail => $why };
    }
    local $GIT_COMMIT_MESSAGE = "restore $r->{rel} to $sha7";
    my $saved = action_save( $rel_path, $username, $content, undef );
    return $saved unless ref $saved eq 'HASH' && $saved->{ok};
    $saved->{restored_from} = $sha;
    return $saved;
}

# Enable + initialise: sets the conf key, runs the adoption commit, reports it.
sub action_git_init {
    my ($username) = @_;
    require Lazysite::Git;
    return { ok => 0,
        error => 'git is not installed on this host - install the git package '
            . 'and try again' }
        unless Lazysite::Git::git_available();
    _write_conf_key( 'git_history', 'enabled' )
        or return { ok => 0, error => 'Could not write lazysite.conf' };
    Lazysite::Git::reset_cache();
    if ( Lazysite::Git::initialised($DOCROOT) ) {
        return { ok => 1, already => 1,
            commits => Lazysite::Git::count_commits($DOCROOT) };
    }
    my $r = Lazysite::Git::init( $DOCROOT, $username );
    return $r unless $r->{ok};
    log_event( 'INFO', $action, 'content history enabled',
        commit => ( $r->{commit} // '' ), user => $auth_user );
    return { ok => 1, commit => $r->{commit},
        commits => Lazysite::Git::count_commits($DOCROOT) };
}

1;
