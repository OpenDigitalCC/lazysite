---
id: SM1479
title: "SM1479: a site posts its content to LinkedIn and Instagram"
subtitle: "An editor publishes a page or a news item once and the site posts it to the organisation's LinkedIn and Instagram accounts, with the image the site already holds."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-25
raised-by: "the release manager (ruling 283)"
area: integrations
status-note: "CANDIDATE, filed 2026-11-25 (ruling 283). Nothing built; to be returned to."
---

# What is asked

A site posts chosen content to LinkedIn and Instagram: the editor picks a page or item, writes or
accepts a caption, and the site sends it, through the app (manager UI) and the control API, so an
agent can post too. Each post is recorded against the page.

# What each platform requires (as known on 2026-11-25; check the current terms before building)

LinkedIn:

- A developer app tied to a LinkedIn Company Page; OAuth 2.0 sign-in by the account owner.
- Posting as a person: the self-serve "Share on LinkedIn" product (`w_member_social`) plus
  OpenID Connect sign-in for the member id.
- Posting as a Company Page: the Community Management API (`w_organization_social`), which LinkedIn
  approves after vetting the business and the use case; the signed-in user must be a page admin.
- Access tokens last 60 days; refresh tokens only for approved partners, so the owner signs in again.
- Posts API (`/rest/posts`, versioned header); images and video are uploaded first and named by id.

Instagram:

- A Professional (Business or Creator) account; personal accounts cannot be posted to.
- A Meta developer app, with Instagram Login (no Facebook Page) or Facebook Login (account linked to
  a Page); the content-publish permission needs App Review, often Business Verification.
- Long-lived tokens last 60 days and can be refreshed.
- Media is fetched by Meta from a public URL (images JPEG): create a media container, wait for
  video to finish, then publish it. Reels, carousels and stories work the same way.
- A per-account cap on API posts in a rolling 24 hours; captions up to 2,200 characters.

# Questions for the release manager before a build

1. Company Page posting, person posting, or both? (Company Page needs LinkedIn's approval first.)
2. One app registered by the operator for all sites, or each site registers its own?
3. Where tokens are kept: Lazysite::Secrets, with a manager capability to connect and disconnect.
4. Instagram media: served from the site's own public URL, so an unpublished or protected page
   cannot be posted.
5. Off by default and shipped as an extension, as payments is.
