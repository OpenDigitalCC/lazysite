package Lazysite::Robots;

# SM1645: the robots extension's work. extensions/robots.pl is the unit (what it
# is, what it owns, the actions it offers); this is what the actions do.
#
# WHAT IT WRITES. One marked block in the robots.txt of each content root of the
# site, from three settings (allow_training, allow_search, allow_agents), the list of crawler names
# (Lazysite::Robots::Crawlers) and the site's own configured address. Nothing from
# a request reaches the file: this module reads no request and no CGI variable.
#
# THE FILE IS THE OPERATOR'S. Every byte outside the block is kept as it was: a file
# whose last line has no line end gets one added (so the BEGIN line starts on a line
# of its own) and nothing else changes; a file with CRLF, LF or CR line ends keeps
# them, and the block is written with the file's own. A file that has no block is
# hand-written and is never changed by a write; one with two blocks, a BEGIN with no
# END, an END with no BEGIN or an END before its BEGIN is hand-written too, because
# there is no telling which lines are ours.
#
# THE FILE IS REPLACED, NOT EDITED IN PLACE: written to a temporary name in the
# same directory and renamed, so a reader sees the old file or the new and never
# half of one. A symbolic link at robots.txt, a robots.txt that is a directory,
# and a content root that is not inside the docroot are refused for that root, and
# the other roots are still written.
#
# ONE LOCK. write, adopt and remove hold an exclusive flock on lazysite/robots/lock
# from reading the files to the last rename and the rewrite of left.list, so two
# runs (a save and a click, two clicks) cannot interleave and lose a decision. They
# wait 5 seconds, remove (the disable hook) 30. status takes no lock and writes nothing.
# Only adopt removes entries from left.list.
#
# THE LABEL OF A ROOT is `.` for the docroot and its path below the docroot for any
# other (`shop`, `sites/a`). left.list holds labels, one a line.

use strict;
use warnings;
use Cwd                        ();
use Fcntl                      qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW :flock);
use File::Path                 qw(make_path);
use Time::HiRes                ();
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

# { allow_training => 0|1, allow_search => 0|1, allow_agents => 0|1 }, from the extension's config file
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

# SM1645 point 5 (ruled 27 December 2026): ONE Content-Signal LINE FROM THE THREE SETTINGS, without
# the proposal's legal preamble. The proposal (read 27 December 2026 from its publisher's
# announcement) defines three signals, each yes or no, comma and space between them; a signal left
# out states no preference.
#   ai-train  training or fine-tuning a model: the training setting.
#   ai-input  content put into a model to answer (retrieval, grounding): both the search indexers
#             and the agent fetchers do this, so yes when both are allowed, no when neither is,
#             and left out when the two settings differ - one line cannot say both.
#   search    an ordinary search index and its results, AI summaries excluded. No setting of this
#             extension speaks for that; the line always says yes (ruled 28 December 2026), stating
#             that ordinary search engines are welcome. It is a preference: a site whose own lines
#             disallow ordinary crawlers contradicts it, and that is neither detected nor resolved.
# The line states a preference about use; it blocks nothing, and the User-agent rules are unchanged.
sub content_signal {
    my ($set) = @_;
    $set ||= {};
    my @s = ('search=yes');
    my ( $search, $agents ) = map { $set->{$_} ? 1 : 0 } qw(allow_search allow_agents);
    push @s, 'ai-input=' . ( $search ? 'yes' : 'no' ) if $search == $agents;
    push @s, 'ai-train=' . ( $set->{allow_training} ? 'yes' : 'no' );
    return 'Content-Signal: ' . join ', ', @s;
}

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

    # The Content-Signal line goes BEFORE the first User-agent line of the
    # block, so it joins no group the block opens (it would otherwise read
    # as part of a blocked crawler's group).
    push @l, '',
        '# What a reader may do with this content, as a Content-Signal line: search is ordinary search, ai-train is training a model, ai-input is use in an AI answer.',
        content_signal($set);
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

