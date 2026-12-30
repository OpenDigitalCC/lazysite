---
id: SM1713
title: "SM1713: the data endpoint filters on an indexed field and counts per value"
subtitle: "To learn one post's comments, or the count for each post, a page has to read every comment in pages of 500 rows. The sites agent asks for field=value on an indexed field and a count per field value, honouring where: and the table's read rule."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - from point 9 of the sites agent's wishlist for the next stable, 30 December 2026. The owner ruled the same day that it waits until after the 0.18.0 stable and that the filing is kept. Asked: field=value on an indexed field and a count per field value on the data endpoint, honouring where: and the table's read rule. Nothing is designed or built."
raised: 2026-12-30
raised-by: "the sites agent, from its wishlist for the next stable, 30 December 2026"
area: data
---

# What was asked

Point 9 of the sites agent's wishlist for the next stable, 30 December 2026: the data endpoint cannot filter or count. Two things are asked:

1. **A filter.** `field=value` on a field that is indexed, so a request can name the rows it wants.
2. **A count.** A `count` per field value, so a request can learn how many rows hold each value without reading them.

Both are to honour the table's `where:` and its read rule. The note adds that this would also let account pages drop their side-by-side paging.

# What the note measured

The note says it measured this on a live site running 0.17.23, and that none of it is a guess about code. To learn one post's comments, or each post's comment count, a page had to read every comment in pages of 500 rows. Each page was about 600 KB and took about 1.2 seconds. To avoid it the site built a server-rendered counts file and reads a post's comments from the post page. The figures are the sites agent's. I did not repeat them.

# The owner's ruling

The owner ruled on 30 December 2026 that this waits until after the 0.18.0 stable, and: "For anytihgg that is not to be worked on, make sure the filing is kept". So the filing is kept as a candidate, scheduled after the stable, with nothing built.

# What I did not check

The filing is written from the note. I read no code for it. Which fields are indexed today, what the endpoint returns, how `where:` and the read rule are applied to a request, and what a count would cost on a large table are all unread.

# Points for the owner to rule

None are put here. The design (the request form of the filter, whether a count is a separate request or a mode of the same one, and how a count treats a row the reader may not see) is left until the filing is taken up after the stable.

# Related

The same wishlist's point 8 (a change to one account should not cost in proportion to the number of accounts) is not part of this filing. SM1699 is an investigation of the two-factor wait, which the note ties to point 8.
