package Lazysite::Manager::Briefs;
# SM245: the brief store, out of band. One entry per content path, keyed BY
# that path under lazysite/briefs/ - engine-owned, DAV-blocklisted with the
# rest of lazysite/, and never served. Append-only, exactly the discipline
# the sidecar had; only the storage moved. The engine's render, listing and
# move paths no longer know briefs exist - which is the entire point, and
# why a moved file's entry staying under its old key is the filing's own
# accepted interim rather than a defect (a reconcile pass can adopt it).
use strict;
use warnings;
use File::Path                qw(make_path);
use File::Basename            qw(dirname);
use Lazysite::Util            qw(log_event);
use Lazysite::Manager::Common qw(validate_path is_blocked_path);
use Lazysite::Paths           ();
use Exporter 'import';
our @EXPORT_OK = qw(action_brief_read action_brief_append
    action_briefs_list dispatch_briefs_list action_brief_delete
    action_briefs_migrate extension_status store_entry_move store_entry_remove);

our $DOCROOT;
our $auth_user //= ''; ## no critic (ValuesAndExpressions::ProhibitAugmentedAssignmentInDeclaration)

sub _gate {
    local $Lazysite::Manager::Extensions::DOCROOT = $DOCROOT;
    require Lazysite::Manager::Extensions;
    return undef
        if Lazysite::Manager::Extensions::extension_enabled('extensions/briefs.pl');
    return { ok => 0,
        error => 'The briefs extension is disabled. An operator can enable it '
            . 'on the Extensions page.' };
}

# SM507: the store entry follows its file. SM245 recorded a moved file's
# entry staying under the old key as a tolerable interim "until a reconcile
# adopts it" - the field found the interim's cost first (a renamed page
# silently split from its record of intent, a deleted page's entry orphaned
# and undiscoverable). These two helpers are that reconcile, called by every
# surface that moves or deletes content. They are DELIBERATELY UNGATED:
# carrying a store entry is filesystem consistency, not an agent surface -
# a site with the extension disabled but entries on disk still deserves them
# kept consistent. The docroot is a PARAMETER, never the package var: the
# DAV process does not set it (the SM504 lesson).
sub store_entry_move {
    my ( $docroot, $src_rel, $dst_rel ) = @_;
    return unless defined $docroot && length $docroot;
    for ( $src_rel, $dst_rel ) { return unless defined; s{\A/+}{}; return if m{\.\.} }
    my $src = Lazysite::Paths::lazysite_dir($docroot) . "/briefs/$src_rel";
    return unless -e $src;
    my $dst = Lazysite::Paths::lazysite_dir($docroot) . "/briefs/$dst_rel";
    make_path( dirname($dst) ) unless -d dirname($dst);
    rename $src, $dst
        or log_event( 'WARN', $src_rel, 'brief store entry not carried',
        to => $dst_rel, error => "$!" );
    return;
}

sub store_entry_remove {
    my ( $docroot, $rel ) = @_;
    return unless defined $docroot && length $docroot;
    return unless defined $rel;
    $rel =~ s{\A/+}{};
    return if $rel =~ m{\.\.};
    my $f = Lazysite::Paths::lazysite_dir($docroot) . "/briefs/$rel";
    if    ( -f $f ) { unlink $f }
    elsif ( -d $f ) { require File::Path; File::Path::remove_tree( $f, { safe => 1 } ) }
    return;
}

sub _store_path {
    my ($rel) = @_;
    $rel =~ s{\A/+}{};
    return Lazysite::Paths::lazysite_dir($DOCROOT) . "/briefs/$rel";
}

# SM657 part two: the typed key, `type=row` first.
#
# A data row is the one content object with nowhere to record WHY it is as it
# is. A page has a brief; a table has comments in its descriptor that round-trip
# verbatim; a folder, asset, layout, theme, nav and the site root all take a
# brief already. A row has no path, no descriptor and no comment field, and on a
# data-driven site it is the content object.
#
# STORED IN THE SAME TREE, under a reserved prefix, and that is the design
# decision worth defending. A second store would need its own listing and its
# own delete - and the ordering condition this filing set was precisely that
# briefs must be listable and clearable BEFORE the key space widens, because
# rows are deleted constantly (every withdrawal, every superseding import, every
# correction) and each would otherwise leave an invisible orphan. Keeping typed
# entries in the same tree means SM508's list and delete cover them the day they
# exist, rather than being extended to cover them later and probably not.
#
# The prefix cannot collide with a content path: validate_path resolves a
# content rel against the docroot, and no content file is addressed as
# `.typed/...` - the leading dot is reserved here for exactly this.
our $TYPED_PREFIX = '.typed';

