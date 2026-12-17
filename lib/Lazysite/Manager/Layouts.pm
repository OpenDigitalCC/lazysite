package Lazysite::Manager::Layouts;

# SM079: the layouts-repo subsystem - fetch / list / install layout releases
# from a remote repo, the repo-url config, and the available-layouts /
# themes-for-layout queries. Depends one-way on the theming core (Themes) for
# _install_theme_from_dir + _read_active_layout_and_theme. Context: $DOCROOT,
# $LAZYSITE_DIR, $auth_user, $action. Archive::Zip + LWP::UserAgent are inline.

use strict;
use warnings;
use JSON::PP                   qw(decode_json);
use File::Path                 qw(make_path);
use File::Copy                 qw(copy);
use File::Basename             qw(dirname);
use Cwd                        qw(realpath);
use Lazysite::Util             qw(log_event);
use Lazysite::Manager::Common  qw(_write_conf_key);
use Lazysite::Manager::Domains ();    # SM177: domains_using (delete-safety scan)
use Lazysite::Paths            ();
use Lazysite::Manager::Themes  qw(_install_theme_from_dir _read_active_layout_and_theme
    _snapshot_artifact _prune_backups _snapshot_wanted _swap_in _staging_for
    _mirror_theme_assets action_layout_activate _read_json_file layout_engine_requirement);
use Exporter 'import';

our @EXPORT_OK = qw(
    action_layouts_releases action_layouts_install action_layouts_release_contents
    action_layouts_available action_themes_for_layout action_layout_delete
    action_layouts_manifest action_layout_install action_artifact_backups_delete
    action_layouts_repo_get action_layouts_repo_set);

our $DOCROOT;

# SM293: this site's engine tree - beside the docroot once migrated,
# inside it before. Asked, never computed, so both layouts work on one
# code path and a site migrates by moving the directory.
sub _lz { return Lazysite::Paths::lazysite_dir($DOCROOT) }
our $LAZYSITE_DIR;
our $auth_user //= '';  ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)
our $action    //= '';  ## no critic (Variables::ProhibitAugmentedAssignmentInDeclaration)

# The catalogue repo as OWNER/REPO. Five actions ask the same question of the
# same value before they use it; repo-set applies GitHub's own, stricter naming
# rule and deliberately keeps its own check.
sub _valid_repo {
    my ($repo) = @_;
    return ( defined $repo
            && length $repo
            && $repo =~ m{^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$} ) ? 1 : 0;
}

# Archive::Zip is an optional dependency: install.sh warns when it is absent and
# every action that needs it answers with the apt line rather than dying. The
# import runs in THIS package, which is where AZ_OK is read.
sub _have_azip {
    return eval { require Archive::Zip; Archive::Zip->import(qw(:ERROR_CODES)); 1 }
        ? 1 : 0;
}

sub _layouts_repo {
    local $_;    # SM420: while(<>) assigns the GLOBAL $_
    my $conf_path = _lz() . "/lazysite.conf";
    my $repo;
    if ( -f $conf_path && open my $fh, '<', $conf_path ) {
        while (<$fh>) {
            if (/^layouts_repo\s*:\s*(\S+)/) { $repo = $1; last }
        }
        close $fh;
    }
    # Sensible default so the release browser works out of the box; a
    # layouts_repo key in lazysite.conf overrides it for a custom repo.
    return ( defined $repo && length $repo ) ? $repo
        :                                      'OpenDigitalCC/lazysite-layouts';
}

sub action_layouts_releases {
    my $repo = _layouts_repo();
    return { ok => 0,
        error => 'Unable to fetch releases. Check the Layouts repo setting above.' }
        unless _valid_repo($repo);

    require LWP::UserAgent;
    my $ua  = LWP::UserAgent->new( timeout => 10, agent => 'lazysite/1.0' );
    my $url = "https://api.github.com/repos/$repo/releases";
    my $res = $ua->get( $url, 'Accept' => 'application/vnd.github+json' );

    return { ok => 0,
        error => 'Unable to fetch releases. Check the Layouts repo setting above.' }
        unless $res->is_success;

    my $data = eval { decode_json( $res->decoded_content ) };
    return { ok => 0,
        error => 'Unable to fetch releases. Check the Layouts repo setting above.' }
        unless ref $data eq 'ARRAY';

    my @releases;
    for my $r (@$data) {
        push @releases, {
            tag_name     => $r->{tag_name}     // '',
            name         => $r->{name}         // '',
            published_at => $r->{published_at} // '',
            body         => $r->{body}         // '',
        };
    }
    return { ok => 1, repo => $repo, releases => \@releases };
}

