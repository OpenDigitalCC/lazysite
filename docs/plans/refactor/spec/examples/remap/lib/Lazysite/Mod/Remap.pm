package Lazysite::Mod::Remap;

# The remap module's root package (module.json "entry"). It holds the version
# and nothing else; the registry builder checks that $VERSION equals the
# manifest's "version". Handlers live in Lazysite::Mod::Remap::Handlers and the
# pure rules logic in Lazysite::Mod::Remap::Rules.

use strict;
use warnings;

our $VERSION = '1.0.0';

1;
