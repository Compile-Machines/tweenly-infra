# Updating the live site

Every service puts itself live from its own repository. This repository holds the server around them. A push here makes a new version of it, and you copy the changes over yourself (**D** and **E**). How it was set up: [GO_LIVE.md](GO_LIVE.md). What each password and key is for: [KEYS.md](KEYS.md).

## What happens after a push

Only `main` counts. A push to another branch, or an open pull request, runs the tests and nothing more.

| Repository | After a push or merge to its `main` |
| --- | --- |
| `tweenly-bff`, `tweenly-job-service`, `tweenly-media-service`, `tweenly-engine` | Tests, a new release, an image with that version, then only that service on the server is updated |
| `tweenly-ui` | A build test, a new release, then the website at Cloudflare Pages is updated |
| `tweenly-infra` (this one) | Tests and a new release. Nothing goes live by itself: a mistake in these files can take the whole site offline, so they are copied over by hand |
| `tweenly-aiws` | It is only the workspace. Nothing goes live |

The update wakes the server when it sleeps, waits up to 10 minutes for videos and uploads, saves the databases before a Java service changes, restarts the one service and opens the real site. With the tests and the build, this takes some minutes. If that fails, the old version comes back and the job on GitHub is red. Database columns a new version added stay.

**When two services change together**, the one that is called goes first, and must still understand the old caller: `engine` or `media-service`, then `job-service`, then `bff`, then `ui`. Wait until each is live.

**Red because the server is off or today's hours are used up:** change that on `/admin`, **Server**, then **Re-run failed jobs** on GitHub.

## No deploy at all: use `/admin`

Login, price, QR images, alert keys, plan limits, bans, switches and the server itself ([ADMIN.md](ADMIN.md)).

## Commands

For PowerShell, in the folder of this repository. The server must be awake: `/admin`, **Server**, **Wake it for 1 hour**. Set these first in every new window:

```powershell
$key = "$HOME\Downloads\tweenly (1).pem"
$server = "ubuntu@api.tweenly.jianofreo.com"
```

**A. Change a setting on the server**

```powershell
ssh -t -i $key $server "cp ~/tweenly-live/.env ~/tweenly-live/.env.backup && nano ~/tweenly-live/.env"
ssh -i $key $server "bash ~/tweenly-live/deploy.sh settings"
```

In the editor: `Ctrl+O`, `Enter`, `Ctrl+X`. To undo it, copy `.env.backup` over `.env` and run the second line again.

| Setting | Note |
| --- | --- |
| `ADMIN_PASSWORD` | When you forgot it: a new one here counts again |
| `AUTH_SECRET` | A new one logs everybody out, ends guest blocks, and everything on **Settings** must be entered again |
| `POWER_KEY` | Must be the same in the power switch: `npx wrangler@4 secret put POWER_KEY` in `power` |
| `JOBS_DB_URL`, `MEDIA_DB_URL` | After a new Neon password, change both |

**B. Go back to an older version, or install one by hand**

```powershell
ssh -i $key $server "bash ~/tweenly-live/deploy.sh versions"
ssh -i $key $server "bash ~/tweenly-live/deploy.sh bff 1.0.4"
```

The next push to `main` installs the newest one again.

**Backups.** Before every update of `job-service` or `media-service`, both databases are saved on the server, the last 5 of each. The first line makes one now, the second shows them, the third puts one back:

```powershell
ssh -i $key $server "bash ~/tweenly-live/deploy.sh backup"
ssh -i $key $server "ls -lh ~/tweenly-live/backups"
ssh -i $key $server "bash ~/tweenly-live/deploy.sh restore JOBS-20270101-120000.dump"
```

`JOBS` has accounts, payments and history, `MEDIA` the list of video files. Everything since that backup is lost, so go back to the older version first (above), then restore. The state before restoring is saved too. These files contain customer data, and they are only on this server: for your own copy, `scp -i $key "${server}:tweenly-live/backups/*" .` into a private folder outside Git.

**C. See what is running, and the logs**

```powershell
ssh -i $key $server "docker ps"
ssh -i $key $server "docker logs --tail 100 tweenly-job-service-1"
ssh -i $key $server "cat ~/tweenly-live/failed.log"
```

The last one is from the last update that didn't work. Logs can contain visitors' emails: don't post them publicly.

**D. Change `compose.yml`, `Caddyfile` or `deploy.sh`** in `server`, then copy them over. A push doesn't do this:

```powershell
scp -i $key server/compose.yml server/Caddyfile server/deploy.sh "${server}:tweenly-live/"
ssh -i $key $server "bash ~/tweenly-live/deploy.sh settings"
```

**E. Change the power switch** (`power`)

```powershell
cd power; node --test; npx wrangler@4 deploy; cd ..
```

**F. Install system updates**, about once a month

```powershell
ssh -i $key $server "sudo apt-get update && sudo apt-get upgrade -y && sudo reboot"
```

## If SSH does not connect

| Message | Fix |
| --- | --- |
| `Connection timed out` | The server sleeps: wake it on `/admin`. Otherwise in AWS: the SSH rule must allow your address |
| `UNPROTECTED PRIVATE KEY FILE` | `icacls $key /reset`, then `icacls $key /inheritance:r /grant:r "$($env:USERNAME):R"` |
| `Permission denied (publickey)` | Wrong `.pem` file |

## Don't

- Don't run the app on your PC with the live database URLs. When job-service starts, it marks every unfinished video as failed, also the ones on the live site.
- Don't rename or delete a database column in code alone. Back up first, then use Neon's SQL editor.
- Don't commit an `.env`, a `.pem` file or a QR image.