# TL-9: fetch a release zipball, extract it under a fresh working directory and
# hand back the layouts/ tree GitHub nests inside its OWNER-REPO-SHA wrapper.
#
# action_layouts_install and action_layouts_release_contents each carried this
# whole sequence - validate the tag, read the repo, probe Archive::Zip, GET the
# zipball, write it, read it, check every entry, extract, strip the wrapper,
# find layouts/ - in the same order, and differed only in the words two of the
# refusals use. Those travel in: `absolute` and `slip` open the zip-entry
# refusal (the install has always named the two cases separately; the preview
# calls both unsafe) and `no_layouts` is the whole shape complaint.
#
# EVERY refusal removes the working directory before it returns, exactly as
# both callers did. A caller that gets ok:1 owns tmp_dir and cleans it up.
sub _fetch_release_zip {
    my ( $tag, %msg ) = @_;

    # Tags can hold versioned names like v1.2.0 or release-2026-04-01
    # (and optionally refs/tags-style slashes). Reject any ".." sequence
    # to stop URL traversal into other GitHub API endpoints.
    return { ok => 0, error => 'Invalid tag' }
        unless length $tag
        && $tag =~ m{^[A-Za-z0-9._/-]+$}
        && $tag !~ m{\.\.};

    my $repo = _layouts_repo();
    return { ok => 0, error => 'layouts_repo not set or invalid in lazysite.conf' }
        unless _valid_repo($repo);

    return { ok => 0,
        error => 'Archive::Zip not installed (apt-get install libarchive-zip-perl)' }
        unless _have_azip();

    require LWP::UserAgent;
    # Zipballs are larger than the releases JSON; allow more time.
    my $ua  = LWP::UserAgent->new( timeout => 30, agent => 'lazysite/1.0' );
    my $url = "https://api.github.com/repos/$repo/zipball/$tag";
    my $res = $ua->get($url);
    return { ok => 0, error => 'Failed to fetch zipball: ' . $res->status_line }
        unless $res->is_success;

    # SM1577: made new by this call, by its resolved path.
    my $tmp_dir = Lazysite::Manager::Common::make_working_dir('layouts');
    return { ok => 0, error => 'Cannot make a working folder' } unless defined $tmp_dir;
    my $fail = sub {
        Lazysite::Manager::Common::remove_working_dir($tmp_dir);
        return { ok => 0, error => $_[0] };
    };

    my $zip_path = "$tmp_dir/release.zip";
    open my $zfh, '>:raw', $zip_path or return $fail->('Cannot write zipball');
    print $zfh $res->content;
    close $zfh;

    my $extract_dir = "$tmp_dir/extracted";
    make_path($extract_dir);

    my $zip = Archive::Zip->new();
    return $fail->('Cannot read zipball')
        unless $zip->read($zip_path) == Archive::Zip::AZ_OK();

    # Validate every entry before extracting any.
    for my $member ( $zip->members ) {
        my $name = $member->fileName;
        return $fail->( $msg{absolute} . $name ) if $name =~ m{\A/};
        return $fail->( $msg{slip} . $name )
            if $name =~ m{(?:^|/)\.\.(?:/|$)};
    }

    return $fail->('Extraction failed')
        unless $zip->extractTree( '', "$extract_dir/" ) == Archive::Zip::AZ_OK();

    # GitHub zipballs nest everything under a single top-level wrapper
    # dir named OWNER-REPO-SHA. Strip it so the theme subdirs sit at
    # the top of our walk.
    my @top;
    opendir my $dh, $extract_dir or return $fail->('Cannot read extracted dir');
    for my $e ( readdir $dh ) {
        next if $e =~ /^\./;
        push @top, $e if -d "$extract_dir/$e";
    }
    closedir $dh;

    return $fail->('Unexpected zipball layout (expected single wrapper dir)')
        unless @top == 1;
    my $wrapper = "$extract_dir/$top[0]";

    # SM046: LL v0.3.0+ release shape. Themes live nested at
    # $wrapper/layouts/LAYOUT/themes/THEME/, with theme.json at each
    # theme root. Pre-LL-v0.3.0 flat shape (theme.json in a top-level
    # subdir) is rejected - that shape pre-dates D013 and would fail
    # _install_theme_from_dir's layouts[] check anyway.
    my $layouts_dir = "$wrapper/layouts";
    return $fail->( $msg{no_layouts} ) unless -d $layouts_dir;

    return { ok => 1, repo => $repo, tmp_dir => $tmp_dir,
        wrapper => $wrapper, layouts_dir => $layouts_dir };
}

