package Lazysite::Manager::Nav;
# SM318: ONE implementation of the site navigation, for both surfaces.
#
# The control API and MCP each had their own. They were not equivalent, and the
# MCP one was the poorer of the two:
#
#                              control API        MCP (before)
#   per-domain nav_file        yes, `host`        hard-coded lazysite/nav.conf
#   reports `inherited`        yes                no
#   content history (SM085)    explicit commit    via the generic file save
#   cache invalidation (SM168) yes, with a count  NONE
#
# The reported defect was the first row: `read_nav` and `set_nav` refused a
# `host`, so an MCP-only account holding manage_nav could not manage navigation
# for any domain except the primary - on an instance whose headline feature is
# many first-class domains (SM151). That refusal is good behaviour (SM278) and it
# was also the whole problem: the agent is told plainly that the thing it needs
# cannot be expressed.
#
# The LAST row was not reported and is worse. The nav is baked into every page's
# rendered HTML, so a nav change is invisible on the live site until each page
# re-renders. SM168 taught the control API to bust the cache and report how many
# pages it refreshed, so the UI could confirm the change was PUBLISHED rather
# than merely saved. An MCP nav edit did none of that: it returned ok:1 and the
# site carried on serving the old menu. That is this project's recurring defect,
# and nobody found it from outside because the file really had been written.
#
# So this is not "add a host parameter". Two implementations of one operation
# will always drift, and the drift is silent by construction - each surface is
# individually consistent. SM301 established the answer when the gap ran the
# other way: one implementation serves both channels, so they cannot answer
# differently.
#
# Context ($DOCROOT, $LAZYSITE_DIR, $auth_user) is set by the caller, as every
# other Manager module does.
use strict;
use warnings;
use File::Basename            qw(dirname);
use File::Path                qw(make_path);
use Lazysite::Manager::Common qw(write_file_checked refusal_detail caller_may_reach_domain
    domain_reach_refusal);
use Lazysite::Manager::Themes qw(action_cache_invalidate);
use Lazysite::Paths           ();
use Lazysite::Util            ();
use Exporter 'import';

our @EXPORT_OK = qw(action_nav_read action_nav_save _nav_conf_info _nav_conf_path
    resolved_nav_files nav_write_refusal nav_file_reach_refusal nav_url_refusal);

our $DOCROOT;
our $LAZYSITE_DIR;
our $auth_user;


