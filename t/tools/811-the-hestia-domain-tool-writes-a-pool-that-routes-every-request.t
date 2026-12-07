#!/usr/bin/perl
# SM1534 (ruling 341): THE POOL CONF THE HESTIA DOMAIN TOOL WRITES CARRIES FRONT_DOOR=1.
#
# The lazysite-fcgi template sends the pool every dynamic request (the form handler, the manager
# API, MCP, DAV, the auth wrapper's requests), and it is the pool's front door that tells them
# apart; a pool without FRONT_DOOR=1 renders pages and answers everything else as a page that
# does not exist. `lazysite-hestia-domain add --fcgi` writes the conf the unit reads, so it writes
# the key, beside the others, in the block that writes the pool's conf (t/tools/790 holds the
# deploy's conf and its migration; t/integration/833 the pool that reads it).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }

my $tool = slurp("$root/tools/lazysite-hestia-domain.pl");
my ($block) = $tool =~ /(my \$conf = pool_conf_path\(\$domain\);.*?write_kv_file\(.*?\n        \);)/s;
ok( $block, 'found the block that writes the pool conf' ) or TestHelper::cannot_run('the tool changed shape');
my @keys = $block =~ /\[ (\w+)\s*=>/g;
is_deeply( [ sort @keys ], [ sort qw(DOCROOT USER GROUP CGIBIN WORKERS MAX_REQUESTS FRONT_DOOR) ],
    'the pool conf carries its keys, CGIBIN (n957) and FRONT_DOOR' ) or diag "@keys";
like( $block, qr/\[ FRONT_DOOR => 1 \]/, 'FRONT_DOOR is 1' );

# The launcher reads every key the tool writes.
my $pool = slurp("$root/tools/lazysite-pool.pl");
like( $pool, qr/\$ENV\{FRONT_DOOR\}/, 'and the launcher reads FRONT_DOOR' );
like( $pool, qr/\bRELAY_MAX=\s+most relayed requests/, 'and documents RELAY_MAX beside it (SM1512 R1)' );

done_testing();
