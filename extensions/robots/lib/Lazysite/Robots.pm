package Lazysite::Robots;

# SM1645: the robots extension's work. extensions/robots.pl is the unit (what it
# is, what it owns, the actions it offers); this is what the actions do.
#
# WHAT IT WRITES. One marked block in the robots.txt of each content root of the
# site, from two settings (allow_training, allow_agents), the list of crawler names
# (Lazysite::Robots::Crawlers) and the site's own configured address. Nothing from
# a request reaches the file: this module reads no request, no environment and no
# CGI variable.
#
# THE FILE IS THE OPERATOR'S. Every byte outside the block is kept as it was: a file
# with no final newline gets one line break added (so the BEGIN line starts on a line
# of its own) and nothing else changes; a file with CRLF line ends keeps them, and
# the block is written with the same ends. A file that has no block is hand-written
# and is never changed by a write; one with two blocks, a BEGIN with no END, an END
# with no BEGIN or an END before its BEGIN is hand-written too, because there is no
# telling which lines are ours.
#
# THE FILE IS REPLACED, NOT EDITED IN PLACE: written to a temporary name in the
# same directory and renamed, so a reader sees the old file or the new and never
# half of one. A symbolic link at robots.txt, a robots.txt that is a directory,
# and a content root that is not inside the docroot are refused for that root, and
# the other roots are still written.

use strict;
use warnings;
use Cwd                        ();
use Fcntl                      qw(O_WRONLY O_CREAT O_EXCL);
use File::Path                 qw(make_path);
use Lazysite::Paths            ();
use Lazysite::Robots::Crawlers ();

our $BEGIN_MARK = '# BEGIN lazysite robots';
our $END_MARK   = '# END lazysite robots';
our $EXT_KEY    = 'extensions/robots.pl';

# ---- where things are ---------------------------------------------------------

sub _lz { return Lazysite::Paths::lazysite_dir( $_[0] ) }

sub _norm_docroot {
    my ($d) = @_;
    return undef unless defined $d && length $d;
    $d =~ s{/+\z}{};
    return length $d ? $d : undef;
}

# Is the extension on? The list `extensions:` of lazysite.conf, as the manager reads
# it. A save of the settings runs the write action whether or not the extension is
# on (a hook is not gated), so the unit asks, and does nothing while it is off.
sub enabled {
    my ($docroot) = @_;
    my $conf = _lz($docroot) . '/lazysite.conf';
    open my $fh, '<:utf8', $conf or return 0;
    my $in = 0;
    my $on = 0;
    while ( my $line = <$fh> ) {
        $line =~ s/\r?\n\z//;
        if ( $line =~ /^extensions\s*:\s*\z/ ) { $in = 1; next }
        if ( $in && $line =~ /^\s+-\s+(.+?)\s*\z/ ) {
            $on = 1 if $1 eq $EXT_KEY;
        }
        elsif ( $in && $line !~ /^\s/ ) { $in = 0 }
    }
    close $fh;
    return $on;
}

# ---- the settings -------------------------------------------------------------

