package main;

# lazysite-processor/extensions.pm - what an enabled extension's declaration
# gives a page: its assets, its components and its template variables.
#
# SM1369 X5, the asset part of H-10 (ruling 55, tmp/proposal-extension-hooks.md).
# Core names no extension (t/lint/321): what the Odoo helper, its sign-in
# component and its "Signed in as" banner needed from the processor is now read
# from the hook index the manager writes (lazysite/extensions.index.json, X1)
# from the descriptors of the ENABLED extensions, and any extension can declare
# the same three things:
#
#   assets        [ { file, inject_when, alias, attrs } ]: a file in the payload's
#                 assets/, served at /assets/<id>-<file> (and at its alias) on
#                 every domain, and added to a page whose rendered markup carries
#                 the attribute inject_when names - once, before the last </body>,
#                 with the data attributes the attrs function answers;
#   components    [ { file } ]: a ::: <name> component in the payload's
#                 templates/components/, found after the layout's and the
#                 engine's own;
#   template_vars [ { name, render } ]: a layout variable, rendered by the
#                 extension's function when - and only when - a template asks.
#
# HOLDS   _extension_index (the index, memoised on the file's identity),
#         _extension_entries (its entries, of the extensions on now),
#         _extension_asset (an asset by request path), _serve_extension_asset,
#         _inject_extension_assets, _extension_template_vars,
#         _extension_component_dirs, _extension_component_dir, _warm_endpoint
#         (SM1369 X5, H-5: a declared warm endpoint, for the front door),
#         _extension_page, _extension_page_refused and _extension_page_real
#         (SM1369 X6, H-8: a manager page an extension ships),
#         _extension_site_page, _site_page_answer (SM1589), _site_page_base and _extension_site_page_real
#         (SM1587: a public page an extension ships, at a path its function answers),
#         _call_extension_hook (the one door to an extension's own code), and
#         the identity providers' (X4): _identity_providers, _provider_on,
#         _provider_signin_page, _provider_signin_paths, _identity_template_vars.
# OWNS    which extension files the processor serves, injects, includes or
#         renders: only what the index names, only while the extension and
#         everything it requires is on, only from the payload the index names.
# CALLS   _enabled_extensions, _lazysite_version, _esc_html, _security_headers,
#         _timing_header, _static_cache_control, _lazy_lib, log_event,
#         _site_grants_manager, _request_identity, _groups_grant_cap, _cap_groups,
#         _system_page_names (the script's),
#         resolve_site_vars, forbidden, realpath (the script and its parts);
#         decode_json (imported by the script's `use`, before its parts load).
# READS   $DOCROOT, $LAZYSITE_DIR, %ACCESS_REC, %STATIC_CT (the script's, `our`
#         there).
#
# A PART OF THE PROCESSOR, NOT A MODULE (SM944). It is package main, required by
# absolute path from lazysite-processor.pl's BEGIN and loads nothing: ADR 0001
# keeps the render path free of the Lazysite:: tree. The index is read here as
# JSON, module-free (R-4 of the proposal); an extension's FUNCTION is reached
# through Lazysite::Extensions::Hooks::call_hook, loaded on first use by
# _lazy_lib as the identity reader is, and only for a page that asks for a
# variable or carries a region the attrs function serves. call_hook is what
# checks, at the call, that the extension is on and that the module is the
# extension's own (G-1); a hook that fails answers nothing (G-9).
#
# THE ENABLED LIST IS READ AGAIN HERE (_enabled_extensions): the index holds
# only enabled extensions when it is written, and a disable rebuilds it, but an
# index a failed write left behind must not serve a disabled extension's file.
use strict;
use warnings;

our ( $DOCROOT, $LAZYSITE_DIR, %ACCESS_REC, %STATIC_CT );

# The index, memoised per process on the file's identity (device, inode, size,
# mtime): the manager renames a new file into place, so a rebuild is a new
# inode. Absent is a site with no hooks and nothing to serve. One that cannot
# be read or decoded serves nothing either, after a WARN: an index nobody can
# read runs nothing, which is the closed side (Lazysite::Extensions::Hooks reads
# it the same way for a hook call; t/unit/extensions/76 holds the two readers
# to one answer).
my %INDEX_MEMO;
my $INDEX_FILE = 'extensions.index.json';    # as Lazysite::Extensions::Hooks names it

