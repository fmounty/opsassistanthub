# Ops Assistant Hub

Shift checklists, training records and how-to guides for the Operations Assistant team at David Lloyd Newbury.

It's a single web page (`index.html`) hosted on GitHub Pages. Its data (team logins, shifts, training and guides) is saved in a free Supabase database.

## Files

| File | What it is |
|---|---|
| `index.html` | The app: login, shift checklists, training, how-to and team overview |
| `db.js` | Connects the app to Supabase |
| `config.js` | Your Supabase project URL and public key (fill in once) |
| `supabase-setup.sql` | Creates the database table and loads the how-to guides |

The team logins are loaded from a separate file, `team-logins-setup.sql`. That file is kept out of this repo on purpose.

## One-time setup

1. **Create the database.** Sign up at [supabase.com](https://supabase.com) (free plan), create a new project and pick the London region.
2. **Create the table and guides.** In the project, open **SQL Editor → New query**, paste in all of `supabase-setup.sql` and click **Run**.
3. **Add the team logins.** In a new query, paste in `team-logins-setup.sql` and click **Run**.
4. **Connect the app.** In **Project Settings → API**, copy the **Project URL** and the **anon public** key into `config.js`, then commit the change.
5. **Turn on hosting.** In this GitHub repo, go to **Settings → Pages**, set **Source: Deploy from a branch**, choose **Branch: main / (root)** and click **Save**. The site appears at `https://fmounty.github.io/opsassistanthub/` within a minute or two.

GitHub Pages only works on a private repo if you're on GitHub Pro or a paid plan. On the free plan, the repo has to be public.

## Security

People log in with a username and a 5-digit PIN. PINs are stored as hashes, never as plain text. This is a convenience lock for a shared ops-desk device, not strong security: anyone who has the site address and the know-how could read or change the data. Don't store personal or sensitive information in the hub.

Managers can add team members and reset PINs from the **Team overview** page.
