package Lazysite::Manager::Data;

# SM447: the manager/control-API surface over the site's data tables.
#
# A THIN WRAPPER, DELIBERATELY. Every question it answers is answered by
# Lazysite::Data::Tables, which is the single implementation the MCP tools and
# the page bindings also call. What this module adds is the surface's own
# concerns and nothing else: the docroot the request is bound to, and the
# shape a control-API response takes.
#
# Anything reasoned about here that is not surface-shaped is in the wrong file.
# Two surfaces each doing "a little bit of the logic" is how they come to
# disagree about the same question, which is SM353 and SM442 and the reason
# t/lint/57 exists.
#
# THE SCHEMA IS NOT APPLIED ON READ. A read that quietly migrated would make
# every listing a potential writer, and the one surface that reads most is the
# page binding - which holds a handle that cannot write, on purpose. Applying
# the schema is its own action, and an operator asks for it.

use strict;
use warnings;
use Exporter 'import';
use Lazysite::Util             qw(log_event);
use Lazysite::Manager::Extensions ();
use Lazysite::Data::Tables
    qw(list_tables load_table read_rows apply_schema
    insert_row update_row delete_row descriptor_dir rebuild_table export_all_rows
    import_rows drop_table);
use Lazysite::Data::Descriptor qw(load_descriptor);
use Lazysite::Data::Connect    ();
use Lazysite::Data::Access     ();
use Lazysite::Data::Owned      ();
use Lazysite::Data::Value      ();                    # SM1355: a switch's value
use Lazysite::Auth::Acl qw(load_acls save_acls acls_write_refusal _acl_norm _to_list
    _acl_allows _is_operator);
use Lazysite::Paths ();
use File::Path ();
use JSON::PP   ();

our @EXPORT_OK = qw(row_write_refusal groups_for
    action_table_acl_get action_table_acl_set
    action_table_acl_remove
    action_data_tables action_data_table action_data_rows
    action_data_migrate action_data_row_save action_data_row_delete
    action_data_table_save action_data_rebuild action_data_export
    action_data_import action_data_table_source action_data_migrate_plan
    action_data_table_drop action_data_safety_exports
    action_data_safety_export_delete action_data_safety_export_read
    action_data_safety_export_restore
    action_data_row_switch action_data_row_changes action_data_row_undo
    action_data_wizards action_data_wizard action_data_wizard_save action_data_wizard_run
    action_data_table_refresh);

our $DOCROOT;    # set by the caller (manager-api or the CLI)

# SM593: the caller's own dav_scopes, set by whichever surface is answering.
# EMPTY MEANS UNCONFINED, which is the sysop - never "no domains". The CLI
# and the processor's render path leave it empty and are unaffected.
our @CALLER_SCOPES;

# SM648: THE THIRD STATE. Empty @CALLER_SCOPES meant two opposite things - "no
# confinement applies" for the CLI and the render path, and "confined to
# nothing" for a grant with no domain access - and the second was reading every
# table on the instance because it presented as the first.
#
# Flipping the default was never available: failing closed on empty would have
# confined the CLI and the render path too, and a render path that reaches no
# table serves a page with its data missing, on every site rather than only
# multi-domain ones. That is very likely why packages could fail closed under
# SM578 and tables could not - packages have no render path and no CLI reading
# them through the same predicate.
#
# So the fix is a flag, not a different default. Set by the two surfaces that
# serve a principal whose scopes were RESOLVED; the CLI, the render path and a
# cookie operator (who skips resolution entirely, by !_operator()) leave it
# alone and stay unconfined, which they genuinely are rather than accidentally.
our $CALLER_CONFINED //= 0; ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)
our $auth_user //= ''; ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration) # SM468: the actor for schema-history rows; set by each surface

# SM469: OFF MEANS OFF, on this path too.
#
# ADR 0009's first clause is that every dispatch path consults the enabled
# state. SM409 built that gate and it covers extension SCRIPT execution - the
# `extension-action` path. These actions dispatch straight into this module and
# never went near it, so disabling the data extension changed nothing about them.
#
# An extension owning control-API actions is a new shape; before this one there was
# no such path for the gate to miss. Which is why the lint matters more than
# these three lines: t/lint/77 asserts the property for any future extension that
# owns a capability, because the next one would reintroduce this silently.
#
# READS ARE GATED TOO. A disabled extension executing nothing is the whole rule,
# and a read is execution - it opens the store and runs a query. "Disabled but
# still answering" is the state SM409 exists to remove.
sub _gate {
    local $Lazysite::Manager::Extensions::DOCROOT = $DOCROOT;
    return undef if Lazysite::Manager::Extensions::extension_enabled('extensions/data.pl');
    return { ok => 0,
        error => 'The data extension is disabled. An operator can enable it on '
            . 'the Extensions page.' };
}

# ---------------------------------------------------------------------------
# SM687: a table's access rule, reachable.
#
# A table's access IS an ACL - Lazysite::Data::Access keys it
# `lazysite/db/tables/<table>` and `may_read` consults it through the shared
# `_acl_allows`. The obvious way to read and write it was the generic acl-get /
# acl-set, and that NEVER WORKED: those verbs run `is_blocked_path`, which
# refuses everything under `lazysite/` outside two carve-outs, so every call
# came back "Path is blocked". The rule was enforced and unreachable at the same
# time - the enforcement side reads the store directly and never consults the
# blocklist.
#
# The blocklist is right and stays. It guards the generic FILE EDITOR from the
# management tree, and a descriptor is exactly the sort of file it should keep
# out of reach: writing one through the file editor would bypass the data
# extension's own gates, including SM682's authority check on `writable_by`.
#
# So the fix is a verb that knows it is addressing a TABLE, not a path. The key
# is synthesised from a validated table name through Data::Access::acl_key -
# the same function the enforcement side calls - so the surface that sets the
# rule and the surface that applies it cannot key it differently.
#
# WHAT IS PORTED FROM THE FILE WRITER, AND WHAT IS NOT.
#   Ported:     the owner rule (only the owner may change an existing rule,
#               operators excepted), the read-any-rule split (SM464), and
#               owner assignment.
#   Not ported: `draft`, which is a property of a published section and means
#               nothing for a table; the private-store move, because there is
#               no file content to move - a table's rows live in the database
#               and moving them is SM611's problem, not this verb's; and path
#               validation, because the caller supplies a name, not a path.

# A table name is one opaque segment. Same shape SM657 requires of a brief's
# `table`, and for the same reason: it becomes part of a key, and a name
# carrying a slash would put the rule somewhere the name does not describe.
sub _acl_table_key {
    my ($table) = @_;
    return ( undef, { ok => 0, error => 'table name required' } )
        unless defined $table && length $table;
    return ( undef, { ok => 0, error => 'invalid table name' } )
        unless $table =~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/;
    return ( Lazysite::Data::Access::acl_key($table), undef );
}

