package Lazysite::Auth::Settings;

# Per-user access-mechanism settings (lazysite/auth/user-settings.json) and the
# single-use consume lock, shared by the users tool and the dav endpoint
# (SM079). Context is $AUTH_DIR, set by each script after `use`.

use strict;
use warnings;
use Fcntl           qw(:flock);
use JSON::PP        ();
use Lazysite::Util  qw(log_event secure_write_perms cannot_read);
use Lazysite::Paths ();
use Exporter 'import';

our @EXPORT_OK = qw(read_settings write_settings _consume_lock consume_lock_refusal
    caps_for display_name_for display_names_for display_names_block settings_readable
    groups_grant_cap site_grants_manager
    groups_are_operator account_is_operator operator_groups
    request_cap_groups request_group_caps narrow_caps_to_request
    effective_groups touch_credential role_summary
    resolve_user_scopes resolve_home_domain resolve_token_ttl
    read_group_settings write_group_settings group_is_assignable @CAP_KEYS @OFF_BY_DEFAULT
    group_settings_unreadable group_settings_undecodable auth_cannot_tell cannot_tell_refusal);

our $AUTH_DIR; # auth/ in the engine tree (Lazysite::Paths::lazysite_dir), set by the script

# SM1628: THE STORES, HELD FOR ONE LIST. A page of accounts (users-page, users-detail,
# keys-list in the users tool) derives every row from the same three stores, and each row
# read them again: 350 reads of groups-settings.json and 400 of the groups file for 50 rows,
# 3.8 s of a 5.6 s page spent decoding the same ten kilobytes. hold_stores() opens a hold:
# while the returned guard lives, the readers below keep what a SUCCESSFUL read returned and
# hand it to the next ask. The guard's end closes it (nothing survives the list), a write
# through _write_json_atomic empties it, and a read that failed is never kept, so an absent,
# unreadable or undecodable store answers every row exactly as it did. Only the tool's three
# list actions open one; settings-get and every credential door never do, so their
# derivation stays one account per request with nothing carried over (t/unit/users/27).
#
# ONE HOLD AT A TIME, NO NESTING: hold_stores dies when one is already open, because two
# guards released in opening order would leave $HELD set with no guard alive, and a write
# inside an inner hold would leave the outer one stale.
#
# READ-ONLY CONTRACT: while a hold is open, read_settings and read_group_settings hand out the
# held structure itself, not a copy (copying 701 accounts' settings for each of 50 rows
# measured a page at 0.80 s against 0.37 s; the filing has the figures), so a caller must not
# change what they return. The three list actions' rows only read them, and
# t/unit/users/1628 takes a digest of both held structures before and after each action's rows
# and fails if a row changed one. _groups_membership hands out a copy (_held_copy): its member
# lists are small and its callers may push to them (Verify::read_groups hands out fresh lists too).
our $HELD;

sub hold_stores {
    die "hold_stores: a hold of the stores is already open (no nesting)\n" if $HELD;
    $HELD = {};
    return bless {}, 'Lazysite::Auth::Settings::Hold';
}

sub Lazysite::Auth::Settings::Hold::DESTROY { $HELD = undef; return }

# A copy deep enough that nothing done to it reaches the original: hashes and arrays are
# rebuilt, scalars and anything else (the JSON booleans, shared and never edited) are kept.
sub _held_copy {
    my ($v) = @_;
    return $v unless ref $v;
    if ( ref $v eq 'HASH' ) {
        return { map { $_ => _held_copy( $v->{$_} ) } keys %{$v} };
    }
    if ( ref $v eq 'ARRAY' ) {
        return [ map { _held_copy($_) } @{$v} ];
    }
    return $v;
}

# SM212: machine-token (lzs_) lifetime policy. The default is short; an operator
# may set a per-account `token_ttl` up to a hard ceiling, and an account that
# carries one also gets sliding renewal (see touch_credential). One home for the
# numbers, shared by the users tool (issue/rotate/validate) and touch_credential.
our $ACCESS_TOKEN_TTL_DEFAULT = 86_400;         # 24h - default when no token_ttl set
our $TOKEN_TTL_MIN            = 3_600;          # 1h floor for an operator-set TTL
our $TOKEN_TTL_MAX            = 30 * 86_400;    # 30d hard ceiling (OAuth refresh horizon)

# The effective TTL (seconds) for an account's settings hashref: the sysop-set
# token_ttl clamped to the ceiling, else the default. Never returns > the ceiling,
# so even a hand-edited/legacy record cannot mint a longer-lived token.
sub resolve_token_ttl {
    my ($settings) = @_;
    my $ttl = ref $settings eq 'HASH' ? $settings->{token_ttl} : undef;
    return $ACCESS_TOKEN_TTL_DEFAULT
        unless defined $ttl && $ttl =~ /^\d+$/ && $ttl > 0;
    $ttl = $TOKEN_TTL_MAX if $ttl > $TOKEN_TTL_MAX;
    return $ttl;
}

# SM095: the capability bools a group can carry. Channel caps (where you may
# operate) + action caps (what you may do). `ui` (Manager-UI login) converges from
# the per-account flag onto this list in the clean-cut phase.
our @CAP_KEYS = qw(
    ui webdav api mcp
    manage_content write_content manage_nav manage_forms
    manage_themes manage_layouts manage_domains manage_config manage_services
    manage_users analytics audit notifications read_submissions
    delete_submissions approve_accounts
    create_sub_users delegate_sub_user_creation
    manage_data write_data manage_briefs
    run_jobs manage_connectors manage_notifications
    housekeeping purge audit_switch maintenance_access
    publish_copies);

# SM1354 (ruling 155): THE CAPABILITIES NO SEED AND NO TOP-UP GRANTS. A manager
# group is seeded with, and topped up to, every capability but the remote
# channels (SM127, SM645); one listed here it is offered (grantable) and never
# given, so it is held only where an operator granted it. publish_copies lets an
# agent put its own copy of a page over the page, which ruling 155 makes a
# per-site decision, off by default.
our @OFF_BY_DEFAULT = qw(publish_copies);

# SM1369 X2 (H-7): THE LITERAL ABOVE IS WHAT CORE IMPLEMENTS, AND NOTHING MORE.
# A capability an extension owns (`owns.capabilities`, described by its
# `hooks.capability_info`) is added to @CAP_KEYS from the site's extension
# index by Lazysite::Extensions::Hooks::mirror, which every door reaches
# through the reads below (_mirror_declared) and the scripts call outright
# before they derive their own tables. So a capability is grantable where its
# extension is installed, and nowhere else - and never shadows a core name:
# declare_capabilities refuses one, after the index build refused it first.
# Lint 76 reads the index; nothing here runs --describe.
our @CORE_CAP_KEYS = @CAP_KEYS;

sub core_capability_keys { my @k = @CORE_CAP_KEYS; return @k }

my %DECLARED_BY;    # capability => the extension id that declared it

# Add an extension's capabilities to @CAP_KEYS. Returns the problems, as
# sentences (a core name, or one another extension declared); a declaration
# the index build let through and this refuses is skipped, not died on.
sub declare_capabilities {
    my ( $id, $caps ) = @_;
    my @why;
    my %core = map { $_ => 1 } @CORE_CAP_KEYS;
    for my $c ( @{ $caps || [] } ) {
        next unless defined $c && !ref $c && $c =~ /\A[a-z][a-z0-9_]*\z/;
        if ( $core{$c} ) { push @why, "'$c' is a core capability"; next }
        if ( exists $DECLARED_BY{$c} ) {
            push @why, "'$c' is already declared by $DECLARED_BY{$c}" unless $DECLARED_BY{$c} eq $id;
            next;
        }
        push @CAP_KEYS, $c;
        $DECLARED_BY{$c} = $id;
    }
    return @why;
}

sub undeclare_capabilities {
    @CAP_KEYS    = @CORE_CAP_KEYS;
    %DECLARED_BY = ();
    return;
}

