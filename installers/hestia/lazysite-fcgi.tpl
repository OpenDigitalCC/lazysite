# lazysite-template-rev: 2026-11-28b
#=========================================================================#
# lazysite-fcgi Web Domain Template (FastCGI pool pattern)                #
# Shipped by the lazysite-hestia package (SM139 increment 4); copy to     #
# /usr/local/hestia/data/templates/web/apache2/php-fpm/ to use.           #
# Visitor pages proxy to the per-domain lazysite@ pool socket; the auth   #
# wrapper and manager stay on the CGI path (they are not pooled).         #
# Needs: a2enmod headers rewrite proxy proxy_fcgi (+ include for SSI),    #
# /etc/lazysite/pools/%domain%.conf + `systemctl enable --now             #
# lazysite@%domain%` (lazysite-hestia-domain add --fcgi does both).       #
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
    ScriptAlias /cgi-bin/ %home%/%user%/web/%domain%/cgi-bin/
    # SM070: WebDAV publishing endpoint - its own Basic auth, bypasses
    # the cookie auth wrapper. Stays CGI: DAV traffic is authenticated
    # per request, exactly what the pool does not do.
    ScriptAlias /dav %home%/%user%/web/%domain%/cgi-bin/lazysite-dav.pl
    # Front the cgi-bin scripts with the auth wrapper so the session
    # cookie becomes X-Remote-User before the target CGI runs (security.md:
    # "every /cgi-bin/*.pl passes through the auth wrapper"). auth.pl execs
    # LAZYSITE_PROCESSOR. Excludes auth.pl (recursion); /dav does its own
    # Basic auth. Needs mod_rewrite.
    RewriteEngine On
    RewriteRule ^/cgi-bin/(lazysite-(?:processor|manager-api)\.pl)$ /cgi-bin/lazysite-auth.pl [E=LAZYSITE_PROCESSOR:%home%/%user%/web/%domain%/cgi-bin/$1,PT]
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
    # Session-bearing requests stay on the CGI path: the pooled worker is
    # anonymous BY DESIGN (the auth wrapper's exec-per-request trust-header
    # model is not pooled - docs/architecture/performance.md), so a request
    # carrying the lazysite_auth session cookie must go through the CGI auth
    # wrapper, which turns the cookie into X-Remote-User before the processor
    # runs. This is what makes /manager/ and the logged-in admin bar work;
    # only cookie-less visitor traffic - the hot path - reaches the pool.
    RewriteCond %{HTTP_COOKIE} lazysite_auth=
    # Existing files (assets, static pages) keep being served directly,
    # session or not - mirrors what FallbackResource does for the pool path.
    RewriteCond %{DOCUMENT_ROOT}%{REQUEST_URI} !-f
    # /cgi-bin and /dav are handled by their ScriptAlias lines above; keep
    # them out of this rewrite (also breaks the rewrite-again loop after PT).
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
    <Location /lazysite/>
        Require all denied
    </Location>
    <Directory %home%/%user%/web/%domain%/stats>
        AllowOverride None
    </Directory>
    <Directory %docroot%>
        AllowOverride None
        Options -Indexes +ExecCGI +IncludesNOEXEC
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
