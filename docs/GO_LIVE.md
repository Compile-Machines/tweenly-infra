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

Commands are for PowerShell, in the folder of this repository. 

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

1. **Neon**, SQL editor: `CREATE DATABASE tweenly_jobs;` and `CREATE DATABASE tweenly_media;`. The services create their own tables. Copy the connection string of the project.
2. **Hostinger**, DNS: an **A** record `api.tweenly` with the address of the server.
3. The server needs Docker, 5 GB of free disk and 2.5 GB of free memory. 4 GB of swap helps with large videos:

   ```bash
   sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   ```

4. Copy the files and start it. It asks for the connection string, the admin login and the R2 key:

   ```powershell
   $key = "$HOME\Downloads\tweenly (1).pem"
   $server = "ubuntu@13.238.32.62"
   ssh -i $key $server "mkdir -p tweenly-live"
   scp -i $key server/compose.yml server/Caddyfile server/deploy.sh server/setup.sh "${server}:tweenly-live/"
   ssh -t -i $key $server "bash tweenly-live/setup.sh"
   ```

   The last line must say **DONE**. If it says **STOPPED**, fix what it says and run it again.
5. Give the power switch the key from the server. From then on it lets the server sleep:

   ```powershell
   cd power
   ssh -i $key $server "sed -n 's/^POWER_KEY=//p' ~/tweenly-live/.env" | npx wrangler@4 secret put POWER_KEY
   cd ..
   ```

### 7. The website's own address

1. In the Pages project: **Custom domains** > add `tweenly.jianofreo.com`. This has to come first.
2. **Hostinger**, DNS: a **CNAME** record `tweenly` with `tweenly.pages.dev`. The nameservers stay at Hostinger.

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

1. `/admin` > **Settings**: the price, QR images, alerts and email.
2. `/admin` > **Server**: **Auto**, and the hours a day you allow. **On** has the same daily limit: set 24 hours if it must not sleep at all.

## Status on 1 January 2027

Checked on the live site:

- [x] The website and its certificate
- [x] Making, watching and deleting a video as a guest
- [x] Finished videos are saved in R2
- [x] Everything comes back by itself after a restart of the server
- [x] Automatic update of `ui`, and of a server service (`bff` 1.0.3)
- [x] Alerts by Telegram

Not checked for real yet, only in the tests with stand-ins:

- [ ] Signing up, logging in and making a video with an account
- [ ] Sleeping and waking up. Until then the server is always on, about $3 a day. After that: **Auto**, 4 hours a day

Still missing:

- [ ] Alerts by email: needs a new Brevo API key on `/admin`, **Settings**
- [ ] A daily backup. Databases are only saved before an update of `job-service` or `media-service`, and only on the server itself
- [ ] Before **13 May 2027**, when the AWS Free plan ends: upgrade it, or move to another server (below)

## Moving to another server

For example when the AWS plan ends. Accounts are in Neon and videos in R2, so both stay.

1. On the old server: `bash ~/tweenly-live/deploy.sh backup`, and wait until no video is being made. Then `docker stop $(docker ps -q)`.
2. Copy `~/tweenly-live/.env` to the same folder on the new server, and do step 6 there. With that file `setup.sh` asks nothing.
3. Change `INSTANCE_ID` in `power/wrangler.jsonc` and the id in `power/aws-policy.json`, then step 4. In the workflow of each service, change the public identity of the server (`SERVER`), and do step 8 again.

## Good to know

- AWS closes a Free plan account after 6 months or when the credits run out, unless you upgrade. Videos in R2 and accounts in Neon stay.
- R2 has no spending limit. The storage limit on `/admin`, **Controls**, keeps it under the free 10 GB.
- People who only look around in the app keep the server awake too, and use up the daily hours. Then Pro accounts also wait until midnight. Allow more hours on `/admin`, **Server**.
