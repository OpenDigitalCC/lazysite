package Lazysite::Payments::Pages;

# SM1587: THE PAY PAGE THE PAYMENTS EXTENSION SHIPS. The page a staff pay link opens is
# pages/pay.md in the extension's payload, declared in hooks.site_pages: core serves it at the
# path `pay_path` answers while the extension is on, and a page of the site's own at that path
# wins. Core names no extension; the path is the extension's own setting, payments_pay_page
# (default /pay).
#
#   pay_path   the hook's function: ( $ctx ) -> the site path, or nothing when the configuration
#              cannot be read or is faulty (the page then does not appear, rather than appearing
#              at a path nobody chose). A path core cannot serve (core serves plain segments of
#              letters, digits, hyphens and underscores) is refused by core, which logs it;
#              `lazysite check` says so, and `copy` refuses it.
#   copy       the control-API action payments-pay-page-copy: writes the shipped page to the
#              site's own content at that path, through the manager's own page-write routine,
#              and does nothing when the site already has a page there.
use strict;
use warnings;
use Cwd            ();
use File::Basename qw(dirname);

# The pattern core serves a page path by (lazysite-processor/extensions.pm, _site_page_base).
my $SERVABLE = qr{ \A / ( [A-Za-z0-9] [A-Za-z0-9_-]* (?: / [A-Za-z0-9] [A-Za-z0-9_-]* )* ) \z }x;

sub servable {
    my ($path) = @_;
    return defined $path && $path =~ $SERVABLE ? 1 : 0;
}

# The configured path, or undef when the configuration is faulty or unreadable.
sub configured {
    my ($lz) = @_;
    return undef unless defined $lz && length $lz;
    require Lazysite::Payments::Config;
    my ($cfg) = Lazysite::Payments::Config::load($lz);
    return undef unless $cfg;
    my $v = $cfg->{payments_pay_page};
    return defined $v && length $v ? $v : '/pay';
}

# The hook: ( \%context ) -> a path.
sub pay_path {
    my ($ctx) = @_;
    return undef unless ref $ctx eq 'HASH';
    return configured( $ctx->{lazysite_dir} );
}

# The shipped page: pages/pay.md beside this module's lib, in the payload.
sub shipped_file {
    my $mod = $INC{'Lazysite/Payments/Pages.pm'};
    return undef unless defined $mod;
    my $real = Cwd::realpath($mod) // return undef;
    my $dir = dirname( dirname( dirname( dirname($real) ) ) ); # lib/Lazysite/Payments/Pages.pm -> the payload
    return "$dir/pages/pay.md";
}

# payments-pay-page-copy: ( \%params, \%ctx ) -> { ok, copied, path, message }.
sub copy {
    my ( $p, $ctx ) = @_;
    my $docroot = $ctx->{docroot};
    require Lazysite::Paths;
    my $path = configured( Lazysite::Paths::lazysite_dir($docroot) );
    return { ok => 0, kind => 'payments-config', error => 'the payments configuration is faulty or cannot be read, so the page\'s path is not known' }
        unless defined $path;
    return { ok => 0, kind => 'payments-config',
        error => "payments_pay_page ($path) is not a path a page can be served at: use letters, digits, hyphens and underscores, such as /pay" }
        unless servable($path);
    my ($rel) = $path =~ $SERVABLE;
    $rel .= '.md';

    my $src = shipped_file();
    return { ok => 0, kind => 'internal', error => 'the extension\'s pay page is not in its payload' }
        if !defined $src || -l $src || !-f $src;
    open my $fh, '<:encoding(UTF-8)', $src or return { ok => 0, kind => 'internal', error => 'the extension\'s pay page cannot be read' };
    my $content = do { local $/; <$fh> };
    close $fh;

    require Lazysite::Manager::Common;
    require Lazysite::Manager::Files;
    no warnings 'once';    # the manager modules' own package variables, set for this call
    local $Lazysite::Manager::Common::DOCROOT  = $docroot;
    local $Lazysite::Manager::Files::DOCROOT   = $docroot;
    local $Lazysite::Manager::Files::auth_user = $ctx->{user} // '';
    local $Lazysite::Manager::Files::action    = 'payments-pay-page-copy';

    # A page already there - the site's .md, or a .url - is left exactly as it is.
    ( my $url_rel = $rel ) =~ s/\.md\z/.url/;
    for my $r ( $rel, $url_rel ) {
        my $v = Lazysite::Manager::Common::validate_path($r);
        return { ok => 0, kind => ( $v->{kind} // 'invalid-path' ), error => $v->{error} // "cannot resolve $r" } unless $v->{ok};
        return { ok => 1, copied => 0, path => "/$rel", message => "The site already has a page at $path, so nothing was changed." }
            if -e $v->{full};
    }

    my $r = Lazysite::Manager::Files::action_save( "/$rel", $ctx->{user} // '', $content );
    return { ok => 0, kind => ( $r->{kind} // 'refused' ), error => $r->{error} // 'the page could not be written' } unless $r->{ok};
    return { ok => 1, copied => 1, path => "/$rel",
        message => "The pay page was copied to $path as a page of this site's own (/$rel). Edit it there; it wins over the extension's, is never updated, and stays when the extension is turned off." };
}

1;
