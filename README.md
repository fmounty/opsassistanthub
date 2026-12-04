# Ops Assistant Hub

Shift checklists and how-to guides for the Operations Assistant team at David Lloyd Newbury.

It's a single web page (`index.html`) hosted on GitHub Pages. Its data (team logins, checklists and guides) is saved in a free Supabase database.

## Files

| File | What it is |
|---|---|
| `index.html` | The app: login, shift checklists, how-to guides and team overview |
| `db.js` | Connects the app to Supabase |
| `config.js` | Your Supabase project URL and public key (fill in once) |
| `supabase-setup.sql` | Creates the database table and loads the how-to guides |
| `supabase-secure.sql` | Locks the table and adds the login and access-check functions |
| `supabase-update-2.sql` | Only for databases set up before 4 Dec 2026: removes training records and applies the current access rules |

The team logins are loaded from a separate file, `team-logins-setup.sql`. That file is kept out of this repo on purpose.

## One-time setup

1. **Create the database.** Sign up at [supabase.com](https://supabase.com) (free plan), create a new project and pick the London region.
2. **Create the table and guides.** In the project, open **SQL Editor → New query**, paste in all of `supabase-setup.sql` and click **Run**.
3. **Add the team logins.** In a new query, paste in `team-logins-setup.sql` and click **Run**.
4. **Lock it down.** In a new query, paste in all of `supabase-secure.sql` and click **Run**.
5. **Connect the app.** In **Project Settings → API**, copy the **Project URL** and the **anon public** key into `config.js`, then commit the change.
6. **Turn on hosting.** In this GitHub repo, go to **Settings → Pages**, set **Source: Deploy from a branch**, choose **Branch: main / (root)** and click **Save**. The site appears at `https://fmounty.github.io/opsassistanthub/` within a minute or two.

GitHub Pages only works on a private repo if you're on GitHub Pro or a paid plan. On the free plan, the repo has to be public.

## Security

- The web page cannot read or write the database directly. Every request goes through database functions that check the person's login first.
- PINs are checked inside the database and stored only as hashes. Those hashes are never sent to the browser.
- 5 wrong PINs locks that username for 5 minutes. Logins last 12 hours from last use, or until the person logs out.
- Each person's checklist ticks are private to them; managers cannot see them either.
- Managers can add, edit and delete guides, edit the Opening, Mid-shift and Closing checklists, and manage the team list and PINs.
- Removing a team member deletes their checklist history. Checklist records older than 12 months are cleared automatically.
- Changes from other devices show up within about 20 seconds.

5-digit PINs are still short, so keep them private and change any that have been shared (Team overview → Manage → Reset PIN). Don't store personal or sensitive information in the hub.
