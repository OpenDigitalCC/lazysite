#!/usr/bin/perl
# SM1518 R3: the three Hestia scripts that run a blanket `chmod 2775` over every directory
# of the docroot (and the moved engine tree) then take every directory below
# lazysite/auth and lazysite/forms back to 2770, so lazysite/forms/submissions does not
# stay 2775 and open to any local user. They chown to www-data and cannot run here,
# so the test reads the order and the arguments.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
for my $s (qw(lazysite-hestia-deploy.sh lazysite-fcgi.sh lazysite-app.sh)) {
    my $path = "$root/installers/hestia/$s";
    open my $fh, '<', $path or die "$path: $!";
    local $/;
    my $text = <$fh>;
    close $fh;
    my $blanket = index( $text, 'chmod 2775' );
    my $narrow  = index( $text, '-type d -exec chmod 2770' );
    ok( $blanket >= 0, "$s: has the blanket 2775 pass" );
    ok( $narrow > $blanket, "$s: takes the directories below the stores back to 2770, after it" );
    like( $text, qr{for sd in "\$\w+/auth" "\$\w+/forms"}, "$s: and it covers both stores" );
}

done_testing;
