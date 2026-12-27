#!/usr/bin/perl
# SM1662 step 2 (C2): WITH THE SWITCH `mcp_public` OFF, EVERY ANSWER OF THE MCP
# DOOR IS WHAT IT WAS BEFORE THE SWITCH EXISTED, COMPARED WHOLE.
#
# The answers below were captured from the door as it stood at the end of step 1
# (db75a9223 and the step-1 commit), before any line of step 2 was written, and
# are held in the DATA section: the status line, every header the door sets, and
# the body with the request id set to 0. Server-Timing (shown to a connector that
# has authenticated) carries durations, so its numbers are replaced by N.
#
# The requests: initialize; tools/list and tools/call with no bearer, with a bad
# bearer (a token that does not verify, a Basic header, a Bearer with garbage) and
# with a good bearer; a tool that is public, one that needs a capability, one that
# needs none, and a name that does not exist. A temporary extension in a temporary
# site declares the public rows, as t/unit/extensions/1662 does.
#
# To capture again (only ever for a change that is meant to alter an answer),
# run with S1662_CAPTURE_TO=/path/to/file and the answers are written there.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child);
use Lazysite::Manager::Extensions  qw(action_extension_enable);
use Lazysite::Extensions::Declared qw(unmirror);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();
my $F    = JSON::PP::false;
my $M    = 'ProbeOff';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->ascii->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

sub schema {
    my (%props) = @_;
    return { type => 'object', properties => {%props}, required => [ sort keys %props ], additionalProperties => $F };
}

sub rows {
    return (
        { name => 'probe-echo', mcp => 'probe_echo', handler => "${M}::Actions::echo",
            gate         => ['probe_things'], cookie_cap => 'probe_things', mutates => 1,
            params       => [ { name => 'word', in => 'body', required => 1 } ],
            description  => 'Echo a word.',
            input_schema => schema( word => { type => 'string' } ),
        },
        { name => 'probe-who', mcp => 'probe_who', handler => "${M}::Actions::who",
            gate => 'ALWAYS', always_reason => 'it answers only who the caller is, which the caller already knows',
            params       => [], description => 'Who am I, to the probe.',
            input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        },
        { name => 'probe-lookup', mcp => 'probe_lookup', handler => "${M}::Actions::lookup",
            gate => 'PUBLIC', public_reason => 'it reads what the site already shows every visitor',
            title        => 'Look a thing up',
            params       => [ { name => 'q', in => 'query', required => 1 } ],
            description  => 'Look a thing up by a word.',
            input_schema => schema( q => { type => 'string' } ),
        },
        { name => 'probe-book', mcp => 'probe_book', handler => "${M}::Actions::book",
            gate => 'PUBLIC', public_reason => 'a visitor may ask for a booking, which a person then confirms',
            title        => 'Ask for a booking',
            mutates      => 1, sensitive => 1,
            params       => [ { name => 'who', in => 'body', required => 1 } ],
            description  => 'Ask for a booking.',
            input_schema => schema( who => { type => 'string' } ),
        },
    );
}

sub fixture {
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/auth", "$base/extensions/probe/lib/${M}" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
    my $cap = {
        section => 'Operations', label => 'Probe things', title => 'Probe the probe.',
        grants  => 'Ask the probe extension what it was handed.',
        unlocks => { ui => ['the probe panel'] },
    };
    write_extension( "$base/extensions/probe.pl", {
            id => 'probe', name => 'Probe', contract => 1,
            config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => {
                capabilities => ['probe_things'],
                hooks => { capability_info => { probe_things => $cap }, api_actions => [ rows() ] },
            },
    } );
    spit( "$base/extensions/probe/lib/${M}/Actions.pm", <<"PM" );
package ${M}::Actions;
use strict; use warnings;
sub echo   { my (\$p, \$c) = \@_; return { ok => 1, word => \$p->{word}, user => \$c->{user} } }
sub who    { my (\$p, \$c) = \@_; return { ok => 1, user => \$c->{user}, channel => \$c->{channel} } }
sub lookup { my (\$p, \$c) = \@_; return { ok => 1, q => \$p->{q}, user => \$c->{user} } }
sub book   { my (\$p, \$c) = \@_; return { ok => 1, who => \$p->{who}, user => \$c->{user} } }
1;
PM
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    unmirror();
    return $d;
}