sub action_table_acl_get {
    my ( $table, $user ) = @_;
    if ( my $off = _gate() ) { return $off }
    my ( $key, $err ) = _acl_table_key($table);
    return $err if $err;
    # SM976 R4: a table's rule is that table's, reached as the table is.
    if ( my $no = _outside_scope($table) ) { return $no }

    my $a = load_acls()->{ _acl_norm($key) };

    # SM464: reading a rule is the audit half - manage_users, a sysop, or a
    # token carrying manage_users may read ANY rule. Changing one stays
    # owner-only. Same split as a file's rule, deliberately.
    unless ( Lazysite::Manager::Files::may_read_any_rule() ) {
        return { ok => 0, error => 'Not the owner of this rule' }
            if $a && ( $a->{owner} // '' ) ne ( $user // '' );
    }
    return { ok => 1, table => $table, path => $key, acl => $a };
}

sub action_table_acl_set {
    my ( $table, $user, %o ) = @_;
    if ( my $off = _gate() ) { return $off }
    my ( $key, $err ) = _acl_table_key($table);
    return $err if $err;
    # SM976 R4: a table's rule is that table's, reached as the table is.
    if ( my $no = _outside_scope($table) ) { return $no }

    # Ruling 206: never a rule written over a broken store - the {} it reads as
    # would also make every table look ruleless, so anyone could create one.
    if ( my $no = acls_write_refusal() ) { return $no }
    my $acls     = load_acls();
    my $norm     = _acl_norm($key);
    my $existing = $acls->{$norm};

    unless ( _is_operator() ) {
        if ($existing) {
            return { ok => 0, error => 'Only the owner may change who can read this table' }
                unless ( $existing->{owner} // '' ) eq ( $user // '' );
        }
        else {
            # Creating the FIRST rule on a table. The file writer asks for write
            # access to the file; the equivalent here is authority over the
            # table, and reaching this verb at all requires manage_data.
            return { ok => 0, error => 'You cannot set who can read this table' }
                unless defined $user && length $user;
        }
    }

    my $owner =
        $existing                                                     ? $existing->{owner}
        : ( _is_operator() && defined $o{owner} && length $o{owner} ) ? $o{owner}
        :                                                               $user;

    my %rec = ( owner => $owner );
    my $rl  = _to_list( $o{read} );  $rec{read}  = $rl if defined $rl;
    my $wl  = _to_list( $o{write} ); $rec{write} = $wl if defined $wl;

    $acls->{$norm} = \%rec;
    save_acls($acls);
    log_event( 'INFO', 'table-acl-set', 'table access rule set',
        table => $table, user => $user );
    return { ok => 1, table => $table, path => $key, acl => \%rec };
}

sub action_table_acl_remove {
    my ( $table, $user ) = @_;
    if ( my $off = _gate() ) { return $off }
    my ( $key, $err ) = _acl_table_key($table);
    return $err if $err;
    # SM976 R4: a table's rule is that table's, reached as the table is.
    if ( my $no = _outside_scope($table) ) { return $no }

    # Ruling 206: a broken store reads as {}, which is not "no rule to remove".
    if ( my $no = acls_write_refusal() ) { return $no }
    my $acls     = load_acls();
    my $norm     = _acl_norm($key);
    my $existing = $acls->{$norm};
    return { ok => 1, table => $table, path => $key, removed => 0 }
        unless $existing;

    unless ( _is_operator() ) {
        return { ok => 0, error => 'Only the owner may change who can read this table' }
            unless ( $existing->{owner} // '' ) eq ( $user // '' );
    }

    delete $acls->{$norm};
    save_acls($acls);
    log_event( 'INFO', 'table-acl-remove', 'table access rule cleared',
        table => $table, user => $user );
    return { ok => 1, table => $table, path => $key, removed => 1 };
}

sub _need_table {
    my ($table) = @_;
    return { ok => 0, error => 'table name required' }
        unless defined $table && length $table;
    return undef;
}

# Every action over a named table asks the same two questions in the same
# order - is the extension on, and was a table named - and answers with the same
# two refusals. Written out twelve times before this; one name now.
sub _table_action {
    my ($table) = @_;
    return _gate() // _need_table($table) // _outside_scope($table);
}

# SM593: WHICH DOMAINS THIS CALLER MAY REACH, derived from its grant.
#
# `manage_data` is an INSTANCE capability and a table's ACL path carries no
# domain component, so on a multi-domain instance one client's grant reached
# every other client's tables - and the table NAMES are their own disclosure,
# which is why an unpublished table is invisible to a visitor in the first
# place.
#
# SM976 R4 (ruled 2026-10-09, "Use the shared rule"): the answer is
# Lazysite::Manager::Common::caller_may_reach_domain, as it is for every other
# action addressed by a host. This surface kept a rule of its own (SM593/SM648):
# a grant reached a domain's tables when its scope and the domain's content root
# overlapped IN EITHER DIRECTION, a domain serving the primary's content was
# nobody's, and a cookie manager bound to no domain was confined to none. Under
# the shared rule a scope reaches a domain whose root lies INSIDE it; a domain
# with no root of its own, and the primary, are reached by an unbound grant (R3);
# and an unbound cookie manager is unconfined (R2, decided where the surface sets
# $CALLER_CONFINED). Every confined caller here is a resolved grant, so it is
# asked as one - `scopes => [...]`, as MCP and WebDAV ask.
sub _reaches_domain {
    my ($host) = @_;
    require Lazysite::Manager::Common;
    no warnings 'once';    ## no critic (ProhibitNoWarnings)
    local $Lazysite::Manager::Common::DOCROOT = $Lazysite::Manager::Common::DOCROOT // $DOCROOT;
    return Lazysite::Manager::Common::caller_may_reach_domain(
        scopes => [@CALLER_SCOPES], host => $host ) ? 1 : 0;
}

# The configured hosts this caller binds a table to, for the refusal's list.
sub _caller_domains {
    require Lazysite::Manager::Common;
    no warnings 'once';    ## no critic (ProhibitNoWarnings)
    local $Lazysite::Manager::Common::DOCROOT = $Lazysite::Manager::Common::DOCROOT // $DOCROOT;
    return grep { $_ ne '(default)' }
        Lazysite::Manager::Common::reachable_domains( scopes => [@CALLER_SCOPES] );
}

# May this caller act on this table at all?
#
# A table that names no domain behaves EXACTLY as it did before this existed.
# That is deliberate and is the whole migration story: an instance carrying
# live tables upgrades to this release and nothing changes for them, and a
# table becomes confined the moment somebody writes `domain:` on it. The
# alternative - unscoped means nobody's - would have emptied every existing
# table out from under its own application on upgrade day.
sub _table_domain {
    my ($table) = @_;
    my $d = Lazysite::Data::Tables::load_table( $DOCROOT, $table );
    return '' unless ref $d eq 'HASH' && $d->{ok};
    my $dom = $d->{domain};
    return ( defined $dom && !ref $dom ) ? $dom : '';
}

sub _may_reach {
    my ($table) = @_;
    # SM648: a caller whose scopes were resolved is CONFINED, even when the
    # resolution came back empty - that is "no domains", not "no confinement".
    # SM659: the unconfined caller here is the SYSOP (or the CLI / render path),
    # never "the operator" - which meant both and so meant neither.
    return 1 unless $CALLER_CONFINED || @CALLER_SCOPES;
    my $dom = _table_domain($table);
    return 1 unless length $dom;    # unscoped - as it always was
    return _reaches_domain($dom);    # SM976 R4: the shared rule
}

# THE REFUSAL IS THE ONE A MISSING TABLE GETS, word for word and kind for kind.
# A caller that could tell "not yours" from "no such table" would learn the
# names of the tables it may not reach, which is the disclosure this exists to
# stop - the filing's own point, since an unpublished table is hidden from a
# visitor precisely so its name cannot be guessed.
sub _outside_scope {
    my ($table) = @_;
    return undef if _may_reach($table);
    return { ok => 0, error => "no table '$table' is declared",
        table => $table, kind => 'no_such_table' };
}

# SM470: the table NAME is a filename under a reserved root, so it is
# validated here rather than trusted. The refusal, or undef.
sub _valid_table_name {
    my ($table) = @_;
    return undef if $table =~ /\A[a-z][a-z0-9_]*\z/;
    return { ok => 0, error => "'$table' must be lower-case letters, digits "
            . 'and underscores, starting with a letter', field => 'table' };
}

# Is the stored table behind its descriptor? Derived, per D2 - the database
# IS the state - and derived the same way wherever the question is asked.
sub _schema_pending {
    my ( $dbh, $table ) = @_;
    return 1 unless $dbh;
    require Lazysite::Data::Schema;
    my $obs = eval { Lazysite::Data::Schema::observed_schema( $dbh, $table ) };
    return ( $obs && $obs->{exists} ) ? 0 : 1;
}

# SM679: how many rows, for the listing.
#
# A count is the first thing anybody wants from a list of tables - which of
# these has anything in it, which is the big one, did the import land - and the
# listing could not answer it.
#
# UNKNOWN IS NOT ZERO. A table whose schema has not been applied yet, or whose
# query fails, returns undef and the listing omits the field. Reporting 0 for a
# table nobody could count would be a confident wrong answer, and "empty" and
# "could not tell" are different things to an operator deciding whether an
# import worked.
#
# Counted in the pass that already opened the handle and read the descriptor,
# not in a second loop over the tables.
sub _row_count {
    my ( $dbh, $desc, $pending ) = @_;
    return undef unless $dbh && !$pending && ref $desc eq 'HASH';
    # SQLite::count_sql, not a hand-built statement: it owns identifier quoting
    # for a table name, and writing `SELECT COUNT(*) FROM $table` here would be
    # a second place that has to get that right.
    my $n = eval {
        require Lazysite::Data::SQLite;
        my ($sql) = Lazysite::Data::SQLite::count_sql($desc);
        my $q = $dbh->prepare($sql);
        $q->execute;
        my ($c) = $q->fetchrow_array;
        $c;
    };
    return ( defined $n ) ? $n + 0 : undef;
}

# SM677: the descriptor, for the audit decision only. A thin named wrapper so
# the manager API asks a question rather than reaching into this module's
# internals - and so the audit path has one obvious place to look when somebody
# asks why a row write was or was not recorded.
sub load_table_for_audit {
    my ($table) = @_;
    return undef unless defined $table && length $table;
    return eval { load_table( $DOCROOT, $table ) };
}

# SM682 FOLLOW-UP (round 2, measured on 0.11.5): THE ALLOW-LIST DECISION, IN
# ONE PLACE, BECAUSE IT WAS IN ONLY ONE OF TWO.
#
# `writable_by` was enforced in lazysite-data.pl - the app-user data endpoint -
# and NOT on the control-API `data-row-save`, which carried the capability gate
# (manage_data OR write_data) and nothing else. The edge agent measured the
# consequence with a write_data-only partner token: it wrote a table naming a
# group it was not in, a table with an explicitly empty list, and a table with
# no list at all. Three cases that must refuse, all wrote.
#
# That makes write_data an instance-wide table write on that surface, which is
# exactly the grant it exists to avoid - the comment in lazysite-data.pl says so
# in those words, on the branch that was never reached.
#
# SM578 is the standing warning and it applies verbatim: four package verbs each
# carried their own copy of one rule and two were missed. So the rule lives HERE
# and both surfaces ask it, rather than each holding its own copy of a table
# that must agree.
#
#   manage_data + empty list -> writes (historic behaviour, unchanged)
#   manage_data + named list -> writes only if named (narrowing)
#   write_data  + empty list -> REFUSED (an allow-list naming nobody is closed)
#   write_data  + named list -> writes only if named
# The account's REAL groups, for a write-authority decision.
#
# Wrapped here rather than called from the dispatch branch because t/lint/77
# reads each extension-owned action's branch and requires every module it names to
# consult the extension's enabled state. Naming Lazysite::Auth::Acl there pulled a
# core module into that set - correctly refused, since Acl has no business
# knowing about the data extension. The dependency belongs on this side of the
# boundary.
#
# Resolved from the ACCOUNT, not from X-Remote-Groups: that header is the stale
# source (SM268 - ask the store first), and a write-authority decision must not
# be answerable by a header the account no longer justifies.
sub groups_for {
    my ($user) = @_;
    return [] unless defined $user && length $user;
    require Lazysite::Auth::Acl;
    return [ Lazysite::Auth::Acl::groups_for_user($user) ];
}

# Whether a table carries an access rule at all. Keyed through the same
# function the enforcement side uses, so a listing cannot disagree with the
# panel about whether a rule is there.
sub _table_has_acl {
    my ($table) = @_;
    return 0 unless defined $table && length $table;
    my $key = Lazysite::Data::Access::acl_key($table);
    my $a   = eval { load_acls()->{ _acl_norm($key) } };
    return 0 unless ref $a eq 'HASH';

    # An owner, or a named principal. An entry holding neither is not a rule
    # governing anything - and SM635's three states apply here too: no rule at
    # all and a rule naming nobody must not read the same.
    return 1 if length( $a->{owner} // '' );
    return 1 if ref $a->{read} eq 'ARRAY'  && @{ $a->{read} };
    return 1 if ref $a->{write} eq 'ARRAY' && @{ $a->{write} };
    return 0;
}

# SM982 (ruled 2026-10-11, "Table ACLs bind it + row filter"): A TABLE'S OWN
# RULE BINDS WHOEVER IS NOT THE OPERATOR, a manage_data holder included.
#
# Reported from a members' area: a member holding manage_data changed rows in
# tables whose write rule did not list them, and read a table its read rule
# excluded, through the control API. Every action here answered `as =>
# 'operator'` for any manage_data holder - "the capability gate already ran" -
# and the table's write list was asked by nobody at all. manage_data says a
# caller may work with tables; the table's rule says WHICH rows-holder may read
# or change them, as a file's rule does for a file (SM979). The two compose.
#
# The OPERATOR is unaffected (the ruling's words): _is_operator - `local`, an
# unsecured site, a cookie session holding manage_users. A token never is. A
# broken acls.json is the exception: it refuses everyone (ruling 206).
# Groups are the account's own, resolved from the store (groups_for), as
# row_write_refusal resolves them. A table with no rule, and no site-wide rule
# that reaches it, refuses nobody - the ACL store's meaning everywhere.
#
# $mode is 'read' (the rows leave) or 'write' (rows are added, changed or
# removed). Returns a refusal, or undef.
sub table_rule_refusal {
    my ( $table, $mode, %o ) = @_;
    no warnings 'once';
    local $Lazysite::Auth::Acl::DOCROOT = $DOCROOT;    # the data endpoint sets no other

    # Ruling 206: a broken acls.json refuses everyone, the operator included.
    my $verb = $mode eq 'read' ? 'read' : 'change';
    my $fault = Lazysite::Auth::Acl::acls_fault_refusal("$verb the rows of table '$table'");
    return $fault if $fault;
    return undef  if _is_operator();
    my $user = exists $o{user} ? $o{user} : $auth_user;
    $user = '' unless defined $user;
    my $groups = ref $o{groups} eq 'ARRAY' ? $o{groups} : groups_for($user);
    local @Lazysite::Auth::Acl::user_groups = @{$groups};
    return undef
        if _acl_allows( Lazysite::Data::Access::acl_key($table), $mode,
        ( length $user ? $user : undef ) );
    return {
        ok    => 0,
        kind  => 'forbidden',
        table => $table,
        error => "table '$table': its access rule does not let this account "
            . ( $mode eq 'read' ? 'read its rows' : 'change its rows' )
            . ' - manage_data does not override a table\'s own rule. The rule\'s '
            . 'owner can add this account or its group with data-table-acl-set.',
    };
}

sub row_write_refusal {
    my ( $table, $caps, $groups ) = @_;
    $caps   = {} unless ref $caps eq 'HASH';
    $groups = [] unless ref $groups eq 'ARRAY';

    my $d = eval { load_table( $DOCROOT, $table ) };
    my $wb
        = ( ref $d eq 'HASH' && $d->{ok} && ref $d->{writable_by} eq 'ARRAY' )
        ? $d->{writable_by}
        : [];

    my %in    = map { $_ => 1 } @{$groups};
    my $named = ( @{$wb} && grep { $in{$_} } @{$wb} ) ? 1 : 0;

    # WHOSE RULE IS THIS? The allow-list is a property of the `write_data`
    # GRANT, so it binds a caller who holds write_data and does not hold
    # manage_data. A caller holding NEITHER reached this action by some other
    # authorisation - the trusted-header path, where _user_caps returns an
    # empty set because there is no account to read - and inventing a
    # restriction for them would refuse callers this rule was never about.
    #
    # My first version tested `!$caps->{manage_data}` alone and did exactly
    # that: three integration suites failed because a trusted-header caller
    # with an empty capability hash was refused as though it were a
    # write_data-only partner.
    if ( !$caps->{manage_data} && $caps->{write_data} ) {
        return undef if $named;
        return {
            ok    => 0,
            kind  => 'forbidden',
            error => @{$wb}
            ? ( "table '$table' is writable by: "
                    . join( ', ', @{$wb} )
                    . ' - this account is in none of them' )
            : ( "table '$table' names no writable_by groups, so a write_data "
                    . 'grant reaches no rows in it. A sysop can add your group '
                    . "to the table's writable_by." ),
        };
    }

    return undef unless @{$wb} && !$named;
    return {
        ok    => 0,
        kind  => 'forbidden',
        error => "table '$table' is writable by: "
            . join( ', ', @{$wb} )
            . ' - this account is in none of them',
    };
}

# SM1052 (inbox 2026-10-12, P-6), ruled 2026-10-12, "Import respects
# writable_by, Owner bypass on import":
#
#   (b) A BULK LOAD IS A ROW WRITE, so data-import asks row_write_refusal as a
#       row save does: an account the table's writable_by names may import;
#       one it does not name is refused, manage_data or not. A partner loading a
#       table that has writable_by is added to it - the descriptor is never
#       cleared for the load and restored after.
#   (c) THE TABLE'S OWNER may import past writable_by. A table has an owner
#       where it has an access rule (data-table-acl-set): the `owner` of that
#       rule, the account that set the first one or the one the operator named
#       (action_table_acl_set). The descriptor records no creator, so a table
#       with no access rule has no owner and nobody bypasses.
#
# Returns the refusal, or undef.
sub import_write_refusal {
    my ( $table, $caps, $user ) = @_;
    my $no    = row_write_refusal( $table, $caps, groups_for($user) ) or return undef;
    my $owner = table_owner($table);
    return undef if defined $owner && length $owner && defined $user && $owner eq $user;
    return { %$no,
        error => $no->{error} . '. An import is made by an account the table\'s writable_by '
            . 'names, or by the table\'s owner (the owner of its access rule, '
            . 'data-table-acl-set); add your group to writable_by to load it.' };
}

# SM1052: the owner of a table's access rule, or undef when it has none.
sub table_owner {
    my ($table) = @_;
    return undef unless defined $table && $table =~ /\A[a-z][a-z0-9_]{0,63}\z/;
    require Lazysite::Data::Access;
    my $rec = load_acls()->{ _acl_norm( Lazysite::Data::Access::acl_key($table) ) };
    return ref $rec eq 'HASH' ? $rec->{owner} : undef;
}

# SM682: the two halves of "did this save change who may write the rows".
#
# Compared as a normalised STRING rather than as a list, so a reorder is not a
# change - an author moving a name up the list has not altered who may write,
# and refusing that would teach people the check is noise.
sub _wb_key {
    my ($list) = @_;
    return '' unless ref $list eq 'ARRAY';
    return join ',', sort grep { defined && length } @{$list};
}

# What the STORED descriptor says today. undef when there is no such table yet,
# which makes a first save unconstrained - there is nothing to widen.
sub writable_by_of {
    my ($table) = @_;
    return undef unless defined $table && length $table;
    my $d = eval { load_table( $DOCROOT, $table ) };
    return undef unless ref $d eq 'HASH' && $d->{ok};
    return _wb_key( $d->{writable_by} );
}

# What the INCOMING descriptor text says. Parsed with the SAME loader the save
# itself uses - YAML::PP->load_string - so this cannot disagree with what gets
# stored. A hand-rolled scan of the YAML could, and any difference between the
# two readings would be a way past the check.
#
# undef when the text is absent or unparseable: there is then no change to
# assess, and the save's own parser will reject it a moment later with a better
# message than this could give.
sub writable_by_in {
    my ($text) = @_;
    return undef unless defined $text && length $text;
    return undef unless eval { require YAML::PP; 1 };
    my $raw = eval { YAML::PP->new->load_string($text) };
    return undef unless ref $raw eq 'HASH';
    return _wb_key( $raw->{writable_by} );
}

# The tables this site declares, with the title each descriptor carries.
#
# Reports a table whose descriptor is BROKEN rather than omitting it. An
# author who has just mis-typed a descriptor is the most likely reader of this
# list, and a silently shorter list is the least useful thing it could do.
sub action_data_tables {
    if ( my $off = _gate() ) { return $off }
    my @out;
    # WHETHER IT IS PUBLISHED, AND WHETHER IT EXISTS YET, both travel with the
    # listing (DM-1). An operator looking at a list of tables has exactly two
    # questions about each one - can anybody see it, and is it real yet - and
    # answering them per-table would mean a request per row.
    #
    # Both are DERIVED rather than remembered: `public` off the descriptor,
    # existence off the database, per D2. The database is the state.
    my $dbh = Lazysite::Data::Connect::read_handle($DOCROOT);
    for my $name ( @{ list_tables($DOCROOT) } ) {
        # SM593: a confined caller is not told the names of another domain's
        # tables. Filtered rather than refused, because a listing that refused
        # would still say how many there are.
        next unless _may_reach($name);
        my $d = load_table( $DOCROOT, $name );
        unless ( $d->{ok} ) {
            push @out, { table => $name, ok => 0, error => $d->{error} };
            next;
        }

        my $pending = _schema_pending( $dbh, $name );
        my $rows    = _row_count( $dbh, $d->{desc} // $d, $pending );

        push @out,
            { table => $name,
            title => $d->{title},
            # SM679: absent rather than 0 when it could not be counted.
            ( defined $rows ? ( row_count => $rows ) : () ),
            # SM593 follow-up: part-way through the migration, "which of my
            # tables are bound, and to what" was answerable only by fetching
            # every descriptor's source one at a time.
            ( length( $d->{domain} // '' ) ? ( domain => $d->{domain} ) : () ),
            public => ( $d->{public} ? JSON::PP::true : JSON::PP::false ),

            # SM678 remainder: DOES THIS TABLE HAVE AN ACCESS RULE?
            #
            # The rule was settable and invisible until SM687 gave it a panel,
            # and the panel answers only once opened - so an operator with a
            # dozen tables opened a dozen panels to learn which were governed.
            # SM635 made the same argument for a protected file row: say it
            # where the operator is looking.
            #
            # A BOOLEAN, not the rule. Who may read a table is the rule's own
            # business and reading it is gated on manage_content; whether one
            # EXISTS is what a listing needs to answer, and it discloses
            # nothing a manage_data holder could not learn by opening the
            # panel they can already open.
            has_acl => ( _table_has_acl($name) ? JSON::PP::true : JSON::PP::false ),
            ( $pending ? ( pending_schema => JSON::PP::true ) : () ),
            ok => 1,
            };
    }
    return { ok => 1, tables => \@out };
}

# One table's declared shape, as the manager and an agent both need it: the
# fields, their types, and what is required.
sub action_data_table {
    my ($table) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};
    # SM489 (minor): the SAME two facts the listing carries. data-tables said
    # public and pending_schema per table and data-table said neither, so the
    # reply for a published and an unpublished table was identical - and
    # data-table is what somebody inspecting ONE table reaches for when asking
    # why a page is empty. Derived the same way, per D2.
    my $pending =
        _schema_pending( Lazysite::Data::Connect::read_handle($DOCROOT), $table );
    return {
        # SM468: the shape's own history - who changed it, when, and what
        # happened - read from the store table that travels with the data.
        history =>
            Lazysite::Data::Tables::schema_history( $DOCROOT, $table ),
        ok         => 1,
        table      => $d->{table},
        title      => $d->{title},
        key        => $d->{key},
        auto_key   => $d->{auto_key},
        fields     => $d->{fields},
        indexes    => $d->{indexes},
        timestamps => $d->{timestamps},
        public     => ( $d->{public} ? JSON::PP::true : JSON::PP::false ),
        ( length( $d->{domain} // '' ) ? ( domain => $d->{domain} )           : () ),
        ( defined $d->{availability} ? ( availability => $d->{availability} ) : () ), # SM1355
        row_history_days => _history_days($d), # ruling 170: the table's own, or the default
        ( $pending                   ? ( pending_schema => JSON::PP::true )        : () ),
        ( @{ _provenance_notes($d) } ? ( notes          => _provenance_notes($d) ) : () ),
        ( $d->{source}               ? ( source => source_state($d) ) : () ),    # SM1364
    };
}

# SM1364: A SOURCED TABLE'S SOURCE, AND HOW OLD ITS ROWS ARE.
#
# The age is read from the schedule's own run record (schedule-runs.json): the
# entry the descriptor names last delivered at `last_ok`, which a failed refresh
# does not move - so a table whose source has been down since Tuesday says
# Tuesday. `read_only` is the mapped columns, the ones every door refuses.
sub source_state {
    my ($d) = @_;
    my $s = $d->{source};
    require Lazysite::Daemon::Jobs;
    my $run = Lazysite::Daemon::Jobs::schedule_run_record( $DOCROOT, $s->{schedule} );
    my %out = (
        connector => $s->{connector},
        schedule  => $s->{schedule},
        map       => $s->{map},
        read_only => [ sort keys %{ $s->{map} } ],
        ( defined $s->{rows} ? ( rows => $s->{rows} ) : () ),
    );
    if ( !defined $run ) {
        $out{age_note} = 'the schedule run record cannot be read, so the age of these rows is unknown - see the event log';
        return \%out;
    }
    if ( defined $run->{last_ok} ) {
        $out{refreshed_at} = 0 + $run->{last_ok};
        $out{age_seconds}  = time - $run->{last_ok};
    }
    else {
        $out{age_note} = 'never refreshed: the schedule entry has not delivered yet';
    }
    $out{last_attempt} = 0 + $run->{last_run} if defined $run->{last_run};
    $out{outcome}      = $run->{outcome}      if defined $run->{outcome};
    my $why = $run->{reason} // $run->{refusal_reason};
    $out{reason} = $why if defined $why && ( $run->{outcome} // '' ) ne 'ok';
    return \%out;
}

# SM1364: REFRESH A SOURCED TABLE NOW - the schedule entry's own call, made on
# demand. It sends the entry's fixed fields through the table's source
# connector, as the person asking (mode `authenticated`: the connector's callers
# groups or manage_connectors decide, as for connector-call), and the answer
# reaches the table by the one path the schedule's answer takes
# (Connectors::call -> _keep_answer -> Tables::refresh_from_answer). The outcome
# is recorded against the entry, so the table's age counts from either.
#
# A refresh that fails changes nothing: the rows are the last good copy, and the
# answer says why and how old they are.
sub action_data_table_refresh {
    my ( $table, %ctx ) = @_;
    if ( my $bad = _table_action($table) )                 { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};
    my $s = $d->{source};
    return { ok => 0, kind => 'validation', rule => 'source', table => $table,
        error => "table '$table' names no source - only a table with `source:` is refreshed" }
        unless ref $s eq 'HASH';

    require Lazysite::Handlers;
    require Lazysite::Manager::Connectors;
    require Lazysite::Daemon::Jobs;
    no warnings 'once';
    local $Lazysite::Handlers::DOCROOT            = $DOCROOT;
    local $Lazysite::Manager::Connectors::DOCROOT = $DOCROOT;

    my $all = Lazysite::Manager::Connectors::connectors();
    my $c   = ref $all eq 'HASH' ? $all->{ $s->{connector} } : undef;
    return { ok => 0, table => $table, error => "table '$table' is refreshed from connector "
            . "'$s->{connector}', which is not configured - add it on the Connectors page" }
        unless $c;
    # Ruling 191: no answer_table check - the descriptor's source.connector is the
    # one link, and Connectors::call refreshes every table that names it.

    # The entry's fixed fields, so the on-demand call asks the source what the
    # scheduled one asks. An entry that is not in the schedule sends none.
    my $sched   = Lazysite::Handlers::read_schedule();
    my ($entry) = grep { ( $_->{id} // '' ) eq $s->{schedule} } @{ $sched || [] };
    my $r       = Lazysite::Manager::Connectors::call( $s->{connector},
        { %{ ( $entry && ref $entry->{payload} eq 'HASH' ) ? $entry->{payload} : {} } },
        mode    => 'authenticated',
        caps    => $ctx{caps}   // {},
        groups  => $ctx{groups} // [],
        actor   => $auth_user,
        trigger => "refresh:$table" );
    my $recorded = ( $r->{state} // '' ) eq 'refused' ? 1
        :   Lazysite::Daemon::Jobs::record_schedule_run( $DOCROOT, $s->{schedule}, $r->{ok}, $r->{error} );
    log_event( ( $r->{ok} ? 'INFO' : 'WARN' ), $table,
        ( $r->{ok} ? 'data table refreshed from its source' : 'data table refresh failed' ),
        connector => $s->{connector}, ( $r->{ok} ? () : ( why => $r->{error} // $r->{state} ) ) );
    my $kept = ref $r->{refreshed} eq 'HASH' && ref $r->{refreshed}{$table} eq 'HASH' ? $r->{refreshed}{$table} : {};
    return {
        ok        => ( $r->{ok} ? 1 : 0 ),
        table     => $table,
        connector => $s->{connector},
        state     => $r->{state},
        ( defined $r->{call_id} ? ( call_id => $r->{call_id} ) : () ),
        ( $r->{ok}
            ? ( inserts => $kept->{inserts} // 0, updates => $kept->{updates} // 0, removes => $kept->{removes} // 0,
                removed => $kept->{removed} || [] )
            : ( error => ( $r->{error} // 'the refresh failed' ) . ' - the table keeps its last good rows' ) ),
        source => source_state($d),
        ( $recorded ? () : ( age_note => 'this refresh could not be written to the schedule run record, '
                    . 'so the age shown does not count it - see the event log' ) ),
    };
}

# SM777 (the field's remaining question): a text field named like a stamp,
# on a table without the extension's stamps, is whatever the writer says it is.
# The author had no signal that "added_at" was decoration. This is the
# signal - on the descriptor's own reply, never a refusal.
sub _provenance_notes {
    my ($d) = @_;
    return [] if $d->{timestamps};
    # SM780: and the who - a text field named *_by is the same decoration.
    my @at = sort grep { /_(?:at|by)\z/ && ( $d->{fields}{$_}{type} // '' ) =~ /\A(?:text|datetime)\z/ } keys %{ $d->{fields} || {} };
    return [] unless @at;
    # The columns are NAMED FROM THE LIST, not typed out: a message that names
    # four of five after the set grows is a message that is wrong about the
    # feature it is recommending.
    return [ sprintf(
            "%s %s written by the caller and can be any value: nothing stamps %s. For a time and an author the extension stamps and no writer can forge, set timestamps: true (%s).",
            join( ', ', map { "'$_'" } @at ), ( @at > 1 ? 'are' : 'is' ), ( @at > 1 ? 'them' : 'it' ),
            join( ', ', Lazysite::Data::Owned::stamp_columns() ) ) ];
}

# DM-5: the descriptor's SOURCE, for an editor. data-table returns the parsed
# shape, which is right for an agent and wrong for a person editing a file -
# their comments, their key order and their spacing are part of what they
# wrote, and a round trip through the parser would throw all three away.
sub action_data_table_source {
    my ($table) = @_;
    if ( my $bad = _table_action($table) )     { return $bad }
    if ( my $bad = _valid_table_name($table) ) { return $bad }
    my $dir = descriptor_dir($DOCROOT);
    my ($file) = grep { -f $_ } ( "$dir/$table.yaml", "$dir/$table.yml" );
    return { ok => 0, error => "no table '$table' is declared",
        kind => 'no_such_table' }
        unless $file;
    open my $fh, '<:utf8', $file or return { ok => 0,
        error => "table '$table': the descriptor cannot be read" };
    my $text = do { local $/; <$fh> };
    close $fh;
    return { ok => 1, table => $table, descriptor => $text };
}

# SM470: WRITE A TABLE DESCRIPTOR. Without this there is no way to create one.
#
# The descriptor lives at lazysite/db/tables/<name>.yaml, and `lazysite` is a
# RESERVED ROOT: the manager's content paths refuse it, and WebDAV allows only
# lazysite/layouts/ ("the rest of lazysite/ is protected"). So before this, a
# table could be declared only by somebody with shell access to the docroot -
# which is nobody the feature is for.
#
# THE RESERVED ROOT IS NOT THE PROBLEM AND IS NOT LOOSENED. lazysite/ holds the
# account store, the session secret and the ACLs; the guard that keeps a
# generic write channel out of it is doing exactly its job. What was missing is
# a NAMED door: one action, capability-gated, that writes one kind of file to
# one place.
#
# IT VALIDATES BEFORE IT WRITES, which is the part a generic file write could
# never have given. A descriptor that does not load is refused with the
# loader's own reason - the field, the rule, the value - rather than being
# stored and failing later at first use, when the author has moved on and the
# error surfaces as "the table does not work".
sub action_data_table_save {
    my ( $table, $yaml ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }

    # The NAME is the filename, so it is validated here rather than trusted -
    # this is the one place a caller chooses a path under a reserved root.
    if ( my $bad = _valid_table_name($table) ) { return $bad }
    return { ok => 0, error => 'descriptor text required' }
        unless defined $yaml && length $yaml;

    # SM472: the same on the WRITE path, and this is the one the field met.
    unless ( eval { require YAML::PP; 1 } ) {
        return { ok => 0, kind => 'missing_module', module => 'YAML::PP',
            error => 'the YAML::PP module is not installed, so a descriptor '
                . 'cannot be read. Install it (Debian: libyaml-pp-perl) and '
                . 'try again.' };
    }
    my $raw = eval { YAML::PP->new->load_string($yaml) };
    return { ok => 0, kind => 'descriptor',
        error => "the descriptor is not valid YAML - $@" }
        if $@ || !defined $raw;

    # The SAME loader the render path uses. A descriptor accepted here and
    # refused at read time would be the worst of both.
    my $d = load_descriptor( $table, $raw );
    return $d unless $d->{ok};

    # SM593 follow-up: A DOMAIN IS CHECKED AGAINST THE ONES THIS INSTANCE
    # SERVES, at save time.
    #
    # The migration asks a sysop to hand-write `domain:` onto every table
    # that names none - a hostname typed by a person, once per descriptor. The
    # parser validates the SHAPE of that string and nothing checked the value,
    # so `shop.exmaple.com` stored with ok:true and produced a table bound to a
    # domain that does not exist: reachable by no confined grant, and
    # indistinguishable from a table that is fine. `domain-add` already checks
    # what it is given; a descriptor naming a domain deserves the same.
    #
    # The refusal NAMES the configured hosts, because the whole failure is a
    # typo and the answer to a typo is the correct spelling.
    if ( length( $d->{domain} // '' ) ) {
        require Lazysite::Manager::Domains;
        # `used only once` otherwise: this file sets that package's docroot and
        # never reads it, which is exactly the shape the warning exists to
        # catch and exactly what is intended here.
        no warnings 'once';    ## no critic (ProhibitNoWarnings)
        local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
        my $dl    = eval { Lazysite::Manager::Domains::domains_list() } || {};
        my @hosts = grep { length }
            map { lc( $_->{host} // '' ) } @{ $dl->{domains} || [] };
        unless ( grep { $_ eq lc( $d->{domain} ) } @hosts ) {
            return { ok => 0, kind => 'descriptor', field => 'domain',
                error => "domain '$d->{domain}' is not a domain this instance "
                    . 'serves'
                    . ( @hosts ? ' - configured: ' . join( ', ', sort @hosts ) : '' ) };
        }

        # SM976: AND IT MUST BE ONE OF THE CALLER'S. A caller confined to one
        # domain created a table bound to another domain, and re-bound its own
        # table to another, by naming it here - a write into another domain's
        # data, which the rule that a confined caller reaches only its own
        # domains forbids. The test is the one every table action already makes
        # of an existing table (_may_reach), applied to the domain being named.
        # SM976 R4: the shared rule, so a table is bound only where the caller
        # reaches by every other action too.
        if ( ( $CALLER_CONFINED || @CALLER_SCOPES ) && !_reaches_domain( $d->{domain} ) ) {
            my @mine = _caller_domains();
            return { ok => 0, kind => 'forbidden', field => 'domain',
                error => "domain '$d->{domain}' is not one of yours: a caller confined to "
                    . 'its own domains binds a table only to one of them'
                    . ( @mine ? ' - ' . join( ', ', sort @mine ) : ', and it reaches none' ) . '.' };
        }
    }

    my $dir = descriptor_dir($DOCROOT);
    unless ( -d $dir ) {
        eval { File::Path::make_path($dir); 1 }
            or return { ok => 0,
            error => "could not create $dir - check that lazysite/ is "
                . 'writable by the site' };
    }

    # Written through a temp file and renamed, checked at every step. The
    # SM404 shape: a print or close that fails must not leave a truncated
    # descriptor renamed over a good one - and a torn descriptor is worse than
    # most, because the table it describes still holds rows.
    my $path = "$dir/$table.yaml";
    my $tmp  = "$path.$$";
    open my $fh, '>:utf8', $tmp
        or return { ok => 0, error => "could not write $path: $!" };
    my $ok = print {$fh} $yaml;
    $ok = 0 unless close $fh;
    unless ($ok) {
        unlink $tmp;
        return { ok => 0, error => "could not write $path (disk full?)" };
    }
    unless ( rename $tmp, $path ) {
        unlink $tmp;
        return { ok => 0, error => "could not replace $path: $!" };
    }

    log_event( 'INFO', $table, 'data descriptor saved' );

    # Deliberately NOT migrated here. Writing a descriptor and changing the
    # stored table are two decisions, and the second can be refused in part -
    # an operator needs to see what the migration would do before it happens.
    #
    # BUT WHETHER ONE IS NEEDED IS DERIVED, not asserted. This was a hardcoded
    # `1`, so every descriptor save reported "migration required" whether or
    # not the stored table already matched - and SM476 made that visible,
    # because PUBLISHING a table is a descriptor save that changes no field at
    # all. Being told to run a migration to change a privacy setting puts a
    # destructive-change confirmation in front of an operator for no reason,
    # and an operator who is told that every time stops reading it.
    #
    # Derived the same way D2 derives schema state: the database IS the state,
    # so plan_migration answers by looking rather than by remembering.
    my $needed = 1;
    my $dbh    = Lazysite::Data::Connect::read_handle($DOCROOT);
    if ($dbh) {
        require Lazysite::Data::Schema;
        my $plan = Lazysite::Data::Schema::plan_migration( $d, $dbh );
        $needed = ( $plan->{ok}
                && !@{ $plan->{create}   // [] }
                && !@{ $plan->{additive} // [] }
                && !@{ $plan->{blocked}  // [] } ) ? 0 : 1;
    }

    return { ok => 1, table => $table, title => $d->{title},
        fields => $d->{fields}, migrate_required => $needed };
}

sub action_data_rows {
    my ( $table, %opt ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    # SM982: the table's read rule first - manage_data does not override it.
    if ( my $no = table_rule_refusal( $table, 'read' ) ) { return $no }
    # `as => 'operator'`: the manage_data gate (_gate) and the table's own
    # rule have both answered, so the SM476 read check would be asking a
    # question that is already answered.
    # n919 (SM1361): the paging contract. `limit` was always here (200 by
    # default, 1000 at most) with `offset` and the table's `total`; a call with
    # neither limit nor cursor is answered exactly as before. Sending `limit` or
    # `cursor` is a paged call: limit 1 to 500, and next_cursor when rows remain.
    # `offset` is kept (the manager's pager sends it) and is the same position
    # the cursor carries, so the two are not combined.
    my ( $cursor, $limit, $offset ) = delete @opt{qw(cursor limit offset)};
    require Lazysite::Paging;
    my ( $pg, $refused ) = Lazysite::Paging::request( 'rows', $limit, $cursor );
    return $refused if $refused;
    unless ($pg) {
        return read_rows( $DOCROOT, $table, as => 'operator', %opt,
            ( defined $limit  ? ( limit  => $limit )  : () ),
            ( defined $offset ? ( offset => $offset ) : () ) );
    }
    my $has_offset = defined $offset && length $offset;
    return { ok => 0, kind => 'invalid', field => 'cursor',
        error => 'send a cursor or an offset, not both: the cursor is the position the last reply reached.' }
        if $has_offset && defined $cursor && length $cursor;
    if ($has_offset) {
        return { ok => 0, kind => 'invalid', field => 'offset',
            error => "offset must be a whole number of rows to skip, not '$offset'." }
            unless $offset =~ /\A[0-9]{1,9}\z/;
        $pg->{offset} = 0 + $offset;
    }
    my $r = read_rows( $DOCROOT, $table, as => 'operator', %opt,
        limit => $pg->{limit}, offset => $pg->{offset} );
    return $r unless $r->{ok} && ref $r->{rows} eq 'ARRAY';
    my $x = Lazysite::Paging::extra( $pg, scalar @{ $r->{rows} }, $r->{total} );
    return { %$r, %$x };
}

# DM-5: what a migration WOULD do, with nothing done. The same plan_migration
# apply_schema runs, so the preview and the action cannot disagree - and the
# UI can show "this will add a column and refuse a type change" before an
# operator commits to either.
sub action_data_migrate_plan {
    my ($table) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};

    my $dbh = Lazysite::Data::Connect::read_handle($DOCROOT);
    return { ok => 1, table => $table, create => 1, additive => [],
        blocked => [], note => 'no store yet - the migration creates it' }
        unless $dbh;

    require Lazysite::Data::Schema;
    my $plan = Lazysite::Data::Schema::plan_migration( $d, $dbh );
    return $plan unless $plan->{ok};

    # A plan that has blocked steps is a rebuild in waiting. Ask the rebuild
    # pre-flight too, so the operator sees SM487's data checks - "2 rows have
    # no when" - at the moment they are deciding, not after confirming.
    my $rebuild;
    if ( @{ $plan->{blocked} || [] } ) {
        $rebuild = eval { Lazysite::Data::Schema::plan_rebuild( $d, $dbh ) };
    }
    return {
        ok       => 1,
        table    => $table,
        create   => ( @{ $plan->{create}                     || [] } ? 1 : 0 ),
        additive => [ map { $_->{why} } @{ $plan->{additive} || [] } ],
        blocked  => $plan->{blocked} || [],
        ( $rebuild && $rebuild->{ok}
            ? ( rebuild => { lost => $rebuild->{lost} || [],
                    data_blocked => $rebuild->{blocked} || [] } )
            : () ),
    };
}

# Bring the store into line with the descriptor, as far as is safe.
#
# Returns `blocked` as well as `applied`, and the caller must show both: the
# blocked list is the sysop's account of why their column is not there yet,
# and dropping it would leave them believing the migration succeeded.
sub action_data_migrate {
    my ($table) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    my $r = apply_schema( $DOCROOT, $table, actor => $auth_user );
    log_event( 'INFO', $table, 'data schema applied',
        applied => scalar @{ $r->{applied} || [] },
        blocked => scalar @{ $r->{blocked} || [] } )
        if $r->{ok};
    return $r;
}

# DP-5: perform a change apply_schema refuses, once it is confirmed by name.
#
# A SEPARATE ACTION rather than a flag on data-migrate, deliberately. Migrating
# is a routine act an agent performs after editing a descriptor; rewriting a
# table is not, and giving them one name would mean the routine call carried
# the dangerous capability every time it was made.
sub action_data_rebuild {
    my ( $table, $confirm_lost ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no = table_rule_refusal( $table, 'write' ) ) { return $no } # SM982: rewrites every row
    my $r = rebuild_table( $DOCROOT, $table, actor => $auth_user,
        confirm_lost => ( ref $confirm_lost eq 'ARRAY' ? $confirm_lost : [] ) );
    log_event( 'INFO', $table, 'data table rebuilt',
        lost => join( ',', @{ $r->{lost} || [] } ) )
        if $r->{ok};
    return $r;
}

# One entry point for insert AND update, because the caller knows which it
# means by whether it has a key - and a surface that has to choose between two
# action names for "save this row" will eventually choose wrong.
# SM857: WHO IS ASKING, in the shape Tables spells it.
#
# 'operator' for a caller holding manage_data, { user => login } for one whose
# grant is write_data. The distinction is the same one row_write_refusal already
# draws, and it is drawn here so the two answers cannot disagree.
#
# A CALLER HOLDING NEITHER is 'operator', for row_write_refusal's own reason,
# written out there: that caller reached the action by some other authorisation -
# the trusted-header path, where _user_caps returns an empty set because there is
# no account to read - and confining them would confine a caller this rule was
# never about. The first version tested !manage_data alone and did exactly that.
sub row_authority {
    my ( $caps, $user ) = @_;
    $caps = {} unless ref $caps eq 'HASH';
    return 'operator' if $caps->{manage_data} || !$caps->{write_data};
    return { user => ( defined $user ? $user : '' ) };
}

sub action_data_row_save {
    my ( $table, $key, $values, %opt ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }    # SM982
    return { ok => 0, error => 'row values required' }
        unless ref $values eq 'HASH';

    # ABSENT `as` IS 'operator', and the reason belongs here rather than in
    # Tables (which refuses to guess). The manager page reaches this action with
    # a cookie session already gated by manage_data, and the CLI reaches it as
    # the sysop; both are genuinely unconfined rather than accidentally so. The
    # two surfaces that serve a PRINCIPAL - the control API and the data endpoint
    # - pass row_authority explicitly, and t/lint/153 refuses one that does not.
    my $as = exists $opt{as} ? $opt{as} : 'operator';
    my $updating = ( defined $key && length $key ) ? 1        : 0;
    my ($before) = $updating ? Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key ) : ();
    my $r
        = $updating
        ? update_row( $DOCROOT, $table, $key, $values, actor => $auth_user, as => $as )
        : insert_row( $DOCROOT, $table, $values, actor => $auth_user );
    log_event( 'INFO', $table, $updating ? 'data row updated' : 'data row inserted' )
        if $r->{ok};
    _record_row_change( $r, $table, ( $opt{op} // ( $updating ? 'update' : 'insert' ) ),
        $r->{key}, $before, $opt{source} )
        if $r->{ok};
    return $r;
}

# SM1355 (ruling 156): EVERY ROW CHANGE THROUGH THESE TWO ACTIONS IS RECORDED -
# the manager, the control API, MCP, the data endpoint, a wizard and a switch -
# as one change in Lazysite::Data::RowHistory: who (the surface's $auth_user),
# from where (`source`, which each surface names; absent is the manager page),
# and the row before and after. The answer names the change, which
# data-row-undo / undo_row_change takes. A change that could not be recorded
# leaves the write standing and says so (RowHistory is never fatal).
sub _record_row_change {
    my ( $r, $table, $op, $key, $before, $source ) = @_;
    require Lazysite::Data::RowHistory;
    my ($after) = $op eq 'delete' ? (undef) : Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
    my $dbh = Lazysite::Data::Connect::write_handle($DOCROOT);
    my $id  = $dbh
        ? Lazysite::Data::RowHistory::record_change(
        $dbh,
        table  => $table,           key    => $key,    op    => $op, actor => $auth_user,
        source => _source($source), before => $before, after => $after
        )
        : undef;
    if ( defined $id ) { $r->{change} = $id }
    else { $r->{change_note} = 'this change was not recorded, so it cannot be undone from the history' }
    _prune_row_history($dbh) if $dbh;
    return $id;
}

# Ruling 170: the days a table's row history is kept - its descriptor's
# row_history_days, else RowHistory's default (90).
sub _history_days {
    my ($d) = @_;
    require Lazysite::Data::RowHistory;
    return Lazysite::Data::RowHistory::keep_days( ref $d eq 'HASH' && $d->{ok} ? $d : undef );
}

# Ruling 170: PRUNED WHERE THE STORE IS WRITTEN - after each recorded change,
# every table's changes older than that table's period go (a table no longer
# declared is held to the default). Never on a read path. The daemon's
# row-history-prune job makes the same call once a day (RowHistory::period_for
# is the one period lookup), for a store nobody writes to.
sub _prune_row_history {
    my ($dbh) = @_;
    require Lazysite::Data::RowHistory;
    return Lazysite::Data::RowHistory::prune( $dbh, Lazysite::Data::RowHistory::period_for($DOCROOT) );
}

# The door a change came from: a word, or wizard:<name>. Anything else is
# recorded as said would be a label a caller could write into the history.
sub _source {
    my ($s) = @_;
    return 'manager' unless defined $s && length $s;
    return $s if $s =~ /\A[a-z][a-z0-9_-]{0,31}(?::[a-z][a-z0-9_]{0,63})?\z/;
    return 'unknown';
}

sub action_data_row_delete {
    my ( $table, $key, %opt ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }    # SM982
    return { ok => 0, error => 'row key required' }
        unless defined $key && length $key;
    my $as = exists $opt{as} ? $opt{as} : 'operator';           # as action_data_row_save
    my ($before) = Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
    my $r        = delete_row( $DOCROOT, $table, $key, as => $as );
    log_event( 'INFO', $table, 'data row deleted' ) if $r->{ok};
    _record_row_change( $r, $table, 'delete', $key, $before, $opt{source} ) if $r->{ok};
    return $r;
}

# --- SM1355: availability switches, row history and undo, wizards ---------------

# SM1355 (ruling 156): A SWITCH IS IMMEDIATE, ONE RECORDED CHANGE, AND UNDOABLE.
# It sets the table's declared availability field on one row - no copy, no
# preview, no wizard - and needs only what a row save needs (the surface asks
# row_write_refusal and passes row_authority, as for data-row-save). A row
# already in the state asked for is not written, and the answer says so.
sub action_data_row_switch {
    my ( $table, $key, $available, %opt ) = @_;
    if ( my $bad = _table_action($table) )                 { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};
    my $af = $d->{availability};
    return { ok => 0, kind => 'no_availability', table => $table,
        error => "table '$table' declares no availability field, so it has no switch. Name its "
            . 'boolean field in the descriptor (availability: <field>) and save it.' }
        unless defined $af;
    return { ok => 0, kind => 'invalid', error => 'row key required' }
        unless defined $key && length $key;
    my ( $why, $on ) = Lazysite::Data::Value::coerce_field( 'available', { type => 'boolean' },
        $available );
    return { ok => 0, kind => 'invalid', field => 'available',
        error => 'available is true or false' . ( defined $why ? " - $why" : '' ) }
        if defined $why || !defined $on;
    my ( $row, $err ) = Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
    return $err if $err;
    return { ok => 0, kind => 'no_such_row', table => $table, error => "table '$table': no row with that key" }
        unless $row;
    my $bool = $on ? JSON::PP::true() : JSON::PP::false();
    if ( defined $row->{$af} && ( $row->{$af} ? 1 : 0 ) == $on ) {
        return { ok => 1, table => $table, key => $key, field => $af, available => $bool,
            unchanged => JSON::PP::true(), note => 'the row was already ' . ( $on ? 'available' : 'unavailable' )
                . '; nothing was written or recorded' };
    }
    my $r = action_data_row_save( $table, $key, { $af => $on }, %opt, op => 'switch' );
    return $r unless $r->{ok};
    log_event( 'INFO', $table, 'data row switched', row => $key, available => $on );
    return { %$r, field => $af, available => $bool,
        ( defined $r->{change}
            ? ( undo => { tool => 'undo_row_change', action => 'data-row-undo', table => $table,
                    change => $r->{change} } )
            : () ) };
}

# The recorded changes to a table, or to one row of it, newest first.
sub action_data_row_changes {
    my ( $table, %opt ) = @_;
    if ( my $bad = _table_action($table) )                { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'read' ) ) { return $no }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};
    require Lazysite::Data::RowHistory;
    my $dbh = Lazysite::Data::Connect::read_handle($DOCROOT)
        or return { ok => 1, table => $table, changes => [] };
    # n919 (SM1361): a call with a limit or a cursor is a paged call (limit 1 to
    # 500, next_cursor while changes remain); without either, the newest 50
    # (at most 200), as before.
    require Lazysite::Paging;
    my ( $pg, $refused ) = Lazysite::Paging::request( 'row-changes', $opt{limit}, $opt{cursor} );
    return $refused if $refused;
    if ($pg) {
        my $got = Lazysite::Data::RowHistory::list_changes( $dbh, $table, key => $opt{key},
            limit => $pg->{limit} + 1, max => $pg->{limit} + 1, offset => $pg->{offset},
            days  => _history_days($d) );
        my $more = @$got > $pg->{limit} ? 1 : 0;
        pop @$got if $more;
        return { ok => 1, table => $table, row_history_days => _history_days($d),
            changes => $got, %{ Lazysite::Paging::extra( $pg, scalar @$got, undef, $more ) } };
    }
    return { ok => 1, table => $table,
        row_history_days => _history_days($d),
        changes => Lazysite::Data::RowHistory::list_changes( $dbh, $table, key => $opt{key},
            limit => $opt{limit}, days => _history_days($d) ) };
}

# UNDO PUTS THE ROW BACK AS IT WAS BEFORE ONE CHANGE, and is itself one recorded
# change. Refused, writing nothing, when the row changed after that change (the
# answer shows the row as the change left it and as it is now), when the
# change was undone already, or (ruling 170) when it is older than the table's
# row history period (`expired-change`). An insert is undone by deleting the row, a delete
# by putting the stored row back (Tables::reinsert_row), anything else by
# writing back each field that differs - through the same row authority as a
# save, so a writer cannot undo their way into a row they may not change.
sub action_data_row_undo {
    my ( $table, $change, %opt ) = @_;
    if ( my $bad = _table_action($table) )                 { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }
    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};
    require Lazysite::Data::RowHistory;
    my $dbh = Lazysite::Data::Connect::write_handle($DOCROOT)
        or return { ok => 0, error => "table '$table': the data store cannot be opened for writing" };
    my $c = Lazysite::Data::RowHistory::get_change( $dbh, $table, $change )
        or return { ok => 0, kind => 'no_such_change', table => $table,
        error => "table '$table' has no recorded change " . ( $change // '(none named)' )
            . ' - list them with data-row-changes (list_row_changes)' };
    return { ok => 0, kind => 'already-undone', table => $table, change => $c->{id},
        undone_by => $c->{undone_by},
        error     => "change $c->{id} was undone already, by change $c->{undone_by}" }
        if $c->{undone_by};
    my $days = _history_days($d);    # ruling 170: Undo only inside the period
    return { ok => 0, kind => 'expired-change', table => $table, change => $c->{id}, at => $c->{at},
        row_history_days => $days,
        error => "change $c->{id} is older than the $days days table '$table' keeps its row "
            . 'history, so it is no longer undone - change the row by hand' }
        unless Lazysite::Data::RowHistory::within_period( $c, $days );

    my $key = $c->{key};
    my ( $now, $err ) = Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
    return $err if $err;
    unless ( _same_row( $now, $c->{after} ) ) {
        return { ok => 0, kind => 'stale-change', table => $table, key => $key, change => $c->{id},
            error => "row $key changed after change $c->{id}, so it was not undone - look at the "
                . 'newer changes and undo those first, or change the row by hand',
            after_change => $c->{after}, current => $now };
    }

    my $as = exists $opt{as} ? $opt{as} : 'operator';
    my ( $r, $op );
    if ( !defined $c->{before} ) {
        $r = delete_row( $DOCROOT, $table, $key, as => $as );
    }
    elsif ( !defined $c->{after} ) {
        if ( my $no = _reinsert_refusal( $d, $c->{before}, $as ) ) { return $no }
        $r = Lazysite::Data::Tables::reinsert_row( $DOCROOT, $table, $c->{before} );
    }
    else {
        my $policy = Lazysite::Data::Owned::policy_column();
        my %back;
        for my $f ( keys %{ $d->{fields} }, ( $d->{row_policy} ? ($policy) : () ) ) {
            next if $f eq $d->{key};
            my ( $was, $is ) = ( $c->{before}{$f}, $now->{$f} );
            next if ( defined $was ? "$was" : "\0undef" ) eq ( defined $is ? "$is" : "\0undef" );
            $back{$f} = $was;
        }
        $r = %back
            ? update_row( $DOCROOT, $table, $key, \%back, actor => $auth_user, as => $as )
            : { ok => 1, table => $table, key => $key, unchanged => JSON::PP::true() };
    }
    return $r unless $r->{ok};
    my ($after) = Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
    my $id = Lazysite::Data::RowHistory::record_change(
        $dbh,
        table => $table,                   key => $key, op => 'undo', actor => $auth_user,
        source => _source( $opt{source} ), before => $now, after => $after, undoes => $c->{id}
    );
    Lazysite::Data::RowHistory::mark_undone( $dbh, $c->{id}, $id ) if defined $id;
    _prune_row_history($dbh);    # ruling 170: the undo is a write too
    log_event( 'INFO', $table, 'data row change undone', row => $key, change => $c->{id} );
    return { ok => 1, table => $table, key => $key, undid => $c->{id},
        ( defined $id ? ( change => $id ) : ( change_note => 'the undo was not recorded' ) ),
        row => $after };
}

sub _same_row {
    my ( $x, $y ) = @_;
    return 1 if !defined $x && !defined $y;
    return 0 if !defined $x || !defined $y;
    my $flat = sub {
        my ($h) = @_;
        return join "\0", map { $_ . '=' . ( defined $h->{$_} ? "$h->{$_}" : "\0undef" ) } sort keys %$h;
    };
    return $flat->($x) eq $flat->($y) ? 1 : 0;
}

# A deleted row put back is a write of that row: a writer confined to their own
# rows (row_policy) may put back only a row that was theirs or shared.
sub _reinsert_refusal {
    my ( $d, $row, $as ) = @_;
    return undef if !ref $as && $as eq 'operator';
    return undef unless $d->{row_policy};
    my $user   = ( ref $as eq 'HASH' && defined $as->{user} ) ? $as->{user} : '';
    my $policy = $row->{ Lazysite::Data::Owned::policy_column() } // '';
    return undef unless $policy eq 'personal';
    return undef if length $user && ( $row->{created_by} // '' ) eq $user;
    return { ok => 0, kind => 'forbidden', table => $d->{table}, rule => 'row_owner',
        error => "table '$d->{table}': the deleted row was personal to "
            . ( length( $row->{created_by} // '' ) ? "'$row->{created_by}'" : 'no account' )
            . ', so only that account or an operator may put it back' };
}

# SM1355: THE WIZARDS (Lazysite::Data::Wizard says what one is).
sub action_data_wizards {
    if ( my $bad = _gate() ) { return $bad }
    require Lazysite::Data::Wizard;
    my $l = Lazysite::Data::Wizard::list_wizards($DOCROOT);
    # A wizard writes a table, so it is listed only where its table is reachable.
    $l->{wizards} = [ grep { !defined $_->{table} || !_outside_scope( $_->{table} ) } @{ $l->{wizards} } ];
    return $l;
}

sub action_data_wizard {
    my ($name) = @_;
    if ( my $bad = _gate() ) { return $bad }
    require Lazysite::Data::Wizard;
    my $w = Lazysite::Data::Wizard::load_wizard( $DOCROOT, $name );
    return $w unless $w->{ok};
    if ( my $bad = _table_action( $w->{table} ) ) { return $bad }
    return $w;
}

# Saved as the text written, after it loads against its table - as a table's
# descriptor is (action_data_table_save). manage_data's, at the dispatchers.
sub action_data_wizard_save {
    my ( $name, $yaml ) = @_;
    if ( my $bad = _gate() ) { return $bad }
    require Lazysite::Data::Wizard;
    return { ok => 0, kind => 'wizard', rule => 'name',
        error => "'" . ( $name // '' ) . "' is not a wizard name (lower-case letters, digits, _)" }
        unless Lazysite::Data::Wizard::valid_name($name);
    return { ok => 0, error => 'definition text required' }
        unless defined $yaml && !ref $yaml && length $yaml;
    return { ok => 0, kind => 'missing_module', module => 'YAML::PP',
        error => 'the YAML::PP module is not installed, so a wizard cannot be read' }
        unless eval { require YAML::PP; 1 };
    my $raw = eval { YAML::PP->new->load_string($yaml) };
    return { ok => 0, kind => 'wizard', error => "the definition is not valid YAML - $@" }
        if $@ || !defined $raw;
    my $w = Lazysite::Data::Wizard::check_definition( $name, $raw,
        sub { load_table( $DOCROOT, $_[0] ) } );
    return $w unless $w->{ok};
    if ( my $bad = _table_action( $w->{table} ) ) { return $bad }
    my $dir = Lazysite::Data::Wizard::wizard_dir($DOCROOT);
    unless ( -d $dir ) {
        eval { File::Path::make_path($dir); 1 }
            or return { ok => 0, error => "could not create $dir - check that lazysite/ is writable by the site" };
    }
    my $path = "$dir/$name.yaml";
    my $tmp  = "$path.$$";
    open my $fh, '>:utf8', $tmp or return { ok => 0, error => "could not write $path: $!" };
    my $ok = print {$fh} $yaml;
    $ok = 0 unless close $fh;
    unless ( $ok && rename $tmp, $path ) {
        unlink $tmp;
        return { ok => 0, error => "could not write $path" };
    }
    log_event( 'INFO', $w->{table}, 'data wizard saved', wizard => $name );
    return { %$w, saved => JSON::PP::true() };
}

# One step of a wizard: the answers so far in, the next question (or the
# complete row) out. With save and a complete row, the row is written through
# action_data_row_save - an insert, or with `key` an update of that row - and
# recorded as from wizard:<name>. A required question cannot be skipped, so a
# save with one unanswered writes nothing.
sub action_data_wizard_run {
    my ( $name, %opt ) = @_;
    my $w = action_data_wizard($name);
    return $w unless $w->{ok};
    my $table = $w->{table};
    if ( my $no = table_rule_refusal( $table, 'write' ) ) { return $no }
    my $key = $opt{key};
    my $current;
    if ( defined $key && length $key ) {
        my ( $row, $err ) = Lazysite::Data::Tables::row_by_key( $DOCROOT, $table, $key );
        return $err if $err;
        return { ok => 0, kind => 'no_such_row', table => $table, error => "table '$table': no row with that key" }
            unless $row;
        $current = $row;
    }
    my $step = Lazysite::Data::Wizard::run_steps( $w, $opt{answers}, $current );
    return $step unless $step->{ok};
    return { %$step, saved => JSON::PP::false(),
        ( $opt{save} ? ( note => 'not saved: the wizard has questions still to answer' ) : () ) }
        unless $step->{complete};
    return { %$step, saved => JSON::PP::false(),
        next => 'send the same answers with save:true to write the row' }
        unless $opt{save};
    my %row = %{ $step->{row} };
    return { %$step, saved => JSON::PP::false(), note => 'nothing was answered, so nothing was written' }
        unless %row;
    my $r = action_data_row_save( $table, ( defined $current ? $key : undef ), \%row,
        ( exists $opt{as} ? ( as => $opt{as} ) : () ), source => "wizard:$name" );
    return $r unless $r->{ok};
    return { %$step, %$r, saved => JSON::PP::true(),
        ( defined $r->{change}
            ? ( undo => { tool => 'undo_row_change', action => 'data-row-undo', table => $table,
                    change => $r->{change} } )
            : () ) };
}

# DM-2: the table as a file.
#
# TWO FORMATS, FOR TWO DIFFERENT JOBS, and the difference is worth stating
# rather than leaving somebody to discover:
#
#   json  exact. Types survive, NULL and empty stay distinct, a decimal keeps
#         its trailing zeros. This is the one that goes back in.
#   csv   for the spreadsheet a person actually works in. No types, no null,
#         and cells that could be read as formulas are altered to make them
#         safe. Useful, and not an interchange format.
#
# STREAMED AS AN ATTACHMENT rather than returned as JSON-in-JSON: a download an
# operator has to copy out of a response body is not a download.
sub action_data_export {
    my ( $table, $format ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'read' ) ) { return $no }    # SM982

    my $d = load_table( $DOCROOT, $table );
    return $d unless $d->{ok};

    # EVERY row, not read_rows' capped page. A download that silently stopped
    # at the read ceiling would be a backup missing rows nobody was told about.
    my $all = export_all_rows( $DOCROOT, $table );
    return $all unless $all->{ok};

    $format = lc( $format // 'json' );
    my ( $body, $type, $ext, $note );

    if ( $format eq 'csv' ) {
        require Lazysite::Data::Csv;
        my $guarded;
        ( $body, $guarded ) = Lazysite::Data::Csv::to_csv( $d, $all->{rows} );
        $type = 'text/csv; charset=utf-8';
        $ext  = 'csv';
        $note = $guarded ? "$guarded cell(s) prefixed to disarm formulas" : '';
    }
    elsif ( $format eq 'json' ) {
        require Lazysite::Data::Export;
        my $export = Lazysite::Data::Export::export_table( $d, $all->{rows} );
        $body = Lazysite::Data::Export::to_json($export);
        $type = 'application/json; charset=utf-8';
        $ext  = 'json';
    }
    else {
        return { ok => 0,
            error => "'$format' is not a format - they are json and csv" };
    }

    log_event( 'INFO', $table, 'data table downloaded',
        format => $format,
        rows   => scalar @{ $all->{rows} || [] },
        ( $note ? ( note => $note ) : () ) );

    return { ok => 1, streamed_body => $body, content_type => $type,
        filename => "$table.$ext", ( $note ? ( note => $note ) : () ) };
}

# DM-4: a CSV import, staged. `apply` false plans and writes nothing; true
# commits in one transaction. Both parse the same file the same way, so what
# the sysop was shown is what is applied - or refused again, if the store
# moved in between.
sub action_data_import {
    my ( $table, $body, $content_type, $apply ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no  = table_rule_refusal( $table, 'write' ) ) { return $no }    # SM982

    # The CSV is the multipart part named `file`, as site-backup-upload takes
    # its tarball. Parsed HERE, after the gate: a disabled extension must not
    # read the upload at all, and the parser is the extension's to call.
    require Lazysite::Manager::Upload;
    my @parts = Lazysite::Manager::Upload::parse_multipart_body( $body // '',
        $content_type // '' );
    my ($file) = grep { ( $_->{name} // '' ) eq 'file' } @parts;
    my $csv_text = $file ? $file->{data} : undef;
    return { ok => 0, error => 'a CSV file is required, as the multipart part '
            . 'named "file"', kind => 'validation' }
        unless defined $csv_text && length $csv_text;

    require Lazysite::Data::Csv;
    my ( $header, $rows, $why ) = Lazysite::Data::Csv::from_csv($csv_text);
    return { ok => 0, error => "the file is not valid CSV: $why",
        kind => 'validation' }
        if defined $why;

    my $r = import_rows( $DOCROOT, $table, $header, $rows,
        apply => ( $apply ? 1 : 0 ), actor => $auth_user );

    # AN IMPORT AUDITS AS ONE EVENT, with the counts - the brief's rule. Two
    # hundred row-level entries would bury the one fact the trail is asked
    # for, which is that an import happened, by whom, and how big it was.
    log_event( 'INFO', $table, 'data table imported',
        inserts => $r->{inserts}, updates => $r->{updates} )
        if $r->{ok} && $r->{applied};
    return $r;
}

# SM480: remove a table entirely. Destructive by definition, so `confirm` must
# name it - the same shape a destructive migration uses.
sub action_data_table_drop {
    my ( $table, $confirm ) = @_;
    if ( my $bad = _table_action($table) ) { return $bad }
    if ( my $no = table_rule_refusal( $table, 'write' ) ) { return $no } # SM982: every row goes

    my $r = drop_table( $DOCROOT, $table, actor => $auth_user, confirm => $confirm );
    log_event( 'INFO', $table, 'data table dropped',
        rows   => ( $r->{rows_dropped}  // 0 ),
        export => ( $r->{safety_export} // '' ) )
        if $r->{ok};
    return $r;
}

# SM512: the safety exports a drop or a rebuild writes, listed and cleared.
# They live under lazysite/db/rebuilds/, denied to every write channel -
# correctly - which made each one permanent until a sysop's filesystem
# trip. The name is validated to the EXACT shape the engine mints, so no
# path separator can reach the unlink.
my $EXPORT_NAME = qr/\A([a-z][a-z0-9_]*)-(dropped-)?(\d{8}T\d{6}Z)\.json\z/;

# The name, checked and taken apart: ( $entry, undef ) or ( undef, $refusal ).
# The parts are NAMED here rather than read from $1..$3 at the point of use,
# where a -f test and an unlink sit between the match and the read.
sub _export_path {
    my ($file) = @_;
    return ( undef, { ok => 0, error => 'file required - the export name as '
                . 'data-safety-exports reports it' } )
        unless defined $file && length $file;
    return ( undef,
        { ok => 0, error => "'$file' is not a safety export name", kind => 'name' } )
        unless $file =~ $EXPORT_NAME;
    my ( $table, $dropped, $stamp ) = ( $1, $2, $3 );
    my $abs = Lazysite::Paths::lazysite_dir($DOCROOT) . "/db/rebuilds/$file";
    return ( undef, { ok => 0, error => 'no such safety export', kind => 'not-found' } )
        unless -f $abs;
    return ( { abs => $abs, table => $table, dropped => $dropped, stamp => $stamp },
        undef );
}

# SM976 R4: AN EXPORT IS ITS TABLE'S. A confined caller listed, read, deleted and
# restored the safety exports of every domain's tables - the export verbs never
# asked whose table it was. The refusal is the one a missing export gets, so an
# export outside the caller's domains cannot be told from one that does not
# exist.
#
# SM976 F3 (ruled 2026-10-09, "Record domain"): WHOSE TABLE IS ASKED OF THE
# EXPORT, NOT OF THE DESCRIPTOR. A dropped table has no descriptor, so R4 reached
# its export as an untagged table - everyone's. An export now records its table's
# domain when it is written (Data::Tables::_safety_export) and is reached as the
# table was: a domain the caller reaches, or '' for a table naming none. An export
# written before that records nothing and is the primary's: an unbound grant and
# the operator reach it, a scoped caller does not.
sub _export_reach {
    my ($data) = @_;
    return 1                   unless $CALLER_CONFINED || @CALLER_SCOPES;
    return _reaches_domain('') unless ref $data eq 'HASH' && exists $data->{domain};
    my $dom = $data->{domain};
    return 1 unless defined $dom && !ref $dom && length $dom;
    return _reaches_domain($dom);
}

sub _export_outside_scope {
    my ($e) = @_;
    return undef if _export_reach( _read_export_file( $e->{abs} ) );
    return { ok => 0, error => 'no such safety export', kind => 'not-found' };
}

sub action_data_safety_exports {
    if ( my $off = _gate() ) { return $off }
    my $dir = Lazysite::Paths::lazysite_dir($DOCROOT) . "/db/rebuilds";
    my @out;
    if ( opendir my $dh, $dir ) {
        for my $f ( readdir $dh ) {
            next unless $f =~ $EXPORT_NAME;
            my ( $table, $dropped, $stamp ) = ( $1, $2, $3 );
            my $data = _read_export_file("$dir/$f");
            next unless _export_reach($data);    # SM976 R4, F3
            my @st = stat "$dir/$f";

            # SM514: a summary, so an export can be judged without opening
            # it - the row count and a sample of keys.
            my ( $rows, $keys ) = ( undef, [] );
            if ($data) {
                my $k = $data->{key} // '';
                my @r = @{ $data->{rows} || [] };
                $rows = scalar @r;
                my @ks = map { $_->{$k} } grep { ref $_ eq 'HASH' && defined $_->{$k} } @r;
                $keys = @ks > 4 ? [ @ks[ 0 .. 2 ], '...', $ks[-1] ] : \@ks;
            }
            push @out,
                { file => $f,
                table => $table,
                kind  => ( $dropped ? 'dropped' : 'rebuild' ),
                stamp => $stamp,
                size  => $st[7] // 0,
                mtime => $st[9] // 0,
                ( defined $rows ? ( rows => $rows, keys => $keys ) : () ),
                };
        }
        closedir $dh;
    }
    @out = sort { $b->{mtime} <=> $a->{mtime} || $a->{file} cmp $b->{file} } @out;
    return { ok => 1, dir => 'lazysite/db/rebuilds', exports => \@out,
        count => scalar @out };
}

sub action_data_safety_export_delete {
    my ($file) = @_;
    if ( my $off = _gate() ) { return $off }
    my ( $e, $bad ) = _export_path($file);
    return $bad if $bad;
    if ( my $no = _export_outside_scope($e) ) { return $no }
    unlink $e->{abs}
        or return { ok => 0, error => "could not remove the export: $!" };
    log_event( 'INFO', $e->{table}, 'safety export removed', file => $file,
        actor => $auth_user );
    return { ok => 1, file => $file, deleted => 1 };
}

sub _read_export_file {
    my ($abs) = @_;
    open my $fh, '<:utf8', $abs or return undef;
    my $text = do { local $/; <$fh> };
    close $fh;
    my $data = eval { JSON::PP->new->decode($text) };
    return ( ref $data eq 'HASH' && defined $data->{lazysite_data} ) ? $data : undef;
}

# SM514: the read. "When a store gains a delete, check it has a read" - the
# briefs store had one before its delete, and that third verb is why an
# orphaned brief could be read and copied before it was cleared; an export
# could only be listed and destroyed.
sub action_data_safety_export_read {
    my ($file) = @_;
    if ( my $off = _gate() ) { return $off }
    my ( $e, $bad ) = _export_path($file);
    return $bad if $bad;
    if ( my $no = _export_outside_scope($e) ) { return $no }
    if ( my $no = table_rule_refusal( $e->{table}, 'read' ) ) { return $no } # SM982: its rows
    my $data = _read_export_file( $e->{abs} )
        or return { ok => 0, error => 'the export is not a readable lazysite data export' };
    return { ok => 1, file => $file, table => $e->{table},
        kind      => ( $e->{dropped} ? 'dropped' : 'rebuild' ),
        stamp     => $e->{stamp},
        key       => $data->{key},
        fields    => $data->{fields},
        rows      => $data->{rows} || [],
        row_count => scalar @{ $data->{rows} || [] },
    };
}

# SM514: the offer-back. The rows go back to the table they came from
# through import_rows - the same plan-then-apply, the same coercion as a
# live write. Columns the table still has are restored; columns it no
# longer has are REPORTED, not refused: a lossy rebuild export is lossy by
# definition, and the way to recover those columns is to re-declare them
# and restore again. A drop export needs its table re-declared first.
sub action_data_safety_export_restore {
    my ( $file, $apply ) = @_;
    # BPO-3: gated once. Reading through action_data_safety_export_read asked
    # the same gate a second time; the checks and their order are unchanged.
    if ( my $off = _gate() ) { return $off }
    my ( $e, $bad ) = _export_path($file);
    return $bad if $bad;
    if ( my $no = _export_outside_scope($e) ) { return $no }
    # SM976 F3: and the rows go into the table as it is declared NOW, which is
    # the caller's to write only if it reaches that table.
    if ( my $no = _outside_scope( $e->{table} ) ) { return $no }
    if ( my $no = table_rule_refusal( $e->{table}, 'write' ) ) { return $no }    # SM982
    my $data = _read_export_file( $e->{abs} )
        or return { ok => 0, error => 'the export is not a readable lazysite data export' };
    my $d = load_table( $DOCROOT, $e->{table} );
    return { ok => 0, kind => 'no_such_table',
        error => "table '$e->{table}' is not declared - re-declare it (and "
            . 'migrate) before restoring its export into it' }
        unless $d->{ok};
    my %known = map { $_ => 1 } keys %{ $d->{fields} };
    $known{ $d->{key} } = 1;
    my @export_cols = sort keys %{ $data->{fields} || {} };
    push @export_cols, $data->{key}
        if defined $data->{key} && !grep { $_ eq $data->{key} } @export_cols;
    my @header = grep { $known{$_} } @export_cols;
    my @gone   = grep { !$known{$_} } @export_cols;
    return { ok => 0, error => "none of the export's columns exist in the "
            . "table '$e->{table}' any more; re-declare them first",
        not_restored_columns => \@gone }
        unless @header;
    my @rows = map {
        my $row = $_;
        [ map { ref $row->{$_} ? ( $row->{$_} ? 1 : 0 ) : $row->{$_} } @header ]
    } grep { ref $_ eq 'HASH' } @{ $data->{rows} || [] };
    my $res = import_rows( $DOCROOT, $e->{table}, \@header, \@rows,
        apply => ( $apply ? 1 : 0 ), actor => $auth_user );
    $res->{file}                 = $file;
    $res->{restored_columns}     = \@header;
    $res->{not_restored_columns} = \@gone if @gone;
    log_event( 'INFO', $e->{table}, 'safety export restored',
        file  => $file, inserts => $res->{inserts}, updates => $res->{updates},
        actor => $auth_user )
        if $res->{ok} && $res->{applied};
    return $res;
}

1;