sub action_layouts_install {
    my ($request_body) = @_;
    my $req            = eval { decode_json( $request_body // '{}' ) } // {};
    my $tag            = $req->{tag}                                   // '';

    my $z = _fetch_release_zip(
        $tag,
        absolute   => 'Zip entry has absolute path: ',
        slip       => 'Zip slip detected in: ',
        no_layouts => 'Release does not contain a layouts/ directory '
            . '(repo must follow D013 nested shape: layouts/LAYOUT/themes/THEME/)',
    );
    return $z unless $z->{ok};

    # SM1577: the work runs in $work, and the working folder is removed once
    # after it, on every way out - success, refusal and die alike. (The work
    # stays in this sub, not a helper: t/unit/lib/18 finds this action's
    # content-history hook in its body.)
    my $work = sub {
        my ( $repo, $layouts_dir ) = @{$z}{qw(repo layouts_dir)};

        my @results;
        my @layout_results;    # SM060: per-layout install outcomes
        opendir my $ld, $layouts_dir or do {
            return { ok => 0, error => 'Cannot read layouts dir' };
        };
        for my $layout_name ( sort readdir $ld ) {
            next if $layout_name =~ /^\./;
            my $layout_path = "$layouts_dir/$layout_name";
            next unless -d $layout_path;

            # SM060: install the layout itself before its themes, so
            # _install_theme_from_dir's target-site check finds the
            # expected layout.tt on disk. A layout without a themes/
            # subdir still gets installed — operators can publish a
            # release with just a layout update.
            my $layout_src_rel = "layouts/$layout_name";
            my $layout_had_tt  = -f "$layout_path/layout.tt";
            my $layout_ok      = 1;
            if ($layout_had_tt) {
                my $lr = _install_layout_from_dir(
                    $layout_path,      $layout_name,
                    'layouts-install', $auth_user );
                push @layout_results,
                    { source => $layout_src_rel, %$lr };
                $layout_ok = $lr->{ok} ? 1 : 0;
            }
            # If there's no layout.tt in the release for this layout
            # dir, we don't record a layout entry — this is common
            # for release repos that ship only themes, and the
            # existing theme-level error ('Theme targets missing
            # layout(s): X') carries the useful message when the
            # target site doesn't have the layout either.

            my $themes_path = "$layout_path/themes";
            next unless -d $themes_path;

            # Per-layout failure: don't install orphaned themes under
            # a layout we couldn't successfully place or verify.
            unless ($layout_ok) {
                if ( opendir my $th_skip, $themes_path ) {
                    for my $theme_name ( sort readdir $th_skip ) {
                        next if $theme_name =~ /^\./;
                        my $theme_path = "$themes_path/$theme_name";
                        next unless -d $theme_path;
                        push @results, {
                            source => "layouts/$layout_name/themes/$theme_name",
                            ok     => JSON::PP::false(),
                            error  => "Skipped: layout $layout_name install did "
                                . "not succeed",
                        };
                    }
                    closedir $th_skip;
                }
                next;
            }

            opendir my $th, $themes_path or next;
            for my $theme_name ( sort readdir $th ) {
                next if $theme_name =~ /^\./;
                my $theme_path = "$themes_path/$theme_name";
                next unless -d $theme_path;

                my $source_rel = "layouts/$layout_name/themes/$theme_name";

                unless ( -f "$theme_path/theme.json" ) {
                    push @results, {
                        source => $source_rel,
                        ok     => JSON::PP::false(),
                        error  => 'Missing theme.json',
                    };
                    next;
                }

                # SM046 consistency check: theme.json's layouts[] must
                # include the source-path LAYOUT. Catches repo-author
                # mistakes (theme filed under the wrong layout dir) at
                # install time rather than at render time. Does NOT
                # replace _install_theme_from_dir's target-site check
                # — that validates every declared layout exists on
                # this install.
                my $mismatch;
                my $meta = _read_json_file("$theme_path/theme.json");
                if ( ref $meta eq 'HASH' && ref $meta->{layouts} eq 'ARRAY' ) {
                    unless ( grep { $_ eq $layout_name } @{ $meta->{layouts} } ) {
                        $mismatch = sprintf(
                            "Theme %s under %s declares layouts: [%s], "
                                . "mismatching source path",
                            $theme_name, $source_rel,
                            join( ', ', @{ $meta->{layouts} } )
                        );
                    }
                }
                if ($mismatch) {
                    push @results, {
                        source => $source_rel,
                        ok     => JSON::PP::false(),
                        error  => $mismatch,
                    };
                    next;
                }

                my $r = _install_theme_from_dir(
                    $theme_path, 'layouts-install', $auth_user );
                push @results, { source => $source_rel, %$r };
            }
            closedir $th;
        }
        closedir $ld;

        # SM060: release may ship a layout-only update (no themes at all).
        # Only error "no themes found" if we ALSO installed no layouts.
        unless ( @results || @layout_results ) {
            return { ok => 0,
                error => 'No layouts or themes found under layouts/*/ in release' };
        }

        my $themes_installed  = scalar grep { $_->{ok} } @results;
        my $layouts_installed = scalar grep { $_->{ok} } @layout_results;

        # SM068: auto-set layout:/theme: in lazysite.conf on a fresh
        # site so the sysop isn't left at an empty config after a
        # successful install. Never overwrite an operator-set value —
        # only populate when the key is currently unset or empty. If
        # the install had zero layout successes, no auto-set happens
        # (same for theme).
        my ( $layout_auto_set, $layout_auto_set_name ) = ( 0, '' );
        my ( $theme_auto_set,  $theme_auto_set_name )  = ( 0, '' );
        if ( $layouts_installed >= 1 ) {
            my ( $cur_layout, $cur_theme ) = _read_active_layout_and_theme();

            unless ( length $cur_layout ) {
                my ($first_layout) = map { $_->{source} =~ m{^layouts/([^/]+)$} ? $1 : () }
                    grep { $_->{ok} } @layout_results;
                if ( defined $first_layout && length $first_layout ) {
                    if ( _write_conf_key( 'layout', $first_layout ) ) {
                        $layout_auto_set      = 1;
                        $layout_auto_set_name = $first_layout;
                        $cur_layout           = $first_layout;
                        log_event( 'INFO', 'layouts-install',
                            'layout auto-set', name => $first_layout,
                            user => $auth_user );
                    }
                }
            }

            # Theme auto-set only when we now have a layout AND theme is
            # unset AND at least one theme installed under that layout.
            if ( length $cur_layout && !length $cur_theme
                && $themes_installed >= 1 ) {
                my ($first_theme) = map {
                    $_->{source} =~ m{^layouts/\Q$cur_layout\E/themes/([^/]+)$}
                        ? $1 : ()
                } grep { $_->{ok} } @results;
                if ( defined $first_theme && length $first_theme ) {
                    if ( _write_conf_key( 'theme', $first_theme ) ) {
                        $theme_auto_set      = 1;
                        $theme_auto_set_name = $first_theme;
                        log_event( 'INFO', 'layouts-install',
                            'theme auto-set', name => $first_theme,
                            layout => $cur_layout, user => $auth_user );
                    }
                }
            }
        }

        log_event( 'INFO', 'layouts-install', 'release installed',
            repo            => $repo, tag => $tag,
            layouts_total   => scalar @layout_results,
            layouts_ok      => $layouts_installed,
            themes_total    => scalar @results,
            themes_ok       => $themes_installed,
            layout_auto_set => $layout_auto_set,
            theme_auto_set  => $theme_auto_set,
            user            => $auth_user );

        return {
            ok              => 1,
            repo            => $repo,
            tag             => $tag,
            layouts         => \@layout_results,
            themes          => \@results,
            layout_auto_set => $layout_auto_set
            ? JSON::PP::true() : JSON::PP::false(),
            theme_auto_set => $theme_auto_set
            ? JSON::PP::true() : JSON::PP::false(),
            layout_auto_set_name => $layout_auto_set_name,
            theme_auto_set_name  => $theme_auto_set_name,
        };
    };

    my $out;
    my $done = eval { $out = $work->(); 1 };
    my $err  = $@;
    Lazysite::Manager::Common::remove_working_dir( $z->{tmp_dir} );
    die $err unless $done;
    return $out;
}

sub action_layouts_release_contents {
    my ($tag) = @_;
    $tag //= '';

    my $z = _fetch_release_zip(
        $tag,
        absolute   => 'Unsafe zip entry: ',
        slip       => 'Unsafe zip entry: ',
        no_layouts => 'Release does not contain a layouts/ directory '
            . '(repo must follow D013 nested shape)',
    );
    return $z unless $z->{ok};
    my ( $repo, $layouts_dir ) = @{$z}{qw(repo layouts_dir)};

    # Walk layouts/LAYOUT/themes/THEME/theme.json. Any parse errors
    # or missing manifests produce an entry with ok => 0 rather than
    # aborting the whole walk — the operator still gets a partial
    # preview.
    # SM1577: the working folder is removed once, on every way out, die included.
    my @themes;
    my $done = eval { @themes = _release_themes($layouts_dir); 1 };
    my $err  = $@;
    Lazysite::Manager::Common::remove_working_dir( $z->{tmp_dir} );
    die $err unless $done;

    return { ok => 1, repo => $repo, tag => $tag, themes => \@themes };
}

# The theme list of an extracted release's layouts/ folder.
sub _release_themes {
    my ($layouts_dir) = @_;
    my @themes;
    if ( opendir my $ld, $layouts_dir ) {
        for my $layout_name ( sort readdir $ld ) {
            next if $layout_name =~ /^\./;
            my $themes_path = "$layouts_dir/$layout_name/themes";
            next unless -d $themes_path;

            opendir my $th, $themes_path or next;
            for my $theme_name ( sort readdir $th ) {
                next if $theme_name =~ /^\./;
                my $theme_path = "$themes_path/$theme_name";
                next unless -d $theme_path;

                my $description = '';
                my $meta        = _read_json_file("$theme_path/theme.json");
                if ( ref $meta eq 'HASH' && defined $meta->{description} ) {
                    $description = $meta->{description};
                }
                push @themes, {
                    layout      => $layout_name,
                    name        => $theme_name,
                    description => $description,
                };
            }
            closedir $th;
        }
        closedir $ld;
    }

    return @themes;
}

sub action_layouts_available {
    my $layouts_dir = _lz() . "/layouts";
    my @layouts;
    if ( -d $layouts_dir ) {
        opendir my $dh, $layouts_dir
            or return { ok => 1, layouts => [] };
        for my $name ( sort readdir $dh ) {
            next if $name =~ /^\./;
            # Backup snapshots (LAYOUT-backup-<ts>, made on activate/delete)
            # also carry a layout.tt; they are not installable layouts.
            next if $name =~ /-backup-\d/;
            # Sanitise: reject anything that wouldn't be a valid layout
            # directory under D013's contract.
            next unless $name =~ /^[A-Za-z0-9_-]+$/;
            next unless -f "$layouts_dir/$name/layout.tt";
            push @layouts, $name;
        }
        closedir $dh;
    }
    # SM234: which domains resolve to each layout. Returned ALONGSIDE the name
    # list rather than folded into it - `layouts` is consumed elsewhere as a plain
    # array of names, and changing its shape to carry usage would break those
    # callers for no gain. Same gap as themes: a layout used only by a sub-domain
    # showed a Delete button and was then refused by the guard.
    my %usage;
    {
        local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
        my $use = Lazysite::Manager::Domains::domain_usage();
        %usage = map { $_ => ( $use->{layouts}{$_} || [] ) } @layouts;
    }
    return { ok => 1, layouts => \@layouts, layout_usage => \%usage };
}

sub action_themes_for_layout {
    my ($layout) = @_;
    $layout //= '';
    $layout =~ s/[^A-Za-z0-9_-]//g;
    return { ok => 0, error => 'layout parameter required', themes => [] }
        unless length $layout;

    my $themes_dir = _lz() . "/layouts/$layout/themes";
    my @themes;
    if ( -d $themes_dir ) {
        opendir my $dh, $themes_dir
            or return { ok => 1, themes => [] };
        for my $name ( sort readdir $dh ) {
            next if $name =~ /^\./;
            next if $name =~ /-backup-\d/;    # theme snapshot, not a real theme
            next unless $name =~ /^[A-Za-z0-9_-]+$/;
            my $tj = "$themes_dir/$name/theme.json";
            next unless -f $tj;

            # Verify theme declares compatibility with this layout.
            # A theme whose layouts[] doesn't include $layout got there
            # via some non-manager install path and shouldn't surface
            # as a valid choice.
            my $meta = _read_json_file($tj);
            next unless ref $meta eq 'HASH'
                && ref $meta->{layouts} eq 'ARRAY'
                && grep { $_ eq $layout } @{ $meta->{layouts} };

            push @themes, $name;
        }
        closedir $dh;
    }
    return { ok => 1, themes => \@themes, layout => $layout };
}

sub action_layout_delete {
    my ($layout_name) = @_;
    $layout_name //= '';
    $layout_name =~ s/[^a-zA-Z0-9_-]//g;
    # SM911 LD2: the message names the parameter it wants. It asked for a "Layout
    # name" and named no spelling of it, so a partner trying eight of them read
    # the same sentence eight times and concluded the action was unreachable.
    return { ok => 0, kind => 'invalid-path',
        error => 'Layout name required (layout=<name>)' }
        unless length $layout_name;

    # Deleting a layout removes its themes/ too, so guard hard: never the
    # active layout (the UI also gates this and confirms before calling).
    my ( $active_layout, undef ) = _read_active_layout_and_theme();
    return { ok => 0,
        error => 'Cannot delete the active layout. Switch first - install/'
            . 'activate the replacement (install_layout or layout-activate) - '
            . 'then delete this one.' }
        if length $active_layout && $layout_name eq $active_layout;

    # SM177: sub-domains are first-class peers - a layout any configured domain
    # uses must not be deletable out from under it. Block and name the domains,
    # mirroring the active-layout guard for the primary. domains_using resolves
    # each host's effective layout (a per-host override, else the inherited base).
    local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
    my @in_use = Lazysite::Manager::Domains::domains_using( layout => $layout_name );
    if (@in_use) {
        return { ok => 0,
            error => "Layout '$layout_name' is in use by "
                . join( ', ', @in_use )
                . ". Repoint or remove those domains first." };
    }

    my $layouts_dir = _lz() . "/layouts";
    my $layout_dir  = "$layouts_dir/$layout_name";
    return { ok => 0, error => 'Layout not found' } unless -d $layout_dir;

    # Resolve symlinks and confirm the target sits inside layouts/.
    my $real_parent = realpath($layouts_dir);
    my $real        = realpath($layout_dir);
    return { ok => 0, error => 'Invalid layout path' }
        unless $real && $real_parent && index( $real, $real_parent ) == 0;

    # Enumerate the themes that will be removed with the layout (for the
    # response + audit; the UI shows the count in its confirmation).
    my @themes;
    if ( opendir my $th, "$layout_dir/themes" ) {
        @themes = sort grep { !/^\./ && !/-backup-\d/
                && -f "$layout_dir/themes/$_/theme.json" } readdir $th;
        closedir $th;
    }

    # Snapshot before removal, same retention as activate-time backups, so a
    # delete is recoverable from layouts/<LAYOUT>-backup-<ts>. But do NOT snapshot
    # when deleting a backup itself - otherwise cleaning up a backup just spawns a
    # replacement and the list never shrinks.
    unless ( $layout_name =~ /-backup-\d/ ) {
        _snapshot_artifact( $layouts_dir, $layout_name );
        _prune_backups( $layouts_dir, $layout_name );
    }

    my $rc = system( 'rm', '-rf', $layout_dir );
    if ( $rc != 0 ) {
        log_event( 'ERROR', 'layout-delete', 'rm failed',
            path => $layout_dir, rc => ( $rc >> 8 ) );
        return { ok => 0, error => 'Delete failed' };
    }

    # Remove the whole web-served mirror for this layout (every theme under it).
    my $assets_dir = "$DOCROOT/lazysite-assets/$layout_name";
    if ( -d $assets_dir ) {
        my $arc = system( 'rm', '-rf', $assets_dir );
        log_event( 'WARN', 'layout-delete', 'rm assets failed',
            path => $assets_dir, rc => ( $arc >> 8 ) ) if $arc != 0;
    }

    log_event( 'INFO', 'layout-delete', 'layout deleted',
        name        => $layout_name,   themes => join( ',', @themes ),
        theme_count => scalar @themes, user   => $auth_user );

    return {
        ok             => 1,
        deleted        => $layout_name,
        themes_removed => \@themes,
    };
}

# Delete layout/theme BACKUP snapshots. With a path: that one backup (validated to
# be a -backup-<ts> directory inside layouts/). Without (or '*'): purge them all -
# both top-level layout backups and per-layout theme backups. Never touches the
# active layout. Frees the sysop from the backup clutter the lists accumulate.
sub action_artifact_backups_delete {
    my ($rel) = @_;
    my $layouts_dir = _lz() . "/layouts";
    return { ok => 0, error => 'No layouts directory' } unless -d $layouts_dir;
    my $root = realpath($layouts_dir);
    my ( $active_layout, undef ) = _read_active_layout_and_theme();
    my $active_real = ( length $active_layout ) ? realpath("$layouts_dir/$active_layout") : '';

    my @targets;
    if ( defined $rel && length $rel && $rel ne '*' ) {
        $rel =~ s{^/+}{};
        return { ok => 0, error => 'Not a backup path' }
            unless $rel =~ m{^lazysite/layouts/[^/]+(?:/themes/[^/]+)?$}
            && $rel =~ /-backup-\d{8}T\d{6}Z\z/;
        my $real = realpath("$DOCROOT/$rel");
        return { ok => 0, error => 'Invalid path' }
            unless $real && index( $real, "$root/" ) == 0 && -d $real;
        push @targets, $real;
    }
    else {
        for my $g ( glob("$layouts_dir/*-backup-*"), glob("$layouts_dir/*/themes/*-backup-*") ) {
            push @targets, $g if -d $g && $g =~ /-backup-\d{8}T\d{6}Z\z/;
        }
    }

    my ( $deleted, $skipped ) = ( 0, 0 );
    for my $t (@targets) {
        if ( length $active_real && $t eq $active_real ) { $skipped++; next } # never the active layout
        $deleted++ if system( 'rm', '-rf', $t ) == 0;
    }
    log_event( 'INFO', 'artifact-backups-delete', 'removed layout/theme backups',
        count => $deleted, skipped => $skipped, user => $auth_user );
    return { ok => 1, deleted => $deleted, skipped => $skipped };
}

sub action_layouts_repo_get {
    my $value = _layouts_repo() // '';
    return { ok => 1, value => $value };
}

sub action_layouts_repo_set {
    my ($value) = @_;
    $value //= '';

    # Empty string is the explicit "unset" signal; the key is removed
    # from the conf rather than written as an empty value.
    if ( length $value ) {
        # Match GitHub's actual allowed repo-name chars: each segment
        # starts with alnum and contains alnum/./_/-.
        unless ( $value =~
            m{^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$} ) {
            return { ok => 0,
                error => 'Invalid layouts_repo format (expected OWNER/REPO)' };
        }
    }

    my $conf_path = _lz() . "/lazysite.conf";
    my $content   = '';
    if ( -f $conf_path ) {
        open my $fh, '<:utf8', $conf_path
            or return { ok => 0, error => "Cannot read lazysite.conf" };
        $content = do { local $/; <$fh> };
        close $fh;
    }

    if ( length $value ) {
        if ( $content =~ /^layouts_repo\s*:/m ) {
            $content =~ s/^layouts_repo\s*:.*$/layouts_repo: $value/m;
        }
        else {
            $content =~ s/\n?$/\n/;    # ensure trailing newline
            $content .= "layouts_repo: $value\n";
        }
    }
    else {
        # Unset: drop any layouts_repo line entirely.
        $content =~ s/^layouts_repo\s*:.*\n?//m;
    }

    # SM255 (completion): through the one writer - locked, atomic, recorded.
    # This wrote the file directly, so a layouts_repo change was the one config
    # edit that left no trace in content history.
    my ( $wok, $werr ) = do {
        no warnings 'once';
        local $Lazysite::Manager::Common::DOCROOT   = $DOCROOT;
        local $Lazysite::Manager::Common::auth_user = $auth_user;
        Lazysite::Manager::Common::write_conf_content( $content,
            ( length $value ? "set layouts_repo $value" : 'unset layouts_repo' ) );
    };
    return { ok => 0, error => "Cannot write lazysite.conf: $werr" }
        unless $wok;

    log_event( 'INFO', 'layouts-repo-set',
        'layouts_repo updated', value => $value, user => $auth_user );

    return { ok => 1, value => $value };
}

# === SM (manifest-based per-layout install) ===
#
# The whole-repo zipball flow (action_layouts_install) installs every layout +
# theme at a tag. This complements it: read manifest.json and install ONE layout
# plus its theme(s) on demand, from the per-package zips. manifest.json + the
# package zips are fetched as raw files on a ref (layouts_ref, default 'main')
# from the configured layouts_repo - the manifest's package paths are repo
# relative, which suits raw files.

sub _layouts_ref {
    local $_;    # SM420: while(<>) assigns the GLOBAL $_
    my $conf = _lz() . "/lazysite.conf";
    my $ref;
    if ( open my $fh, '<', $conf ) {
        while (<$fh>) { if (/^layouts_ref\s*:\s*(\S+)/) { $ref = $1; last } }
        close $fh;
    }
    return ( defined $ref && length $ref ) ? $ref : 'main';
}

# TLO-2: the caller may pass the two values it has already read, so the URL is
# still built in one place and the conf is not scanned again for them.
sub _raw_base {
    my ( $repo, $ref ) = @_;
    $repo = _layouts_repo() unless defined $repo;
    $ref  = _layouts_ref()  unless defined $ref;
    return "https://raw.githubusercontent.com/$repo/$ref";
}

sub _http_get {
    my ( $url, $timeout ) = @_;
    require LWP::UserAgent;
    my $ua  = LWP::UserAgent->new( timeout => $timeout // 30, agent => 'lazysite/1.0' );
    my $res = $ua->get($url);
    return ( 0, 'HTTP ' . $res->status_line ) unless $res->is_success;
    return ( 1, $res->content );
}

# SM1582: does the configured repository's manifest list each of these layouts?
# Asked by a theme refusal for a layout that is not installed, so it can say
# whether the one-step install is on offer. ONE read, five seconds at most, and
# only on that refusal. Returns a hash ref of name => 1|0, or undef when the
# manifest cannot be read for any reason - the refusal is complete without it.
sub layouts_offered {
    my (@names) = @_;
    my $repo = _layouts_repo();
    return unless _valid_repo($repo);
    my ( $ok, $body ) = eval { _http_get( _raw_base() . '/manifest.json', 5 ) };
    return unless $ok;
    my $data = eval { decode_json($body) };
    return unless ref $data eq 'HASH' && ref $data->{layouts} eq 'ARRAY';
    my %listed = map { ( ref $_ eq 'HASH' && defined $_->{name} ) ? ( $_->{name} => 1 ) : () }
        @{ $data->{layouts} };
    return { map { $_ => ( $listed{$_} ? 1 : 0 ) } @names };
}

# Download a zip to a fresh dir and extract it (with zip-slip guards).
# Returns (1, $extract_dir) or (0, $error).
sub _download_extract {
    my ( $url, $extract_dir ) = @_;
    my ( $ok,  $content )     = _http_get($url);
    return ( 0, "fetch failed ($content)" ) unless $ok;

    make_path($extract_dir);
    my $zip_path = "$extract_dir/pkg.zip";
    open my $zfh, '>:raw', $zip_path or return ( 0, 'cannot write package' );
    print {$zfh} $content;
    close $zfh;

    my $zip = Archive::Zip->new();
    return ( 0, 'cannot read package' )
        unless $zip->read($zip_path) == Archive::Zip::AZ_OK();
    for my $m ( $zip->members ) {
        my $n = $m->fileName;
        return ( 0, "unsafe zip entry: $n" )
            if $n =~ m{\A/} || $n =~ m{(?:^|/)\.\.(?:/|$)};
    }
    return ( 0, 'extraction failed' )
        unless $zip->extractTree( '', "$extract_dir/" ) == Archive::Zip::AZ_OK();
    unlink $zip_path;
    return ( 1, $extract_dir );
}

# Pure resolver: from a decoded manifest pick the layout package + the theme
# package(s) to install. $theme is an explicit choice; $all installs every
# theme; otherwise the layout's default_theme (falling back to its first).
# Returns { ok => 1, layout => {name,package}, themes => [{name,package}...] }
# or { ok => 0, error }.
sub _resolve_manifest_install {
    my ( $manifest, $layout, $theme, $all ) = @_;
    return { ok => 0, error => 'manifest.json has no layouts[]' }
        unless ref $manifest eq 'HASH' && ref $manifest->{layouts} eq 'ARRAY';

    my ($entry) = grep { ( $_->{name} // '' ) eq $layout }
        @{ $manifest->{layouts} };
    return { ok => 0, error => "Layout not in manifest: $layout" }
        unless $entry;
    return { ok => 0, error => "Layout '$layout' has no package in manifest" }
        unless defined $entry->{package} && length $entry->{package};

    my @themes = ref $entry->{themes} eq 'ARRAY' ? @{ $entry->{themes} } : ();
    my @want;
    if ($all) {
        @want = @themes;
    }
    elsif ( defined $theme && length $theme ) {
        my ($t) = grep { ( $_->{name} // '' ) eq $theme } @themes;
        return { ok => 0, error => "Theme '$theme' not listed for layout '$layout'" }
            unless $t;
        @want = ($t);
    }
    else {
        my $def = $entry->{default_theme} // '';
        my ($t) = grep { ( $_->{name} // '' ) eq $def } @themes;
        @want = $t ? ($t) : ( @themes ? ( $themes[0] ) : () );
    }

    return {
        ok     => 1,
        layout => { name => $entry->{name}, package => $entry->{package} },
        themes => [ map { { name => $_->{name}, package => $_->{package} } } @want ],
    };
}

# Fetch + return the catalogue for the browse UI, annotated with what is
# already installed locally.
sub action_layouts_manifest {
    my $repo = _layouts_repo();
    return { ok => 0, error => 'layouts_repo not set or invalid in lazysite.conf' }
        unless _valid_repo($repo);

    my ( $ok, $body ) = _http_get( _raw_base() . '/manifest.json' );
    return { ok => 0,
        error => "Could not fetch manifest.json ($body). The repo must ship a "
            . "manifest.json on the '" . _layouts_ref() . "' branch." }
        unless $ok;

    my $data = eval { decode_json($body) };
    return { ok => 0, error => 'manifest.json is not valid JSON' }
        unless ref $data eq 'HASH' && ref $data->{layouts} eq 'ARRAY';

    my %inst_layout =
        map { $_ => 1 } @{ ( action_layouts_available() || {} )->{layouts} || [] };

    my @out;
    for my $l ( @{ $data->{layouts} } ) {
        my $name = $l->{name};
        next unless defined $name && length $name;
        my %inst_theme;
        if ( $inst_layout{$name} ) {
            %inst_theme = map { $_ => 1 }
                @{ ( action_themes_for_layout($name) || {} )->{themes} || [] };
        }
        push @out, {
            name          => $name,
            version       => $l->{version}       // '',
            default_theme => $l->{default_theme} // '',
            # SM206: pass the catalogue's per-layout purpose through so an agent
            # (or the design pipeline) can choose a base layout without installing
            # and inspecting each. Both are optional in the manifest and degrade
            # to empty; the manifest tolerates their absence.
            description => $l->{description} // '',
            tags        => ( ref $l->{tags} eq 'ARRAY' ? $l->{tags} : [] ),

            # SM373: `kind` too. The catalogue marks a demonstration layout
            # "kind": "demonstration" so a caller choosing a base layout for a
            # real site can filter gallery chrome out, and this passthrough - a
            # hand-written allowlist that predated the key - dropped it on all
            # 23 layouts.
            #
            # It is the field SM337 asked for. Activation warns when a layout
            # renders no navigation, and SM349 measured 1 of 23 doing so; the
            # half that was missing is telling the two apart BEFORE installing,
            # binding and rendering. The catalogue now says which is which and
            # the engine was throwing the answer away.
            #
            # The signal was not lost, only misplaced - explorer is tagged
            # `internal` and `showcase`, so a caller could infer it. But a tag
            # is a convention and `kind` is a contract: anyone can tag a layout
            # `showcase` and mean something else, or omit the tag and still set
            # `kind`. Inference from a tag vocabulary is not the same as reading
            # a declared field, which is the whole of SM203.
            kind      => $l->{kind} // '',
            installed => $inst_layout{$name}
            ? JSON::PP::true() : JSON::PP::false(),
            themes => [
                map {
                    {
                        name      => $_->{name},
                        version   => $_->{version} // '',
                        installed => $inst_theme{ $_->{name} // '' }
                        ? JSON::PP::true() : JSON::PP::false(),
                    }
                } ( ref $l->{themes} eq 'ARRAY' ? @{ $l->{themes} } : () )
            ],
        };
    }

    return { ok => 1, repo => $repo, ref => _layouts_ref(), layouts => \@out };
}

# Install one layout + its theme(s) from the manifest, then (by default)
# activate it. Body: { layout, theme?, all?, activate? }.
sub action_layout_install {
    my ($request_body) = @_;
    my $req = eval { decode_json( $request_body // '{}' ) } // {};

    my $layout = $req->{layout} // '';
    $layout =~ s/[^A-Za-z0-9_-]//g;
    my $theme = $req->{theme};
    $theme =~ s/[^A-Za-z0-9_-]//g if defined $theme;
    my $all    = $req->{all}    ? 1 : 0;
    my $update = $req->{update} ? 1 : 0;
    # SM176: install NEVER auto-activates - not even on a fresh site. Activation
    # is a separate, explicit sysop choice (the Activate button), so installing
    # a layout/theme never switches away from the one currently in use. Only an
    # explicit activate:true opts in.
    my $activate = $req->{activate} ? 1 : 0;
    return { ok => 0, error => 'layout required' } unless length $layout;

    my $repo = _layouts_repo();
    return { ok => 0, error => 'layouts_repo not set or invalid in lazysite.conf' }
        unless _valid_repo($repo);

    return { ok => 0,
        error => 'Archive::Zip not installed (apt-get install libarchive-zip-perl)' }
        unless _have_azip();

    # TLO-2: layouts_repo and layouts_ref, once each. Activation below rewrites
    # only the layout: and theme: lines, so neither can change mid-call.
    my $ref  = _layouts_ref();
    my $base = _raw_base( $repo, $ref );

    my ( $mok, $mbody ) = _http_get("$base/manifest.json");
    return { ok => 0, error => "Could not fetch manifest.json ($mbody)" }
        unless $mok;
    my $manifest = eval { decode_json($mbody) };
    my $plan     = _resolve_manifest_install( $manifest, $layout,
        ( $all ? undef : $theme ), $all );
    return $plan unless $plan->{ok};

    # SM1577: made new by this call, by its resolved path, and removed once
    # below on every way out - a refusal, a success and a die alike.
    my $tmp_dir = Lazysite::Manager::Common::make_working_dir('layout-install');
    return { ok => 0, error => 'Cannot make a working folder' } unless defined $tmp_dir;

    my $refusal;
    my $lr;
    my @themes_installed;
    my @theme_errors;
    my @theme_warnings;    # SM1386
    my $done = eval {

        # 1. Layout package.
        my ( $lok, $ldir ) =
            _download_extract( "$base/$plan->{layout}{package}", "$tmp_dir/layout" );
        unless ($lok) {
            $refusal = { ok => 0, error => "Layout download/extract failed: $ldir" };
            return 1;
        }
        $lr = _install_layout_from_dir( $ldir, $layout, 'layout-install',
            $auth_user, $update );
        unless ( $lr->{ok} ) {
            $refusal = { ok => 0, error => "Layout install failed: $lr->{error}" };
            return 1;
        }

        # 2. Theme package(s).
        for my $t ( @{ $plan->{themes} } ) {
            my $tname = $t->{name};
            my ( $tok, $tdir ) =
                _download_extract( "$base/$t->{package}", "$tmp_dir/theme-$tname" );
            unless ($tok) {
                push @theme_errors, "$tname: download/extract ($tdir)";
                next;
            }
            # The update flag reaches the THEME installer too. Without it an update
            # installed each theme under a dated name beside the one in use, so the
            # layout template updated and its stylesheet did not - reported as
            # success by every surface. See Themes::_install_theme_from_dir.
            my $tr = _install_theme_from_dir( $tdir, 'layout-install', $auth_user, $update );
            if ( $tr->{ok} ) {
                _mirror_theme_assets( $layout, $tname );
                push @themes_installed, $tname;
                push @theme_warnings,   @{ $tr->{warnings} || [] };
            }
            else {
                push @theme_errors, "$tname: $tr->{error}";
            }
        }

        1;
    };
    my $err = $@;
    Lazysite::Manager::Common::remove_working_dir($tmp_dir);
    die $err unless $done;
    return $refusal if $refusal;

    # 3. Activate (atomic; rebuilds the mirror + busts the cache).
    my $primary = ( defined $theme && length $theme ) ? $theme
        : ( $plan->{layout}{name} && grep { $_ eq $layout } @themes_installed )
        ? $layout
        : ( @themes_installed ? $themes_installed[0] : '' );
    my $activated = JSON::PP::false();
    if ( $activate && @themes_installed ) {
        my $ar = action_layout_activate( $layout, { theme => $primary } );
        $activated = $ar->{ok} ? JSON::PP::true() : JSON::PP::false();
    }

    log_event( 'INFO', 'layout-install', 'manifest install',
        repo      => $repo, ref => $ref, layout => $layout,
        themes    => join( ',',  @themes_installed ),
        errors    => join( '; ', @theme_errors ),
        activated => ( $activate ? 1 : 0 ), user => $auth_user );

    return {
        ok               => 1,
        layout           => $layout,
        themes_installed => \@themes_installed,
        theme_errors     => \@theme_errors,
        ( @theme_warnings ? ( theme_warnings => \@theme_warnings ) : () ),
        active_theme => $primary,
        activated    => $activated,

        # SM1378: the install's engine note travels to the caller, as the
        # activation's does; activation, when asked for, says it again.
        ( $lr->{requires}        ? ( requires => $lr->{requires} ) : () ),
        ( defined $lr->{warning} ? ( warning  => $lr->{warning} )  : () ),
    };
}

# Copy each release-relative file into the target layout, making the parent
# directory the component paths need. The update branch and the fresh-install
# branch do exactly this and differ only in the words they use when a copy
# fails, so those travel in. Returns undef on success, or the caller's own
# error hash.
sub _copy_rel_files {
    my ( $src_dir, $target_dir, $rel_files, $action_label, $layout_name,
        $log_message, $verb ) = @_;
    for my $f (@$rel_files) {
        make_path( dirname("$target_dir/$f") );
        my $rc = system( 'cp', "$src_dir/$f", "$target_dir/$f" );
        if ( $rc != 0 ) {
            log_event( 'ERROR', $action_label, $log_message,
                file => $f, layout => $layout_name, rc => ( $rc >> 8 ) );
            return { ok => 0,
                error => "$verb failed (cp $f to layout $layout_name)" };
        }
    }
    return undef;
}

sub _install_layout_from_dir {
    my ( $layout_source, $layout_name, $action_label, $user, $force ) = @_;

    return { ok => 0, error => 'missing layout.tt in release' }
        unless -f "$layout_source/layout.tt";

    my $target_dir = _lz() . "/layouts/$layout_name";

    # SM1378: the engine the release says it needs, read from the release
    # itself (the copy being installed, not one already on disk), and carried
    # on every success below - a warning, never a refusal (as SM337).
    my ( $requires, $engine_note ) =
        layout_engine_requirement( $layout_source, _lz(), $layout_name );
    my $done = sub {
        my $r = { ok => 1, @_ };
        $r->{requires} = { lazysite => $requires } if defined $requires;
        $r->{warning}  = $engine_note if defined $engine_note;
        log_event( 'WARN', $action_label, 'layout requires a newer engine',
            layout => $layout_name, requires => $requires )
            if defined $engine_note;
        return $r;
    };

    # Collect the release's layout files: the root files (layout.tt, optional
    # layout.json) and the optional components/ subtree (D035 content
    # components). themes/ is handled separately by the theme walker. Component
    # files are carried as relative paths (components/<...>) so the compare and
    # copy logic below treats them like any other file.
    my @rel_files;
    opendir my $sh, $layout_source
        or return { ok => 0, error => 'Cannot read layout source dir' };
    for my $f ( sort readdir $sh ) {
        next if $f =~ /^\./;
        next if $f eq 'themes';
        my $src = "$layout_source/$f";
        if ( -f $src ) {
            push @rel_files, $f;
        }
        elsif ( -d $src && $f eq 'components' ) {
            push @rel_files, map { "components/$_" } _list_files_rel($src);
        }
    }
    closedir $sh;

    # Compare files. If the target directory exists AND every
    # release file is present AND byte-identical, it's a no-op.
    # If anything differs, refuse.
    if ( -d $target_dir ) {
        my @differs;
        for my $f (@rel_files) {
            my $src = "$layout_source/$f";
            my $dst = "$target_dir/$f";
            unless ( -f $dst ) {
                push @differs, $f;
                next;
            }
            # Cheap byte compare.
            my $sb = _slurp_bytes($src);
            my $db = _slurp_bytes($dst);
            if ( !defined $sb || !defined $db || $sb ne $db ) {
                push @differs, $f;
            }
        }
        if (@differs) {
            unless ($force) {
                return { ok => 0,
                    error => 'already installed and differs; refusing to overwrite ('
                        . join( ', ', @differs ) . '). Re-install with update to '
                        . 'overwrite.' };
            }
            # SM756: an update is built BESIDE the layout and switched in, never
            # written into the directory being rendered. The staging copy is the
            # current layout - themes/ and all, so the site's installed and
            # edited themes travel unchanged - with the release's files laid
            # over it; then two renames: the old directory steps aside (kept as
            # the snapshot when it was edited, removed when pristine) and the
            # staged one takes its name. A request between the renames finds
            # nothing for a microsecond; it never finds half of each.
            my $staging = _staging_for($target_dir);
            system( 'rm', '-rf', $staging ) if -e $staging;
            my $rc = system( 'cp', '-r', $target_dir, $staging );
            if ( $rc != 0 ) {
                system( 'rm', '-rf', $staging );
                log_event( 'ERROR', $action_label, 'cp layout (stage) failed',
                    layout => $layout_name, rc => ( $rc >> 8 ) );
                return { ok => 0, error => "Update failed (staging layout $layout_name)" };
            }
            if ( my $e = _copy_rel_files( $layout_source, $staging, \@rel_files,
                    $action_label, $layout_name, 'cp layout (update) failed',
                    'Update' ) )
            {
                system( 'rm', '-rf', $staging );
                return $e;
            }
            my $keep = _snapshot_wanted( _lz() . "/layouts", $layout_name );
            my ( $ok, $err ) = _swap_in( $staging, $target_dir, $keep );
            unless ($ok) {
                system( 'rm', '-rf', $staging );
                log_event( 'ERROR', $action_label, 'layout switch failed',
                    layout => $layout_name, error => $err );
                return { ok => 0, error => "Update failed (switching layout $layout_name in)" };
            }
            _prune_backups( _lz() . "/layouts", $layout_name );
            # SM1141 (checked when the SM1134 slices were stacked): the renders made
            # with the old version go too. A cached page is checked against its
            # source, the conf, the nav, its section indexes, the engine and its
            # includes, never the layout file, so an update switched in under the
            # same name kept every cached page in the old layout - one that added
            # `visitor.in_profile` to hold a block back from outside addresses went on
            # serving the block to everyone. Activation drops them for the same
            # reason; an update is the same change of chrome without the pointer move.
            Lazysite::Manager::Themes::invalidate_html_cache();
            log_event( 'INFO', $action_label, 'layout updated',
                name => $layout_name, files => join( ',', @differs ), user => $user );
            return $done->( action => 'updated' );
        }
        return $done->( action => 'already_installed' );
    }

    # New install.
    make_path($target_dir);
    if ( my $e = _copy_rel_files( $layout_source, $target_dir, \@rel_files,
            $action_label, $layout_name, 'cp layout failed', 'Install' ) )
    {
        return $e;
    }

    log_event( 'INFO', $action_label, 'layout installed',
        name => $layout_name, files => join( ',', @rel_files ),
        user => $user );

    return $done->( action => 'installed' );
}

# Recursively list regular files under $base as paths relative to $base.
sub _list_files_rel {
    my ( $base, $prefix ) = @_;
    $prefix //= '';
    my @out;
    opendir my $dh, $base or return @out;
    for my $e ( sort readdir $dh ) {
        next if $e =~ /^\./;
        my $full = "$base/$e";
        my $rel  = length $prefix ? "$prefix/$e" : $e;
        if    ( -f $full ) { push @out, $rel }
        elsif ( -d $full ) { push @out, _list_files_rel( $full, $rel ) }
    }
    closedir $dh;
    return @out;
}

sub _slurp_bytes {
    my ($path) = @_;
    open my $fh, '<:raw', $path or return undef;
    my $data = do { local $/; <$fh> };
    close $fh;
    return $data;
}

1;