# Split a file into lines that keep their ends: CR LF, LF or a lone CR, or none on
# the last line. The pieces joined again are the file, byte for byte.
sub _split_lines { return $_[0] =~ /([^\r\n]*(?:\r\n|\n|\r)|[^\r\n]+\z)/g }

sub _strip { my ($s) = @_; $s =~ s/(?:\r\n|\n|\r)?\z//; return $s }
sub _term  { return $_[0]     =~ /(\r\n|\n|\r)\z/ ? $1 : '' }

# The line end a file uses most (CRLF, LF, lone CR); a tie, and an empty file, is LF.
sub _guess_eol {
    my ($c)  = @_;
    my $crlf = () = $c =~ /\r\n/g;
    my $lf   = () = $c =~ /(?<!\r)\n/g;
    my $cr   = () = $c =~ /\r(?!\n)/g;
    return "\r\n" if $crlf > $lf && $crlf >= $cr;
    return "\r"   if $cr > $lf   && $cr > $crlf;
    return "\n";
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
    my $pre = length $content && $content !~ /[\r\n]\z/ ? $eol : '';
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

# ---- the lock -----------------------------------------------------------------

# How long a run waits for the lock, in seconds: 5, or the whole number in
# LAZYSITE_ROBOTS_LOCK_WAIT (0 to 30) - the test rig's knob, never a request's.
sub _lock_wait {
    my ($default) = @_;
    my $w = $ENV{LAZYSITE_ROBOTS_LOCK_WAIT};
    return defined $w && $w =~ /\A\d{1,2}\z/ && $w <= 30 ? $w : ( $default // 5 );
}

# Run $code holding the exclusive lock of this site's robots storage; the answer
# of $code, or a plain refusal when the lock cannot be had in time. %o: `wait` (the
# seconds to wait, default 5) and `busy` (the sentence to refuse with).
#
# The storage folder and the lock file are never followed through a link: a symbolic
# link at lazysite/robots or at lazysite/robots/lock is refused, and the lock is
# opened with O_NOFOLLOW, so a link planted between the check and the open fails.
sub with_lock {
    my ( $docroot, $code, %o ) = @_;
    my $dir = _lz($docroot) . '/robots';
    return { ok => 0, error => "The robots storage folder is a symbolic link, so nothing was done: $dir" } if -l $dir;
    eval { make_path( $dir, { mode => 0700 } ) } unless -d $dir;
    return { ok => 0, error => "The robots storage folder is not a plain folder, so nothing was done: $dir" } if -l $dir || !-d $dir;
    my $lock = "$dir/lock";
    if ( lstat $lock ) {
        return { ok => 0, error => "The robots lock file is not a plain file, so nothing was done: $lock" } if -l _ || !-f _;
    }
    sysopen( my $fh, $lock, O_WRONLY | O_CREAT | O_NOFOLLOW, 0600 )
        or return { ok => 0, error => "The robots lock cannot be opened: $!" };
    my $end = Time::HiRes::time() + _lock_wait( $o{wait} );
    until ( flock( $fh, LOCK_EX | LOCK_NB ) ) {
        if ( Time::HiRes::time() >= $end ) {
            close $fh;
            return {
                ok      => 0,
                refused => 1,
                error => $o{busy} // 'Another robots action is running on this site. Nothing was changed; try again in a moment.'
            };
        }
        Time::HiRes::sleep(0.1);
    }
    my $r = eval { $code->() };
    my $e = $@;
    close $fh;
    return $r // { ok => 0, error => ( $e =~ s/\n\z//r ) || 'the action failed' };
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

# ---- the roots the operator has left to themselves ----------------------------

sub _left_file { return _lz( $_[0] ) . '/robots/left.list' }

# A label is a path of plain components: `.` for the docroot, else components that
# are not empty, `.` or `..` (a directory named a..b is a component like any other).
sub label_ok {
    my ($l) = @_;
    return 0 unless defined $l && length $l;
    return 1 if $l eq '.';
    return 0 if $l =~ m{\A/};
    for my $c ( split m{/}, $l, -1 ) {
        return 0 if !length $c || $c eq '.' || $c eq '..';
    }
    return 1;
}

sub _left {
    my ($docroot) = @_;
    my $c = _slurp( _left_file($docroot) );
    return () unless defined $c;
    return grep { label_ok($_) } map { s/\r?\n\z//r } split /^/, $c;
}

sub _left_set {
    my ( $docroot, @labels ) = @_;
    my $file = _left_file($docroot);
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    return "the robots storage folder is a symbolic link: $dir" if -l $dir;
    eval { make_path( $dir, { mode => 0700 } ) } unless -d $dir;
    return "the robots storage folder is not a plain folder: $dir" if -l $dir || !-d $dir;

    # Written by a temporary name and a rename, so a link at left.list is replaced
    # and never written through.
    my %seen;
    my @u = sort grep { !$seen{$_}++ } @labels;
    return write_atomic( $file, join( '', map { "$_\n" } @u ), 0600 );
}

# What a root's file is, for the actions that read it: { info, state, old, scan, why }
# where state is refused, absent, block, none (hand-written, no block) or malformed.
sub _inspect {
    my ($info) = @_;
    my %r = ( info => $info );
    if ( $info->{refused} ) { @r{qw(state why)} = ( 'refused', $info->{refused} ); return \%r }
    my $old = -e $info->{file} ? _slurp( $info->{file} ) : undef;
    if ( -e $info->{file} && !defined $old ) { @r{qw(state why)} = ( 'refused', 'robots.txt cannot be read' ); return \%r }
    if ( !defined $old || !length $old ) { $r{state} = 'absent'; return \%r }
    $r{old}   = $old;
    $r{scan}  = scan($old);
    $r{state} = $r{scan}{state};
    $r{why} = $r{state} eq 'malformed' ? $r{scan}{why} : 'it has no lazysite block' if $r{state} ne 'block';
    return \%r;
}

# Everything an action needs, or { error }.
#
# `left` is the entries of the left list that APPLY in this run: the root is one of
# the site's roots, its robots.txt exists (lstat answers) and does not hold one
# well-formed block. An entry that does not apply is ignored in this run and stays in
# the list - a file briefly missing, a directory briefly unreadable or a conf briefly
# without an alias must not cost the operator a decision. `left_all` is every entry,
# for adopt, which alone removes entries (see _definitely_stale).
sub context {
    my ($docroot) = @_;
    $docroot = _norm_docroot($docroot);
    return { error => 'No site directory given.' } unless defined $docroot && -d $docroot;
    my $conf  = _conf_keys($docroot);
    my $org   = _root_origins( $docroot, origin( $conf->{site_url} ) );
    my @roots = map { root_info( $docroot, $_ ) } content_roots($docroot);
    my %seen;
    my %apply;
    my %have = map  { $_->{label} => $_ } @roots;
    my @all  = grep { !$seen{$_}++ } _left($docroot);
    for my $l (@all) {
        my $i = $have{$l} or next;
        next unless defined $i->{file} && lstat $i->{file};
        my $c = -f _ ? _slurp( $i->{file} ) : undef;
        next if defined $c && length $c && scan($c)->{state} eq 'block';
        $apply{$l} = 1;
    }
    return {
        docroot  => $docroot,
        settings => settings($docroot),
        conf     => $conf,
        origins  => $org,
        left     => \%apply,
        left_all => \@all,
        roots    => \@roots,
    };
}

# Is this entry of the left list stale for a reason seen in THIS run? Only then does
# adopt remove it: the root is not among the site's roots; or its directory was read
# and robots.txt answered "no such file"; or the file holds one well-formed block.
# Any other answer (permission, I/O, a name that is not a directory) keeps it.
sub _definitely_stale {
    my ($info) = @_;
    return 1 unless $info;
    return 0 unless defined $info->{dir};
    opendir( my $dh, $info->{dir} ) or return 0;
    closedir $dh;
    if ( !lstat $info->{file} ) { return $!{ENOENT} ? 1 : 0 }
    return 0 if -l _ || !-f _;
    my $c = _slurp( $info->{file} );
    return 0 unless defined $c;
    return length $c && scan($c)->{state} eq 'block' ? 1 : 0;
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

# Write the left list when it is not what the file holds. Only adopt calls it.
# Returns undef or the reason.
sub _save_left {
    my ( $ctx, @labels ) = @_;
    my %s;
    my $new = join '', map { "$_\n" } sort grep { !$s{$_}++ } @labels;
    my $raw = _slurp( _left_file( $ctx->{docroot} ) );
    return undef if defined $raw ? $new eq $raw : !length $new;
    return _left_set( $ctx->{docroot}, @labels );
}

# ---- the actions --------------------------------------------------------------

sub _write_root {
    my ( $ctx, $info ) = @_;
    my %r = ( root => $info->{label} );
    return { %r, state => 'refused', why => $info->{refused} } if $info->{refused};
    return { %r, state => 'left' } if $ctx->{left}{ $info->{label} };
    my $lines = _lines_for( $ctx, $info );
    my $f     = _inspect($info);
    return { %r, state => 'refused', why => $f->{why} } if $f->{state} eq 'refused';
    my $mode = -e $info->{file} ? ( ( stat $info->{file} )[2] & 07777 ) : undef;
    my ( $new, $state );
    if ( $f->{state} eq 'absent' ) {
        $new   = append_block( '', $lines );
        $state = 'created';
    }
    elsif ( $f->{state} eq 'block' ) {
        $new   = replace_block( $f->{scan}, $lines );
        $state = $new eq $f->{old} ? 'unchanged' : 'written';
    }
    else {
        return {
            %r,
            state => 'hand-written',
            why   => $f->{state} eq 'malformed'
            ? "robots.txt is left alone: $f->{why}"
            : 'robots.txt has no lazysite block, so it is left alone',
        };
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

sub _refused_any { return scalar grep { $_->{state} eq 'refused' } @_ }

sub _site {
    my ($docroot) = @_;
    my $d = _norm_docroot($docroot);
    return ( undef, { ok => 0, error => 'No site directory given.' } ) unless defined $d && -d $d;
    return ($d);
}

sub do_write {
    my ($docroot) = @_;
    my ( $d, $err ) = _site($docroot);
    return $err if $err;
    return _off() unless enabled($d);
    return with_lock(
        $d,
        sub {
            my $ctx = context($d);
            return { ok => 0, error => $ctx->{error} } if $ctx->{error};
            my @res = map { _write_root( $ctx, $_ ) } @{ $ctx->{roots} };
            return {
                ok      => _refused_any(@res) ? 0 : 1,
                roots   => \@res,
                message => _summary( 'robots.txt', @res ),
                ( _refused_any(@res) ? ( error => _summary( 'robots.txt', @res ) ) : () ),
            };
        }
    );
}

# status is a pure read, on or off: it takes no lock, writes nothing (the left list
# included), and answers while another action holds the lock.
sub do_status {
    my ($docroot) = @_;
    my ( $d, $err ) = _site($docroot);
    return $err if $err;
    {
        my $ctx = context($d);
        return { ok => 0, error => $ctx->{error} } if $ctx->{error};
        my $on = enabled($d) ? 1 : 0;
        my @res;
        for my $info ( @{ $ctx->{roots} } ) {
            my %r = ( root => $info->{label} );
            if ( $info->{refused} ) { push @res, { %r, state => 'refused', why => $info->{refused} }; next }
            my $lines = eval { _lines_for( $ctx, $info ) };
            if ( !$lines ) { push @res, { %r, state => 'refused', why => $@ =~ s/\n\z//r }; next }
            if ( $ctx->{left}{ $info->{label} } ) { push @res, { %r, state => 'left', why => 'left to the operator' }; next }
            my $f = _inspect($info);
            if ( $f->{state} eq 'refused' ) { push @res, { %r, state => 'refused', why => $f->{why} } }
            elsif ( $f->{state} eq 'absent' ) { push @res, { %r, state => 'absent' } }
            elsif ( $f->{state} eq 'block' ) {
                my $same = replace_block( $f->{scan}, $lines ) eq $f->{old};
                push @res, { %r, state => $same ? 'written' : 'out-of-date' };
            }
            else { push @res, { %r, state => 'hand-written', why => $f->{why}, would_add => $lines } }
        }
        return {
            ok       => 1,
            enabled  => $on,
            settings => $ctx->{settings},
            list     => Lazysite::Robots::Crawlers::release(),
            roots    => \@res,
            message  => _summary( 'robots.txt', @res ),
        };
    }
}

# What a label is called in a sentence for the operator: the docroot's `.` is "the
# site's own robots.txt".
sub _name { return $_[0] eq '.' ? "the site's own robots.txt" : $_[0] }

# The question adopt asks when it is given no choice: the roots that are hand-written
# and undecided, in the shape the manager page draws - `message` as a sentence and
# `conflicts` as one list item each (starter/manager/extension-config.md, the
# renderActionChoice function) - and, for the callers that read JSON, `roots` with
# the lines each would be given.
sub _ask {
    my ( $ctx, $pending, $forgot ) = @_;
    my $kept = 'lazysite/robots/replaced/';
    my @conf;
    my @roots;
    for my $f (@$pending) {
        my $lbl  = _name( $f->{info}{label} );
        my $root = $f->{info}{label};
        my $add = $f->{state} eq 'malformed' ? 'Add: not possible here, it would be a second block.' : 'Add: keeps your lines and puts the block after them.';
        my $n = $f->{state} eq 'none' ? ' (' . scalar( @{ $f->{scan}{lines} } ) . ' line' . ( @{ $f->{scan}{lines} } == 1 ? '' : 's' ) . ' of yours)' : '';
        my $replace = "Replace: writes the block alone and keeps a copy of your file in $kept.";
        push @conf, "$lbl: hand-written - $f->{why}$n. $add $replace Leave: keeps it yours and skips it.";
        my $lines = eval { _lines_for( $ctx, $f->{info} ) };
        push @roots, { root => $root, state => 'hand-written', why => $f->{why}, ( $lines ? ( would_add => $lines ) : () ) };
    }
    my $lead = defined $forgot ? "Every Leave is forgotten ($forgot). " : '';
    unless (@$pending) {
        return {
            ok      => 1,
            message => $lead . 'No hand-written robots.txt is waiting for a choice.'
                . ( %{ $ctx->{left} } ? ' Left to you: ' . join( ', ', map { _name($_) } sort keys %{ $ctx->{left} } ) . '. Choose Decide again to be asked about them.' : '' ),
            roots => [],
        };
    }
    my $n = @$pending;
    return {
        ok           => 1,
        needs_choice => 1,
        message => $lead . "$n hand-written robots.txt file" . ( $n == 1 ? '' : 's' ) . ' ' . ( $n == 1 ? 'waits' : 'wait' )
            . ' for a choice: ' . join( ', ', map { _name( $_->{info}{label} ) } @$pending )
            . '. The choice applies to all of them at once; Status shows the lines each would be given.',
        conflicts => \@conf,
        roots     => \@roots,
    };
}

sub _keep_copy {
    my ( $ctx, $label, $old ) = @_;
    my $dir = _lz( $ctx->{docroot} ) . '/robots/replaced';
    return ( undef, "the folder for the kept copy is a symbolic link: $dir" ) if -l $dir;
    eval { make_path( $dir, { mode => 0700 } ) } unless -e $dir;
    return ( undef, "the folder for the kept copy cannot be made, or is not a plain folder: $dir" ) if -l $dir || !-d $dir;
    ( my $name = $label eq '.' ? 'docroot' : $label ) =~ s{[^A-Za-z0-9._-]+}{_}g;
    my @t = gmtime;
    my $stamp = sprintf '%04d%02d%02dT%02d%02d%02dZ', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ];
    for my $n ( 0 .. 99 ) {
        my $file = "$dir/$name-$stamp" . ( $n ? "-$n" : '' ) . '.txt';
        if ( sysopen( my $fh, $file, O_WRONLY | O_CREAT | O_EXCL, 0600 ) ) {
            binmode $fh;
            my $ok = ( print {$fh} $old ) && close $fh;
            if ( !$ok ) { unlink $file; return ( undef, "the kept copy cannot be written: $!" ) }
            return ( "lazysite/robots/replaced/" . ( $file =~ m{([^/]+)\z} )[0] );
        }
        return ( undef, "the kept copy cannot be created: $!" ) unless $!{EEXIST};
    }
    return ( undef, 'the kept copy cannot be named' );
}

sub do_adopt {
    my ( $docroot, $choice ) = @_;
    $choice //= '';
    return { ok => 0, error => 'Choose add, replace, leave or ask.' } unless $choice =~ /\A(?:add|replace|leave|ask)?\z/;
    my ( $d, $err ) = _site($docroot);
    return $err if $err;
    return _off() unless enabled($d);
    return with_lock(
        $d,
        sub {
            my $ctx = context($d);
            return { ok => 0, error => $ctx->{error} } if $ctx->{error};
            my $forgot;

            # adopt alone removes entries from the left list, and only for a reason seen
            # in this run (_definitely_stale); `keep` is what the list will hold.
            my %have = map { $_->{label} => $_ } @{ $ctx->{roots} };
            my %keep = map { $_ => 1 } grep { !_definitely_stale( $have{$_} ) } @{ $ctx->{left_all} };
            if ( $choice eq 'ask' ) {
                $forgot      = scalar keys %{ $ctx->{left} };
                $ctx->{left} = {};
                %keep        = ();
            }
            my @found = map { _inspect($_) } @{ $ctx->{roots} };
            my @pending = grep { ( $_->{state} eq 'none' || $_->{state} eq 'malformed' ) && !$ctx->{left}{ $_->{info}{label} } } @found;
            if ( $choice eq '' || $choice eq 'ask' ) {
                my $lerr = _save_left( $ctx, keys %keep );
                return { ok => 0, error => "The left list cannot be written: $lerr" } if $lerr;
                return _ask( $ctx, \@pending, $forgot );
            }
            my %pending = map { $_->{info}{label} => 1 } @pending;
            my @res;
            for my $f (@found) {
                my $info = $f->{info};
                my %r    = ( root => $info->{label} );
                if ( $f->{state} eq 'refused' ) { push @res, { %r, state => 'refused', why => $f->{why} }; next }
                if ( $ctx->{left}{ $info->{label} } ) { push @res, { %r, state => 'left' }; next }
                if ( !$pending{ $info->{label} } ) {
                    push @res, { %r, state => 'skipped', why => $f->{state} eq 'block' ? 'robots.txt already holds the block' : 'there is no hand-written robots.txt here' };
                    next;
                }
                if ( $choice eq 'leave' ) { $ctx->{left}{ $info->{label} } = 1; $keep{ $info->{label} } = 1; push @res, { %r, state => 'left' }; next }
                if ( $choice eq 'add' && $f->{state} eq 'malformed' ) {
                    push @res, { %r, state => 'refused', why => "the block is not added: $f->{why}" };
                    next;
                }
                my $lines = eval { _lines_for( $ctx, $info ) };
                if ( !$lines ) { push @res, { %r, state => 'refused', why => $@ =~ s/\n\z//r }; next }
                my $mode = ( stat $info->{file} )[2] & 07777;
                my $kept;
                if ( $choice eq 'replace' ) {
                    my ( $k, $kerr ) = _keep_copy( $ctx, $info->{label}, $f->{old} );
                    if ($kerr) { push @res, { %r, state => 'refused', why => "robots.txt is not replaced: $kerr" }; next }
                    $kept = $k;
                }
                my $new = $choice eq 'add' ? append_block( $f->{old}, $lines ) : append_block( '', $lines );
                my $werr = write_atomic( $info->{file}, $new, $mode );
                if ($werr) { push @res, { %r, state => 'refused', why => $werr } }
                else { push @res, { %r, state => 'written', ( defined $kept ? ( kept => $kept ) : () ) } }
            }
            my $lerr = _save_left( $ctx, keys %keep );
            my $bad  = _refused_any(@res) || $lerr;
            my $msg  = _summary( "robots.txt ($choice)", @res );
            my @kept = map { "$_->{root} kept as $_->{kept}" } grep { $_->{kept} } @res;
            $msg .= ' A copy of the replaced file: ' . join( '; ', @kept ) . '.' if @kept;
            return {
                ok      => $bad ? 0 : 1,
                roots   => \@res,
                message => $msg,
                ( $bad ? ( error => $lerr || $msg ) : () ),
            };
        }
    );
}

# The block out of each file; a file left with nothing but whitespace is deleted.
# It is the on_disable hook, which the manager runs AFTER the extension's entry has
# gone from lazysite.conf (Manager::Extensions::action_extension_disable), so it is
# refused while the extension is on: a click on it would take the block out of a
# site that still says it manages it.
sub do_remove {
    my ($docroot) = @_;
    my ( $d, $err ) = _site($docroot);
    return $err if $err;
    return { ok => 0, error => 'The block is removed when the extension is switched off; it is on, so nothing was changed.' }
        if enabled($d);

    # The disable hook: it waits up to 30 seconds for the lock, and a refusal says what
    # was left and how to finish, because nothing else retries it from the manager.
    return with_lock(
        $d,
        sub { _remove_blocks($d) },
        wait => 30,
        busy => 'The extension is off, but another robots action held the lock for 30 seconds, so the lazysite block was LEFT in the robots.txt files. '
            . 'To finish, enable the robots extension and disable it again; that takes the block out.',
    );
}

sub _remove_blocks {
    my ($d) = @_;
    my $ctx = context($d);
    return { ok => 0, error => $ctx->{error} } if $ctx->{error};
    my @res;
    for my $info ( @{ $ctx->{roots} } ) {
        my %r = ( root => $info->{label} );
        my $f = _inspect($info);
        if ( $f->{state} eq 'refused' ) { push @res, { %r, state => 'refused', why => $f->{why} }; next }
        if ( $f->{state} eq 'absent' ) { push @res, { %r, state => 'absent' }; next }
        if ( $f->{state} eq 'none' ) { push @res, { %r, state => 'unchanged', why => 'robots.txt holds no lazysite block' }; next }
        if ( $f->{state} eq 'malformed' ) {
            push @res, { %r, state => 'hand-written', why => "robots.txt is left alone: $f->{why}" };
            next;
        }
        my $new = remove_block( $f->{scan} );
        if ( $new !~ /\S/ ) {
            if ( unlink $info->{file} ) { push @res, { %r, state => 'deleted' } }
            else { push @res, { %r, state => 'refused', why => "cannot delete robots.txt: $!" } }
            next;
        }
        my $werr = write_atomic( $info->{file}, $new, ( stat $info->{file} )[2] & 07777 );
        push @res, $werr ? { %r, state => 'refused', why => $werr } : { %r, state => 'removed' };
    }
    return {
        ok      => _refused_any(@res) ? 0 : 1,
        roots   => \@res,
        message => _summary( 'robots.txt', @res ),
        ( _refused_any(@res) ? ( error => _summary( 'robots.txt', @res ) ) : () ),
    };
}

1;