# A typed key is (type, table, key). Returned as the store-relative path, or
# undef when the arguments are not a typed reference at all.
sub typed_rel {
    my (%o) = @_;
    my $type = $o{type} // '';
    return undef unless length $type;
    return undef unless $type eq 'row';    # `type=table` is the second half

    for my $k (qw(table key)) {
        return { error => "type=$type needs a `$k`" }
            unless defined $o{$k} && length $o{$k};
        # One segment each: a table name and a row key are opaque identifiers,
        # not paths, and letting either carry a slash would put a brief
        # somewhere the key does not describe.
        return { error => "invalid $k for type=$type" }
            unless $o{$k} =~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/;
    }
    return { rel => "$TYPED_PREFIX/$type/$o{table}/$o{key}" };
}

sub action_brief_read {
    my ( $path, %o ) = @_;
    if ( my $off = _gate() ) { return $off }

    # SM657: a typed reference addresses an object with no path.
    if ( my $t = typed_rel(%o) ) {
        return { ok => 0, kind => 'invalid', error => $t->{error} } if $t->{error};
        my $tf = _store_path( $t->{rel} );
        return { ok => 1, path => "/$t->{rel}", type => $o{type},
            table => $o{table}, key => $o{key}, brief => '', exists => 0 }
            unless -f $tf;
        open my $tfh, '<:utf8', $tf
            or return { ok => 0, error => 'the brief store entry could not be read' };
        my $tc = do { local $/; <$tfh> };
        close $tfh;
        return { ok => 1, path => "/$t->{rel}", type => $o{type},
            table => $o{table}, key => $o{key}, brief => $tc, exists => 1 };
    }

    my $r = validate_path($path);
    return $r unless $r->{ok};
    return { ok => 0, error => 'Path is blocked' } if is_blocked_path( $r->{rel} );
    my $f = _store_path( $r->{rel} );
    return { ok => 1, path => $r->{rel}, brief => '', exists => 0 }
        unless -f $f;
    open my $fh, '<:utf8', $f
        or return { ok => 0, error => 'the brief store entry could not be read' };
    my $c = do { local $/; <$fh> };
    close $fh;
    return { ok => 1, path => $r->{rel}, brief => $c, exists => 1 };
}

sub action_brief_append {
    my ( $path, $entry, %o ) = @_;
    if ( my $off = _gate() ) { return $off }
    return { ok => 0, error => 'entry text required' }
        unless defined $entry && $entry =~ /\S/;
    return { ok => 0, error => 'entry too large (64KB cap per append)' }
        if length($entry) > 65536;

    # SM657: a typed reference skips validate_path, which is about content
    # paths and would refuse a key that is deliberately not one. Every other
    # protection still applies: the size cap above, the gate, and the stricter
    # per-segment pattern typed_rel enforces.
    my $rel;
    if ( my $t = typed_rel(%o) ) {
        return { ok => 0, kind => 'invalid', error => $t->{error} } if $t->{error};
        $rel = $t->{rel};
    }
    else {
        my $r = validate_path($path);
        return $r unless $r->{ok};
        return { ok => 0, error => 'Path is blocked' } if is_blocked_path( $r->{rel} );
        $rel = $r->{rel};
    }
    my $r = { rel => $rel };
    my $f = _store_path($rel);
    make_path( dirname($f) ) unless -d dirname($f);
    $entry =~ s/\s+\z//;
    my @t     = gmtime;
    my $stamp = sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
    my $actor = length $auth_user ? $auth_user : '(unattributed)';
    open my $fh, '>>:utf8', $f
        or return { ok => 0, error => 'the brief store entry could not be written' };
    print {$fh} ( -s $f ? "\n" : "# Brief - $r->{rel}\n\n" ),
        "- $stamp \x{b7} $actor \x{b7} $entry\n";
    close $fh;
    log_event( 'INFO', $r->{rel}, 'brief appended', actor => $actor );
    return { ok => 1, path => $r->{rel} };
}

