# Passwords and keys

What the parts of Tweenly use to log in to each other and to other services. They are set up once, and normally nobody touches them. A push can't change them, because they are never in Git. **This repository is public: write only names here, never values.**

Replace one when somebody else may have seen it, for example in a chat, a screenshot or a log.

## On the server: `~/tweenly-live/.env`

Change these with **A** in [UPDATING.md](UPDATING.md).

| Name | What it is for | To replace it |
| --- | --- | --- |
| `JOBS_DB_URL`, `MEDIA_DB_URL` | The two databases in Neon: accounts, payments, history, list of files | Reset the password of the role in Neon, then change it in both lines right away. Until then, logins and videos don't work |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | Saves and reads the finished videos | Make a new R2 key, change both lines, make a test video, then delete the old key |
| `ADMIN_EMAIL`, `ADMIN_PASSWORD` | The first login for `/admin` | On `/admin`, **Settings**. From then on that one counts, and not the one in this file |
| `TELEGRAM_BOT_TOKEN`, `BREVO_API_KEY` | Alerts about new videos and payments (optional) | On `/admin`, **Settings** |
| `AUTH_SECRET` | Keeps logins safe | Logs everybody out, and everything on **Settings** must be entered again |
| `INTERNAL_KEY` | The services trust each other with it | A new random value: `openssl rand -hex 32` |
| `POWER_KEY` | The power switch asks the server with it whether somebody is busy | The same new value here and in Cloudflare |

## In Cloudflare: the power switch

Change these in the folder `power`, with `npx wrangler@4 secret put NAME`.

| Name | What it is for |
| --- | --- |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Can only start and stop this one server |
| `POWER_PASSWORD` | Typed on `/admin`, **Server**. A new one must also go into the four services on GitHub |
| `POWER_KEY` | The same as on the server |

## On GitHub: automatic updates

Change these with `gh secret set NAME -R Compile-Machines/REPOSITORY`.

| Name | Repository | What it is for |
| --- | --- | --- |
| `CLOUDFLARE_API_TOKEN` | `tweenly-ui` | Puts the website online |
| `DEPLOY_SSH_KEY` | `bff`, `job-service`, `media-service`, `engine` | Can only start an update of those four services. To replace it: step 8 in [GO_LIVE.md](GO_LIVE.md) |
| `POWER_PASSWORD` | the same four | Wakes the server before an update |

## On the owner's PC

The `.pem` file gives full access to the server. Keep a safe copy outside Git, and never share it.
