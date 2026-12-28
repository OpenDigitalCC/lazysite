#!/usr/bin/perl
# SM1677 (step 1), second pass: WHICH CAPABILITIES READ THE ADDRESS PROFILE NAMES.
#
# The rule: a capability reaches `address-profile-names` only if it can edit a setting
# that names a profile. Beside manage_users, manage_config, manage_content and
# manage_domains, that is the capability of a handler type whose schema declares a field
# of type `address_profiles`, found in the type registry by field type when the request
# is made and never by an extension's name (ruling 370). Driven with a FIXTURE extension
# (not the Odoo one) that declares two handler types:
#
# - `probe` (capability manage_forms) with an address_profiles field: a holder of
#   manage_forms alone reads the names while the extension is on, and is refused when
#   it is off
# - `plain` (capability manage_data) with no such field: a holder of manage_data alone
#   is refused though the extension is on
# - none of the built-in types' capabilities (manage_connectors, manage_notifications,
#   and manage_forms and manage_data without the fixture) reaches the names
#
# And the held value under the store's name rule: a handler field holding a name the
# old looser rule took and the store's refuses (a capital, a dot) is refused on save,
# naming the field and the name and echoing no more than the name.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                         qw(site_tempdir);
use Lazysite::Manager::Extensions      qw(action_extension_enable action_extension_disable);
use Lazysite::Manager::AddressProfiles ();
use Lazysite::Auth::Acl                ();
use Lazysite::Handlers                 ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub fixture {
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/forms", "$d/lazysite/auth", "$base/extensions/probe/lib/Probe2680" );
    spit( "$d/lazysite/lazysite.conf",             "site_name: T\n" );
    spit( "$d/lazysite/auth/address-profiles.json", JSON::PP::encode_json( { office => { entries => [] } } ) );
    my $type = sub {
        my ( $label, $cap, @schema ) = @_;
        return {
            label => $label, cap => $cap, origins => ['form'],
            schema => [ { key => 'target', label => 'Target', type => 'text' }, @schema ],
            parse => 'Probe2680::Handler::parse', on_save => 'Probe2680::Handler::on_save',
            on_delete => 'Probe2680::Handler::on_delete', deliver => 'Probe2680::Handler::deliver',
        };
    };
    my $desc = {
        id => 'probe', name => 'Probe', contract => 1,
        config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
        owns => { hooks => { handler_types => {
                    probe => $type->( 'Probe', 'manage_forms', { key => 'from_profiles', label => 'From', type => 'address_profiles', slot => 'allow' } ),
                    plain => $type->( 'Plain', 'manage_data' ),
                } } },
    };
    my $json = JSON::PP->new->canonical->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( "$base/extensions/probe.pl", "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, "$base/extensions/probe.pl" or die $!;
    spit( "$base/extensions/probe/lib/Probe2680/Handler.pm", <<'PM' );
package Probe2680::Handler;
use strict; use warnings;
sub parse     { return { ok => 1 } }
sub on_save   { return { ok => 1 } }
sub on_delete { return { ok => 1 } }
sub deliver   { return { ok => 1 } }
1;
PM
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    $Lazysite::Handlers::DOCROOT            = $d;
    $Lazysite::Auth::Acl::DOCROOT           = $d;
    return $d;
}

sub names_as {
    my ($cap) = @_;
    return Lazysite::Manager::AddressProfiles::address_profile_names( actor => 'a', held => { $cap => 1 } );
}

my $d = fixture();

subtest 'with the extension off, no handler capability reaches the names' => sub {
    for my $c (qw(manage_forms manage_data manage_connectors manage_notifications)) {
        ok !names_as($c)->{ok}, "$c alone is refused: no handler type names a profile";
    }
};

my $r = action_extension_enable('extensions/probe.pl');
die 'the fixture did not enable: ' . ( $r->{error} // '?' ) unless $r->{ok};

subtest 'a handler type with an address_profiles field brings its capability in' => sub {
    my $n = names_as('manage_forms');
    ok $n->{ok}, 'manage_forms alone reads the names: the probe type it governs has an address_profiles field';
    is_deeply $n->{names}, ['office'], 'and gets the names';
};

subtest 'a type without one does not, and no built-in capability does' => sub {
    for my $c (qw(manage_data manage_connectors manage_notifications)) {
        my $n = names_as($c);
        ok !$n->{ok} && $n->{kind} eq 'forbidden', "$c alone is refused";
    }
};

subtest 'the fixed four still read the names' => sub {
    for my $c (qw(manage_users manage_config manage_content manage_domains)) { ok names_as($c)->{ok}, "$c alone reads them" }
};

subtest 'a held name the store\'s rule refuses is refused on save, naming the field and the name' => sub {
    for my $bad ( 'Office', 'hq.net' ) {
        my $s = Lazysite::Handlers::action_handler_save(
            { id => 'h1', type => 'probe', name => 'h1', target => 'x', from_profiles => $bad }, unconstrained => 1 );
        ok !$s->{ok}, "'$bad' is refused";
        is $s->{field}, 'from_profiles', 'the answer names the field';
        is $s->{error}, "from_profiles: '$bad' is not the name of an address profile", 'and the name, with nothing more of the value';
    }
    my $many = Lazysite::Handlers::action_handler_save(
        { id => 'h2', type => 'probe', name => 'h2', target => 'x', from_profiles => 'office, Hq' }, unconstrained => 1 );
    is $many->{error}, "from_profiles: 'Hq' is not the name of an address profile", 'one name of several: only the faulty name is echoed';
};

action_extension_disable('extensions/probe.pl');

subtest 'with the extension off again, its capability leaves' => sub {
    ok !names_as('manage_forms')->{ok}, 'manage_forms alone is refused again';
};

done_testing;
