#!/usr/bin/perl

# SM747: the Odoo extension - a page uses Odoo through named operations.
#
# A FACILITY, NOT AN APPLICATION. What a page does with Odoo - list stock, take
# an order into a basket, record a timesheet - is an operation pack in OOM
# (libodoo-oom-perl), not code here; lazysite names an operation, binds its
# parameters, renders what it is handed and presents a plan for confirmation.
# The engine is Lazysite::Odoo; this file declares the extension and answers
# --describe and the Status button.
#
# THE DEPENDENCY IS DECLARED WITH ITS PACKAGE AND VERSION, because guessing the
# package from the module name would tell an operator to install
# libodoo-ops-perl, which does not exist. 0.02 is the first deb to carry the
# Ops layer (the 0.01 deb carries the mapper alone - filed to OOM 2026-10-12).

use strict;
use warnings;
use JSON::PP qw(encode_json);

BEGIN {
    # As the data extension: find the Lazysite tree beside this script, and leave
    # --describe answerable when it is not found.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    # SM1369 X7: its own modules are in its payload lib, beside this file (the X1
    # rule), found by the one resolver; --describe needs none of them.
    eval { require Lazysite::Extensions; Lazysite::Extensions::add_payload_lib( Cwd::abs_path(__FILE__) ); 1 };
}

exit run(@ARGV) if !caller;

