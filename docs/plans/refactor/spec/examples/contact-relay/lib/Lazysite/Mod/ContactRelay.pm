package Lazysite::Mod::ContactRelay;

# The contact relay's root package (module.json "entry"). It holds the version
# and nothing else; the registry builder checks that $VERSION equals the
# manifest's "version". Handlers are in Lazysite::Mod::ContactRelay::Handlers,
# the pure message rules in Lazysite::Mod::ContactRelay::Message.

use strict;
use warnings;

our $VERSION = '1.0.0';

1;