# SM508: the lifecycle's missing half, raised by the site agent with three
# orphans as the proof. brief-read needs a path you already know, so an
# orphaned entry could not even be DISCOVERED - and rows of debris were
# accumulating with no way to see or clear them. The list answers "which
# paths have a brief"; the delete clears one. The delete keys on the STORE,
# not on validate_path: an orphan's content path may no longer validate
# (its directory can be gone), and refusing to delete precisely the entries
# that most need deleting would be the gap all over again.
sub action_briefs_list {
    if ( my $off = _gate() ) { return $off }
    my $dir = Lazysite::Paths::lazysite_dir($DOCROOT) . "/briefs";
    my @briefs;
    if ( -d $dir ) {
        require File::Find;
        File::Find::find(
            { no_chdir => 1,
                wanted => sub {
                    my $f = $File::Find::name;
                    return unless -f $f;
                    ( my $rel = $f ) =~ s{\A\Q$dir\E/}{};
                    my @st = stat $f;
                    push @briefs,
                        { path => "/$rel",
                        size  => $st[7] // 0,
                        mtime => $st[9] // 0,
                        # SM657: a typed entry has no content FILE, so the
                        # file test would call every one of them an orphan and
                        # invite an operator to clear briefs that are doing
                        # their job. Its liveness is a question about the row,
                        # and until the data layer is asked here it is reported
                        # as unknown rather than guessed at.
                        ( $rel =~ m{\A\Q$TYPED_PREFIX\E/}
                            ? ( type => ( split m{/}, $rel )[1],
                                orphan => undef )
                            : ( orphan => ( -e "$DOCROOT/$rel" ? 0 : 1 ) ) ),
                        };
                },
            },
            $dir );
    }
    @briefs = sort { $a->{path} cmp $b->{path} } @briefs;
    return { ok => 1, briefs => \@briefs, count => scalar @briefs };
}

# SM944 S33: briefs-list's dispatch branch, moved here from
# lazysite-manager-api.pl with its statements unchanged: the listing, filtered
# to the briefs the caller reaches (Manager::Common's brief rule, read by full
# name). The branch still calls the script's _briefs() first, which loads this
# module and sets its $DOCROOT and log copy of the account.
sub dispatch_briefs_list {
    my $result;
    $result = Lazysite::Manager::Briefs::action_briefs_list();
    # SM976 F2: a confined caller is shown the briefs it reaches, and no other.
    if ( ref $result eq 'HASH' && ref $result->{briefs} eq 'ARRAY' ) {
        $result->{briefs} = [ grep { Lazysite::Manager::Common::caller_may_reach_brief( $_->{path} ) }
                @{ $result->{briefs} } ];
        $result->{count} = scalar @{ $result->{briefs} };
    }
    return $result;
}