# { allow_training => 0|1, allow_agents => 0|1 }, from the extension's config file
# (lazysite/robots/robots.conf), the defaults where a key is not there.
sub settings {
    my ($docroot) = @_;
    my %v = map { $_->{setting} => ( $_->{default} ? 1 : 0 ) } Lazysite::Robots::Crawlers::classes();
    my $file = _lz($docroot) . '/robots/robots.conf';
    if ( open my $fh, '<:raw', $file ) {
        while ( my $line = <$fh> ) {
            $line =~ s/\r?\n\z//;
            next unless $line =~ /\A(\w+)\s*:[ \t]*(.*?)\s*\z/;
            my ( $k, $val ) = ( $1, $2 );
            next unless exists $v{$k};
            $v{$k} = $val =~ /\A["']?(?:true|1|yes|on)["']?\z/i ? 1 : 0;
        }
        close $fh;
    }
    return \%v;
}

# ---- what the site says about itself -----------------------------------------

# The base lazysite.conf keys the guidance depends on: site_url and llms_txt.
sub _conf_keys {
    my ($docroot) = @_;
    my %c;
    open my $fh, '<:utf8', _lz($docroot) . '/lazysite.conf' or return \%c;
    while ( my $line = <$fh> ) {
        $line =~ s/\r?\n\z//;
        $c{$1} = $2 if $line =~ /\A(site_url|llms_txt)\s*:[ \t]*(.*?)\s*\z/ && !exists $c{$1};
    }
    close $fh;
    return \%c;
}

# The origin of a site_url that is written out in full, or undef. A value that
# holds a ${...} (the form install.pl writes, filled from the request) names no
# address the file can carry, and the file takes nothing from a request; a value
# that is not an http(s) address is no address at all. The path of the value is
# dropped: a sitemap is at the root of its host.
sub origin {
    my ($url) = @_;
    return undef unless defined $url;
    $url =~ s/\A["']|["']\z//g;
    return $url =~ m{\A(https?://[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?(?::\d{1,5})?)(?:/\S*)?\z}ix ? $1 : undef;
}

# llms.txt is on unless `llms_txt: off` (the processor's own rule, ruling 165) -
# and a site that ships no summary template and has no file of its own does not
# answer /llms.txt, so there is nothing to point at.
sub _llms_on {
    my ( $docroot, $root, $conf ) = @_;
    my $v = $conf->{llms_txt} // '';
    return 0 if $v =~ /\A["']?(?:off|false|no|0|disabled)["']?\z/i;
    return ( -f _lz($docroot) . '/templates/registries/llms.txt.tt' || -f "$root/llms.txt" ) ? 1 : 0;
}

# A sitemap is answered when the site ships its template, or the root holds a
# sitemap.xml of its own.
sub _sitemap_on {
    my ( $docroot, $root ) = @_;
    return ( -f _lz($docroot) . '/templates/registries/sitemap.xml.tt' || -f "$root/sitemap.xml" ) ? 1 : 0;
}

# root path => origin, for each root whose own address is written out. The base
# address is the main site's (the primary row of the domain list); an alias host
# counts only when it has a site_url of its own, since one it inherits is the main
# site's and says nothing about its host.
sub _root_origins {
    my ( $docroot, $base ) = @_;
    my %o;
    my $r = eval {
        require Lazysite::Manager::Domains;
        no warnings 'once';
        local $Lazysite::Manager::Domains::DOCROOT = $docroot;
        Lazysite::Manager::Domains::domains_list();
    };
    my @rows = ref $r eq 'HASH' && $r->{ok} ? @{ $r->{domains} || [] } : ( { is_primary => 1, content_root => '', site_url => $base } );
    for my $d (@rows) {
        next if !$d->{is_primary} && $d->{site_url_inherited};
        my $cr = $d->{content_root} // '';
        $cr =~ s{\A/+|/+\z}{}g;
        my $root = length $cr ? "$docroot/$cr" : $docroot;
        my $org  = origin( $d->{site_url} );
        $o{$root} //= $org if defined $org;
    }
    return \%o;
}

# The content roots of the site: the manager's own list (the docroot, then each
# domain's content root that is a directory).
sub content_roots {
    my ($docroot) = @_;
    require Lazysite::Manager::Files;
    no warnings 'once';
    local $Lazysite::Manager::Files::DOCROOT = $docroot;
    return Lazysite::Manager::Files::registry_roots();
}

# ---- the block ----------------------------------------------------------------

# The lines of the block, without line ends. Dies, naming the problem, when the
# list cannot be used: nothing is written from a list with a bad entry.
sub block_lines {
    my (%a)     = @_;
    my @list    = $a{list}    ? @{ $a{list} }    : Lazysite::Robots::Crawlers::list();
    my @classes = $a{classes} ? @{ $a{classes} } : Lazysite::Robots::Crawlers::classes();
    my @bad     = Lazysite::Robots::Crawlers::list_problems_in( \@classes, @list );
    die 'the crawler list cannot be used: ' . join( '; ', @bad ) . "\n" if @bad;
    my $set = $a{settings} || {};
    my @l   = (
        $BEGIN_MARK,
        '# Written by the lazysite robots extension from its crawler list of '
            . Lazysite::Robots::Crawlers::release()
            . '. Change the extension\'s settings, not this block; lines outside it are yours.',
    );
    for my $c (@classes) {
        my @names = map { $_->{name} } grep { $_->{class} eq $c->{id} } @list;
        push @l, '';
        if ( $set->{ $c->{setting} } ) {
            push @l, "# $c->{label}: allowed.";
        }
        else {
            push @l, "# $c->{label}: blocked." . ( @names ? '' : ' (no crawler of this class is listed)' );
            push @l, map { "User-agent: $_" } @names;
            push @l, 'Disallow: /' if @names;
        }
    }
    push @l, '';
    push @l, '# For agents: this site describes itself at /.well-known/ai-partner';
    push @l, '# For agents: a summary of this site is at /llms.txt' if $a{llms};
    push @l, "Sitemap: $a{sitemap}/sitemap.xml" if defined $a{sitemap} && length $a{sitemap};
    push @l, $END_MARK;
    die "the block holds a line break inside a line\n" if grep { /[\r\n]/ } @l;
    return \@l;
}

# Split a file into lines that keep their ends. (CR LF, LF, or none on the last.)
sub _split_lines { return $_[0] =~ /([^\n]*\n|[^\n]+\z)/g }

sub _strip { my ($s) = @_; $s =~ s/\r?\n?\z//; return $s }
sub _term  { return $_[0]     =~ /(\r?\n)\z/ ? $1 : '' }

sub _guess_eol {
    my ($c)  = @_;
    my $crlf = () = $c =~ /\r\n/g;
    my $lf   = () = $c =~ /(?<!\r)\n/g;
    return $crlf > $lf ? "\r\n" : "\n";
}

# What the file holds about the block: { state => 'none' | 'block' | 'malformed',
# lines, bi, ei, why }.
sub scan {
    my ($content) = @_;
    my @lines = _split_lines($content);
    my ( @b, @e );
    for my $i ( 0 .. $#lines ) {
        my $s = _strip( $lines[$i] );
        push @b, $i if $s eq $BEGIN_MARK;
        push @e, $i if $s eq $END_MARK;
    }
    my %r = ( lines => \@lines );
    if ( !@b && !@e )                             { $r{state} = 'none' }
    elsif ( @b == 1 && @e == 1 && $b[0] < $e[0] ) { @r{qw(state bi ei)} = ( 'block', $b[0], $e[0] ) }
    else {
        $r{state} = 'malformed';
        $r{why}
            = @b > 1 || @e > 1 ? 'it holds more than one lazysite robots block marker'
            : @b && !@e        ? 'it has a BEGIN lazysite robots line and no END line'
            : !@b && @e        ? 'it has an END lazysite robots line and no BEGIN line'
            :                    'its END line comes before its BEGIN line';
    }
    return \%r;
}

# The file with its block replaced: every line outside is the same bytes. The
# block takes the line end of the BEGIN line it replaces, and the last line takes
# the end the old END line had (none, when the file ended there without one).
sub replace_block {
    my ( $scan, $new ) = @_;
    my @l = @{ $scan->{lines} };
    my ( $bi, $ei ) = @{$scan}{qw(bi ei)};
    my $eol  = _term( $l[$bi] ) || "\n";
    my $last = _term( $l[$ei] );
    my $mid  = join '', map { $_ . $eol } @{$new}[ 0 .. $#$new - 1 ];
    return join( '', @l[ 0 .. $bi - 1 ] ) . $mid . $new->[-1] . $last . join( '', @l[ $ei + 1 .. $#l ] );
}

# The file with the block added at the end. A last line with no end gets one (the
# file's own style), so the BEGIN line is a line of its own; no other byte changes.
sub append_block {
    my ( $content, $new ) = @_;
    my $eol = _guess_eol($content);
    my $pre = length $content && $content !~ /\n\z/ ? $eol : '';
    return $content . $pre . join( '', map { $_ . $eol } @$new );
}

# The file with the block taken out and everything else as it was.
sub remove_block {
    my ($scan) = @_;
    my @l = @{ $scan->{lines} };
    return join( '', @l[ 0 .. $scan->{bi} - 1 ] ) . join( '', @l[ $scan->{ei} + 1 .. $#l ] );
}

# ---- files --------------------------------------------------------------------

sub _slurp {
    my ($file) = @_;
    open my $fh, '<:raw', $file or return undef;
    local $/;
    my $c = <$fh>;
    close $fh;
    return defined $c ? $c : '';
}

# Written to a temporary name in the same directory, then renamed over the file.
# Returns undef, or the reason it failed. The mode is the old file's, else 0644.
sub write_atomic {
    my ( $file, $bytes, $mode ) = @_;
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    return "no directory in $file" unless defined $dir;
    my $tmp = sprintf '%s/.%s.%d.%d.tmp', $dir, ( $file =~ m{([^/]+)\z} )[0], $$, int rand 1_000_000_000;
    sysopen( my $fh, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0644 ) or return "cannot create a temporary file in $dir: $!";
    binmode $fh;
    my $ok = ( print {$fh} $bytes ) && close $fh;
    if ( !$ok ) { unlink $tmp; return "cannot write $tmp: $!" }
    chmod( defined $mode ? $mode : 0644, $tmp );
    if ( !rename $tmp, $file ) { my $e = $!; unlink $tmp; return "cannot rename the temporary file over $file: $e" }
    return undef;
}

# ---- one root -----------------------------------------------------------------

sub _label {
    my ( $docroot, $root ) = @_;
    return '.' if $root eq $docroot;
    return $root =~ s{\A\Q$docroot\E/}{}r;
}

# { root, label, dir, file, refused } for one root. `refused` is the reason the root
# is not written, or undef.
sub root_info {
    my ( $docroot, $root ) = @_;
    my %i    = ( root => $root, label => _label( $docroot, $root ) );
    my $real = -d $root ? Cwd::realpath($root) : undef;
    my $dr   = Cwd::realpath($docroot);
    if ( !defined $real ) { $i{refused} = 'it is not a directory'; return \%i }
    if ( !defined $dr || !( $real eq $dr || index( $real, "$dr/" ) == 0 ) ) {
        $i{refused} = 'this content root is not inside the docroot';
        return \%i;
    }
    $i{dir}  = $real;
    $i{file} = "$real/robots.txt";
    if    ( -l $i{file} )          { $i{refused} = 'robots.txt is a symbolic link' }
    elsif ( -d $i{file} )          { $i{refused} = 'robots.txt is a directory' }
    elsif ( -e $i{file} && !-f _ ) { $i{refused} = 'robots.txt is not a regular file' }
    return \%i;
}

# Everything an action needs, or { error }.
sub context {
    my ($docroot) = @_;
    $docroot = _norm_docroot($docroot);
    return { error => 'No site directory given.' } unless defined $docroot && -d $docroot;
    my $conf  = _conf_keys($docroot);
    my $org   = _root_origins( $docroot, origin( $conf->{site_url} ) );
    my %left  = map { $_ => 1 } _left($docroot);
    my @roots = content_roots($docroot);
    return {
        docroot  => $docroot,
        settings => settings($docroot),
        conf     => $conf,
        origins  => $org,
        left     => \%left,
        roots    => [ map { root_info( $docroot, $_ ) } @roots ],
    };
}

# The block this root would hold.
sub _lines_for {
    my ( $ctx, $info ) = @_;
    my $addr = $ctx->{origins}{ $info->{root} };
    return block_lines(
        settings => $ctx->{settings},
        llms     => _llms_on( $ctx->{docroot}, $info->{root}, $ctx->{conf} ),
        sitemap => ( defined $addr && _sitemap_on( $ctx->{docroot}, $info->{root} ) ? $addr : undef ),
    );
}

# ---- the roots the operator has left to themselves ----------------------------

sub _left_file { return _lz( $_[0] ) . '/robots/left.list' }

sub _left {
    my ($docroot) = @_;
    my $c = _slurp( _left_file($docroot) );
    return () unless defined $c;
    return grep { length && !m{\.\.} } map { s/\r?\n\z//r } split /^/, $c;
}

sub _left_set {
    my ( $docroot, @labels ) = @_;
    my $file = _left_file($docroot);
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    make_path($dir) unless -d $dir;
    my %seen;
    my @u = sort grep { !$seen{$_}++ } @labels;
    return write_atomic( $file, join( '', map { "$_\n" } @u ), 0640 );
}

# ---- the actions --------------------------------------------------------------

sub _write_root {
    my ( $ctx, $info ) = @_;
    my %r = ( root => $info->{label} );
    return { %r, state => 'refused', why => $info->{refused} } if $info->{refused};
    return { %r, state => 'left' } if $ctx->{left}{ $info->{label} };
    my $lines = _lines_for( $ctx, $info );
    my $old   = -e $info->{file} ? _slurp( $info->{file} ) : undef;
    return { %r, state => 'refused', why => 'robots.txt cannot be read' } if -e $info->{file} && !defined $old;
    my $mode = -e $info->{file} ? ( ( stat $info->{file} )[2] & 07777 ) : undef;
    my ( $new, $state );
    if ( !defined $old || !length $old ) {
        $new   = append_block( '', $lines );
        $state = 'created';
    }
    else {
        my $s = scan($old);
        if ( $s->{state} eq 'block' ) {
            $new   = replace_block( $s, $lines );
            $state = $new eq $old ? 'unchanged' : 'written';
        }
        else {
            return {
                %r,
                state => 'hand-written',
                why   => $s->{state} eq 'malformed'
                ? "robots.txt is left alone: $s->{why}"
                : 'robots.txt has no lazysite block, so it is left alone',
            };
        }
    }
    if ( $state ne 'unchanged' ) {
        my $err = write_atomic( $info->{file}, $new, $mode );
        return { %r, state => 'refused', why => $err } if $err;
    }
    return { %r, state => $state };
}

sub _summary {
    my ( $verb, @res ) = @_;
    my %n;
    $n{ $_->{state} }++ for @res;
    my @p = map { "$n{$_} $_" } grep { $n{$_} } qw(created written unchanged deleted removed hand-written left refused absent skipped);
    return "$verb: " . ( @p ? join( ', ', @p ) : 'no content roots' ) . '.';
}

sub _off { return { ok => 1, skipped => 1, message => 'The robots extension is off, so no robots.txt was touched.' } }

sub do_write {
    my ($docroot) = @_;
    my $ctx = context($docroot);
    return { ok => 0, error => $ctx->{error} } if $ctx->{error};
    return _off() unless enabled( $ctx->{docroot} );
    my @res = eval { map { _write_root( $ctx, $_ ) } @{ $ctx->{roots} } };
    return { ok => 0, error => $@ =~ s/\n\z//r } if $@;
    return {
        ok      => ( grep { $_->{state} eq 'refused' } @res ) ? 0 : 1,
        roots   => \@res,
        message => _summary( 'robots.txt', @res ),
        ( ( grep { $_->{state} eq 'refused' } @res ) ? ( error => _summary( 'robots.txt', @res ) ) : () ),
    };
}

sub do_status {
    my ($docroot) = @_;
    my $ctx = context($docroot);
    return { ok => 0, error => $ctx->{error} } if $ctx->{error};
    my @res;
    for my $info ( @{ $ctx->{roots} } ) {
        my %r = ( root => $info->{label} );
        if ( $info->{refused} ) { push @res, { %r, state => 'refused', why => $info->{refused} }; next }
        my $lines = eval { _lines_for( $ctx, $info ) };
        if ( !$lines ) { push @res, { %r, state => 'refused', why => $@ =~ s/\n\z//r }; next }
        if ( $ctx->{left}{ $info->{label} } ) { push @res, { %r, state => 'left', why => 'left to the operator' }; next }
        my $old = -e $info->{file} ? _slurp( $info->{file} ) : undef;
        if ( !defined $old || !length $old ) { push @res, { %r, state => 'absent' }; next }
        my $s = scan($old);
        if ( $s->{state} eq 'block' ) {
            my $same = replace_block( $s, $lines ) eq $old;
            push @res, { %r, state => $same ? 'written' : 'out-of-date' };
        }
        else {
            push @res, {
                %r,
                state => 'hand-written',
                why => $s->{state} eq 'malformed' ? $s->{why} : 'it has no lazysite block',
                would_add => $lines,
            };
        }
    }
    return {
        ok       => 1,
        enabled  => enabled( $ctx->{docroot} ) ? 1 : 0,
        settings => $ctx->{settings},
        list     => Lazysite::Robots::Crawlers::release(),
        roots    => \@res,
        message  => _summary( 'robots.txt', @res ),
    };
}

sub do_adopt {
    my ( $docroot, $choice ) = @_;
    $choice //= '';
    return { ok => 0, error => 'Choose add, replace or leave.' } unless $choice =~ /\A(?:add|replace|leave)\z/;
    my $ctx = context($docroot);
    return { ok => 0, error => $ctx->{error} } if $ctx->{error};
    return _off() unless enabled( $ctx->{docroot} );
    my %left = %{ $ctx->{left} };
    my @res;
    for my $info ( @{ $ctx->{roots} } ) {
        my %r = ( root => $info->{label} );
        if ( $info->{refused} ) { push @res, { %r, state => 'refused', why => $info->{refused} }; next }
        my $old = -e $info->{file} ? _slurp( $info->{file} ) : undef;
        if ( !defined $old || !length $old ) { push @res, { %r, state => 'skipped', why => 'there is no hand-written robots.txt here' }; next }
        my $s = scan($old);
        if ( $s->{state} eq 'block' ) { push @res, { %r, state => 'skipped', why => 'robots.txt already holds the block' }; next }
        if ( $choice eq 'leave' ) { $left{ $info->{label} } = 1; push @res, { %r, state => 'left' }; next }
        if ( $choice eq 'add' && $s->{state} eq 'malformed' ) {
            push @res, { %r, state => 'refused', why => "the block is not added: $s->{why}" };
            next;
        }
        my $lines = eval { _lines_for( $ctx, $info ) };
        if ( !$lines ) { push @res, { %r, state => 'refused', why => $@ =~ s/\n\z//r }; next }
        my $new = $choice eq 'add' ? append_block( $old, $lines ) : append_block( '', $lines );
        my $mode = ( stat $info->{file} )[2] & 07777;
        my $err  = write_atomic( $info->{file}, $new, $mode );
        if ($err) { push @res, { %r, state => 'refused', why => $err } }
        else { delete $left{ $info->{label} }; push @res, { %r, state => 'written' } }
    }
    my $lerr = _left_set( $ctx->{docroot}, keys %left );
    my $bad  = ( grep { $_->{state} eq 'refused' } @res ) || $lerr;
    return {
        ok      => $bad ? 0 : 1,
        roots   => \@res,
        message => _summary( "robots.txt ($choice)", @res ),
        ( $bad ? ( error => $lerr || _summary( "robots.txt ($choice)", @res ) ) : () ),
    };
}

# The block out of each file; a file left with nothing but whitespace is deleted.
# Not gated on the extension being on: it is what the extension does as it goes off.
sub do_remove {
    my ($docroot) = @_;
    my $ctx = context($docroot);
    return { ok => 0, error => $ctx->{error} } if $ctx->{error};
    my @res;
    for my $info ( @{ $ctx->{roots} } ) {
        my %r = ( root => $info->{label} );
        if ( $info->{refused} ) { push @res, { %r, state => 'refused', why => $info->{refused} }; next }
        my $old = -e $info->{file} ? _slurp( $info->{file} ) : undef;
        if ( !defined $old ) { push @res, { %r, state => 'absent' }; next }
        my $s = scan($old);
        if ( $s->{state} eq 'none' ) { push @res, { %r, state => 'unchanged', why => 'robots.txt holds no lazysite block' }; next }
        if ( $s->{state} eq 'malformed' ) {
            push @res, { %r, state => 'hand-written', why => "robots.txt is left alone: $s->{why}" };
            next;
        }
        my $new = remove_block($s);
        if ( $new !~ /\S/ ) {
            if ( unlink $info->{file} ) { push @res, { %r, state => 'deleted' } }
            else { push @res, { %r, state => 'refused', why => "cannot delete robots.txt: $!" } }
            next;
        }
        my $err = write_atomic( $info->{file}, $new, ( stat $info->{file} )[2] & 07777 );
        push @res, $err ? { %r, state => 'refused', why => $err } : { %r, state => 'removed' };
    }
    return {
        ok      => ( grep { $_->{state} eq 'refused' } @res ) ? 0 : 1,
        roots   => \@res,
        message => _summary( 'robots.txt', @res ),
        ( ( grep { $_->{state} eq 'refused' } @res ) ? ( error => _summary( 'robots.txt', @res ) ) : () ),
    };
}

1;
