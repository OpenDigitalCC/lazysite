#!/usr/bin/perl
# SM832: extension-list's `id` is a key extension-read accepts.
#
# Reported from the field (1311E-06): extension-list returned
# {"id": "bad-url-blocker", "_script": "extensions/bad-url-blocker.pl"}, and
# extension-read&extension=bad-url-blocker answered "no extension 'bad-url-blocker' is
# installed - call extension-list for the ids this site has". A caller who did
# exactly what the error said arrived back where they started.
#
# SM809 had already made the `extension` parameter reach the resolver. What it did
# not do was map an id to a script: the registry is keyed by path.
#
# NOT BY FILENAME, and this file runs against the REAL shipped extensions because
# that is where the convention breaks. Twelve of fourteen publish their filename
# stem as their id; audit.pl publishes `link-audit` and log.pl publishes
# `logging`. A stem rule passes on bad-url-blocker and fails silently on those
# two - so they are asserted by name.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use Lazysite::Manager::Extensions ();

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/extensions" ) unless -d "$root/extensions";

# extension_registry scans realpath("$DOCROOT/..")/extensions, so point DOCROOT one
# level below the repository root and it finds the shipped extensions directly.
$Lazysite::Manager::Extensions::DOCROOT = "$root/starter";

sub resolve {
    my ( $id, $script ) = @_;
    my ( $full, $why ) = Lazysite::Manager::Extensions::_resolve_extension_or_why( $id, $script );
    return ( $full ? ( $full =~ s{\A\Q$root\E/}{}r ) : undef, $why );
}

# --- THE CANARY -------------------------------------------------------------
{
    my ($got) = resolve( undef, 'extensions/bad-url-blocker.pl' );
    is( $got, 'extensions/bad-url-blocker.pl', 'the script path resolves, as it always did' );
}

# --- THE FINDING ------------------------------------------------------------
{
    my ($got) = resolve( 'bad-url-blocker', undef );
    is( $got, 'extensions/bad-url-blocker.pl',
        "the listing's `id` resolves to its script" );
}

# --- WHERE A FILENAME RULE WOULD HAVE FAILED --------------------------------
{
    my ($got) = resolve( 'link-audit', undef );
    is( $got, 'extensions/audit.pl', "an id that is not its filename still resolves (link-audit)" );
}
{
    my ($got) = resolve( 'logging', undef );
    is( $got, 'extensions/log.pl', "...and so does the other one (logging)" );
}

# --- THE BODY ROUTE (SM839) --------------------------------------------------
# extension-save names its target in the body's `script` key. SM832 resolved an id
# only for the `extension` parameter, so {"script": "link-audit"} was refused - and
# the refusal told the caller to pass the id. Both exceptions, on that route.
{
    my ($got) = resolve( undef, 'link-audit' );
    is( $got, 'extensions/audit.pl', 'an id in the body script key resolves (link-audit)' );
}
{
    my ($got) = resolve( undef, 'logging' );
    is( $got, 'extensions/log.pl', '...and the other exception (logging)' );
}
{
    my ( $got ) = resolve( undef, 'audit' );
    is( $got, undef, 'a filename stem that is nobody\'s id is refused on this route too' );
}

# The STEM of an extension whose id differs is not that extension's id, and resolving it
# would make "id" mean two things. The guess is confirmed against the declared id,
# so it is refused rather than accepted by accident.
{
    my ( $got, $why ) = resolve( 'audit', undef );
    is( $got, undef, "a filename stem that is not anybody's id is not accepted as one" );
}

# --- THE REFUSAL NAMES THE FIELD --------------------------------------------
{
    my ( $got, $why ) = resolve( 'no-such-extension', undef );
    is( $got, undef, 'an unknown id is refused' );
    like( $why, qr/`id`/,      'the refusal says which listing field to pass' );
    like( $why, qr/`_script`/, '...or the other one' );
    unlike( $why, qr/for the ids this site has\z/,
        'rather than pointing back at the listing and nothing more' );
}

done_testing();
