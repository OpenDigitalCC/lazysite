#!/usr/bin/perl
# SM1677 (step 1): AN ADDRESS PROFILE IS PICKED FROM A LIST, ON EVERY MANAGER PAGE.
#
# THE RULE (the owner, 28 December 2026: "wherever they are used, the named profiles
# are offered as a dropdown ... so we dont need to have ip addresses manually set").
# Wherever a manager control names an address profile, the operator picks from the
# profiles that exist; no profile name is typed. That is one piece of functionality,
# so it gets one helper, mgProfileSelect() in the shared manager layout, beside
# mgPrincipalSelect() (t/lint/47 holds that one for people and groups).
#
# WHY A TEST. The survey found the same job done four ways: a per-profile <select> on
# the Files page, another on the Groups page, and bare text boxes on the Config page,
# the extension settings page and the handlers page. A mistyped name in a text box is
# refused at save by the server, which is the enforcement; this lint is the
# affordance, and it stops the next profile-naming control being drawn as free text.
#
# WHAT IS KNOWN, FROM ONE LIST
#   * the Config keys that take profile names (%CONFIG_KEYS);
#   * the extension descriptor keys that take them (%DESCRIPTOR_KEYS);
#   * the field type that names them in a descriptor or a handler schema
#     (address_profiles), which the extension settings page and the handlers page
#     must draw with the helper.
# A setting added to a list below must be drawn with the helper; a setting that names
# profiles and is not in a list is found by its own description (a note that says it
# names "address profiles" but is typed as `text`) and fails here.
#
# WIRED, NOT JUST PRESENT. A page that mentions mgProfileSelect( somewhere has not drawn a
# field with it: the call can sit in dead code while the field is a plain input. So the
# last subtest RENDERS a field of type address_profiles through each page's own
# field-drawing function (Config's renderSiteForm, the extension settings page's
# renderForm, the handlers page's fieldFor), in node, and asserts the picker's markup and
# no free-text input for that field.
#
# WHAT IT CANNOT CATCH. A new free-text control that names profiles and whose key, field
# type and description do not say so: it is in no list here and says nothing the scan
# reads. The list at the top, the field type and a description that says "address
# profiles" are the three ways it is found; a control with none of them is not.
#
# NOT COVERED, ON PURPOSE: starter/manager/address-profiles.md is where addresses are
# ENTERED, so it keeps its text inputs; trusted_proxies and auth_proxy_trusted_from
# name addresses, not profiles, until a later step of SM1677 changes them.
use strict;
use warnings;
use Test::More;
use File::Find;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "$p: $!";
    local $/;
    return <$fh>;
}

# The Config page's keys whose value is a list of profile names.
my @CONFIG_KEYS = qw(manager_addresses manager_addresses_deny signin_addresses signin_addresses_deny);

# Extension descriptor keys whose value is profile names, by extension file.
my %DESCRIPTOR_KEYS = ( 'extensions/bad-url-blocker.pl' => [qw(bad_url_exempt)], );

# Every manager surface, at any depth (the t/lint/46 lesson: a glob that stops at one
# level stops looking).
my @pages;
for my $dir ( "$root/starter/manager", "$root/starter/lazysite/manager" ) {
    next unless -d $dir;
    find( { no_chdir => 1, wanted => sub { push @pages, $_ if /\.(?:md|tt)\z/ && -f $_ } }, $dir );
}
@pages = sort @pages;
cmp_ok( scalar @pages, '>=', 8, 'found the manager pages' );

my $layout = "$root/starter/lazysite/manager/layout.tt";
my $ltext  = slurp($layout);