sub describe {
    return {
        id          => 'odoo',
        name        => 'Odoo',
        description => 'Pages use an Odoo instance through named operations - '
            . 'listing facts, or planning and applying changes - under a '
            . 'connection user whose rights are set in Odoo. The operations '
            . 'come from OOM operation packs; lazysite holds no Odoo knowledge.',
        version     => '0.1',
        config_file => 'lazysite/odoo.conf',

        # SM409: born disabled, executes only while listed.
        contract => 1,

        config_schema => [
            { key => 'odoo_url', label => 'Odoo address', type => 'text',
                note => 'https:// to any host. Plain http:// is accepted only to this '
                    . 'host (127.0.0.1 or localhost) - never to a private network '
                    . 'address: reach an internal Odoo over https:// to its private name.' },
            { key => 'odoo_db', label => 'Odoo database', type => 'text',
                note => 'The database name on that Odoo instance.' },
            { key => 'odoo_login', label => 'Connection user (Odoo login)', type => 'text',
                note => 'A site-level Odoo account. Its rights are set IN ODOO and are what '
                    . 'bound every operation run through it; lazysite grants it nothing. '
                    . 'Its API key is set separately and never shown.' },
            { key => 'odoo_service_login', label => 'Service user for operations that act for a person (Odoo login)', type => 'text',
                note => 'Leave blank unless an operation acts for a signed-in person (the shop\'s writes, '
                    . 'pay.payable, pay.record). A second Odoo login, never the connection user and never an '
                    . 'administrator: Sales User, Contact Creation and Billing, and the read-only group on '
                    . 'payment providers the pay pack describes. OOM uses it only for an operation that '
                    . 'declares it acts for a person, and takes the person from their own session. Set with '
                    . 'odoo_service_key_file, or neither.' },
            { key => 'odoo_service_key_file', label => 'Service user\'s key file (file path)', type => 'text',
                note => 'A full path to a file holding the service user\'s API key, owned by the web server\'s '
                    . 'user and readable by it alone (chmod 600). Only the path is kept here; the key is '
                    . 'never shown, logged or returned.' },
            { key => 'odoo_timeout', label => 'Timeout per call (seconds)', type => 'text',
                default => '30',
                note    => 'How long one call to Odoo may take before it is given up and '
                    . 'the page told so.' },
            { key => 'odoo_max_kb', label => 'Largest answer accepted (KB)', type => 'text',
                default => '2048',
                note    => 'An answer over this is refused by name rather than read.' },
            { key => 'odoo_allow_writes', label => 'Allow writes', type => 'boolean',
                default => 'false',
                note    => 'Off: write operations can plan but never apply. Odoo\'s own '
                    . 'rights for the connection user still decide what an apply may do.' },
            { key => 'odoo_ca_file', label => 'CA bundle for the Odoo connection (file path)', type => 'text',
                note => 'Leave blank unless your Odoo is behind a certificate from a private '
                    . 'authority - the usual case for an internal Odoo reached over https:// to its '
                    . 'private name. A full path to a PEM file holding that authority\'s certificate; '
                    . 'it must be readable by the web server\'s user. It is used for the connection to '
                    . 'Odoo only: the rest of the server, and every other site on it, keeps the system '
                    . 'certificate store. Verification stays on.' },
            { key => 'odoo_remember_device', label => 'Offer "remember this device" at the two-factor step', type => 'boolean',
                default => 'false',
                note => 'Off: a person with two-factor authentication in Odoo is asked for the '
                    . 'code at every sign-in. On: the code step offers Odoo\'s own "don\'t ask '
                    . 'again on this device", and the browser keeps Odoo\'s device cookie (HttpOnly, '
                    . 'Secure, this site only) for as long as Odoo trusts it. Leave it off where a '
                    . 'browser is shared: whoever is signed in is responsible for that device. '
                    . 'Needs OOM 0.27 or later and an https:// site.' },
            { key => 'odoo_identity_ttl', label => 'Identity cookie lifetime (seconds)', type => 'text',
                default => '900',
                note => 'How long a page may show who a signed-in person is in Odoo before it is '
                    . 'asked of Odoo again (60 to 86400). Presentation only: never what a person '
                    . 'may do.' },
            { key => 'odoo_site_signin', label => 'The Odoo sign-in is the site sign-in', type => 'boolean',
                default => 'false',
                note => 'Off (the default): nothing changes. On: a person who signs in to Odoo through '
                    . 'this site (password, and the authenticator code where Odoo asks) is signed in to the '
                    . 'site as odoo:<their login>. No lazysite account is made or needed, and a person '
                    . 'disabled in Odoo cannot sign in. Pages show "Signed in as" with a sign-out that ends '
                    . 'the Odoo session too. Needs a secured site (a group that grants manager access) and '
                    . 'OOM 0.33 or later for groups.' },
            { key => 'odoo_group_map', label => 'Odoo groups that become site groups', type => 'text',
                validate => 'Lazysite::Odoo::SiteSignin::validate_group_map',
                note => 'Only with the Odoo sign-in as the site sign-in. Comma separated '
                    . '<Odoo group xml id> = <site group>, for example '
                    . 'sales_team.group_sale_salesman = sales, base.group_user = staff. Odoo is asked, as '
                    . 'the person, whether they hold each (at most 50); the held ones become site groups '
                    . 'that page access and file ACLs read. A site group that carries any capability '
                    . '(the manager, the API, anything on the Groups page) is refused by name: a person '
                    . 'signed in through Odoo is never given manager rights.' },
            # SM1328 (ruling 52): the one name every dialog and message says for Odoo.
            { key => 'odoo_display_name', label => 'Name shown for Odoo', type => 'text',
                default => 'Odoo',
                note => 'What the sign-in dialog, the sign-in page and button, and the messages a '
                    . 'visitor or a manager reads call Odoo - the name people know it by here. '
                    . 'Empty: they name nothing ("Sign in", "That sign-in was not accepted"). '
                    . 'A page already cached shows the old name until it is next rendered.' },
            { key => 'odoo_packs', label => 'Extra operation packs', type => 'text', list => ',',
                note => 'Leave blank unless you have installed an extra OOM operation pack. '
                    . 'An operation pack is a set of named Odoo operations (list, plan, apply); '
                    . 'OOM ships its own. Name each extra pack by its Perl namespace, comma '
                    . 'separated (for example Example::Odoo::Ops), and its operations become '
                    . 'callable by name from pages and agents beside OOM\'s.' },
            { key => 'odoo_daemon', label => 'Resident OOM (oomd)', type => 'text',
                default => 'off',
                note => 'off, on or required. Use on for any Odoo call a person waits for: oomd also remembers who a signed-in person is (for 60 seconds) and the field-definition check, which an in-process call asks Odoo again each time. On: the Odoo daemon extension\'s companion, oomd, a resident OOM that keeps OOM, '
                    . 'the operations, the sign-in and the TLS connection loaded, so a call takes tens of milliseconds '
                    . 'instead of most of a second. It runs under lazysited, so the daemon extension must be enabled '
                    . 'too, and needs the odoo-oom-tools package (oomd). If it is not running a call runs in-process '
                    . 'as before, slower and recorded as such. Required: the same, but a call is refused when the '
                    . 'daemon is not running, instead of falling back.' },
            { key => 'odoo_fields_stamp_ttl', label => 'Field-definition check interval (seconds)', type => 'text',
                default => '60',
                note => 'How long a call reuses what it last learned of Odoo\'s field definitions before asking '
                    . 'Odoo whether they changed (0 to 86400, default 60; OOM\'s own default is 5, which suits a '
                    . 'batch and not a page a person waits for). The trade-off: a field added or changed in Odoo '
                    . '(a module installed or upgraded) is seen by a page up to this long later. 0 asks on every call. '
                    . 'It is read through the connection user, so a person\'s own account needs no right to it.' },
            { key => 'odoo_data_cache', label => 'Answer repeat reads from a cache (0 or 1)', type => 'text',
                note => 'Leave blank for off. 1 lets a binding whose fixed values say max_age=SECONDS be answered '
                    . 'from a file while Odoo\'s own change signal for the model holds, and no read reaches Odoo '
                    . 'for it. With it off, max_age does nothing. The trade-off: a page can be up to max_age '
                    . 'seconds behind Odoo for a change the signal does not show.' },
            { key => 'odoo_data_cache_max_mb', label => 'Data cache size per login (MB)', type => 'text',
                note => 'Leave blank for OOM\'s own 200. Whole megabytes above 0; the oldest files go first. '
                    . 'Used only when the data cache above is 1.' },
            { key => 'odoo_cache_ttl_fields_unstamped', label => 'Field definitions kept for a login that cannot read the schema (seconds)', type => 'text',
                note => 'Leave blank for OOM\'s own 300. For a shop whose connection login is a portal user that may not '
                    . 'read ir.model.fields: how long its field definitions are used before they are fetched again '
                    . '(whole seconds; 3600 keeps them an hour). A field added in Odoo is seen up to this long later.' },
            { key => 'odoo_cache_ttl_stamp_denied', label => 'Odoo\'s refusal to read the schema is remembered (seconds)', type => 'text',
                note => 'Leave blank for OOM\'s own 300. How long a refusal to read ir.model.fields is remembered so '
                    . 'it is not asked again (whole seconds); set it with the setting above.' },
            { key => 'odoo_cache_stamp_conf', label => 'Ops config that reads the schema (name)', type => 'text',
                note => 'Leave blank unless your operator has placed an ops config whose login may read ir.model.fields in '
                    . 'lazysite/odoo/ops/. A NAME only (letters, digits, _ and -), never a path, a URL or a password: '
                    . 'OOM then keeps every login\'s field definitions until the schema changes.' },
            { key => 'odoo_daemon_workers', label => 'Resident OOM workers', type => 'text',
                default => '4',
                note => 'How many requests oomd serves at once (1 to 64). Set it to match the number of workers '
                    . 'your Odoo runs, which lazysite cannot read from Odoo.' },
            { key => 'odoo_pack_dirs', label => 'Operation pack directories', type => 'text', list => ':',
                note => 'Leave blank unless this site carries its own OOM operation packs. A colon '
                    . 'separated list of full paths, each a directory that holds pack directories '
                    . '(each with a pack.yaml), for example /var/www/example/lazysite/odoo-packs. '
                    . 'A pack is code that runs as this site, so a directory must exist and lie '
                    . 'under this site\'s own tree, or be /usr/share/odoo-oom/packs; any other is '
                    . 'refused by name. A pack\'s operations are named pack.operation and bind '
                    . 'like any other.' },
            { key => 'basket_binding_create', label => 'Basket: the binding create', type => 'text',
                note => 'The id of the Odoo binding that a guest\'s quotation is made by (a binding of shop.guest_basket). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_member_create', label => 'Basket: the binding member_create', type => 'text',
                note => 'The id of the Odoo binding that a signed-in person\'s held lines are moved by, once (shop.basket_from, a session binding). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_set', label => 'Basket: the binding set', type => 'text',
                note => 'The id of the Odoo binding that a guest\'s quotation line is changed by (shop.line; order and access token are the engine\'s). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_member_set', label => 'Basket: the binding member_set', type => 'text',
                note => 'The id of the Odoo binding that a signed-in person\'s line is changed by (shop.line, a session binding). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_read', label => 'Basket: the binding read', type => 'text',
                note => 'The id of the Odoo binding that a guest\'s quotation is read by (shop.basket; order and access token are the engine\'s). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_member_read', label => 'Basket: the binding member_read', type => 'text',
                note => 'The id of the Odoo binding that a signed-in person\'s basket is read by (shop.basket, a session binding). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_payable', label => 'Basket: the binding payable', type => 'text',
                note => 'The id of the Odoo binding that a quotation\'s version is read by (pay.payable; the payments setting names the same binding). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_price', label => 'Basket: the binding price', type => 'text',
                note => 'The id of the Odoo binding that a held line is priced by before a contact (shop.product). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_bands', label => 'Basket: the binding bands', type => 'text',
                note => 'The id of the Odoo binding that reads the availability of held lines (shop.availability). Blank leaves that part of the basket unavailable. '
                    . 'Set the binding\'s rate_per_visitor_hour to 240 or more and rate_per_hour to 5000 or more: a basket is changed often.' },
            { key => 'basket_binding_match', label => 'Basket: the binding match', type => 'text',
                note => 'The id of the Odoo binding that links a guest\'s paid order to the customer who holds the same email address (shop.guest_match, `credential: service`, `apply: immediate`, public mode; order and access token are the engine\'s). '
                    . 'Offered on the return page after payment, once the guest has typed the code mailed to their address. Blank leaves the match unavailable.' },
            { key => 'basket_mail_from', label => 'Basket: the From address of the confirmation code mail', type => 'text',
                note => 'The address the code is mailed from (one address). Blank uses the Form SMTP extension\'s own From.' },
            { key => 'basket_hold_days', label => 'Basket: days lines are held before a contact', type => 'text', default => '7',
                note => '1 to 7. A basket is held at most 7 days from its first line, however often it is used. `lazysite check` refuses a larger number.' },
            { key => 'basket_cache_ceiling', label => 'Basket: seconds a quotation\'s copy may be served', type => 'text', default => '900',
                note => '0 serves it until something changes it. Nothing tells lazysite of a change made in Odoo, so this is the longest a staff edit can go unseen.' },
            { key => 'basket_pay_url', label => 'Basket: the path of the pay page', type => 'text', default => '/pay',
                note => 'Where the basket component\'s Pay link goes: a path on this site, the payments page\'s own (payments_pay_page). Anything that is not a same-site path is /pay.' },
            { key => 'basket_max_records', label => 'Basket: most baskets held at once', type => 'text', default => '50000',
                note => 'A visitor key costs nothing to make, so the store has its own ceiling; a new basket past it is refused as full.' },
            { key => 'basket_rate_per_visitor_hour', label => 'Basket: store operations per visitor per hour', type => 'text', default => '600',
                note => 'Adds, changes and reads that never reach Odoo. A quotation change is counted by its binding\'s own caps.' },
            { key => 'basket_rate_per_hour', label => 'Basket: store operations per hour for the site', type => 'text', default => '20000',
                note => 'The same, for every visitor together.' },
            { key => 'readcache', label => 'Read cache: on (1) or off (0)', type => 'text', default => '1',
                note => '1 lets a binding that names a cache class (product, price, stock) be answered from a file for that class\'s time. It is inert until a binding names one. 0 makes every read live.' },
            { key => 'readcache_ttl_product', label => 'Read cache: seconds a product read is kept', type => 'text', default => '3600',
                note => 'Product data (name, description, category). 0 turns the class off: a binding that names it reads live.' },
            { key => 'readcache_ttl_price', label => 'Read cache: seconds a price read is kept', type => 'text', default => '600',
                note => 'A price on a list or product page. 0 turns the class off. The price at payment is never cached.' },
            { key => 'readcache_ttl_stock', label => 'Read cache: seconds a stock status is kept', type => 'text', default => '300',
                note => 'A stock status (never a count). 0 turns the class off. A read that names several classes is kept for the shortest.' },
            { key => 'readcache_max_mb', label => 'Read cache: most megabytes held', type => 'text', default => '200',
                note => 'The oldest entries go first once it is passed.' },
            { key => 'readcache_max_entries', label => 'Read cache: most entries held', type => 'text', default => '5000',
                note => 'Provisional: set from a measurement under load (SM1516). A fill past it is read live and not kept until the sweep has removed the oldest.' },
        ],

        owns => {
            config_keys =>
                [qw(odoo_url odoo_db odoo_login odoo_service_login odoo_service_key_file odoo_timeout odoo_max_kb odoo_allow_writes odoo_ca_file odoo_remember_device odoo_identity_ttl odoo_site_signin odoo_group_map odoo_display_name odoo_packs odoo_pack_dirs odoo_daemon odoo_daemon_workers odoo_fields_stamp_ttl odoo_data_cache odoo_data_cache_max_mb odoo_cache_ttl_fields_unstamped odoo_cache_ttl_stamp_denied odoo_cache_stamp_conf basket_binding_create basket_binding_member_create basket_binding_set basket_binding_member_set basket_binding_read basket_binding_member_read basket_binding_payable basket_binding_price basket_binding_bands basket_binding_match basket_mail_from basket_hold_days basket_cache_ceiling basket_max_records basket_rate_per_visitor_hour basket_rate_per_hour basket_pay_url readcache readcache_ttl_product readcache_ttl_price readcache_ttl_stock readcache_max_mb readcache_max_entries)],

            # NO `storage`, deliberately. lazysite/odoo/ holds the connection
            # user's key and plans carrying Odoo's own records; a site package
            # carries declared storage to another site, and neither belongs
            # there.
            # The page endpoint (SM411: it verifies its own caller).
            endpoints => ['lazysite-odoo.pl'],

            # SM1369 X2 (H-7, ruling 71): the two capabilities this extension
            # owns. manage_odoo (OM3) is its admin capability - the connection
            # user's key, the connection's state and the call record - which sat
            # under manage_connectors until X2; every group holding that is
            # topped up with this (`top_up_from`), so nothing changes for a
            # group. settle_odoo_writes (SM1276, rulings 10a-10c) is who may
            # say whether an Odoo change whose answer never came was made, on
            # another person's run, and dismiss a run. Each is described in
            # hooks.capability_info; core mirrors both from the extension index
            # (t/lint/76), never from a literal.
            capabilities => [qw(manage_odoo settle_odoo_writes)],

            deps => ['Odoo::Ops (libodoo-oom-perl >= 0.03)'],

            hooks => hooks(),
        },

        # SM1164 D1: a config save rewrites the daemon's config and tells the daemon.
        on_save => 'daemon-refresh',
        actions => [
            { id => 'status', label => 'Status', run => 'action', read => 1 },
            { id => 'daemon-refresh', label => 'Refresh the resident OOM', run => 'action', hidden => JSON::PP::true() },
        ],
    };
}