# The extension that declared a capability, or undef for a core one.
sub capability_declared_by { return $DECLARED_BY{ $_[0] // '' } }

# The mirror, reached from the reads every door makes: the site is the one
# $AUTH_DIR names, and the index is read once per process (a stat afterwards).
# The LIGHT scope: the capability names and the refusal statuses, which this
# module and the page endpoints need, and never the action tables - a pooled
# processor worker resolves grants and must not carry those (t/lint/269). The
# doors mirror the full scope themselves before they derive their tables.
sub _mirror_declared {
    return unless defined $AUTH_DIR && length $AUTH_DIR;
    ( my $lz = $AUTH_DIR ) =~ s{/auth/?\z}{};
    return if $lz eq $AUTH_DIR;
    require Lazysite::Extensions::Hooks;
    Lazysite::Extensions::Hooks::mirror( $lz, 'light' );
    return;
}

# SM591: the LATERAL grants. Deletion and tidying are the same job wherever they
# happen, and they are the operations a sysop most often reserves to one
# person - so they answer a grant of their own instead of each module's, and
# "may use this module" stops meaning "may destroy inside it".
#
# TWO tiers, and which one an action joins is SM587's copy test - does the
# engine retain a copy? - never a judgement about how alarming the verb sounds:
#
#   housekeeping  a copy survives (data-table-drop mints a safety export)
#   purge         no copy survives (brief-delete, data-safety-export-delete,
#                 backup-delete, artefact backups)
#
# They are INDEPENDENT. `purge` does not imply `housekeeping`; a sysop who
# wants a housekeeper grants both. A tier that silently contained the other
# would be a rule nobody can read off the table.
#
# Self-healing operations (cache-invalidate, the registry sweeps) join neither:
# they rebuild on the next request, so there is nothing to reserve.

# SM447 / ADR 0009: `manage_data` is DECLARED BY THE DATA EXTENSION and mirrored
# here, which is a different thing from being a core capability. SM576 part 1
# adds `manage_briefs` on exactly that pattern - declared by extensions/briefs.pl,
# mirrored here, discovered by t/lint/76 - so briefs stop riding manage_content
# and the right to write another principal's authoring record is grantable on
# its own (SM575 measured what happens when it is not).
#
# The list must be static. caps_for() is consulted on every request through
# every channel, and discovering capabilities by running each extension's
# `--describe` would put ten subprocesses on that path. So the runtime keeps
# this literal and t/lint/76 DISCOVERS the extension declarations and fails if the
# two disagree - which is ADR 0009's "the contract does not exempt an extension
# from the lints, it makes the lints discover the extension's entries", applied
# where it can be applied without a cost the request path cannot pay.
#
# The extension remains the OWNER: it is the one place that says what it owns, and
# a capability appearing here with no extension claiming it, or claimed by two
# extensions, is what the lint refuses. This entry is a mirror, not a second
# owner.

sub _settings_file       { "$AUTH_DIR/user-settings.json" }
sub _group_settings_file { "$AUTH_DIR/groups-settings.json" }
sub groups_file          { "$AUTH_DIR/groups" }
sub users_file           { "$AUTH_DIR/users" }

# SM641: ONE ANSWER TO "is this name an account".
#
# Two surfaces need it and they must not disagree. lazysite-auth.pl asks before
# writing a name into the audit trail's actor column; the manager API asks
# before offering that actor as a link to the Users page. If those two answers
# could differ, the trail would either link something that is not there or
# refuse to link something that is - and the second is worse, because it makes
# a real account look invented.
#
# Names only. The credential half is deliberately not returned: nothing that
# asks this question needs it, and a hash that never leaves this sub cannot be
# logged by accident.
# SM906 T3: the same fourth state as the group stores, for auth_cannot_tell.
our $USERS_UNREADABLE = 0;

sub account_names {
    my $path = users_file();
    # SM778: same guard, same hole in lint 121, and this one is worse - the
    # audit page asks account_names WHICH ACTORS ARE REAL ACCOUNTS, so an
    # unsearchable auth directory silently unlinked every actor in the trail.
    # Configuration is this module's question; absence is the open's.
    return {} unless defined $AUTH_DIR;
    $USERS_UNREADABLE = 0;
    open my $fh, '<:utf8', $path or do {
        $USERS_UNREADABLE = $!{ENOENT} ? 0 : 1;    # errno first: cannot_read clobbers $!
        return ( cannot_read( 'users', $path ) // {} );
    };
    my %names;
    while ( my $line = <$fh> ) {
        chomp $line;
        $line =~ s/^\s+|\s+$//g;
        next if !length $line || $line =~ /^#/;
        my ($u) = split /:/, $line, 2;
        $names{$u} = 1 if defined $u && length $u;
    }
    close $fh;
    return \%names;
}

# SM121 (compound groups): a group may list ANOTHER GROUP among its members, so
# that group's members inherit the parent's capabilities and scope. Given a set
# of group names, return them PLUS every group that (transitively) lists one of
# them as a member. A member is treated as a sub-group only when it is a known
# group name; a cycle terminates via the seen-set. This is the one place the
# group graph is walked; the resolvers below all route through it.
sub _group_closure {
    my (@seed)     = @_;
    my %membership = _groups_membership();
    my $gs         = read_group_settings();

    # SM1140 (slice C of SM1134, ruled: a group's address profile limits only what the
    # group grants): THE ONE PLACE A REQUEST'S GROUPS ARE WALKED. Every gate that
    # asks what a request's groups grant or open (capabilities, operator status,
    # page access, per-file @group entries, domain access) resolves membership here
    # (the processor's module-free copy, _group_closure in lazysite-processor/acl.pm,
    # does the same walk), so a group the visitor's address is refused for is left
    # out in ONE place and every gate agrees. Nothing is read unless some group
    # record carries a list, and nothing at all outside a web request.
    my $blocked = _address_blocked_groups($gs);
    return _group_closure_in( \%membership, $gs, @seed ) unless %$blocked;
    my @left;
    my @in = _group_closure_walk( \%membership, $gs, $blocked, \@left, @seed );
    Lazysite::Auth::AddressScope::note_dropped( $blocked, $AUTH_DIR, @left ) if @left;
    return @in;
}

# { group => [reason, lists] } for the groups the current request's address is
# refused for; {} when none carries a rule.
sub _address_blocked_groups {
    my ($gs) = @_;
    return {} unless grep { ref $gs->{$_} eq 'HASH' && ( $gs->{$_}{addresses} || $gs->{$_}{addresses_deny} ) } keys %{ $gs || {} };
    require Lazysite::Auth::AddressScope;
    return Lazysite::Auth::AddressScope::blocked_groups( $gs, $AUTH_DIR );
}

# The walk itself, against stores the CALLER supplies.
#
# Split out for SM879: the Groups page needs the ancestry of EVERY group at
# once, and _groups_membership is not memoised - it opens and re-parses the
# groups file on each call, so closing each group separately would read that
# file once per group on a page that has already read it. Splitting keeps ONE
# implementation of the walk rather than giving the display its own copy, which
# is how the two would come to disagree about who inherits what.
sub _group_closure_in {
    my ( $membership, $gs, @seed ) = @_;
    return _group_closure_walk( $membership, $gs, {}, undef, @seed );
}

# The walk. $blocked names groups that do not count for this request (SM1140): a
# blocked group is neither a seed nor a parent, and nothing is reached THROUGH it, so
# a group nested under a blocked group does not inherit what the blocked group
# grants, and a blocked group's own parents are not reached by way of it. $left, when
# given, collects the blocked groups the walk actually met, for the audit.
sub _group_closure_walk {
    my ( $membership, $gs, $blocked, $left, @seed ) = @_;
    my %is_group = map { $_ => 1 } ( keys %{$membership}, keys %{ $gs || {} } );
    my %parent;    # sub-group => [ groups that list it as a member ]
    for my $g ( keys %{$membership} ) {
        for my $m ( @{ $membership->{$g} } ) {
            push @{ $parent{$m} }, $g if $is_group{$m} && $m ne $g;
        }
    }
    my %met;
    my %eff = map { $_ => 1 } grep { defined && length && !( $blocked->{$_} && ++$met{$_} ) } @seed;
    my @stack = keys %eff;
    while ( defined( my $g = pop @stack ) ) {
        for my $p ( @{ $parent{$g} || [] } ) {
            next if $eff{$p};
            if ( $blocked->{$p} ) { $met{$p}++; next }
            $eff{$p} = 1;
            push @stack, $p;
        }
    }
    push @{$left}, sort keys %met if $left;
    return keys %eff;
}

# Public: close a set of group names using stores the caller already holds.
sub group_closure_in { return _group_closure_in(@_) }

# The compound-expanded groups a USER belongs to: the groups that list them
# directly, closed upward over sub-group membership.
sub _effective_groups {
    my ($user)     = @_;
    my %membership = _groups_membership();
    my @direct = grep { grep { $_ eq $user } @{ $membership{$_} || [] } } keys %membership;
    return _group_closure(@direct);
}

# Public: the compound-expanded groups a user belongs to (SM121/SM165). The
# domain-access resolver needs the same expanded set the capability resolver uses.
sub effective_groups { return _effective_groups(@_) }

# Public: close a set of GROUP names upward over sub-group membership. Callers
# that already hold group names (the ACL read decision, SM268 01-L1) need the
# same expansion as callers that start from a username.
sub group_closure { return _group_closure(@_) }

# Public: the groups file as group => [ direct members ] (SM1050: groups-list's
# member counts). Read only; the users tool owns the writes.
sub group_members { my %g = _groups_membership(); return \%g }

# SM165: THE shared scope resolver for every enforcement channel (manager cookie,
# control-API token, WebDAV - all route here, directly or via effective_settings).
# A user's effective content-root scopes come from DOMAIN access (each domain's
# allowed_groups + locked_users), then are capped by the sub-user ceiling
# (intersected with every ancestor's own scope up the created_by chain, at
# resolve time so config drift cannot lift the ceiling). Cycle-guarded. Returns
# the scope list; empty = unconfined, a DENY_ALL_SCOPE element = confined to
# nothing.
#
# SM194 (scope emancipation): a sysop may set `scope_independent: 1` on an
# account to genuinely unconfine it from its CREATOR. Management promotion
# (managed_by = none) alone does NOT do this - the walk below follows created_by,
# not managed_by, so a promoted user stays scope-capped by whoever created them
# (the deliberate confinement spine). When the flag is set, the created_by walk
# STOPS at that user: their own domain scope stands, uncapped by ancestors. The
# flag is honoured on the STARTING user only - it is that account's emancipation,
# a distinct operator-audited decision; created_by itself is never rewritten
# (immutable provenance; audit integrity depends on it).
sub resolve_user_scopes {
    my ( $docroot, $user ) = @_;
    require Lazysite::Auth::DomainAccess;
    my $domains = Lazysite::Auth::DomainAccess::read_domains( Lazysite::Paths::lazysite_dir($docroot) . "/lazysite.conf" );
    my ( undef, $req ) = _scopes_whole_and_request( $domains, $user );
    my @scopes = @$req;
    my $all    = read_settings();
    my %seen   = ( defined $user ? ( $user => 1 ) : () );
    my $self   = $all->{ $user // '' } || {};
    my $anc    = $self->{scope_independent} ? undef : $self->{created_by};
    # The ceiling is the creator's reach as GRANTED (SM1134 stack): an ancestor is not
    # the one making this request, so its groups are not judged by this address, and
    # an ancestor losing a group here could only lift the ceiling.
    local $Lazysite::Auth::Settings::ADDRESS_RULES = 0;
    while ( defined $anc && length $anc && !$seen{$anc}++ ) {
        my @as = Lazysite::Auth::DomainAccess::effective_scopes(
            $domains, $anc, [ _effective_groups($anc) ] );
        @scopes = Lazysite::Auth::DomainAccess::intersect_scopes( \@scopes, \@as );
        $anc    = ( $all->{$anc} || {} )->{created_by};
    }
    return @scopes;
}

# SM1140, finished when the slices were stacked (its filing left open:
# "narrow_caps_to_request cuts capabilities only; the dav_scopes the users tool
# reports for a cookie caller are the account's whole"): A DOMAIN A GROUP GRANTS
# FOLLOWS THE GROUP'S ADDRESS LIMIT, AND LOSING IT NEVER WIDENS THE ACCOUNT.
#
# A domain's allowed_groups grants and CONFINES at once (SM165): an account whose
# only domain comes from a group is held to that domain's content root. Leaving the
# group out of the walk drops the domain, and with no allow-entry left the scope
# list is empty - which means UNCONFINED. So from outside the group's addresses the
# account would have reached every domain on the instance. Instead: the request's
# scopes are what the request's groups reach, and when the account is confined by
# what it is granted and nothing of that is left, it is confined to nothing
# (DENY_ALL_SCOPE), never unconfined. The request's set is always within the whole
# (fewer groups reach fewer domains; and since a group can carry a lock, SM1334,
# the request's set is cut to the whole, so a group left out cannot lift one).
#
# Returns ( \@whole, \@request ). Equal, and nothing more read, when no group carries
# an address rule or there is no request.
sub _scopes_whole_and_request {
    my ( $domains, $user ) = @_;
    my @whole = do {
        local $Lazysite::Auth::Settings::ADDRESS_RULES = 0;
        Lazysite::Auth::DomainAccess::effective_scopes( $domains, $user, [ _effective_groups($user) ] );
    };
    return ( \@whole, \@whole ) unless %{ _address_blocked_groups( read_group_settings() ) };
    my @req = Lazysite::Auth::DomainAccess::effective_scopes( $domains, $user, [ _effective_groups($user) ] );
    @req = ( Lazysite::Auth::DomainAccess::DENY_ALL_SCOPE() ) if @whole && !@req;
    # SM1334: a GROUP can pin now (locked_groups), so a group left out of the
    # walk can take a pin away with it, and the request's set would be wider than
    # the whole. It is held inside the whole, so losing a group never widens.
    @req = Lazysite::Auth::DomainAccess::intersect_scopes( \@req, \@whole ) if @whole;
    return ( \@whole, \@req );
}

# SM165: the single domain a user's file browser roots at (host), or '' for
# none/several. '' when the ceiling denies everything.
sub resolve_home_domain {
    my ( $docroot, $user ) = @_;
    require Lazysite::Auth::DomainAccess;
    my $domains = Lazysite::Auth::DomainAccess::read_domains( Lazysite::Paths::lazysite_dir($docroot) . "/lazysite.conf" );
    my $hd = Lazysite::Auth::DomainAccess::effective_home_domain(
        $domains, $user, [ _effective_groups($user) ] );
    my $DA = Lazysite::Auth::DomainAccess::DENY_ALL_SCOPE();
    return ( grep { $_ eq $DA } resolve_user_scopes( $docroot, $user ) ) ? '' : $hd;
}

# Membership map { group => [members] } from the plain groups file.
#
# SM906 T3: the groups file decides capabilities as much as groups-settings.json
# does - nobody is in a group it cannot read - so it records the same fourth
# state, for auth_cannot_tell below. An ABSENT file stays an answer.
our $GROUPS_UNREADABLE = 0;

sub _groups_membership {
    local $_;    # SM420: while(<>) assigns the GLOBAL $_
    my %g;
    my $f = groups_file();
    $GROUPS_UNREADABLE = 0;
    return %{ _held_copy( $HELD->{membership} ) } if $HELD && $HELD->{membership}; # SM1628
    # SM770: the open decides.
    open my $fh, '<:utf8', $f or do {
        $GROUPS_UNREADABLE = $!{ENOENT} ? 0 : 1;    # errno first: cannot_read clobbers $!
        return ( cannot_read( 'groups', $f ) // %g );
    };
    while (<$fh>) {
        chomp; s/^\s+|\s+$//g;
        next if /^#/ || !length;
        my ( $grp, $mem ) = split /:\s*/, $_, 2;
        next unless defined $mem;
        $g{$grp} = [ map { s/^\s+|\s+$//gr } split /,/, $mem ];
    }
    close $fh;
    $HELD->{membership} = _held_copy( \%g ) if $HELD;    # SM1628: a successful read only
    return %g;
}

# SM901: ONE ANSWER TO "is this name a group", beside account_names for the
# same reason - a read list naming `@editors` matches nobody when no group is
# called editors, and the writer that accepts the list is the place to ask.
# Names only.
#
# SM1045: A GROUP EXISTS WHEN EITHER STORE NAMES IT. This read the groups file
# alone, which lists a group only once it has a member, so a group created on
# the Groups page (a record in groups-settings.json) and not yet given anyone
# was "no group with that name" to acl-set - and a read list naming only such
# groups was refused as naming nobody. The union is the definition the rest of
# this module already uses (_group_closure_in's %is_group) and the users tool's
# group-create and group-nest ask; one answer, so a domain's allowed_groups
# check (SM1016) asks this too rather than building its own.
sub group_names {
    return {} unless defined $AUTH_DIR;
    my %g  = _groups_membership();
    my $gs = read_group_settings();
    return { map { $_ => 1 } ( keys %g, keys %{ ref $gs eq 'HASH' ? $gs : {} } ) };
}

# SM1045: the groups that HAVE MEMBERS - the groups file alone. This is NOT
# "which groups exist" (group_names answers that); it is "has this site put
# anyone in a group", which acl-set asks beside account_names to tell a site
# that keeps its own principals from one being provisioned or authenticated by
# an upstream proxy. groups-settings.json cannot answer that: the users tool
# seeds it with the shipped groups on any site it has run on, so a record
# there is no evidence that anyone is in anything.
sub groups_with_members {
    return {} unless defined $AUTH_DIR;
    my %g = _groups_membership();
    return { map { $_ => 1 } keys %g };
}

# SM1046: the groups that list this account BY NAME, sorted - its own groups,
# not the closure. A domain-add naming one of them gives a new domain to a
# group the account is in (ruled 2026-10-12, "Allow, own group only"). A
# parent it inherits through nesting reaches further - its own members and
# every group nested in it - so the narrower reading, membership by name, is
# the one taken.
sub direct_groups {
    my ($user) = @_;
    return () unless defined $AUTH_DIR && defined $user && length $user;
    my %g    = _groups_membership();
    my @mine = sort grep {
        my $grp = $_;
        grep { $_ eq $user } @{ $g{$grp} || [] }
    } keys %g;
    return @mine;
}

# Per-group capabilities + manager flag (read-only here; the users tool owns
# seeding + writes). { group => { manager=>1, <cap>=>1, ... } }.
# ADR 0001: JSON files are read as RAW OCTETS and decoded with decode_json
# (which expects UTF-8 bytes). Reading through a :utf8 layer first hands
# decode_json a character string, which dies on any non-ASCII content (e.g. a
# group description) and silently wiped the whole read to {}.
# SM906: THE FOURTH STATE TRAVELS WITH THE ANSWER, for this store too.
#
# read_group_settings answers {} for an absent store AND for one that exists and
# cannot be opened. Both are "no groups grant anything", so every capability
# resolves to zero - and a caller then reports that as "this account holds no
# capabilities", which is a statement about the account rather than about the
# file. On a new install where the CGI user could not read this one file, that
# presented as four faults at once: an all-dots capability grid, group labels
# falling back to their technical names, the backend cap-/ch- groups offered as
# though assignable, and `account-create` refusing with "Creator 'x' lacks
# create_sub_users permission" about an account that held it. One unreadable
# file, four wrong sentences, and the only true one was in the log.
#
# An ABSENT store stays an answer - a site with no group settings grants nothing
# and that is a fact about the site. Only a store that exists and will not open
# sets this. Same distinction as SM770's, and the same one SM800 carried into the
# users payload as `store_readable`.
#
# SM1024 (ruled 2026-10-12, "fail closed everywhere"): A STORE THAT OPENS AND DOES
# NOT DECODE IS THE SAME UNKNOWN. It used to answer {} with the flag clear - "no
# groups" - and no group granting manager access is the unsecured mode (SM138), so
# a truncated write or a stray comma made every signed-in account a manager and an
# ACL operator, while the render path (_site_grants_manager) already read the same
# file as secured. It now sets the flag exactly as a failed open does, so every
# reader below - site_grants_manager, group_is_assignable, auth_cannot_tell and
# the writers' guard - answers it as it answers an unreadable store.
# $GROUP_SETTINGS_UNDECODABLE says WHICH fault it was, for the sentence only: a
# permission repair does not mend a file that does not parse.
our $GROUP_SETTINGS_UNREADABLE  = 0;
our $GROUP_SETTINGS_UNDECODABLE = 0;
my $_GS_DECODE_WARNED = 0;

sub group_settings_unreadable  { return $GROUP_SETTINGS_UNREADABLE }
sub group_settings_undecodable { return $GROUP_SETTINGS_UNDECODABLE }

sub read_group_settings {
    _mirror_declared();
    my $f = _group_settings_file();
    $GROUP_SETTINGS_UNREADABLE  = 0;
    $GROUP_SETTINGS_UNDECODABLE = 0;
    return $HELD->{group_settings} if $HELD && $HELD->{group_settings};    # SM1628
    # SM770: the open decides.
    open my $fh, '<:raw', $f or do {
        # Read errno BEFORE cannot_read, which reads $! itself.
        $GROUP_SETTINGS_UNREADABLE = $!{ENOENT} ? 0 : 1;
        return ( cannot_read( 'groups-settings.json', $f ) // {} );
    };
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $d = eval { JSON::PP::decode_json( $raw // '' ) };
    if ( ref $d eq 'HASH' ) {
        $HELD->{group_settings} = $d if $HELD;    # SM1628: a successful read only
        return $d;
    }
    $GROUP_SETTINGS_UNREADABLE  = 1;
    $GROUP_SETTINGS_UNDECODABLE = 1;
    # Once per process: one request reads this store several times.
    log_event( 'WARN', 'settings',
        'groups-settings.json does not decode as a JSON object - treating the site as secured '
            . 'and refusing until it is repaired',
        file => 'lazysite/auth/groups-settings.json' )
        unless $_GS_DECODE_WARNED++;
    return {};
}

# THE shared "does any of these groups grant capability $cap?" check - the
# request-context flavour of the resolver, used by the gates that already hold
# the requester's group list (login landing, per-file ACL operator bypass).
# Differs from caps_for, which resolves MEMBERSHIP from the groups file; here
# the caller supplies the groups and only the capability lookup is shared.
# ADR 0001 records this split and the one deliberate local copy (the
# processor's module-free render path).
sub groups_grant_cap {
    my ( $cap, @groups ) = @_;
    return 0 unless @groups;
    my $gs = read_group_settings();
    for my $g ( _group_closure(@groups) ) {    # SM121: compound-expanded
        return 1 if ref $gs->{$g} eq 'HASH' && $gs->{$g}{$cap};
    }
    return 0;
}

# SM1369 X4 (H-1, G-3): DOES THIS GROUP CARRY ANY CAPABILITY, itself or through
# the groups it nests? '' when it carries none, else the sentence saying which
# group does. The test is "any capability" - every key in @CAP_KEYS (the
# declared ones mirrored in by read_group_settings) and the manager flag -
# because the groups-only gates (groups_grant_cap, the ACL operator bypass) read
# capabilities off a request's group NAMES. A store that cannot be read says
# nothing about the group, and unknown is not "carries none". The rule the Odoo
# group map applied to itself since SM1160, made core's: a session an identity
# provider mints holds no such group unless the provider declares that its
# groups grant (Lazysite::Auth::Session).
sub group_carries_capability {
    my ($group) = @_;
    my $gs = read_group_settings();
    return 'its group settings cannot be read' if group_settings_unreadable();
    for my $g ( _group_closure($group) ) {
        my $cfg = $gs->{$g};
        next unless ref $cfg eq 'HASH';
        return $g eq $group
            ? "the group '$group' carries capabilities"
            : "the group '$group' nests '$g', which carries capabilities"
            if $cfg->{manager} || grep { $cfg->{$_} } @CAP_KEYS;
    }
    return '';
}

# SM991 (ruled 2026-10-12, "Operators bypass, others bound"): THE OPERATOR GROUP.
#
# The operator is a member of a group carrying the `manager` flag - the group
# setup-sysop creates and labels "Site operator" (sysops by default). It was
# already the group the engine treats as the site owner's: only `local` may set
# the flag or put anyone in such a group (the SM195 ceiling walks `manager` with
# the capabilities, and no delegate may confer it), the last one cannot be
# deleted or unflagged, and every manager group is topped up with every
# capability. A second flag meaning the same thing would be a second answer to
# one question, so the flag IS the operator group: an existing site keeps its
# operator through an upgrade without a write, because the group setup-sysop
# made already carries it.
#
# Until SM991 the operator was anyone holding `manage_users`; that capability is
# now user and group management and nothing more.
#
# Membership follows the nesting closure (SM121), as capabilities do: a group
# nested inside an operator group makes its members operators too.
sub groups_are_operator {
    my (@groups) = @_;
    return 0 unless @groups;
    my $gs = read_group_settings();
    for my $g ( _group_closure(@groups) ) {
        return 1 if ref $gs->{$g} eq 'HASH' && $gs->{$g}{manager};
    }
    return 0;
}

# SM1140: may this process apply the request's address to group membership? The users
# tool manages the stores (what a group grants, who holds what), not a request, so it
# sets this to 0; every web script leaves it on. Read by Auth::AddressScope.
our $ADDRESS_RULES = 1;

# SM1140: THE SETTINGS A DOOR HOLDS FOR THE CALLER, NARROWED TO THIS REQUEST'S
# ADDRESS. The cookie manager reads the caller's settings from the users tool and an
# OAuth connector's from `partner-caps` (also the tool), and a deployment that names
# LAZYSITE_USERS_TOOL verifies a token there too; the tool answers what the account's
# groups grant, whoever asks from wherever. A group whose address profile refuses this
# request must not count at the door, so the capabilities are cut back to what
# caps_for (which walks the filtered membership) says. It only ever removes: a
# capability the tool did not report stays absent. Nothing to do, and nothing read
# beyond the group store, when no group carries a list.
sub narrow_caps_to_request {
    my ( $s, $user ) = @_;
    return $s unless ref $s eq 'HASH' && defined $user && length $user;
    return $s unless %{ _address_blocked_groups( read_group_settings() ) };
    my $c = caps_for($user);
    my %n = %$s;
    for my $k (@CAP_KEYS) {
        next if $k eq 'ui'; # `ui` here is "interactive login allowed", not the capability
        $n{$k} = JSON::PP::false() if $n{$k} && !$c->{$k};
    }
    $n{manager_ui} = JSON::PP::false() if $n{manager_ui} && !$c->{ui};

    # The domains, likewise (see _scopes_whole_and_request): the tool reported the
    # account's whole reach; when this request's groups reach less, the scopes are
    # cut to what both allow, and a home domain the request no longer reaches is
    # dropped. Only ever narrower: intersect_scopes keeps the tighter of each pair
    # and is deny-all when nothing overlaps.
    if ( exists $s->{dav_scopes} && defined $AUTH_DIR ) {
        require Lazysite::Auth::DomainAccess;
        ( my $lz = $AUTH_DIR ) =~ s{/auth/?\z}{};
        my $domains = Lazysite::Auth::DomainAccess::read_domains("$lz/lazysite.conf");
        my ( $whole, $req ) = _scopes_whole_and_request( $domains, $user );
        if ( join( "\0", sort @$whole ) ne join( "\0", sort @$req ) ) {
            my @had = ref $s->{dav_scopes} eq 'ARRAY' ? @{ $s->{dav_scopes} } : ();
            $n{dav_scopes} = [ Lazysite::Auth::DomainAccess::intersect_scopes( \@had, $req ) ];
            my $hd = Lazysite::Auth::DomainAccess::effective_home_domain( $domains, $user,
                [ _effective_groups($user) ] );
            my $DA = Lazysite::Auth::DomainAccess::DENY_ALL_SCOPE();
            $n{home_domain} = ( length $hd && !grep { $_ eq $DA } @{ $n{dav_scopes} } ) ? $hd : undef;
        }
    }
    return \%n;
}

# SM1135 (SM1128 phase 1, P1-6; ruled 2026-10-17 R1: "page and file access by
# default; capabilities only for groups the operator marks"): WHICH OF A
# REQUEST'S GROUPS MAY GRANT A CAPABILITY.
#
# A trusted proxy sends group names the site never recorded. A page gate and a
# per-file ACL read them as names (file access), and that stays. A CAPABILITY is
# another matter: the directory decides who is in `staff`, and a lazysite group
# that happens to be called `staff` and carries manage_config would hand it to
# every directory member with no one at the site having decided so. So a group
# the proxy named grants its capabilities (and, if it carries the flag, operator
# status) only when its record in groups-settings.json says `directory_grants`,
# which only an operator sets (tools/lazysite-users.pl).
#
# This is the ONE rule every capability gate asks: the manager API's `ui` and
# `manage_content` gates and its per-account capabilities (Manager::Common
# _user_caps), the ACL code's operator test, and the processor's /manager entry
# and admin bar (which hold a module-free copy, lazysite-processor/acl.pm
# _cap_groups, as ADR 0001 records for groups_grant_cap).
#
# Only an identity whose `source` is `proxy` is filtered. A cookie session's
# groups are the account's own, read from the local store by the auth wrapper,
# and `direct` is a caller that set the names itself (a test, a tool): both are
# unchanged. Nesting is read after the filter: a marked group still inherits
# what the groups it is nested in grant, because the operator marked it knowing
# its record and its place in the tree.
sub request_cap_groups {
    my ($ident) = @_;
    return () unless ref $ident eq 'HASH' && ref $ident->{groups} eq 'ARRAY';
    my @g = @{ $ident->{groups} };
    return @g unless ( $ident->{source} // '' ) eq 'proxy';
    return () unless @g;
    my $gs = read_group_settings();
    return grep { ref $gs->{$_} eq 'HASH' && $gs->{$_}{directory_grants} } @g;
}

# The capabilities the request's own groups grant, as { cap => 1 }: the union
# over the nesting closure of request_cap_groups. Empty for a cookie or direct
# identity, whose capabilities come from the account store (caps_for) and are
# not added to here. This is what lets a proxy user who has no local account
# hold a capability through a marked group.
sub request_group_caps {
    my ($ident) = @_;
    return {} unless ref $ident eq 'HASH' && ( $ident->{source} // '' ) eq 'proxy';
    my @g = request_cap_groups($ident);
    return {} unless @g;
    my $gs = read_group_settings();
    my %c;
    for my $g ( _group_closure(@g) ) {
        my $cfg = $gs->{$g};
        next unless ref $cfg eq 'HASH';
        for my $k (@CAP_KEYS) { $c{$k} = 1 if $cfg->{$k} }
    }
    return \%c;
}

# 1 if this ACCOUNT is a member of an operator group (directly or nested).
sub account_is_operator {
    my ($user) = @_;
    return 0 unless defined $user && length $user;
    return groups_are_operator( _effective_groups($user) );
}

# SM1371 (ruling 122): WHICH ROLE AN ACCOUNT HOLDS, AND WHAT IT HOLDS BEYOND IT.
#
# A role is a group: an ASSIGNABLE group the account is a direct member of that
# grants at least one capability (ADR 0003 - capabilities are group-only, and a role is a group-like grant on
# that model, never a second permission system). The account's own
# `role-<account>` group is NOT a role here: it is where a one-account grant is
# kept (partner-create, grant_caps), so what it carries is reported as beyond
# the roles - which is the over-grant the ruling wants an operator to see.
#
# $held is the account's resolved capabilities ({cap => true}); the answer is
#   { roles  => [ { group, label, capabilities => [..] } ],
#     beyond => [ caps held that no role grants ] }
# Each role's capabilities are what it grants through its own nesting closure,
# so a role that draws on a bundle reports the bundle's grants. Account view, not
# request view: no address rule is applied (narrow_caps_to_request is the
# request's question).
sub role_summary {
    my ( $user, $held ) = @_;
    return { roles => [], beyond => [] } unless defined $user && length $user;
    $held = {} unless ref $held eq 'HASH';
    my %membership = _groups_membership();
    my $gs         = read_group_settings();
    my @direct     = sort grep {
        my $g = $_;
        grep { $_ eq $user } @{ $membership{$g} || [] }
    } keys %membership;
    my ( @roles, %by_role );
    for my $g (@direct) {
        next if $g eq "role-$user";
        next unless group_is_assignable( $g, $gs );
        my %c;
        for my $e ( _group_closure_in( \%membership, $gs, $g ) ) {
            my $cfg = $gs->{$e};
            next unless ref $cfg eq 'HASH';
            for my $k (@CAP_KEYS) { $c{$k} = 1 if $cfg->{$k} }
        }
        # A group that grants nothing (an organisational group, a page-access
        # group) is membership, not a role: naming it beside the roles would say
        # it hands something over.
        next unless %c;
        $by_role{$_} = 1 for keys %c;
        my $cfg = ref $gs->{$g} eq 'HASH' ? $gs->{$g} : {};
        push @roles, { group => $g,
            label => ( defined $cfg->{label} && length $cfg->{label} ) ? $cfg->{label} : $g,
            capabilities => [ grep { $c{$_} } @CAP_KEYS ] };
    }
    my @beyond = grep { $held->{$_} && !$by_role{$_} } @CAP_KEYS;
    return { roles => \@roles, beyond => \@beyond };
}

# The operator groups themselves, sorted - for reports (group-reach).
sub operator_groups {
    my $gs = read_group_settings();
    my @g  = sort grep { ref $gs->{$_} eq 'HASH' && $gs->{$_}{manager} } keys %{$gs};
    return @g;
}

# SM279: group_scopes / group_home_domain were REMOVED here.
#
# SM155 put the domain binding on the group; SM165 moved confinement to the
# domain-owned model in 0.7.26 (docs/SECURITY.md records that as an accepted
# decision) and resolve_user_scopes has read Lazysite::Auth::DomainAccess ever
# since. These two resolvers were left behind, exported, and called by nothing -
# so the group `dav_scope` they read was accepted, stored, and enforced nowhere.
#
# Deleted rather than deprecated: a resolver nothing calls is not a compatibility
# surface, it is a second answer to a question that must have exactly one. The
# CLI verb that wrote the field is refused in tools/lazysite-users.pl, and
# lazysite-check reports any stale value still in the store.
#
# Confinement, in one place: resolve_user_scopes -> DomainAccess::effective_scopes
# (the content roots of the domains a user's groups may manage), intersected up
# the created_by chain so a sub-user can never out-reach its creator.

# SM576 part 3: is this group one to give a PERSON, or a backend group that
# exists only to aggregate other groups and capabilities?
#
# Nesting already works and is already the enforcement path (_group_closure
# above); the distinction this answers is the one thing that was missing, and
# it is a distinction about INTENT that no amount of reading the graph can
# recover - "content-write" and "Site editor" have the same shape.
#
# TWO FALLBACKS, both deliberate:
#
#   NO RECORD AT ALL. A group that exists only in the membership file holds no
#   capabilities, so it aggregates nothing and refusing a member would cost an
#   operator something and protect nobody.
#
#   THE FLAG HAS NEVER BEEN SEEN. Until any group in the store carries it, the
#   store predates the flag and every group in it was assignable - because
#   that was the only kind there was. The users tool backfills the store the
#   first time it lists groups, so this fallback is what covers the window
#   before that write, never a permanent second meaning.
sub group_is_assignable {
    my ( $group, $gs ) = @_;
    $gs ||= read_group_settings();

    # A THIRD STATE, and the rest of the SM906 field report. The two fallbacks
    # below both mean "the store does not say", and until now an UNREADABLE store
    # took the first of them: no record, so assignable. That is how the reported
    # host came to offer `cap-content` and `ch-ui` in the Add User dropdown - the
    # backend groups the flag exists to keep out of it - while the store that
    # says they are not assignable sat there unreadable. Unknown is not yes, and
    # the safe direction here is the strict one: a group nobody can read the
    # record of is not a role to hand to a person.
    #
    # Guarded on an EMPTY answer as well as the flag, because a caller may pass a
    # $gs it read earlier or built itself, and a set flag from some other read
    # must not make that caller's groups all unassignable.
    return 0 if !( ref $gs eq 'HASH' && %{$gs} ) && group_settings_unreadable();

    my $cfg = $gs->{$group};
    return 1 unless ref $cfg eq 'HASH' && %{$cfg};
    return 1
        unless grep { ref $gs->{$_} eq 'HASH' && exists $gs->{$_}{assignable} }
        keys %{$gs};
    return $cfg->{assignable} ? 1 : 0;
}

# DA-23: write-temp, lock, rename - once for this file's two JSON stores.
# Both take secure_write_perms at 0660 (SM289: root must not own an auth
# store; SM428: group-writable, because the CLI and the www-data CGI both
# write here), so the shared helper is not picking between two permission
# rules - there is one. Acl's and OAuth's writers stay where they are: they
# use a different output layer, no lock, and OAuth a bare chmod, and folding
# those needs the SM289 question ruled first.
#
# Returns ( 1, '' ) or ( 0, 'open' | 'rename' ). The STAGE is returned rather
# than one boolean because write_settings dies with a different sentence for
# each, and a sysop reads that sentence.
sub _write_json_atomic {
    my ( $file, $ref ) = @_;
    %$HELD = () if $HELD;    # SM1628: a write inside a hold empties it
    my $json = JSON::PP->new->canonical->pretty->encode($ref);
    my $tmp  = "$file.tmp.$$";
    my $_store_umask = Lazysite::Util::store_umask(); # SM1518: a store file is born 0660 at most, whatever the web server's umask
    open my $fh, '>:utf8', $tmp or return ( 0, 'open' );
    flock( $fh, LOCK_EX );
    print {$fh} $json;
    flock( $fh, LOCK_UN );
    close $fh;
    secure_write_perms( $tmp, 0660 );
    return rename( $tmp, $file ) ? ( 1, '' ) : ( 0, 'rename' );
}

# SM1024: YOU MAY NOT OVERWRITE A STORE YOU COULD NOT READ - SM785's rule for
# user-settings.json, carried to this store. Every caller is a read-modify-write
# of the whole map, and the read answers {} for a store that would not open or
# would not decode, so the write would replace every group's capabilities with
# the one being changed. The flag is the last read's; every writer reads first.
# An ABSENT store is readable, so a first write still lands.
sub write_group_settings {
    my ($ref) = @_;
    _mirror_declared();
    if ( group_settings_unreadable() ) {
        my $why = group_settings_undecodable() ? 'does not decode as a JSON object' : 'could not be read';
        log_event( 'WARN', 'settings', "refusing to write group settings over a store that $why",
            file => 'lazysite/auth/groups-settings.json' );
        die "Refusing to overwrite lazysite/auth/groups-settings.json: it $why, so this "
            . "write would replace every group's capabilities with the one being changed. "
            . "Repair the file (`lazysite check` names the fault) and retry.\n";
    }
    my ($ok) = _write_json_atomic( _group_settings_file(), $ref );
    return $ok;
}

# Union of capability bools across every group $user belongs to.
sub _group_caps {
    my ($user) = @_;
    my $gs = read_group_settings();
    my %caps;
    for my $g ( _effective_groups($user) ) {    # SM121: compound-expanded groups
        my $cfg = $gs->{$g} or next;
        for my $k (@CAP_KEYS) { $caps{$k} = 1 if $cfg->{$k} }
    }
    return \%caps;
}

# SM138: is this site SECURED - does any group grant manager access (ui or
# manage_users, or carries the manager flag)? When nothing does, the site is in
# the unsecured/dev mode where any authenticated user is a manager (the fresh
# checkout / dev-server experience). This replaces "is manager_groups set in
# lazysite.conf" as the secured-site signal - the conf key is retired.
#
# SM906 T3: AN UNREADABLE STORE IS NOT AN UNSECURED SITE. read_group_settings
# answers {} for one, and "no group grants manager access" is the unsecured/dev
# mode in which every authenticated user is an operator - so a groups-settings.json
# the web server could not open made every signed-in account an operator of the
# manager API, every login a manager login, and every delegate able to confer any
# capability. Measured before the change: a cookie request for a gated action
# succeeded with the store chmod 000. Unknown is not "nothing is secured"; the
# strict answer is the safe one, and an ABSENT store keeps its meaning.
sub site_grants_manager {
    my $gs = read_group_settings();
    return 1 if !%{$gs} && group_settings_unreadable();
    for my $g ( keys %{$gs} ) {
        my $cfg = $gs->{$g};
        next unless ref $cfg eq 'HASH';
        return 1 if $cfg->{ui} || $cfg->{manage_users} || $cfg->{manager};
    }
    return 0;
}

# THE central capability resolver - every surface (manager UI, control API, MCP,
# and the WebDAV endpoint) consults this and only this. Returns { cap => 0|1 }.
# SM095 clean cut: capabilities come from the account's GROUPS only - the union
# across them, each capability explicit (no per-user grants, no inheritance). The
# interactive-login gate still reads the per-account `ui` flag until phase (c2)
# wires it to the `ui` capability here.
# SM743: the display name for an account, or '' when it has none.
#
# The field was stored, editable and read by NOTHING. `display_name` had one
# reader in the whole tree - the users tool, which is also its only writer - so
# an operator could set it, watch it save, and never see it again. Meanwhile
# the admin bar is written to prefer a display name over the login
# (lazysite-processor.pl, `$vars->{auth_name} || $vars->{auth_user}`) and
# `auth_name` had one producer: the X-Remote-Name header, set by an upstream
# proxy. On a site using lazysite's own auth there was no path between them.
#
# RAW, DELIBERATELY. Escaping happens at the sinks - SM709 escapes where the
# TT stash is built and again at the admin bar, which reads %AUTH_CONTEXT
# directly - so escaping here would double-escape and render `O'Brien` as
# `O&#39;Brien` on the page. The value that travels is the value the operator
# typed.
#
# read_settings is memoised on the settings file's identity, so this is a hash
# lookup on any request that has already resolved capabilities, which every
# authenticated request has.
sub display_name_for {
    my ($user) = @_;
    return '' unless defined $user && length $user;
    my $s = read_settings();
    return '' unless ref $s eq 'HASH' && ref $s->{$user} eq 'HASH';
    my $n = $s->{$user}{display_name};
    return defined $n ? $n : '';
}

# SM778: THE SAME QUESTION FOR A LIST, WHICH IS WHAT EVERY LISTING ASKS.
#
# Reported from familyhq.explore: a site rendering bylines had no route from a
# login to a display name except for its own viewer, so it mirrored the names
# into its own table and the mirror drifted until every byline read as a bare
# login. The engine holds the names and hands back logins without them.
#
# Given the logins a response is about, this returns the names it HAS - and
# only those. A login with no entry is simply absent from the map, which is
# the honest shape: the caller already has the login and renders it, and a
# map that carried `login => login` would make "no name set" indistinguishable
# from "the name happens to equal the login".
#
# `readable` is the fourth state (SM784), passed through from the read: 0 says
# an absent entry means UNKNOWN, not unset, and a surface that cares can say
# so instead of quietly showing a login.
#
# THIS DISCLOSES NOTHING. It answers only for logins the caller supplied, and
# every surface that calls it is already handing that login back in the same
# response. It is not, and must not become, a way to enumerate accounts.
sub display_names_for {
    my (@logins) = @_;
    my $s = read_settings();
    my %names;
    for my $l (@logins) {
        next unless defined $l && length $l;
        next if exists $names{$l};
        next unless ref $s eq 'HASH' && ref $s->{$l} eq 'HASH';
        my $n = $s->{$l}{display_name};
        next unless defined $n && length $n;
        $names{$l} = $n;
    }
    return { names => \%names, readable => settings_readable() };
}

# SM778: THE ONE SHAPE EVERY RESPONSE USES, so the two keys are spelled once.
#
# A `display_names` map beside whatever carries the logins, holding an entry
# ONLY for a login that has a name: a caller that finds no entry renders the
# login exactly as it does today, which is why this can be added to a response
# without changing what any existing consumer sees. A map that carried
# `login => login` would instead make "no name set" indistinguishable from "the
# name happens to equal the login".
#
# `display_names_readable` is the fourth state (SM784) travelling with the
# answer: a missing entry means "no name set" when it is true and "the engine
# could not tell" when it is false. A surface that draws a person's name needs
# the difference - the whole point of the rule is that an unreadable store must
# not be rendered as a fact about the person.
sub display_names_block {
    my (@logins) = @_;
    my $r = display_names_for(@logins);
    return (
        display_names          => $r->{names},
        display_names_readable => ( $r->{readable} ? JSON::PP::true() : JSON::PP::false() ),
    );
}

# SM906 T3 (ruled 2026-09-29): CAN THE ENGINE TELL WHAT AN ACCOUNT MAY DO?
#
# caps_for answers a hash of zeros both for an account that holds nothing and
# for a store the web server could not open, and every surface that read it
# reported the second as the first: whoami said 0 of 29 held, and a gated call
# told an account HOLDING the api capability to ask the operator to grant it.
# The caller on the control API is a program, so "I hold nothing" and "I could
# not read the store" must be different VALUES - a client that cannot branch on
# it reads an unreadable store as a revoked grant.
#
# The four stores that decide what a signed-in account may do: what each group
# grants, who is in which group, the account's own record (disabled, expiry,
# interactive login), and the account list itself - the manager resolves a
# cookie session's grant through it, and an account it cannot find holds nothing. Returns the docroot-relative name of the first one that
# exists and could not be read, or '' when every one of them answered - absent
# included, which is an answer. It OPENS each store rather than trusting a flag a
# previous read left behind (SM770: the open decides), so it is right whichever
# reads the caller happened to make first.
#
# Asked by every door after the caller's identity is established and never
# before: the answer describes the host, and an unauthenticated caller is owed
# nothing about it.
sub auth_cannot_tell {
    return '' unless defined $AUTH_DIR && length $AUTH_DIR;    # no store was named
    read_group_settings();
    return 'lazysite/auth/groups-settings.json' if group_settings_unreadable();
    _groups_membership();
    return 'lazysite/auth/groups' if $GROUPS_UNREADABLE;
    read_settings();
    return 'lazysite/auth/user-settings.json' unless settings_readable();
    account_names();
    return 'lazysite/auth/users' if $USERS_UNREADABLE;
    return '';
}

# The one refusal every door answers with when auth_cannot_tell names a store.
# `cannot-tell` maps to 503 in Manager::Common's %REFUSAL_STATUS: the host cannot
# answer the question right now, and nothing about the request is wrong. The
# sentence is the manager's (starter/manager/users.md) carried into the API, so a
# person reading the log gets the repair without opening the other surface. The
# path is docroot-relative: a filesystem path is not a partner's to see (SM494).
sub cannot_tell_refusal {
    my ($store) = @_;
    # SM906 T3, ruled 2026-10-07 (WORK-PLAN-0153 Q12a): '-' means the USERS store,
    # which is read before the secret is checked - so the caller has proved
    # nothing yet and is told no file name and no repair (a host fault is not a
    # stranger's to map). It is still told the truth that matters to it: this
    # is not a verdict on its credential, so it should not reissue one.
    if ( defined $store && $store eq '-' ) {
        return {
            ok    => 0,
            kind  => 'cannot-tell',
            error => 'Cannot check this credential right now: the site cannot read its '
                . 'account store. This is a fault on the host, not a decision about the '
                . 'credential - do not reissue it; the site operator can see the cause '
                . 'in the site log.',
        };
    }
    # SM1024: the same refusal for a group store that opens and does not decode,
    # with the sentence that fits it - `--fix` repairs modes, not JSON.
    if ( defined $store
        && $store eq 'lazysite/auth/groups-settings.json'
        && group_settings_undecodable() )
    {
        return {
            ok     => 0,
            kind   => 'cannot-tell',
            store  => $store,
            repair => 'lazysite check --docroot <docroot>',
            error  => "Cannot tell what this account may do: $store exists and does not "
                . 'decode as a JSON object. This is a fault in the file on the host, not a '
                . 'decision about this account - its grants may be entirely correct, so do '
                . 'not ask for one. Every signed-in request is refused until the file is '
                . 'repaired: `lazysite check --docroot <docroot>` names it; repair the JSON '
                . 'or restore it from a backup.',
        };
    }
    return {
        ok     => 0,
        kind   => 'cannot-tell',
        store  => $store,
        repair => 'lazysite check --docroot <docroot> --fix',
        error  => "Cannot tell what this account may do: $store exists and is not "
            . 'readable by the web server. This is a file permission fault on the '
            . 'host, not a decision about this account - its grants may be entirely '
            . 'correct, so do not ask for one. `lazysite check --docroot <docroot>` '
            . 'reports the file\'s owner and mode, and `lazysite check --docroot '
            . '<docroot> --fix` repairs it.',
    };
}

sub caps_for {
    my ($user) = @_;
    _mirror_declared();
    my $gc = _group_caps($user);
    my %c  = map { $_ => ( $gc->{$_} ? 1 : 0 ) } @CAP_KEYS;
    return \%c;
}

# JSON object keyed by username. Unparseable content yields defaults (empty)
# plus a WARN, so a corrupt file cannot wedge management.
# SM334: memoised per process, keyed on the file's identity.
#
# This is read on EVERY token verification. touch_credential calls it to decide
# whether the "last used" stamp is stale - a decision that needs the stored
# timestamps - and its comment calls that "one cheap read". It is not cheap: it
# opens, slurps and decode_json's the whole user-settings file, and under the
# FastCGI pool one worker does that for every authenticated request it serves.
#
# Measured across the release line, verify_token_ms drifted 32.7 -> 41.7 ms since
# the 2026-07-02 baseline, and a bisect puts the largest single step (+2.9 ms,
# +8%) between v0.7.24 and v0.7.26 - the window that added this read (SM163).
# The 2x perf tolerance passed it, and every step since.
#
# KEYED ON (mtime, size), NOT TIME. This cache decides who may do what, so a
# stale entry is an access-control answer from the past: a capability revoked
# through the CLI would keep working until the entry expired. Keying on the
# file's identity means a write invalidates it immediately and correctness does
# not depend on a window being short enough.
#
# Same shape as the processor's _peek_md, and per-process rather than global for
# the same reason: under CGI one process is one request and this changes nothing,
# while under FastCGI it removes nearly every read.
# SM778/SM784: THE READ HAS FOUR ANSWERS AND THE HASH CARRIES TWO OF THEM.
#
# `read_settings` returns `{}` for a site that has never set a display name
# and `{}` for a store this process could not open. Every caller that turns
# that into a name gets '' either way, so "no name set" and "the engine could
# not tell" arrive at the page as one sentence - which is the collapse the
# release manager's four-states rule names, and the same one SM768 cost a
# release to find in the connector store.
#
# The hash cannot carry the difference (there is nowhere in `{}` to put it),
# so the READER records it beside the read and `settings_readable()` answers
# it. A file that is simply absent is READABLE: a site with no settings file
# has no display names, and that is an answer, not a failure. Anything else -
# a directory that will not open, a truncated file, unparseable JSON - is
# NOT, and a caller that means to render a name says so rather than showing
# a login as though nobody had ever given it a name.
#
# Errno is read BEFORE cannot_read, which calls getpwuid and clobbers $! -
# the exact ordering bug SM768 shipped.
{
    my %_settings_cache;
    my $_readable = 1;

    sub _settings_cache_clear { %_settings_cache = (); return }

    # 1 the settings are what the store says; 0 the store could not be read,
    # so an absent name is UNKNOWN rather than unset.
    sub settings_readable { return $_readable }

    sub read_settings {
        # SM778: a caller that never set $AUTH_DIR cannot be answered, and
        # asking anyway builds the path "/user-settings.json" out of an undef -
        # which warns onto stdout and, in a --json CLI, into the middle of the
        # document. NOT readable: the store was not established, which is a
        # different thing from being established as empty, and it also stops
        # write_settings from writing to a path made of nothing.
        unless ( defined $AUTH_DIR && length $AUTH_DIR ) {
            $_readable = 0;
            return {};
        }
        my $file = _settings_file();

        # SM770: the stat below serves the CACHE KEY and nothing else. It used
        # to double as an absence guard, so a store this process could not
        # search read as "no accounts" - which for a capability lookup means
        # "holds nothing", the exact shape SM760 cost a release to find.
        if ( $HELD && $HELD->{settings} ) {    # SM1628
            $_readable = 1;                    # only a successful read is ever held
            return $HELD->{settings};
        }
        my @st  = stat $file;
        my $key = @st ? "$file:$st[9]:$st[7]" : '';
        if ( length $key && exists $_settings_cache{$key} ) {
            $_readable = 1;    # only a successful read is ever cached
            $HELD->{settings} = $_settings_cache{$key} if $HELD;
            return $_settings_cache{$key};
        }
        # Raw octets for decode_json - same convention as read_group_settings
        # (ADR 0001); a non-ASCII email/comment used to kill the whole read.
        # SM770: through cannot_read, which names the file, the error AND the
        # unix user - the fact that turns "Permission denied" into an
        # instruction - and stays silent when the file is simply absent.
        open my $fh, '<:raw', $file or do {
            $_readable = $!{ENOENT} ? 1 : 0;    # errno first: cannot_read clobbers $!
            cannot_read( 'user-settings.json', $file );
            return {};
        };
        my $raw = do { local $/; <$fh> };
        close $fh;
        my $data = eval { JSON::PP::decode_json( $raw // '{}' ) };
        if ( !$data || ref $data ne 'HASH' ) {
            $_readable = 0;    # the file is there and says nothing we can use
            log_event( 'WARN', 'settings', 'user-settings.json unparseable; using defaults' );
            return {};
        }
        $_readable = 1;
        $HELD->{settings} = $data if $HELD; # SM1628: held for the list, young file or not

        # One entry per (file, mtime, size). The map is bounded by how many distinct
        # versions of one file a single process sees, which is one in practice and a
        # handful in a long-lived worker that outlives several writes.
        # DO NOT CACHE A FILE THAT WAS JUST WRITTEN. mtime is one-second granular, so
        # a write landing in the same second as this read - with the same size, which
        # a capability flip like "ui":1 -> "ui":0 produces exactly - would carry an
        # identical key and serve the superseded settings. This is an access-control
        # answer, so that window is not acceptable even though it is narrow. A file
        # younger than a second is read fresh every time until it settles.
        if ( length $key && @st && $st[9] < time() - 1 ) {
            %_settings_cache = () if keys %_settings_cache > 8;
            $_settings_cache{$key} = $data;
        }
        return $data;
    }
}

# Single writer; write-temp-then-rename. Group-writable (0660) so the CLI and a
# www-data CGI both manage it.
# SM785: YOU MAY NOT OVERWRITE A STORE YOU COULD NOT READ.
#
# Every writer here is a read-modify-write: read the whole settings hash,
# change one account's entry, write the whole hash back. read_settings answers
# `{}` for a store it could not open - so the modify step built a hash
# containing ONE account and the write step made that true, destroying every
# other account's display name, comment, email, expiry, token TTL and start
# page. A rename needs no permission on the target file, only on the
# directory, so an unreadable store was not even a barrier.
#
# Found while building SM778: a test that made the store unreadable got back
# an EMPTY name map with `readable: 1`, because the failing read had been
# followed by touch_credential rewriting the file from `{}` - the store was
# genuinely empty by the time the second read succeeded. Token verification
# stamps "last used" on every call, so this fired on an ordinary API request.
#
# This is the release manager's four-states rule (SM784) at its most
# expensive: `{}` meaning "could not tell" was handed to a writer that read it
# as "there is nothing here", and the writer made the wrong answer true. The
# reader cannot fix it alone - it has nowhere in `{}` to put the difference -
# so the WRITER asks whether the read that produced its argument succeeded.
#
# Refusing is safe in both directions: a store that is simply ABSENT reads as
# readable (ENOENT is an ordinary state), so a first write still lands.
sub write_settings {
    my ($data) = @_;
    my $file = _settings_file();
    unless ( settings_readable() ) {
        log_event( 'WARN', 'settings',
            'refusing to write user settings over a store that could not be read',
            file => $file );
        die "Refusing to overwrite $file: it could not be read, so this write "
            . "would replace every account's settings with the one being changed. "
            . "Fix the permissions on the file (and its directory) and retry.\n";
    }
    my ( $ok, $stage ) = _write_json_atomic( $file, $data );
    unless ($ok) {
        die "Cannot write $file: $!\n" if $stage eq 'open';
        die "Cannot rename settings file into place: $!\n";
    }

    # SM334: this process must not answer from a cache it has just superseded.
    # The (mtime,size) key handles another process's write; this handles our own,
    # which is the case where a capability change and the next authorisation are
    # milliseconds apart.
    _settings_cache_clear();
}

# Exclusive lock held until the returned handle goes out of scope (the caller's
# function returns) or the process exits - serialises single-use redemption so
# the same secret cannot be consumed twice. Undef if it cannot be taken.
#
# Ruling 206 (item 3 of the 0.16.9 fault survey): undef is a REFUSAL. The lock
# used to fail open - its callers ran the mutation unlocked - so a single-use
# secret (a reset link, an invitation) could be redeemed twice and two writers
# could lose each other's update. The caller refuses with consume_lock_refusal.
# The lock file itself is created on first use, so its absence is no fault; one
# that cannot be opened for writing, or locked, is.
sub _consume_lock {
    my $path = "$AUTH_DIR/.consume.lock";
    my $_store_umask = Lazysite::Util::store_umask(); # SM1518: a store file is born 0660 at most, whatever the web server's umask
    open my $lk, '>', $path or do {
        log_event( 'WARN', 'auth',
            "cannot open the auth store lock ($!) - every account change and single-use "
                . 'secret is refused until it is repaired (`' . Lazysite::Util::check_command($AUTH_DIR) . '` names it)',
            file => 'lazysite/auth/.consume.lock' );
        return undef;
    };
    # T-115 (ruling 215): the store's own mode, set rather than left to the
    # umask. Best effort: a lock another account made is that account's to set.
    chmod 0660, $path if ( ( stat $lk )[2] & 07777 ) != 0660;
    flock( $lk, LOCK_EX ) or do {
        log_event( 'WARN', 'auth', "cannot lock the auth store lock ($!)",
            file => 'lazysite/auth/.consume.lock' );
        close $lk;
        return undef;
    };
    return $lk;
}

# The cannot-tell refusal for a mutation whose store lock could not be taken.
sub consume_lock_refusal {
    return {
        ok     => 0,
        kind   => 'cannot-tell',
        store  => 'lazysite/auth/.consume.lock',
        repair => 'lazysite check --docroot <docroot> --fix',
        error  => 'Cannot change the account store safely: lazysite/auth/.consume.lock '
            . 'cannot be opened or locked, so this change could race another or redeem a '
            . 'single-use link twice. This is a fault on the host, not a decision about this '
            . 'request. Nothing was changed. `lazysite check --docroot <docroot>` names the '
            . 'fault; repair it from the command line.',
    };
}

# SM163: record that an account's machine credential was USED - so the Sessions &
# Keys view shows an active key as in-use with a recent time, not "not used yet".
# Called from EVERY credential path (control-API token verify, WebDAV Basic auth,
# MCP verify), not just the connector, since a key is typically used over api/dav
# and never touched the connector. THROTTLED: writes at most once per window
# (default 300s), so a key hammering DAV does not rewrite user-settings.json per
# request - one cheap read, a write only when the stamp is stale. Best-effort:
# any failure is swallowed (never block a request to record telemetry).
our $TOUCH_WINDOW = 300;

sub touch_credential {
    my ( $user, $now ) = @_;
    return 0 unless defined $user && length $user;
    $now ||= time();
    my $ok = eval {
        my $all  = read_settings();
        my $u    = $all->{$user}        || {};
        my $last = $u->{cred_used_at}   || 0;
        my $iss  = $u->{cred_issued_at} || 0;

        # Write when never used since the current issuance, or the last stamp is
        # older than the throttle window (keeps "last used" reasonably current).
        return 0 if $last >= $iss && ( $now - $last ) < $TOUCH_WINDOW;

        $all->{$user}{cred_used_at} = $now;

        # SM212: sliding renewal. An account the operator gave a token_ttl is a
        # managed long-lived credential - renew its expiry on use, so an in-use
        # token never lapses and only genuine inactivity (a full token_ttl) does.
        # Piggybacks this already-throttled write (at most one slide per window).
        # Guards: only a live token (expiry present and not yet past); never a
        # default-TTL token (no token_ttl -> unchanged 24h-from-issuance posture);
        # never shorten; never resurrect an expired one.
        if ( $u->{token_ttl}
            && $u->{token_expires_at}
            && $u->{token_expires_at} > $now )
        {
            my $slid = $now + resolve_token_ttl($u);
            $all->{$user}{token_expires_at} = $slid
                if $slid > $u->{token_expires_at};
        }

        write_settings($all);
        1;
    };
    return $ok ? 1 : 0;
}

1;
