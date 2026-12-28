---
title: OAuth protected resource
api: true
content_type: application/json; charset=utf-8
search: false
---
{
  "resource": "[% site_url %]/cgi-bin/lazysite-mcp.pl",
  "scopes_supported": ["mcp", "public:read", "public:write"],
  "authorization_servers": ["[% site_url %]"]
}
