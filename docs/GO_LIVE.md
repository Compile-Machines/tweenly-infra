# The live site: EC2 that sleeps, videos in Cloudflare R2

```
tweenly.jianofreo.com      Cloudflare Pages: the website, always open
                           Cloudflare Worker: the power switch (power)
api.tweenly.jianofreo.com  EC2 server, 13.238.32.62: Caddy, bff, job-service, media-service, engine
                           finished videos go to R2, and visitors download them from there
```

The server sleeps after 20 minutes in which nobody does anything, and anybody can wake it in 1 to 2 minutes. It is awake for at most the hours a day you allow. Every service updates itself from its own repository ([UPDATING.md](UPDATING.md)); a push to this one changes nothing on the server.

**Cost, estimated:** about $8-9 a month for the disk and the fixed address, plus about $0.12 for each hour awake. With 4 hours a day at most about $23 a month, from the AWS credits. R2 is free up to 10 GB.

## Set it up (once)

Commands are for PowerShell, in the folder of this repository. The site stays online until step 6, and is away for about a minute then.

### 1. Merge, in this order

A service that is called goes first: `engine` and `media-service`, then `job-service`, then `bff` and `ui`. Wait for the green check of each. As long as the variable `DEPLOY` doesn't exist, this only publishes the images.

Then on GitHub, **Compile-Machines** > **Packages**: open `tweenly-engine`, `tweenly-media-service`, `tweenly-job-service` and `tweenly-bff`, and under **Package settings** change the visibility to **Public**. The server downloads them without a login.

### 2. Cloudflare R2

1. **R2 Object Storage** > **Create bucket**: name `tweenly`, location Asia-Pacific. Keep it private.
2. **Manage API tokens** > **Create Account API token**: permission **Object Read & Write**, only for the bucket `tweenly`. Keep the Access Key ID, the Secret Access Key and the S3 API address for step 6.

### 3. AWS: a key that can only switch this server on and off

1. **IAM** > **Policies** > **Create policy** > **JSON**: paste [power/aws-policy.json](../power/aws-policy.json). Name: `tweenly-power`.
2. **IAM** > **Users** > **Create user** `tweenly-power`, without console access, with that policy. Then **Security credentials** > **Create access key**. Keep it for step 4.
3. **Billing** > **Budgets**: a monthly budget of $25 with an email alert.

### 4. The power switch

Make up a power password of at least 16 characters. It is not the admin password.

```powershell
cd power
npx wrangler@4 login
npx wrangler@4 deploy
npx wrangler@4 secret put AWS_ACCESS_KEY_ID
npx wrangler@4 secret put AWS_SECRET_ACCESS_KEY
npx wrangler@4 secret put POWER_PASSWORD
cd ..
```

`deploy` prints the address of the Worker, like `https://tweenly-power.NAME.workers.dev`, and writes the id of its storage into `wrangler.jsonc`: commit that. `POWER_KEY` follows in step 6. Until then it leaves the server alone.

### 5. The website on Cloudflare Pages

**Workers & Pages** > **Create** > **Pages** > connect `tweenly-ui`. Build command `npm run build`, output folder `dist`, and these variables:

| Variable | Value |
| --- | --- |
| `NODE_VERSION` | `24` |
| `VITE_API_BASE_URL` | `https://api.tweenly.jianofreo.com` |
| `VITE_POWER_URL` | the address from step 4 |

Note its address, `something.pages.dev`. A push to `main` of `tweenly-ui` updates it from now on. Under **Settings** > **Builds**, turn off preview deployments if you don't need them.

### 6. The server

1. **Neon**, SQL editor of the same project: `CREATE DATABASE tweenly_jobs;` and `CREATE DATABASE tweenly_media;`. They start empty: accounts of the old site don't come along. Write down who still has paid Pro days, to add them on `/admin` later.
2. **Hostinger**, DNS: add an **A** record `api.tweenly` with `13.238.32.62`. Leave `tweenly` as it is.
3. In `JianoFreo/tweenly` on GitHub: **Actions** > **Deploy** > **...** > **Disable workflow**.
4. Copy the files and start the move. It asks for the Pages address and the R2 keys:

   ```powershell
   $key = "$HOME\Downloads\tweenly (1).pem"
   $server = "ubuntu@13.238.32.62"
   ssh -i $key $server "mkdir -p tweenly-live"
   scp -i $key server/compose.yml server/Caddyfile server/deploy.sh server/setup.sh "${server}:tweenly-live/"
   ssh -t -i $key $server "bash tweenly-live/setup.sh"
   ```

   The last lines must say **DONE** and show `POWER_KEY`. If it says **STOPPED**, the old site is still running or was started again.
5. Give the power switch that key. From then on it lets the server sleep:

   ```powershell
   cd power
   npx wrangler@4 secret put POWER_KEY
   cd ..
   ```

### 7. The website's own address

1. In the Pages project: **Custom domains** > add `tweenly.jianofreo.com`. This has to come first.
2. **Hostinger**, DNS: delete the **A** record `tweenly`, and add a **CNAME** record `tweenly` with `something.pages.dev`. The nameservers stay at Hostinger.

### 8. Automatic updates

1. Make a new key without a password, and allow it to start only the update script:

   ```powershell
   ssh-keygen -t ed25519 -C tweenly-deploy -f "$HOME\.ssh\tweenly_deploy"
   $line = 'command="bash ~/tweenly-live/deploy.sh",restrict ' + (Get-Content "$HOME\.ssh\tweenly_deploy.pub")
   $line | ssh -i $key $server "sed -i '/tweenly-deploy/d' ~/.ssh/authorized_keys; echo >> ~/.ssh/authorized_keys; tr -d '\r' >> ~/.ssh/authorized_keys; tail -n 1 ~/.ssh/authorized_keys"
   ```

   The first command also asks for a password twice: press Enter. The last one removes the old deploy key and shows the new line.
2. On GitHub, **Compile-Machines** > **Settings** > **Secrets and variables** > **Actions**, for public repositories:

   | | Name | Value |
   | --- | --- | --- |
   | Secret | `DEPLOY_SSH_KEY` | everything in the file `tweenly_deploy` (not `.pub`) |
   | Secret | `POWER_PASSWORD` | the power password |
   | Variable | `POWER_URL` | the address of the Worker |
   | Variable | `DEPLOY` | `true` |

### 9. Finish

1. `/admin`: enter the price, QR images and alerts under **Settings**, and the Pro days from step 6.
2. `/admin` > **Server**: set it to **On** for the first day, then to **Auto**.
3. In Neon, reset the database password. Put the new one into both database lines on the server ([UPDATING.md](UPDATING.md), **A**), and into `~/tweenly/infra/.env` too, in case you go back.

## Going back to the old site

Replace the CNAME `tweenly` at Hostinger by an **A** record with `13.238.32.62`, set the server to **On**, and:

```powershell
ssh -i $key $server "cd ~/tweenly-live && docker compose --env-file .env --env-file versions.env stop; cd ~/tweenly && docker compose -f infra/docker-compose.yml -f infra/docker-compose.prod.yml start"
```

The power switch gets no answer from the old site and would stop the server after 15 minutes. Turn it off first, in `power`: `npx wrangler@4 secret delete POWER_KEY`.

## Good to know

- AWS closes a Free plan account after 6 months or when the credits run out, unless you upgrade. Videos in R2 and accounts in Neon stay.
- R2 has no spending limit. The storage limit on `/admin`, **Controls**, keeps it under the free 10 GB.
- People who only look around in the app keep the server awake too, and use up the daily hours. Then Pro accounts also wait until midnight. Allow more hours on `/admin`, **Server**.
