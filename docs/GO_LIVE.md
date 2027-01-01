# The live site: EC2 that sleeps, videos in Cloudflare R2

```
tweenly.jianofreo.com      Cloudflare Pages: the website, always open
                           Cloudflare Worker: the power switch (power)
api.tweenly.jianofreo.com  EC2 server, 13.238.32.62: Caddy, bff, job-service, media-service, engine
                           finished videos go to R2, and visitors download them from there
infiniteflow.jianofreo.com the version before this one, on the same server, with its own accounts and videos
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

`deploy` prints the address of the Worker, like `https://tweenly-power.NAME.workers.dev`. `POWER_KEY` follows in step 6. Until then it leaves the server alone.

### 5. The website on Cloudflare Pages

1. Make an empty project. Without `--force`, AI tools get a Workers project instead, and that can't use an address whose nameservers are at Hostinger:

   ```powershell
   npx wrangler@4 pages project create tweenly --production-branch main --force
   ```

2. Cloudflare > **Manage account** > **Account API tokens**: a token with only the permission **Cloudflare Pages: Edit**.
3. In `tweenly-ui`, with GitHub's tool `gh`. The first command asks for the token:

   ```powershell
   gh secret set CLOUDFLARE_API_TOKEN -R Compile-Machines/tweenly-ui
   gh variable set CLOUDFLARE_ACCOUNT_ID -R Compile-Machines/tweenly-ui --body "ACCOUNT ID"
   gh variable set POWER_URL -R Compile-Machines/tweenly-ui --body "the address from step 4"
   gh variable set DEPLOY -R Compile-Machines/tweenly-ui --body true
   ```

4. Push to `main` of `tweenly-ui`, or re-run its last workflow. Every push to `main` puts the website online from now on: `https://tweenly.pages.dev`.

### 6. The server

1. **Neon**, SQL editor of the same project: `CREATE DATABASE tweenly_jobs;` and `CREATE DATABASE tweenly_media;`. They start empty: accounts of the old site don't come along. Write down who still has paid Pro days, to add them on `/admin` later.
2. **Hostinger**, DNS: add two **A** records, `api.tweenly` and `infiniteflow`, with `13.238.32.62`. Leave `tweenly` as it is.
3. `JianoFreo/tweenly` on GitHub must stay archived, so its old **Deploy** can't start. And give the server 4 GB of swap, because both versions making videos at once can need more memory than it has:

   ```bash
   sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   ```

4. Copy the files and start the move. It asks for the Pages address and the R2 keys:

   ```powershell
   $key = "$HOME\Downloads\tweenly (1).pem"
   $server = "ubuntu@13.238.32.62"
   ssh -i $key $server "mkdir -p tweenly-live"
   scp -i $key server/compose.yml server/Caddyfile server/deploy.sh server/setup.sh "${server}:tweenly-live/"
   ssh -t -i $key $server "bash tweenly-live/setup.sh"
   ```

   The last line must say **DONE**. If it says **STOPPED**, the old site is still at its address or got it back.
5. Give the power switch the key from the server. From then on it lets the server sleep:

   ```powershell
   cd power
   ssh -i $key $server "sed -n 's/^POWER_KEY=//p' ~/tweenly-live/.env" | npx wrangler@4 secret put POWER_KEY
   cd ..
   ```

### 7. The website's own address

1. In the Pages project: **Custom domains** > add `tweenly.jianofreo.com`. This has to come first.
2. **Hostinger**, DNS: delete the **A** record `tweenly`, and add a **CNAME** record `tweenly` with `tweenly.pages.dev`. The nameservers stay at Hostinger.

### 8. Automatic updates

1. Make a new key without a password, and allow it to start only the update script:

   ```powershell
   ssh-keygen -t ed25519 -C tweenly-deploy -f "$HOME\.ssh\tweenly_infra_deploy"
   $line = 'command="bash ~/tweenly-live/deploy.sh",restrict ' + (Get-Content "$HOME\.ssh\tweenly_infra_deploy.pub")
   $line | ssh -i $key $server "sed -i '/tweenly-deploy/d' ~/.ssh/authorized_keys; echo >> ~/.ssh/authorized_keys; tr -d '\r' >> ~/.ssh/authorized_keys; tail -n 1 ~/.ssh/authorized_keys"
   ```

   The first command also asks for a password twice: press Enter. The last one removes the old deploy key and shows the new line.
2. Give the four services what they need. `DEPLOY` comes last:

   ```powershell
   $power = Read-Host "Power password"
   foreach ($repo in "bff", "job-service", "media-service", "engine") {
     $r = "Compile-Machines/tweenly-$repo"
     Get-Content -Raw "$HOME\.ssh\tweenly_infra_deploy" | gh secret set DEPLOY_SSH_KEY -R $r
     $power | gh secret set POWER_PASSWORD -R $r
     gh variable set POWER_URL -R $r --body "the address from step 4"
     gh variable set DEPLOY -R $r --body true
   }
   ```

### 9. Finish

1. `/admin`: enter the price, QR images and alerts under **Settings**, and the Pro days from step 6.
2. `/admin` > **Server**: set it to **On** for the first day, then to **Auto**.
3. In Neon, reset the database password. Put the new one into both database lines on the server ([UPDATING.md](UPDATING.md), **A**), and into `~/tweenly/infra/.env` too, for the old version.

## Giving the old site its address back

Turn the power switch off first, because it gets no answer from the old site and would stop the server after 15 minutes. In `power`: `npx wrangler@4 secret delete POWER_KEY`. Replace the CNAME `tweenly` at Hostinger by an **A** record with `13.238.32.62`. Then on the server:

```bash
cd ~/tweenly-live && docker compose --env-file .env --env-file versions.env stop
cd ~/tweenly && cp infra/.env.before-move infra/.env
old="docker compose -f infra/docker-compose.yml -f infra/docker-compose.prod.yml"
$old up -d --no-build --no-deps backend && $old restart frontend && $old start caddy
```

## Good to know

- `infiniteflow` sleeps together with the new site, and only the new site can wake it. People who only use the old one don't keep the server awake.
- AWS closes a Free plan account after 6 months or when the credits run out, unless you upgrade. Videos in R2 and accounts in Neon stay.
- R2 has no spending limit. The storage limit on `/admin`, **Controls**, keeps it under the free 10 GB.
- People who only look around in the app keep the server awake too, and use up the daily hours. Then Pro accounts also wait until midnight. Allow more hours on `/admin`, **Server**.