sub action_brief_delete {
    if ( my $off = _gate() ) { return $off }
    my ( $path, %o ) = @_;

    # SM696: A TYPED ENTRY IS REMOVED THE WAY IT WAS ADDED.
    #
    # `brief-append` takes type=row&table=NAME&key=KEY; delete took only a path,
    # so a caller holding the row's identity - the same three parts it used to
    # write the brief - had to LIST first to learn a path it could compose. On a
    # data-driven site rows are deleted constantly, which is the case SM657 was
    # built for, so that round trip is the common path rather than an edge.
    #
    # Resolved through `typed_rel`, the same function the append uses, so the
    # two verbs cannot disagree about where an entry lives. The path form still
    # works: a caller that has one from `briefs-list` should not have to take it
    # apart.
    if ( !( defined $path && length $path ) && length( $o{type} // '' ) ) {
        my $t = typed_rel(%o);
        return { ok => 0, error => $t->{error} } if $t && $t->{error};
        $path = $t->{rel} if $t && $t->{rel};
    }

    return { ok => 0, error => 'path required' }
        unless defined $path && length $path;
    ( my $rel = $path ) =~ s{\A/+}{};
    return { ok => 0, error => 'Path is blocked' }
        if $rel =~ m{\.\.} || $rel !~ /\S/;
    my $f = _store_path($rel);
    return { ok => 0, error => 'no brief store entry for that path',
        kind => 'not-found' }
        unless -f $f;
    unlink $f
        or return { ok => 0, error => 'the brief store entry could not be removed' };
    my $actor = length $auth_user ? $auth_user : '(unattributed)';
    log_event( 'INFO', $rel, 'brief deleted', actor => $actor );
    return { ok => 1, path => "/$rel", deleted => 1 };
}

# The status the Extension Manager shows (SM495's lesson: a message, always).
sub extension_status {
    my $dir = Lazysite::Paths::lazysite_dir($DOCROOT) . "/briefs";
    my ( $entries, $sidecars ) = ( 0, 0 );
    if ( -d $dir ) {
        require File::Find;
        File::Find::find(
            { no_chdir => 1, wanted => sub { $entries++ if -f $File::Find::name } },
            $dir );
    }
    require File::Find;
    File::Find::find(
        { no_chdir => 1,
            wanted => sub {
                return      if $File::Find::name                         =~ m{/lazysite/};
                $sidecars++ if -f $File::Find::name && $File::Find::name =~ /\.brief\z/;
            },
        },
        $DOCROOT ) if -d $DOCROOT;
    my $msg =
        $sidecars
        ? "Briefs: $entries in the store; $sidecars sidecar file(s) still "
        . 'in the content tree - run Migrate sidecars'
        : "Briefs: $entries in the store; no sidecar files remain";
    return { ok => 1, entries => $entries, sidecars => $sidecars, message => $msg };
}

# SM245's migration, and its one hard rule: NEVER remove a sidecar that was
# not successfully imported. Idempotent - an entry already in the store is
# not duplicated (the sidecar is appended only if the store entry does not
# yet exist; a sidecar AND an existing entry means a previous partial run,
# and the sidecar's text is appended once under a migration marker rather
# than lost or blindly re-imported).
sub action_briefs_migrate {
    if ( my $off = _gate() ) { return $off }
    my ( @imported, @removed, @failed );
    require File::Find;
    my @sidecars;
    File::Find::find(
        { no_chdir => 1,
            wanted => sub {
                return if $File::Find::name =~ m{/lazysite/};
                push @sidecars, $File::Find::name
                    if -f $File::Find::name && $File::Find::name =~ /\.brief\z/;
            },
        },
        $DOCROOT );
    for my $abs (@sidecars) {
        ( my $rel = $abs ) =~ s{\A\Q$DOCROOT\E/}{};
        ( my $for = $rel ) =~ s/\.brief\z//;
        my $content = do {
            if ( open my $fh, '<:utf8', $abs ) { local $/; my $c = <$fh>; close $fh; $c }
            else                               { undef }
        };
        unless ( defined $content ) {
            push @failed, { sidecar => $rel, why => 'unreadable' };
            next;
        }
        my $dest = _store_path($for);
        my $ok   = eval {
            make_path( dirname($dest) ) unless -d dirname($dest);
            if ( -f $dest ) {
                open my $fh, '>>:utf8', $dest or die "append: $!";
                print {$fh} "\n# migrated sidecar content ($rel)\n$content";
                close $fh or die "close: $!";
            }
            else {
                open my $fh, '>:utf8', $dest or die "write: $!";
                print {$fh} $content;
                close $fh or die "close: $!";
            }
            1;
        };
        unless ($ok) {
            push @failed, { sidecar => $rel, why => "$@" };
            next;
        }
        push @imported, $rel;
        if ( unlink $abs ) { push @removed, $rel }
        else {
            push @failed, { sidecar => $rel,
                why => "imported but could not remove ($!) - safe to re-run" };
        }
    }
    log_event( 'INFO', 'briefs', 'sidecar migration',
        imported => scalar @imported, failed => scalar @failed );
    return { ok => 1, imported => \@imported, removed => \@removed,
        failed => \@failed };
}

1;
