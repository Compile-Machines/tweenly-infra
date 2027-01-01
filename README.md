# tweenly-infra

Part of [Tweenly](https://github.com/Compile-Machines/tweenly-aiws). The live server around the services: how it starts, updates, sleeps and goes back to an older version. The services themselves live in their own repositories, and each one puts itself live from there.

| Folder | |
| --- | --- |
| `server/` | The files on the EC2 server: which containers run, HTTPS, updates, database backups, and the first setup |
| `power/` | The power switch, a Cloudflare Worker: wakes the server, lets it sleep, and limits its hours a day |
| `test/` | Tests of all of this, in Docker |
| `docs/` | [Going live](docs/GO_LIVE.md) (once), [updating](docs/UPDATING.md), [passwords and keys](docs/KEYS.md), [the server on `/admin`](docs/ADMIN.md) |

## Test it

Needs Docker, on Linux or in WSL. Never on the live server: they use the same container names.

```sh
(cd power && node --test)   # the power switch
bash test/server.sh         # setup, updates, going back, backups; with small stand-ins. Uses ports 80 and 443
bash test/site.sh           # the published services together, with a real video
```

## Versions

A push to `main` that passes the tests becomes a new release: v1.0.4 is followed by v1.0.5. Put `[minor]` or `[major]` in a commit message for a bigger step. A release changes nothing on the server: [copy the files over](docs/UPDATING.md) when you want to use it.

No passwords or keys in this repository. They are in `.env` on the server and in Cloudflare's secrets.