sub users_api {
    my ( $d, $p ) = @_;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' );
    return eval { decode_json( $r->{out} ) } // {};
}

sub users {
    my ( $d, @args ) = @_;
    return run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--docroot', $d, @args ], stderr => 'merge' )->{out};
}

# One request to the real MCP server; the whole answer, normalised.
sub ask {
    my ( $d, $auth, $method, $params ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 7, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $body;
    $ENV{REMOTE_ADDR}        = '192.0.2.10';
    $ENV{HTTP_HOST}          = 'site.example';
    $ENV{HTTP_AUTHORIZATION} = $auth if defined $auth;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ( $head, $jb ) = $r->{out} =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    $head //= $r->{out};
    my @head = map { s/\r\z//r } split /\n/, $head;
    s/\d+(?:\.\d+)?/N/g for grep { /\AServer-Timing:/ } @head;
    my $data = eval { decode_json( $jb // '' ) };
    my $norm = ref $data eq 'HASH' ? do { my %c = %$data; $c{id} = 0 if exists $c{id}; \%c } : ( $jb // '' );

    # A handler's answer is serialised in hash order, which differs from run to
    # run; the text part is compared as the JSON it holds, keys sorted.
    my $t = ref $norm eq 'HASH' ? eval { $norm->{result}{content}[0] } : undef;
    if ( ref $t eq 'HASH' && defined $t->{text} ) {
        my $in = eval { decode_json( do { my $x = $t->{text}; utf8::encode($x); $x } ) };
        $t->{text} = JSON::PP->new->canonical->encode($in) if defined $in;
    }
    return { head => \@head, body => $norm };
}

my $d = fixture();
ok( action_extension_enable('extensions/probe.pl')->{ok}, 'the probe extension is enabled' );
spit( "$d/lazysite/auth/.secret", 'c' x 64 );
chmod 0600, "$d/lazysite/auth/.secret";
users( $d, 'add',       'tk',   'pw123456789-long-enough' );
users( $d, 'group-add', 'tk',   'g-tk' );
users( $d, 'group-set', 'g-tk', $_, 'on' ) for qw(api mcp);
my $token = users_api( $d, { action => 'token', username => 'tk' } )->{token} // '';
ok( length $token, 'a good bearer is minted' );

my %auth = (
    none    => undef,
    bad     => 'Bearer probe:not-a-token',
    basic   => 'Basic eDp5',
    garbage => 'Bearer !!!',
    good    => "Bearer tk:$token",
);
my @cases;
push @cases, [ 'initialize, no bearer',   'none', 'initialize', {} ];
push @cases, [ 'initialize, good bearer', 'good', 'initialize', {} ];
for my $who (qw(none bad basic garbage good)) {
    push @cases, [ "tools/list, $who bearer", $who, 'tools/list', {} ];
}
my @calls = (
    [ 'a public tool',              'probe_lookup',       { q    => 'cats' } ],
    [ 'a public write',             'probe_book',         { who  => 'ann' } ],
    [ 'a capability tool',          'probe_echo',         { word => 'hi' } ],
    [ 'a tool that needs none',     'probe_who',          {} ],
    [ 'a name that does not exist', 'probe_no_such_tool', {} ],
);
for my $who (qw(none bad basic garbage good)) {
    push @cases, [ "tools/call $_->[0], $who bearer", $who, 'tools/call', { name => $_->[1], arguments => $_->[2] } ] for @calls;
}

my %got;
for my $c (@cases) {
    my ( $label, $who, $method, $params ) = @$c;
    $got{$label} = ask( $d, $auth{$who}, $method, $params );
}

if ( my $to = $ENV{S1662_CAPTURE_TO} ) {
    open my $fh, '>', $to or die "$to: $!";
    print {$fh} JSON::PP->new->canonical->pretty->encode( \%got );
    close $fh;
    pass("captured to $to");
    done_testing();
    exit 0;
}

my $want = decode_json( do { local $/; scalar <DATA> } );
is_deeply( [ sort keys %got ], [ sort keys %$want ], 'the same requests are held' );
for my $c (@cases) {
    my $label = $c->[0];
    is_deeply( $got{$label}, $want->{$label}, "switch off: $label answers as it did" )
        or diag explain $got{$label};
}
done_testing();

__DATA__
{
   "initialize, good bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "capabilities" : {
               "tools" : {
                  "listChanged" : false
               }
            },
            "content" : [],
            "instructions" : "You are connected to a lazysite site as a maintenance agent. tools/list shows only the tools your credential can call: if it lists just whoami and describe_capabilities, their descriptions say why (no recognised credential, an account without the mcp capability, or an interactive manager account) and the tools named below appear once your grants reach them - call whoami first. Before creating or restructuring pages, read the site briefing /docs/ai-briefing-building-sites: keep content (Markdown), layout and theme separate, and never put ordinary pages in raw mode (api:true / raw:true) or hand-author HTML into /lazysite-assets/. Forms are native: use the create_form tool (or a :::form block bound to a sysop-vetted handler via bind_form) - never hand-written form HTML or a third-party form service for CONTENT. (SM361: the shipped system pages that post to the auth CGI, such as /forgot, are the one exception and say so where they do it - native forms bind to content handlers and cannot authenticate. Do not read those as permission.) To rename or move a page, use rename_page (or move_file) - never write a new file at the new path and delete the old one, which breaks the page content history (a move keeps it; a delete ends it). For content rules see /docs/ai-briefing-authoring; for layouts and themes /docs/ai-briefing-layouts. This site publishes around thirty documentation pages - call describe_capabilities for the full index (under \"docs\") or read /docs/ rather than assuming a feature is absent because no tool advertises it. When you screenshot or QA the live site, set your User-Agent to lazysite-agent/<partner-id>. That keeps your hits out of the HUMAN visitor counts - they are recorded as bot traffic rather than dropped, so a sysop can still see what their tooling did.",
            "protocolVersion" : "2025-11-25",
            "serverInfo" : {
               "name" : "lazysite-mcp",
               "version" : "0.1"
            }
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "initialize, no bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "capabilities" : {
               "tools" : {
                  "listChanged" : false
               }
            },
            "content" : [],
            "instructions" : "You are connected to a lazysite site as a maintenance agent. tools/list shows only the tools your credential can call: if it lists just whoami and describe_capabilities, their descriptions say why (no recognised credential, an account without the mcp capability, or an interactive manager account) and the tools named below appear once your grants reach them - call whoami first. Before creating or restructuring pages, read the site briefing /docs/ai-briefing-building-sites: keep content (Markdown), layout and theme separate, and never put ordinary pages in raw mode (api:true / raw:true) or hand-author HTML into /lazysite-assets/. Forms are native: use the create_form tool (or a :::form block bound to a sysop-vetted handler via bind_form) - never hand-written form HTML or a third-party form service for CONTENT. (SM361: the shipped system pages that post to the auth CGI, such as /forgot, are the one exception and say so where they do it - native forms bind to content handlers and cannot authenticate. Do not read those as permission.) To rename or move a page, use rename_page (or move_file) - never write a new file at the new path and delete the old one, which breaks the page content history (a move keeps it; a delete ends it). For content rules see /docs/ai-briefing-authoring; for layouts and themes /docs/ai-briefing-layouts. This site publishes around thirty documentation pages - call describe_capabilities for the full index (under \"docs\") or read /docs/ rather than assuming a feature is absent because no tool advertises it. When you screenshot or QA the live site, set your User-Agent to lazysite-agent/<partner-id>. That keeps your hits out of the HUMAN visitor counts - they are recorded as bot traffic rather than dropped, so a sysop can still see what their tooling did.",
            "protocolVersion" : "2025-11-25",
            "serverInfo" : {
               "name" : "lazysite-mcp",
               "version" : "0.1"
            }
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a capability tool, bad bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "credential-invalid"
            },
            "message" : "Credential did not verify (expired or revoked) - reissue the token / reconnect."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a capability tool, basic bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a capability tool, garbage bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "token-invalid"
            },
            "message" : "The connector access token is not recognised (revoked, or the site auth secret was rotated, invalidating existing tokens) - reconnect the connector."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a capability tool, good bearer" : {
      "body" : {
         "error" : {
            "code" : -32002,
            "message" : "Insufficient capability for probe_echo (needs probe_things). Do not retry; ask the sysop to grant it. Call describe_capabilities to see what your account currently holds and what each capability unlocks."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N"
      ]
   },
   "tools/call a capability tool, none bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a name that does not exist, bad bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "credential-invalid"
            },
            "message" : "Credential did not verify (expired or revoked) - reissue the token / reconnect."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a name that does not exist, basic bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a name that does not exist, garbage bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "token-invalid"
            },
            "message" : "The connector access token is not recognised (revoked, or the site auth secret was rotated, invalidating existing tokens) - reconnect the connector."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a name that does not exist, good bearer" : {
      "body" : {
         "error" : {
            "code" : -32602,
            "message" : "Unknown tool: probe_no_such_tool"
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N"
      ]
   },
   "tools/call a name that does not exist, none bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public tool, bad bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "credential-invalid"
            },
            "message" : "Credential did not verify (expired or revoked) - reissue the token / reconnect."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public tool, basic bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public tool, garbage bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "token-invalid"
            },
            "message" : "The connector access token is not recognised (revoked, or the site auth secret was rotated, invalidating existing tokens) - reconnect the connector."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public tool, good bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [
               {
                  "text" : "{\"ok\":true,\"q\":\"cats\",\"user\":\"tk\"}",
                  "type" : "text"
               }
            ],
            "isError" : false,
            "structuredContent" : {
               "ok" : true,
               "q" : "cats",
               "user" : "tk"
            }
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N"
      ]
   },
   "tools/call a public tool, none bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public write, bad bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "credential-invalid"
            },
            "message" : "Credential did not verify (expired or revoked) - reissue the token / reconnect."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public write, basic bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public write, garbage bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "token-invalid"
            },
            "message" : "The connector access token is not recognised (revoked, or the site auth secret was rotated, invalidating existing tokens) - reconnect the connector."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a public write, good bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [
               {
                  "text" : "{\"ok\":true,\"user\":\"tk\",\"who\":\"ann\"}",
                  "type" : "text"
               }
            ],
            "isError" : false,
            "structuredContent" : {
               "ok" : true,
               "user" : "tk",
               "who" : "ann"
            }
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N, write;dur=N"
      ]
   },
   "tools/call a public write, none bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a tool that needs none, bad bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "credential-invalid"
            },
            "message" : "Credential did not verify (expired or revoked) - reissue the token / reconnect."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a tool that needs none, basic bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a tool that needs none, garbage bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "token-invalid"
            },
            "message" : "The connector access token is not recognised (revoked, or the site auth secret was rotated, invalidating existing tokens) - reconnect the connector."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/call a tool that needs none, good bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [
               {
                  "text" : "{\"channel\":\"mcp\",\"ok\":true,\"user\":\"tk\"}",
                  "type" : "text"
               }
            ],
            "isError" : false,
            "structuredContent" : {
               "channel" : "mcp",
               "ok" : true,
               "user" : "tk"
            }
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N"
      ]
   },
   "tools/call a tool that needs none, none bearer" : {
      "body" : {
         "error" : {
            "code" : -32001,
            "data" : {
               "reason" : "sign-in-incomplete"
            },
            "message" : "Connector sign-in incomplete - finish authorising the connector (paste the operator's one-time connect code at the sign-in prompt) before calling tools. This is not a missing header you can fix in the prompt."
         },
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : []
         }
      },
      "head" : [
         "Status: 401 Unauthorized",
         "WWW-Authenticate: Bearer resource_metadata=\"https://site.example/.well-known/oauth-protected-resource\"",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/list, bad bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [],
            "tools" : [
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "describe_capabilities"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Return the full capability map: the four channels (all enforced), every capability and what it unlocks (which MCP tools, control-API actions and WebDAV paths), task recipes for common jobs, the engine-owned paths you must not write, under \"docs\" an index of the documentation this site publishes, and - under \"holds\" - what THIS account currently has. Call this first to learn what you may do, then READ THE BRIEFINGS listed under docs.briefings before designing anything: \"capabilities\" is what lazysite offers and \"holds\" is only what you were granted, so a capability you lack is a grant to ask the sysop for, never a feature that is missing.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "describe_capabilities",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "whoami"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Report the calling partner identity, capabilities, and the active layout/theme.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "whoami",
                  "outputSchema" : {
                     "type" : "object"
                  }
               }
            ]
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/list, basic bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [],
            "tools" : [
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "describe_capabilities"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Return the full capability map: the four channels (all enforced), every capability and what it unlocks (which MCP tools, control-API actions and WebDAV paths), task recipes for common jobs, the engine-owned paths you must not write, under \"docs\" an index of the documentation this site publishes, and - under \"holds\" - what THIS account currently has. Call this first to learn what you may do, then READ THE BRIEFINGS listed under docs.briefings before designing anything: \"capabilities\" is what lazysite offers and \"holds\" is only what you were granted, so a capability you lack is a grant to ask the sysop for, never a feature that is missing.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "describe_capabilities",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "whoami"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Report the calling partner identity, capabilities, and the active layout/theme.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "whoami",
                  "outputSchema" : {
                     "type" : "object"
                  }
               }
            ]
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/list, garbage bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [],
            "tools" : [
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "describe_capabilities"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Return the full capability map: the four channels (all enforced), every capability and what it unlocks (which MCP tools, control-API actions and WebDAV paths), task recipes for common jobs, the engine-owned paths you must not write, under \"docs\" an index of the documentation this site publishes, and - under \"holds\" - what THIS account currently has. Call this first to learn what you may do, then READ THE BRIEFINGS listed under docs.briefings before designing anything: \"capabilities\" is what lazysite offers and \"holds\" is only what you were granted, so a capability you lack is a grant to ask the sysop for, never a feature that is missing.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "describe_capabilities",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "whoami"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Report the calling partner identity, capabilities, and the active layout/theme.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "whoami",
                  "outputSchema" : {
                     "type" : "object"
                  }
               }
            ]
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   },
   "tools/list, good bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [],
            "tools" : [
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : true,
                     "readOnlyHint" : false,
                     "sensitiveHint" : false,
                     "title" : "connector_call"
                  },
                  "description" : "Send a payload through a connector the operator has configured, and get back what the remote answered. You cannot name a URL - only a connector by its id - and the connector decides whether this account may call it and how often. Give either `payload` (the fields to send) or `row` (a key in the connector's own row table, whose row_map decides which columns are sent).",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {
                        "id" : {
                           "type" : "string"
                        },
                        "payload" : {
                           "type" : "object"
                        },
                        "row" : {
                           "type" : "string"
                        }
                     },
                     "required" : [
                        "id"
                     ],
                     "type" : "object"
                  },
                  "name" : "connector_call",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "describe_capabilities"
                  },
                  "description" : "Return the full capability map: the four channels (all enforced), every capability and what it unlocks (which MCP tools, control-API actions and WebDAV paths), task recipes for common jobs, the engine-owned paths you must not write, under \"docs\" an index of the documentation this site publishes, and - under \"holds\" - what THIS account currently has. Call this first to learn what you may do, then READ THE BRIEFINGS listed under docs.briefings before designing anything: \"capabilities\" is what lazysite offers and \"holds\" is only what you were granted, so a capability you lack is a grant to ask the sysop for, never a feature that is missing.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "describe_capabilities",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "display_names"
                  },
                  "description" : "Resolve logins you already hold to their display names. Give the logins your page is about; you get back a map holding an entry for each one that HAS a name, and display_names_readable saying whether the account store could be read (when it is false, a missing entry means \"could not tell\", not \"no name set\"). This is not a listing of accounts - it answers only for the logins you send.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {
                        "logins" : {
                           "items" : {
                              "type" : "string"
                           },
                           "type" : "array"
                        }
                     },
                     "required" : [
                        "logins"
                     ],
                     "type" : "object"
                  },
                  "name" : "display_names",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : true,
                     "openWorldHint" : false,
                     "readOnlyHint" : false,
                     "sensitiveHint" : true,
                     "title" : "Ask for a booking"
                  },
                  "description" : "Ask for a booking.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {
                        "who" : {
                           "type" : "string"
                        }
                     },
                     "required" : [
                        "who"
                     ],
                     "type" : "object"
                  },
                  "name" : "probe_book",
                  "outputSchema" : {
                     "type" : "object"
                  },
                  "title" : "Ask for a booking"
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "Look a thing up"
                  },
                  "description" : "Look a thing up by a word.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {
                        "q" : {
                           "type" : "string"
                        }
                     },
                     "required" : [
                        "q"
                     ],
                     "type" : "object"
                  },
                  "name" : "probe_lookup",
                  "outputSchema" : {
                     "type" : "object"
                  },
                  "title" : "Look a thing up"
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "probe_who"
                  },
                  "description" : "Who am I, to the probe.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "probe_who",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "read_nav"
                  },
                  "description" : "Read a site navigation as a structured list (top-level items with optional children), plus which nav_file it came from and whether that is INHERITED from the primary site. WITHOUT `host` this reads the primary site. WITH `host` it reads that one configured domain. Call list_domains first if the instance may serve more than one site. Read this before set_nav to modify it.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {
                        "host" : {
                           "description" : "configured domain to read; omit for the primary site",
                           "type" : "string"
                        },
                        "name" : {
                           "description" : "a named nav to read (lazysite/navs/<name>.conf), placed with [% navs.<name>.html %]; omit for the site menu. The reply lists every named nav in `navs`. Items carry `who`: the users and @groups that see the item, blank for everyone. Hiding a link is not access control: the page's own ACL decides who may open it.",
                           "type" : "string"
                        }
                     },
                     "type" : "object"
                  },
                  "name" : "read_nav",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "whoami"
                  },
                  "description" : "Report the calling partner identity, capabilities, and the active layout/theme.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "whoami",
                  "outputSchema" : {
                     "type" : "object"
                  }
               }
            ]
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private",
         "Server-Timing: config;dur=N, identity;dur=N, load;dur=N, render;dur=N"
      ]
   },
   "tools/list, none bearer" : {
      "body" : {
         "id" : 0,
         "jsonrpc" : "2.0",
         "result" : {
            "content" : [],
            "tools" : [
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "describe_capabilities"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Return the full capability map: the four channels (all enforced), every capability and what it unlocks (which MCP tools, control-API actions and WebDAV paths), task recipes for common jobs, the engine-owned paths you must not write, under \"docs\" an index of the documentation this site publishes, and - under \"holds\" - what THIS account currently has. Call this first to learn what you may do, then READ THE BRIEFINGS listed under docs.briefings before designing anything: \"capabilities\" is what lazysite offers and \"holds\" is only what you were granted, so a capability you lack is a grant to ask the sysop for, never a feature that is missing.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "describe_capabilities",
                  "outputSchema" : {
                     "type" : "object"
                  }
               },
               {
                  "annotations" : {
                     "changesAccessHint" : false,
                     "destructiveHint" : false,
                     "openWorldHint" : false,
                     "readOnlyHint" : true,
                     "sensitiveHint" : false,
                     "title" : "whoami"
                  },
                  "description" : "THIS LISTING IS REDUCED TO INTROSPECTION: no credential was recognised - none was sent, or the token is unknown, revoked or rotated out. Send a valid bearer ('<partner-id>:<lzs_ token>') and this listing shows every tool your account's capabilities reach. The tools named in the connector instructions and in describe_capabilities exist on this server; they appear here once your credential reaches them. -- Report the calling partner identity, capabilities, and the active layout/theme.",
                  "inputSchema" : {
                     "additionalProperties" : false,
                     "properties" : {},
                     "type" : "object"
                  },
                  "name" : "whoami",
                  "outputSchema" : {
                     "type" : "object"
                  }
               }
            ]
         }
      },
      "head" : [
         "Status: 200 OK",
         "Content-Type: application/json",
         "MCP-Protocol-Version: 2025-11-25",
         "Cache-Control: no-store, private"
      ]
   }
}
