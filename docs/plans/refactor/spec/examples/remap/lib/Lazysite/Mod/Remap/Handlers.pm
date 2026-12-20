package Lazysite::Mod::Remap::Handlers;

# The remap module's handlers. Every function here is named in module.json and
# takes ( $ctx, $args ). Nothing here opens a file, reads %ENV, prints, or names a
# Lazysite:: package outside Lazysite::Mod::Remap and Lazysite::Module::API: the
# context object is the only route to the request, storage, identity, the access
# log and the response (MODULE-SPEC 8, F-01 to F-23).

use strict;
use warnings;
use Lazysite::Mod::Remap::Rules ();

our $VERSION = '1.0.0';

my $RULES_FILE = 'rules.conf';

# --- request.unmatched (decide) ---------------------------------------------
#
# Called only when no route, page, static file or alias answered (the alias
# module is ordered before us by "after": ["aliases"]), only for GET and HEAD,
# and only while the rules store holds a file ("when" in module.json: the
# dispatcher checks both without loading this code). Returns a response, or
# $ctx->decline to let the next handler (and finally the 404) answer. Any other
# return value is a fault (MODULE-SPEC 6.1), so "no opinion" is always said.
sub unmatched {
    my ( $ctx, $args ) = @_;
    my $rules = $ctx->storage('rules')->cached( $RULES_FILE, \&_rules_only );
    return $ctx->decline unless $rules && @$rules;
    my $req = $ctx->request;
    my ( $rule, $location ) =
        Lazysite::Mod::Remap::Rules::match_rule( $rules, $req->host, $req->path, $req->query_string );
    return $ctx->decline unless $rule;

    # The counts and the last-used date are DERIVED from the access log (ruled
    # 2026-09-09): one source, no second store, no extra write on the request path.
    $ctx->log->field( rr => $rule->{prefix} );
    $ctx->log->info( 'remap redirect', host => $req->host, to => $location, code => $rule->{code} );
    return $ctx->response->redirect( $rule->{code}, $location );
}

# Parse callback for the per-process cache: invalid lines are not rules, and a
# request never reports them (a save already refused them).
sub _rules_only {
    my ($text) = @_;
    my ( $rules, undef ) = Lazysite::Mod::Remap::Rules::parse_rules( $text // '' );
    return $rules;
}

# --- scope ---------------------------------------------------------------------
#
# SM975: a token naming no scope is a grant nobody confined, and reaches no host.
# Otherwise the core's one rule for host-addressed actions decides (SM976).
sub _host_in_scope {
    my ( $ctx, $host ) = @_;
    my $id = $ctx->identity;
    return 0 if $id->is_token && !@{ $id->scopes };
    return $ctx->acl->may_reach_domain($host) ? 1 : 0;
}

# --- action remap-list ---------------------------------------------------------
sub list {
    my ( $ctx, $args ) = @_;
    my ( $rules, $errors ) =
        Lazysite::Mod::Remap::Rules::parse_rules( $ctx->storage('rules')->read_text($RULES_FILE) // '' );

    my %stat = map { ( "$_->{host} $_->{prefix}" => { hits => 0, last => undef } ) } @$rules;
    my $scan = $ctx->accesslog->scan(
        has    => 'rr',
        fields => [qw(t h rr)],
        each   => sub {
            my ($rec) = @_;
            my $s = $stat{ ( $rec->{h} // '' ) . ' ' . ( $rec->{rr} // '' ) } or return;
            $s->{hits}++;
            $s->{last} = $rec->{t} if !defined $s->{last} || $rec->{t} > $s->{last};
        },
    );

    my $id     = $ctx->identity;
    my $filter = $id->is_token || @{ $id->scopes };
    my @out;
    for my $r (@$rules) {
        next if $filter && !_host_in_scope( $ctx, $r->{host} );
        my $s = $stat{"$r->{host} $r->{prefix}"};
        push @out, { %$r, hits => $s->{hits}, last_used => $s->{last} };
    }
    return $ctx->ok(
        rules    => \@out,
        errors   => [ map { _error_text( $ctx, $_ ) } @$errors ],
        recorded => ( $scan->{files} ? 1 : 0 ),
        note     => ( $scan->{files} ? undef : $ctx->t('remap.note.no_log') ),
    );
}

# --- action remap-save ---------------------------------------------------------
sub save {
    my ( $ctx, $args ) = @_;
    my $p    = $args->{params};
    my $host = lc( $p->{host} // '' );
    return $ctx->refuse( invalid => $ctx->t('remap.err.host_required'), field => 'host' )
        unless length $host;
    return $ctx->refuse( forbidden => $ctx->t( 'remap.err.out_of_scope', host => $host ) )
        unless _host_in_scope( $ctx, $host );
    my $given = $p->{rules};
    return $ctx->refuse( invalid => $ctx->t('remap.err.rules_list'), field => 'rules' )
        unless ref $given eq 'ARRAY';

    my $store = $ctx->storage('rules');
    my ( $existing, undef ) = Lazysite::Mod::Remap::Rules::parse_rules( $store->read_text($RULES_FILE) // '' );
    my @lines = map { join ' ', @{$_}{qw(host prefix dest code)} } grep { $_->{host} ne $host } @$existing;
    for my $r (@$given) {
        return $ctx->refuse( invalid => $ctx->t('remap.err.rule_object'), field => 'rules' )
            unless ref $r eq 'HASH';
        push @lines, join ' ', $host, ( $r->{prefix} // '' ), ( $r->{destination} // '' ), ( $r->{code} // 302 );
    }
    my $text = "# URL remapper rules (SM802) - host prefix destination [301|302]\n" . join( "\n", @lines ) . "\n";

    # Write only text that parses with no errors: a file the request path would
    # half-apply says it redirects and does not.
    my ( $rules, $errors ) = Lazysite::Mod::Remap::Rules::parse_rules($text);
    if (@$errors) {
        my @words = map { _error_text( $ctx, $_ ) } @$errors;
        return $ctx->refuse( invalid => join( '; ', @words ), field => 'rules', errors => \@words );
    }
    $store->write_text( $RULES_FILE, $text );    # atomic; dies store_unwritable on failure
    $ctx->log->info( 'remap rules saved', host => $host, rules => scalar @$given );
    return $ctx->ok( rules => scalar @$rules );
}

sub _error_text {
    my ( $ctx, $e ) = @_;
    return $ctx->t( "remap.err.parse.$e->{code}", line => $e->{line}, value => $e->{value} );
}

1;
