---
id: SM1717
title: "SM1717: an agent can find the tool for a task"
subtitle: "An agent that built a workaround missed the tool that did the job, because it searched the tool list for the feature it expected and not for the verb it needed. Four asks, split by the owner: recipes and a common first step before the 0.18.0 stable, the rest after."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - from the sites agent's note of 30 December 2026; the owner answered \"Recipes and start-here now\". Before 0.18.0: more task-led recipes in describe-capabilities, and one first step in the onboarding page, the initialize instructions and the skill. After the stable, kept: the find search, a \"new for agents\" list per release, added_in. Nothing is built."
raised: 2026-12-30
raised-by: "the sites agent, at the owner's request, 30 December 2026"
area: agents
---

# What was asked

The sites agent's note of 30 December 2026, written at the owner's request after the owner asked how agents could find features better. The note describes an agent that published throw-away public test pages to check how parts rendered. The MCP tool `preview_page` does exactly that without writing anything, and it is mentioned in two briefings. The agent missed it because it searched the tool list for the tool it expected (forms, spam) and not for the verb it needed (preview, render, check).

The note gives its reading of what exists, as seen on a site running 0.17.23:

- `describe-capabilities` has `tasks`, eight step-by-step recipes (install a theme, author or switch a layout, restore from history, publish a page, build from Figma, wire a form, migrate a site), and `docs.briefings`, each with an `answers` line.
- There are more than 70 MCP tools and more than 270 control actions. Their descriptions are good but long, and nothing searches them together with the briefings.
- `onboard-ai-agent.md` does not mention `describe_capabilities`. The lazysite skill, at `skills/claude-ai/lazysite/SKILL.md`, covers checking content by running the engine and not where to look first.

The note makes four asks:

1. **More recipes, generated where possible.** Tasks that start from what an agent is trying to do, not from a feature: check a page before publishing (`preview_page`), check a signed-in page, count or find rows, look up or change one account, see why a save was refused, find who changed a page, check a form's rules. Each recipe links to its tool and action, so it cannot drift from them.
2. **One search over everything.** A `find {query}` on MCP and `action=find&q=` on the control API. It matches the words against tool and action names and descriptions, recipe titles and steps, and the briefings' `answers`, and returns the names, a one-line answer and where to read more. "preview", "render" and "before publishing" should each bring back `preview_page`.
3. **Say where to start.** The onboarding page, the `initialize` instructions and the skill all say the same first step: before building a workaround or a test artefact, search with `find` or read `describe_capabilities`.
4. **What is new for agents.** A short "new for agents" list in each release's changelog (new tools, actions and recipes), and an `added_in` on each item in `describe_capabilities`, so an agent can tell what changed since it last looked.

The note's reason for doing it in the engine: every agent on any lazysite site gains, only the engine knows its own surface, and a helper on one agent's side would help only that agent and would go stale.

# The owner's ruling, and the split

The owner's answer to the agent that filed this, on 30 December 2026: "Recipes and start-here now". That splits the four asks.

- **Before the 0.18.0 stable.** Ask 1, more task-led recipes in `describe-capabilities`. Ask 3, the same first step in the onboarding page, the `initialize` instructions and the skill. The note's wording of the first step names `find` as well as `describe_capabilities`; what it says while `find` is not built is for the build.
- **After the stable, kept.** Ask 2, the `find` search. Ask 4, the "new for agents" list per release and `added_in`. These stay filed as candidates and nothing of them is built before the stable.

# What I did not check

The filing is written from the note. I read no code for it. The count of tools and actions, the eight recipes, the content of the onboarding page and the skill, and the `initialize` instructions are all the note's account.

# Points for the owner to rule

None are open on the split. For the part before the stable, which recipes are added, and whether they are generated from the tool and action definitions or written by hand, are for the build to propose.

# Related

SM1713 (also from the sites agent's notes of 30 December 2026, kept for after the stable).