# SM1369 X2 (H-7, H-9): WHAT THIS EXTENSION DECLARES TO CORE, and core carries
# from the extension index: its capabilities' metadata, its ten control-API
# actions with their MCP twins, and the refusal kinds its answers carry. The
# wire is what it was before X2 - the names, the gates (manage_odoo for what
# was manage_connectors', with the top-up), the parameters, the twins'
# descriptions and schemas, the hints derived from each row - and the handlers
# are Lazysite::Odoo::Actions, in this extension's payload lib.
sub hooks {
    my $F   = JSON::PP::false();
    my $str = sub { { type => 'string' } };
    return {
        capability_info => {
            manage_odoo => {
                section => 'Site',
                label   => 'Odoo connection',
                title => 'Configure the Odoo connection: the connection user\'s key, each grant\'s and '
                    . 'scheduled binding\'s own Odoo account, the connection\'s state and the record of every call.',
                grants => 'Set and clear the API key of the Odoo connection user, and of the Odoo account a '
                    . 'lazysite account\'s MCP calls or a scheduled binding runs as (never read one back); read '
                    . 'the connection\'s state and the record of every Odoo call, which names who caused each, '
                    . 'through which binding and operation, and how it ended - never a payload or a credential. '
                    . 'Create, change, delete and schedule Odoo bindings (the odoo handler type), and run any Odoo '
                    . 'binding, as manage_connectors may call any connector. Was manage_connectors\' until 0.16.8 '
                    . '(ruling 71; the bindings, ruling 178): every group holding manage_connectors is topped up '
                    . 'with this on next use and by the upgrade, so nothing changes for a group.',
                top_up_from => ['manage_connectors'],
                unlocks => { ui => ['the Odoo extension\'s settings and Status (Extensions)'] },
            },
            settle_odoo_writes => {
                section => 'Operations',
                label   => 'Settle Odoo writes',
                title => 'Settle an Odoo write whose answer never came: say it was made or was '
                    . 'not, on any run, and dismiss a run. The run\'s own maker may decide for '
                    . 'their own run without this. Declared by the Odoo extension.',
                grants => 'Decide, for a change Odoo cannot be asked about, whether it was made, on a run anyone '
                    . 'made, and dismiss an unsettled run so it is no longer offered. Every decision and every '
                    . 'dismissal is one call record and one audit line naming who. The panel is the Unknown Odoo '
                    . 'writes page, linked from its card on Extensions - configure. Held by the operator group by default.',
                unlocks => { ui => ['the Unknown Odoo writes page of the Odoo extension (/manager/odoo-unknown-writes, linked from its card on Extensions - configure, /manager/extension-config)'] },
            },
        },

        # SM747 CU: the connection user. The key is set and cleared, never read.
        # SM747 E: every one has its MCP twin (R5, "All operations should also be
        # mcp tools"); `grant` names the lazysite account an MCP grant's own Odoo
        # account belongs to (Q2). An operation reaches an agent through a
        # BINDING, as it reaches a page: the binding's modes, callers and caps
        # decide, and only the fields it maps may be sent. An agent is an
        # AUTHENTICATED caller and never a visitor, so a binding that works on a
        # visitor's key is neither listed nor run here.
        api_actions => [
            { name => 'odoo-status', mcp => 'odoo_status', handler => 'Lazysite::Odoo::Actions::status',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', params => [],
                description => 'The Odoo connection: whether OOM is installed, the connection settings, whether the connection user (and each grant\'s and scheduled binding\'s own Odoo account) has a key, and when a scheduled key expires where OOM reports it - never the key - and the operations installed.',
                input_schema => { type => 'object', properties => {}, additionalProperties => $F },
            },
            { name => 'odoo-calls', mcp => 'odoo_calls', handler => 'Lazysite::Odoo::Actions::calls',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo',
                params => [ { name => 'binding', in => 'query' }, { name => 'limit', in => 'query' } ],
                description => 'The record of Odoo calls, newest first: who caused each, through which binding and operation, in which mode, and how it ended. Never a payload or a credential.',
                input_schema => { type => 'object',
                    properties => { binding => $str->(), limit => { type => 'integer' } }, additionalProperties => $F },
            },
            { name => 'odoo-secret-set', mcp => 'odoo_secret_set', handler => 'Lazysite::Odoo::Actions::secret_set',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', instance_wide => 1, mutates => 1,
                params => [
                    { name => 'secret', in => 'body', required => 1 },
                    { name => 'grant', in => 'body', note => 'a lazysite account: its MCP calls run as this Odoo account' },
                    { name => 'scheduled', in => 'body', note => 'a scheduled binding id: it runs as this Odoo login' },
                    { name => 'login', in => 'body', note => 'the Odoo login, with grant or scheduled' },
                ],
                description => 'Set the API key of the Odoo connection user, or - with `grant` and `login` - of the Odoo account a lazysite account\'s MCP calls run as, or - with `scheduled` (a binding id) and `login` - of the Odoo login that scheduled binding runs as. The key is stored on its own and never returned.',
                input_schema => { type => 'object',
                    properties => { secret => $str->(), grant => $str->(), scheduled => $str->(), login => $str->() },
                    required => ['secret'], additionalProperties => $F },
            },
            { name => 'odoo-secret-clear', mcp => 'odoo_secret_clear', handler => 'Lazysite::Odoo::Actions::secret_clear',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', instance_wide => 1, mutates => 1, destructive => 1,
                params => [ { name => 'grant', in => 'body' }, { name => 'scheduled', in => 'body' } ],
                description => 'Remove the Odoo connection user\'s API key, or - with `grant` - a grant\'s own Odoo account, or - with `scheduled` - a scheduled binding\'s own Odoo login.',
                input_schema => { type => 'object', properties => { grant => $str->(), scheduled => $str->() },
                    additionalProperties => $F },
            },
            # SM747 E: running a bound operation is gated by the BINDING - its
            # modes, callers and caps (Lazysite::Odoo::may_call) - as
            # connector-call is gated by its connector, so any signed-in caller
            # reaches the action and the binding decides. openWorld: the call
            # leaves this instance for Odoo.
            { name => 'odoo-bindings', mcp => 'odoo_bindings', handler => 'Lazysite::Odoo::Actions::bindings',
                gate => 'ALWAYS', always_reason => 'the BINDING decides, by its modes, callers and caps (Lazysite::Odoo::may_call), as the connector decides connector-call; this lists the bindings this account may run',
                params => [],
                description => 'The Odoo bindings this account may run: each one\'s operation, what it does, whether it writes, and the fields it takes.',
                input_schema => { type => 'object', properties => {}, additionalProperties => $F },
            },
            { name => 'odoo-run', mcp => 'odoo_run', handler => 'Lazysite::Odoo::Actions::run',
                gate => 'ALWAYS', always_reason => 'the BINDING decides, by its modes, callers and caps (Lazysite::Odoo::may_call), as the connector decides connector-call',
                mutates => 1, open_world => 1,
                params  => [
                    { name => 'binding', in => 'body', required => 1 },
                    { name => 'params', in => 'body', note => 'the request fields the binding maps; nothing else is taken' },
                ],
                description => 'Run an Odoo binding by its id with the fields it takes. A read answers its report; a write answers its plan to confirm with odoo_confirm, or - where the binding says immediate - applies it. The binding decides whether this account may, and how often.',
                input_schema => { type => 'object', properties => { binding => $str->(), params => { type => 'object' } },
                    required => ['binding'], additionalProperties => $F },
            },
            { name => 'odoo-confirm', mcp => 'odoo_confirm', handler => 'Lazysite::Odoo::Actions::confirm',
                gate => 'ALWAYS', always_reason => 'a plan is applied only by the account that made it, through the binding that decided the run (Lazysite::Odoo::may_call)',
                mutates => 1, open_world => 1,
                params  => [ { name => 'plan', in => 'body', required => 1 } ],
                description => 'Apply a plan odoo_run gave you, by its id. Only the account that made a plan may apply it, within an hour, through the binding as it stands now.',
                input_schema => { type => 'object', properties => { plan => $str->() }, required => ['plan'],
                    additionalProperties => $F },
            },
            # SM1278 (rulings 10b, 10c): the runs left unknown, an operator's
            # decision on one, and dismissing one. Listing and dismissing are
            # settle_odoo_writes'; a resume is gated by the run's binding inside
            # Lazysite::Odoo::resume, as a confirm is. openWorld: OOM reads the
            # run back from Odoo and applies the rest.
            { name => 'odoo-resume', mcp => 'odoo_resume', handler => 'Lazysite::Odoo::Actions::resume',
                gate => 'ALWAYS', always_reason => 'the run\'s BINDING decides who may resume it (Lazysite::Odoo::resume), as a confirm is decided; a change that cannot be read back is settled only by the run\'s maker or a holder of settle_odoo_writes, checked inside',
                mutates => 1, open_world => 1,
                params  => [
                    { name => 'run', in => 'body', required => 1, note => 'the run an apply named, or one from odoo-unknown-runs' },
                    { name => 'assume_done', in => 'body', note => 'change keys or numbers you say were made (the run\'s maker, or settle_odoo_writes)' },
                    { name => 'assume_not_done', in => 'body', note => 'change keys or numbers you say were not made' },
                ],
                description => 'Resume an Odoo run whose apply left a change unknown (its request was sent and no answer came), by the run an answer named. OOM reads each such change back first; one it cannot read back is refused unknown-outcome until you say it was made (assume_done) or was not (assume_not_done) - only the run\'s maker, or a holder of settle_odoo_writes, may say. The rest of the run is then applied.',
                input_schema => { type => 'object',
                    properties => { run => $str->(),
                        assume_done     => { type => 'array', items => $str->() },
                        assume_not_done => { type => 'array', items => $str->() } },
                    required => ['run'], additionalProperties => $F },
            },
            { name => 'odoo-unknown-runs', mcp => 'odoo_unknown_runs', handler => 'Lazysite::Odoo::Actions::unknown_runs',
                gate => ['settle_odoo_writes'], cookie_cap => 'settle_odoo_writes', params => [],
                description => 'The Odoo runs whose apply left a change unknown and that are not yet settled or dismissed, newest first: the binding, who made the run, when, and each change still unknown (its key, action, model and record). Never a value.',
                input_schema => { type => 'object', properties => {}, additionalProperties => $F },
            },
            { name => 'odoo-dismiss', mcp => 'odoo_dismiss', handler => 'Lazysite::Odoo::Actions::dismiss',
                gate => ['settle_odoo_writes'], cookie_cap => 'settle_odoo_writes', mutates => 1,
                params => [
                    { name => 'run', in => 'body', required => 1 },
                    { name => 'reason', in => 'body', note => 'a line of text kept with the run' },
                ],
                description => 'Dismiss an Odoo run left unknown: it is no longer offered for resuming, and is kept as dismissed with who, when and the reason given. Nothing is sent to Odoo.',
                input_schema => { type => 'object', properties => { run => $str->(), reason => $str->() },
                    required => ['run'], additionalProperties => $F },
            },
# SM1513 (ruling 373 items 6 and 8): the read cache. Not prefixed odoo-: these name the cache, and the
# core Cache page does not list them (a generic hook for that is filed as a feature request).
            { name => 'odoo-readcache-purge', mcp => 'odoo_readcache_purge', handler => 'Lazysite::Odoo::Actions::readcache_purge',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', instance_wide => 1, mutates => 1,
                params => [ { name => 'what', in => 'body', required => 1, note => 'product, price, stock, orders or all' } ],
                description => 'Purge the Odoo read cache: move the generation of one class (product, price, stock or orders) or of all, so no entry or basket copy made before is served again. Nothing is sent to Odoo; the next read fills the cache again. The stock map is kept.',
                input_schema => { type => 'object', properties => { what => { type => 'string', enum => [qw(product price stock orders all)] } },
                    required => ['what'], additionalProperties => $F },
            },
            { name => 'odoo-readcache-stock-map', mcp => 'odoo_readcache_stock_map', handler => 'Lazysite::Odoo::Actions::readcache_stock_map',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', params => [],
                description => 'The site\'s stock map: the default rule and the rules for a product category, a template or a variant, each the free quantity at or below which a row is not-available and at or below which it is low. The status a visitor sees is worked out from it; the count is never returned.',
                input_schema => { type => 'object', properties => {}, additionalProperties => $F },
            },
            { name => 'odoo-readcache-stock-map-set', mcp => 'odoo_readcache_stock_map_set', handler => 'Lazysite::Odoo::Actions::readcache_stock_map_set',
                gate => ['manage_odoo'], cookie_cap => 'manage_odoo', instance_wide => 1, mutates => 1,
                params => [ { name => 'map', in => 'body', required => 1, note => 'the whole map, as an object or JSON text' } ],
                description => 'Replace the site\'s stock map (the whole of it): { default: { not_available_max, low_max }, categories: { <id>: rule }, templates: { <id>: rule }, variants: { <id>: rule } }. A map that is not well formed is refused and nothing changes. A saved map moves the stock generation, so no status worked out under the old one is served.',
                input_schema => { type => 'object', properties => { map => { type => [ 'object', 'string' ] } },
                    required => ['map'], additionalProperties => $F },
            },
        ],

        # SM747: this extension's refusal kinds (Lazysite::Odoo::fault and its
        # gate) and the status the control API and the page endpoint send for
        # each. Odoo answering badly is a BAD GATEWAY - the request was fine and
        # the upstream was not - except where Odoo refused this caller's
        # operation (403) or the record is gone (404). A plan that can no longer
        # apply is a conflict with the state it was made against. SM1275: a run
        # left unknown that OOM cannot read back (a person must say), or one
        # already settled or dismissed, is each in conflict with the state the
        # run is in. B: a person signed in to Odoo has to sign in again (none,
        # ended, or refused; SM1157: Odoo refused the authenticator code, or
        # waits for it). `method`: the page endpoint, a write sent as a GET.
        refusal_kinds => {
            ( map { $_ => '403 Forbidden' } qw(mode scope-refused odoo-access-refused read-only no-owner wrong-domain two-factor) ),
            ( map { $_ => '401 Unauthorized' } qw(signin-required signin-refused second-factor second-factor-required) ),
            ( map { $_ => '404 Not Found' } qw(no-operation odoo-missing) ),
            ( map { $_ => '409 Conflict' } qw(stale applied edited binding instance unknown-outcome settled dismissed stock basket-changed) ),
            ( map { $_ => '502 Bad Gateway' } qw(transport-failure odoo-fault invalid-credential session-expired) ),
            'odoo-validation'  => '422 Unprocessable Content',
            'apply-incomplete' => '207 Multi-Status',
            'method'           => '405 Method Not Allowed',
            'quantity'         => '422 Unprocessable Content',
            'full'             => '503 Service Unavailable',
            ( map { $_ => '503 Service Unavailable' } qw(no-key config) ),
        },

        # SM1369 X3 (ruling 55): H-2, a page reads a binding's report (SM747
        # CU), and who the viewer is in Odoo (SM747 C) - per viewer, so core
        # hands that one the request's cookie and never caches its page for
        # another. The code is Lazysite::Odoo::Hooks, run from this extension's
        # own payload lib by the one loader.
        page_sources => [
            { prefix => 'odoo', resolve => 'Lazysite::Odoo::Hooks::source_binding',
                check => 'Lazysite::Odoo::Hooks::check_binding', live => 1, read_only => 1 },
            { prefix => 'odoo-identity', resolve => 'Lazysite::Odoo::Hooks::source_identity',
                per_viewer => 1, live => 1, read_only => 1 },
            # SM1514: the viewer's own basket, from the cached copy; never calls Odoo.
            { prefix => 'odoo-basket', resolve => 'Lazysite::Odoo::Hooks::source_basket',
                per_viewer => 1, live => 1, read_only => 1 },
        ],
        # H-3: a binding is a handler of type odoo, run by a form or the timer.
        handler_types => { odoo => _handler_type() },

        # SM1369 X5 (the asset part of H-10, n770): what the processor used to
        # know by name - the browser helper, the sign-in component and the two
        # layout variables - declared here, served, injected, found and
        # rendered by core through the hook index. The helper keeps its path,
        # /assets/lazysite-odoo.js, as an alias; the display name travels on
        # the script tag as before (SM1328, script_attrs).
        assets => [
            { file => 'lazysite-odoo.js', inject_when => 'data-ls-odoo', alias => '/assets/lazysite-odoo.js',
                attrs => 'Lazysite::Odoo::Name::script_attrs' },
        ],
        components    => [ { file => 'odoo-signin.tt' }, { file => 'odoo-basket.tt' } ],
        template_vars => [
            { name => 'odoo_signin_banner', render => 'Lazysite::Odoo::SiteSignin::banner' },
            { name => 'odoo_display_name', render => 'Lazysite::Odoo::Name::display_name_var' },
        ],

        # SM1369 X4 (H-1): the Odoo login as the site sign-in (SM1160) is an
        # identity provider. Core mints, verifies, renews and revokes its `odoo=`
        # sessions and refuses any mapped group that carries a capability; these
        # say whether the sign-in is on, whether a record is fresh and which
        # groups the map still grants. /odoo-signin is the provider's sign-in
        # page, /login offers it, and the banner is `signin_banner`. No `grants`:
        # an Odoo group never gives a capability.
        identity_provider => {
            on           => 'Lazysite::Odoo::SiteSignin::provider_on',
            still_valid  => 'Lazysite::Odoo::SiteSignin::provider_still_valid',
            groups       => 'Lazysite::Odoo::SiteSignin::provider_groups',
            login_option => 'Lazysite::Odoo::SiteSignin::provider_login_option',
            banner       => 'Lazysite::Odoo::SiteSignin::banner',
            renew        => '/cgi-bin/lazysite-odoo.pl?renew=1',
            signin_page  => 'odoo-signin',
        },

        # SM1369 X5, H-4 (n782): the page endpoint is held to core's request kit
        # (Lazysite::Endpoint): its body capped before it is read, the token of
        # a POST checked by the kit before anything of this extension runs, and
        # the visitor key core's (t/lint/351).
        # H-5: it is warm - the pool's front door hands it to its warm-fork
        # parent, the odoo-endpoint service below, when one is listening (SM1226)
        # - and the parent compiles the OOM client the daemon path uses, and what
        # reads a binding's declaration, beside the endpoint's own modules.
        endpoints => [
            { script => 'lazysite-odoo.pl', warm => 1,
                preload => [ qw(Odoo::Ops Odoo::Ops::Version Odoo::Ops::Client::Daemon Odoo::Ops::Registry
                        Odoo::Ops::Operation Odoo::Ops::Context Odoo::Ops::Config) ] },
        ],

        # SM1369 X6, H-6 (n782): what `lazysite check` says of this extension -
        # its scheduled keys' expiry, the OOM it loads, oomd, the Odoo sign-in's
        # group map and the read bindings at the old form default - the same
        # lines as before, while it is on.
        checks => ['Lazysite::Odoo::Check::run'],

        # SM1369 X6, H-8 (n782; ruling 188): the Unknown Odoo writes page
        # (SM1278) is this extension's own manager page, served at
        # /manager/odoo-unknown-writes to a holder of settle_odoo_writes and
        # linked from its card; it was a panel core drew by this extension's name.
        panels => [ { page => 'unknown-writes.md', label => 'Unknown Odoo writes', cap => 'settle_odoo_writes' },
            { page => 'readcache.md', label => 'Odoo read cache', cap => 'manage_odoo' } ],

        # SM1369 X5, H-5 (n782): the two services lazysited runs for this
        # extension, each behind its own gate, declared rather than known to the
        # supervisor by name: oomd, the resident OOM (SM1164 D2), and the page
        # endpoint's warm-fork parent (SM1226).
        services => [
            { name => 'oomd', wanted => 'Lazysite::Daemon::Service::Oomd::wanted',
                run => 'Lazysite::Daemon::Service::Oomd::run', reason => 'Lazysite::Daemon::Service::Oomd::failure_reason' },
            { name => 'odoo-endpoint', wanted => 'Lazysite::Daemon::Service::OdooEndpoint::wanted',
                run => 'Lazysite::Daemon::Service::OdooEndpoint::run' },
        ],
    };
}

