---
id: SM1609
title: "SM1609: a full restore regroups a path a site user can swap for a link"
subtitle: "regroup_extracted checks each path with -l, then calls chown and chmod, which follow links. Run as root, a swap between the two would change a file outside the site."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-20
raised-by: "the lazysite dev agent, from the independent review of the SM1599 build"
area: installer
status-note: "SHIPPED (next release) - every chown and chmod in install.pl on a site-writable tree opens the path no-follow (lstat first, fstat match, /proc path held; refuses as root without /proc) and changes the handle; temp files are O_EXCL|O_NOFOLLOW. Unreadable members are left, named. A swap for a link changes nothing outside the site. Test: tools/1022 (the swap is made in the window)."
---

# What happens

After a full restore's tar extraction, `install.pl`'s `regroup_extracted` (SM1599, in review) gives every extracted path the serving group and sets g+s on group-writable directories. It skips a path component that `-l` reports as a link, and the helpers it calls check `-l` again. Perl has no `lchown`, so the change itself is `chown`/`chmod`, which follow a link. When the restore runs as root and the site user can write in the docroot, a path swapped for a link between the check and the call would have root change the group and mode of the link's target.

Archive members with `..` are refused before the regroup (`safe_tar_extract`), so the archive itself cannot point outside; the window is a concurrent writer.

# What is asked

1. Change group and mode without following links: `chgrp -h` (and no chmod on a link), or open the path with `O_NOFOLLOW` and `fchown`/`fchmod` the handle, or walk with directory handles.
2. A test that a link in the extracted tree (to a file outside the docroot) is left alone, and the target's group and mode are unchanged.

# Order

Small, security-relevant; after SM1599 lands.