sub _extension_index {
    my $path = "$LAZYSITE_DIR/$INDEX_FILE";
    my @st   = stat $path;
    unless (@st) {
        %INDEX_MEMO = ();
        return {};
    }
    my $sig = join ':', @st[ 0, 1, 7, 9 ];
    return $INDEX_MEMO{index} if %INDEX_MEMO && $INDEX_MEMO{sig} eq $sig;
    my %ext;
    if ( open my $fh, '<:raw', $path ) {
        my $raw = do { local $/; <$fh> };
        close $fh;
        my $got = eval { decode_json($raw) };
        if ( ref $got eq 'HASH' && ( $got->{format} // 0 ) == 1 && ref $got->{extensions} eq 'HASH' ) {
            %ext = %{ $got->{extensions} };
        }
        else {
            log_event( 'WARN', 'extension-hook',
                'the hook index is not one this engine reads - nothing it names is served until it is rebuilt',
                file => $path );
        }
    }
    else {
        log_event( 'WARN', 'extension-hook', 'the hook index cannot be read', file => $path, error => "$!" );
    }
    %INDEX_MEMO = ( sig => $sig, index => \%ext );
    return \%ext;
}

# The index's entries of the extensions that are ON NOW, with everything they
# require on too: ( [ id, entry ], ... ) in id order. Memoised with the index
# on the conf's identity as well, so a request asks each file once.
my %ENTRIES_MEMO;

sub _extension_entries {
    my $idx = _extension_index();
    return [] unless %$idx;
    my @cs  = stat "$LAZYSITE_DIR/lazysite.conf";
    my $sig = join ':', ( $INDEX_MEMO{sig} // '' ), @cs ? @cs[ 0, 1, 7, 9 ] : ('none');
    return $ENTRIES_MEMO{entries} if %ENTRIES_MEMO && $ENTRIES_MEMO{sig} eq $sig;
    my $on = _enabled_extensions();
    my @e;
    for my $id ( sort keys %$idx ) {
        my $e = $idx->{$id};
        next unless ref $e eq 'HASH' && ref $e->{hooks} eq 'HASH' && $on->{ $e->{key} // '' };
        next if grep { !$on->{$_} } @{ ref $e->{requires_keys} eq 'ARRAY' ? $e->{requires_keys} : [] };
        push @e, [ $id, $e ];
    }
    %ENTRIES_MEMO = ( sig => $sig, entries => \@e );
    return \@e;
}

sub _entry_list {
    my ( $e, $kind ) = @_;
    my $v = $e->{hooks}{$kind};
    return grep { ref $_ eq 'HASH' } @{ ref $v eq 'ARRAY' ? $v : [] };
}

# A file name as the validator accepted it: one name, an extension, no path.
sub _extension_file_ok {
    my ($f) = @_;
    return defined $f && !ref $f && $f =~ /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.[A-Za-z0-9]+\z/ ? 1 : 0;
}

# The declared asset a request path names - /assets/<id>-<file>, or an alias -
# as { id, asset, path }, or undef. The path is inside the payload the index
# names, by construction: the id is the index's key, the file a plain name.
sub _extension_asset {
    my ($uri) = @_;
    return undef unless defined $uri;
    $uri =~ s/\?.*\z//;
    return undef unless $uri =~ m{\A/assets/[^/]+\z};
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && $e->{payload} =~ m{\A/};
        for my $a ( _entry_list( $e, 'assets' ) ) {
            next unless _extension_file_ok( $a->{file} );
            next
                unless $uri eq "/assets/$id-$a->{file}"
                || ( defined $a->{alias} && !ref $a->{alias} && $uri eq $a->{alias} );
            return { id => $id, asset => $a, path => "$e->{payload}/assets/$a->{file}" };
        }
    }
    return undef;
}

# Serve a declared asset from the extension's payload. Returns 1 when it
# answered. A type the engine does not serve as a static, a file that is gone
# or is a link, or one that cannot be read, is not found - as the index build
# would have refused it - and the reason is logged.
sub _serve_extension_asset {
    my ($uri) = @_;
    my $hit   = _extension_asset($uri) or return 0;
    my $real  = $hit->{path};
    my ($ext) = $real =~ /\.([A-Za-z0-9]+)\z/;
    my $ct    = $STATIC_CT{ lc( $ext // '' ) };
    unless ($ct) {
        log_event( 'WARN', $uri, 'a declared asset is of a type the engine does not serve',
            extension => $hit->{id}, file => $hit->{asset}{file} );
        return 0;
    }
    if ( -l $real || !-f $real ) {
        log_event( 'WARN', $uri, 'a declared asset is not a file in the extension\'s payload',
            extension => $hit->{id}, path => $real );
        return 0;
    }
    open my $fh, '<:raw', $real or do {
        log_event( 'WARN', $uri, 'a declared asset cannot be read', extension => $hit->{id}, path => $real,
            error => "$!" );
        return 0;
    };
    my @st   = stat $fh;
    my $body = do { local $/; <$fh> };
    close $fh;

    $ACCESS_REC{s}  = 200;
    $ACCESS_REC{ch} = 'registry';    # an engine file, not a page view
    my $etag = @st ? sprintf( 'W/"%x-%x"', $st[9], $st[7] ) : undef;
    # SM1533 R1: kept a year at a URL that names these bytes (the installed version
    # or the file's own hash), as the other engine assets are.
    my $versioned = _static_versioned( $real, $uri );
    my $inm  = $ENV{HTTP_IF_NONE_MATCH};
    if ( defined $etag && defined $inm && grep { $_ eq $etag || $_ eq '*' } map { s/^\s+|\s+$//gr } split /,/, $inm ) {
        $ACCESS_REC{s} = 304;
        $ACCESS_REC{b} = 0;
        print "Status: 304 Not Modified\n";
        print "$_\n" for _security_headers();
        print "$_\n" for _timing_header();
        print "ETag: $etag\n";
        print _static_cache_control( $real, $versioned ) . "\n";
        print "\n";
        return 1;
    }
    binmode(STDOUT);
    print "Status: 200 OK\n";
    print "Content-Type: $ct\n";
    print "$_\n" for _security_headers();
    print "$_\n" for _timing_header();
    print "ETag: $etag\n" if defined $etag;
    print _static_cache_control( $real, $versioned ) . "\n";
    print 'Content-Length: ' . length($body) . "\n";
    print "\n";
    print $body unless ( $ENV{REQUEST_METHOD} // 'GET' ) eq 'HEAD';
    $ACCESS_REC{b} = length $body;
    return 1;
}

# SM1369 X5, H-5 (n782): IS A cgi-bin SCRIPT A WARM ENDPOINT? One an extension
# that is on now declares (hooks.endpoints, warm: 1): the front door then hands
# the request to its warm-fork parent, a service the same extension declares,
# and runs the CGI as before when none is listening. Read from the index, so
# core knows no endpoint by name.
sub _warm_endpoint {
    my ($script) = @_;
    return 0 unless defined $script && $script =~ /\Alazysite-[a-z][a-z0-9-]*\.pl\z/;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        return 1 if grep { ( $_->{script} // '' ) eq $script && $_->{warm} } _entry_list( $e, 'endpoints' );
    }
    return 0;
}

# SM1369 X6, H-8 (n782; ruling 188: panels are pages): THE MANAGER PAGE AN
# EXTENSION SHIPS. A request for <manager path>/<id>-<name> that the docroot has
# no page for is the page <name>.md in the payload's manager/ of an extension
# that is on now and declares it (hooks.panels): { md, cap, id, label }, or
# undef. The path is inside the payload the index names, by construction: the
# id is the index's key and the name one of its declared pages.
sub _extension_page {
    my ( $base, $mroot ) = @_;
    return undef unless defined $base && defined $mroot && length $mroot;
    my ($leaf) = $base =~ m{\A\Q$mroot\E/([a-z][a-z0-9-]*)\z};
    return undef unless defined $leaf;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && $e->{payload} =~ m{\A/};
        next unless index( $leaf, "$id-" ) == 0;
        for my $p ( _entry_list( $e, 'panels' ) ) {
            next unless defined $p->{page} && !ref $p->{page} && $p->{page} =~ /\A([a-z][a-z0-9-]*)\.md\z/;
            next unless $leaf eq "$id-$1";
            my $md = "$e->{payload}/manager/$p->{page}";
            return undef if -l $md || !-f $md;
            return { md => $md, cap => $p->{cap}, id => $id, label => $p->{label} };
        }
    }
    return undef;
}

# The page is drawn only for a holder of its capability (the manager path's gate
# has already held the `ui` one): an unsecured site's manager holds every one,
# as the nav does (_render_manager_facts). Returns 1 when it answered 403.
sub _extension_page_refused {
    my ( $page, $uri ) = @_;
    return 0 unless _site_grants_manager();
    my $ident = _request_identity( conf => { resolve_site_vars() } );
    return 0 if _groups_grant_cap( $page->{cap}, _cap_groups( @{ $ident->{groups} || [] } ) );
    log_event( 'INFO', $uri, 'an extension\'s manager page refused: the account does not hold its capability',
        extension => $page->{id}, cap => $page->{cap} );
    forbidden();
    return 1;
}

# Is a source's real path a declared manager page of an extension that is on?
# The render path confines a page to the content root; this is the one other
# tree an extension page may come from (as _engine_page_real is for the
# engine's own pages).
sub _extension_page_real {
    my ($real) = @_;
    return 0 unless defined $real && length $real;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && _entry_list( $e, 'panels' );
        my $dir = realpath("$e->{payload}/manager") // next;
        return 1 if index( $real, "$dir/" ) == 0;
    }
    return 0;
}

# SM1587: A PUBLIC PAGE AN EXTENSION SHIPS, AT A PATH ITS OWN FUNCTION ANSWERS.
# For a request no page of the site's answers, the first extension (by id) that
# is on now, and whose declared site page (hooks.site_pages: { page, path }) is a
# file in the payload's pages/, with a path function that answers this request's
# page. Returns { md, id, path } or undef. The function is reached through the
# one door; one that dies or answers nothing means no page. The page carries its
# own `auth:`: the hook adds no gate.
sub _extension_site_page {
    my ( $base, $mroot ) = @_;
    return undef unless defined $base && length $base;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && $e->{payload} =~ m{\A/};
        for my $p ( _entry_list( $e, 'site_pages' ) ) {
            next unless defined $p->{page} && !ref $p->{page} && $p->{page} =~ /\A[a-z][a-z0-9-]{0,47}\.md\z/;
            next unless defined $p->{path} && !ref $p->{path};
            my $md = "$e->{payload}/pages/$p->{page}";
            next if -l $md || !-f $md;
            my ( $ok, $answer ) = _site_page_answer( $id, $p );
            next unless $ok && defined $answer && !ref $answer;
            my $b = _site_page_base( $answer, $mroot );
            if ( !defined $b ) {
                log_event( 'WARN', 'extension-hook', 'a site page path the engine does not serve or owns', extension => $id,
                    path => $answer );
                next;
            }
            return { md => $md, id => $id, path => $answer } if $b eq $base;
        }
    }
    return undef;
}

# SM1589: THE PATH FUNCTION'S ANSWER, KEPT FOR AS LONG AS WHAT IT IS READ FROM IS
# THE SAME. Every request no page answers asks each extension's function for its
# path, and each ask is a trip through the one door (the conf parsed, the payload
# found, the module checked) and the function's own read. An extension that
# declares `depends` - the files in lazysite/ its answer comes from - has the
# answer held in this process, against a signature of: the index, lazysite.conf,
# the engine's version and each of those files (device, inode, size, mtime and
# ctime to the sub-second). Any of them changed, or stamped so recently that one
# more write could leave the signature as it was (a quarter second for a stamp with
# a fraction, two seconds for a whole-second one: see the window below, after
# _conf_snapshot), and the function is asked again. The key carries the docroot. An extension
# that declares nothing is asked every time, as before: core cannot know what an
# answer reads unless it is told. The answer is a path for the SITE, from the
# hook context (docroot, lazysite dir, version) and nothing about the visitor, so
# no visitor's answer is held for another's. A function that died is not held.
my %SITE_PATH_MEMO;

sub _site_page_answer {
    my ( $id, $p ) = @_;
    my @dep = grep { defined && !ref && /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/ && !/\.\./ }
        @{ ref $p->{depends} eq 'ARRAY' ? $p->{depends} : [] };
    return _call_extension_hook( $id, $p->{path}, _hook_context() ) unless @dep;

    require Time::HiRes;
    my ( $racy, @part ) = ( 0, _lazysite_version() // '' );
    for my $f ( "$LAZYSITE_DIR/$INDEX_FILE", "$LAZYSITE_DIR/lazysite.conf", map { "$LAZYSITE_DIR/$_" } @dep ) {
        my ( $sid, $newest ) = _conf_stat_id($f);
        if ( defined $sid ) {
            push @part, $sid;

            # A stamp is racy while one more write could leave the signature as it
            # was. A stamp with a fraction shows a clock finer than a second, and
            # the window is the quarter second _conf_snapshot uses; a whole-second
            # stamp may be a file system that keeps nothing finer (or one stamped
            # on the second by chance), so it is given two seconds, the window
            # _conf_snapshot gives a worker without Time::HiRes. A stamp in the
            # future is racy either way.
            my $window = $newest == int($newest) ? 2 : 0.25;
            $racy = 1 if Time::HiRes::time() - $newest < $window;
        }
        else { push @part, 'none' }
    }
    my $sig = join '|', @part;
    my $key = "$DOCROOT\0$id\0$p->{path}";    # one site's answer is not another's
    my $got = $SITE_PATH_MEMO{$key};
    return ( 1, $got->{answer} ) if $got && !$racy && $got->{sig} eq $sig;
    delete $SITE_PATH_MEMO{$key};
    my ( $ok, @out ) = _call_extension_hook( $id, $p->{path}, _hook_context() );
    $SITE_PATH_MEMO{$key} = { sig => $sig, answer => $out[0] } if $ok && !$racy;
    return ( $ok, @out );
}

# The page a site path names, as the processor's $base:
# segments of letters,
# digits, hyphens and underscores, no dot, no empty segment, no trailing slash;
# undef for anything else and for a path the engine owns (a system page, the docs,
# the assets, the scripts, the engine's tree, the manager, the sign-in path, the
# home page). The first segment decides.
sub _site_page_base {
    my ( $path, $mroot ) = @_;
    return undef unless defined $path && $path =~ m{ \A / ( [A-Za-z0-9] [A-Za-z0-9_-]* (?: / [A-Za-z0-9] [A-Za-z0-9_-]* )* ) \z }x;
    my $base  = $1;
    my ($top) = $base =~ m{\A([^/]+)};
    my %owned = map { $_ => 1 } ( _system_page_names(), qw(docs assets cgi-bin lazysite index) );
    $owned{$mroot} = 1 if defined $mroot && length $mroot;
    my %sv = resolve_site_vars();
    for my $p ( grep { defined && length } @sv{qw(auth_redirect manager_path)} ) {
        $owned{$1} = 1 if $p =~ m{\A/*([^/]+)};
    }
    return undef if $owned{$top};
    return undef if $base =~ m{(?:\A|/)index\z};
    return $base;
}

# Is a source's real path a declared site page of an extension that is on?
# The render path confines a page to the content root; like an extension's
# manager page, this is another tree a page may come from.
sub _extension_site_page_real {
    my ($real) = @_;
    return 0 unless defined $real && length $real;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && _entry_list( $e, 'site_pages' );
        my $dir = realpath("$e->{payload}/pages") // next;
        return 1 if index( $real, "$dir/" ) == 0;
    }
    return 0;
}

# THE ONE DOOR TO AN EXTENSION'S OWN CODE from the processor: the loader checks
# that the extension and what it requires are on, that the function is one its
# indexed declaration names, and that the module is the extension's own, and a
# function that dies answers ( 0, why ). Returns what call_hook returns.
sub _call_extension_hook {
    my ( $id, $function, @args ) = @_;
    _lazy_lib('Lazysite::Extensions::Hooks');
    my ( $ok, @out ) = Lazysite::Extensions::Hooks::call_hook( $DOCROOT, $id, $function, @args );
    log_event( 'DEBUG', 'extension-hook', 'a hook answered nothing', extension => $id, function => $function,
        why => $out[0] // '' )
        unless $ok;
    return ( $ok, @out );
}

sub _hook_context {
    return { docroot => $DOCROOT, lazysite_dir => $LAZYSITE_DIR, version => _lazysite_version() };
}

# A declared script, into a page whose rendered markup carries the attribute
# its inject_when names: once, before the LAST </body>, versioned, with the
# data attributes the extension's attrs function answers (escaped here; a name
# that is not a data attribute is dropped). The alias is what the tag names when
# there is one, so a page that loads the script itself by that path, as the
# docs show, is not given it twice. The terms are the data and account helpers'
# (_inject_data_helper): the markup is the trigger, not a setting.
sub _inject_extension_assets {
    my ($html) = @_;
    return $html unless $html =~ m{</body>}i;
    my $entries = _extension_entries();
    return $html unless @$entries;
    my $v = _lazysite_version();   # SM1533: none installed - each asset's own hash, below
    for my $pair (@$entries) {
        my ( $id, $e ) = @$pair;
        for my $a ( _entry_list( $e, 'assets' ) ) {
            next unless _extension_file_ok( $a->{file} ) && $a->{file} =~ /\.js\z/;
            my $when = $a->{inject_when};
            next unless defined $when && !ref $when && $when =~ /\Adata-[a-z0-9-]+\z/;
            next if $html !~ m{\b\Q$when\E\b};
            my $alias = defined $a->{alias} && !ref $a->{alias} && $a->{alias} =~ m{\A/assets/[^/]+\z} ? $a->{alias} : undef;
            my $src = $alias // "/assets/$id-$a->{file}";
            next if $html =~ m{\Q$src\E} || $html =~ m{/assets/\Q$id-$a->{file}\E};
            my $attrs = '';
            if ( defined $a->{attrs} && !ref $a->{attrs} ) {
                my ( $ok, $got ) = _call_extension_hook( $id, $a->{attrs}, _hook_context() );
                if ( $ok && ref $got eq 'HASH' ) {
                    for my $k ( sort keys %$got ) {
                        next unless $k =~ /\Adata-[a-z0-9-]+\z/ && defined $got->{$k} && !ref $got->{$k};
                        $attrs .= ' ' . $k . '="' . _esc_html( $got->{$k} ) . '"';
                    }
                }
            }
            my $av = length $v ? $v : ( _static_file_hash("$e->{payload}/assets/$a->{file}") // '' );
            my $script = '<script src="' . $src . '?v=' . $av . '"'
                . $attrs . ' defer></script>';
            $html =~ s{</body>(?![\s\S]*</body>)}{$script</body>}i;
        }
    }
    return $html;
}

# The template variables the enabled extensions declare: name => a code ref the
# template engine calls when a template names the variable, and never
# otherwise, so a page whose layout says nothing of an extension loads nothing
# of it. The function answers safe markup (or a value the template escapes, as
# the layout contract for it says); anything but a plain value is ''. The first
# extension to declare a name keeps it.
sub _extension_template_vars {
    my %vars;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        for my $t ( _entry_list( $e, 'template_vars' ) ) {
            my ( $name, $fn ) = ( $t->{name}, $t->{render} );
            next unless defined $name && !ref $name && $name =~ /\A[a-z][a-z0-9_]*\z/;
            next unless defined $fn && !ref $fn;
            $vars{$name} //= sub {
                my ( $ok, $out ) = _call_extension_hook( $id, $fn, _hook_context() );
                return $ok && defined $out && !ref $out ? $out : '';
            };
        }
    }
    return { %vars, _identity_template_vars() };
}

# ---- SM1369 X4 (H-1): what an identity provider gives a page ----
#
# The providers the enabled extensions declare (owns.hooks.identity_provider):
# each may name a sign-in page, served as a system page while the provider says
# its sign-in is on, and exempt from maintenance; offer a /login option; and give
# the `signin_banner` layout variable. Core's own variables, so no extension can
# take their names (Hooks' %CORE_VARS), and each is a code ref the template
# engine calls only when a template names it.

sub _identity_providers {
    my @p;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        my $ip = $e->{hooks}{identity_provider};
        push @p, [ $id, $ip ] if ref $ip eq 'HASH';
    }
    return @p;
}

# Is this provider's sign-in on now? Its own `on`, through the one door; a
# provider that does not answer is off (G-9).
sub _provider_on {
    my ( $id, $ip ) = @_;
    return 0 unless defined $ip->{on} && !ref $ip->{on};
    my ( $ok, $on ) = _call_extension_hook( $id, $ip->{on}, _hook_context() );
    return $ok && $on ? 1 : 0;
}

# The provider whose sign-in page this is, as ( id, declaration ), or ().
sub _provider_signin_page {
    my ($base) = @_;
    return () unless defined $base && $base =~ /\A[a-z][a-z0-9-]{0,63}\z/;
    for my $p ( _identity_providers() ) {
        my $page = $p->[1]{signin_page};
        return @$p if defined $page && !ref $page && $page eq $base;
    }
    return ();
}

# The sign-in pages the enabled providers declare, as paths (/name).
sub _provider_signin_paths {
    my @paths;
    for my $p ( _identity_providers() ) {
        my $page = $p->[1]{signin_page};
        push @paths, "/$page" if defined $page && !ref $page && $page =~ /\A[a-z][a-z0-9-]{0,63}\z/;
    }
    return \@paths;
}

sub _identity_template_vars {
    my @providers = _identity_providers();
    return () unless @providers;
    return (
        # Each provider that is on: its banner, the markup it answers.
        signin_banner => sub {
            my $out = '';
            for my $p (@providers) {
                my ( $id, $ip ) = @$p;
                next unless defined $ip->{banner} && !ref $ip->{banner} && _provider_on( $id, $ip );
                my ( $ok, $b ) = _call_extension_hook( $id, $ip->{banner}, _hook_context() );
                $out .= $b if $ok && defined $b && !ref $b;
            }
            return $out;
        },
        # Each provider that is on: { id, label, path } for /login, the path a
        # same-site one and the label plain text the template escapes.
        login_options => sub {
            my @o;
            for my $p (@providers) {
                my ( $id, $ip ) = @$p;
                next unless defined $ip->{login_option} && !ref $ip->{login_option} && _provider_on( $id, $ip );
                my ( $ok, $o ) = _call_extension_hook( $id, $ip->{login_option}, _hook_context() );
                # SM1351: an instances provider answers one option per provider that
                # is on, each naming its own `<id>-<name>`, its path a same-site one
                # that may carry a query.
                my $many = ( $ip->{instances} // '' ) eq '1';
                next unless $ok && ( $many ? ref $o eq 'ARRAY' : ref $o eq 'HASH' );
                for my $one ( $many ? grep { ref $_ eq 'HASH' } @$o : $o ) {
                    my ( $label, $path ) = @$one{qw(label path)};
                    my $oid = $many ? $one->{id} : $id;
                    next unless defined $oid && !ref $oid && ( $many ? $oid =~ /\A\Q$id\E-[a-z0-9][a-z0-9-]*\z/ : 1 );
                    next unless defined $label && !ref $label && length $label && $label !~ /[\x00-\x1f\x7f]/;
                    my $pq = $many ? qr{\A/[\w/.-]*(?:\?[\w=&.-]+)?\z} : qr{\A/[\w/.-]*\z};
                    next unless defined $path && !ref $path && $path =~ $pq && $path !~ m{//};
                    push @o, { id => $oid, label => $label, path => $path, sep => ( index( $path, q{?} ) >= 0 ? q{&} : q{?} ) };
                }
            }
            return \@o;
        },
    );
}

# The templates/ directory of each enabled extension that declares a component,
# for the component renderer's search path - after the layout's own components
# and the engine's built-in ones, which win.
sub _extension_component_dirs {
    my @dirs;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && $e->{payload} =~ m{\A/};
        push @dirs, "$e->{payload}/templates" if _entry_list( $e, 'components' );
    }
    return @dirs;
}

# The templates/ directory that holds a declared component by name, or undef.
sub _extension_component_dir {
    my ($name) = @_;
    return undef unless defined $name && $name =~ /\A[\w-]+\z/;
    for my $pair ( @{ _extension_entries() } ) {
        my ( $id, $e ) = @$pair;
        next unless defined $e->{payload} && !ref $e->{payload} && $e->{payload} =~ m{\A/};
        for my $c ( _entry_list( $e, 'components' ) ) {
            next unless defined $c->{file} && !ref $c->{file} && $c->{file} eq "$name.tt";
            my $f = "$e->{payload}/templates/components/$name.tt";
            return "$e->{payload}/templates" if -f $f && !-l $f;
        }
    }
    return undef;
}

1;
