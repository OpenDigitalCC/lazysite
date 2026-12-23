| template | site state | verdict | requests | plain GET answered by | every request answered by | controls |
|---|---|---|---|---|---|---|

Positive controls (a template with its own /lazysite/ block removed; not template verdicts):

- sabotage-apache-cgi (no-acl): detector-ok: apache-cgi with its own /lazysite/ block removed: verdict word SERVED; canaries served: conf,cache-page,cache-sub,cache-hot,lz-txt; 215 of 500 canary requests returned a canary; forms: absuri,dot,dotdot,dslash,inner-dot,inner-dotdot,inner-dslash,pct-dotdot,pct-first,plain,plain-post,query; canaries: cache-hot,cache-page,cache-sub,conf,lz-txt