sub _nav_conf_info {
    local $_;    # SM420: while(<>) assigns the GLOBAL $_
    my ($host) = @_;
    $host = lc( $host // '' );
    $host = '' if $host eq '(default)';

    my $base = 'lazysite/nav.conf';
    my $over;
    my $conf = "$LAZYSITE_DIR/lazysite.conf";
    if ( -f $conf and open my $fh, '<:utf8', $conf ) {
        while (<$fh>) {
            if (/^nav_file\s*:\s*(.+)/) { ( my $v = $1 ) =~ s/^\s+|\s+$//g; $base = $v if length $v }
            elsif ( length $host
                && /^alias\.\Q$host\E\.nav_file\s*:\s*(.+)/ )
            {
                ( my $v = $1 ) =~ s/^\s+|\s+$//g;
                $over = $v if length $v;
            }
        }
        close $fh;
    }
    my $rel       = defined $over ? $over : $base;
    my $inherited = defined $over ? 0     : ( length $host ? 1 : 0 );

    # SM850: `lazysite/...` is the engine tree, wherever it is - the file the
    # processor renders with (its _nav_file_for asks the same rule).
    return ( Lazysite::Paths::site_path( $DOCROOT, $rel ), $rel, $inherited, $base );
}

sub _nav_conf_path {
    my ($host) = @_;
    my ($path) = _nav_conf_info($host);
    return $path;
}

# SM581: the paths that ARE a navigation on this instance.
#
# A nav lives where the domain's nav_file says: <nav_file> for the primary
# (default lazysite/nav.conf), <alias.<host>.nav_file> for a
# domain given its own. Every other path is content - INCLUDING one spelled to
# look like a nav, which is the whole defect: a file at
# <content-root>/lazysite/nav.conf is accepted, inert, and reported exactly like
# the write that would have worked.
#
# Derived from domains_list rather than a second parse of lazysite.conf, so
# inheritance and per-alias overrides resolve the way _nav_conf_info resolves
# them and the two readers cannot drift apart.
#
# Returns { <docroot-relative path> => [ host, ... ] }; the primary is ''. Fails
# safe: a conf that cannot be read answers with the default nav alone, which is
# the answer this had before it knew about domains.
sub resolved_nav_files {
    my $r = do {
        require Lazysite::Manager::Domains;
        no warnings 'once';
        local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
        eval { Lazysite::Manager::Domains::domains_list() };
    };
    my @rows = ( ref $r eq 'HASH' && $r->{ok} ) ? @{ $r->{domains} || [] } : ();
    @rows = ( { host => '', is_primary => 1 } ) unless @rows;

    my %by_rel;
    for my $d (@rows) {
        my $rel = $d->{nav_file} // '';
        $rel =~ s/^\s+|\s+$//g;
        $rel =~ s{^/+}{};
        $rel = 'lazysite/nav.conf' unless length $rel;
        push @{ $by_rel{$rel} }, ( $d->{is_primary} ? '' : lc( $d->{host} // '' ) );
    }
    return \%by_rel;
}

# SM581: refuse a write that LOOKS like a navigation and is not one.
#
# The incident: the site agent wrote /sites/xisl/lazysite/nav.conf, was told
# created:1 with a full cache rebuild, and the live nav did not change. The
# blocklist keys on a LEADING `lazysite/`, so the primary's nav is governed
# there and one under a content root is not seen at all.
#
# ONE shape is refused - a path ending `lazysite/nav.conf` - and a REFUSAL is
# affordable precisely because the legitimate set is enumerable:
# resolved_nav_files names every path that is a nav, each of them is let
# through, and that includes a domain whose nav_file genuinely sits at this
# shape. What is left is a file nothing reads, so a warning attached to a
# success would be the same trap with a footnote.
#
# The message has to be actionable on its own, because the thing it replaces
# looked like success: it names set_nav, its `host` argument, and the domain
# that owns the content root the caller was writing into.
#
# Returns the message, or undef when the write is fine.
sub nav_write_refusal {
    my ($rel) = @_;
    return unless defined $rel && length $rel;
    $rel =~ s{^/+}{};
    return unless $rel =~ m{(?:^|/)lazysite/nav\.conf$};

    my $navs = resolved_nav_files();
    return if $navs->{$rel};

    my %nav_of;
    for my $path ( keys %$navs ) {
        $nav_of{$_} = $path for @{ $navs->{$path} };
    }

    my ($host) = do {
        require Lazysite::Manager::Domains;
        no warnings 'once';
        local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
        eval { Lazysite::Manager::Domains::host_for_path($rel) };
    };
    $host = '' unless defined $host;

    my $why = "$rel is not the navigation for any configured domain. A file at "
        . 'this path is ordinary content: it saves, it reads back, and nothing '
        . 'ever renders it.';

    if ( length $host ) {
        my $theirs = $nav_of{$host} // 'lazysite/nav.conf';
        my $err    = "$why It sits under the content root of $host, whose navigation "
            . "resolves to $theirs. Change a site's navigation with set_nav and "
            . "its `host` argument - set_nav with host: $host - which resolves "
            . 'that domain\'s nav_file for you.';
        return wantarray
            ? ( $err, refusal_detail( 'nav-not-here', "$rel is not $host\'s navigation ($theirs is)", "set_nav with host: $host" ) )
            : $err;
    }

    my $known = join ', ', sort keys %$navs;
    my $err   = "$why Change a site's navigation with set_nav and its `host` "
        . 'argument, or omit `host` for the primary site; set_nav resolves the '
        . "domain's nav_file for you. The navigation files this instance "
        . "actually reads are: $known.";
    return wantarray
        ? ( $err, refusal_detail( 'nav-not-here', "$rel is no configured domain's navigation", 'set_nav, with host for a secondary domain' ) )
        : $err;
}

# SM976: A NAVIGATION BELONGS TO THE DOMAINS THAT RENDER IT. A caller confined to
# one domain read and replaced another's through nav-read/nav-save, read_nav/
# set_nav and a WebDAV PUT of its file, because none of them asked about the
# host. Reading needs the caller to reach one domain the file serves; writing
# needs every one of them, because a nav file shared by inheritance changes
# every site that inherits it. %who is the caller as
# Lazysite::Manager::Common::caller_may_reach_domain takes it.
#
# Returns the refusal, or undef.
sub nav_file_reach_refusal {
    my ( $rel, $mode, %who ) = @_;
    $rel //= '';
    $rel =~ s{^/+}{};
    my @hosts = @{ resolved_nav_files()->{$rel} || [] };
    return undef unless @hosts;    # not a navigation: the path rules apply
    my @mine = grep { caller_may_reach_domain( %who, host => $_ ) } @hosts;
    return undef if ( $mode // 'read' ) eq 'write' ? @mine == @hosts : @mine;
    my ($theirs) = grep { !caller_may_reach_domain( %who, host => $_ ) } @hosts;
    my $r = domain_reach_refusal( %who, host => $theirs );
    $r->{error} = "$rel is the navigation of "
        . join( ', ', map { length $_ ? $_ : 'the primary site' } @hosts )
        . '. ' . $r->{error}
        if $r;
    return $r;
}

# P23 (WORK-PLAN-0154, ruled 2026-10-12): A NAV ADDRESS CANNOT RUN SCRIPT. The
# nav parser stored `javascript:` as written, and every layout puts a nav
# entry's url in an href. Refused at write - here for nav-save and set_nav,
# and by Manager::Files and WebDAV for a write of a nav file - and neutralised
# at render (the processor's parse_nav renders it as `#`, logged). The rule is
# the render's `| url_safe` (SM970): no scheme, or http, https, mailto, tel;
# Lazysite::Util::unsafe_link_scheme is its marked copy.
#
# Returns ( message, detail ) for a refusal, or nothing.
sub nav_url_refusal {
    my ( $rel, $text ) = @_;
    my $bad = Lazysite::Util::nav_unsafe_entries($text);
    return unless @$bad;
    my $list = join '; ', map { "line $_->{line} '$_->{label}' ($_->{scheme}:)" } @$bad[ 0 .. ( $#$bad < 4 ? $#$bad : 4 ) ];
    $list .= sprintf( '; and %d more', @$bad - 5 ) if @$bad > 5;
    my $err = ( $rel // 'the navigation' ) . ': '
        . ( @$bad == 1 ? 'a nav entry links' : scalar(@$bad) . ' nav entries link' )
        . " to an address whose scheme can run script or is not a web address - $list. "
        . 'A nav address is a path (/about), an http or https address, mailto: or tel:.';
    return ( $err, refusal_detail( 'nav-unsafe-url',
            ( @$bad == 1 ? 'an entry' : scalar(@$bad) . ' entries' ) . ' with an unsafe scheme',
            'use a path, http(s), mailto: or tel:' ) );
}

sub action_nav_read {
    local $_;    # SM420: while(<>) assigns the GLOBAL $_
    my ( $host, %who ) = @_;
    my $name = delete $who{name};    # SM688: a named nav; the caller's reach is the rest
    if ( my $r = domain_reach_refusal( %who, host => ( $host // '' ) ) ) { return $r } # SM976
    my ( $path, $rel, $inherited ) = _nav_conf_info($host);
    if ( defined $name && length $name ) {
        my $why = named_nav_refusal( $name, $host );
        return { ok => 0, kind => 'nav-name', error => $why } if $why;
        ( $path, $rel, $inherited ) = ( named_nav_path($name), "lazysite/navs/$name.conf", 0 );
    }
    my @items;

    if ( -f $path ) {
        # SM976 Q15k (ruled 2026-10-10, "Fix both" (2)): A NAV FILE THAT IS NOT
        # UTF-8 ANSWERS THE ENCODING ERROR, NAMING IT. Read through the lax
        # :utf8 layer, its malformed bytes reached the labels and the JSON
        # encoder died: MCP read_nav answered "Tool error: read_nav" and the
        # control API's nav-read no body at all. The bytes are judged as read,
        # after the reach rule above, and decoded only once they are UTF-8.
        open my $raw, '<:raw', $path or return { ok => 0, error => "Cannot read nav" };
        my $bytes = do { local $/; <$raw> } // '';
        close $raw;
        if ( my ( $err, $why ) = Lazysite::Manager::Common::page_read_refusal( $rel, $bytes,
                remedy => 'replace it with set_nav, which writes it as UTF-8, or save the file '
                    . 'as UTF-8 (iconv -t UTF-8) and write it whole over WebDAV',
                remedy_short => 'replace it with set_nav, or save it as UTF-8' ) )
        {
            return { ok => 0, kind => 'page-encoding-refused', path => $rel, error => $err,
                audit_detail => $why };
        }
        open my $fh, '<:utf8', \$bytes or return { ok => 0, error => "Cannot read nav" };
        my $current_parent = -1;
        while (<$fh>) {
            chomp;
            next if /^\s*#/ || /^\s*$/;

            my $is_child = /^\s+/;
            s/^\s+|\s+$//g;

            my ( $rest, $who ) = Lazysite::Util::nav_split_who($_);
            my ( $label, $url ) = split /\s*\|\s*/, $rest, 2;
            $label //= '';
            $url   //= '';
            $who   //= '';
            $label =~ s/^\s+|\s+$//g;
            $url   =~ s/^\s+|\s+$//g;
            $who   =~ s/^\s+|\s+$//g;
            next unless length $label;

            # SM688: `who` is the item's own gate as written (`@staff, alice`),
            # blank when it has none. A child shows the gate it inherits only
            # at render; here it is what the file says.
            if ( $is_child && $current_parent >= 0 ) {
                push @{ $items[$current_parent]{children} },
                    { label => $label, url => $url, who => $who };
            } else {
                push @items, { label => $label, url => $url, who => $who, children => [] };
                $current_parent = $#items;
            }
        }
        close $fh;
    }

    # Return the DOCROOT-RELATIVE path only - never the server-absolute one. The
    # absolute path leaked the filesystem layout + the system username to token
    # clients (e.g. /home/<user>/web/.../nav.conf). $rel is the relative form,
    # same value already carried in nav_file.
    return { ok => 1, items => \@items, path => $rel,
        nav_file => $rel, inherited => $inherited,
        navs     => [ named_nav_names() ] };    # SM688: the navs the editor lists
}

# SM688: named navs - `lazysite/navs/<name>.conf`, the nav.conf format, placed
# anywhere with [% navs.<name>.html %]. They belong to the primary site (and the
# domains that inherit its nav): written and read with no `host`.
sub named_nav_path { return "$LAZYSITE_DIR/navs/$_[0].conf" }

sub named_nav_names {
    my $dir = "$LAZYSITE_DIR/navs";
    return () unless -d $dir;
    opendir( my $dh, $dir ) or return ();
    my @n = sort grep { /\A[a-z][a-z0-9-]{0,31}\z/ } map { /\A(.+)\.conf\z/ ? $1 : () } readdir $dh;
    closedir $dh;
    return @n;
}

# The refusal for a nav name (and the host it is asked for), or undef.
sub named_nav_refusal {
    my ( $name, $host ) = @_;
    return 'A named nav is the primary site\'s: leave `host` out. (A domain with its own nav_file keeps its own menu.)'
        if defined $host && length $host && lc($host) ne '(default)';
    return "'$name' is not a nav name: use lowercase letters, digits and hyphens, starting with a letter, at most 32 - it becomes the CSS class nav-$name."
        unless $name =~ /\A[a-z][a-z0-9-]{0,31}\z/;
    return "'main' is the site's own menu (lazysite/nav.conf): leave `name` out to edit it."
        if $name eq 'main';
    return undef;
}

# One item's gate as the file holds it: principals as an ACL read list names
# them. Returns ( text, error ); an empty string is no gate.
sub nav_who_text {
    my ($raw) = @_;
    return ( '', undef ) unless defined $raw && $raw =~ /\S/;
    my @p;
    for my $e ( split /\s*,\s*/, $raw ) {
        $e =~ s/^\s+|\s+$//g;
        next unless length $e;
        return ( '', "'$e' is not a user or group name: write \@group for a group, or a user name, separated by commas." )
            unless $e =~ /\A\@?[A-Za-z0-9_.\-]+\z/;
        push @p, $e;
    }
    return ( join( ', ', @p ), undef );
}

# SM443: REFUSE rather than silently writing the shared file.
#
# The incident: an operator set a domain's nav_file, confirmed it with
# nav-read, called nav-save naming that host - and the NEIGHBOURING site's
# navigation was replaced. The host had gone in the query string while
# nav-save read it from the body, so $host arrived empty and
# _nav_conf_path('') resolved to the shared lazysite/nav.conf. ok was
# returned. The neighbour was a site handed to another party that morning.
#
# The plumbing half is fixed at the dispatcher (host is now read from either
# place). This is the half that matters more: AN ABSENT OR UNUSABLE HOST MUST
# NOT MEAN "THE SHARED FILE". That is a destructive default on the one
# operation that can affect every domain at once, and a refusal would have
# turned the whole incident into a message.
#
# Three cases, and only the first writes the shared file:
#   no host at all      - the caller means the primary. Unchanged.
#   host inherits       - REFUSED. Writing here would rewrite the primary's
#                         nav and every domain inheriting it, which is never
#                         what "save THIS domain's nav" means.
#   host not registered - REFUSED. Nothing to write, and falling back to the
#                         base file is how the incident happened.
sub action_nav_save {
    my ( $items, $host, %who ) = @_;
    my $name = delete $who{name};    # SM688: a named nav; the caller's reach is the rest
    $host = '' unless defined $host;
    $host =~ s/^\s+|\s+$//g;
    $host = '' if lc($host) eq '(default)';
    $name = undef unless defined $name && length $name;
    if ( defined $name ) {
        my $why = named_nav_refusal( $name, $host );
        return { ok => 0, kind => 'nav-name', error => $why } if $why;
    }

    if ( length $host ) {
        require Lazysite::Manager::Domains;
        no warnings 'once';
        local $Lazysite::Manager::Domains::DOCROOT = $DOCROOT;
        unless ( Lazysite::Manager::Domains::known_domain_host( lc $host ) ) {
            return { ok => 0, kind => 'unknown-domain',
                error => "Not a configured domain: $host. Refusing to fall back "
                    . 'to the shared navigation - that would change the primary '
                    . 'site and every domain inheriting it.' };
        }
        my ( undef, $rel, $inherited ) = _nav_conf_info($host);
        if ($inherited) {
            return { ok => 0, kind => 'inherits-nav',
                error => "$host INHERITS its navigation from the primary "
                    . "($rel). Saving here would rewrite that file and change "
                    . 'every domain inheriting it, including sites that are not '
                    . "yours to change. Give $host its own nav_file first "
                    . '(Domains -> Navigation menu), then save again. To edit '
                    . 'the primary deliberately, save with no host.' };
        }
    }

    # SM976: the domain named, then every domain this file is the navigation of.
    if ( my $r = domain_reach_refusal( %who, host => $host ) ) { return $r }
    my ( $path, $nav_file ) = _nav_conf_info($host);
    if ( my $r = nav_file_reach_refusal( $nav_file, 'write', %who ) ) { return $r }

    # SM688: a named nav is its own file; the reach above was asked of the
    # primary's nav, which is the set of domains that share it.
    if ( defined $name ) {
        $path     = named_nav_path($name);
        $nav_file = "lazysite/navs/$name.conf";
        if ( !@{ $items || [] } ) {    # no items removes the nav
            if ( -f $path ) { unlink $path or return { ok => 0, error => "Cannot remove nav: $!" } }
            my $inv = action_cache_invalidate('*');
            return { ok => 1, removed => 1, cache_cleared => ( ref $inv eq 'HASH' ? ( $inv->{count} // 0 ) : 0 ) };
        }
    }

    my $content = "# lazysite navigation\n";
    $content .= "# Format: Label | /url   (optionally: Label | /url | who: \@group, user)\n";
    $content .= "# Indent child items with any whitespace\n\n";

    for my $item (@$items) {
        my $label = $item->{label} // '';
        my $url   = $item->{url}   // '';
        $label =~ s/^\s+|\s+$//g;
        $url   =~ s/^\s+|\s+$//g;
        next unless length $label;
        my ( $who, $werr ) = nav_who_text( $item->{who} );
        return { ok => 0, kind => 'nav-who', error => "'$label': $werr" } if $werr;

        if ( length $who ) {
            $content .= "$label | $url | who: $who\n";
        } elsif ( length $url ) {
            $content .= "$label | $url\n";
        } else {
            $content .= "$label\n";
        }

        for my $child ( @{ $item->{children} // [] } ) {
            my $cl = $child->{label} // '';
            my $cu = $child->{url}   // '';
            $cl =~ s/^\s+|\s+$//g;
            $cu =~ s/^\s+|\s+$//g;
            next unless length $cl;
            my ( $cw, $cerr ) = nav_who_text( $child->{who} );
            return { ok => 0, kind => 'nav-who', error => "'$cl': $cerr" } if $cerr;
            $content .= "  $cl | $cu" . ( length $cw ? " | who: $cw" : q{} ) . "\n";
        }
    }

    # P23: refused before anything is written.
    if ( my ( $err, $why ) = nav_url_refusal( $nav_file, $content ) ) {
        return { ok => 0, kind => 'nav-unsafe-url', error => $err, audit_detail => $why };
    }

    my $dir = dirname($path);
    make_path($dir) unless -d $dir;
    my ( $wok, $werr ) = write_file_checked( $path, $content );
    return { ok => 0, error => "Cannot write nav: $werr" } unless $wok;

    # SM085: nav.conf is one of the two versioned config files - a nav save is
    # a content-history commit (instant no-op when git history is off).
    ( my $nav_rel = $path ) =~ s{^\Q$DOCROOT\E/+}{};
    require Lazysite::Git;
    Lazysite::Git::commit_paths( $DOCROOT, $auth_user, "edit $nav_rel", $nav_rel );

    # SM168: the nav is baked into every page's rendered HTML, so a nav change is
    # invisible on the live site until each page re-renders. Theme/layout changes
    # already bust the render cache; do the same here so the new menu takes effect
    # right away, and report how many cached pages were refreshed so the UI can
    # confirm the change is published (not just saved to the file).
    my $inv = action_cache_invalidate('*');
    return { ok => 1, cache_cleared => ( ref $inv eq 'HASH' ? ( $inv->{count} // 0 ) : 0 ) };
}
1;