# Code only: comments and TT comments stripped, so a page that explains the rule is
# not found guilty of what it explains (the t/lint/47 lesson).
sub code_of {
    my ($text) = @_;
    my $code = join "\n", grep { !m{^\s*(?://|\#)} } split /\n/, $text;
    $code =~ s/\[%\#.*?%\]//gs;
    $code =~ s{/\*.*?\*/}{}gs;
    return $code;
}

subtest 'the shared picker exists, once, in the layout' => sub {
    for my $fn (qw(mgSetProfiles mgLoadProfiles mgProfileSelect mgProfileNext mgProfileChosen mgProfileAdd mgProfileRemove)) {
        like( $ltext, qr/\bwindow\.\Q$fn\E\s*=/, "the layout defines $fn for every page to use" );
    }
    my @also;
    for my $p (@pages) {
        next if $p eq $layout;
        ( my $rel = $p ) =~ s{\A\Q$root/\E}{};
        push @also, $rel if code_of( slurp($p) ) =~ /window\.mgProfileSelect\s*=|function\s+mgProfileSelect\b/;
    }
    is_deeply( \@also, [], 'no page defines a second mgProfileSelect' );
};

subtest 'a Config key that names profiles is an address_profiles field, drawn by the helper' => sub {
    my $path = "$root/starter/manager/config.md";
    my $text = slurp($path);
    for my $k (@CONFIG_KEYS) {
        my ($entry) = $text =~ /(\{\s*key:\s*'\Q$k\E'.*?)(?=\n\s*\{\s*key:|\n\];)/s;
        ok( defined $entry, "config.md declares $k" ) or next;
        like( $entry, qr/type:\s*'address_profiles'/, "$k is type 'address_profiles'" );
        unlike( $entry, qr/type:\s*'text'/, "$k is not free text" );
    }
    like( code_of($text), qr/\bmgProfileSelect\s*\(/, 'config.md draws an address_profiles field with mgProfileSelect()' );
    like( code_of($text), qr/address_profiles/,       'config.md knows the field type' );
};

subtest 'a descriptor key that names profiles is an address_profiles field' => sub {
    for my $file ( sort keys %DESCRIPTOR_KEYS ) {
        my $text = slurp("$root/$file");
        for my $k ( @{ $DESCRIPTOR_KEYS{$file} } ) {
            my ($entry) = $text =~ /(key\s*=>\s*'\Q$k\E'.*?\n\s*\},)/s;
            ok( defined $entry, "$file declares $k" ) or next;
            like( $entry, qr/type\s*=>\s*'address_profiles'/, "$k is type 'address_profiles'" );
        }
    }
    my $page = code_of( slurp("$root/starter/manager/extension-config.md") );
    like( $page, qr/address_profiles/,        'the extension settings page knows the field type' );
    like( $page, qr/\bmgProfileSelect\s*\(/, '...and draws it with mgProfileSelect()' );
};

subtest 'a handler field of type address_profiles is drawn by the helper' => sub {
    my $page = code_of( slurp("$root/starter/manager/handlers.md") );
    like( $page, qr/address_profiles/,        'handlers.md knows the field type' );
    like( $page, qr/\bmgProfileSelect\s*\(/, '...and draws it with mgProfileSelect()' );
};

subtest 'a setting that says it names address profiles is not free text' => sub {
    my @offenders;

    # A descriptor entry typed `text` whose own words say it names address profiles.
    for my $ext ( glob("$root/extensions/*.pl") ) {
        my $text = slurp($ext);
        ( my $rel = $ext ) =~ s{\A\Q$root/\E}{};
        while ( $text =~ /(key\s*=>\s*'([^']+)'(?:(?!\bkey\s*=>).)*?)(?=\bkey\s*=>|\z)/gs ) {
            my ( $chunk, $key ) = ( $1, $2 );
            next unless $chunk =~ /type\s*=>\s*'text'/;
            push @offenders, "$rel: $key" if $chunk =~ /(?:names? of |\()address profiles?\b/i;
        }
    }

    # A Config schema entry typed `text` whose own words say it names address profiles.
    my $cfg = slurp("$root/starter/manager/config.md");
    while ( $cfg =~ /\{\s*key:\s*'([^']+)'(.*?)(?=\n\s*\{\s*key:|\n\];)/gs ) {
        my ( $key, $body ) = ( $1, $2 );
        $body =~ s{^\s*//[^\n]*\n}{}mg;    # the next entry's comment is not this one's words
        next unless $body =~ /type:\s*'text'/;
        push @offenders, "starter/manager/config.md: $key" if $body =~ /address profiles?\b/i;
    }
    is_deeply( [ sort @offenders ], [], 'every setting that names address profiles is picked from a list' )
        or diag( join "\n  ", '', @offenders, '',
        'A setting that names address profiles is drawn with mgProfileSelect(): declare it',
        "type 'address_profiles' (a descriptor, a handler schema) or add its key to the",
        'lists at the top of this file.' );
};

subtest 'no page but the layout builds the per-profile choice' => sub {
    my @rolled;
    for my $p (@pages) {
        next if $p eq $layout;
        ( my $rel = $p ) =~ s{\A\Q$root/\E}{};
        my $code = code_of( slurp($p) );
        push @rolled, "$rel: builds data-addr-profile markup" if $code =~ /data-addr-profile\s*=\s*"'?\s*\+|data-addr-profile="/;
        push @rolled, "$rel: lists address profiles from its own variable"
            if $code =~ /\b(?:ADDRESS_PROFILES|addressProfiles)\.forEach\b/;
    }
    is_deeply( \@rolled, [], 'the allow/deny choice and the profile list are the helper\'s' )
        or diag( join "\n  ", '', @rolled, '', 'Call mgProfileSelect({ mode: "allowdeny", ... }) from the shared layout.' );
};

subtest 'a field of type address_profiles is DRAWN as the picker by each page, not as a text input' => sub {
    require PageScript;
    require JSON::PP;
    require File::Temp;
    chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
    ok( length $node && -x $node, 'node is present to render the pages' ) or return;
    my $src = sub { PageScript::page_source("$root/starter/manager/$_[0]") };
    my ( $cfg, $ext, $hdl ) = map { $src->($_) } qw(config.md extension-config.md handlers.md);
    my ($schema) = $cfg =~ /(var SITE_SCHEMA = \[.*?\n\];)/s or die 'no SITE_SCHEMA';
    my $keys = JSON::PP::encode_json( \@CONFIG_KEYS );
    my $dir  = File::Temp->newdir;
    my $run  = sub {
        my ( $name, @parts ) = @_;
        open my $fh, '>', "$dir/$name.js" or die $!;
        print {$fh} join( "\n", PageScript::profile_picker_js(), @parts );
        close $fh;
        my ($line) = grep {/^\{/} split /\n/, `\Q$node\E \Q$dir/$name.js\E 2>&1`;
        my $o = eval { JSON::PP::decode_json( $line // '' ) };
        return $o // { error => 'the page script did not run' };
    };
    my $c = $run->( 'config',
        'var availableLayouts = null; var SERVICE_PRESETS = {}; var location = { protocol: "https:", host: "x" };',
        $schema, PageScript::extract_function( $cfg, 'esc' ), PageScript::extract_function( $cfg, 'renderSiteForm' ),
        "mgSetProfiles(['office']); var html = renderSiteForm({}); var out = {};
         $keys.forEach(function (k) { out[k] = { picker: html.indexOf('data-profile-pick=\"1\" data-name=\"' + k + '\"') >= 0,
           typed: html.indexOf('<input type=\"text\" name=\"' + k + '\"') >= 0 }; });
         console.log(JSON.stringify(out));" );
    for my $k (@CONFIG_KEYS) {
        ok( $c->{$k} && $c->{$k}{picker},  "config.md draws $k as the picker" );
        ok( $c->{$k} && !$c->{$k}{typed}, "config.md draws no text input for $k" );
    }
    my $e = $run->( 'ext',
        PageScript::extract_function( $ext, 'renderForm' ), PageScript::extract_function( $ext, 'renderRecords' ),
        'function esc(s) { return String(s || ""); }',
        "mgSetProfiles(['office']); var h = renderForm({ id: 'x', config_schema: [ { key: 'k1', label: 'K', type: 'address_profiles' } ] }, { k1: 'office' });
         console.log(JSON.stringify({ picker: h.indexOf('data-profile-pick=\"1\" data-name=\"k1\"') >= 0, typed: /<input type=\"text\" name=\"k1\"/.test(h) }));" );
    ok( $e->{picker},  'the extension settings page draws an address_profiles field as the picker' );
    ok( !$e->{typed},  '...and no text input for it' );
    my $h = $run->( 'handlers',
        join( "\n", map { PageScript::extract_function( $hdl, $_ ) } qw(fieldFor pickField escHtml) ),
        "var TABLES = null, CONNECTORS = null; mgSetProfiles(['office']);
         var h = fieldFor('h-a', { key: 'k1', label: 'K', type: 'address_profiles' }, 'office');
         console.log(JSON.stringify({ picker: h.indexOf('data-profile-pick=\"1\"') >= 0, typed: /<input class=\"mg-inp\" type=\"text\"/.test(h) }));" );
    ok( $h->{picker}, 'the handlers page draws an address_profiles field as the picker' );
    ok( !$h->{typed}, '...and no text input for it' );
};

subtest 'the profile editor keeps its text inputs' => sub {
    my $text = slurp("$root/starter/manager/address-profiles.md");
    like( $text, qr/<input\b/, 'address-profiles.md is where addresses are entered' );
    unlike( code_of($text), qr/\bmgProfileSelect\s*\(/, 'and does not pick a profile from a list' );
};

done_testing();
