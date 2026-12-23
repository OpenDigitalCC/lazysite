# CORE 5.15 vhost check: a static read of the shipped templates

This is a static read, made on main at bd8b29e0b on 22 December 2026. It is input to the check,
and it is not the check. The method was a search of each template for its own `/lazysite/`
block (two small scripts, kept outside the repository). No web server was run. The check
itself, a request for a file under `/lazysite/` against each server, was run afterwards on a lab
VM for the Apache and nginx templates and the container; its result is in `VHOST-CHECK.md`. The
Hestia templates are still not run.

Templates with their own `/lazysite/` block before any file is served:

- Apache: `installers/apache/vhost-cgi.conf.example` (`Location /lazysite/`, line 180) and
  `installers/apache/vhost-fcgi.conf.example`.
- Hestia: `installers/hestia/lazysite.tpl` and `.stpl`, `lazysite-app`, `lazysite-cgi`,
  `lazysite-fcgi` and `lazysite-proxy` (each as `.tpl` and `.stpl`).
- nginx: `installers/nginx/vhost-cgi.conf.example` (`location ^~ /lazysite/`, line 57) and
  `installers/nginx/vhost-fcgi.conf.example` (line 62).

Templates that rely on the engine to refuse `/lazysite/` (their comments say so):

- `installers/apache/vhost-one-rule.conf.example` (line 93: "the front door refuses").
- `installers/apache/vhost-one-rule-pool.conf.example` (line 98: "the worker refuses it").
- `installers/nginx/vhost-one-rule.conf.example` (line 68) and
  `installers/nginx/vhost-one-rule-pool.conf.example` (line 88).
- `installers/docker/nginx.conf`: no `/lazysite/` location in the file.

What this means for CORE 5.15: where the page cache moves under `lazysite/cache/pages/`, the
one-rule and container shapes serve it safely only while every request reaches the engine
first (no static file serving by the web server for that path). The run on servers asked for
the canary files under `/lazysite/` in about 500 forms for each of those shapes, with and without
an ACL store; no canary came back. What it covers and what it leaves out is in `VHOST-CHECK.md`.