# SM747 CU: AN ODOO BINDING - a named OOM operation, run as the site's
# connection user (this extension's config), with what a request may set and who
# may cause it. The parsing and the safety rules are Lazysite::Odoo::Binding's;
# the call is Lazysite::Odoo::call's. The schema is what the handler catalogue
# draws and checks (a key it does not declare is refused at save, by name).
sub _handler_type {
    return {
        label => 'Run an Odoo operation',
        # ruling 178 (X4): manage_connectors' until 0.16.8 (C-14)
        cap       => 'manage_odoo',
        origins   => [qw(form timer)],
        parse     => 'Lazysite::Odoo::Hooks::handler_parse',
        on_save   => 'Lazysite::Odoo::Hooks::handler_save',
        on_delete => 'Lazysite::Odoo::Hooks::handler_delete',
        deliver   => 'Lazysite::Odoo::Hooks::handler_deliver',
        schema    => [
            { key => 'operation', label => 'Operation', type => 'text', required => 1,
                note => 'The name of an installed OOM operation, such as pack.action. What '
                    . 'it may touch in Odoo is its own declared scope and the connection '
                    . 'user\'s rights in Odoo.' },
            { key => 'params', label => 'Parameters from the request', type => 'text',
                max_len => 4000,
                note => 'field=parameter, comma separated. Only these come from a visitor, '
                    . 'and only into plain-value parameters; anything else the request '
                    . 'sends is refused at the page endpoint and dropped from a form.' },
            { key => 'fixed', label => 'Fixed parameters', type => 'text', max_len => 4000,
                note => 'parameter=value, comma separated. Set here and never by a request. '
                    . 'A value that holds commas goes in double quotes: fields="name,street,city" '
                    . '(\" is a quote and \\\\ a backslash inside them).' },
            # SM1546: request fields that are secrets of an operation applied at once.
            { key => 'secrets', label => 'Secrets from the request', type => 'text',
                note => 'Comma separated names of request fields (a password, a code) that go to an '
                    . 'operation applied at once which declares them as secrets, and to nothing else: '
                    . 'never the plan, the journal, a log, the answer or a stored submission. Each call '
                    . 'that carries one counts against the sign-in limit of its address. A POST body only; '
                    . 'not a form or the schedule.' },
            { key => 'visitor_param', label => 'Visitor parameter', type => 'text',
                note => 'The parameter that receives the visitor\'s own key (a basket, say). '
                    . 'The server mints the key; a visitor cannot choose or see another\'s.' },
            # SM1280 (ruling 3): whether the call came from inside an address profile.
            # An address_profiles field (slot match): the engine's address-profile check
            # finds the name here by the type, not by this extension's name (I-13).
            { key => 'address_profile', label => 'Address profile the operation is told about',
                type => 'address_profiles', slot => 'match',
                note => 'Optional: the name of an address profile (Access, Address profiles). With an address '
                    . 'parameter, the operation is told whether the call came from inside it - yes or no, '
                    . 'never the address. Needs trusted_proxies to cover your front end.' },
            { key => 'address_param', label => 'Address parameter', type => 'text',
                note => 'With an address profile: the parameter (declared yes/no) that receives whether the '
                    . 'call came from inside it. Set by the server; a request cannot set it.' },
            { key => 'modes', label => 'Who may run it', type => 'text',
                default => 'authenticated',
                note => 'Comma separated: authenticated (a signed-in account in the caller '
                    . 'groups), public (any visitor - opt in deliberately), scheduled.' },
            { key => 'callers', label => 'Caller groups', type => 'text',
                note => 'Groups whose signed-in members may run it in authenticated mode.' },
            { key => 'apply', label => 'Applying a change', type => 'text', default => 'confirm',
                note => 'confirm: a write operation\'s plan is shown and applied when its '
                    . 'maker confirms it. immediate: applied in the same request, with '
                    . 'nobody confirming - the ruled basket case (Q1). Odoo\'s rights for '
                    . 'the connection user still bound what it can do.' },
            # SM1395 (ruling 154): a public write that keeps no join between what
            # was sent and where it came from.
            { key => 'anonymous', label => 'Anonymous (public bindings)', type => 'text',
                note => '1 on a public binding: once a call is applied its parameters leave the '
                    . 'plan and run records, and the call record carries no visitor hash and no '
                    . 'IP address (the rate caps still count by the visitor). Refused on a '
                    . 'binding with no public mode. Empty or 0: the records are kept as usual.' },
            { key => 'credential', label => 'Whose Odoo account runs it', type => 'text',
                default => 'connection',
                note => 'connection: the connection user. session: the person signed in '
                    . 'to Odoo through the page, with their own Odoo rights; the binding is '
                    . 'authenticated mode only, names no callers, and is never run by a page '
                    . 'render, a form, the schedule or an agent.' },
            # SM1229: a session binding's own sign-in limit, names of address
            # profiles (SM1159 held them on the binding's calls) - found by type.
            { key => 'signin_addresses', label => 'Session binding: only from (address profiles)',
                type => 'address_profiles', slot => 'allow',
                note => 'Optional, session bindings only: names of address profiles to allow, comma '
                    . 'separated. A call of this binding from any other address is refused. It can '
                    . 'only narrow the site\'s signin_addresses, never widen it.' },
            { key => 'signin_addresses_deny', label => 'Session binding: never from (address profiles)',
                type => 'address_profiles', slot => 'deny',
                note => 'Optional, session bindings only: names of address profiles to deny. A call of '
                    . 'this binding from one of these addresses is refused.' },
            { key => 'rows_max', label => 'Cap: rows in a list a request gives', type => 'number',
                note => 'Optional. A parameter the operation declares as a list of rows has a cap '
                    . 'of its own; this can only lower it, for this binding.' },
            # SM1225: a report answered as the document itself.
            { key => 'answer', label => 'How a read is answered', type => 'text', default => 'json',
                note => 'json: the report in a JSON answer. download: the document the report '
                    . 'holds (a core.report with inline=1) is the response to a GET, with its '
                    . 'content type, a safe file name, its length and no-store. The same '
                    . 'access rules apply. Reads only.' },
            { key => 'download_max_kb', label => 'Download: largest document (KB)', type => 'number',
                note => 'Only with answer: download. Default 10240, at most 20480. A larger '
                    . 'document is refused with a clear error, never cut short.' },
            { key => 'download_disposition', label => 'Download: save or show', type => 'text',
                note => 'Only with answer: download. attachment (the default) saves the file; '
                    . 'inline shows a pdf, image or plain text in the browser. Html is always saved.' },
            # SM1162: a binding that takes a file from a multipart request.
            { key => 'file_params', label => 'Files from the request', type => 'text',
                max_len => 4000,
                note => 'field=parameter, comma separated: a request file field mapped to a '
                    . 'parameter the operation declares as a file or a list of files (or to a '
                    . 'set.<field> of a binary field). Needs file_max_kb.' },
            { key => 'file_max_kb', label => 'Cap: size of one file (KB)', type => 'number',
                note => 'Required when files are mapped. A whole number, at most the operation\'s '
                    . 'own max_bytes and the endpoint\'s ceiling. A request larger than this is '
                    . 'refused before it is read.' },
            { key => 'file_types', label => 'Types of file accepted', type => 'text',
                note => 'Optional: type/subtype names, comma separated, such as '
                    . 'image/jpeg,image/png,application/pdf. The type is read from the file\'s '
                    . 'bytes, never taken from the browser. Empty: any type.' },
            # SM1173: NO schema default - a default here is saved into the binding
            # and would pin a read to the write numbers. Empty stands for the
            # default of what the binding does.
            { key => 'cache', label => 'Read cache classes', type => 'text',
                note => 'Optional, a read only: product, price, stock - comma separated. A page\'s read of this binding is then kept '
                    . 'for the shortest of the classes\' times (the Odoo settings readcache_ttl_product 3600, readcache_ttl_price 600, '
                    . 'readcache_ttl_stock 300 seconds) and shared by every visitor, so use it only where what one visitor may '
                    . 'see every visitor may see. Name stock where the answer carries availability: it is shown as a status and '
                    . 'never a count. Refused on a binding that writes, works for a visitor or a signed-in person, carries a '
                    . 'secret or an address parameter, or is the basket\'s or the payment\'s. Empty: the read is live.' },
            { key => 'rate_per_visitor_hour', label => 'Cap: runs per visitor per hour',
                type => 'number',
                note => 'Leave empty for the default: 2000 for a read, 20 for a write. A number here replaces it, higher or lower.' },
            { key => 'rate_per_hour', label => 'Cap: runs of this binding per hour',
                type => 'number',
                note => 'Leave empty for the default: 20000 for a read, 200 for a write. A number here replaces it, higher or lower.' },
        ],
        note => 'Needs the Odoo extension enabled and configured, with the connection '
            . 'user\'s API key set.',
    };
}

