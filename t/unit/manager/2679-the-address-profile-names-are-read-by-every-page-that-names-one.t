#!/usr/bin/perl
# SM1677 (step 1): THE NAMES OF THE ADDRESS PROFILES, FOR EVERY PAGE THAT OFFERS ONE.
#
# The survey found who can see the names. Listing the profiles (address-profiles) is
# manage_users; the Files page got the names from `principals` and `acl-get`
# (manage_content or manage_domains). A caller who may edit a setting that names a
# profile but holds none of those - a holder of manage_config alone on the Config page
# and an extension's settings, of manage_forms, manage_data, manage_connectors or
# manage_notifications alone on Handlers - could be shown a picker with nothing in it.
# The one route for every page is `address-profile-names`: the names, never an entry,
# a note, a count or a time, for a caller holding any capability whose page names one.
# No capability is added: the action is gated by the ones that exist.
#
# Also here, the two things the step settles on the way:
# - `kind` is no longer a declared parameter of address-profile-set (a profile has no
#   kind, SM1343); the dispatch still refuses one sent, by name;
# - a handler field's profile-name check is the store's.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir repo_root);
use Lazysite::Auth::Acl                ();
use Lazysite::Manager::AddressProfiles ();
use Lazysite::ControlApi::Actions      ();

my $root = repo_root();

sub site {
    my ($store) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/auth");
    open my $fh, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$fh} "site_name: T\n";
    close $fh;
    if ( defined $store ) {
        open my $s, '>', "$d/lazysite/auth/address-profiles.json" or die $!;
        print {$s} $store;
        close $s;
    }
    return $d;
}

sub names_for {
    my ( $d, %who ) = @_;
    local $Lazysite::Auth::Acl::DOCROOT = $d;
    return Lazysite::Manager::AddressProfiles::address_profile_names(%who);
}

subtest 'the names alone' => sub {
    my $d = site( encode_json(
            { vpn    => { entries => [ { cidr => '198.51.100.0/24', note => 'the secret network' } ] },
              office => { entries => [ { cidr => '203.0.113.0/24',  note => '' } ] } } ) );
    for my $who ( [ 'a manager of config', { actor => 'cfg', held => { manage_config => 1 }, confined => 0, operator => 0 } ],
        [ 'the operator', { actor => 'sjm', operator => 1 } ],
        [ 'a domain-confined caller', { actor => 'dom', held => { manage_config => 1 }, confined => 1 } ] )
    {
        my ( $name, $w ) = @{$who};
        my $r = names_for( $d, %{$w} );
        ok $r->{ok}, "$name: answered";
        is_deeply $r->{names}, [ 'office', 'vpn' ], "$name: the names, sorted";
        is_deeply [ sort keys %{$r} ], [ 'names', 'ok' ], "$name: and nothing else - no entry, note, count or time";
        unlike encode_json($r), qr/198\.51|203\.0\.113|secret/, "$name: no address or note anywhere in the answer";
    }
    my $none = names_for( site( encode_json( {} ) ), actor => 'cfg', held => { manage_config => 1 } );
    is_deeply $none->{names}, [], 'a site with no profiles is an empty list, not a refusal';
    my $anon = names_for( $d, actor => '' );
    is $anon->{kind}, 'forbidden', 'no account asking: refused';
};

subtest 'a store that cannot be read is not "no profiles"' => sub {
    my $d = site('this is not json');
    my $r = names_for( $d, actor => 'cfg', held => { manage_config => 1 } );
    ok !$r->{ok}, 'refused';
    is $r->{kind}, 'cannot-tell', 'says it cannot tell';
    like $r->{error}, qr/address-profiles\.json/, 'and names the file';
};

subtest 'a capability reaches the names only if it can edit a setting that names a profile' => sub {
    my $d = site( encode_json( { office => { entries => [] } } ) );
    $Lazysite::Handlers::DOCROOT = $d;
    for my $c (qw(manage_users manage_config manage_content manage_domains)) {
        my $r = names_for( $d, actor => 'a', held => { $c => 1 } );
        ok $r->{ok}, "a holder of $c alone reads the names";
    }
    for my $c (qw(manage_forms manage_data manage_connectors manage_notifications)) {
        my $r = names_for( $d, actor => 'a', held => { $c => 1 } );
        ok !$r->{ok} && $r->{kind} eq 'forbidden', "a holder of $c alone is refused: no built-in handler type it governs names a profile";
    }
    ok !names_for( $d, actor => 'a', held => {} )->{ok}, 'a caller holding nothing is refused';
    ok !names_for( $d, actor => 'a', held => { write_content => 1, ui => 1 } )->{ok}, 'and so is one holding capabilities of no such page';
    ok names_for( $d, actor => 'a', held => {}, operator => 1 )->{ok}, 'the operator is not asked';
    my %cap = Lazysite::ControlApi::Actions::cookie_caps();
    ok !exists $cap{'address-profile-names'}, 'the action carries no fixed capability list';
    my %self = Lazysite::ControlApi::Actions::cookie_gates_itself();
    ok $self{'address-profile-names'}, 'it declares that it decides for itself, and why';
    my %tools = Lazysite::ControlApi::Actions::mcp_twins();
    ok !exists $tools{'address-profile-names'}, 'it is not an MCP tool: the listing (address-profiles) is the agent\'s';
    my %mut = Lazysite::ControlApi::Actions::mutating();
    ok !$mut{'address-profile-names'}, 'and it changes nothing';
};

subtest 'address-profile-set declares no kind, and still refuses one by name' => sub {
    my $actions = do {
        no warnings 'once';
        \%Lazysite::ControlApi::Actions::ACTION;
    };
    my @names = map { $_->{name} } @{ $actions->{'address-profile-set'}{params} };
    is_deeply [ sort @names ], [ 'entries', 'name' ], 'name and entries only';
    open my $fh, '<', "$root/lazysite-manager-api.pl" or die $!;
    local $/;
    my $api = <$fh>;
    close $fh;
    like $api, qr/grep \{ \$_ eq 'kind' \} keys %\{\$req\}\s*\)\s*\?\s*\{ ok => 0, kind => 'invalid', field => 'kind'/,
        'the dispatch still refuses a kind sent, by name (ruling 108)';
};

subtest 'the profile-name rule of a handler field is the store\'s' => sub {
    require Lazysite::Auth::AddressProfiles;
    require Lazysite::Handlers;
    my $src;
    {
        open my $fh, '<', "$root/lib/Lazysite/Handlers.pm" or die $!;
        local $/;
        $src = <$fh>;
        close $fh;
    }
    unlike $src, qr/\[A-Za-z0-9\]\[A-Za-z0-9_\.-\]\{0,63\}/, 'Handlers.pm carries no second copy of the name rule';
    like $src, qr/Lazysite::Auth::AddressProfiles::valid_name\(\$n\)/, 'it asks the store';
    ok !Lazysite::Auth::AddressProfiles::valid_name($_), "the store refuses '$_', so a handler field does" for ( 'Office', 'a.b', 'A1' );
    ok Lazysite::Auth::AddressProfiles::valid_name($_), "the store takes '$_'" for qw(office vpn-1 a_b);
};

done_testing;
