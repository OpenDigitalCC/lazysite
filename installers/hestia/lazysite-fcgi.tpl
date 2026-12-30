# lazysite-template-rev: 2026-12-29
#=========================================================================#
# lazysite-fcgi Web Domain Template (FastCGI pool pattern)                #
# Shipped by the lazysite-hestia package (SM139 increment 4); copy to     #
# /usr/local/hestia/data/templates/web/apache2/php-fpm/ to use.           #
# SM1534 (ruling 341): every dynamic request goes to the per-domain       #
# lazysite@ pool socket - pages, the auth wrapper's requests, forms, the  #
# manager API, MCP, DAV - so every store file is written by the site      #
# user. The pool runs the front door (FRONT_DOOR=1 in its conf) and       #
# routes them; Apache serves static files, /vstats/ and /error/ only.     #
# Needs: a2enmod headers rewrite proxy proxy_fcgi (+ include for SSI),    #
# /etc/lazysite/pools/%domain%.conf (FRONT_DOOR=1) + `systemctl enable    #
# --now lazysite@%domain%` (lazysite-hestia-domain add --fcgi does both). #
# https://lazysite.io                                                     #
# DO NOT MODIFY THIS FILE! CHANGES WILL BE LOST WHEN REBUILDING DOMAINS   #
#=========================================================================#
<VirtualHost %ip%:%web_port%>
    ServerName %domain_idn%
    %alias_string%
    ServerAdmin %email%
    DocumentRoot %docroot%
    # Strip client-supplied trust headers before any trusted component
    # sets them (security.md "Apache config requirement"). Needs mod_headers.
    RequestHeader unset X-Remote-User
    RequestHeader unset X-Remote-Groups
    RequestHeader unset X-Remote-Name
    RequestHeader unset X-Remote-Email
    RequestHeader unset X-Payment-Verified
    RequestHeader unset X-Payment-Payer
    # SM1534 (ruling 341): NO ScriptAlias. Apache runs no CGI here: a pooled site's
    # every dynamic request is the pool's, because a CGI under this web server
    # writes the store as www-data and a pool writes it as the site user, and a
    # store written by both is a store `lazysite check` names as unreadable (ruling
    # 313). /cgi-bin/ and /dav are proxy locations below, to the same socket as
    # the pages; the pool's front door decides which surface each one is
    # (Lazysite::FrontDoor::route, in the worker), wraps what needs the auth
    # wrapper, answers the bad-URL guard ahead of everything, and gives each
    # surface its own SCRIPT_NAME and PATH_INFO. The wrapper the rules below
    # name is therefore the pool's front door too, never a CGI Apache starts.
    # Needs mod_rewrite.
    RewriteEngine On
    # SM1685: the engine tree answers 404, as the engine's own front door does
    # (SM1638), and this rule is FIRST so that no rule below can send the tree
    # anywhere else. A rule of this kind answering 404 ahead of the Location
    # block below is what the phase 0 vhost check saw for the dot-file rule
    # (docs/plans/refactor/phase0/VHOST-CHECK.md). The `+` takes a doubled
    # leading slash and the bare name is matched too. The Location block stays
    # as the second layer.
    RewriteRule ^/+lazysite(?:/|$) - [R=404,L]
    # The pool's relay may run as long as RELAY_TIMEOUT (120 s); Apache's own
    # proxy timeout must be longer or it gives up on a slow upload first.
    ProxyTimeout 150
    Alias /vstats/ %home%/%user%/web/%domain%/stats/
    Alias /error/ %home%/%user%/web/%domain%/document_errors/
    #SuexecUserGroup %user% %group%
    CustomLog /var/log/%web_system%/domains/%domain%.bytes bytes
    CustomLog /var/log/%web_system%/domains/%domain%.log combined
    ErrorLog /var/log/%web_system%/domains/%domain%.error.log
    IncludeOptional %home%/%user%/conf/web/%domain%/apache2.forcessl.conf*
    # index.html is deliberately NOT a DirectoryIndex: it is lazysite's own page
    # cache for the homepage, and serving it directly would bypass the processor,
    # so the per-request manager admin bar would never appear on "/". With it
    # removed, a lazysite markdown home (index.md) falls through to the pool (or,
    # with a session cookie, the auth wrapper) - which serves the cache AND
    # injects the bar. A purely static index.html home (no index.md) is still
    # served directly by the rewrite below.
    DirectoryIndex index.htm index.shtml
    # SM797: what is SOURCE rather than asset is the engine's to answer, never
    # this server's. The engine refuses to hand these types out and renders a
    # page asked for by its source name (/about.md is /about) - but only for a
    # request that reaches it, and a file that EXISTS is served from disk before
    # lazysite is consulted. So these go to the engine whether or not the file
    # exists and whether or not the site has an ACL store, and every front end
    # gives the engine's answer. The list is the engine's (%STATIC_DENY in
    # lazysite-processor.pl) less .shtml/.shtm, a legacy SSI page (SM133) being
    # this server's to expand; t/lint/131 pins it here and in every other
    # shipped front end. .brief sidecars (SM073) are on it.
    #
    # Before every rule that ends in [L]. /cgi-bin/ and /dav are the script
    # surfaces; /lazysite/ keeps its own deny.
    RewriteCond %{REQUEST_URI} !^/(?:cgi-bin|dav|lazysite)(?:/|$)
    RewriteRule \.(?:md|url|brief|bak|swp|swo|orig|old|tmp|conf|ini|env|pem|key|pl|pm|cgi|fcgi|phtml|php|php3|php4|php5|phps|phar|htaccess|htpasswd)$ /cgi-bin/lazysite-auth.pl [NC,PT,L]

    # SM223: static files under access control. A file the web server serves
    # directly is reachable by anyone who knows its path, and no auth decision
    # lazysite makes can reach it - the [L] on every rule below is exactly the
    # point. So when the site has an ACL store, a request that would otherwise be
    # served directly goes through the auth wrapper instead: it validates the
    # cookie, sets X-Remote-*, and execs the processor, which consults
    # lazysite/auth/acls.json and then serves, refuses with 403, or bounces to
    # login.
    #
    # The first condition is a file-existence test of the same kind the rules
    # below already perform, so a site with NO ACLs pays nothing and keeps direct
    # static serving at full speed. That is what makes protecting a path a pure
    # content action - no vhost regeneration and no reload, ever. The cost, stated
    # plainly: on a site with any ACL entry, every static request goes through the
    # engine.
    #
    # These must come FIRST. Every rule below terminates with [L], so anything
    # placed after them would serve an ACL'd file before the ACL was consulted.
    # /cgi-bin/ is excluded so the rewrite target cannot match itself.
    #
    # SM1534: the target below is the pool, not a CGI: /cgi-bin/ is a proxy location
    # to the pool's socket (the Location blocks further down), so what the rules
    # name /cgi-bin/lazysite-auth.pl for reaches the pool's front door, which asks
    # for the request's own URL (REQUEST_URI is the client's, a rewrite does not
    # change it) and decides it. That is what puts a cookie request, a protected
    # file and a source-type URL through the pool's identity check, in the worker.
    #
    # SM268: PT, not a bare [L]. In vhost context mod_rewrite treats a
    # substitution beginning with / as a LOCAL PATH and prefixes DocumentRoot
    # before mod_alias ever sees it (rewrite:trace2 "prefixed with
    # document_root"), so without PT the target resolves to
    # <docroot>/cgi-bin/lazysite-auth.pl. Where cgi-bin is a SIBLING of the
    # docroot - which is what the Hestia templates produce - that file does not
    # exist, and on a site with an ACL store every static file 404s. Verified
    # against Apache 2.4.67: 404 without PT, 200 with it. Existing vhosts must
    # be re-rendered for this to take effect.
    # SM850: and beside the docroot, where a site whose engine tree was moved out
    # (migrate-engine-tree, SM293) keeps its ACL store - tested there too, or the
    # guard never fires on a migrated site and every static is served off disk.
    # SM1519: a request with NO session cookie is decided by the pool, not the
    # wrapper. The pooled processor runs the same static handler and the same ACL
    # check as the wrapper's anonymous path does (it is anonymous by design, and
    # so is a request without the lazysite_auth cookie), and answers with the same
    # status and headers; t/integration/824 holds the two answers equal. The
    # wrapper is a CGI that starts perl and the processor for each request, which
    # is what made a 184-byte file cost 460 ms on a site with rules. A request
    # that carries the cookie keeps the wrapper below, as pages do. These are the
    # same three conditions as the three wrapper rules, each with the cookie test
    # and /cgi-bin, /dav, /lazysite and /lazysite-pool kept out; they must stay
    # in front of them, since every rule ends in [L].
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{HTTP_COOKIE} !lazysite_auth=
    RewriteCond %{REQUEST_URI} !^/(?:cgi-bin|dav|lazysite|lazysite-pool)(?:/|$)
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} -f
    RewriteRule ^/(.*)$ /lazysite-pool [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{HTTP_COOKIE} !lazysite_auth=
    RewriteCond %{REQUEST_URI} !^/(?:cgi-bin|dav|lazysite|lazysite-pool)(?:/|$)
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.md !-f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.html -f [OR]
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.shtml -f
    RewriteRule ^/([^.]+)$ /lazysite-pool [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{HTTP_COOKIE} !lazysite_auth=
    RewriteCond %{DOCUMENT_ROOT}/index.md !-f
    RewriteCond %{DOCUMENT_ROOT}/index.html -f
    RewriteRule ^/$ /lazysite-pool [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{REQUEST_URI} !^/cgi-bin/
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} -f
    RewriteRule ^/(.*)$ /cgi-bin/lazysite-auth.pl [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.md !-f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.html -f [OR]
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.shtml -f
    RewriteRule ^/([^.]+)$ /cgi-bin/lazysite-auth.pl [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/lazysite/auth/acls.json -f [OR]
    RewriteCond %{DOCUMENT_ROOT}-lazysite/auth/acls.json -f
    RewriteCond %{DOCUMENT_ROOT}/index.md !-f
    RewriteCond %{DOCUMENT_ROOT}/index.html -f
    RewriteRule ^/$ /cgi-bin/lazysite-auth.pl [PT,L]
    RewriteCond %{DOCUMENT_ROOT}/index.md   !-f
    RewriteCond %{DOCUMENT_ROOT}/index.html -f
    RewriteRule ^/$ /index.html [L]
    # SM133: migration fallback for clean URLs. A path with no Markdown source but
    # a static sibling is served directly - .shtml preferred so Apache expands SSI
    # includes (mod_include), else .html - keeping a legacy pre-lazysite page intact
    # until it is converted to Markdown. Self-limiting: it fires only when the
    # static sibling exists and no .md does, so system paths (which have neither)
    # are untouched, and a .md source shadows it the moment it lands.
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.md    !-f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.shtml -f
    RewriteRule ^/([^.]+)$ /$1.shtml [L]
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.md   !-f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}.html -f
    RewriteRule ^/([^.]+)$ /$1.html [L]
    # Session-bearing requests: the pool's front door decides who the cookie is
    # (SM1181: in the worker, held as a value - docs/architecture/performance.md),
    # which is what makes /manager/ and the logged-in admin bar work. The target
    # names the wrapper's URL, which is the pool's /cgi-bin/ location below, and
    # the front door reads the request's own URL (SM1534).
    RewriteCond %{HTTP_COOKIE} lazysite_auth=
    # Existing files (assets, static pages) keep being served directly,
    # session or not - mirrors what FallbackResource does for the pool path.
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} !-f
    # /cgi-bin and /dav are the pool's proxy locations below; keep them out of
    # this rewrite (also breaks the rewrite-again loop after PT).
    RewriteCond %{REQUEST_URI} !^/(?:cgi-bin|dav)(?:/|$)
    RewriteRule ^ /cgi-bin/lazysite-auth.pl [PT,L]
    # SM1499 (follow-up 2): FallbackResource is NOT fired for a target that is a
    # proxy <Location> (SetHandler proxy:unix:...), which the first Hestia host
    # showed: every page got Apache's stock 403 or 404 while the pool answered 200
    # over its socket. The CGI templates' FallbackResource works because its target
    # is a real script. So the pool is reached by a rewrite, which maps to no file
    # exactly as FallbackResource does. It comes after the SM797 source-type rule, the
    # SM223 ACL rules and the session-cookie rule above, each ending in [L], so what
    # they claim never reaches it. /cgi-bin, /dav and /lazysite stay out (their own
    # aliases and deny), and so does /lazysite-pool, so PT cannot match itself.
    RewriteCond %{REQUEST_URI} !^/(?:cgi-bin|dav|lazysite|lazysite-pool)(?:/|$)
    # /vstats/ and /error/ are Alias directories: mod_rewrite runs before mod_alias.
    RewriteCond %{REQUEST_URI} !^/(?:vstats|error)/
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} !-f
    # A directory that holds one of the DirectoryIndex files above is still answered
    # by mod_dir, as before (an overlaid static site's index.shtml, SSI included).
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}index.htm !-f
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI}index.shtml !-f
    RewriteRule ^ /lazysite-pool [PT,L]
    # FastCGI pool (SM142/SM139): the rewrite above sends every URL that maps to no
    # file to this virtual path (FallbackResource, kept as a backstop, does not fire
    # for it), and the <Location> below hands it
    # to the persistent per-domain pool - lazysite@%domain%, identity in
    # /etc/lazysite/pools/%domain%.conf. The pooled processor recovers the
    # original URL from REDIRECT_URL/REQUEST_URI (both survive the internal
    # redirect), so no path information is lost.
    FallbackResource /lazysite-pool
    <Location "/lazysite-pool">
        # Socket path = the lazysite@.service convention:
        # /run/lazysite/<instance>.sock with instance = the domain (see the
        # unit file and tools/lazysite-pool.pl). Needs mod_proxy +
        # mod_proxy_fcgi. A direct client request for /lazysite-pool just
        # reaches the processor as an unknown page (404) - harmless.
        SetHandler "proxy:unix:/run/lazysite/%domain%.sock|fcgi://localhost/"
    </Location>
    # SM1226 (ruled 2026-10-20, option a): the Odoo endpoint goes to the pool, which
    # hands it to the site's warm-fork parent (a fresh child of an already-compiled
    # endpoint for each call) or, when no parent is listening, runs the CGI itself.
    # This <Location> replaces the cgi-bin's CGI handler for this one script; the
    # trust headers are unset above, as for every request.
    <Location "/cgi-bin/lazysite-odoo.pl">
        SetHandler "proxy:unix:/run/lazysite/%domain%.sock|fcgi://localhost/"
    </Location>
    # SM1534 (ruling 341): the rest of the script surfaces, the same socket. The
    # form handler, the manager API, MCP, OAuth, the data endpoint, the auth
    # wrapper itself, and WebDAV. The front door runs only a script it names
    # (lazysite-*.pl, form-handler.pl, payment-demo.pl); anything else under
    # /cgi-bin/ is its 404. /dav keeps its own Basic auth: the front door runs it
    # unwrapped, with SCRIPT_NAME=/dav and the rest of the path as PATH_INFO, and
    # the Authorization header reaches it by the SetEnvIf below.
    <Location "/cgi-bin/">
        SetHandler "proxy:unix:/run/lazysite/%domain%.sock|fcgi://localhost/"
    </Location>
    <Location "/dav">
        SetHandler "proxy:unix:/run/lazysite/%domain%.sock|fcgi://localhost/"
    </Location>
    <Location /lazysite/>
        Require all denied
    </Location>
    <Directory %home%/%user%/web/%domain%/stats>
        AllowOverride None
    </Directory>
    <Directory %docroot%>
        AllowOverride None
        Options -Indexes +IncludesNOEXEC
        # Server-Side Includes for an overlaid static (.shtml) site - mod_include.
        # Harmless for markdown-only sites (no .shtml present); an existing
        # index.shtml is served via DirectoryIndex so lazysite's markdown
        # fallback never shadows the original homepage.
        AddType text/html .shtml
        AddOutputFilter INCLUDES .shtml
    </Directory>
    SetEnvIf Authorization .+ HTTP_AUTHORIZATION=$0
    IncludeOptional %home%/%user%/conf/web/%domain%/%web_system%.conf_*
    IncludeOptional /etc/apache2/conf.d/*.inc
</VirtualHost>