sub run {
    my (@argv) = @_;
    my %opt;
    for my $i ( 0 .. $#argv ) {
        $opt{describe} = 1 if $argv[$i] eq '--describe';
        $opt{status} = 1 if $argv[$i] eq '--action' && ( $argv[ $i + 1 ] // '' ) eq 'status';
        $opt{refresh} = 1 if $argv[$i] eq '--action' && ( $argv[ $i + 1 ] // '' ) eq 'daemon-refresh';
        $opt{status}  = 1                     if $argv[$i] eq '--scan';
        $opt{docroot} = $argv[ $i + 1 ] // '' if $argv[$i] eq '--docroot';
    }
    if ( $opt{describe} ) {
        print encode_json( describe() );
        return 0;
    }
    if ( $opt{refresh} ) {
        print encode_json( refresh( $opt{docroot} // $ENV{DOCUMENT_ROOT} // '' ) );
        return 0;
    }
    if ( $opt{status} ) {
        print encode_json( status( $opt{docroot} // $ENV{DOCUMENT_ROOT} // '' ) );
        return 0;
    }
    print encode_json( { ok => 0, error => 'usage: --describe | --action status --docroot DIR' } );
    return 1;
}

# SM1164 D1: the on_save hook. The daemon's config is written from the saved
# config (or removed when odoo_daemon is off) and a running daemon is sent
# SIGHUP. Reports; never fails the save.
sub refresh {
    my ($docroot) = @_;
    my $have = eval { require Lazysite::Odoo::Daemon; 1 };
    return { ok => 0, error => 'the lazysite modules could not be loaded' } unless $have;
    my $r = Lazysite::Odoo::Daemon::refresh($docroot);
    return { ok => $r->{ok} ? 1 : 0, ( $r->{ok} ? () : ( error => $r->{error} ) ), changed => $r->{changed} ? 1 : 0 };
}

# What an operator needs before trusting it: is OOM here and new enough, and is
# the connection configured. REPORTS, never repairs, and never shows the key.
sub status {
    my ($docroot) = @_;
    my %out       = ( ok => 1 );
    my $have      = eval { require Lazysite::Odoo; 1 };
    unless ($have) {
        $out{message} = 'Odoo: the lazysite modules could not be loaded';
        return \%out;
    }
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my ( $oom, $why ) = Lazysite::Odoo::oom_check();
    $out{oom} = $oom ? 'present' : $why;
    my ( $conn, $cwhy ) = Lazysite::Odoo::connection();
    $out{connection} = $conn ? { url => $conn->{url}, db => $conn->{db}, login => $conn->{login},
        allow_writes => $conn->{allow_writes} } : { problem => $cwhy };
    $out{message} = 'Odoo: '
        . ( !$oom ? $why : !$conn ? "not configured - $cwhy" : "connection user $conn->{login} on $conn->{url}" );
    return \%out;
}

1;
