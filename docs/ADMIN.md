# The server and its limits on `/admin`

Everything else on `/admin` is explained in [tweenly-aiws](https://github.com/Compile-Machines/tweenly-aiws/blob/main/docs/ADMIN.md).

## Controls: limits for everyone

**Limits for everyone together** has two more:

- **Seconds of video a day, guests and free accounts**: one total for all of them, so free videos can't use up the server. When it is used up they read "Free videos are used up for today". 0 turns free videos off. Pro is never affected.
- **GB of videos to keep**: above it the oldest files are removed. Uploaded originals go first, then results of guests, free accounts, and Pro last. Never within 24 hours. The video stays in the person's history, which says that the file was removed. 0 keeps everything.

## Server: sleep, on, off

**Server** has its own power password, and is also below the login form, because the login doesn't work while the server sleeps.

| Mode | What it does |
| --- | --- |
| Auto | Sleeps after 20 minutes without videos, uploads or somebody using the site. Visitors can wake it, which takes 1 to 2 minutes |
| On | Never sleeps, until today's hours are used up |
| Off | Stops right away and nobody can wake it. Videos in progress fail |

**Most hours awake a day** counts in every mode and starts again at midnight in Manila. When the hours are used up, running videos get 30 more minutes, and nobody can wake the server until midnight. **Keep awake for 1 hour** is for when you need it yourself. A server that doesn't answer for 15 minutes is stopped, so a crash doesn't use up the credits: wake it again, or look at the logs.

`/developers`, the landing page and the privacy page follow these settings and the ones in **Controls** by themselves. While the server sleeps, the power switch gives them the last settings it saw, at most 5 minutes old when the server went to sleep.

An open tab alone doesn't keep the server awake. Being on **Dashboard** or **Monitor** doesn't either.
