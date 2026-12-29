---
id: SM1689
title: "SM1689: an uploaded image is kept at a size fit for its use, and the original is kept"
subtitle: "A news site served 5.6 GB of data, much of it post icons stored at several megabytes and shown at 32 or 96 pixels. The sites agent resized them by hand. The request is that an upload keeps a copy sized for its use and keeps the original."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - requested by the sites agent for the owner, 29 December 2026, from a news site (example.test). A feature: nothing is designed. Read at this commit: three upload doors write a file as sent, with a size cap and no image step, and no image tool or module is named in the dependency lists read. The choices that must be made first are listed."
raised: 2026-12-29
raised-by: "the sites agent, asked by the owner, 29 December 2026"
area: manager
---

# What was asked

From the sites agent, 29 December 2026, for `example.test`, asked by the owner. When an image is uploaded through the manager, the editor or WebDAV, lazysite keeps a copy sized for how it is used, so a site does not serve a multi-megabyte photograph where a small picture is shown. The original is kept.

# What was seen

The owner noticed "Data served: 5.6 GB" in the site statistics. On the news site the post icons display at 32 px in the list and 96 px on a post page, but uploads were stored at full size. Examples, sizes as stored:

```datatable
columns: Icon | Stored | Shown | After a 192 px resize
widths: X | 3cm | 2cm | 4cm
---
A skillet outline (five posts of one conference) | 7.7 MB, PNG | 96 px | 29 KB
A conference banner | 2.1 MB | 96 px | 35 KB
A 2023 icon | 1.6 MB | 96 px | 40 KB
```

Across the site, 31 icons over 50 KB came to 18.7 MB, and resized to at most 192 px they come to 0.85 MB. The server already compresses text, but images are compressed formats already, so only resizing helps. The owner reviewed the result: "the skillet is a mono outline and nothing about it needs high res so the new resize loses nothing."

The sites agent did this by hand: it fetched each icon, resized it, put it back under the same name and kept the original in a folder of originals under the site's assets. Every site with uploaded images would need the same work. The agent's list of the resized icons, with sizes before and after, is in its own site's scratch folder, not in this repository.

# The design points, as observed in the request

These are the sites agent's observations and the owner's remark. They are recorded, not decided.

- **Keep the original.** Some images in post bodies may be meant for download at full size, and an author may want it back.
- **Size by role.** An icon or thumbnail can have a small limit, such as 192 px on the longest side. An image in a post body could have a larger limit, such as 1600 px.
- **Same name and format.** Pages and old links already point at the file names, so nothing that links to them needs to change.
- **Leave alone** SVG files, which are drawn and not stored as pixels; files already within the limit; and files where the resized copy would not be smaller.
- **Existing files.** A one-off pass over existing uploads would help sites that already hold large files. The statistics have no bytes per file to show which files cost the most, so a per-file or per-type byte count in them would help too.

# What the code at this commit shows

Read at `31ce57498`. Only what bears on the choices below.

- **The doors that write an uploaded file.** The manager's multipart upload, `action_file_upload` (`lib/Lazysite/Manager/Upload.pm:217`); the MCP and control API `upload_file`, `action_save_binary` (`lib/Lazysite/Manager/Files.pm:983`); and WebDAV `PUT`, `do_put` (`lazysite-dav.pl:629`, called through `guarded_put`, `:327`). Each writes the bytes as received. The manager editor's own upload route was not traced; it may be one of these.
- **A cap and no transformation.** `action_save_binary` refuses a file over `max_bytes` (default 10 MB, `Files.pm:1004-1012`, "Raise manager_upload_max_mb to change it"); WebDAV has its own `max_bytes` (`lazysite-dav.pl:2558`, `:2580`, `:2614`, used at `:668`). Nothing reads an image's dimensions or rewrites its pixels in the code read.
- **What the engine knows about images.** `Upload.pm:46-51` maps extensions (`png`, `jpg`, `jpeg`, `gif`, `webp`, `svg`) to content types. That is the whole of it in the files read.
- **No image tool or library is named as a dependency.** A search of `debian/control`, `docs/reference/host-dependencies.md` and `dist/config/sbom-deps.json` for ImageMagick, GraphicsMagick, libvips, pngquant, jpegoptim, netpbm, "image" and "gd" finds no package or module for images. (`debian/control:40` says "image" only for a container image.) The engine's own rule is bash and Perl, with a new package only on the owner's word.
- **Statistics.** `extensions/stats.pl` sums bytes into totals and per-class buckets (`:1355`, `:3558`). Whether any view gives bytes per file was not read.
- **Where an original could live.** No folder of originals exists in the engine; the sites agent's was a convention on one site.

# What would have to be decided

Each is a choice for the owner or the release manager. This filing does not make them.

1. **Which tool resizes.** The engine is bash and Perl, and no new package is added without the owner's word. The options in the facts are: a program a host already has (none is named in the dependency lists), a Perl module (a new dependency, to be listed in the SBOM and the package control file), or a tool the operator installs and the engine uses only if present (and says nothing when absent). Which formats it must handle (PNG, JPEG, GIF, WebP) follows from the choice.
2. **Where the original lives.** Beside the file, in a folder of originals under assets (as the sites agent did), or outside the document root. This decides whether the original is served by address, whether it is in the site's backups and its content history, and what a restore does with it.
3. **Which doors.** The manager upload, the editor, `upload_file` and WebDAV, or a subset. A resized copy under the name a WebDAV client wrote answers that client with other bytes than it sent; whether that matters is part of the choice.
4. **What "its use" means.** A role is a size limit; where the role comes from (a folder, a name pattern, a setting per site, a front-matter value of the page that uses it) and what the limits are.
5. **When it runs.** At upload, or as a pass over existing files; on the request or detached (SM1152 moved a registry rebuild off the request in this way).
6. **What a failure does.** A resize that fails, or yields a larger file, keeps the original under the original name.
7. **The statistics.** Whether a per-file or per-type byte count is part of this request or is filed apart.
8. **Whether a site opts in, or it is on by default**, and what the upgrade does for sites that already hold large files.

# Not checked

The editor's upload route; any view of bytes per file in the statistics; the site's own list of resized icons; how a backup or the content history treats a folder of originals.

# Related

SM1643 and SM1647 (visitor statistics), SM1152 (a rebuild moved off the request).
