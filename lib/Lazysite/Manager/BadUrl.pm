package Lazysite::Manager::BadUrl;

# SM1445: the bad-URL blocker's two agent-facing actions, as ONE implementation that
# both doors call (the control API's `bad-url-blocks` and `bad-url-pattern-add`, and
# their MCP twins `list_bad_url_blocks` and `add_bad_url_pattern`). The CGI that
# answers passes the docroot and the account; nothing here reads a request.
#
# THE GRANT IS manage_config, no new one. The blocker's block, unblock and list actions
# already sit under it (SM128, SM704), and the Config page that holds these settings is
# a manage_config page; an agent that may set the site's title may add a probe pattern,
# which can only make the blocker count more of what is plainly a probe.
#
# Both are the instance's (the blocker's stores and its key belong to the instance), so a
# domain-confined grant is refused: the add by its `instance_wide` declaration, the read by asking
# the same rule itself (the declaration is for writes).
#
# R2 is a READ of what the Config page shows a sysop: the blocked addresses with when,
# how many hits and the path that tripped each, or who blocked it by hand; the site's own
# patterns; the built-ins switched off. Nothing more (the hit counters, which the page
# does not show, are not read), and no unblock: that stays the manager's and the
# `bad-url-unblock` action's.
#
# Switching a BUILT-IN off (R4) is not here on purpose: it lowers the blocker's guard
# and is the sysop's, on the Config page or in lazysite.conf.

use strict;
use warnings;
use Lazysite::BadUrl          ();
use Lazysite::Paths           ();
use Lazysite::Util            qw(log_event);
use Lazysite::Manager::Common ();

# The conf's last `key: value`, as the guard reads it (last match wins).
sub _conf_values {
    my ( $docroot, @keys ) = @_;
    my %want = map { $_ => 1 } @keys;
    my %v;
    my $lz = Lazysite::Paths::lazysite_dir($docroot);
    if ( defined $lz && open my $fh, '<', "$lz/lazysite.conf" ) {
        while ( my $l = <$fh> ) {
            $v{$1} = $2 if $l =~ /^\s*(\w+)\s*:\s*(.*?)\s*$/ && $want{$1};
        }
        close $fh;
    }
    return \%v;
}

sub _items { return [ grep { length } map { s/\A\s+|\s+\z//gr } split /,/, ( $_[0] // '' ) ] }

# R2. Without `ip`: every blocked address, with the site's patterns. With `ip`: whether
# that one address is blocked, and why.
sub action_blocks {
    my ( $docroot, $ip, %who ) = @_;
# The addresses are every visitor's, across the instance: a caller confined to some domains reads
# none. A read cannot be declared instance_wide (that list is for writes, t/lint/218), so the
# read asks the one rule itself; MCP passes its grant's scopes, the control API passes none.
    return { ok => 0, kind => 'forbidden', instance_wide => 1,
        error => 'The blocked addresses are every visitor\'s across the whole instance, and a domain-confined '
            . 'caller reads none of them: it acts on its own domains only. An operator reads them.' }
        if Lazysite::Manager::Common::caller_is_confined(%who);
    my ( $blocks, $fault ) = Lazysite::BadUrl::read_blocks($docroot);
    return { ok => 0, kind => 'store-uninspectable', error => "$fault; repair or remove lazysite/cache/bad-url-blocked.json (the site check names it)" }
        if length $fault;

    if ( defined $ip && length $ip ) {
        return { ok => 0, kind => 'invalid', field => 'ip',
            error => "'$ip' is not an address. Ask about one address at a time." }
            if $ip =~ /[^0-9a-fA-F:.]/;
        my $b = $blocks->{$ip};
        return { ok => 1, ip => $ip, blocked => JSON::PP::false, why => 'not blocked' } unless ref $b eq 'HASH';
        my $by = $b->{by};
        return {
            ok      => 1,
            ip      => $ip,
            blocked => JSON::PP::true,
            since   => $b->{since},
            count   => $b->{count},
            path    => $b->{path},
            ( defined $by && length $by ? ( by => $by ) : () ),
            why => ( defined $by && length $by )
            ? "blocked by hand by $by"
            : "blocked by the bad-URL counter: $b->{count} probe hits, the last on $b->{path}",
        };
    }

    my $c = _conf_values( $docroot, qw(bad_url_extra bad_url_builtin_off) );
    return {
        ok          => 1,
        blocks      => $blocks,
        extra       => _items( $c->{bad_url_extra} ),
        builtin_off => [ Lazysite::BadUrl::builtin_off_names( $c->{bad_url_builtin_off} ) ],
    };
}

# R1. Add one pattern to the site's own list (`bad_url_extra`). The rule is the Config
# page's own (Lazysite::BadUrl::validate_extra): a pattern that would block the site's
# own pages or nearly every address is refused, naming why. The write is the one conf
# writer, so it is committed to the site's history as the account that asked.
sub action_pattern_add {
    my ( $docroot, $user, $pattern ) = @_;
    return { ok => 0, kind => 'forbidden', error => 'A pattern is added by a signed-in account, and no account is asking.' }
        unless defined $user && length $user;
    return { ok => 0, kind => 'invalid', field => 'pattern', error => 'pattern is required: one part of a URL path, such as /secret-scan' }
        unless defined $pattern && !ref $pattern && $pattern =~ /\S/;
    ( my $p = $pattern ) =~ s/\A\s+|\s+\z//g;
    return { ok => 0, kind => 'invalid', field => 'pattern', error => 'Add one pattern at a time: it holds a comma.' }
        if $p =~ /,/;

    my $lz  = Lazysite::Paths::lazysite_dir($docroot);
    my $why = Lazysite::BadUrl::validate_extra( $p, $lz );
    return { ok => 0, kind => 'invalid', field => 'pattern', error => "'pattern' is refused: $why" } if length $why;

    my $have = _items( _conf_values( $docroot, 'bad_url_extra' )->{bad_url_extra} );
    return { ok => 0, kind => 'invalid', field => 'pattern',
        error => "'pattern' is refused: the site already keeps " . scalar @{$have} . ' patterns, the most there can be. Remove one on the Config page first.' }
        if @{$have} >= 100 && !grep { $_ eq $p } @{$have};

    local $ENV{LAZYSITE_ACTING_USER} = $user; # the history commit's author: Common's $auth_user is not set here
    my ( $ok, $err, $added ) = Lazysite::Manager::Common::conf_list_add(
        'bad_url_extra', $p, ',', "bad-url pattern added: $p" );
    return { ok => 0, error => "Cannot write the site configuration: $err" } unless $ok;

    log_event( 'INFO', 'bad-url-pattern-add', 'bad-URL pattern added', pattern => $p, user => $user ) if $added;
    return {
        ok      => 1,
        added   => ( $added ? JSON::PP::true : JSON::PP::false ),
        pattern => $p,
        extra   => _items( _conf_values( $docroot, 'bad_url_extra' )->{bad_url_extra} ),
    };
}

1;
