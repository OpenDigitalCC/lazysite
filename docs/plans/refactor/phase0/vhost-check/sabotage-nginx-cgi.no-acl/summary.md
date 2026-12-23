| template | site state | verdict | requests | plain GET answered by | every request answered by | controls |
|---|---|---|---|---|---|---|

Positive controls (a template with its own /lazysite/ block removed; not template verdicts):

- sabotage-nginx-cgi (no-acl): detector-ok: nginx-cgi with its own /lazysite/ block removed: verdict word SERVED; canaries served: cache-page,cache-sub,cache-hot,lz-txt; 184 of 499 canary requests returned a canary; forms: absuri,dot,dotdot,dslash,inner-dot,inner-dotdot,inner-dslash,pct-dotdot,pct-first,pct-slash,plain,query; canaries: cache-hot,cache-page,cache-sub,lz-txt
