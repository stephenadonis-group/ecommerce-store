# DNS: Hostinger Domain → AWS Route 53

This guide covers buying (or using) a domain on **Hostinger**, creating a **Route 53 hosted zone** in AWS, and pointing Hostinger’s **nameservers** at Route 53 so AWS controls DNS (A/ALIAS, CNAME for Traefik NLB, ACM, etc.).

```text
You buy domain at Hostinger
        ↓
AWS Route 53 hosted zone (creates 4 NS records)
        ↓
Hostinger nameservers = those 4 AWS NS
        ↓
DNS for the domain is managed only in Route 53
```

After this, records like `steveops.site` or `api.steveops.site` are created in Route 53, not in Hostinger’s DNS panel.

---

## Prerequisites

| Need | Notes |
| --- | --- |
| Hostinger account | [https://www.hostinger.com](https://www.hostinger.com) |
| AWS account | Route 53 permissions (`route53:*` on hosted zones is enough to start) |
| AWS CLI (optional) | `aws sts get-caller-identity` |
| Domain choice | e.g. `steveops.site` — use your real name below |

Replace `YOUR_DOMAIN` with your domain (example: `steveops.site`).

---

## Step 1 — Buy the domain on Hostinger

1. Log in to Hostinger → **Domains** (or **Domain portfolio**).
2. **Search** for the name you want → check availability.
3. Complete checkout (period, privacy/WHOIS if offered).
4. Wait until the domain shows as **Active** in the portfolio.

If you **already own** the domain at Hostinger, skip purchase and go to Step 2 after the Route 53 zone exists.

**Tip:** You only need the domain registration from Hostinger. You do **not** need Hostinger web hosting for NovaStore on EKS.

---

## Step 2 — Create a public hosted zone in Route 53

### Option A — AWS Console

1. AWS Console → **Route 53** → **Hosted zones** → **Create hosted zone**.
2. **Domain name:** `YOUR_DOMAIN` (e.g. `steveops.site`) — no `https://`, no trailing path.
3. **Type:** **Public hosted zone**.
4. Optional tags: `Project=novastore`.
5. **Create hosted zone**.

### Option B — AWS CLI

```bash
aws route53 create-hosted-zone \
  --name YOUR_DOMAIN \
  --caller-reference "novastore-$(date +%s)" \
  --hosted-zone-config Comment="NovaStore public zone",PrivateZone=false
```

---

## Step 3 — Copy the Route 53 nameservers

Open the hosted zone → **NS** record (type NS).

You will see **four** values similar to:

```text
ns-123.awsdns-12.com
ns-456.awsdns-34.net
ns-789.awsdns-56.org
ns-012.awsdns-78.co.uk
```

CLI:

```bash
ZONE_ID=$(aws route53 list-hosted-zones-by-name \
  --dns-name YOUR_DOMAIN \
  --query 'HostedZones[0].Id' --output text | sed 's|/hostedzone/||')

aws route53 get-hosted-zone --id "$ZONE_ID" \
  --query 'DelegationSet.NameServers' --output table
```

**Copy all four exactly.** Do not invent or mix NS from another zone.

Route 53 also creates an **SOA** record automatically — leave it alone.

---

## Step 4 — Point Hostinger nameservers to Route 53

1. Hostinger → **Domains** → select **YOUR_DOMAIN**.
2. Find **DNS / Nameservers** (wording varies: *Change nameservers*, *DNS details*).
3. Switch from **Hostinger nameservers** (or “Use default”) to **custom nameservers** / **Change nameservers**.
4. Enter the **four** AWS nameservers from Step 3 (one per field).  
   - Hostinger often has 2 slots by default — use **Add nameserver** until all four are filled.
5. **Save**.

Example mapping:

| Hostinger field | Value (example only) |
| --- | --- |
| Nameserver 1 | `ns-123.awsdns-12.com` |
| Nameserver 2 | `ns-456.awsdns-34.net` |
| Nameserver 3 | `ns-789.awsdns-56.org` |
| Nameserver 4 | `ns-012.awsdns-78.co.uk` |

Do **not** leave Hostinger’s original NS (`ns1.dns-parking.com`, etc.) if you want Route 53 to be authoritative.

---

## Step 5 — Wait for delegation

DNS changes are not instant.

| Typical wait | Notes |
| --- | --- |
| 15 minutes – a few hours | Common |
| Up to 24–48 hours | Worst case (TTL / registrar propagation) |

Check from your machine:

```bash
# Who is authoritative? Should list the AWS NS
dig NS YOUR_DOMAIN +short

# Or
nslookup -type=NS YOUR_DOMAIN
```

You want the same four `awsdns-*.com/net/org/co.uk` names Route 53 showed.

Online: [https://www.whatsmydns.net/#NS/YOUR_DOMAIN](https://www.whatsmydns.net/#NS/YOUR_DOMAIN)

Until NS has propagated, records you add in Route 53 may not resolve publicly yet.

---

## Step 6 — Add records in Route 53 (after NS works)

Manage **all** DNS in Route 53 → your hosted zone → **Create record**.

### Apex domain → Traefik NLB (NovaStore)

Traefik on EKS creates a Network Load Balancer. Get its hostname:

```bash
kubectl -n traefik get svc traefik \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
echo
```

In Route 53:

| Field | Value |
| --- | --- |
| Record name | leave blank for apex (`YOUR_DOMAIN`) or `www` |
| Record type | **A** |
| Alias | **Yes** |
| Route traffic to | **Alias to Network Load Balancer** (or “Alias to Elastic Load Balancer”) |
| Region | your NLB region (e.g. `us-east-1`) |
| Load balancer | pick the Traefik NLB, or paste the DNS name if listed |

If the console is awkward with NLB, use **CNAME** only for **subdomains** (e.g. `www`), not for the zone apex. Apex should be **Alias A** to the load balancer.

Example for a subdomain:

| Name | Type | Value |
| --- | --- | --- |
| `www` | CNAME | `xxxx.elb.amazonaws.com` |
| (apex) | A (Alias) | same NLB |

### Optional: ACM certificate validation

If you use ACM (instead of cert-manager HTTP-01), ACM will ask for **CNAME** validation records — add those in this same hosted zone.

With **cert-manager + Let’s Encrypt HTTP-01** on Traefik, you often only need the Alias/CNAME to the NLB; no extra ACM DNS records.

---

## What Hostinger still does vs AWS

| Task | Where |
| --- | --- |
| Pay for / renew the domain | Hostinger |
| Change nameservers (once) | Hostinger |
| A / Alias / CNAME / MX / TXT | **Route 53 only** (after NS switch) |
| Email DNS (MX, SPF) | Route 53 (or keep email on Hostinger only if you still point MX there — usually you add MX in Route 53) |

After the NS switch, **Hostinger DNS records are ignored**. Recreate any needed MX/TXT in Route 53 if you use email on that domain.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `dig NS` still shows Hostinger NS | Change not saved or not propagated | Re-check Hostinger custom NS; wait; flush local DNS |
| Only 2 NS fields on Hostinger | UI limit | Use “Add nameserver” for all four AWS NS |
| Site not loading after Alias | NLB not ready / wrong region | `kubectl -n traefik get svc traefik`; confirm Alias target |
| `NXDOMAIN` | Zone name typo or NS not delegated | Zone must be exactly `YOUR_DOMAIN`; fix NS at registrar |
| Mixed old and new NS | Partial update | All four must be AWS; remove Hostinger NS |
| Email broke after NS change | MX still only on Hostinger DNS | Create MX (and SPF/DKIM) records in Route 53 |

---

## Security / hygiene

- Prefer **domain privacy** (WHOIS privacy) at Hostinger if available.
- Do not paste AWS account secrets into Hostinger.
- Restrict who can edit the Hostinger domain and the AWS Route 53 zone.
- For production SSH-style access elsewhere, this DNS guide is unrelated to jump servers; it only controls name resolution.

---

## Quick checklist

```text
[ ] Domain Active on Hostinger
[ ] Route 53 public hosted zone for YOUR_DOMAIN
[ ] Four AWS NS copied
[ ] Hostinger custom nameservers = those four
[ ] dig NS YOUR_DOMAIN shows awsdns-*
[ ] Traefik NLB hostname known
[ ] Route 53 Alias A (apex) and/or CNAME (www) → NLB
[ ] curl -I https://YOUR_DOMAIN  (after TLS is configured)
```

---

## Related NovaStore docs

- Traefik on EKS (NLB + IngressRoute)
- HTTPS / cert-manager
- Argo CD (optional `/argocd` path on same host)
